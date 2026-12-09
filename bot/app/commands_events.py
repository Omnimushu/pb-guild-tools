"""/event create|list|cancel, and the Sign up / Tentative / Decline buttons."""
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
    footer = f"Event #{ev['id']} · in game: /pbgt"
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
        msg = await channel.send(embed=event_embed(bot, ev), view=EventView(bot), allowed_mentions=NO_PINGS)
    except discord.HTTPException as e:
        log.warning("Couldn't post event %s: %s", event_id, e)
        return
    bot.db.run("UPDATE events SET channel_id = ?, message_id = ? WHERE id = ?", (msg.channel.id, msg.id, event_id))
    if s["announce_channel_id"] and s["announce_channel_id"] != msg.channel.id:
        from .commands_officer import announce
        word = "raid" if events.is_raid(ev) else "event"
        await announce(bot, ev["server_id"], f"📅 **New {word}: {ev['title']}** — <t:{ev['starts_at']}:F> "
                                             f"(<t:{ev['starts_at']}:R>). Sign up: {msg.jump_url} or in game.")


async def refresh_event(bot: "PBGuildToolsBot", event_id: int) -> None:
    ev = events.get(bot.db, event_id)
    if ev:
        try:
            await bot.feed.events_changed(ev["server_id"], [event_id])     # tell the game too
        except Exception:
            log.exception("Couldn't send event %s to the game", event_id)
    if not ev or not ev["channel_id"] or not ev["message_id"]:
        return
    channel = bot.get_channel(ev["channel_id"])
    if channel is None:
        return
    try:
        msg = channel.get_partial_message(ev["message_id"])
        await msg.edit(embed=event_embed(bot, ev), view=EventView(bot) if ev["status"] == "open" else None)
    except discord.HTTPException as e:
        log.warning("Couldn't update event %s: %s", event_id, e)


class EventView(discord.ui.View):
    """Persistent: the event is found from the message id after restarts."""

    def __init__(self, bot: "PBGuildToolsBot"):
        super().__init__(timeout=None)
        self.bot = bot

    async def _set(self, interaction: discord.Interaction, status: str):
        ev = events.by_message(self.bot.db, interaction.message.id) if interaction.message else None
        if not ev or ev["status"] != "open":
            await interaction.response.send_message("This event is closed.", ephemeral=True)
            return
        events.set_signup(self.bot.db, ev["id"], status, int(time.time()), user_id=interaction.user.id)
        self.bot.db.conn.commit()
        await interaction.response.edit_message(embed=event_embed(self.bot, ev))
        await self.bot.feed.events_changed(ev["server_id"], [ev["id"]])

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

    @group.command(name="create", description="Officers: post an event with Sign up / Tentative / Decline buttons")
    @app_commands.describe(title="What's happening (e.g. Deadmines run)",
                           when="Server time: 2026-12-24 20:00, 24/12 20:00, today 8pm, friday 19:30",
                           description="Details: meeting point, level range, what to bring",
                           raid="A raid: members pick a role and officers accept or bench them (in game)",
                           size="Raid size", team="Raid team, e.g. Team A")
    @app_commands.choices(size=[app_commands.Choice(name=str(n), value=n) for n in events.SIZES if n])
    async def create(interaction: discord.Interaction, title: app_commands.Range[str, 1, 100], when: str,
                     description: app_commands.Range[str, 0, 1000] | None = None, raid: bool = False,
                     size: int | None = None, team: app_commands.Range[str, 1, 24] | None = None):
        sid, now = interaction.guild_id, int(time.time())
        tz = db.server(sid)["tz_offset"]
        try:
            starts = events.parse_when(when, tz, now)
        except ValueError as e:
            await interaction.response.send_message(f"⚠️ {e}", ephemeral=True)
            return
        if starts < now - 60:
            await interaction.response.send_message(
                f"⚠️ That's in the past (<t:{starts}:F>). Server time zone is UTC{tz:+g}; "
                "officers can change it with /setup.", ephemeral=True)
            return
        if not is_officer(interaction):
            await interaction.response.send_message("Only officers can create events and raids.", ephemeral=True)
            return
        event_id = events.create(db, sid, title, description, starts, interaction.user.id,
                                 kind="raid" if raid else "event", size=size or 0, team=team)
        ev = events.get(db, event_id)
        await interaction.response.send_message(embed=event_embed(bot, ev), view=EventView(bot),
                                                allowed_mentions=NO_PINGS)
        msg = await interaction.original_response()
        db.run("UPDATE events SET channel_id = ?, message_id = ? WHERE id = ?",
               (msg.channel.id, msg.id, event_id))
        await bot.feed.events_changed(sid, [event_id])
        if db.server(sid)["announce_channel_id"] != msg.channel.id:
            from .commands_officer import announce
            await announce(bot, sid, f"📅 **New event: {title}** — <t:{starts}:F> (<t:{starts}:R>). "
                                     f"Sign up here: {msg.jump_url} or in game with `/pbgt`.")

    @group.command(name="list", description="Upcoming events")
    async def list_(interaction: discord.Interaction):
        rows = events.upcoming(db, interaction.guild_id, int(time.time()))
        if not rows:
            await interaction.response.send_message("No upcoming events. Officers make them with /event create.",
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

    async def event_autocomplete(interaction: discord.Interaction, current: str):
        rows = events.upcoming(db, interaction.guild_id, int(time.time()), limit=25)
        return [app_commands.Choice(name=f"#{e['id']} {e['title']}"[:100], value=e["id"]) for e in rows
                if current.lower() in f"#{e['id']} {e['title']}".lower()][:25]

    @group.command(name="cancel", description="Cancel an event (its creator or officers)")
    @app_commands.describe(event="Which event")
    @app_commands.autocomplete(event=event_autocomplete)
    async def cancel(interaction: discord.Interaction, event: int):
        ev = events.get(db, event)
        if not ev or ev["server_id"] != interaction.guild_id:
            await interaction.response.send_message("I can't find that event.", ephemeral=True)
            return
        if ev["created_by"] != interaction.user.id and not is_officer(interaction):
            await interaction.response.send_message("Only the event's creator or officers can cancel it.",
                                                    ephemeral=True)
            return
        db.run("UPDATE events SET status = 'cancelled' WHERE id = ?", (event,))
        await interaction.response.send_message(f"Cancelled **{ev['title']}**.", ephemeral=True)
        await refresh_event(bot, event)

    bot.tree.add_command(group)
