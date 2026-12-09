"""Wowhead lookups for WoW Forever items and spells (nothing needed in game).

Endpoints (checked 2026-12-06):
    search   https://www.wowhead.com/forever/search/suggestions-template?q=<text>
             -> {"results": [{"type": 3|6|..., "id", "name", "icon", "quality"?}, ...]}
             type 3 = item, 5 = quest, 6 = spell
    tooltip  https://nether.wowhead.com/tooltip/<item|spell|quest>/<id>?dataEnv=16&locale=0
             -> {"name", "quality"?, "icon", "tooltip": "<html>"}
             dataEnv 16 = WoW Forever (without it you get retail data)
    icon     https://wow.zamimg.com/images/wow/icons/large/<icon>.jpg
    page     https://www.wowhead.com/forever/<item|spell|quest>=<id>

Results are cached in SQLite so each item is fetched from Wowhead once a week
at most. Wowhead has no official API; we keep requests low and polite.
"""
from __future__ import annotations

import asyncio
import html
import json
import re
import time
from dataclasses import dataclass

import aiohttp

DATA_ENV = 16
SEARCH_URL = "https://www.wowhead.com/forever/search/suggestions-template"
TOOLTIP_URL = "https://nether.wowhead.com/tooltip/{kind}/{id}"
ICON_URL = "https://wow.zamimg.com/images/wow/icons/large/{icon}.jpg"
PAGE_URL = "https://www.wowhead.com/forever/{kind}={id}"
USER_AGENT = "PBGuildToolsBot/0.1 (Discord guild bot)"

TYPE_KINDS = {3: "item", 5: "quest", 6: "spell"}
TOOLTIP_TTL = 7 * 24 * 3600
SEARCH_TTL = 24 * 3600

QUALITY_COLORS = {
    0: 0x9D9D9D, 1: 0xFFFFFF, 2: 0x1EFF00, 3: 0x0070DD,
    4: 0xA335EE, 5: 0xFF8000, 6: 0xE6CC80, 7: 0x00CCFF,
}
QUALITY_NAMES = {0: "Poor", 1: "Common", 2: "Uncommon", 3: "Rare", 4: "Epic", 5: "Legendary", 6: "Artifact", 7: "Heirloom"}

CACHE_SCHEMA = """
CREATE TABLE IF NOT EXISTS wowhead_cache (
    key         TEXT PRIMARY KEY,      -- "tooltip:item:19019" or "search:thunderfury"
    data        TEXT NOT NULL,         -- JSON
    fetched_at  INTEGER NOT NULL
);
"""


@dataclass
class Entity:
    kind: str           # item | spell | quest
    id: int
    name: str
    icon: str | None
    quality: int | None
    text: str           # tooltip as plain text (lines)

    @property
    def url(self) -> str:
        return PAGE_URL.format(kind=self.kind, id=self.id)

    @property
    def icon_url(self) -> str | None:
        return ICON_URL.format(icon=self.icon) if self.icon else None

    @property
    def color(self) -> int:
        return QUALITY_COLORS.get(self.quality if self.quality is not None else 1, 0xFFFFFF)


@dataclass
class SearchHit:
    kind: str
    id: int
    name: str
    icon: str | None
    quality: int | None


# --------------------------------------------------------------------------------
# Tooltip HTML -> readable text
# --------------------------------------------------------------------------------
_MONEY = re.compile(r'<span class="money(gold|silver|copper)">([\d,]+)</span>')
_BREAKS = re.compile(r"<br\s*/?>|</tr>|</?div[^>]*>|</p>|</?table[^>]*>", re.I)
_TAGS = re.compile(r"<[^>]+>")
_COMMENTS = re.compile(r"<!--.*?-->", re.S)
_SPACES = re.compile(r"[ \t ]+")


def tooltip_to_text(tooltip_html: str, max_lines: int = 25) -> str:
    """Wowhead tooltip HTML -> plain lines, roughly as shown in game."""
    s = _COMMENTS.sub("", tooltip_html or "")
    s = _MONEY.sub(lambda m: f"{m.group(2)}{m.group(1)[0]} ", s)
    s = re.sub(r"</th>|</td>", " ", s, flags=re.I)
    s = _BREAKS.sub("\n", s)
    s = _TAGS.sub("", s)
    s = html.unescape(s)
    lines = []
    for line in s.split("\n"):
        line = _SPACES.sub(" ", line).strip()
        if line and (not lines or line != lines[-1]):
            lines.append(line)
    return "\n".join(lines[:max_lines])


# --------------------------------------------------------------------------------
# Client
# --------------------------------------------------------------------------------
class Wowhead:
    def __init__(self, conn, session: aiohttp.ClientSession | None = None,
                 max_concurrent: int = 3, now=time.time):
        self.conn = conn
        self.conn.executescript(CACHE_SCHEMA)
        self.conn.commit()
        self._session = session
        self._own_session = session is None
        self._sem = asyncio.Semaphore(max_concurrent)
        self._now = now

    async def close(self) -> None:
        if self._own_session and self._session:
            await self._session.close()

    def _http(self) -> aiohttp.ClientSession:
        if self._session is None or self._session.closed:
            self._session = aiohttp.ClientSession(
                headers={"User-Agent": USER_AGENT, "Accept": "application/json"},
                timeout=aiohttp.ClientTimeout(total=10))
        return self._session

    # --- cache ---------------------------------------------------------------
    def _cached(self, key: str, ttl: int):
        row = self.conn.execute("SELECT data, fetched_at FROM wowhead_cache WHERE key = ?", (key,)).fetchone()
        if row and self._now() - row[1] < ttl:
            return json.loads(row[0])
        return None

    def _store(self, key: str, data) -> None:
        self.conn.execute("INSERT OR REPLACE INTO wowhead_cache VALUES (?,?,?)",
                          (key, json.dumps(data), int(self._now())))
        self.conn.commit()

    async def _get_json(self, url: str, params: dict):
        async with self._sem:
            async with self._http().get(url, params=params) as resp:
                if resp.status != 200:
                    return None
                try:
                    return await resp.json(content_type=None)
                except (ValueError, aiohttp.ContentTypeError):
                    return None

    # --- public ----------------------------------------------------------------
    async def search(self, text: str, kinds: tuple[str, ...] = ("item", "spell")) -> list[SearchHit]:
        q = " ".join(text.lower().split())[:60]
        if len(q) < 2:
            return []
        key = f"search:{q}"
        data = self._cached(key, SEARCH_TTL)
        if data is None:
            data = await self._get_json(SEARCH_URL, {"q": q})
            if data is None:
                return []
            data = {"results": data.get("results") or []}
            self._store(key, data)
        hits = []
        for r in data["results"]:
            kind = TYPE_KINDS.get(r.get("type"))
            if kind in kinds and r.get("id") and r.get("name"):
                hits.append(SearchHit(kind, int(r["id"]), r["name"], r.get("icon"), r.get("quality")))
        return hits

    async def get(self, kind: str, entity_id: int) -> Entity | None:
        key = f"tooltip:{kind}:{entity_id}"
        data = self._cached(key, TOOLTIP_TTL)
        if data is None:
            data = await self._get_json(TOOLTIP_URL.format(kind=kind, id=entity_id),
                                        {"dataEnv": DATA_ENV, "locale": 0})
            if not data or "error" in data or "name" not in data:
                return None
            data = {k: data.get(k) for k in ("name", "quality", "icon", "tooltip")}
            self._store(key, data)
        return Entity(kind=kind, id=entity_id, name=data["name"], icon=data.get("icon"),
                      quality=data.get("quality") if kind == "item" else None,
                      text=tooltip_to_text(data.get("tooltip") or ""))

    async def find(self, text: str, kinds: tuple[str, ...] = ("item", "spell"),
                   exact: bool = False) -> Entity | None:
        """Best match for a name. exact=True only accepts a case-insensitive exact name."""
        hits = await self.search(text, kinds)
        wanted = text.strip().lower()
        exact_hits = [h for h in hits if h.name.lower() == wanted]
        # Prefer items over spells, then Wowhead's own order (popularity).
        order = {k: i for i, k in enumerate(kinds)}
        pool = exact_hits if (exact or exact_hits) else hits
        if not pool:
            return None
        best = sorted(pool, key=lambda h: order.get(h.kind, 9))[0]
        return await self.get(best.kind, best.id)
