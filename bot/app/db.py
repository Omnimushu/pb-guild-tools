"""SQLite storage. Every table is keyed by Discord server so one bot can serve
many guilds (needed for a public release)."""
from __future__ import annotations

import hashlib
import secrets
import sqlite3
import time

SCHEMA = """
CREATE TABLE IF NOT EXISTS servers (
    server_id       INTEGER PRIMARY KEY,
    lfg_channel_id  INTEGER,
    lfg_hours       REAL NOT NULL DEFAULT 2,
    announce_channel_id INTEGER,        -- level-ups, loot awards, new events, MOTD
    tz_offset       REAL NOT NULL DEFAULT 0,    -- hours from UTC for /event times
    loot_rank       INTEGER NOT NULL DEFAULT 1, -- guild rank index allowed to award loot (0 = GM)
    motd            TEXT,
    motd_at         INTEGER,
    motd_by         TEXT,
    trade_channel_id INTEGER,
    audit_channel_id INTEGER,           -- admins only: DKP, loot, KoS and role changes
    member_role_id  INTEGER,
    officer_role_id INTEGER,
    welcome_dm      INTEGER NOT NULL DEFAULT 1,
    feed_v          INTEGER NOT NULL DEFAULT 0, -- version of the data last sent to the game
    events_channel_id INTEGER,                  -- where events made in game are posted (else announce)
    left_at         INTEGER,                    -- the bot was removed from this server (data purged later)
    data_id         TEXT                        -- random; new whenever this server's data starts empty,
                                                -- so addons know to send everything again
);
CREATE TABLE IF NOT EXISTS tokens (
    token_hash  TEXT PRIMARY KEY,
    server_id   INTEGER NOT NULL,
    user_id     INTEGER NOT NULL,
    scope       TEXT NOT NULL,          -- 'relay' (any guild member's data) or 'personal'
    created_at  INTEGER NOT NULL,
    last_used   INTEGER
);
CREATE TABLE IF NOT EXISTS link_codes (
    code        TEXT PRIMARY KEY,
    server_id   INTEGER NOT NULL,
    user_id     INTEGER NOT NULL,
    expires_at  INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS characters (
    server_id   INTEGER NOT NULL,
    charkey     TEXT NOT NULL,          -- "Drakeo Hirashi-PvE"
    name        TEXT,
    user_id     INTEGER,                -- linked Discord user, if any
    class       TEXT,
    race        TEXT,
    level       INTEGER,
    guild       TEXT,
    guild_rank  TEXT,
    zone        TEXT,
    last_seen   INTEGER,
    account     TEXT,                   -- random id shared by a WoW account's characters
    money       INTEGER,                -- copper
    rank_index  INTEGER,                -- guild rank index (0 = guild master)
    PRIMARY KEY (server_id, charkey)
);
CREATE TABLE IF NOT EXISTS accounts (       -- WoW account -> Discord user (links alts)
    server_id   INTEGER NOT NULL,
    account     TEXT NOT NULL,
    user_id     INTEGER NOT NULL,
    PRIMARY KEY (server_id, account)
);
CREATE TABLE IF NOT EXISTS quests (
    server_id   INTEGER NOT NULL,
    charkey     TEXT NOT NULL,
    quest_id    INTEGER NOT NULL,
    progress    TEXT,                   -- "4/8,1/1"
    complete    INTEGER NOT NULL DEFAULT 0,
    updated_at  INTEGER NOT NULL,
    PRIMARY KEY (server_id, charkey, quest_id)
);
CREATE TABLE IF NOT EXISTS quest_info (    -- game data, shared by all servers
    quest_id    INTEGER PRIMARY KEY,
    title       TEXT,
    level       INTEGER,
    zone        TEXT,
    grp         INTEGER,
    elite       INTEGER
);
CREATE TABLE IF NOT EXISTS seen (          -- duplicate filter (several relays)
    server_id   INTEGER NOT NULL,
    charkey     TEXT NOT NULL,
    seq         TEXT NOT NULL,
    at          INTEGER NOT NULL,
    PRIMARY KEY (server_id, charkey, seq)
);
-- Discord channels Blizzard syncs with the game (seen from its app's messages).
-- Kill on Sight: enemy players, and bounties (copper) paid by hand by their posters.
CREATE TABLE IF NOT EXISTS kos (
    server_id   INTEGER NOT NULL,
    nkey        TEXT NOT NULL,          -- name without spaces/hyphens, lowercase
    name        TEXT NOT NULL,
    reason      TEXT,
    level       INTEGER,
    class       TEXT,
    race        TEXT,
    added_by    TEXT,                   -- character name
    added_by_key TEXT,                  -- charkey
    updated_at  INTEGER NOT NULL,
    kills       INTEGER NOT NULL DEFAULT 0,
    claimed_by  TEXT,
    claimed_at  INTEGER,
    PRIMARY KEY (server_id, nkey)
);
CREATE TABLE IF NOT EXISTS kos_bounties (
    server_id   INTEGER NOT NULL,
    nkey        TEXT NOT NULL,
    poster_key  TEXT NOT NULL,          -- charkey of whoever pays
    poster      TEXT NOT NULL,          -- their character name
    copper      INTEGER NOT NULL,
    at          INTEGER NOT NULL,
    PRIMARY KEY (server_id, nkey, poster_key)
);
-- People who used /forgetme: never linked automatically again (only by their own /link).
CREATE TABLE IF NOT EXISTS forgotten (
    server_id   INTEGER NOT NULL,
    user_id     INTEGER NOT NULL,
    at          INTEGER NOT NULL,
    PRIMARY KEY (server_id, user_id)
);
CREATE TABLE IF NOT EXISTS game_channels (
    channel_id  INTEGER PRIMARY KEY,
    server_id   INTEGER NOT NULL,
    last_seen   INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS relays (
    server_id   INTEGER NOT NULL,
    name        TEXT NOT NULL,
    last_seen   INTEGER NOT NULL,
    PRIMARY KEY (server_id, name)
);
CREATE TABLE IF NOT EXISTS lfg_posts (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    server_id   INTEGER NOT NULL,
    channel_id  INTEGER NOT NULL,
    message_id  INTEGER,
    user_id     INTEGER NOT NULL,
    charkey     TEXT NOT NULL,
    quest_id    INTEGER NOT NULL,
    note        TEXT,
    created_at  INTEGER NOT NULL,
    expires_at  INTEGER NOT NULL,
    status      TEXT NOT NULL DEFAULT 'open',   -- open | closed
    closed_why  TEXT,
    joiners     TEXT NOT NULL DEFAULT ''        -- comma-separated user ids
);
CREATE INDEX IF NOT EXISTS lfg_open ON lfg_posts (status, server_id, quest_id);

-- Gold: one row per character per day, income/expense by source as "src:copper,..."
CREATE TABLE IF NOT EXISTS gold_days (
    server_id   INTEGER NOT NULL,
    charkey     TEXT NOT NULL,
    day         TEXT NOT NULL,          -- "20261206" (player's local date)
    income      TEXT NOT NULL DEFAULT '',
    expense     TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (server_id, charkey, day)
);

-- Guild roster as seen by an officer's addon
CREATE TABLE IF NOT EXISTS roster (
    server_id   INTEGER NOT NULL,
    name        TEXT NOT NULL,          -- "Drakeo Hirashi"
    rank        TEXT,
    rank_index  INTEGER,
    level       INTEGER,
    class       TEXT,
    last_days   INTEGER,                -- days since last online (0 = today)
    updated_at  INTEGER NOT NULL,
    PRIMARY KEY (server_id, name)
);

-- Professions
CREATE TABLE IF NOT EXISTS professions (
    server_id   INTEGER NOT NULL,
    charkey     TEXT NOT NULL,
    profession  TEXT NOT NULL,
    rank        INTEGER,
    max_rank    INTEGER,
    updated_at  INTEGER NOT NULL,
    PRIMARY KEY (server_id, charkey, profession)
);
CREATE TABLE IF NOT EXISTS recipes (        -- game data, shared by all servers
    recipe_id   INTEGER PRIMARY KEY,
    name        TEXT,
    profession  TEXT
);
CREATE TABLE IF NOT EXISTS char_recipes (
    server_id   INTEGER NOT NULL,
    charkey     TEXT NOT NULL,
    recipe_id   INTEGER NOT NULL,
    PRIMARY KEY (server_id, charkey, recipe_id)
);

-- Bags and bank
CREATE TABLE IF NOT EXISTS items (          -- game data, shared by all servers
    item_id     INTEGER PRIMARY KEY,
    name        TEXT
);
CREATE TABLE IF NOT EXISTS inventory (
    server_id   INTEGER NOT NULL,
    charkey     TEXT NOT NULL,
    location    TEXT NOT NULL,          -- 'bags' | 'bank'
    item_id     INTEGER NOT NULL,
    count       INTEGER NOT NULL,
    PRIMARY KEY (server_id, charkey, location, item_id)
);

-- Events and signups
CREATE TABLE IF NOT EXISTS events (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    server_id   INTEGER NOT NULL,
    channel_id  INTEGER,
    message_id  INTEGER,
    title       TEXT NOT NULL,
    description TEXT,
    starts_at   INTEGER NOT NULL,       -- unix time
    created_by  INTEGER NOT NULL,           -- Discord user id (0 = made in game by an unlinked character)
    status      TEXT NOT NULL DEFAULT 'open',   -- open | cancelled
    kind        TEXT NOT NULL DEFAULT 'event',  -- event | raid
    size        INTEGER NOT NULL DEFAULT 0,     -- raid size (0 = no limit)
    team        TEXT,                   -- raid team label, e.g. "Team A"
    nonce       TEXT,                   -- made in game: the creator's id for it (no duplicates)
    on_calendar INTEGER NOT NULL DEFAULT 0, -- someone added it to the in-game guild calendar
    created_char TEXT                   -- made in game: the creator's character
);
CREATE TABLE IF NOT EXISTS signups (
    event_id    INTEGER NOT NULL,
    who         TEXT NOT NULL,          -- "u:<discord id>" or "c:<charkey>"
    user_id     INTEGER,
    charkey     TEXT,
    status      TEXT NOT NULL,          -- yes | maybe | no
    updated_at  INTEGER NOT NULL,
    role        TEXT,                   -- tank | healer | dps (raids)
    roster      TEXT,                   -- officers: 'in' (accepted) | 'out' (bench) | NULL (not decided)
    PRIMARY KEY (event_id, who)
);

-- DKP and loot. target = "u:<discord id>" for linked members, else "c:<character name>"
CREATE TABLE IF NOT EXISTS dkp_ledger (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    server_id   INTEGER NOT NULL,
    target      TEXT NOT NULL,
    amount      INTEGER NOT NULL,
    reason      TEXT,
    by_name     TEXT,
    at          INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS loot (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    server_id   INTEGER NOT NULL,
    item_id     INTEGER,
    item_name   TEXT,
    winner      TEXT NOT NULL,          -- character name as typed in game
    target      TEXT NOT NULL,
    cost        INTEGER NOT NULL DEFAULT 0,
    by_charkey  TEXT,
    at          INTEGER NOT NULL
);
"""


def hash_token(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


class Database:
    def __init__(self, path: str):
        # The bot uses one event loop thread; tests run the API on another.
        self.conn = sqlite3.connect(path, check_same_thread=False)
        self.conn.row_factory = sqlite3.Row
        self.conn.execute("PRAGMA journal_mode=WAL")
        self._migrate()
        self.conn.executescript(SCHEMA)
        self._migrate()          # also covers columns missing from SCHEMA's CREATE TABLE
        self.conn.commit()

    # Columns added after the first release: (table, column, declaration).
    _ADDED_COLUMNS = [
        ("characters", "account", "TEXT"),
        ("characters", "money", "INTEGER"),
        ("characters", "rank_index", "INTEGER"),
        ("servers", "announce_channel_id", "INTEGER"),
        ("servers", "tz_offset", "REAL NOT NULL DEFAULT 0"),
        ("servers", "loot_rank", "INTEGER NOT NULL DEFAULT 1"),
        ("servers", "motd", "TEXT"),
        ("servers", "motd_at", "INTEGER"),
        ("servers", "motd_by", "TEXT"),
        ("servers", "trade_channel_id", "INTEGER"),
        ("servers", "audit_channel_id", "INTEGER"),
        ("servers", "member_role_id", "INTEGER"),
        ("servers", "officer_role_id", "INTEGER"),
        ("servers", "welcome_dm", "INTEGER NOT NULL DEFAULT 1"),
        ("servers", "feed_v", "INTEGER NOT NULL DEFAULT 0"),
        ("servers", "events_channel_id", "INTEGER"),
        ("servers", "left_at", "INTEGER"),
        ("servers", "data_id", "TEXT"),
        ("events", "kind", "TEXT NOT NULL DEFAULT 'event'"),
        ("events", "size", "INTEGER NOT NULL DEFAULT 0"),
        ("events", "team", "TEXT"),
        ("events", "nonce", "TEXT"),
        ("events", "on_calendar", "INTEGER NOT NULL DEFAULT 0"),
        ("events", "created_char", "TEXT"),
        ("signups", "role", "TEXT"),
        ("signups", "roster", "TEXT"),
    ]

    def _migrate(self) -> None:
        """Bring databases made by older versions up to date."""
        for table, column, decl in self._ADDED_COLUMNS:
            cols = {r[1] for r in self.conn.execute(f"PRAGMA table_info({table})")}
            if cols and column not in cols:   # table exists but predates the column
                self.conn.execute(f"ALTER TABLE {table} ADD COLUMN {column} {decl}")

    def q(self, sql: str, args: tuple = ()) -> list[sqlite3.Row]:
        return self.conn.execute(sql, args).fetchall()

    def one(self, sql: str, args: tuple = ()) -> sqlite3.Row | None:
        return self.conn.execute(sql, args).fetchone()

    def run(self, sql: str, args: tuple = ()) -> sqlite3.Cursor:
        cur = self.conn.execute(sql, args)
        self.conn.commit()
        return cur

    # --- servers -----------------------------------------------------------
    def server(self, server_id: int) -> sqlite3.Row:
        self.conn.execute("INSERT OR IGNORE INTO servers (server_id) VALUES (?)", (server_id,))
        self.conn.execute("UPDATE servers SET data_id = lower(hex(randomblob(4))) "
                          "WHERE server_id = ? AND data_id IS NULL", (server_id,))
        return self.one("SELECT * FROM servers WHERE server_id = ?", (server_id,))

    def set_lfg(self, server_id: int, channel_id: int | None, hours: float | None) -> None:
        self.server(server_id)
        if channel_id is not None:
            self.run("UPDATE servers SET lfg_channel_id = ? WHERE server_id = ?", (channel_id, server_id))
        if hours is not None:
            self.run("UPDATE servers SET lfg_hours = ? WHERE server_id = ?", (hours, server_id))

    # --- tokens --------------------------------------------------------------
    def new_token(self, server_id: int, user_id: int, scope: str) -> str:
        """Creates a token, replacing the user's previous one of the same scope."""
        token = secrets.token_urlsafe(24)
        self.conn.execute("DELETE FROM tokens WHERE server_id = ? AND user_id = ? AND scope = ?",
                          (server_id, user_id, scope))
        self.conn.execute(
            "INSERT INTO tokens (token_hash, server_id, user_id, scope, created_at) VALUES (?,?,?,?,?)",
            (hash_token(token), server_id, user_id, scope, int(time.time())))
        self.conn.commit()
        return token

    def check_token(self, token: str) -> sqlite3.Row | None:
        row = self.one("SELECT * FROM tokens WHERE token_hash = ?", (hash_token(token),))
        if row:
            self.run("UPDATE tokens SET last_used = ? WHERE token_hash = ?", (int(time.time()), row["token_hash"]))
        return row

    # --- linking -------------------------------------------------------------
    def new_link_code(self, server_id: int, user_id: int, minutes: int = 24 * 60) -> str:
        alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        code = "".join(secrets.choice(alphabet) for _ in range(6))
        self.run("DELETE FROM link_codes WHERE expires_at < ?", (int(time.time()),))
        self.run("INSERT OR REPLACE INTO link_codes VALUES (?,?,?,?)",
                 (code, server_id, user_id, int(time.time()) + minutes * 60))
        return code

    def user_accounts(self, server_id: int, user_id: int) -> set[str]:
        return {r["account"] for r in self.q("SELECT account FROM accounts WHERE server_id = ? AND user_id = ?",
                                             (server_id, user_id))}

    # --- characters and quests ----------------------------------------------
    def user_characters(self, server_id: int, user_id: int) -> list[sqlite3.Row]:
        return self.q("SELECT * FROM characters WHERE server_id = ? AND user_id = ? ORDER BY last_seen DESC",
                      (server_id, user_id))

    def user_quests(self, server_id: int, user_id: int) -> list[sqlite3.Row]:
        return self.q(
            """SELECT q.*, i.title, i.level AS quest_level, i.zone, i.grp, i.elite,
                      c.name, c.level AS char_level, c.class
               FROM quests q
               JOIN characters c ON c.server_id = q.server_id AND c.charkey = q.charkey
               LEFT JOIN quest_info i ON i.quest_id = q.quest_id
               WHERE q.server_id = ? AND c.user_id = ?
               ORDER BY q.updated_at DESC""",
            (server_id, user_id))

    def quest_holders(self, server_id: int, quest_id: int) -> list[sqlite3.Row]:
        return self.q(
            """SELECT q.*, c.name, c.level AS char_level, c.class, c.user_id
               FROM quests q
               JOIN characters c ON c.server_id = q.server_id AND c.charkey = q.charkey
               WHERE q.server_id = ? AND q.quest_id = ?
               ORDER BY q.updated_at DESC""",
            (server_id, quest_id))

    def quest_info(self, quest_id: int) -> sqlite3.Row | None:
        return self.one("SELECT * FROM quest_info WHERE quest_id = ?", (quest_id,))

    def character(self, server_id: int, charkey: str) -> sqlite3.Row | None:
        return self.one("SELECT * FROM characters WHERE server_id = ? AND charkey = ?", (server_id, charkey))

    # --- LFG posts -------------------------------------------------------------
    def open_posts(self, server_id: int | None = None, quest_id: int | None = None,
                   charkey: str | None = None) -> list[sqlite3.Row]:
        sql, args = "SELECT * FROM lfg_posts WHERE status = 'open'", []
        if server_id is not None:
            sql += " AND server_id = ?"; args.append(server_id)
        if quest_id is not None:
            sql += " AND quest_id = ?"; args.append(quest_id)
        if charkey is not None:
            sql += " AND charkey = ?"; args.append(charkey)
        return self.q(sql, tuple(args))

    def post_by_message(self, message_id: int) -> sqlite3.Row | None:
        return self.one("SELECT * FROM lfg_posts WHERE message_id = ?", (message_id,))

    def post(self, post_id: int) -> sqlite3.Row | None:
        return self.one("SELECT * FROM lfg_posts WHERE id = ?", (post_id,))
