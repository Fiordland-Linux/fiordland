"""The built in Fiordland FAQ."""

from __future__ import annotations

import json
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path

DATA = Path(__file__).resolve().parent.parent / "data" / "faq.json"


@dataclass(frozen=True)
class Entry:
    id: str
    title: str
    aliases: tuple[str, ...]
    body: str
    link: str


@lru_cache(maxsize=1)
def entries() -> tuple[Entry, ...]:
    return tuple(Entry(e["id"], e["title"], tuple(e["aliases"]), e["body"], e["link"]) for e in json.loads(DATA.read_text()))


def get(entry_id: str) -> Entry | None:
    return next((e for e in entries() if e.id == entry_id.lower()), None)


def search(query: str, limit: int = 25) -> list[Entry]:
    """Rank entries by how well the query matches their id, title or aliases."""
    q = query.strip().lower()
    if not q:
        return list(entries())[:limit]
    scored: list[tuple[int, Entry]] = []
    for entry in entries():
        names = [entry.id, entry.title.lower(), *entry.aliases]
        score = 0
        for name in names:
            if q == name:
                score = max(score, 100)
            elif name.startswith(q):
                score = max(score, 80)
            elif q in name:
                score = max(score, 60)
        if score == 0 and q in entry.body.lower():
            score = 20
        if score:
            scored.append((score, entry))
    scored.sort(key=lambda pair: (-pair[0], pair[1].title))
    return [entry for _, entry in scored[:limit]]
