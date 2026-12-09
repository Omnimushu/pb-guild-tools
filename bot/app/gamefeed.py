"""Discord -> game, without the sync app.

The bot posts short "[GL1]B..." lines in the Discord channel that's linked to
the guild's "Guild Discord" chat. Blizzard copies them into the game, where
the addon reads them, saves the data and hides the lines. The bot deletes its
lines from Discord a little later.

Messages (all carry v=<data version>, which only goes up):
  BEV    one upcoming event: id, t=title, at, d=description, y/m/no=names (~-joined);
         k=raid, sz=size, tm=team, cal=1 (on the in-game calendar), by=creator, n=game nonce,
         r=name^t|h|d roles, a=accepted names, b=bench names
  BEVX   event id is gone (cancelled or over)
  BDKS   every DKP standing: d=name^dkp^char,char~...   (replaces the list)
  BDKU   some DKP standings changed (same format, merged)
  BMOTD  t=text, at, by (empty t = cleared)
  BLR    r=highest guild rank that counts as officer
  BKOSX  n=name taken off the KoS list in Discord
  BSNAP  end of a full update: lr, ev=ids of every upcoming event, d=data id (when it
         changes, the bot's data started empty: addons send everything again)

Long messages are split: "[GL1]>id/i/n>piece" (the addon joins the pieces).
Members ask for a catch-up at login with SYNC;v=<their version>; requests that
arrive close together share one update.
"""
from __future__ import annotations

import asyncio
import logging
import secrets
import time
from typing import TYPE_CHECKING

import discord

from . import events, reports

if TYPE_CHECKING:
    from .bot import PBGuildToolsBot
    from .db import Database

log = logging.getLogger("guildlink.feed")

TAG = "[GL1]"
MAX_LINE = 240            # characters per Discord message / game chat line
PIECE = 200
DELETE_AFTER = 20         # seconds a line stays in Discord (long enough for Blizzard to copy it)
SNAPSHOT_GAP = 60         # at most one full update per server per minute
NO_PINGS = discord.AllowedMentions.none()


# --- encoding (same rules as the addon's ns.Encode / ns.Pack) --------------------------
def clean(v) -> str:
    s = "" if v is None else str(v)
    s = s.replace("|", "/")
    for ch in ";=\r\n":
        s = s.replace(ch, " ")
    return s.strip()


def pack(*values) -> str:
    return "^".join(clean(v).replace("^", " ").replace("~", " ") for v in values)


def names(lst) -> str:
    return "~".join(clean(n).replace("~", " ") for n in lst if n)


def encode(kind: str, fields: dict) -> str:
    parts = [kind] + [f"{clean(k)}={clean(fields[k])}" for k in sorted(fields) if fields[k] is not None]
    return ";".join(parts)


def lines(payload: str) -> list[str]:
    """One message per line; long payloads are split into pieces. Discord trims
    spaces at the ends of a message, so pieces never start or end with one."""
    if len(TAG) + len(payload) <= MAX_LINE:
        return [TAG + payload]
    pieces, i = [], 0
    while i < len(payload):
        j = min(i + PIECE, len(payload))
        while j < len(payload) and j > i + 1 and (payload[j - 1] == " " or payload[j] == " "):
            j -= 1
        pieces.append(payload[i:j])
        i = j
    mid = secrets.token_hex(2)
    return [f"{TAG}>{mid}/{n}/{len(pieces)}>{p}" for n, p in enumerate(pieces, 1)]


# --- what to send ------------------------------------------------------------------------
def bump(db: "Database", server_id: int, now: int | None = None) -> int:
    """New data version for this server."""
    now = int(time.time()) if now is None else now
    old = db.server(server_id)["feed_v"] or 0
    v = max(old + 1, now)
    db.run("UPDATE servers SET feed_v = ? WHERE server_id = ?", (v, server_id))
    return v


def version(db: "Database", server_id: int) -> int:
    return db.server(server_id)["feed_v"] or 0


def event_payload(db, server_id: int, ev, v: int, member_name=lambda _uid: None) -> str:
    if ev is None or ev["status"] != "open" or ev["starts_at"] < int(time.time()) - events.KEEP_AFTER_START:
        return encode("BEVX", {"id": ev["id"] if ev else 0, "v": v})
    su = events.signups(db, server_id, ev["id"])

    def name(r):
        return r["name"] or member_name(r["user_id"]) or "?"

    def who(rows):
        return names(name(r) for r in rows)
    everyone = su["yes"] + su["maybe"] + su["no"]
    by = None
    if ev["created_char"]:
        c = db.character(server_id, ev["created_char"])
        by = c["name"] if c and c["name"] else ev["created_char"].rsplit("-", 1)[0]
    elif ev["created_by"]:
        by = member_name(ev["created_by"])
    return encode("BEV", {
        "id": ev["id"], "t": ev["title"], "at": ev["starts_at"], "d": (ev["description"] or "")[:150],
        "y": who(su["yes"]), "m": who(su["maybe"]), "no": who(su["no"]), "v": v,
        "k": "raid" if events.is_raid(ev) else None, "sz": ev["size"] or None, "tm": ev["team"],
        "cal": 1 if ev["on_calendar"] else None, "by": by, "n": ev["nonce"],
        # raids: roles (name^t|h|d), accepted and bench names
        "r": "~".join(pack(name(r), r["role"][0]) for r in everyone if r["role"]) or None,
        "a": names(name(r) for r in everyone if r["roster"] == "in") or None,
        "b": names(name(r) for r in everyone if r["roster"] == "out") or None,
    })


def dkp_rows(db, server_id: int, targets: set[str] | None = None, member_name=lambda _uid: None) -> list[str]:
    rows = []
    for r in reports.dkp_standings(db, server_id, reports.MAX_DKP):
        if targets is not None and r["target"] not in targets:
            continue
        chars = []
        kind, _, value = r["target"].partition(":")
        if kind == "u" and value.isdigit():
            chars = [c["name"] for c in db.user_characters(server_id, int(value)) if c["name"]]
        rows.append(pack(reports.target_name(db, server_id, r["target"], member_name), r["dkp"],
                         ",".join(chars)))
    return rows


def motd_payload(db, server_id: int, v: int) -> str:
    s = db.server(server_id)
    return encode("BMOTD", {"t": (s["motd"] or "")[:255], "at": s["motd_at"] or 0, "by": s["motd_by"] or "", "v": v})


def snapshot(db, server_id: int, member_name=lambda _uid: None) -> list[str]:
    v = version(db, server_id) or bump(db, server_id)
    out = []
    ids = []
    for ev in events.upcoming(db, server_id, int(time.time())):
        ids.append(str(ev["id"]))
        out.append(event_payload(db, server_id, ev, v, member_name))
    out.append(encode("BDKS", {"d": "~".join(dkp_rows(db, server_id, None, member_name)), "v": v}))
    out.append(motd_payload(db, server_id, v))
    s = db.server(server_id)
    out.append(encode("BSNAP", {"lr": s["loot_rank"], "ev": ",".join(ids), "d": s["data_id"], "v": v}))
    return out


# --- posting -----------------------------------------------------------------------------
NOT_AUTHORIZED = 20062   # "This action requires an application to be authorized by the user"
class Feed:
    def __init__(self, bot: "PBGuildToolsBot"):
        self.bot = bot
        self.db = bot.db
        self._locks: dict[int, asyncio.Lock] = {}
        self._last_snapshot: dict[int, float] = {}
        self._snapshot_due: set[int] = set()
        self._use_webhook: set[int] = set()
        self._blocked_until: dict[int, float] = {}
        self._hooks: dict[int, object] = {}

    def _member_name(self, server_id: int):
        guild = self.bot.get_guild(server_id)

        def name(uid):
            m = guild.get_member(uid) if guild and uid else None
            return m.display_name if m else None
        return name

    def channel(self, server_id: int):
        row = self.db.one("SELECT channel_id FROM game_channels WHERE server_id = ? ORDER BY last_seen DESC LIMIT 1",
                          (server_id,))
        return self.bot.get_channel(row["channel_id"]) if row else None

    async def post(self, server_id: int, payloads: list[str]) -> bool:
        channel = self.channel(server_id)
        if channel is None:
            return False            # we haven't seen the game-linked channel yet
        if time.monotonic() < self._blocked_until.get(server_id, 0):
            return False            # Discord refuses both ways right now; tried recently
        lock = self._locks.setdefault(server_id, asyncio.Lock())
        log.info("Posting %s to the game in #%s", ", ".join(p.split(";", 1)[0] for p in payloads),
                 getattr(channel, "name", "?"))
        async with lock:
            for payload in payloads:
                for line in lines(payload):
                    msg = await self._send(server_id, channel, line)
                    if msg is None:
                        return False
                    asyncio.get_running_loop().create_task(self._delete_later(msg))
        return True

    async def _send(self, server_id: int, channel, line: str):
        """One line, as the bot, or through a webhook where Discord only lets
        accounts linked to the game post as themselves (error 20062)."""
        if server_id not in self._use_webhook:
            try:
                return await channel.send(line, allowed_mentions=NO_PINGS)
            except discord.HTTPException as e:
                if getattr(e, "code", None) != NOT_AUTHORIZED:
                    log.warning("Couldn't post game data in %s: %s", channel, e)
                    return None
                log.info("Discord won't let the bot post in #%s (it's linked to the game); "
                         "trying a webhook", getattr(channel, "name", "?"))
                self._use_webhook.add(server_id)
        hook = await self._webhook(channel)
        if hook is None:                    # no permission yet: check again in a few minutes
            self._blocked_until[server_id] = time.monotonic() + 300
            return None
        if hook is not None:
            try:
                return await hook.send(line, username=self.bot.user.display_name if self.bot.user else "PB Guild Tools",
                                       allowed_mentions=NO_PINGS, wait=True)
            except discord.HTTPException as e:
                log.warning("The webhook can't post in #%s either: %s. Data from Discord can't reach "
                            "the game through this channel; trying again in an hour.",
                            getattr(channel, "name", "?"), e)
        self._blocked_until[server_id] = time.monotonic() + 3600
        self._use_webhook.discard(server_id)
        return None

    async def _webhook(self, channel):
        if channel.id in self._hooks:
            return self._hooks[channel.id]
        hook = None
        try:
            for h in await channel.webhooks():
                if h.user and self.bot.user and h.user.id == self.bot.user.id and h.token:
                    hook = h
                    break
            if hook is None:
                hook = await channel.create_webhook(name="PB Guild Tools")
        except discord.HTTPException as e:
            log.warning("No webhook in #%s (%s): give the bot Manage Webhooks.", getattr(channel, "name", "?"), e)
        if hook is not None:
            self._hooks[channel.id] = hook      # a missing one is looked for again next time
        return hook

    @staticmethod
    async def _delete_later(msg: discord.Message) -> None:
        await asyncio.sleep(DELETE_AFTER)
        try:
            await msg.delete()
        except discord.HTTPException:
            pass

    # --- changes -----------------------------------------------------------------------
    async def events_changed(self, server_id: int, event_ids) -> None:
        v = bump(self.db, server_id)
        await self.post(server_id, [event_payload(self.db, server_id, events.get(self.db, i), v,
                                                  self._member_name(server_id)) for i in event_ids])

    async def dkp_changed(self, server_id: int, since: int) -> None:
        targets = {r["target"] for r in self.db.q(
            "SELECT DISTINCT target FROM dkp_ledger WHERE server_id = ? AND at >= ?", (server_id, since))}
        if not targets:
            return
        v = bump(self.db, server_id)
        rows = dkp_rows(self.db, server_id, targets, self._member_name(server_id))
        await self.post(server_id, [encode("BDKU", {"d": "~".join(rows), "v": v})])

    async def motd(self, server_id: int) -> None:
        await self.post(server_id, [motd_payload(self.db, server_id, bump(self.db, server_id))])

    async def loot_rank(self, server_id: int) -> None:
        v = bump(self.db, server_id)
        await self.post(server_id, [encode("BLR", {"r": self.db.server(server_id)["loot_rank"], "v": v})])

    async def kos_removed(self, server_id: int, name: str) -> None:
        await self.post(server_id, [encode("BKOSX", {"n": name, "v": bump(self.db, server_id)})])

    # --- catch-up at login ---------------------------------------------------------------
    async def request(self, server_id: int, their_version: int, force: bool = False) -> None:
        if not force and their_version >= version(self.db, server_id) > 0:
            return                                      # they're up to date
        if server_id in self._snapshot_due:
            return                                      # one is already on its way
        wait = self._last_snapshot.get(server_id, 0) + SNAPSHOT_GAP - time.monotonic()
        self._snapshot_due.add(server_id)
        try:
            if wait > 0:
                await asyncio.sleep(wait)
            self._last_snapshot[server_id] = time.monotonic()
            await self.post(server_id, snapshot(self.db, server_id, self._member_name(server_id)))
        finally:
            self._snapshot_due.discard(server_id)
