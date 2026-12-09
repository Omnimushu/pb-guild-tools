"""Read-only queries behind the slash commands (no Discord code, so testable)."""
from __future__ import annotations

import datetime as dt
from typing import Callable

from . import fmt
from .db import Database

MAX_DKP = 500          # most DKP rows sent to the game


def target_name(db: Database, server_id: int, target: str,
                member_name: Callable[[int], str | None] = lambda _uid: None) -> str:
    """DKP target -> a name: 'u:123' is their most recently played character
    (or Discord name); 'c:Name' is Name."""
    kind, _, value = target.partition(":")
    if kind == "u" and value.isdigit():
        c = db.one("SELECT name FROM characters WHERE server_id = ? AND user_id = ? ORDER BY last_seen DESC LIMIT 1",
                   (server_id, int(value)))
        return (c["name"] if c else None) or member_name(int(value)) or "?"
    return value


# --- gold ----------------------------------------------------------------------
def gold_summary(db: Database, server_id: int, user_id: int, today: dt.date | None = None) -> dict:
    chars = db.user_characters(server_id, user_id)
    keys = [c["charkey"] for c in chars]
    days = fmt.days_back(7, today)
    today_in, today_out, week_in, week_out = {}, {}, {}, {}
    if keys:
        marks = ",".join("?" * len(keys))
        rows = db.q(f"""SELECT * FROM gold_days WHERE server_id = ? AND charkey IN ({marks})
                        AND day IN ({",".join("?" * len(days))})""", (server_id, *keys, *days))
        for r in rows:
            inc, exp = fmt.parse_sources(r["income"]), fmt.parse_sources(r["expense"])
            fmt.add_sources(week_in, inc)
            fmt.add_sources(week_out, exp)
            if r["day"] == days[0]:
                fmt.add_sources(today_in, inc)
                fmt.add_sources(today_out, exp)
    return {
        "chars": [(c["name"] or c["charkey"], c["money"]) for c in chars],
        "total": sum(c["money"] or 0 for c in chars),
        "today_in": today_in, "today_out": today_out,
        "week_in": week_in, "week_out": week_out,
    }


def guild_gold(db: Database, server_id: int) -> dict:
    rows = db.q("""SELECT user_id, COALESCE(user_id, charkey) AS who, SUM(money) AS money, COUNT(*) AS n
                   FROM characters WHERE server_id = ? AND money IS NOT NULL
                   GROUP BY who ORDER BY money DESC""", (server_id,))
    return {"total": sum(r["money"] or 0 for r in rows), "members": rows}


# --- characters and roster -----------------------------------------------------
def find_character(db: Database, server_id: int, text: str):
    """Exact charkey, exact name, or a unique name prefix (case-insensitive)."""
    row = db.character(server_id, text)
    if row:
        return row
    rows = db.q("SELECT * FROM characters WHERE server_id = ? AND lower(name) = lower(?)", (server_id, text))
    if len(rows) == 1:
        return rows[0]
    rows = db.q("SELECT * FROM characters WHERE server_id = ? AND lower(name) LIKE lower(?) || '%'",
                (server_id, text))
    return rows[0] if len(rows) == 1 else None


def character_choices(db: Database, server_id: int, text: str, limit: int = 25) -> list[str]:
    """Names for autocomplete: linked/seen characters plus roster names."""
    like = f"%{text}%"
    names = [r["name"] for r in db.q(
        "SELECT name FROM characters WHERE server_id = ? AND name LIKE ? ORDER BY last_seen DESC LIMIT ?",
        (server_id, like, limit))]
    for r in db.q("SELECT name FROM roster WHERE server_id = ? AND name LIKE ? ORDER BY name LIMIT ?",
                  (server_id, like, limit)):
        if r["name"] not in names:
            names.append(r["name"])
    return names[:limit]


def inactive(db: Database, server_id: int, days: int) -> list:
    return db.q("""SELECT * FROM roster WHERE server_id = ? AND last_days >= ?
                   ORDER BY last_days DESC, name""", (server_id, days))


def roster_by_rank(db: Database, server_id: int) -> list:
    return db.q("SELECT * FROM roster WHERE server_id = ? ORDER BY rank_index, level DESC, name", (server_id,))


# --- professions ---------------------------------------------------------------
def crafters(db: Database, server_id: int, query: str) -> dict:
    """Who can craft a recipe, or who has a profession."""
    rec = db.q("""SELECT r.recipe_id, r.name, r.profession, c.charkey, c.name AS char_name, c.user_id
                  FROM recipes r
                  JOIN char_recipes cr ON cr.recipe_id = r.recipe_id
                  JOIN characters c ON c.server_id = cr.server_id AND c.charkey = cr.charkey
                  WHERE cr.server_id = ? AND lower(r.name) LIKE '%' || lower(?) || '%'
                  ORDER BY r.name, c.name LIMIT 60""", (server_id, query))
    prof = db.q("""SELECT p.*, c.name AS char_name, c.user_id FROM professions p
                   JOIN characters c ON c.server_id = p.server_id AND c.charkey = p.charkey
                   WHERE p.server_id = ? AND lower(p.profession) = lower(?)
                   ORDER BY p.rank DESC LIMIT 25""", (server_id, query))
    return {"recipes": rec, "profession": prof}


def recipe_choices(db: Database, server_id: int, text: str, limit: int = 25) -> list[str]:
    profs = [r["profession"] for r in db.q(
        "SELECT DISTINCT profession FROM professions WHERE server_id = ? AND profession LIKE ? LIMIT 10",
        (server_id, f"%{text}%"))]
    recs = [r["name"] for r in db.q(
        """SELECT DISTINCT r.name FROM recipes r JOIN char_recipes cr ON cr.recipe_id = r.recipe_id
           WHERE cr.server_id = ? AND r.name LIKE ? ORDER BY r.name LIMIT ?""",
        (server_id, f"%{text}%", limit))]
    return (profs + recs)[:limit]


# --- inventory -----------------------------------------------------------------
def item_holders(db: Database, server_id: int, query: str) -> list:
    return db.q("""SELECT i.item_id, i.name AS item_name, inv.location, inv.count, c.charkey,
                          c.name AS char_name, c.user_id
                   FROM inventory inv
                   JOIN items i ON i.item_id = inv.item_id
                   JOIN characters c ON c.server_id = inv.server_id AND c.charkey = inv.charkey
                   WHERE inv.server_id = ? AND (lower(i.name) LIKE '%' || lower(?) || '%'
                         OR CAST(i.item_id AS TEXT) = ?)
                   ORDER BY i.name, inv.count DESC LIMIT 60""", (server_id, query, query))


def item_choices(db: Database, server_id: int, text: str, limit: int = 25) -> list[str]:
    return [r["name"] for r in db.q(
        """SELECT DISTINCT i.name FROM items i JOIN inventory inv ON inv.item_id = i.item_id
           WHERE inv.server_id = ? AND i.name LIKE ? ORDER BY i.name LIMIT ?""",
        (server_id, f"%{text}%", limit))]


# --- DKP -----------------------------------------------------------------------
def dkp_balance(db: Database, server_id: int, target: str) -> int:
    row = db.one("SELECT COALESCE(SUM(amount), 0) AS n FROM dkp_ledger WHERE server_id = ? AND target = ?",
                 (server_id, target))
    return row["n"]


def dkp_standings(db: Database, server_id: int, limit: int = 100) -> list:
    return db.q("""SELECT target, SUM(amount) AS dkp FROM dkp_ledger WHERE server_id = ?
                   GROUP BY target HAVING SUM(amount) != 0 ORDER BY dkp DESC LIMIT ?""", (server_id, limit))


def target_for_user(user_id: int) -> str:
    return f"u:{user_id}"


def target_for_character(db: Database, server_id: int, name: str) -> str:
    """A linked character's owner gets the DKP; otherwise the character name does."""
    row = find_character(db, server_id, name)
    if row and row["user_id"]:
        return f"u:{row['user_id']}"
    return f"c:{row['name'] if row else name}"
