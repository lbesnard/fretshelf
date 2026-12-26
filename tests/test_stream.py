import re
import shutil
import subprocess

import pytest

from fretshelf import auth, media, stream
from fretshelf.config import Config
from fretshelf.library import rescan
from fretshelf.webapp import create_app

needs_ffmpeg = pytest.mark.skipif(not shutil.which("ffmpeg"), reason="needs ffmpeg")


def test_playlist_covers_the_whole_video():
    text = stream.playlist(20.5, "a b")
    assert [float(n) for n in re.findall(r"#EXTINF:([\d.]+)", text)] == [6, 6, 6, 2.5]
    assert "3.ts?token=a%20b" in text and text.endswith("#EXT-X-ENDLIST\n")


def test_a_very_short_last_piece_is_joined_to_the_one_before():
    lengths = [float(n) for n in re.findall(r"#EXTINF:([\d.]+)", stream.playlist(12.4, "t"))]
    assert lengths == [6, 6.4]
    assert stream.piece_count(0.5) == 1


def test_only_bigger_videos_are_worth_converting():
    assert stream.is_smaller({"format": {"bit_rate": "5000000"}}, "480")
    assert not stream.is_smaller({"format": {"bit_rate": "500000"}}, "480")


def test_the_length_is_that_of_the_picture():
    def info(**video):
        return {"format": {"duration": "99"}, "streams": [{"codec_type": "video", **video}]}
    assert stream.video_duration(info(duration="60.5")) == 60.5
    assert stream.video_duration(info(tags={"DURATION": "00:01:02.500000000"})) == 62.5  # mkv
    assert stream.video_duration(info()) == 99


@pytest.fixture
def server(tmp_path):
    folder = tmp_path / "library" / "SG" / "Artist - Tune"
    folder.mkdir(parents=True)
    # 29.97 pictures a second, so pieces never start exactly on one.
    subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=640x480:rate=30000/1001:duration=45,noise=alls=40:allf=t",
         "-f", "lavfi", "-i", "sine=duration=45", "-c:v", "libx264", "-preset", "ultrafast", "-qp", "20",
         "-pix_fmt", "yuv420p", "-c:a", "aac", str(folder / "video.mp4")], check=True)
    config = Config(library=tmp_path / "library", data=tmp_path / "data", cache=tmp_path / "cache")
    app = create_app(config)
    db = app.extensions["fretshelf_db"]
    auth.set_user(db, "kid", "correct horse")
    rescan(config, db)
    client = app.test_client()
    client.post("/api/login", json={"username": "kid", "password": "correct horse"})
    item = db.one("SELECT id FROM items")["id"]
    yield app, client, f"/api/items/{item}", config.cache / "streams" / f"{item}-360"
    app.extensions["fretshelf_streams"].stop_idle(-1)


def start_and_length(data: bytes, tmp_path, kind) -> tuple[float, float]:
    path = tmp_path / "piece.ts"
    path.write_bytes(data)
    out = subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", kind, "-show_entries", "packet=pts_time",
         "-of", "csv=p=0", str(path)], text=True)
    times = sorted(float(line.strip(",")) for line in out.split())
    return times[0], times[-1] - times[0]


@needs_ffmpeg
def test_jumping_gives_the_same_pieces_as_playing_through(server, tmp_path):
    app, client, item, folder = server
    assert client.get(item).get_json()["qualities"]["360"] == "live"
    playlist = client.get(f"{item}/stream/360/index.m3u8")
    count = playlist.text.count("#EXTINF")
    assert count == 8

    # Backwards, so every piece is a jump. ffmpeg stops where an earlier run began.
    jumped = {n: client.get(f"{item}/stream/360/{n}.ts") for n in reversed(range(count))}
    assert {r.status_code for r in jumped.values()} == {200}
    starts = {n: start_and_length(r.data, tmp_path, "v") for n, r in jumped.items()}
    offset = starts[0][0]
    for n, (start, length) in starts.items():
        assert start - offset == pytest.approx(n * stream.PIECE, abs=0.05)
        assert length == pytest.approx((3 if n == count - 1 else stream.PIECE), abs=0.1)

    shutil.rmtree(folder)
    for n in range(count):  # in one go
        data = client.get(f"{item}/stream/360/{n}.ts").data
        start, length = start_and_length(data, tmp_path, "v")
        assert (start, length) == pytest.approx(starts[n], abs=0.05)
        assert start_and_length(data, tmp_path, "a")[0] - offset == pytest.approx(n * stream.PIECE, abs=0.3)
    assert client.get(f"{item}/stream/360/{count}.ts").status_code == 404


@needs_ffmpeg
def test_pieces_are_reused_and_cleaned(server, monkeypatch):
    app, client, item, folder = server
    streams = app.extensions["fretshelf_streams"]
    assert client.get(f"{item}/stream/360/0.ts").status_code == 200
    streams.stop_idle(-1)
    assert not streams._runs
    monkeypatch.setattr(streams, "_start", None)  # would fail if called
    assert client.get(f"{item}/stream/360/0.ts").status_code == 200
    assert streams.usage()[0] == 1
    assert streams.clean(older_than=3600) == (0, 0)
    assert streams.clean()[0] == 1
    assert not folder.exists()


@needs_ffmpeg
def test_a_failing_conversion_says_so(server, monkeypatch):
    _, client, item, _ = server
    monkeypatch.setitem(media.QUALITIES, "360", (360, 600, "nonsense"))
    monkeypatch.setattr(stream, "is_smaller", lambda *_: True)
    assert client.get(f"{item}/stream/360/0.ts").status_code == 500


def test_streams_need_a_login(tmp_path):
    app = create_app(Config(library=tmp_path, data=tmp_path / "data", cache=tmp_path / "cache"))
    assert app.test_client().get("/api/items/x/stream/360/0.ts").status_code == 401
