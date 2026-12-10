"""A small cover picture for each lesson.

`cover.jpg` (or `folder`/`front`) wins; otherwise the first page of a PDF,
which is usually the cover; otherwise any picture in the lesson.
"""

import posixpath
import threading
from pathlib import Path

import pypdfium2
from PIL import Image

_NAMES = ("cover", "folder", "front")
_SIZE = (240, 336)
# PDFium must not be used from two threads at once.
_lock = threading.Lock()


def pick_cover(items: list[dict]) -> dict | None:
    """`items` are dicts with kind and path, in the lesson's order."""
    images = [i for i in items if i["kind"] == "image"]

    def stem(item):
        return posixpath.basename(item["path"]).rsplit(".", 1)[0].lower()

    # Nearest the top folder first.
    by_depth = sorted(images, key=lambda i: i["path"].count("/"))
    for name in _NAMES:
        for item in by_depth:
            if stem(item) == name:
                return item
    for item in by_depth:
        if any(name in stem(item) for name in ("cover", "front")):
            return item
    pdf = next((i for i in items if i["kind"] == "pdf"), None)
    return pdf or (by_depth[0] if by_depth else None)


def make_thumbnail(source: Path, kind: str, target: Path, wait: float = -1) -> bool:
    """False if another cover was still being made after `wait` seconds."""
    if not _lock.acquire(timeout=wait):
        return False
    try:
        if kind == "pdf":
            document = pypdfium2.PdfDocument(source)
            try:
                page = document[0]
                image = page.render(scale=_SIZE[0] / page.get_width()).to_pil()
            finally:
                document.close()
        else:
            image = Image.open(source)
        image = image.convert("RGB")
        image.thumbnail(_SIZE)
        target.parent.mkdir(parents=True, exist_ok=True)
        partial = target.with_suffix(".part")
        image.save(partial, "JPEG", quality=80)
        partial.replace(target)
        return True
    finally:
        _lock.release()
