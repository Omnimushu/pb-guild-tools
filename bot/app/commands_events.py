"""/event list, and posting events made in game.

Events, raids and signups live in game (the addons share them with each other);
Discord can't send anything into the game, so it shows them but doesn't change
them. Old event posts still have Sign up buttons: they point people to the game."""
from __future__ import annotations

import logging
import time
from typing import TYPE_CHECKING

import discord
from discord import app_commands

from . import events

if TYPE_CHECKING:
    from .bot import PBGuildToolsBot

log = logging.getLogger("guildlink.events")
NO_PINGS = discord.AllowedMentions.none()


def is_officer(interaction: discord.Interaction) -> bool:
    perms = getattr(interaction.user, "guild_permissions", None)
    return bool(perms and perms.manage_guild)


def event_embed(bot: "PBGuildToolsBot", ev) -> discord.Embed:
    cancelled = ev["status"] != "open"
    raid = events.is_raid(ev)
    title = ("⚔️ " if raid else "") + ev["title"]
    embed = discord.Embed(
        title=("~~" + title + "~~ (cancelled)") if cancelled else title,
        description=ev["description"] or None,
        color=discord.Color.dark_grey() if cancelled else (discord.Color.purple() if raid else discord.Color.orange()))
    embed.add_field(name="When", inline=False,
                    value=f"<t:{ev['starts_at']}:F> (<t:{ev['starts_at']}:R>)")
    su = events.signups(bot.db, ev["server_id"], ev["id"])
    if raid:
        going = su["yes"]
        roles = {r: sum(1 for s in going if s["role"] == r) for r in events.ROLES}
        accepted = sum(1 for s in going if s["roster"] == "in")
        info = ["Raid" + (" ({})".format(ev["size"]) if ev["size"] else "")]
        if ev["team"]:
            info.append(f"Team: **{ev['team']}**")
        info.append(" ".join(f"{events.ROLE_EMOJI[r]} {roles[r]}" for r in events.ROLES))
        info.append(f"Accepted: {accepted}" + (f"/{ev['size']}" if ev["size"] else ""))
        embed.add_field(name="Raid", value=" · ".join(info), inline=False)
    for status in events.STATUSES:
        people = []
        for s in su[status]:
            if s["user_id"]:
                text = f"<@{s['user_id']}>" + (f" ({s['name']})" if s["name"] else "")
            else:
                text = s["name"] or "?"
            if raid and s["role"]:
                text = events.ROLE_EMOJI[s["role"]] + " " + text
            if raid and s["roster"] == "in":
                text += " ✅"
            elif raid and s["roster"] == "out":
                text += " (bench)"
            people.append(text)
        value = "\n".join(people)
        if len(value) > 1000:
            value = value[:990].rsplit("\n", 1)[0] + "\n…"
        embed.add_field(name=f"{events.LABELS[status]} ({len(people)})", value=value or "—", inline=True)
    footer = "Sign up in game: /pbgt → Events"
    if ev["created_char"]:
        footer += f" · made in game by {ev['created_char'].rsplit('-', 1)[0]}"
    if ev["on_calendar"]:
        footer += " · on the in-game calendar"
    embed.set_footer(text=footer)
    return embed


async def post_new_event(bot: "PBGuildToolsBot", event_id: int) -> None:
    """An event made in game: post it in the events channel (else the announce channel)."""
    ev = events.get(bot.db, event_id)
    if not ev or ev["message_id"]:
        return
    s = bot.db.server(ev["server_id"])
    channel = bot.get_channel(s["events_channel_id"] or s["announce_channel_id"] or 0)
    if channel is None:
        log.info("Event %s made in game, but no events/announce channel is set", event_id)
        return
    try:
        msg = await channel.send(embed=event_embed(bot, ev), allowed_mentions=NO_PINGS)
    except discord.HTTPException as e:
        log.warning("Couldn't post event %s: %s", event_id, e)
        return
    bot.db.run("UPDATE events SET channel_id = ?, message_id = ? WHERE id = ?", (msg.channel.id, msg.id, event_id))
    if s["announce_channel_id"] and s["announce_channel_id"] != msg.channel.id:
        from .commands_officer import announce
        word = "raid" if events.is_raid(ev) else "event"
        await announce(bot, ev["server_id"], f"📅 **New {word}: {ev['title']}** — <t:{ev['starts_at']}:F> "
                                             f"(<t:{ev['starts_at']}:R>). {msg.jump_url} · sign up in game with /pbgt.")


async def refresh_event(bot: "PBGuildToolsBot", event_id: int) -> None:
    ev = events.get(bot.db, event_id)
    if not ev or not ev["channel_id"] or not ev["message_id"]:
        return
    channel = bot.get_channel(ev["channel_id"])
    if channel is None:
        return
    try:
        msg = channel.get_partial_message(ev["message_id"])
        await msg.edit(embed=event_embed(bot, ev), view=None)     # old posts lose their buttons
    except discord.HTTPException as e:
        log.warning("Couldn't update event %s: %s", event_id, e)


class EventView(discord.ui.View):
    """Buttons on event posts from before 1.0.1. Signups happen in game now."""

    def __init__(self, bot: "PBGuildToolsBot"):
        super().__init__(timeout=None)
        self.bot = bot

    async def _set(self, interaction: discord.Interaction, status: str):
        await interaction.response.send_message(
            "Sign up in game: type `/pbgt` and open **Events** (or **Raids**). Discord shows the signups "
            "but can't send them into the game.", ephemeral=True)

    @discord.ui.button(label="Sign up", emoji="✅", style=discord.ButtonStyle.success, custom_id="gl:ev:yes")
    async def yes(self, interaction: discord.Interaction, _button: discord.ui.Button):
        await self._set(interaction, "yes")

    @discord.ui.button(label="Tentative", emoji="❔", style=discord.ButtonStyle.secondary, custom_id="gl:ev:maybe")
    async def maybe(self, interaction: discord.Interaction, _button: discord.ui.Button):
        await self._set(interaction, "maybe")

    @discord.ui.button(label="Decline", emoji="❌", style=discord.ButtonStyle.danger, custom_id="gl:ev:no")
    async def no(self, interaction: discord.Interaction, _button: discord.ui.Button):
        await self._set(interaction, "no")


def register(bot: "PBGuildToolsBot") -> None:
    db = bot.db
    group = app_commands.Group(name="event", description="Guild events with signups", guild_only=True)

    @group.command(name="list", description="Upcoming events")
    async def list_(interaction: discord.Interaction):
        rows = events.upcoming(db, interaction.guild_id, int(time.time()))
        if not rows:
            await interaction.response.send_message("No upcoming events. Officers make them in game: /pbgt → Events → New event.",
                                                    ephemeral=True)
            return
        lines = []
        for ev in rows:
            su = events.signups(db, ev["server_id"], ev["id"])
            link = (f"https://discord.com/channels/{ev['server_id']}/{ev['channel_id']}/{ev['message_id']}"
                    if ev["message_id"] else None)
            title = f"[{ev['title']}](<{link}>)" if link else ev["title"]
            lines.append(f"**#{ev['id']}** {title} — <t:{ev['starts_at']}:F> · "
                         f"✅ {len(su['yes'])} ❔ {len(su['maybe'])}")
        await interaction.response.send_message("\n".join(lines)[:1990], ephemeral=True)

    bot.tree.add_command(group)
