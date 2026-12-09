import shutil
import subprocess

import pytest

from fretshelf import dvd


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="needs ffmpeg")
def test_video_ts_is_converted_next_to_the_original(tmp_path, monkeypatch):
    video_ts = tmp_path / "Blues" / "Muddy" / "VIDEO_TS"
    video_ts.mkdir(parents=True)
    subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=duration=1:size=160x120:rate=25",
         "-c:v", "mpeg2video", "-f", "vob", str(video_ts / "VTS_01_1.VOB")], check=True,
    )
    target = video_ts.parent / "Muddy - title 01.mp4"

    assert dvd.convert_library(tmp_path, run=False) == 0
    assert not target.exists()  # dry run writes nothing

    assert dvd.convert_library(tmp_path, run=True) == 0
    assert target.stat().st_size > 0
    assert dvd.pending_discs(tmp_path) == []
