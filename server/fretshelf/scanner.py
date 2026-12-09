"""Turn a messy folder tree into lessons.

The scanner works on a plain list of relative file paths, so it can be tested
(and previewed from the output of `tree`) without the actual files.

A *lesson* is a folder, or a group of same-named loose files.  Folders such as
"DVD1", "CD", "VIDEO_TS" or "... MP3" are *parts* of the lesson above them.
Anything else that only holds other folders is a *collection* and is descended
into.  Users can override the guess per folder with a rule.
"""

from __future__ import annotations

import hashlib
import posixpath
import re
from dataclasses import dataclass, field

RULES = ("lesson", "collection", "ignore")

KINDS = {
    "video": {"mp4", "m4v", "mov", "mkv", "avi", "flv", "wmv", "mpg", "mpeg", "webm"},
    "audio": {"mp3", "m4a", "ogg", "wav", "wma", "flac", "aac", "ac3"},
    "pdf": {"pdf"},
    "image": {"jpg", "jpeg", "png", "gif"},
    "tab": {"gp", "gp3", "gp4", "gp5", "gpx", "ptb", "mid", "midi", "tab", "rtab", "tg"},
    "dvd": {"iso"},
}
_EXT_KIND = {ext: kind for kind, exts in KINDS.items() for ext in exts}

# Folders that are bundled software (CD-ROM players and the like), never lessons.
_JUNK_DIRS = re.compile(r"^(__macosx|audio_ts|contents|macos|.*\.app|.*\.lproj|.*\.nib)$", re.I)

_PART_PATTERNS = [
    re.compile(r"^(dvd|cd|disc|disk|vol|volume|part|module|lesson|week|chapter)s?[\s._-]*(\d+|one|two|three)\b", re.I),
    re.compile(r"\b(mp3s?|audio|videos?|video_ts|tabs?|pdfs?|booklet|resources?|jam|backing|tracks?|charts?|scans?|artwork|covers?|midi|fulldisc|performances?)\b", re.I),
    re.compile(r"^(cd|dvd|data|chart|extras?|bonus)$", re.I),
    re.compile(r"[\s._-](dvd|cd|disc|disk)[\s._-]*\d+$", re.I),
]

# Folders whose files are unrelated to each other: one lesson per file.
_LOOSE_FOLDER = re.compile(r"(free[\s_-]*tabs|song[\s_-]*books?|magazines|tosort|to[\s_-]sort)", re.I)

_VOB = re.compile(r"^vts_(\d\d)_([1-9])\.vob$", re.I)


@dataclass
class Item:
    path: str  # relative to the library root
    kind: str
    title: str
    section: str = ""  # sub-folder inside the lesson, e.g. "DVD1/MP3"

    @property
    def id(self) -> str:
        return make_id(self.path)


@dataclass
class Lesson:
    path: str  # folder, or "folder/stem" for loose files
    title: str
    artist: str
    category: str
    items: list[Item] = field(default_factory=list)

    @property
    def id(self) -> str:
        return make_id(self.path)


def make_id(path: str) -> str:
    """Stable across rescans and app upgrades, so favourites survive."""
    return hashlib.sha1(path.encode("utf-8", "surrogateescape")).hexdigest()[:16]


def natural_key(text: str):
    return [(0, int(p), "") if p.isdigit() else (1, 0, p.lower()) for p in re.split(r"(\d+)", text) if p]


def kind_of(name: str) -> str | None:
    if "." not in name:
        return None
    return _EXT_KIND.get(name.rsplit(".", 1)[1].lower())


def is_part_folder(name: str, parent: str) -> bool:
    if any(p.search(name) for p in _PART_PATTERNS):
        return True
    # "Artist - Title/Artist - Title disc extras"
    return bool(parent) and name.lower().startswith(parent.lower())


def split_artist(name: str) -> tuple[str, str]:
    parts = re.split(r"\s+[-–—]\s+", name.replace("_", " ").strip(), maxsplit=1)
    if len(parts) == 2 and 1 < len(parts[0]) <= 40 and not parts[0][0].isdigit():
        return parts[0].strip(), parts[1].strip()
    return "", name.replace("_", " ").strip()


class _Dir:
    def __init__(self, path: str):
        self.path = path
        self.name = posixpath.basename(path)
        self.dirs: dict[str, _Dir] = {}
        self.files: list[str] = []

    def has_media(self) -> bool:
        return any(kind_of(f) for f in self.files) or any(d.has_media() for d in self.dirs.values())


def _build_tree(paths) -> _Dir:
    root = _Dir("")
    for path in paths:
        *folders, name = path.split("/")
        if name.startswith(".") or any(f.startswith(".") or _JUNK_DIRS.match(f) for f in folders):
            continue
        node = root
        for folder in folders:
            if folder not in node.dirs:
                node.dirs[folder] = _Dir(posixpath.join(node.path, folder))
            node = node.dirs[folder]
        node.files.append(name)
    return root


def _collect_items(node: _Dir, base: str, rules: dict[str, str]) -> list[Item]:
    """All playable things below `node`, with `base` as the lesson folder."""
    items: list[Item] = []
    section = node.path[len(base):].strip("/")
    if node.name.upper() == "VIDEO_TS":
        # One item per DVD title set; the VOB chunks are joined at play time.
        sets = {}
        for name in sorted(node.files, key=str.lower):
            match = _VOB.match(name)
            if match:
                sets.setdefault(match.group(1), name)
        parent = section.rsplit("/", 1)[0] if "/" in section else ""
        for number, first in sorted(sets.items()):
            label = f"DVD title {int(number)}"
            items.append(Item(posixpath.join(node.path, first), "dvd", label, parent))
        return items
    for name in sorted(node.files, key=natural_key):
        kind = kind_of(name)
        if kind:
            items.append(Item(posixpath.join(node.path, name), kind, name.rsplit(".", 1)[0], section))
    for name in sorted(node.dirs, key=natural_key):
        child = node.dirs[name]
        if rules.get(child.path) != "ignore":
            items.extend(_collect_items(child, base, rules))
    return items


def disc_of(item: Item) -> str:
    """The disc a DVD item comes from: its .iso file or its VIDEO_TS folder."""
    return item.path if item.path.lower().endswith(".iso") else posixpath.dirname(item.path)


def _hide_converted_dvds(items: list[Item]) -> list[Item]:
    """Drop DVD images when the lesson has at least one video file per disc."""
    discs = {disc_of(i) for i in items if i.kind == "dvd"}
    if discs and sum(i.kind == "video" for i in items) >= len(discs):
        return [i for i in items if i.kind != "dvd"]
    return items


def _folder_lesson(node: _Dir, category: str, rules) -> Lesson | None:
    items = _hide_converted_dvds(_collect_items(node, node.path, rules))
    # A folder holding nothing but pictures is artwork, not a lesson.
    if not items or all(i.kind == "image" for i in items):
        return None
    artist, title = split_artist(node.name)
    return Lesson(node.path, title, artist, category, items)


def _loose_lessons(node: _Dir, category: str) -> list[Lesson]:
    """Files sharing a name ("X.mp4" + "X.pdf") become one lesson."""
    groups: dict[str, list[str]] = {}
    for name in node.files:
        kind = kind_of(name)
        if kind:
            groups.setdefault(name.rsplit(".", 1)[0].strip().lower(), []).append(name)
    lessons = []
    for names in groups.values():
        names.sort(key=natural_key)
        if all(kind_of(n) == "image" for n in names):
            continue
        stem = names[0].rsplit(".", 1)[0].strip()
        artist, title = split_artist(stem)
        # "X.pdf" next to a folder "X" must not share the folder's id.
        key = names[0] if stem in node.dirs else stem
        items = _hide_converted_dvds(
            [Item(posixpath.join(node.path, n), kind_of(n), n.rsplit(".", 1)[0]) for n in names]
        )
        lessons.append(Lesson(posixpath.join(node.path, key), title, artist, category, items))
    return lessons


def _guess(node: _Dir) -> str:
    if _LOOSE_FOLDER.search(node.name):
        return "collection"
    subdirs = [d for d in node.dirs.values() if d.has_media()]
    if not subdirs:
        return "lesson"
    if all(is_part_folder(d.name, node.name) for d in subdirs):
        return "lesson"
    # Videos or audio next to oddly named sub-folders: those belong to the lesson.
    if any(kind_of(f) in ("video", "audio", "dvd") for f in node.files):
        return "lesson"
    return "collection"


def _walk(node: _Dir, category: str, rules, out: list[Lesson], top: bool) -> None:
    rule = rules.get(node.path)
    if rule == "ignore":
        return
    # Top-level folders ("Jazz", "Fingerpicking") are categories unless told otherwise.
    mode = rule or ("collection" if top else _guess(node))
    if mode == "lesson":
        lesson = _folder_lesson(node, category, rules)
        if lesson:
            out.append(lesson)
        return
    out.extend(_loose_lessons(node, category))
    for name in sorted(node.dirs, key=natural_key):
        _walk(node.dirs[name], category, rules, out, top=False)


def scan_paths(paths, rules: dict[str, str] | None = None) -> list[Lesson]:
    rules = rules or {}
    root = _build_tree(paths)
    lessons = _loose_lessons(root, "")
    for name in sorted(root.dirs, key=natural_key):
        _walk(root.dirs[name], name, rules, lessons, top=True)
    return lessons


def list_files(library_root: str) -> list[str]:
    import os

    found = []
    for folder, dirs, files in os.walk(library_root):
        dirs.sort()
        rel = os.path.relpath(folder, library_root)
        for name in files:
            found.append(name if rel == "." else f"{rel}/{name}".replace(os.sep, "/"))
    return found


def parse_tree_listing(text: str) -> list[str]:
    """Read the output of the `tree` command back into file paths."""
    stack: list[str] = []
    entries: list[str] = []
    for line in text.splitlines():
        match = re.match(r"^([^├└]*)(?:├── |└── )(.*)$", line)
        if match:
            stack = stack[: len(match.group(1)) // 4] + [match.group(2)]
            entries.append("/".join(stack))
    folders = {e.rsplit("/", 1)[0] for e in entries if "/" in e}
    return [e for e in entries if e not in folders]
