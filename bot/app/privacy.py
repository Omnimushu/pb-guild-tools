"""Deleting data: /forgetme for one person, and whole servers some time after
the bot is removed from them. No Discord code here, so it's testable."""
from __future__ import annotations

import time

from .db import Database

PURGE_AFTER_DAYS = 30          # a server's data is deleted this long after the bot leaves it


def _marks(values) -> str:
    return ",".join("?" * len(values))


def _in(db: Database, sql: str, server_id: int, values: list) -> int:
    """Run sql (with "{in}" for an IN list) for the values; 0 if there are none."""
    if not values:
        return 0
    return db.conn.execute(sql.format(**{"in": _marks(values)}), (server_id, *values)).rowcount


# --- one person ---------------------------------------------------------------------
def user_servers(db: Database, user_id: int) -> list[int]:
    """Every server where the bot has something about this Discord user."""
    rows = db.q(
        """SELECT server_id FROM characters WHERE user_id = ?
           UNION SELECT server_id FROM accounts WHERE user_id = ?
           UNION SELECT server_id FROM lfg_posts WHERE user_id = ?
           UNION SELECT server_id FROM link_codes WHERE user_id = ?
           UNION SELECT e.server_id FROM signups s JOIN events e ON e.id = s.event_id WHERE s.user_id = ?
           UNION SELECT server_id FROM dkp_ledger WHERE target = ?""",
        (user_id, user_id, user_id, user_id, user_id, f"u:{user_id}"))
    return sorted(r["server_id"] for r in rows)


def forget_user(db: Database, server_id: int, user_id: int, now: int | None = None) -> dict:
    """Delete everything about one Discord user and their characters in one server,
    and stop the bot linking them automatically again. Returns counts."""
    now = int(time.time()) if now is None else now
    db.server(server_id)
    accounts = [r["account"] for r in db.q("SELECT account FROM accounts WHERE server_id = ? AND user_id = ?",
                                            (server_id, user_id))]
    chars = db.q("SELECT charkey, name FROM characters WHERE server_id = ? AND user_id = ?", (server_id, user_id))
    if accounts:   # characters of their WoW accounts, linked or not
        chars += db.q(f"SELECT charkey, name FROM characters WHERE server_id = ? AND account IN ({_marks(accounts)})",
                      (server_id, *accounts))
    keys = sorted({c["charkey"] for c in chars})
    names = sorted({c["name"] for c in chars if c["name"]})
    lower_names = sorted({n.lower() for n in names})
    dkp_targets = [f"u:{user_id}"] + [f"c:{n}" for n in names]
    me = f"u:{user_id}"
    out = {"characters": len(keys)}

    # their characters' game data
    for table in ("quests", "gold_days", "professions", "char_recipes", "inventory", "seen"):
        _in(db, f"DELETE FROM {table} WHERE server_id = ? AND charkey IN ({{in}})", server_id, keys)
    _in(db, "DELETE FROM roster WHERE server_id = ? AND lower(name) IN ({in})", server_id, lower_names)

    # events, LFG
    out["signups"] = db.conn.execute(
        f"""DELETE FROM signups WHERE event_id IN (SELECT id FROM events WHERE server_id = ?)
            AND (user_id = ? OR who = ? {"OR charkey IN (" + _marks(keys) + ")" if keys else ""})""",
        (server_id, user_id, me, *keys)).rowcount
    db.conn.execute("UPDATE events SET created_by = 0 WHERE server_id = ? AND created_by = ?", (server_id, user_id))
    _in(db, "UPDATE events SET created_char = NULL WHERE server_id = ? AND created_char IN ({in})", server_id, keys)
    out["lfg_posts"] = db.conn.execute(
        f"""DELETE FROM lfg_posts WHERE server_id = ? AND (user_id = ?
            {"OR charkey IN (" + _marks(keys) + ")" if keys else ""})""", (server_id, user_id, *keys)).rowcount
    for row in db.q("SELECT id, joiners FROM lfg_posts WHERE server_id = ? AND joiners != ''", (server_id,)):
        ids = [x for x in row["joiners"].split(",") if x and x != str(user_id)]
        if ",".join(ids) != row["joiners"]:
            db.conn.execute("UPDATE lfg_posts SET joiners = ? WHERE id = ?", (",".join(ids), row["id"]))

    # DKP and loot: their own entries go; their name comes off entries they made
    out["dkp_entries"] = _in(db, "DELETE FROM dkp_ledger WHERE server_id = ? AND target IN ({in})",
                             server_id, dkp_targets)
    out["loot"] = _in(db, "DELETE FROM loot WHERE server_id = ? AND target IN ({in})", server_id, dkp_targets)
    out["loot"] += _in(db, "DELETE FROM loot WHERE server_id = ? AND lower(winner) IN ({in})", server_id, lower_names)
    _in(db, "UPDATE loot SET by_charkey = NULL WHERE server_id = ? AND by_charkey IN ({in})", server_id, keys)
    _in(db, "UPDATE dkp_ledger SET by_name = NULL WHERE server_id = ? AND lower(by_name) IN ({in})",
        server_id, lower_names)

    # Kill on Sight: their bounties go; their name comes off entries
    _in(db, "DELETE FROM kos_bounties WHERE server_id = ? AND poster_key IN ({in})", server_id, keys)
    _in(db, "UPDATE kos SET added_by = NULL, added_by_key = NULL WHERE server_id = ? AND added_by_key IN ({in})",
        server_id, keys)
    _in(db, "UPDATE kos SET claimed_by = NULL WHERE server_id = ? AND lower(claimed_by) IN ({in})",
        server_id, lower_names)

    # linking
    _in(db, "DELETE FROM characters WHERE server_id = ? AND charkey IN ({in})", server_id, keys)
    for table in ("accounts", "tokens", "link_codes"):
        db.conn.execute(f"DELETE FROM {table} WHERE server_id = ? AND user_id = ?", (server_id, user_id))
    db.conn.execute("INSERT OR REPLACE INTO forgotten VALUES (?,?,?)", (server_id, user_id, now))
    db.conn.commit()
    return out


def is_forgotten(db: Database, server_id: int, user_id: int) -> bool:
    return db.one("SELECT 1 FROM forgotten WHERE server_id = ? AND user_id = ?", (server_id, user_id)) is not None


def remember(db: Database, server_id: int, user_id: int) -> None:
    """They linked again on purpose (/link): automatic linking is allowed again."""
    db.conn.execute("DELETE FROM forgotten WHERE server_id = ? AND user_id = ?", (server_id, user_id))


# --- whole servers --------------------------------------------------------------------
def server_tables(db: Database) -> list[str]:
    """Every table with a server_id column (game data shared by all servers has none)."""
    out = []
    for (name,) in db.conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'"):
        cols = {r[1] for r in db.conn.execute(f"PRAGMA table_info({name})")}
        if "server_id" in cols and name != "servers":
            out.append(name)
    return out


def purge_server(db: Database, server_id: int) -> None:
    """Delete everything stored for one server."""
    db.conn.execute("DELETE FROM signups WHERE event_id IN (SELECT id FROM events WHERE server_id = ?)", (server_id,))
    for table in server_tables(db):
        db.conn.execute(f"DELETE FROM {table} WHERE server_id = ?", (server_id,))
    db.conn.execute("DELETE FROM servers WHERE server_id = ?", (server_id,))
    db.conn.commit()


def sync_servers(db: Database, present: set[int], now: int | None = None) -> None:
    """Note which servers the bot is in: newly missing ones start their countdown,
    ones it's back in stop it."""
    now = int(time.time()) if now is None else now
    for row in db.q("SELECT server_id, left_at FROM servers"):
        sid = row["server_id"]
        if sid in present and row["left_at"] is not None:
            db.conn.execute("UPDATE servers SET left_at = NULL WHERE server_id = ?", (sid,))
        elif sid not in present and row["left_at"] is None:
            db.conn.execute("UPDATE servers SET left_at = ? WHERE server_id = ?", (now, sid))
    db.conn.commit()


def mark_left(db: Database, server_id: int, now: int | None = None) -> None:
    now = int(time.time()) if now is None else now
    db.run("UPDATE servers SET left_at = COALESCE(left_at, ?) WHERE server_id = ?", (now, server_id))


def mark_back(db: Database, server_id: int) -> None:
    db.run("UPDATE servers SET left_at = NULL WHERE server_id = ?", (server_id,))


def purge_due(db: Database, now: int | None = None, days: int = PURGE_AFTER_DAYS) -> list[int]:
    """Delete servers the bot left more than `days` ago. Returns their ids."""
    now = int(time.time()) if now is None else now
    due = [r["server_id"] for r in db.q("SELECT server_id FROM servers WHERE left_at IS NOT NULL AND left_at < ?",
                                        (now - days * 86400,))]
    for sid in due:
        purge_server(db, sid)
    return due
