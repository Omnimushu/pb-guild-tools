"""LFG helpers that don't need Discord: quest matching and text formatting."""
from __future__ import annotations

import difflib
import re

CLASS_NAMES = {
    "WARRIOR": "Warrior", "PALADIN": "Paladin", "HUNTER": "Hunter", "ROGUE": "Rogue",
    "PRIEST": "Priest", "SHAMAN": "Shaman", "MAGE": "Mage", "WARLOCK": "Warlock",
    "DRUID": "Druid", "DEATHKNIGHT": "Death Knight", "MONK": "Monk",
}

_WORD = re.compile(r"[a-z0-9']+")


def _norm(s: str) -> str:
    return " ".join(_WORD.findall((s or "").lower()))


def match_quests(query: str, quests: list) -> list:
    """Rank a user's quests against typed text ("defias", "crown earth", ...).

    Returns the matching rows, best first. An exact or clearly-best match
    comes back alone so the caller can post it straight away.
    """
    q = _norm(query)
    if not q:
        return list(quests)
    scored = []
    for row in quests:
        title = _norm(row["title"] or "")
        if not title:
            continue
        if title == q:
            score = 100.0
        elif q in title:
            score = 80.0 + 10.0 * len(q) / len(title)
        elif all(word in title for word in q.split()):
            score = 70.0
        else:
            score = 60.0 * difflib.SequenceMatcher(None, q, title).ratio()
        if score >= 35:
            scored.append((score, row))
    scored.sort(key=lambda x: -x[0])
    if not scored:
        return []
    best = scored[0][0]
    if best >= 100 or len(scored) == 1 or best - scored[1][0] >= 15:
        return [scored[0][1]]
    return [row for score, row in scored if best - score < 15]


def quest_url(quest_id: int) -> str:
    return f"https://www.wowhead.com/forever/quest={quest_id}"


def class_name(cls: str | None) -> str:
    return CLASS_NAMES.get((cls or "").upper(), (cls or "").title())


def progress_text(progress: str | None, complete: int | bool) -> str:
    if complete:
        return "✅ ready to turn in"
    parts = [p for p in (progress or "").split(",") if p]
    return " · ".join(parts) if parts else "—"


def char_label(name: str | None, level: int | None, cls: str | None) -> str:
    bits = [name or "?"]
    detail = " ".join(x for x in [f"{level}" if level else "", class_name(cls)] if x)
    if detail:
        bits.append(f"({detail})")
    return " ".join(bits)


def quest_label(title: str | None, level: int | None, zone: str | None, quest_id: int) -> str:
    title = title or f"Quest #{quest_id}"
    detail = ", ".join(x for x in [f"lvl {level}" if level else "", zone or ""] if x)
    return f"{title} ({detail})" if detail else title


def choice_label(row) -> str:
    """Autocomplete text, max 100 chars: 'Title (lvl 18, Westfall) – Drakeo Hirashi'."""
    text = f"{quest_label(row['title'], row['quest_level'], row['zone'], row['quest_id'])} – {row['name']}"
    return text if len(text) <= 100 else text[:99] + "…"


def choice_value(row) -> str:
    return f"{row['quest_id']}@{row['charkey']}"[:100]


def parse_choice(value: str) -> tuple[int, str] | None:
    qid, _, charkey = (value or "").partition("@")
    return (int(qid), charkey) if qid.isdigit() and charkey else None
