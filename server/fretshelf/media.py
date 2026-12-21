"""Probing, chapters and conversion to something browsers can play.

The library is read-only, so converted files go to the cache folder.
"""

import json
import logging
import os
import queue
import subprocess
import tempfile
import threading
import time
from pathlib import Path

log = logging.getLogger("fretshelf")

_DIRECT_AUDIO = {".mp3", ".m4a", ".ogg", ".wav", ".flac", ".aac"}
_MP4_FAMILY = {".mp4", ".m4v", ".mov"}

# Smaller copies for downloading to a phone: height, video and audio bitrate caps.
QUALITIES = {
    "720": (720, 2000, 128),
    "480": (480, 1000, 96),
    "360": (360, 600, 96),
}


def probe(path: Path) -> dict:
    result = subprocess.run(
        ["ffprobe", "-v", "error", "-print_format", "json",
         "-show_format", "-show_streams", "-show_chapters", str(path)],
        capture_output=True, text=True, timeout=60,
    )
    if result.returncode != 0:
        return {}
    return json.loads(result.stdout or "{}")


def chapters_from_probe(info: dict) -> list[dict]:
    return [
        {
            "start": float(c.get("start_time", 0)),
            "title": c.get("tags", {}).get("title") or f"Chapter {n}",
        }
        for n, c in enumerate(info.get("chapters", []), start=1)
    ]


def _codecs(info: dict) -> tuple[str | None, str | None, str | None]:
    video = audio = pix = None
    for stream in info.get("streams", []):
        if stream.get("codec_type") == "video" and video is None:
            if not stream.get("disposition", {}).get("attached_pic"):
                video, pix = stream.get("codec_name"), stream.get("pix_fmt")
        elif stream.get("codec_type") == "audio" and audio is None:
            audio = stream.get("codec_name")
    return video, audio, pix


def plan(path: Path, kind: str, info: dict | None = None) -> str:
    """'direct' (serve as is), 'remux' (fast, lossless), 'audio' (fast: the
    picture is copied, only the sound is converted), 'transcode' (slow),
    or 'manual' (DVDs: converted once by the user with `fretshelf convert-dvds`)."""
    suffix = path.suffix.lower()
    if kind == "dvd":
        return "manual"
    if kind == "audio":
        return "direct" if suffix in _DIRECT_AUDIO else "transcode"
    if kind != "video":
        return "direct"
    video, audio, pix = _codecs(info if info is not None else probe(path))
    video_ok = video == "h264" and pix in ("yuv420p", "yuvj420p")
    audio_ok = audio in (None, "aac", "mp3")
    if suffix == ".webm":
        return "direct"
    if video_ok and audio_ok:
        return "direct" if suffix in _MP4_FAMILY else "remux"
    if video_ok:
        return "audio"
    return "transcode"


def ffmpeg_command(source: Path, kind: str, mode: str, target: Path) -> list[str]:
    base = ["ffmpeg", "-nostdin", "-y", "-v", "error"]
    if kind == "audio":
        return base + ["-i", str(source), "-vn", "-c:a", "aac", "-b:a", "192k", "-f", "mp4", str(target)]
    inputs = ["-i", str(source)]
    maps = ["-map", "0:v:0", "-map", "0:a:0?", "-map_chapters", "0"]
    if mode in QUALITIES:
        height, video_rate, audio_rate = QUALITIES[mode]
        # Never scales up; both sides must be even for H.264.
        scale = f"yadif=deint=interlaced,scale=-2:'trunc(min({height},ih)/2)*2'"
        codec = ["-vf", scale, "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
                 "-maxrate", f"{video_rate}k", "-bufsize", f"{video_rate * 2}k",
                 "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", f"{audio_rate}k"]
    elif mode == "remux":
        codec = ["-c", "copy"]
    elif mode == "audio":
        codec = ["-c:v", "copy", "-c:a", "aac", "-b:a", "160k"]
    else:
        deinterlace = "yadif=deint=interlaced,scale=trunc(iw/2)*2:trunc(ih/2)*2"
        codec = ["-vf", deinterlace, "-c:v", "libx264", "-preset", "veryfast", "-crf", "21",
                 "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "160k"]
    return base + inputs + maps + codec + ["-movflags", "+faststart", "-f", "mp4", str(target)]


def progress(line: str, duration: float, elapsed: float) -> dict | None:
    """Fraction done and seconds left, from a line of `ffmpeg -progress`."""
    key, _, value = line.strip().partition("=")
    if key != "out_time_us" or not value.isdigit() or duration <= 0:
        return None
    done = min(int(value) / 1e6 / duration, 0.99)
    # Too early to guess in the first few seconds.
    eta = round(elapsed * (1 - done) / done) if done > 0 and elapsed >= 3 else None
    return {"progress": round(done, 3), "eta": eta}


def progress_message(update: dict, source: Path) -> str:
    message = f"Converting {update['progress']:.0%}"
    eta = update.get("eta")
    if eta is not None:
        message += f", about {eta} s left" if eta < 60 else f", about {round(eta / 60)} min left"
    return f"{message}: {source.name}"


LOG_EVERY = 60  # seconds between progress lines in the log


def run_ffmpeg(command: list[str], duration: float, report) -> None:
    """Runs ffmpeg, calling `report(progress=..., eta=...)` as it goes."""
    command = [command[0], "-progress", "pipe:1", "-nostats", *command[1:]]
    started = time.monotonic()
    # Errors go to a file: a full pipe nobody reads would stall ffmpeg.
    with tempfile.TemporaryFile("w+") as errors:
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=errors, text=True) as process:
            for line in process.stdout:
                update = progress(line, duration, time.monotonic() - started)
                if update:
                    report(**update)
        if process.returncode != 0:
            errors.seek(0)
            raise RuntimeError(errors.read().strip()[-500:] or "ffmpeg failed")


class Converter:
    """One background conversion at a time, so a small server stays usable."""

    def __init__(self, cache: Path):
        self.cache = cache
        self._jobs: queue.Queue = queue.Queue()
        self._state: dict[str, dict] = {}
        self._lock = threading.Lock()
        self._worker: threading.Thread | None = None

    def target(self, item_id: str) -> Path:
        return self.cache / f"{item_id}.mp4"

    def status(self, item_id: str) -> dict:
        target = self.target(item_id)
        if target.exists():
            # Using a file keeps it from being cleaned up as old.
            try:
                os.utime(target)
            except OSError:
                pass
            return {"state": "ready"}
        with self._lock:
            state = dict(self._state.get(item_id, {"state": "needed"}))
        # "ready" without the file means the cache has been emptied since.
        return {"state": "needed"} if state["state"] == "ready" else state

    def discard(self, item_id: str) -> bool:
        """Deletes a converted file. False if it is still being made."""
        with self._lock:
            if self._state.get(item_id, {}).get("state") in ("queued", "running"):
                return False
            self._state.pop(item_id, None)
            self.target(item_id).unlink(missing_ok=True)
        return True

    def usage(self) -> tuple[int, int]:
        """(files, bytes) of finished conversions."""
        sizes = []
        for path in self.cache.glob("*.mp4"):
            try:
                sizes.append(path.stat().st_size)
            except OSError:
                pass  # removed while we looked
        return len(sizes), sum(sizes)

    def clean(self, older_than: float | None = None) -> tuple[int, int]:
        """Deletes converted files, only those unused for `older_than` seconds
        if given. Returns (files, bytes) removed. Whatever is being converted
        is left alone."""
        removed = freed = 0
        with self._lock:
            busy = [k for k, v in self._state.items() if v.get("state") in ("queued", "running")]
            now = time.time()
            # A half-made file belongs to the running job; without one it is leftover.
            leftovers = [] if busy else list(self.cache.glob("*.part"))
            for path in [*self.cache.glob("*.mp4"), *leftovers]:
                try:
                    info = path.stat()
                    if older_than is not None and now - info.st_mtime < older_than:
                        continue
                    path.unlink()
                except OSError:
                    continue
                removed += 1
                freed += info.st_size
                self._state.pop(path.stem, None)
        return removed, freed

    def start_cleaning(self, days: float, also=(), every: float = 6 * 3600) -> None:
        """Every few hours, deletes converted files nobody used for `days`."""
        if days <= 0:
            return

        def loop():
            while True:
                try:
                    removed, freed = self.clean(older_than=days * 86400)
                    for other in also:
                        more, more_freed = other.clean(older_than=days * 86400)
                        removed, freed = removed + more, freed + more_freed
                    if removed:
                        log.info("Cache cleanup: removed %d converted files (%.0f MB) unused for %g days",
                                 removed, freed / 1e6, days)
                except Exception as error:  # never let the cleaner die
                    log.error("Cache cleanup failed: %s", error)
                time.sleep(every)
        threading.Thread(target=loop, daemon=True).start()

    def request(self, item_id: str, source: Path, kind: str, mode: str) -> dict:
        with self._lock:
            current = self._state.get(item_id, {}).get("state")
            if current not in ("queued", "running") and not self.target(item_id).exists():
                self._state[item_id] = {"state": "queued"}
                self._jobs.put((item_id, source, kind, mode))
                if self._worker is None:
                    self._worker = threading.Thread(target=self._run, daemon=True)
                    self._worker.start()
        return self.status(item_id)

    def _set(self, item_id, **state):
        with self._lock:
            self._state[item_id] = state

    def _run(self):
        while True:
            item_id, source, kind, mode = self._jobs.get()
            self._set(item_id, state="running")
            partial = self.cache / f"{item_id}.part"
            started = logged = time.monotonic()
            log.info("Converting (%s): %s", mode, source)

            def report(**update):
                nonlocal logged
                self._set(item_id, state="running", **update)
                if time.monotonic() - logged >= LOG_EVERY:
                    logged = time.monotonic()
                    log.info("%s", progress_message(update, source))
            try:
                self.cache.mkdir(parents=True, exist_ok=True)
                duration = float(probe(source).get("format", {}).get("duration") or 0)
                run_ffmpeg(
                    ffmpeg_command(source, kind, mode, partial), duration, report,
                )
                partial.replace(self.target(item_id))
                self._set(item_id, state="ready")
                log.info("Converted in %.0f s: %s", time.monotonic() - started, source)
            except Exception as error:  # report to the user, keep the worker alive
                log.error("Conversion failed: %s: %s", source, error)
                partial.unlink(missing_ok=True)
                self._set(item_id, state="failed", error=str(error))
