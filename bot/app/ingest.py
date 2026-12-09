"""Applies the addon's live messages (read from the Guild Discord channel) to the database.

Message kinds (from the addon):
    CH    character info        n, cl, r, l, g, gr, z
    QA    quest accepted        q, t, lvl, z, g, e, c, o
    QP    quest progress        q, o, c
    QL    current quest list    ids (comma list), part ("1/2")
    QD    quest turned in       q
    QX    quest abandoned       q
    LINK  link to Discord user  code
    TEST  test message
    GD    gold, one day          day (YYYYMMDD), m (money now), i/x ("src:copper,..." income/expense)
    RM/RX/RF roster changes / removals / full list (officers only)
                                 d = "Name^Rank^RankIndex^Level^CLASS^Days~...", part ("1/2")
    PS    professions (full list) d = "Name^Rank^Max~..."
    PR    recipes seen            p (profession), d = "id^Name~..."
    IF/ID inventory full / changes l (bags|bank), d = "id^count[^name]~..." (count 0 = gone)
    SU    event signup            e (event id), st (yes|maybe|no)
    LOOT  loot award (officers)   w (winner name), c (DKP cost), i (item id), n (item name)
    DKP   DKP change (officers)   a (amount), r (reason), b (batch), d (names), part
    KOS   add/update KoS target   n, r (reason), cp (bounty to add, copper), l, c (class), ra (race)
    KOSDEL remove a KoS target    n (only whoever added it, or an officer)
    KOSKILL killed a KoS target   n, z (zone); the first kill claims the bounties
List messages put entries "a^b^c" joined by "~" in d, split into parts.
Every message has f (character key) and s (unique id for duplicate filtering).

Returns events for the Discord side (refresh/close LFG posts, confirm links).
"""
from __future__ import annotations

import time
from dataclasses import dataclass, field

from . import events, fmt, privacy, reports
from .db import Database

SEEN_KEEP = 3 * 24 * 3600

# Guild-wide data that a personal token may not send (it describes other members).
RELAY_ONLY = {"RM", "RX", "RF"}


@dataclass
class Event:
    kind: str                     # linked | quest_changed | quest_gone | test | levelup | event_changed | loot
    server_id: int
    charkey: str = ""
    quest_id: int = 0
    user_id: int = 0
    reason: str = ""
    alts: list[str] = field(default_factory=list)   # linked: other characters linked with it
    ref: int = 0                  # event_changed: event id; loot: loot row id


@dataclass
class Result:
    accepted: int = 0
    rejected: int = 0
    duplicates: int = 0
    reasons: list[str] = field(default_factory=list)
    events: list[Event] = field(default_factory=list)

    def to_json(self) -> dict:
        return {"accepted": self.accepted, "rejected": self.rejected,
                "duplicates": self.duplicates, "reason": "; ".join(sorted(set(self.reasons)))}


def _int(v, default=None):
    try:
        return int(v)
    except (TypeError, ValueError):
        return default


def entries(f: dict) -> list[list[str]]:
    """'a^b~c^d' -> [['a', 'b'], ['c', 'd']]"""
    d = str(f.get("d", ""))
    return [e.split("^") for e in d.split("~") if e] if d else []


def _char_name(charkey: str) -> str:
    return charkey.rsplit("-", 1)[0] if "-" in charkey else charkey


class Ingestor:
    def __init__(self, db: Database):
        self.db = db
        self._ql_parts: dict[tuple[int, str], dict[int, list[int]]] = {}
        self._parts: dict[tuple, dict[int, list]] = {}

    def _collect(self, key: tuple, f: dict, items: list) -> list | None:
        """Gather a multi-part list message; returns all items once complete."""
        part, _, total = str(f.get("part", "1/1")).partition("/")
        part, total = _int(part, 1), _int(total, 1)
        parts = self._parts.setdefault(key, {})
        if part == 1:
            parts.clear()
        parts[part] = items
        if len(parts) < total:
            return None
        del self._parts[key]
        return [x for i in sorted(parts) for x in parts[i]]

    def ingest(self, token_row, messages: list[dict], now: int | None = None) -> Result:
        now = int(time.time()) if now is None else now
        server_id = token_row["server_id"]
        scope = token_row["scope"]
        res = Result()
        db = self.db
        db.server(server_id)

        user_id = token_row["user_id"]
        own_chars = {r["charkey"] for r in db.user_characters(server_id, user_id)}
        own_accounts = db.user_accounts(server_id, user_id)
        relays: set[str] = set()

        for m in messages:
            kind = str(m.get("kind", ""))
            fields = m.get("fields") or {}
            charkey = str(fields.get("f", "")).strip()
            seq = str(fields.get("s", "")).strip()
            if m.get("relay"):
                relays.add(str(m["relay"])[:64])
            if not kind or not charkey or not seq:
                res.rejected += 1
                res.reasons.append("missing kind/f/s")
                continue

            # Personal tokens only carry their owner's characters (plus linking,
            # and a new alt announcing itself from an already-linked account).
            new_alt = kind == "CH" and fields.get("a") in own_accounts
            officer_roster = scope == "guildchat" and token_row["officer"] and charkey in own_chars
            if scope != "relay" and kind in RELAY_ONLY and not officer_roster:
                res.rejected += 1
                res.reasons.append(f"{kind} needs a relay token")
                continue
            if scope != "relay" and kind != "LINK" and charkey not in own_chars and not new_alt:
                res.rejected += 1
                res.reasons.append(f"{charkey} isn't linked to this token's owner")
                continue

            cur = db.conn.execute("INSERT OR IGNORE INTO seen VALUES (?,?,?,?)", (server_id, charkey, seq, now))
            if cur.rowcount == 0:
                res.duplicates += 1
                continue

            handler = getattr(self, f"_on_{kind.lower()}", None)
            if handler is None:
                res.rejected += 1
                res.reasons.append(f"unknown kind {kind}")
                continue
            self._touch_character(server_id, charkey, now)
            handler(server_id, charkey, fields, now, res, token_row)
            if any(e.kind == "linked" and e.user_id == user_id for e in res.events):
                own_chars = {r["charkey"] for r in db.user_characters(server_id, user_id)}
                own_accounts = db.user_accounts(server_id, user_id)
            res.accepted += 1

        for name in relays:
            db.conn.execute("INSERT OR REPLACE INTO relays VALUES (?,?,?)", (server_id, name, now))
        db.conn.execute("DELETE FROM seen WHERE at < ?", (now - SEEN_KEEP,))
        db.conn.commit()
        return res

    def claim(self, server_id: int, charkey: str, user_id: int, account: str | None, now: int) -> Event | None:
        """Guild chat sync: Blizzard tells us which Discord account sent the
        line, so link an unclaimed character (and its WoW account) to them.
        Returns a "linked" event when something new was linked."""
        db = self.db
        db.server(server_id)
        if privacy.is_forgotten(db, server_id, user_id):
            return None                                   # used /forgetme: only their own /link links them
        char = db.character(server_id, charkey)
        if char and char["user_id"]:
            return None                                   # already someone's (maybe theirs)
        account = (account or "")[:32] or (char["account"] if char else None)
        if account:
            owner = db.one("SELECT user_id FROM accounts WHERE server_id = ? AND account = ?", (server_id, account))
            if owner and owner["user_id"] != user_id:
                return None                               # WoW account belongs to someone else
        self._touch_character(server_id, charkey, now)
        db.conn.execute("UPDATE characters SET user_id = ? WHERE server_id = ? AND charkey = ?",
                        (user_id, server_id, charkey))
        alts = []
        if account:
            db.conn.execute("UPDATE characters SET account = ? WHERE server_id = ? AND charkey = ?",
                            (account, server_id, charkey))
            db.conn.execute("INSERT OR REPLACE INTO accounts VALUES (?,?,?)", (server_id, account, user_id))
            alts = [r["charkey"] for r in db.q(
                """SELECT charkey FROM characters WHERE server_id = ? AND account = ? AND charkey != ?
                   AND user_id IS NULL""", (server_id, account, charkey))]
            if alts:
                db.conn.execute("UPDATE characters SET user_id = ? WHERE server_id = ? AND account = ? "
                                "AND user_id IS NULL", (user_id, server_id, account))
        db.conn.commit()
        return Event("linked", server_id, charkey, user_id=user_id, alts=alts, reason="guildchat")

    # --- helpers ---------------------------------------------------------------
    def _touch_character(self, server_id: int, charkey: str, now: int) -> None:
        self.db.conn.execute(
            """INSERT INTO characters (server_id, charkey, name, last_seen) VALUES (?,?,?,?)
               ON CONFLICT (server_id, charkey) DO UPDATE SET last_seen = excluded.last_seen""",
            (server_id, charkey, _char_name(charkey), now))

    def _save_quest_info(self, f: dict) -> None:
        qid = _int(f.get("q"))
        if not qid or not f.get("t"):
            return
        self.db.conn.execute(
            """INSERT INTO quest_info (quest_id, title, level, zone, grp, elite) VALUES (?,?,?,?,?,?)
               ON CONFLICT (quest_id) DO UPDATE SET title = excluded.title,
                   level = COALESCE(excluded.level, level), zone = COALESCE(excluded.zone, zone),
                   grp = COALESCE(excluded.grp, grp), elite = COALESCE(excluded.elite, elite)""",
            (qid, f["t"], _int(f.get("lvl")), f.get("z") or None, _int(f.get("g")), 1 if f.get("e") else None))

    def _remove_quest(self, server_id, charkey, qid, now, res, reason) -> None:
        cur = self.db.conn.execute("DELETE FROM quests WHERE server_id = ? AND charkey = ? AND quest_id = ?",
                                   (server_id, charkey, qid))
        res.events.append(Event("quest_gone", server_id, charkey, qid, reason=reason))
        if cur.rowcount:
            res.events.append(Event("quest_changed", server_id, charkey, qid))

    # --- message handlers ------------------------------------------------------
    def _on_sync(self, server_id, charkey, f, now, res, token):
        """Addons before 1.0.1 asked for a catch-up at login. Discord can't send
        anything into the game, so there's nothing to answer."""

    def _on_test(self, server_id, charkey, f, now, res, token):
        res.events.append(Event("test", server_id, charkey, user_id=token["user_id"]))

    def _on_ch(self, server_id, charkey, f, now, res, token):
        account = (f.get("a") or "")[:32] or None
        before = self.db.character(server_id, charkey)
        level = _int(f.get("l"))
        self.db.conn.execute(
            """UPDATE characters SET name = COALESCE(?, name), class = ?, race = ?, level = ?,
                   guild = ?, guild_rank = ?, rank_index = ?, zone = ?, account = COALESCE(?, account)
               WHERE server_id = ? AND charkey = ?""",
            (f.get("n") or None, f.get("cl"), f.get("r"), level, f.get("g") or None,
             f.get("gr") or None, _int(f.get("gri")), f.get("z") or None, account, server_id, charkey))
        if before and before["level"] and level and level > before["level"]:
            res.events.append(Event("levelup", server_id, charkey, reason=str(level)))
        if not before or (before["guild"], before["rank_index"]) != (f.get("g") or None, _int(f.get("gri"))):
            res.events.append(Event("roles", server_id, charkey))
        if not account:
            return
        # A character from an account that's already linked links itself.
        owner = self.db.one("SELECT user_id FROM accounts WHERE server_id = ? AND account = ?",
                            (server_id, account))
        char = self.db.character(server_id, charkey)
        if owner and char["user_id"] != owner["user_id"]:
            self.db.conn.execute("UPDATE characters SET user_id = ? WHERE server_id = ? AND charkey = ?",
                                 (owner["user_id"], server_id, charkey))
            res.events.append(Event("linked", server_id, charkey, user_id=owner["user_id"], reason="alt"))

    def _on_qa(self, server_id, charkey, f, now, res, token):
        qid = _int(f.get("q"))
        if not qid:
            return
        self._save_quest_info(f)
        self.db.conn.execute(
            """INSERT INTO quests (server_id, charkey, quest_id, progress, complete, updated_at) VALUES (?,?,?,?,?,?)
               ON CONFLICT (server_id, charkey, quest_id) DO UPDATE SET progress = excluded.progress,
                   complete = excluded.complete, updated_at = excluded.updated_at""",
            (server_id, charkey, qid, f.get("o", ""), 1 if f.get("c") else 0, now))
        res.events.append(Event("quest_changed", server_id, charkey, qid))

    def _on_qp(self, server_id, charkey, f, now, res, token):
        qid = _int(f.get("q"))
        if not qid:
            return
        self.db.conn.execute(
            """INSERT INTO quests (server_id, charkey, quest_id, progress, complete, updated_at) VALUES (?,?,?,?,?,?)
               ON CONFLICT (server_id, charkey, quest_id) DO UPDATE SET progress = excluded.progress,
                   complete = excluded.complete, updated_at = excluded.updated_at""",
            (server_id, charkey, qid, f.get("o", ""), 1 if f.get("c") else 0, now))
        res.events.append(Event("quest_changed", server_id, charkey, qid))

    def _on_qd(self, server_id, charkey, f, now, res, token):
        qid = _int(f.get("q"))
        if qid:
            self._remove_quest(server_id, charkey, qid, now, res, "turned in")

    def _on_qx(self, server_id, charkey, f, now, res, token):
        qid = _int(f.get("q"))
        if qid:
            self._remove_quest(server_id, charkey, qid, now, res, "abandoned")

    def _on_ql(self, server_id, charkey, f, now, res, token):
        ids = [i for i in (_int(x) for x in str(f.get("ids", "")).split(",")) if i]
        part, _, total = str(f.get("part", "1/1")).partition("/")
        part, total = _int(part, 1), _int(total, 1)
        key = (server_id, charkey)
        parts = self._ql_parts.setdefault(key, {})
        if part == 1:
            parts.clear()
        parts[part] = ids
        if len(parts) < total:
            return
        current = {i for chunk in parts.values() for i in chunk}
        del self._ql_parts[key]
        # Drop quests the character no longer has (done or abandoned offline).
        for row in self.db.q("SELECT quest_id FROM quests WHERE server_id = ? AND charkey = ?", (server_id, charkey)):
            if row["quest_id"] not in current:
                self._remove_quest(server_id, charkey, row["quest_id"], now, res, "no longer in quest log")
        # Quests we only know by ID still count (titles come from quest_info).
        for qid in current:
            self.db.conn.execute(
                """INSERT INTO quests (server_id, charkey, quest_id, progress, updated_at) VALUES (?,?,?,'',?)
                   ON CONFLICT (server_id, charkey, quest_id) DO NOTHING""",
                (server_id, charkey, qid, now))

    def _on_gd(self, server_id, charkey, f, now, res, token):
        day = str(f.get("day", ""))
        if not (len(day) == 8 and day.isdigit()):
            res.reasons.append("bad gold day")
            return
        money = _int(f.get("m"))
        if money is not None:
            self.db.conn.execute("UPDATE characters SET money = ? WHERE server_id = ? AND charkey = ?",
                                 (money, server_id, charkey))
        self.db.conn.execute(
            """INSERT INTO gold_days (server_id, charkey, day, income, expense) VALUES (?,?,?,?,?)
               ON CONFLICT (server_id, charkey, day) DO UPDATE SET income = excluded.income,
                   expense = excluded.expense""",
            (server_id, charkey, day, str(f.get("i", ""))[:400], str(f.get("x", ""))[:400]))

    # --- roster ------------------------------------------------------------------
    def _roster_upsert(self, server_id, rows, now) -> None:
        for e in rows:
            if not e or not e[0]:
                continue
            e = (e + [""] * 6)[:6]
            self.db.conn.execute(
                """INSERT INTO roster (server_id, name, rank, rank_index, level, class, last_days, updated_at)
                   VALUES (?,?,?,?,?,?,?,?)
                   ON CONFLICT (server_id, name) DO UPDATE SET rank = excluded.rank,
                       rank_index = excluded.rank_index, level = excluded.level, class = excluded.class,
                       last_days = excluded.last_days, updated_at = excluded.updated_at""",
                (server_id, e[0][:64], e[1][:64] or None, _int(e[2]), _int(e[3]), e[4][:20] or None,
                 _int(e[5], 0), now))

    def _on_rm(self, server_id, charkey, f, now, res, token):
        self._roster_upsert(server_id, entries(f), now)
        res.events.append(Event("roles", server_id, charkey))

    def _on_rx(self, server_id, charkey, f, now, res, token):
        for e in entries(f):
            self.db.conn.execute("DELETE FROM roster WHERE server_id = ? AND name = ?", (server_id, e[0]))
        res.events.append(Event("roles", server_id, charkey))

    def _on_rf(self, server_id, charkey, f, now, res, token):
        rows = self._collect(("RF", server_id, charkey), f, entries(f))
        if rows is None:
            return
        names = {e[0] for e in rows if e and e[0]}
        for r in self.db.q("SELECT name FROM roster WHERE server_id = ?", (server_id,)):
            if r["name"] not in names:
                self.db.conn.execute("DELETE FROM roster WHERE server_id = ? AND name = ?", (server_id, r["name"]))
        self._roster_upsert(server_id, rows, now)
        res.events.append(Event("roles", server_id, charkey))

    # --- professions ---------------------------------------------------------------
    def _on_ps(self, server_id, charkey, f, now, res, token):
        rows = self._collect(("PS", server_id, charkey), f, entries(f))
        if rows is None:
            return
        self.db.conn.execute("DELETE FROM professions WHERE server_id = ? AND charkey = ?", (server_id, charkey))
        for e in rows:
            if e and e[0]:
                e = (e + ["", ""])[:3]
                self.db.conn.execute(
                    "INSERT OR REPLACE INTO professions VALUES (?,?,?,?,?,?)",
                    (server_id, charkey, e[0][:40], _int(e[1]), _int(e[2]), now))

    def _on_pr(self, server_id, charkey, f, now, res, token):
        prof = str(f.get("p", ""))[:40] or None
        for e in entries(f):
            rid = _int(e[0]) if e else None
            if not rid:
                continue
            name = (e[1] if len(e) > 1 else "")[:100] or None
            self.db.conn.execute(
                """INSERT INTO recipes (recipe_id, name, profession) VALUES (?,?,?)
                   ON CONFLICT (recipe_id) DO UPDATE SET name = COALESCE(excluded.name, name),
                       profession = COALESCE(excluded.profession, profession)""", (rid, name, prof))
            self.db.conn.execute("INSERT OR IGNORE INTO char_recipes VALUES (?,?,?)", (server_id, charkey, rid))

    # --- inventory -----------------------------------------------------------------
    def _inventory_rows(self, rows):
        """Saves item names; yields (item_id, count) for valid entries."""
        for e in rows:
            item_id = _int(e[0]) if e else None
            count = _int(e[1], 0) if len(e) > 1 else 0
            if not item_id or count < 0:
                continue
            if len(e) > 2 and e[2]:
                self.db.conn.execute(
                    "INSERT INTO items VALUES (?,?) ON CONFLICT (item_id) DO UPDATE SET name = excluded.name",
                    (item_id, e[2][:100]))
            yield item_id, count

    def _place(self, f, res):
        place = str(f.get("l", ""))
        if place not in ("bags", "bank"):
            res.reasons.append("bad inventory place")
            return None
        return place

    def _on_if(self, server_id, charkey, f, now, res, token):
        place = self._place(f, res)
        if not place:
            return
        rows = self._collect(("IF", server_id, charkey, place), f, entries(f))
        if rows is None:
            return
        self.db.conn.execute("DELETE FROM inventory WHERE server_id = ? AND charkey = ? AND location = ?",
                             (server_id, charkey, place))
        for item_id, count in self._inventory_rows(rows):
            if count:
                self.db.conn.execute("INSERT OR REPLACE INTO inventory VALUES (?,?,?,?,?)",
                                     (server_id, charkey, place, item_id, count))

    def _on_id(self, server_id, charkey, f, now, res, token):
        place = self._place(f, res)
        if not place:
            return
        for item_id, count in self._inventory_rows(entries(f)):
            if count:
                self.db.conn.execute("INSERT OR REPLACE INTO inventory VALUES (?,?,?,?,?)",
                                     (server_id, charkey, place, item_id, count))
            else:
                self.db.conn.execute(
                    "DELETE FROM inventory WHERE server_id = ? AND charkey = ? AND location = ? AND item_id = ?",
                    (server_id, charkey, place, item_id))

    # --- events and loot -------------------------------------------------------------
    def _event(self, server_id, f):
        """e= is the game's id for the event (made in game) or, from older addons, ours."""
        ref = str(f.get("e", "")).strip()
        ev = events.by_nonce(self.db, server_id, ref) if ref else None
        if ev is None and ref.isdigit():
            ev = events.get(self.db, int(ref))
        return ev

    def _on_su(self, server_id, charkey, f, now, res, token):
        ev = self._event(server_id, f)
        status = str(f.get("st", ""))
        if not ev or ev["server_id"] != server_id or ev["status"] != "open":
            res.reasons.append("unknown or closed event")
            return
        if status not in events.STATUSES:
            res.reasons.append("bad signup status")
            return
        char = self.db.character(server_id, charkey)
        events.set_signup(self.db, ev["id"], status, now, user_id=char["user_id"] if char else None,
                          charkey=charkey, role=str(f.get("r", "")) or None)
        res.events.append(Event("event_changed", server_id, charkey, ref=ev["id"]))

    def _is_officer(self, server_id, charkey) -> bool:
        char = self.db.character(server_id, charkey)
        return bool(char and char["rank_index"] is not None
                    and char["rank_index"] <= self.db.server(server_id)["loot_rank"])

    def _open_event(self, server_id, f, res):
        ev = self._event(server_id, f)
        if not ev or ev["server_id"] != server_id or ev["status"] != "open":
            res.reasons.append("unknown or closed event")
            return None
        return ev

    def _on_evn(self, server_id, charkey, f, now, res, token):
        """An event made in game: n=nonce t=title at d=description k=event|raid sz tm=team cal=1."""
        nonce = str(f.get("n", "")).strip()[:16]
        title = str(f.get("t", "")).strip()[:100]
        at = _int(f.get("at"), 0)
        kind = str(f.get("k", "event"))
        if not nonce or not title:
            res.reasons.append("event needs a title")
            return
        if at < now - 300 or at > now + events.MAX_AHEAD:
            res.reasons.append("event time is in the past or too far ahead")
            return
        if not self._is_officer(server_id, charkey):
            res.reasons.append(f"{charkey} can't create events (guild rank)")
            return
        if events.by_nonce(self.db, server_id, nonce):
            return                                    # sent twice (guild chat and a backup path)
        char = self.db.character(server_id, charkey)
        event_id = events.create(self.db, server_id, title, str(f.get("d", "")).strip() or None, at,
                                 (char["user_id"] if char else None) or 0, kind=kind,
                                 size=_int(f.get("sz"), 0), team=f.get("tm") or None, nonce=nonce,
                                 created_char=charkey, on_calendar=bool(f.get("cal")))
        res.events.append(Event("event_created", server_id, charkey, ref=event_id))
        res.events.append(Event("event_changed", server_id, charkey, ref=event_id))

    def _on_evx(self, server_id, charkey, f, now, res, token):
        """Cancel an event from game (its creator, or officers)."""
        ev = self._open_event(server_id, f, res)
        if not ev:
            return
        char = self.db.character(server_id, charkey)
        mine = ev["created_char"] == charkey or (char and char["user_id"] and char["user_id"] == ev["created_by"])
        if not mine and not self._is_officer(server_id, charkey):
            res.reasons.append(f"{charkey} can't cancel event {ev['id']}")
            return
        self.db.conn.execute("UPDATE events SET status = 'cancelled' WHERE id = ?", (ev["id"],))
        res.events.append(Event("event_changed", server_id, charkey, ref=ev["id"]))

    def _on_ra(self, server_id, charkey, f, now, res, token):
        """Officers: accept (st=in) or bench (st=out) a raid signup by name (n=); empty st = undecided."""
        ev = self._open_event(server_id, f, res)
        if not ev:
            return
        if not self._is_officer(server_id, charkey):
            res.reasons.append(f"{charkey} can't manage raid signups (guild rank)")
            return
        if not events.set_roster(self.db, server_id, ev["id"], str(f.get("n", "")), str(f.get("st", "")) or None):
            res.reasons.append("no such signup")
            return
        res.events.append(Event("event_changed", server_id, charkey, ref=ev["id"]))

    def _on_cal(self, server_id, charkey, f, now, res, token):
        """Someone put the event on the in-game guild calendar."""
        ev = self._open_event(server_id, f, res)
        if not ev or ev["on_calendar"]:
            return
        self.db.conn.execute("UPDATE events SET on_calendar = 1 WHERE id = ?", (ev["id"],))
        res.events.append(Event("event_changed", server_id, charkey, ref=ev["id"]))

    def _on_loot(self, server_id, charkey, f, now, res, token):
        char = self.db.character(server_id, charkey)
        allowed = self.db.server(server_id)["loot_rank"]
        if not char or char["rank_index"] is None or char["rank_index"] > allowed:
            res.reasons.append(f"{charkey} isn't allowed to award loot (guild rank)")
            return
        winner = str(f.get("w", "")).strip()[:64]
        cost = _int(f.get("c"), 0)
        if not winner or cost < 0:
            res.reasons.append("bad loot award")
            return
        item_id = _int(f.get("i"))
        item_name = str(f.get("n", ""))[:100] or None
        if item_id and item_name:
            self.db.conn.execute("INSERT OR IGNORE INTO items VALUES (?,?)", (item_id, item_name))
        target = reports.target_for_character(self.db, server_id, winner)
        cur = self.db.conn.execute(
            """INSERT INTO loot (server_id, item_id, item_name, winner, target, cost, by_charkey, at)
               VALUES (?,?,?,?,?,?,?,?)""", (server_id, item_id, item_name, winner, target, cost, charkey, now))
        if cost:
            self.db.conn.execute(
                "INSERT INTO dkp_ledger (server_id, target, amount, reason, by_name, at) VALUES (?,?,?,?,?,?)",
                (server_id, target, -cost, f"loot: {item_name or 'item'}", _char_name(charkey), now))
        res.events.append(Event("loot", server_id, charkey, ref=cur.lastrowid))

    def _on_dkp(self, server_id, charkey, f, now, res, token):
        """DKP from game: a=amount (+/-), r=reason, b=batch id, d=names "~"-joined
        (split over parts for big raids). Same rank rule as loot awards."""
        char = self.db.character(server_id, charkey)
        allowed = self.db.server(server_id)["loot_rank"]
        if not char or char["rank_index"] is None or char["rank_index"] > allowed:
            res.reasons.append(f"{charkey} isn't allowed to change DKP (guild rank)")
            return
        amount = _int(f.get("a"), 0)
        if not amount or abs(amount) > 100000:
            res.reasons.append("bad DKP amount")
            return
        names = [n.strip()[:64] for n in str(f.get("d", "")).split("~") if n.strip()]
        names = self._collect((server_id, charkey, "dkp", str(f.get("b", ""))), f, names)
        if names is None:
            return          # waiting for the other parts
        reason = str(f.get("r", "")).strip()[:120] or ("bonus" if amount > 0 else "penalty")
        by = _char_name(charkey)
        targets = []
        for name in names:
            target = reports.target_for_character(self.db, server_id, name)
            if target not in targets:      # two alts of one player in a raid count once
                targets.append(target)
        for target in targets:
            self.db.conn.execute(
                "INSERT INTO dkp_ledger (server_id, target, amount, reason, by_name, at) VALUES (?,?,?,?,?,?)",
                (server_id, target, amount, reason, by, now))
        if targets:
            who = names[0] if len(targets) == 1 else f"{len(targets)} members"
            res.events.append(Event("dkp", server_id, charkey,
                                    reason=f"{amount:+d} DKP to **{who}** ({reason}) — by {by}"))

    def _on_mo(self, server_id, charkey, f, now, res, token):
        """Officers set the message of the day in game: t=text (empty clears it)."""
        if not self._is_officer(server_id, charkey):
            res.reasons.append(f"{charkey} can't set the message of the day (guild rank)")
            return
        text = str(f.get("t", "")).strip()[:255] or None
        self.db.conn.execute("UPDATE servers SET motd = ?, motd_at = ?, motd_by = ? WHERE server_id = ?",
                             (text, now, _char_name(charkey), server_id))
        if text:
            res.events.append(Event("motd", server_id, charkey, reason=text))

    def _on_lr(self, server_id, charkey, f, now, res, token):
        """The Guild Master sets which guild ranks count as officers: r=highest rank index."""
        char = self.db.character(server_id, charkey)
        if not char or char["rank_index"] != 0:
            res.reasons.append(f"{charkey} isn't the Guild Master")
            return
        rank = _int(f.get("r"))
        if rank is None or not 0 <= rank <= 9:
            res.reasons.append("bad officer rank")
            return
        self.db.conn.execute("UPDATE servers SET loot_rank = ? WHERE server_id = ?", (rank, server_id))
        res.events.append(Event("officer_rank", server_id, charkey, ref=rank))

    # --- Kill on Sight -----------------------------------------------------------
    @staticmethod
    def kos_key(name: str) -> str:
        return "".join(ch for ch in (name or "") if ch not in " -").lower()

    def _kos_total(self, server_id, nkey) -> tuple[int, list]:
        rows = self.db.q("SELECT * FROM kos_bounties WHERE server_id = ? AND nkey = ?", (server_id, nkey))
        return sum(r["copper"] for r in rows), rows

    def _on_kos(self, server_id, charkey, f, now, res, token):
        name = str(f.get("n", "")).strip()[:64]
        nkey = self.kos_key(name)
        if not nkey:
            res.reasons.append("KoS without a name"); return
        reason = (str(f.get("r", "")).strip()[:120]) or None
        copper = max(0, min(_int(f.get("cp"), 0) or 0, 10000 * 10000))
        by = _char_name(charkey)
        before = self.db.one("SELECT * FROM kos WHERE server_id = ? AND nkey = ?", (server_id, nkey))
        self.db.conn.execute(
            """INSERT INTO kos (server_id, nkey, name, reason, level, class, race, added_by, added_by_key, updated_at)
               VALUES (?,?,?,?,?,?,?,?,?,?)
               ON CONFLICT (server_id, nkey) DO UPDATE SET reason = COALESCE(excluded.reason, reason),
                   level = COALESCE(excluded.level, level), class = COALESCE(excluded.class, class),
                   race = COALESCE(excluded.race, race), updated_at = excluded.updated_at""",
            (server_id, nkey, name, reason, _int(f.get("l")), f.get("c") or None, f.get("ra") or None,
             by, charkey, now))
        if copper:
            if before and before["claimed_by"]:          # a new bounty reopens a claimed target
                self.db.conn.execute("UPDATE kos SET claimed_by = NULL, claimed_at = NULL "
                                     "WHERE server_id = ? AND nkey = ?", (server_id, nkey))
            self.db.conn.execute(
                """INSERT INTO kos_bounties VALUES (?,?,?,?,?,?)
                   ON CONFLICT (server_id, nkey, poster_key) DO UPDATE SET copper = copper + excluded.copper,
                       at = excluded.at""", (server_id, nkey, charkey, by, copper, now))
        total, _ = self._kos_total(server_id, nkey)
        if not before:
            text = f"☠️ **{by}** put **{name}** on the Kill on Sight list" + (f" ({reason})" if reason else "")
            if copper:
                text += f". Bounty: **{fmt.money(copper)}**"
        elif copper:
            text = f"💰 **{by}** added a **{fmt.money(copper)}** bounty on **{name}** (total {fmt.money(total)})"
        else:
            return
        res.events.append(Event("kos", server_id, charkey, reason=text))

    def _on_kosdel(self, server_id, charkey, f, now, res, token):
        nkey = self.kos_key(str(f.get("n", "")))
        row = self.db.one("SELECT * FROM kos WHERE server_id = ? AND nkey = ?", (server_id, nkey))
        if not row:
            return
        adder = self.db.character(server_id, row["added_by_key"]) if row["added_by_key"] else None
        me = self.db.character(server_id, charkey)
        officer = me and me["rank_index"] is not None and me["rank_index"] <= self.db.server(server_id)["loot_rank"]
        same_person = row["added_by_key"] == charkey or (
            adder and me and adder["user_id"] and adder["user_id"] == me["user_id"])
        if not (officer or same_person):
            res.reasons.append(f"{charkey} can't remove {row['name']} from KoS"); return
        self.db.conn.execute("DELETE FROM kos WHERE server_id = ? AND nkey = ?", (server_id, nkey))
        self.db.conn.execute("DELETE FROM kos_bounties WHERE server_id = ? AND nkey = ?", (server_id, nkey))
        res.events.append(Event("kos", server_id, charkey,
                                reason=f"🕊️ **{row['name']}** was taken off the KoS list by {_char_name(charkey)}"))

    def _on_koskill(self, server_id, charkey, f, now, res, token):
        nkey = self.kos_key(str(f.get("n", "")))
        row = self.db.one("SELECT * FROM kos WHERE server_id = ? AND nkey = ?", (server_id, nkey))
        if not row:
            res.reasons.append("killed someone who isn't on the KoS list"); return
        killer = _char_name(charkey)
        zone = str(f.get("z", "")).strip()[:40]
        where = f" in {zone}" if zone else ""
        self.db.conn.execute("UPDATE kos SET kills = kills + 1, updated_at = ? WHERE server_id = ? AND nkey = ?",
                             (now, server_id, nkey))
        total, bounties = self._kos_total(server_id, nkey)
        if total and not row["claimed_by"]:
            # First kill since the bounty was posted: it's claimed.
            self.db.conn.execute("UPDATE kos SET claimed_by = ?, claimed_at = ? WHERE server_id = ? AND nkey = ?",
                                 (killer, now, server_id, nkey))
            self.db.conn.execute("DELETE FROM kos_bounties WHERE server_id = ? AND nkey = ?", (server_id, nkey))
            posters = ", ".join(b["poster"] for b in bounties)
            res.events.append(Event("kos", server_id, charkey, reason=(
                f"🎯 **{killer}** killed **{row['name']}**{where} and claims the **{fmt.money(total)}** bounty "
                f"(from {posters})!")))
            killer_char = self.db.character(server_id, charkey)
            for b in bounties:
                poster = self.db.character(server_id, b["poster_key"])
                own_kill = b["poster_key"] == charkey or (
                    poster and killer_char and poster["user_id"] and poster["user_id"] == killer_char["user_id"])
                if poster and poster["user_id"] and not own_kill:
                    res.events.append(Event("kos_bounty", server_id, charkey, user_id=poster["user_id"], reason=(
                        f"🎯 **{killer}** killed **{row['name']}**{where}. Your bounty: please pay **{killer}** "
                        f"**{fmt.money(b['copper'])}** (in-game mail).")))
        else:
            res.events.append(Event("kos", server_id, charkey, reason=(
                f"☠️ **{killer}** killed KoS target **{row['name']}**{where} (kill #{row['kills'] + 1})")))

    def _on_link(self, server_id, charkey, f, now, res, token):
        code = str(f.get("code", "")).upper()
        row = self.db.one("SELECT * FROM link_codes WHERE code = ? AND server_id = ? AND expires_at >= ?",
                          (code, server_id, now))
        if not row:
            res.reasons.append(f"link code {code} unknown or expired")
            return
        # A personal token can only link characters to its own owner.
        if token["scope"] != "relay" and row["user_id"] != token["user_id"]:
            res.reasons.append("link code belongs to someone else")
            return
        user = row["user_id"]
        self.db.conn.execute("UPDATE characters SET user_id = ? WHERE server_id = ? AND charkey = ?",
                             (user, server_id, charkey))
        self.db.conn.execute("DELETE FROM link_codes WHERE code = ?", (code,))
        privacy.remember(self.db, server_id, user)          # linked on purpose: /forgetme no longer applies
        # Link every character on the same WoW account, now and in future.
        account = (f.get("a") or "")[:32] or self.db.character(server_id, charkey)["account"]
        alts = []
        if account:
            self.db.conn.execute("UPDATE characters SET account = ? WHERE server_id = ? AND charkey = ?",
                                 (account, server_id, charkey))
            self.db.conn.execute("INSERT OR REPLACE INTO accounts VALUES (?,?,?)", (server_id, account, user))
            for alt in self.db.q(
                    """SELECT charkey FROM characters WHERE server_id = ? AND account = ? AND charkey != ?
                       AND (user_id IS NULL OR user_id != ?)""", (server_id, account, charkey, user)):
                alts.append(alt["charkey"])
            if alts:
                self.db.conn.execute(
                    "UPDATE characters SET user_id = ? WHERE server_id = ? AND account = ?",
                    (user, server_id, account))
        res.events.append(Event("linked", server_id, charkey, user_id=user, alts=alts))
