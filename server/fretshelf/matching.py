"""Guess which PDF goes with which video or audio file, from their names.

These are only suggestions: the user confirms them, so when two PDFs fit
equally well we suggest nothing.
"""

import re

MEDIA = ("video", "audio", "dvd")


def _words(title: str) -> list[str]:
    # "Lesson_03" and "lesson 3" are the same name.
    return [str(int(w)) if w.isdigit() else w for w in re.findall(r"\d+|[^\W\d_]+", title.lower())]


def _numbers(title: str) -> list[str]:
    return [w for w in _words(title) if w.isdigit()]


def suggest_links(items: list[dict]) -> list[dict]:
    """`items` are dicts with id, kind, title and section."""
    pdfs = [i for i in items if i["kind"] == "pdf"]
    # With a single PDF there is nothing to choose.
    if len(pdfs) < 2:
        return []
    suggestions = []
    for media in (i for i in items if i["kind"] in MEDIA):
        for key in (_words, _numbers):
            wanted = key(media["title"])
            found = [p for p in pdfs if wanted and key(p["title"]) == wanted]
            # "DVD1/01" belongs with the "01" on the same disc.
            found = [p for p in found if p["section"] == media["section"]] or found
            if len(found) == 1:
                suggestions.append({"media_id": media["id"], "document_id": found[0]["id"], "page": 1})
                break
    return suggestions
