"""Live updates through Blizzard's guild chat <-> Discord sync.

When a guild links its chat to a Discord channel (in game: Guild Settings ->
Discord), every guild chat line appears in that channel within seconds, posted
as the player's own Discord account. The addon writes its updates there as
"[GL1]KIND;k=v;..." lines, so the bot gets them live without the sync app.

Trust: only lines Blizzard's app posted count (Discord sets application_id to
Blizzard's app; a line typed into Discord by hand has none). The Discord
author is who sent it, so a character is linked to that account the first
time its update arrives (unless it already belongs to someone else).
"""
from __future__ import annotations

import os

TAG = "[GL1]"
# Blizzard's WoW app on Discord (seen on synced guild chat, 2026-12-07).
DEFAULT_GAME_APPS = {1384671873593512078}


def game_app_ids() -> set[int]:
    extra = {int(x) for x in os.environ.get("GAME_APP_IDS", "").replace(",", " ").split() if x.isdigit()}
    return DEFAULT_GAME_APPS | extra


def parse_line(content: str) -> dict | None:
    """'[GL1]QA;lvl=9;q=933' -> {'kind': 'QA', 'fields': {'lvl': '9', 'q': '933'}}"""
    text = (content or "").strip()
    if not text.startswith(TAG):
        return None
    parts = text[len(TAG):].split(";")
    kind = parts[0].strip()
    if not kind or not kind.isalnum():
        return None
    fields: dict[str, str] = {}
    for part in parts[1:]:
        if "=" in part:
            k, v = part.split("=", 1)
            fields[k.strip()] = v.strip()
    return {"kind": kind, "fields": fields}


def from_game(application_id: int | None, author_is_bot: bool) -> bool:
    """Posted by Blizzard's chat sync (not typed into Discord, not a bot)."""
    return bool(application_id) and application_id in game_app_ids() and not author_is_bot


def scope_for(db, server_id: int, user_id: int, charkey: str) -> dict:
    """A token-like row for Ingestor.ingest: the Discord author's own characters
    only. Officers (by guild rank) may also send the guild roster."""
    char = db.character(server_id, charkey)
    allowed = db.server(server_id)["loot_rank"]
    officer = bool(char and char["user_id"] == user_id and char["rank_index"] is not None
                   and char["rank_index"] <= max(allowed, 1))
    return {"server_id": server_id, "user_id": user_id, "scope": "guildchat", "officer": officer}


def process(ingestor, server_id: int, user_id: int, application_id: int | None, author_is_bot: bool,
            content: str, now: int | None = None):
    """Handle one Discord message. Returns (ours, events, result):
    ours = it's a [GL1] line (delete it); events for the bot; result or None."""
    import time as _time
    parsed = parse_line(content)
    if not parsed:
        return False, [], None
    if not from_game(application_id, author_is_bot):
        return True, [], None                     # typed into Discord by hand: ignore
    now = int(_time.time()) if now is None else now
    f = parsed["fields"]
    charkey = str(f.get("f", "")).strip()
    events = []
    if charkey:
        linked = ingestor.claim(server_id, charkey, user_id, f.get("a"), now)
        if linked:
            events.append(linked)
    token = scope_for(ingestor.db, server_id, user_id, charkey)
    result = ingestor.ingest(token, [parsed], now)
    return True, events + result.events, result
