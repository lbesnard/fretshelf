import logging
import shutil
import subprocess
from pathlib import Path

import pytest

from fretshelf import media


def info(video, audio, pix="yuv420p"):
    return {"streams": [
        {"codec_type": "video", "codec_name": video, "pix_fmt": pix},
        {"codec_type": "audio", "codec_name": audio},
    ]}


@pytest.mark.parametrize("name, probed, mode", [
    ("a.mp4", info("h264", "aac"), "direct"),
    ("a.mkv", info("h264", "aac"), "remux"),
    ("a.mp4", info("h264", "ac3"), "audio"),
    ("a.mkv", info("h264", "ac3"), "audio"),
    ("a.mp4", info("mpeg4", "aac"), "transcode"),
    ("a.mp4", info("h264", "ac3", "yuv422p"), "transcode"),
])
def test_only_what_needs_converting_is_converted(name, probed, mode):
    assert media.plan(Path(name), "video", probed) == mode


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="needs ffmpeg")
def test_audio_mode_leaves_the_picture_untouched(tmp_path):
    source, target = tmp_path / "in.mp4", tmp_path / "out.mp4"
    subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=128x96:duration=1",
         "-f", "lavfi", "-i", "sine=duration=1", "-c:v", "libx264", "-pix_fmt", "yuv420p",
         "-c:a", "ac3", str(source)], check=True)

    def picture(path):
        return subprocess.check_output(
            ["ffmpeg", "-v", "error", "-i", str(path), "-map", "0:v", "-c", "copy", "-f", "md5", "-"])

    assert media.plan(source, "video") == "audio"
    subprocess.run(media.ffmpeg_command(source, "video", "audio", target), check=True)
    assert media.plan(target, "video") == "direct"
    assert picture(target) == picture(source)


def test_progress_is_logged(tmp_path, monkeypatch, caplog):
    def fake(command, duration, report):
        report(progress=0.43, eta=1500)
        Path(command[-1]).write_bytes(b"done")

    monkeypatch.setattr(media, "LOG_EVERY", 0)
    monkeypatch.setattr(media, "run_ffmpeg", fake)
    monkeypatch.setattr(media, "probe", lambda path: {})
    converter = media.Converter(tmp_path)

    class Stop(BaseException):
        pass

    jobs = iter([("id", Path("Ragtime.mp4"), "video", "transcode")])

    def next_job():
        try:
            return next(jobs)
        except StopIteration:
            raise Stop from None

    monkeypatch.setattr(converter._jobs, "get", next_job)
    with caplog.at_level(logging.INFO, logger="fretshelf"), pytest.raises(Stop):
        converter._run()
    assert "Converting 43%, about 25 min left: Ragtime.mp4" in caplog.messages


@pytest.mark.parametrize("state", ["queued", "running"])
def test_a_conversion_under_way_is_not_discarded(tmp_path, state):
    converter = media.Converter(tmp_path)
    converter._set("id", state=state)
    assert not converter.discard("id")
    assert converter.status("id")["state"] == state


def test_old_converted_files_are_cleaned_but_used_ones_stay(tmp_path):
    import os
    import time

    from fretshelf.media import Converter

    converter = Converter(tmp_path)
    old, used = tmp_path / "old.mp4", tmp_path / "used.mp4"
    for path in (old, used):
        path.write_bytes(b"x" * 10)
    month_ago = time.time() - 40 * 86400
    os.utime(old, (month_ago, month_ago))
    os.utime(used, (month_ago, month_ago))
    assert converter.status("used") == {"state": "ready"}  # playing it counts as use
    assert converter.clean(older_than=30 * 86400) == (1, 10)
    assert not old.exists() and used.exists()
    assert converter.usage() == (1, 10)


def test_clean_keeps_the_file_being_made_and_removes_leftovers(tmp_path):
    from fretshelf.media import Converter

    converter = Converter(tmp_path)
    (tmp_path / "left.part").write_bytes(b"x")
    assert converter.clean() == (1, 1)
    (tmp_path / "busy.part").write_bytes(b"x")
    converter._state["busy"] = {"state": "running"}
    assert converter.clean() == (0, 0)
    assert (tmp_path / "busy.part").exists()
