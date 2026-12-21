"""Turning a page of sheet music into something you can play along with.

homr reads the picture and writes MusicXML. Verovio draws that as pictures
and says when each note sounds, FluidSynth plays it. Everything is optional:
without these programs installed the feature is simply reported as missing.
Results go in the cache folder, which is safe to delete.
"""

import importlib.util
import json
import logging
import queue
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import xml.etree.ElementTree as ET
from pathlib import Path

log = logging.getLogger("fretshelf")

# General MIDI programs people can pick. Guitars sound an octave below what is
# written, which a score in plain treble clef does not say.
INSTRUMENTS = {
    "piano": {"program": 0, "shift": 0},
    "nylon": {"program": 24, "shift": -12},
    "steel": {"program": 25, "shift": -12},
    "electric": {"program": 27, "shift": -12},
}
SOUNDFONTS = (
    "/usr/share/sounds/sf2/FluidR3_GM.sf2",
    "/usr/share/sounds/sf2/default-GM.sf2",
    "/usr/share/sounds/sf2/TimGM6mb.sf2",
)
MAX_PAGES = 8  # one tune; a whole book would take hours
OMR_TIMEOUT = 40 * 60


def missing_tools() -> list[str]:
    """What needs installing before scores can be made; empty if all is there."""
    missing = [name for name in ("homr", "verovio", "cairosvg", "mido")
               if importlib.util.find_spec(name) is None]
    if not shutil.which("fluidsynth"):
        missing.append("fluidsynth")
    if not shutil.which("ffmpeg"):
        missing.append("ffmpeg")
    if not soundfont():
        missing.append("a General MIDI soundfont")
    return missing


def soundfont() -> str | None:
    import os
    chosen = os.environ.get("FRETSHELF_SOUNDFONT")
    for path in ((chosen,) if chosen else SOUNDFONTS):
        if path and Path(path).is_file():
            return path
    return None


def pages_label(first: int, last: int) -> str:
    return f"{first}-{last}"


def parse_pages(first, last, total: int) -> tuple[int, int]:
    """(first, last) from request values; ValueError if not sensible."""
    try:
        first, last = int(first), int(last if last not in (None, "") else first)
    except (TypeError, ValueError):
        raise ValueError("Expected page numbers") from None
    if not 1 <= first <= last <= max(total, 1):
        raise ValueError(f"Pages must be between 1 and {total}")
    if last - first + 1 > MAX_PAGES:
        raise ValueError(f"Up to {MAX_PAGES} pages at a time")
    return first, last


# ── reading the picture ─────────────────────────────────────────────────────
def page_images(source: Path, kind: str, first: int, last: int, folder: Path) -> list[Path]:
    """The pages as pictures, big enough for homr to read the small print."""
    if kind == "image":
        return [source]
    import pypdfium2 as pdfium

    document = pdfium.PdfDocument(str(source))
    try:
        images = []
        for number in range(first, last + 1):
            page = document[number - 1]
            width = page.get_size()[0]
            bitmap = page.render(scale=max(1.0, 2480 / width))  # about 300 dpi on A4
            path = folder / f"page{number:03d}.png"
            bitmap.to_pil().convert("RGB").save(path)
            images.append(path)
        return images
    finally:
        document.close()


def run_homr(images: list[Path], folder: Path) -> Path:
    command = [sys.executable, "-c", "from homr.main import main; main()", "--no-title",
               *[str(image) for image in images]]
    done = subprocess.run(command, cwd=folder, capture_output=True, text=True,
                          timeout=OMR_TIMEOUT)
    written = sorted(folder.glob("*.musicxml"), key=lambda p: p.stat().st_mtime)
    if done.returncode != 0 or not written:
        raise RuntimeError((done.stderr or done.stdout).strip()[-400:] or "homr found no music")
    keep_first_part(written[-1])
    return written[-1]


def keep_first_part(path: Path) -> None:
    """homr reads a guitar TAB staff as a second, nonsense staff of whole notes.
    The notation is always the first part, so the rest is dropped."""
    tree = ET.parse(path)
    root = tree.getroot()
    for part in root.findall("part")[1:]:
        root.remove(part)
    listing = root.find("part-list")
    if listing is not None:
        for entry in listing.findall("score-part")[1:]:
            listing.remove(entry)
    tree.write(path, encoding="utf-8", xml_declaration=True)


# ── drawing it and finding where each note is ───────────────────────────────
SVG = "{http://www.w3.org/2000/svg}"
XLINK = "{http://www.w3.org/1999/xlink}"


def _translate(element) -> tuple[float, float]:
    found = re.search(r"translate\(\s*(-?[\d.]+)[ ,]+(-?[\d.]+)\s*\)", element.get("transform", ""))
    return (float(found[1]), float(found[2])) if found else (0.0, 0.0)


def layout_of(svg: str, ids: set[str]) -> dict:
    """Where on the picture each of the notes `ids` is, and where each line of
    music (system) starts and ends, in the SVG's own units."""
    root = ET.fromstring(svg)
    scale = next(e for e in root.iter(f"{SVG}svg") if e.get("viewBox"))
    _, _, width, height = (float(v) for v in scale.get("viewBox").split())
    notes: dict[str, tuple[float, int]] = {}
    systems: list[dict] = []

    def walk(element, dx, dy, in_staff=False):
        tx, ty = _translate(element)
        dx, dy = dx + tx, dy + ty
        classes = element.get("class", "").split()
        if "system" in classes:
            systems.append({"y0": 1e18, "y1": -1e18, "x0": 1e18, "x1": -1e18})
        in_staff = in_staff or "staff" in classes
        if element.get("id") in ids and ("note" in classes or "rest" in classes):
            for use in element.iter(f"{SVG}use"):
                x = dx + float(use.get("x", 0)) + _translate(use)[0]
                notes[element.get("id")] = (x, len(systems) - 1)
                break
        if element.tag == f"{SVG}path" and in_staff and systems:
            numbers = [float(n) for n in re.findall(r"-?\d+\.?\d*", element.get("d", ""))]
            if len(numbers) == 4 and numbers[1] == numbers[3]:  # a staff line
                system = systems[-1]
                system["y0"] = min(system["y0"], numbers[1] + dy)
                system["y1"] = max(system["y1"], numbers[1] + dy)
                system["x0"] = min(system["x0"], numbers[0] + dx)
                system["x1"] = max(system["x1"], numbers[2] + dx)
        for child in element:
            walk(child, dx, dy, in_staff)

    walk(scale, 0.0, 0.0)
    return {"width": width, "height": height, "notes": notes,
            "systems": [s for s in systems if s["y0"] < s["y1"]]}


def read_tempo(timemap: list[dict]) -> float:
    for entry in timemap:
        if entry.get("tempo"):
            return float(entry["tempo"])
    return 120.0


def build_layout(musicxml: Path, folder: Path) -> dict:
    """Draws every page of the score as a PNG and writes layout.json: where the
    cursor goes, and when."""
    import cairosvg
    import verovio

    toolkit = verovio.toolkit()
    toolkit.setOptions({"pageWidth": 2100, "scale": 55, "adjustPageHeight": True,
                        "breaks": "auto", "footer": "none"})
    if not toolkit.loadFile(str(musicxml)):
        raise RuntimeError("The music could not be read")
    timemap = toolkit.renderToTimemap({"includeMeasures": False})
    starts = {}  # note id -> when it starts, in ms
    for entry in timemap:
        for note in entry.get("on", []):
            starts[note] = entry["tstamp"]
    pages = []
    cues: dict[float, dict] = {}
    for number in range(1, toolkit.getPageCount() + 1):
        svg = toolkit.renderToSVG(number)
        found = layout_of(svg, set(starts))
        cairosvg.svg2png(bytestring=svg.encode(), write_to=str(folder / f"page{number}.png"),
                         background_color="white", output_width=1400)
        pages.append({"width": found["width"], "height": found["height"],
                      "systems": found["systems"]})
        for note, (x, system) in found["notes"].items():
            when = starts[note]
            cues.setdefault(when, {"ms": when, "page": number - 1, "system": system, "x": x})
    # Sorted by time, and the earliest note of a moment sets the cursor.
    result = {
        "pages": pages,
        "cues": sorted(cues.values(), key=lambda c: c["ms"]),
        "duration": max((e["tstamp"] for e in timemap), default=0),
        "bpm": read_tempo(timemap),
    }
    (folder / "layout.json").write_text(json.dumps(result))
    midi = folder / "score.mid"
    import base64
    midi.write_bytes(base64.b64decode(toolkit.renderToMIDI()))
    return result


# ── making sound ────────────────────────────────────────────────────────────
def instrument_midi(source: Path, target: Path, instrument: dict) -> None:
    import mido

    song = mido.MidiFile(str(source))
    for track in song.tracks:
        for message in track:
            if message.type == "program_change":
                message.program = instrument["program"]
            elif message.type in ("note_on", "note_off") and instrument["shift"]:
                message.note = min(127, max(0, message.note + instrument["shift"]))
    first = next((t for t in song.tracks if any(m.type in ("note_on",) for m in t)), None)
    if first is not None and not any(m.type == "program_change" for t in song.tracks for m in t):
        first.insert(0, mido.Message("program_change", program=instrument["program"], channel=0))
    song.save(str(target))


def make_audio(midi: Path, name: str, target: Path) -> None:
    instrument = INSTRUMENTS[name]
    with tempfile.TemporaryDirectory() as scratch:
        scratch = Path(scratch)
        instrument_midi(midi, scratch / "song.mid", instrument)
        subprocess.run(["fluidsynth", "-ni", "-q", "-g", "1.0", "-r", "44100",
                        "-F", str(scratch / "song.wav"), soundfont(), str(scratch / "song.mid")],
                       check=True, capture_output=True, timeout=300)
        partial = target.with_suffix(".part.m4a")
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(scratch / "song.wav"),
                        "-c:a", "aac", "-b:a", "128k", str(partial)],
                       check=True, capture_output=True, timeout=300)
        partial.replace(target)


# ── the worker ──────────────────────────────────────────────────────────────
class Scores:
    """Transcribes one tune at a time, and serves what it made."""

    def __init__(self, cache: Path):
        self.root = cache / "scores"
        self._jobs: queue.Queue = queue.Queue()
        self._state: dict[str, dict] = {}
        self._lock = threading.Lock()
        self._worker: threading.Thread | None = None
        self._audio = threading.Lock()  # one audio render at a time; they are quick

    @staticmethod
    def key(item_id: str, first: int, last: int) -> str:
        return f"{item_id}-{pages_label(first, last)}"

    def folder(self, key: str) -> Path:
        return self.root / key

    def musicxml(self, key: str) -> Path:
        return self.folder(key) / "score.musicxml"

    def status(self, key: str) -> dict:
        if self.musicxml(key).exists():
            return {"state": "ready"}
        with self._lock:
            state = dict(self._state.get(key, {"state": "needed"}))
        return {"state": "needed"} if state["state"] == "ready" else state

    def listing(self, item_id: str) -> list[dict]:
        """Every range of this item that is made or being made."""
        found: dict[str, dict] = {}
        for path in self.root.glob(f"{item_id}-*/score.musicxml"):
            found[path.parent.name] = {"state": "ready"}
        with self._lock:
            for key, state in self._state.items():
                if key.startswith(f"{item_id}-") and state["state"] != "ready":
                    found.setdefault(key, dict(state))
        result = []
        for key, state in found.items():
            first, _, last = key[len(item_id) + 1:].partition("-")
            if first.isdigit() and last.isdigit():
                result.append({"from": int(first), "to": int(last), **state})
        return sorted(result, key=lambda s: (s["from"], s["to"]))

    def request(self, key: str, source: Path, kind: str, first: int, last: int) -> dict:
        with self._lock:
            if self._state.get(key, {}).get("state") not in ("queued", "running") \
                    and not self.musicxml(key).exists():
                self._state[key] = {"state": "queued"}
                self._jobs.put((key, source, kind, first, last))
                if self._worker is None:
                    self._worker = threading.Thread(target=self._run, daemon=True)
                    self._worker.start()
        return self.status(key)

    def discard(self, key: str) -> bool:
        with self._lock:
            if self._state.get(key, {}).get("state") in ("queued", "running"):
                return False
            self._state.pop(key, None)
        shutil.rmtree(self.folder(key), ignore_errors=True)
        return True

    def touch(self, key: str) -> None:
        try:
            self.folder(key).touch()
        except OSError:
            pass

    def usage(self) -> tuple[int, int]:
        files = size = 0
        for folder in self.root.glob("*-*"):
            if (folder / "score.musicxml").exists():
                files += 1
                size += sum(p.stat().st_size for p in folder.iterdir() if p.is_file())
        return files, size

    def clean(self, older_than: float | None = None) -> tuple[int, int]:
        removed = freed = 0
        now = time.time()
        for folder in list(self.root.glob("*-*")):
            with self._lock:
                if self._state.get(folder.name, {}).get("state") in ("queued", "running"):
                    continue
                try:
                    if older_than is not None and now - folder.stat().st_mtime < older_than:
                        continue
                    size = sum(p.stat().st_size for p in folder.iterdir() if p.is_file())
                except OSError:
                    continue
                shutil.rmtree(folder, ignore_errors=True)
                self._state.pop(folder.name, None)
            removed += 1
            freed += size
        return removed, freed

    def layout(self, key: str) -> dict:
        """What the app needs to draw the score and follow the music."""
        path = self.folder(key) / "layout.json"
        if not path.exists():
            with self._audio:
                if not path.exists():
                    build_layout(self.musicxml(key), self.folder(key))
        self.touch(key)
        return json.loads(path.read_text())

    def audio(self, key: str, instrument: str) -> Path:
        target = self.folder(key) / f"{instrument}.m4a"
        if not target.exists():
            self.layout(key)  # makes the MIDI too
            with self._audio:
                if not target.exists():
                    make_audio(self.folder(key) / "score.mid", instrument, target)
        self.touch(key)
        return target

    def _set(self, key, **state):
        with self._lock:
            self._state[key] = state

    def _run(self):
        while True:
            key, source, kind, first, last = self._jobs.get()
            self._set(key, state="running")
            started = time.monotonic()
            log.info("Reading the music on pages %d-%d: %s", first, last, source)
            try:
                with tempfile.TemporaryDirectory() as scratch:
                    scratch = Path(scratch)
                    images = page_images(source, kind, first, last, scratch)
                    written = run_homr(images, scratch)
                    folder = self.folder(key)
                    folder.mkdir(parents=True, exist_ok=True)
                    partial = folder / "score.part"
                    shutil.copyfile(written, partial)
                    partial.replace(self.musicxml(key))
                self._set(key, state="ready")
                log.info("Read the music in %.0f s: %s", time.monotonic() - started, source)
            except Exception as error:  # report to the user, keep the worker alive
                log.error("Could not read the music: %s: %s", source, error)
                self._set(key, state="failed", error=str(error)[:300])
