"""Item and spell links in Discord, from Wowhead's WoW Forever database.

    /item <name>     autocompletes from Wowhead, posts the item's tooltip
    /spell <name>    same for spells
    [Item Name]      in any message: the bot reposts the message under the
                     author's name and picture with the name turned into a
                     Wowhead link, plus the tooltip card ([spell:Name],
                     [item:Name], [quest:Name] pick the kind; only exact names
                     match, so normal brackets aren't affected). Falls back to
                     replying with the card when a repost would lose something
                     (attachments, replies) or in channels linked to the game.
"""
from __future__ import annotations

import logging
import re

import discord
from discord import app_commands

from .wowhead import QUALITY_NAMES, Entity, Wowhead

log = logging.getLogger("guildlink.links")

BRACKETS = re.compile(r"\[(?:(item|spell|quest):)?([^\[\]\n]{2,80})\]", re.I)
MAX_LINKS_PER_MESSAGE = 3
# original message id -> the bot's card reply (to delete the card with the original)
link_replies: dict[int, int] = {}
MAX_REMEMBERED = 2000
NO_PINGS = discord.AllowedMentions.none()


def entity_embed(e: Entity, compact: bool = False) -> discord.Embed:
    lines = e.text.split("\n")
    # The first tooltip line repeats the name.
    if lines and lines[0].strip().lower() == e.name.lower():
        lines = lines[1:]
    if compact:
        lines = lines[:8]
    body = "\n".join(lines)
    if len(body) > 1500:
        body = body[:1500] + "…"
    embed = discord.Embed(title=e.name, url=e.url, description=body or None, color=e.color)
    if e.icon_url:
        embed.set_thumbnail(url=e.icon_url)
    kind = e.kind.title()
    if e.kind == "item" and e.quality is not None:
        kind = f"{QUALITY_NAMES.get(e.quality, '')} item".strip()
    embed.set_footer(text=f"{kind} · Wowhead (WoW Forever)")
    return embed


def parse_value(value: str) -> tuple[str, int] | None:
    kind, _, eid = (value or "").partition(":")
    return (kind, int(eid)) if kind in ("item", "spell", "quest") and eid.isdigit() else None


def register_link_commands(bot) -> None:
    tree = bot.tree
    wh: Wowhead = bot.wowhead

    def make_autocomplete(kind: str):
        async def autocomplete(interaction: discord.Interaction, current: str):
            if len(current.strip()) < 2:
                return []
            try:
                hits = await wh.search(current, (kind,))
            except Exception:
                log.exception("Wowhead search failed")
                return []
            choices = []
            for h in hits[:25]:
                label = h.name
                if kind == "item" and h.quality is not None:
                    label += f" ({QUALITY_NAMES.get(h.quality, '')})"
                choices.append(app_commands.Choice(name=label[:100], value=f"{kind}:{h.id}"))
            return choices
        return autocomplete

    async def post(interaction: discord.Interaction, kind: str, value: str):
        await interaction.response.defer()
        parsed = parse_value(value)
        try:
            entity = await wh.get(*parsed) if parsed else await wh.find(value, (kind,))
        except Exception:
            log.exception("Wowhead lookup failed")
            entity = None
        if entity is None:
            await interaction.followup.send(f"I couldn't find that {kind} on Wowhead.", ephemeral=True)
            return
        await interaction.followup.send(embed=entity_embed(entity))

    @tree.command(name="item", description="Link an item (from Wowhead's WoW Forever database)")
    @app_commands.describe(name="Start typing an item name")
    @app_commands.autocomplete(name=make_autocomplete("item"))
    async def item_cmd(interaction: discord.Interaction, name: str):
        await post(interaction, "item", name)

    @tree.command(name="spell", description="Link a spell or ability (from Wowhead's WoW Forever database)")
    @app_commands.describe(name="Start typing a spell name")
    @app_commands.autocomplete(name=make_autocomplete("spell"))
    async def spell_cmd(interaction: discord.Interaction, name: str):
        await post(interaction, "spell", name)


def find_link_requests(content: str) -> list[tuple[tuple[str, ...], str]]:
    """'[Thunderfury] and [spell:Fireball]' -> [(('item','spell'), 'Thunderfury'), (('spell',), 'Fireball')]"""
    if "```" in content:
        return []
    out, seen = [], set()
    for m in BRACKETS.finditer(content):
        kind, name = m.group(1), m.group(2).strip()
        key = (kind or "", name.lower())
        if key in seen or name.startswith(("http", "@", "#")):
            continue
        seen.add(key)
        kinds = (kind.lower(),) if kind else ("item", "spell")
        out.append((kinds, name))
        if len(out) >= MAX_LINKS_PER_MESSAGE:
            break
    return out


def linked_text(content: str, found: dict[tuple[str, str], Entity]) -> str:
    """Turn the [Name]s we found into Wowhead links, leave everything else."""
    def sub(m: re.Match) -> str:
        e = found.get(((m.group(1) or "").lower(), m.group(2).strip().lower()))
        if not e:
            return m.group(0)
        # [\[Peacebloom\]](<url>): shows "[Peacebloom]" as a link, no extra preview
        return "[\\[" + e.name + "\\]](<" + e.url + ">)"
    return BRACKETS.sub(sub, content)


async def _webhook_for(bot, channel) -> discord.Webhook | None:
    cache = bot.__dict__.setdefault("_link_webhooks", {})
    if channel.id in cache:
        return cache[channel.id]
    hook = None
    try:
        for h in await channel.webhooks():
            if h.user and bot.user and h.user.id == bot.user.id and h.token:
                hook = h
                break
        if hook is None:
            hook = await channel.create_webhook(name="PB Guild Tools item links")
    except discord.HTTPException as e:
        log.warning("No webhook in #%s (%s): give the bot Manage Webhooks to repost item links. "
                    "Replying with cards instead.", getattr(channel, "name", "?"), e)
    cache[channel.id] = hook
    return hook


async def handle_link_message(bot, message: discord.Message, repost: bool = True) -> bool:
    """[Item Name] links. Returns True if it reposted or replied."""
    requests = find_link_requests(message.content)
    if not requests:
        return False
    found: dict[tuple[str, str], Entity] = {}
    embeds = []
    for kinds, name in requests:
        try:
            entity = await bot.wowhead.find(name, kinds, exact=True)
        except Exception:
            log.exception("Wowhead lookup failed")
            entity = None
        if entity:
            explicit = kinds[0] if len(kinds) == 1 else ""
            found[(explicit, name.lower())] = entity
            embeds.append(entity_embed(entity, compact=True))
    if not embeds:
        return False

    if repost and await _repost(bot, message, found, embeds):
        return True
    reply = await message.reply(embeds=embeds, mention_author=False, allowed_mentions=NO_PINGS)
    link_replies[message.id] = reply.id
    while len(link_replies) > MAX_REMEMBERED:
        link_replies.pop(next(iter(link_replies)))
    return True


async def _repost(bot, message: discord.Message, found, embeds) -> bool:
    """Replace the message with the same text and links, as the author."""
    if message.attachments or message.stickers or message.reference or message.poll:
        log.info("Item link in #%s: replying instead of reposting (attachment or reply)",
                 getattr(message.channel, "name", "?"))
        return False
    text = linked_text(message.content, found)
    if len(text) > 2000:
        return False
    channel, thread = message.channel, discord.utils.MISSING
    if isinstance(channel, discord.Thread):
        channel, thread = channel.parent, message.channel
    if not isinstance(channel, (discord.TextChannel, discord.ForumChannel)):
        return False
    hook = await _webhook_for(bot, channel)
    if hook is None:
        return False
    try:
        await hook.send(text, username=message.author.display_name[:80],
                        avatar_url=message.author.display_avatar.url, embeds=embeds,
                        allowed_mentions=NO_PINGS, thread=thread)
    except discord.HTTPException as e:
        log.warning("Repost failed in #%s: %s", getattr(channel, "name", "?"), e)
        return False
    try:
        await message.delete()
    except discord.HTTPException:
        log.warning("Reposted an item link but couldn't delete the original in #%s "
                    "(the bot needs Manage Messages there).", getattr(channel, "name", "?"))
    return True
