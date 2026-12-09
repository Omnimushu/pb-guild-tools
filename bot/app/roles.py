"""Discord roles that follow the guild: linked players in the guild get the
member role, officers (guild rank 0..loot_rank) also get the officer role, and
both are taken away when none of a player's characters are in the guild any more.

Only Discord users with at least one linked character are touched, so people
who never linked (and roles given by hand to them) are left alone."""
from __future__ import annotations

import logging
from collections import Counter
from typing import TYPE_CHECKING

import discord

if TYPE_CHECKING:
    from .bot import PBGuildToolsBot
    from .db import Database

log = logging.getLogger("guildlink.roles")

MEMBER_NAMES = ("guild member", "guild members", "member", "members")
OFFICER_NAMES = ("officer", "officers", "guild officer", "guild officers")


def guild_name(db: "Database", server_id: int) -> str | None:
    """The in-game guild this Discord server belongs to: the guild most of the
    roster's (or, without a roster, the linked) characters report."""
    rows = db.q("""SELECT c.guild FROM characters c JOIN roster r
                   ON r.server_id = c.server_id AND lower(r.name) = lower(c.name)
                   WHERE c.server_id = ? AND c.guild IS NOT NULL""", (server_id,))
    if not rows:
        rows = db.q("SELECT guild FROM characters WHERE server_id = ? AND guild IS NOT NULL "
                    "AND user_id IS NOT NULL", (server_id,))
    counts = Counter(r["guild"] for r in rows)
    return counts.most_common(1)[0][0] if counts else None


def desired(db: "Database", server_id: int) -> dict[int, str | None] | None:
    """{discord user id: "officer" | "member" | None} for every linked user, or
    None when we know nothing about the guild yet (then nobody is changed)."""
    top = db.server(server_id)["loot_rank"]
    roster = {r["name"].lower(): r for r in db.q("SELECT * FROM roster WHERE server_id = ?", (server_id,))}
    roster_at = max((r["updated_at"] or 0 for r in roster.values()), default=0)
    gname = guild_name(db, server_id)
    if not roster and not gname:
        return None
    out: dict[int, str | None] = {}
    for c in db.q("SELECT * FROM characters WHERE server_id = ? AND user_id IS NOT NULL", (server_id,)):
        uid = c["user_id"]
        out.setdefault(uid, None)
        r = roster.get((c["name"] or "").lower())
        if r is not None:
            rank = r["rank_index"] if r["rank_index"] is not None else c["rank_index"]
        elif gname and c["guild"] == gname and (c["last_seen"] or 0) > roster_at:
            rank = c["rank_index"]   # joined since the last roster update
        else:
            continue                 # not in the guild
        level = "officer" if rank is not None and rank <= top else "member"
        if out[uid] != "officer":
            out[uid] = level
    return out


def find_roles(db: "Database", guild: discord.Guild) -> tuple[discord.Role | None, discord.Role | None]:
    """(member role, officer role): the ones chosen in /setup, else by name."""
    s = db.server(guild.id)

    def pick(role_id, names):
        if role_id:
            return guild.get_role(role_id)
        for name in names:
            role = discord.utils.find(lambda r: r.name.lower() == name, guild.roles)
            if role:
                return role
        return None
    return pick(s["member_role_id"], MEMBER_NAMES), pick(s["officer_role_id"], OFFICER_NAMES)


_warned: set[tuple[int, int]] = set()


def _can_manage(guild: discord.Guild, role: discord.Role) -> bool:
    me = guild.me
    return bool(me and me.guild_permissions.manage_roles and role < me.top_role and not role.managed)


async def sync_guild(bot: "PBGuildToolsBot", guild: discord.Guild, only: set[int] | None = None) -> list[str]:
    """Adds/removes the roles; returns audit lines describing what changed."""
    from .commands_officer import audit
    db = bot.db
    want_by_user = desired(db, guild.id)
    if want_by_user is None:
        return []
    member_role, officer_role = find_roles(db, guild)
    managed = [r for r in (member_role, officer_role) if r is not None]
    usable = []
    for role in managed:
        if _can_manage(guild, role):
            usable.append(role)
        elif (guild.id, role.id) not in _warned:
            _warned.add((guild.id, role.id))
            note = (f"⚠️ I can't give out the **{role.name}** role. Give me **Manage Roles** and drag my role "
                    f"above **{role.name}** in Server Settings → Roles.")
            log.warning("%s: %s", guild.name, note)
            await audit(bot, guild.id, note)
    lines = []
    for uid, level in want_by_user.items():
        if only is not None and uid not in only:
            continue
        m = guild.get_member(uid)
        if m is None:
            continue
        want = set()
        if level and member_role:
            want.add(member_role)
        if level == "officer" and officer_role:
            want.add(officer_role)
        add = [r for r in usable if r in want and r not in m.roles]
        remove = [r for r in usable if r not in want and r in m.roles]
        try:
            if add:
                await m.add_roles(*add, reason="PB Guild Tools: in the guild")
            if remove:
                await m.remove_roles(*remove, reason="PB Guild Tools: not in the guild / rank changed")
        except discord.HTTPException as e:
            log.warning("Role change for %s failed: %s", m, e)
            continue
        if add:
            lines.append(f"🎭 {m.mention} got **{', '.join(r.name for r in add)}**")
        if remove:
            lines.append(f"🎭 {m.mention} lost **{', '.join(r.name for r in remove)}**"
                         + ("" if level else " (no linked character in the guild)"))
    for line in lines:
        await audit(bot, guild.id, line)
    return lines
