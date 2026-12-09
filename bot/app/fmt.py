"""Formatting helpers shared by the command modules."""
from __future__ import annotations

import datetime as dt

from .lfg import class_name


def money(copper: int | None) -> str:
    """12345 -> '1g 23s 45c'"""
    if copper is None:
        return "?"
    sign = "-" if copper < 0 else ""
    copper = abs(int(copper))
    g, s, c = copper // 10000, copper // 100 % 100, copper % 100
    if g:
        return f"{sign}{g:,}g {s}s {c}c"
    if s:
        return f"{sign}{s}s {c}c"
    return f"{sign}{c}c"


def parse_sources(text: str | None) -> dict[str, int]:
    """'loot:12,vendor:3' -> {'loot': 12, 'vendor': 3}"""
    out: dict[str, int] = {}
    for part in (text or "").split(","):
        src, _, amount = part.partition(":")
        if src and amount.lstrip("-").isdigit():
            out[src] = out.get(src, 0) + int(amount)
    return out


def add_sources(total: dict[str, int], more: dict[str, int]) -> dict[str, int]:
    for k, v in more.items():
        total[k] = total.get(k, 0) + v
    return total


def sources_line(t: dict[str, int]) -> str:
    items = sorted(t.items(), key=lambda kv: -kv[1])
    return ", ".join(f"{k} {money(v)}" for k, v in items) if items else "—"


def days_back(n: int, today: dt.date | None = None) -> list[str]:
    today = today or dt.datetime.utcnow().date()
    return [(today - dt.timedelta(days=i)).strftime("%Y%m%d") for i in range(n)]


def char_line(row) -> str:
    bits = [f"**{row['name'] or row['charkey']}**"]
    detail = " ".join(x for x in [str(row["level"]) if row["level"] else "", class_name(row["class"])] if x)
    if detail:
        bits.append(detail)
    return " · ".join(bits)


def ago(ts: int | None, now: int) -> str:
    if not ts:
        return "never"
    secs = max(0, now - ts)
    if secs < 3600:
        return f"{secs // 60}m ago"
    if secs < 86400:
        return f"{secs // 3600}h ago"
    return f"{secs // 86400}d ago"
