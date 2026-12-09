"""One-off conversion of DVD images to MP4, saved next to the originals.

This is the only thing in FretShelf that writes into the library, and it only
runs when you ask: `fretshelf convert-dvds /path/to/library --run`.
"""

import json
import re
import subprocess
from pathlib import Path

from .scanner import disc_of, list_files, scan_paths

MIN_SECONDS = 30  # shorter titles are menus and copyright notices


def pending_discs(library: Path) -> list[Path]:
    """DVDs (.iso files or VIDEO_TS folders) that have no video copy yet."""
    lessons = scan_paths(list_files(str(library)))
    discs = {disc_of(i) for lesson in lessons for i in lesson.items if i.kind == "dvd"}
    return [library / d for d in sorted(discs)]


def dvd_titles(source: Path) -> list[int]:
    """Title numbers worth keeping, according to the DVD's own index."""
    titles = []
    for number in range(1, 100):
        result = subprocess.run(
            ["ffprobe", "-v", "error", "-f", "dvdvideo", "-title", str(number),
             "-show_entries", "format=duration", "-of", "json", str(source)],
            capture_output=True, text=True, timeout=300,
        )
        if result.returncode != 0:
            break
        if float(json.loads(result.stdout).get("format", {}).get("duration", 0)) >= MIN_SECONDS:
            titles.append(number)
    return titles


def vob_sets(video_ts: Path) -> dict[str, list[Path]]:
    sets: dict[str, list[Path]] = {}
    for path in sorted(video_ts.iterdir(), key=lambda p: p.name.lower()):
        match = re.fullmatch(r"vts_(\d\d)_[1-9]\.vob", path.name.lower())
        if match:
            sets.setdefault(match.group(1), []).append(path)
    return sets


def plan_disc(disc: Path) -> list[tuple[list[str], Path]]:
    """(ffmpeg input arguments, output file) for each video on the disc."""
    is_iso = disc.suffix.lower() == ".iso"
    source = disc if is_iso else disc.parent
    folder = disc.parent if is_iso else source
    name = disc.stem if is_iso else source.name
    titles = dvd_titles(source)
    if titles:
        # Reading through the DVD index keeps chapter markers.
        return [
            (["-f", "dvdvideo", "-title", str(n), "-i", str(source)],
             folder / (f"{name}.mp4" if len(titles) == 1 else f"{name} - title {n:02}.mp4"))
            for n in titles
        ]
    if is_iso:
        return []
    # No usable index: join the video chunks of each title set.
    return [
        (["-i", "concat:" + "|".join(map(str, vobs))], folder / f"{name} - title {number}.mp4")
        for number, vobs in vob_sets(disc).items()
    ]


def convert(inputs: list[str], target: Path) -> None:
    partial = target.with_name(target.name + ".part")
    command = [
        "ffmpeg", "-nostdin", "-y", "-v", "error", "-stats", *inputs,
        "-map", "0:v:0", "-map", "0:a:0?", "-map_chapters", "0",
        "-vf", "yadif=deint=interlaced,scale=trunc(iw/2)*2:trunc(ih/2)*2",
        "-c:v", "libx264", "-preset", "slow", "-crf", "20", "-pix_fmt", "yuv420p",
        "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", "-f", "mp4", str(partial),
    ]
    try:
        subprocess.run(command, check=True)
        partial.replace(target)
    finally:
        partial.unlink(missing_ok=True)


def convert_library(library: Path, run: bool) -> int:
    """Returns the number of discs that failed."""
    discs = pending_discs(library)
    if not discs:
        print("No DVDs need converting.")
    failed = 0
    for disc in discs:
        print(f"\n{disc}")
        try:
            jobs = plan_disc(disc)
            if not jobs:
                raise RuntimeError("no video found on this disc")
            for inputs, target in jobs:
                if target.exists():
                    print(f"  exists:  {target.name}")
                    continue
                print(f"  {'writing' if run else 'would write'}: {target.name}")
                if run:
                    convert(inputs, target)
        except Exception as error:  # carry on with the other discs
            failed += 1
            print(f"  FAILED: {error}")
    if discs and not run:
        print("\nNothing was written. Add --run to convert.")
    return failed
