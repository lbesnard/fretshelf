"""Smaller copies of a video, sent while they are still being made.

The player gets a playlist (HLS) that lists the whole video in pieces of a few
seconds, before any piece exists. ffmpeg starts at the first piece the player
asks for and works on from there, so playback starts within seconds. Jumping
somewhere else restarts ffmpeg at that point. Pieces are kept in the cache, so
the second time there is nothing left to convert.
"""

import logging
import math
import shutil
import subprocess
import tempfile
import threading
import time
from pathlib import Path
from urllib.parse import quote

from . import media

log = logging.getLogger("fretshelf")

PIECE = 6  # seconds
AHEAD = 5  # pieces: waiting for one this close beats starting again there
IDLE = 60  # seconds without a request before ffmpeg is stopped
PATIENCE = 30  # seconds a request waits for its piece


def video_duration(info: dict) -> float:
    """Of the picture if known: the sound can run on a little longer, and
    then the last pieces would never come."""
    for stream in info.get("streams", []):
        if stream.get("codec_type") == "video" and not stream.get("disposition", {}).get("attached_pic"):
            if stream.get("duration"):
                return float(stream["duration"])
            # Matroska: "00:12:34.560000000"
            hours, _, rest = stream.get("tags", {}).get("DURATION", "").partition(":")
            minutes, _, seconds = rest.partition(":")
            try:
                return int(hours) * 3600 + int(minutes) * 60 + float(seconds)
            except ValueError:
                break
    return float(info.get("format", {}).get("duration") or 0)


def is_smaller(info: dict, quality: str) -> bool:
    """Whether converting to this quality would save anything."""
    _, video_rate, audio_rate = media.QUALITIES[quality]
    rate = float(info.get("format", {}).get("bit_rate") or 0)
    return not rate or rate > (video_rate + audio_rate) * 1000


def piece_count(duration: float) -> int:
    # A last piece under a second is joined to the one before.
    return max(1, math.ceil(duration / PIECE - 1 / PIECE))


def playlist(duration: float, token: str) -> str:
    count = piece_count(duration)
    lines = ["#EXTM3U", "#EXT-X-VERSION:3", f"#EXT-X-TARGETDURATION:{PIECE + 1}",
             "#EXT-X-MEDIA-SEQUENCE:0", "#EXT-X-PLAYLIST-TYPE:VOD"]
    for number in range(count):
        length = PIECE if number < count - 1 else duration - PIECE * number
        # Players do not pass the playlist's own ?token= on to the pieces.
        lines += [f"#EXTINF:{length:.3f},", f"{number}.ts?token={quote(token, safe='')}"]
    return "\n".join([*lines, "#EXT-X-ENDLIST", ""])


def ffmpeg_command(source: Path, quality: str, folder: Path, first: int, end: int, last: bool) -> list[str]:
    """Makes the pieces from `first` up to, not including, `end`."""
    height, video_rate, audio_rate = media.QUALITIES[quality]
    start = first * PIECE
    length = [] if last else ["-t", str((end - first) * PIECE)]
    return [
        "ffmpeg", "-nostdin", "-y", "-v", "error", "-ss", str(start), "-i", str(source), *length,
        "-map", "0:v:0", "-map", "0:a:0?", "-sn", "-dn",
        "-vf", f"yadif=deint=interlaced,scale=-2:'trunc(min({height},ih)/2)*2'",
        # Faster than for a copy to keep: it has to stay ahead of the player.
        "-c:v", "libx264", "-preset", "superfast", "-crf", "23",
        "-maxrate", f"{video_rate}k", "-bufsize", f"{video_rate * 2}k", "-pix_fmt", "yuv420p",
        # Pieces begin at key frames, so those go exactly where the playlist
        # says, whichever piece ffmpeg started at, and nowhere else.
        "-g", "100000", "-sc_threshold", "0",
        "-force_key_frames", f"expr:gte(t,n_forced*{PIECE})*lt(n_forced,{end - first})",
        "-c:a", "aac", "-b:a", f"{audio_rate}k", "-ac", "2",
        # One second extra: times below zero would shift the first run alone.
        "-output_ts_offset", str(start + 1),
        # A little under PIECE, or a key frame one picture early is passed over.
        "-f", "hls", "-hls_time", str(PIECE - 0.5), "-hls_list_size", "0",
        # Pieces get their final name only once complete.
        "-hls_flags", "temp_file", "-start_number", str(first),
        "-hls_segment_filename", str(folder / "%d.ts"), str(folder / "ffmpeg.m3u8"),
    ]


class _Run:
    """One ffmpeg at work on the pieces first..end-1 of a stream."""

    def __init__(self, command, user, first, end):
        self.user, self.first, self.end = user, first, end
        self.used = time.monotonic()
        self.errors = tempfile.TemporaryFile("w+")
        self.process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=self.errors)

    def running(self) -> bool:
        return self.process.poll() is None

    def stop(self) -> None:
        if self.running():
            self.process.kill()
        self.process.wait()

    def error(self) -> str:
        self.errors.seek(0)
        return self.errors.read().strip()[-500:] or "ffmpeg failed"


class Streams:
    def __init__(self, cache: Path):
        self.root = cache / "streams"
        self._runs: dict[str, _Run] = {}
        self._lock = threading.Lock()
        self._watcher: threading.Thread | None = None

    def folder(self, key: str) -> Path:
        return self.root / key

    def piece(self, key: str, source: Path, quality: str, duration: float, number: int, user) -> Path | None:
        """The file of one piece, waiting for it to be made if need be.
        None if it does not come in time. Raises if ffmpeg fails."""
        folder = self.folder(key)
        target = folder / f"{number}.ts"
        give_up = time.monotonic() + PATIENCE
        mine = None
        while True:
            with self._lock:
                run = self._runs.get(key)
                if run:
                    run.used = time.monotonic()
                if target.exists():
                    self._touch(folder)
                    return target
                if run and not run.running():
                    # Finished between the two looks above, or failed.
                    del self._runs[key]
                    if target.exists():
                        continue
                    if run is mine or run.process.returncode != 0:
                        raise RuntimeError(run.error())
                    run = None
                if mine and run is not mine:
                    return None  # someone has jumped elsewhere since
                if not run or not run.first <= number < run.end or number > self._reached(folder, run) + AHEAD:
                    mine = self._start(key, source, quality, duration, number, user)
                else:
                    mine = run
            if time.monotonic() > give_up:
                return None
            time.sleep(0.1)

    @staticmethod
    def _reached(folder: Path, run: _Run) -> int:
        """The piece being made now."""
        number = run.first
        while number < run.end and (folder / f"{number}.ts").exists():
            number += 1
        return number

    def _start(self, key, source, quality, duration, first, user) -> _Run:
        # Someone who opens another video or jumps is done with the old place.
        for other, run in list(self._runs.items()):
            if other == key or run.user == user:
                run.stop()
                del self._runs[other]
        folder = self.folder(key)
        folder.mkdir(parents=True, exist_ok=True)
        count = piece_count(duration)
        end = first + 1
        while end < count and not (folder / f"{end}.ts").exists():
            end += 1  # up to what an earlier run has made
        log.info("Streaming (%s) from %d s: %s", quality, first * PIECE, source)
        run = _Run(ffmpeg_command(source, quality, folder, first, end, last=end == count), user, first, end)
        self._runs[key] = run
        if self._watcher is None:
            self._watcher = threading.Thread(target=self._watch, daemon=True)
            self._watcher.start()
        return run

    def _watch(self) -> None:
        """Stops ffmpeg when nobody is watching any more."""
        while True:
            time.sleep(5)
            self.stop_idle(IDLE)

    def stop_idle(self, seconds: float) -> None:
        with self._lock:
            for key, run in list(self._runs.items()):
                if run.running() and time.monotonic() - run.used > seconds:
                    run.stop()
                    del self._runs[key]

    @staticmethod
    def _touch(folder: Path) -> None:
        # Using it keeps it from being cleaned up as old.
        try:
            folder.touch()
        except OSError:
            pass

    @staticmethod
    def _size(folder: Path) -> int:
        size = 0
        for path in folder.iterdir():
            try:
                size += path.stat().st_size
            except OSError:
                pass  # renamed or removed while we looked
        return size

    def usage(self) -> tuple[int, int]:
        """(videos, bytes)"""
        sizes = [self._size(folder) for folder in self.root.glob("*") if folder.is_dir()]
        return len(sizes), sum(sizes)

    def clean(self, older_than: float | None = None) -> tuple[int, int]:
        """Like Converter.clean. What is being watched is left alone."""
        removed = freed = 0
        with self._lock:
            for folder in list(self.root.glob("*")):
                run = self._runs.get(folder.name)
                if run and run.running():
                    continue
                try:
                    if older_than is not None and time.time() - folder.stat().st_mtime < older_than:
                        continue
                    size = self._size(folder)
                except OSError:
                    continue
                shutil.rmtree(folder, ignore_errors=True)
                removed += 1
                freed += size
        return removed, freed
