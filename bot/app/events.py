"""Guild events and signups (no Discord objects here, so it's easy to test)."""
from __future__ import annotations

import datetime as dt
import re

from .db import Database

STATUSES = ("yes", "maybe", "no")
LABELS = {"yes": "Signed up", "maybe": "Tentative", "no": "Declined"}
KINDS = ("event", "raid")
ROLES = ("tank", "healer", "dps")
ROLE_EMOJI = {"tank": "🛡️", "healer": "💚", "dps": "⚔️"}
ROSTER = ("in", "out")              # officers: accepted / bench
SIZES = (0, 5, 10, 20, 40)
MAX_AHEAD = 180 * 24 * 3600         # events at most ~6 months ahead
KEEP_AFTER_START = 3 * 3600        # events stay "upcoming" for 3h after they start

_TIME = re.compile(r"^(\d{1,2})[:.](\d{2})\s*(am|pm)?$", re.I)


def parse_when(text: str, tz_offset: float, now: int) -> int:
    """'2026-12-24 20:00', '24/12 20:00', 'today 20:00', 'tomorrow 8pm' or '20:00' -> unix time.

    Times are in the server's time zone (tz_offset hours from UTC, set with /setup).
    """
    tz = dt.timezone(dt.timedelta(hours=tz_offset))
    local_now = dt.datetime.fromtimestamp(now, tz)
    words = text.strip().lower().split()
    if not words:
        raise ValueError("empty time")
    time_part = words[-1]
    if len(words) >= 2 and words[-1] in ("am", "pm"):
        time_part = words[-2] + words[-1]
        words = words[:-1]
    m = _TIME.match(time_part) or re.match(r"^(\d{1,2})()\s*(am|pm)$", time_part, re.I)
    if not m:
        raise ValueError("couldn't read the time; use e.g. 20:00 or 8pm")
    hour, minute = int(m.group(1)), int(m.group(2) or 0)
    ampm = (m.group(3) or "").lower()
    if ampm == "pm" and hour < 12:
        hour += 12
    elif ampm == "am" and hour == 12:
        hour = 0
    if hour > 23 or minute > 59:
        raise ValueError("that time doesn't exist")

    day_words = words[:-1]
    if not day_words:
        day = local_now.date()
        if (hour, minute) <= (local_now.hour, local_now.minute):
            day += dt.timedelta(days=1)          # "20:00" after 8pm means tomorrow
    elif day_words == ["today"]:
        day = local_now.date()
    elif day_words == ["tomorrow"]:
        day = local_now.date() + dt.timedelta(days=1)
    else:
        day = _parse_day(" ".join(day_words), local_now.date())
    when = dt.datetime(day.year, day.month, day.day, hour, minute, tzinfo=tz)
    return int(when.timestamp())


def _parse_day(text: str, today: dt.date) -> dt.date:
    m = re.match(r"^(\d{4})-(\d{1,2})-(\d{1,2})$", text)
    if m:
        return dt.date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
    m = re.match(r"^(\d{1,2})[/.](\d{1,2})(?:[/.](\d{2,4}))?$", text)      # day/month[/year]
    if m:
        year = int(m.group(3)) if m.group(3) else today.year
        if year < 100:
            year += 2000
        d = dt.date(year, int(m.group(2)), int(m.group(1)))
        if not m.group(3) and d < today:
            d = dt.date(year + 1, d.month, d.day)
        return d
    days = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    for i, name in enumerate(days):
        if len(text) >= 3 and name.startswith(text):       # the next one (today counts)
            return today + dt.timedelta(days=(i - today.weekday()) % 7)
    raise ValueError("couldn't read the date; use e.g. 2026-12-24, 24/12, today, tomorrow or friday")


def create(db: Database, server_id: int, title: str, description: str | None, starts_at: int,
           created_by: int, kind: str = "event", size: int = 0, team: str | None = None,
           nonce: str | None = None, created_char: str | None = None, on_calendar: bool = False) -> int:
    kind = kind if kind in KINDS else "event"
    cur = db.run("""INSERT INTO events (server_id, title, description, starts_at, created_by, kind, size, team,
                                        nonce, created_char, on_calendar)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?)""",
                 (server_id, title[:100], (description or "")[:1000] or None, starts_at, created_by, kind,
                  size if size in SIZES else 0, (team or "").strip()[:24] or None, nonce, created_char,
                  1 if on_calendar else 0))
    return cur.lastrowid


def by_nonce(db: Database, server_id: int, nonce: str):
    return db.one("SELECT * FROM events WHERE server_id = ? AND nonce = ?", (server_id, nonce))


def is_raid(ev) -> bool:
    return ev["kind"] == "raid"


def get(db: Database, event_id: int):
    return db.one("SELECT * FROM events WHERE id = ?", (event_id,))


def by_message(db: Database, message_id: int):
    return db.one("SELECT * FROM events WHERE message_id = ?", (message_id,))


def upcoming(db: Database, server_id: int, now: int, limit: int = 15) -> list:
    return db.q("""SELECT * FROM events WHERE server_id = ? AND status = 'open' AND starts_at >= ?
                   ORDER BY starts_at LIMIT ?""", (server_id, now - KEEP_AFTER_START, limit))


def set_signup(db: Database, event_id: int, status: str, now: int, user_id: int | None = None,
               charkey: str | None = None, role: str | None = None) -> None:
    """Linked characters sign up as their Discord user, so game and Discord signups merge.
    role None keeps the role they had."""
    if status not in STATUSES:
        raise ValueError(status)
    role = role if role in ROLES else None
    who = f"u:{user_id}" if user_id else f"c:{charkey}"
    # No commit here: the caller commits (ingest does it once per batch).
    db.conn.execute(
        """INSERT INTO signups (event_id, who, user_id, charkey, status, updated_at, role) VALUES (?,?,?,?,?,?,?)
           ON CONFLICT (event_id, who) DO UPDATE SET status = excluded.status,
               charkey = COALESCE(excluded.charkey, charkey), updated_at = excluded.updated_at,
               role = COALESCE(excluded.role, role)""",
        (event_id, who, user_id, charkey, status, now, role))


def set_roster(db: Database, server_id: int, event_id: int, name: str, value: str | None) -> bool:
    """Officers accept ('in') or bench ('out') a signup, found by character name. False if not found."""
    value = value if value in ROSTER else None
    for rows in signups(db, server_id, event_id).values():
        for r in rows:
            if (r["name"] or "").lower() == name.strip().lower():
                db.conn.execute("UPDATE signups SET roster = ? WHERE event_id = ? AND who = ?",
                                (value, event_id, r["who"]))
                return True
    return False


def signups(db: Database, server_id: int, event_id: int) -> dict[str, list[dict]]:
    """{'yes': [{'who', 'user_id', 'name'}], ...}; name is the character they play."""
    out: dict[str, list[dict]] = {s: [] for s in STATUSES}
    for r in db.q("SELECT * FROM signups WHERE event_id = ? ORDER BY updated_at", (event_id,)):
        name = None
        if r["charkey"]:
            c = db.character(server_id, r["charkey"])
            name = c["name"] if c else r["charkey"].rsplit("-", 1)[0]
        elif r["user_id"]:
            c = db.one("""SELECT name FROM characters WHERE server_id = ? AND user_id = ?
                          ORDER BY last_seen DESC LIMIT 1""", (server_id, r["user_id"]))
            name = c["name"] if c else None
        out[r["status"]].append({"who": r["who"], "user_id": r["user_id"], "name": name,
                                 "role": r["role"], "roster": r["roster"]})
    return out


def status_for(db: Database, server_id: int, event_id: int, user_id: int | None) -> str | None:
    if not user_id:
        return None
    row = db.one("SELECT status FROM signups WHERE event_id = ? AND who = ?", (event_id, f"u:{user_id}"))
    return row["status"] if row else None
