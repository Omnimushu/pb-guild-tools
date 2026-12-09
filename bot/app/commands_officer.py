"""/dkp, /loot, /motd and /setup, plus announcements to the server's announce channel."""
from __future__ import annotations

import logging
import time
from typing import TYPE_CHECKING

import discord
from discord import app_commands

from . import fmt, reports
from .ingest import Event

if TYPE_CHECKING:
    from .bot import PBGuildToolsBot

log = logging.getLogger("guildlink.officer")
NO_PINGS = discord.AllowedMentions.none()
LEVEL_EVERY = 10          # announce level-ups at 10, 20, 30...


def is_officer(interaction: discord.Interaction) -> bool:
    perms = getattr(interaction.user, "guild_permissions", None)
    return bool(perms and perms.manage_guild)


def item_text(item_id, item_name) -> str:
    name = item_name or (f"item {item_id}" if item_id else "an item")
    return f"[{name}](<https://www.wowhead.com/forever/item={item_id}>)" if item_id else name


def user_targets(db, server_id: int, user_id: int) -> list[str]:
    """A member's DKP: their own, plus anything given to their characters before they linked."""
    return [reports.target_for_user(user_id)] + [
        f"c:{c['name']}" for c in db.user_characters(server_id, user_id) if c["name"]]


def balance(db, server_id: int, targets: list[str]) -> int:
    return sum(reports.dkp_balance(db, server_id, t) for t in targets)


# --- announcements -------------------------------------------------------------------
async def announce(bot: "PBGuildToolsBot", server_id: int, text: str) -> None:
    channel_id = bot.db.server(server_id)["announce_channel_id"]
    channel = bot.get_channel(channel_id) if channel_id else None
    if channel is None:
        return
    try:
        await channel.send(text, allowed_mentions=NO_PINGS)
    except discord.HTTPException as e:
        log.warning("Couldn't announce in %s: %s", channel_id, e)


async def audit(bot: "PBGuildToolsBot", server_id: int, text: str) -> None:
    """Admin-only log channel: DKP, loot, KoS and role changes, with who did it."""
    channel_id = bot.db.server(server_id)["audit_channel_id"]
    channel = bot.get_channel(channel_id) if channel_id else None
    if channel is None:
        return
    try:
        await channel.send(text[:2000], allowed_mentions=NO_PINGS)
    except discord.HTTPException as e:
        log.warning("Couldn't post in audit channel %s: %s", channel_id, e)


# Where each live event goes: everyone (announce) or admins (audit).
ANNOUNCE_KINDS = {"levelup"}
AUDIT_KINDS = {"loot", "dkp", "kos"}


def announcement_for(db, ev: Event) -> str | None:
    """Text to post for a live event, or None."""
    if ev.kind == "levelup":
        level = int(ev.reason or 0)
        if level and level % LEVEL_EVERY == 0:
            c = db.character(ev.server_id, ev.charkey)
            return f"🎉 **{c['name'] if c else ev.charkey}** reached level **{level}**!"
    elif ev.kind == "loot":
        row = db.one("SELECT * FROM loot WHERE id = ?", (ev.ref,))
        if row:
            by = row["by_charkey"].rsplit("-", 1)[0] if row["by_charkey"] else "?"
            cost = f" for **{row['cost']} DKP**" if row["cost"] else ""
            return f"💰 **{row['winner']}** received {item_text(row['item_id'], row['item_name'])}{cost} (awarded by {by})"
    elif ev.kind == "dkp" and ev.reason:
        return ("➕ " if not ev.reason.startswith("-") else "➖ ") + ev.reason
    elif ev.kind == "kos" and ev.reason:
        return ev.reason
    return None


async def post_event(bot: "PBGuildToolsBot", ev: Event) -> None:
    """Level-ups go to the announce channel; DKP, loot and KoS to the audit channel."""
    text = announcement_for(bot.db, ev)
    if not text:
        return
    if ev.kind in ANNOUNCE_KINDS:
        await announce(bot, ev.server_id, text)
    elif ev.kind in AUDIT_KINDS:
        await audit(bot, ev.server_id, text)


def register(bot: "PBGuildToolsBot") -> None:
    db, tree = bot.db, bot.tree

    async def character_autocomplete(interaction: discord.Interaction, current: str):
        return [app_commands.Choice(name=n[:100], value=n[:100])
                for n in reports.character_choices(db, interaction.guild_id, current)]

    # --- /dkp ------------------------------------------------------------------------
    dkp = app_commands.Group(name="dkp", description="DKP points", guild_only=True)

    @dkp.command(name="show", description="DKP for you, a member or a character")
    @app_commands.describe(member="A Discord member (default: you)", character="Or a character name")
    @app_commands.autocomplete(character=character_autocomplete)
    async def show(interaction: discord.Interaction, member: discord.Member | None = None,
                   character: str | None = None):
        sid = interaction.guild_id
        if character:
            target = reports.target_for_character(db, sid, character)
            who = reports.target_name(db, sid, target)
            targets = user_targets(db, sid, int(target[2:])) if target.startswith("u:") else [target]
        else:
            m = member or interaction.user
            who, targets = m.display_name, user_targets(db, sid, m.id)
        await interaction.response.send_message(f"**{who}**: {balance(db, sid, targets)} DKP", ephemeral=True)

    @dkp.command(name="standings", description="Everyone's DKP")
    async def standings(interaction: discord.Interaction):
        rows = reports.dkp_standings(db, interaction.guild_id, 50)
        if not rows:
            await interaction.response.send_message("No DKP yet.", ephemeral=True)
            return
        lines = [f"{i}. {reports.target_name(db, interaction.guild_id, r['target'])} — {r['dkp']}"
                 for i, r in enumerate(rows, 1)]
        await interaction.response.send_message("**DKP standings**\n" + "\n".join(lines)[:1900], ephemeral=True)

    async def change(interaction: discord.Interaction, sign: int, amount: int, reason: str | None,
                     member: discord.Member | None, character: str | None):
        if not is_officer(interaction):
            await interaction.response.send_message("Only officers (Manage Server) can change DKP.", ephemeral=True)
            return
        if not member and not character:
            await interaction.response.send_message("Pick a member or a character.", ephemeral=True)
            return
        sid = interaction.guild_id
        target = reports.target_for_user(member.id) if member else reports.target_for_character(db, sid, character)
        db.run("INSERT INTO dkp_ledger (server_id, target, amount, reason, by_name, at) VALUES (?,?,?,?,?,?)",
               (sid, target, sign * amount, (reason or "")[:200] or None, interaction.user.display_name,
                int(time.time())))
        who = member.display_name if member else reports.target_name(db, sid, target)
        targets = user_targets(db, sid, int(target[2:])) if target.startswith("u:") else [target]
        verb = "Awarded" if sign > 0 else "Deducted"
        now_dkp = balance(db, sid, targets)
        await interaction.response.send_message(
            f"{verb} **{amount} DKP** {'to' if sign > 0 else 'from'} **{who}**"
            + (f" ({reason})" if reason else "") + f". Now {now_dkp} DKP.",
            ephemeral=True)
        await audit(bot, sid, f"{'➕' if sign > 0 else '➖'} {sign * amount:+d} DKP to **{who}**"
                    + (f" ({reason})" if reason else "")
                    + f" — by {interaction.user.mention} in Discord · now {now_dkp}")
        await bot.feed.dkp_changed(sid, since=int(time.time()) - 5)

    @dkp.command(name="award", description="Officers: give DKP")
    @app_commands.describe(amount="How many points", reason="Why (e.g. raid attendance)",
                           member="A Discord member", character="Or a character name")
    @app_commands.autocomplete(character=character_autocomplete)
    async def award(interaction: discord.Interaction, amount: app_commands.Range[int, 1, 100000],
                    reason: str | None = None, member: discord.Member | None = None, character: str | None = None):
        await change(interaction, 1, amount, reason, member, character)

    @dkp.command(name="deduct", description="Officers: take DKP away")
    @app_commands.describe(amount="How many points", reason="Why",
                           member="A Discord member", character="Or a character name")
    @app_commands.autocomplete(character=character_autocomplete)
    async def deduct(interaction: discord.Interaction, amount: app_commands.Range[int, 1, 100000],
                     reason: str | None = None, member: discord.Member | None = None, character: str | None = None):
        await change(interaction, -1, amount, reason, member, character)

    tree.add_command(dkp)

    # --- /loot -----------------------------------------------------------------------
    loot = app_commands.Group(name="loot", description="Loot awarded in game", guild_only=True)

    @loot.command(name="recent", description="The latest loot awards")
    @app_commands.describe(count="How many (default 10)")
    async def recent(interaction: discord.Interaction, count: app_commands.Range[int, 1, 25] = 10):
        rows = db.q("SELECT * FROM loot WHERE server_id = ? ORDER BY at DESC, id DESC LIMIT ?",
                    (interaction.guild_id, count))
        if not rows:
            await interaction.response.send_message(
                "No loot awarded yet. Officers award it in game with `/pbgt award <name> <cost> [item]`.",
                ephemeral=True)
            return
        now = int(time.time())
        lines = [f"{fmt.ago(r['at'], now)} — **{r['winner']}**: {item_text(r['item_id'], r['item_name'])}"
                 + (f" ({r['cost']} DKP)" if r["cost"] else "") for r in rows]
        await interaction.response.send_message("\n".join(lines)[:1990], ephemeral=True)

    tree.add_command(loot)

    # --- /kos ------------------------------------------------------------------------
    kos = app_commands.Group(name="kos", description="Kill on Sight list and bounties", guild_only=True)

    @kos.command(name="list", description="Everyone on the Kill on Sight list, with open bounties")
    async def kos_list(interaction: discord.Interaction):
        sid = interaction.guild_id
        rows = db.q("SELECT * FROM kos WHERE server_id = ? ORDER BY updated_at DESC LIMIT 40", (sid,))
        if not rows:
            await interaction.response.send_message(
                "The KoS list is empty. Add enemy players in game: right-click their portrait → Add to KoS.",
                ephemeral=True)
            return
        lines = []
        for r in rows:
            total = sum(b["copper"] for b in db.q(
                "SELECT copper FROM kos_bounties WHERE server_id = ? AND nkey = ?", (sid, r["nkey"])))
            bits = [f"**{r['name']}**"]
            if r["level"]:
                bits.append(f"lvl {r['level']}")
            if r["class"]:
                bits.append(r["class"].title())
            if total:
                bits.append(f"💰 {fmt.money(total)}")
            elif r["claimed_by"]:
                bits.append(f"bounty claimed by {r['claimed_by']}")
            bits.append(f"{r['kills']} kills")
            if r["reason"]:
                bits.append(f"— {r['reason']}")
            lines.append(" · ".join(bits))
        embed = discord.Embed(title="☠️ Kill on Sight", description="\n".join(lines)[:4000], color=0xB0302A)
        await interaction.response.send_message(embed=embed)

    @kos.command(name="remove", description="Officers: take someone off the KoS list")
    @app_commands.describe(name="Their character name")
    async def kos_remove(interaction: discord.Interaction, name: str):
        if not is_officer(interaction):
            await interaction.response.send_message("Only officers (Manage Server) can do this.", ephemeral=True)
            return
        sid = interaction.guild_id
        nkey = "".join(ch for ch in name if ch not in " -").lower()
        cur = db.run("DELETE FROM kos WHERE server_id = ? AND nkey = ?", (sid, nkey))
        db.run("DELETE FROM kos_bounties WHERE server_id = ? AND nkey = ?", (sid, nkey))
        await interaction.response.send_message(
            f"Removed **{name}** from the KoS list." if cur.rowcount else f"**{name}** isn't on the KoS list.",
            ephemeral=True)
        if cur.rowcount:
            await audit(bot, sid, f"🕊️ **{name}** was taken off the KoS list by {interaction.user.mention} in Discord")
            await bot.feed.kos_removed(sid, name)

    tree.add_command(kos)

    # --- /motd -----------------------------------------------------------------------
    motd = app_commands.Group(name="motd", description="Guild message of the day", guild_only=True)

    @motd.command(name="set", description="Officers: set the message shown in game at login")
    @app_commands.describe(text="The message (max 255 characters, the game's limit)")
    async def motd_set(interaction: discord.Interaction, text: app_commands.Range[str, 1, 255]):
        if not is_officer(interaction):
            await interaction.response.send_message("Only officers (Manage Server) can set the MOTD.", ephemeral=True)
            return
        sid = interaction.guild_id
        db.server(sid)
        db.run("UPDATE servers SET motd = ?, motd_at = ?, motd_by = ? WHERE server_id = ?",
               (text, int(time.time()), interaction.user.display_name, sid))
        await interaction.response.send_message(
            "MOTD saved and sent to everyone online in game (others get it when they log in). An officer "
            "can make it the in-game guild MOTD with `/pbgt motd apply`.", ephemeral=True)
        await announce(bot, sid, f"📢 **Message of the day:** {text}")
        await bot.feed.motd(sid)

    @motd.command(name="show", description="The current message of the day")
    async def motd_show(interaction: discord.Interaction):
        s = db.server(interaction.guild_id)
        if not s["motd"]:
            await interaction.response.send_message("No MOTD set.", ephemeral=True)
            return
        await interaction.response.send_message(
            f"📢 {s['motd']}\n-# set by {s['motd_by'] or '?'} <t:{s['motd_at'] or 0}:R>", ephemeral=True)

    @motd.command(name="clear", description="Officers: remove the message of the day")
    async def motd_clear(interaction: discord.Interaction):
        if not is_officer(interaction):
            await interaction.response.send_message("Only officers (Manage Server) can clear the MOTD.",
                                                    ephemeral=True)
            return
        db.server(interaction.guild_id)
        db.run("UPDATE servers SET motd = NULL, motd_at = ?, motd_by = ? WHERE server_id = ?",
               (int(time.time()), interaction.user.display_name, interaction.guild_id))
        await interaction.response.send_message("MOTD cleared.", ephemeral=True)
        await bot.feed.motd(interaction.guild_id)

    tree.add_command(motd)

    # --- /setup ----------------------------------------------------------------------
    @tree.command(name="setup", description="Officers: channels, roles, time zone, who counts as an officer")
    @app_commands.describe(
        announce_channel="Where to post level-ups (every 10 levels), new events and MOTD changes",
        no_announcements="Turn announcements off",
        audit_channel="Admins-only log: DKP and loot changes, KoS list, role changes (and who did it)",
        no_audit="Turn the audit log off",
        member_role="Role for linked players in the guild (default: a role named 'Guild Member')",
        officer_role="Role for guild officers (default: a role named 'Officer')",
        welcome_dm="DM new Discord members a how-to (default on)",
        timezone="Your guild's time zone as hours from UTC, for /event times (e.g. 0, 1, -5, 5.5)",
        loot_rank="Highest guild rank that counts as officer: DKP, loot, Officer role (0 = Guild Master)",
        trade_channel="Channel where [Item Name] in a message becomes a Wowhead link (default: #trade)",
        events_channel="Where events and raids made in game are posted (default: the announce channel)")
    @app_commands.guild_only()
    @app_commands.default_permissions(manage_guild=True)
    async def setup(interaction: discord.Interaction, announce_channel: discord.TextChannel | None = None,
                    no_announcements: bool = False, audit_channel: discord.TextChannel | None = None,
                    no_audit: bool = False, member_role: discord.Role | None = None,
                    officer_role: discord.Role | None = None, welcome_dm: bool | None = None,
                    timezone: app_commands.Range[float, -12, 14] | None = None,
                    loot_rank: app_commands.Range[int, 0, 9] | None = None,
                    trade_channel: discord.TextChannel | None = None,
                    events_channel: discord.TextChannel | None = None):
        if not is_officer(interaction):
            await interaction.response.send_message("Only officers (Manage Server) can change settings.",
                                                    ephemeral=True)
            return
        sid = interaction.guild_id
        db.server(sid)
        if announce_channel is not None:
            db.run("UPDATE servers SET announce_channel_id = ? WHERE server_id = ?", (announce_channel.id, sid))
        if no_announcements:
            db.run("UPDATE servers SET announce_channel_id = NULL WHERE server_id = ?", (sid,))
        if timezone is not None:
            db.run("UPDATE servers SET tz_offset = ? WHERE server_id = ?", (timezone, sid))
        if loot_rank is not None:
            db.run("UPDATE servers SET loot_rank = ? WHERE server_id = ?", (loot_rank, sid))
        if trade_channel is not None:
            db.run("UPDATE servers SET trade_channel_id = ? WHERE server_id = ?", (trade_channel.id, sid))
        if events_channel is not None:
            db.run("UPDATE servers SET events_channel_id = ? WHERE server_id = ?", (events_channel.id, sid))
        if audit_channel is not None:
            db.run("UPDATE servers SET audit_channel_id = ? WHERE server_id = ?", (audit_channel.id, sid))
        if no_audit:
            db.run("UPDATE servers SET audit_channel_id = NULL WHERE server_id = ?", (sid,))
        if member_role is not None:
            db.run("UPDATE servers SET member_role_id = ? WHERE server_id = ?", (member_role.id, sid))
        if officer_role is not None:
            db.run("UPDATE servers SET officer_role_id = ? WHERE server_id = ?", (officer_role.id, sid))
        if welcome_dm is not None:
            db.run("UPDATE servers SET welcome_dm = ? WHERE server_id = ?", (int(welcome_dm), sid))
        s = db.server(sid)

        def ch(cid, default="off"):
            return f"<#{cid}>" if cid else default
        from . import roles
        m_role, o_role = roles.find_roles(db, interaction.guild)
        await interaction.response.send_message(
            f"**PB Guild Tools settings**\n"
            f"Announcements (level-ups, events, MOTD): {ch(s['announce_channel_id'])}\n"
            f"Audit log (DKP, loot, KoS, roles): {ch(s['audit_channel_id'])}\n"
            f"Member role: {m_role.mention if m_role else 'none found (make a role called Guild Member)'}\n"
            f"Officer role: {o_role.mention if o_role else 'none found (make a role called Officer)'} "
            f"(guild ranks 0–{s['loot_rank']})\n"
            f"Welcome DM: {'on' if s['welcome_dm'] else 'off'}\n"
            f"Time zone: UTC{s['tz_offset']:+g}\n"
            f"Item links: {ch(s['trade_channel_id'], '#trade')}\n"
            f"Events made in game: {ch(s['events_channel_id'], 'announce channel')}\n"
            f"LFG channel: {ch(s['lfg_channel_id'], 'any')}",
            ephemeral=True, allowed_mentions=NO_PINGS)
        if member_role is not None or officer_role is not None or loot_rank is not None:
            await roles.sync_guild(bot, interaction.guild)
        if loot_rank is not None:
            await bot.feed.loot_rank(sid)

    # --- /brand ----------------------------------------------------------------------
    @tree.command(name="brand", description="Officers: the bot's name, picture and banner in this server only")
    @app_commands.describe(
        name="The bot's name here, e.g. your guild name",
        icon="Square picture (PNG, JPG, GIF or WEBP), e.g. your guild logo",
        banner="Wide picture shown on the bot's profile (optional)",
        about="Short 'About me' text on the bot's profile (optional)",
        reset="Go back to the default name and picture")
    @app_commands.guild_only()
    @app_commands.default_permissions(manage_guild=True)
    async def brand(interaction: discord.Interaction, name: app_commands.Range[str, 1, 32] | None = None,
                    icon: discord.Attachment | None = None, banner: discord.Attachment | None = None,
                    about: app_commands.Range[str, 1, 190] | None = None, reset: bool = False):
        if not is_officer(interaction):
            await interaction.response.send_message("Only officers (Manage Server) can change this.", ephemeral=True)
            return
        changes: dict = {}
        if reset:
            changes = {"nick": None, "avatar": None, "banner": None, "bio": None}
        else:
            for att, key in ((icon, "avatar"), (banner, "banner")):
                if att is None:
                    continue
                if not (att.content_type or "").startswith("image/") or att.size > 8 * 1024 * 1024:
                    await interaction.response.send_message(
                        f"The {'icon' if key == 'avatar' else 'banner'} must be an image under 8 MB.", ephemeral=True)
                    return
                changes[key] = await att.read()
            if name is not None:
                changes["nick"] = name
            if about is not None:
                changes["bio"] = about
        if not changes:
            await interaction.response.send_message(
                "Give a `name`, `icon`, `banner` or `about` (or `reset`). Example: `/brand name:Purple Dawn "
                "icon:<your logo>`", ephemeral=True)
            return
        await interaction.response.defer(ephemeral=True)
        try:
            await interaction.guild.me.edit(**changes, reason=f"/brand by {interaction.user}")
        except discord.Forbidden:
            await interaction.followup.send(
                "Discord didn't allow that. For the name, give my role **Change Nickname**.", ephemeral=True)
            return
        except discord.HTTPException as e:
            await interaction.followup.send(
                f"Discord refused the change ({e.text or e.status}). Pictures can only be changed a few times "
                "per hour; try again later.", ephemeral=True)
            return
        done = "Back to the default look." if reset else "Updated: " + ", ".join(
            {"nick": "name", "avatar": "icon", "banner": "banner", "bio": "about text"}[k] for k in changes) + "."
        await interaction.followup.send(done + " This only changes how I look in this server.", ephemeral=True)
        await audit(bot, interaction.guild_id, f"🎨 {interaction.user.mention} changed the bot's look: "
                                               + ("reset" if reset else ", ".join(changes)))
