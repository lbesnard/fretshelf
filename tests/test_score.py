import json
import shutil
import threading
import time

import pytest

from fretshelf import score
from fretshelf.config import Config

PASSWORD = "correct horse"


def login(app, name="admin"):
    response = app.test_client().post("/api/login", json={"username": name, "password": PASSWORD})
    assert response.status_code == 200
    client = app.test_client()
    return client, {"Authorization": f"Bearer {response.get_json()['token']}"}


def first_lesson(client, headers):
    lesson_id = client.get("/api/lessons", headers=headers).get_json()[0]["id"]
    return client.get(f"/api/lessons/{lesson_id}", headers=headers).get_json()

MUSICXML = """<?xml version="1.0"?>
<score-partwise version="4.0"><part-list>
<score-part id="P1"><part-name>Voice</part-name></score-part>
<score-part id="P2"><part-name>Voice</part-name></score-part></part-list>
<part id="P1">
<measure number="1"><attributes><divisions>1</divisions><key><fifths>0</fifths></key>
<time><beats>4</beats><beat-type>4</beat-type></time><clef><sign>G</sign><line>2</line></clef></attributes>
<note><pitch><step>C</step><octave>4</octave></pitch><duration>1</duration><type>quarter</type></note>
<note><pitch><step>D</step><octave>4</octave></pitch><duration>1</duration><type>quarter</type></note>
<note><pitch><step>E</step><octave>4</octave></pitch><duration>1</duration><type>quarter</type></note>
<note><pitch><step>F</step><octave>4</octave></pitch><duration>1</duration><type>quarter</type></note></measure>
<measure number="2">
<note><pitch><step>G</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note></measure>
</part>
<part id="P2"><measure number="1"><attributes><divisions>1</divisions>
<clef><sign>C</sign><line>3</line></clef></attributes>
<note><pitch><step>A</step><octave>3</octave></pitch><duration>4</duration><type>whole</type></note></measure></part>
</score-partwise>"""

def _can_draw() -> bool:
    try:
        import cairosvg  # noqa: F401  (needs the cairo library, not only the package)
        import mido  # noqa: F401
        import verovio  # noqa: F401
    except (ImportError, OSError):
        return False
    return True


drawing = pytest.mark.skipif(not _can_draw(), reason="needs verovio, cairosvg (and cairo) and mido")


def test_only_the_first_part_is_kept(tmp_path):
    path = tmp_path / "x.musicxml"
    path.write_text(MUSICXML)
    score.keep_first_part(path)
    text = path.read_text()
    assert 'id="P1"' in text and 'id="P2"' not in text


def test_pages_are_checked():
    assert score.parse_pages("2", "3", 5) == (2, 3)
    assert score.parse_pages("2", None, 5) == (2, 2)
    for bad in (("0", "1"), ("3", "2"), ("1", "6"), ("x", "1"), ("1", "99")):
        with pytest.raises(ValueError):
            score.parse_pages(*bad, 5)
    with pytest.raises(ValueError):
        score.parse_pages("1", str(score.MAX_PAGES + 1), 50)


@drawing
def test_score_is_drawn_with_a_cursor_position_for_each_moment(tmp_path):
    xml = tmp_path / "score.musicxml"
    xml.write_text(MUSICXML)
    layout = score.build_layout(xml, tmp_path)
    assert (tmp_path / "page1.png").stat().st_size > 1000
    assert (tmp_path / "score.mid").exists()
    times = [c["ms"] for c in layout["cues"]]
    assert times == sorted(times) and len(times) == 5  # four quarters and a whole note
    xs = [c["x"] for c in layout["cues"]]
    assert xs == sorted(xs) and len(set(xs)) == 5
    assert layout["pages"][0]["systems"][0]["y0"] < layout["pages"][0]["systems"][0]["y1"]
    assert layout["bpm"] > 0 and layout["duration"] >= times[-1]


@drawing
def test_guitar_sounds_an_octave_lower_than_piano(tmp_path):
    import mido
    xml = tmp_path / "score.musicxml"
    xml.write_text(MUSICXML)
    score.build_layout(xml, tmp_path)

    def first_note(name):
        target = tmp_path / f"{name}.mid"
        score.instrument_midi(tmp_path / "score.mid", target, score.INSTRUMENTS[name])
        song = mido.MidiFile(str(target))
        notes = [m.note for t in song.tracks for m in t if m.type == "note_on" and m.velocity]
        programs = {m.program for t in song.tracks for m in t if m.type == "program_change"}
        return notes[0], programs
    assert first_note("piano") == (60, {0})
    assert first_note("nylon") == (48, {24})


@pytest.fixture
def reading(config, monkeypatch):
    monkeypatch.setattr(score, "missing_tools", lambda: [])

    def fake_homr(images, folder):
        out = folder / "out.musicxml"
        out.write_text(MUSICXML)
        return out
    monkeypatch.setattr(score, "run_homr", fake_homr)
    monkeypatch.setattr(score, "page_image", lambda source, kind, number, folder: (source, 1.0))


@pytest.fixture
def app(config, reading):
    from fretshelf import auth
    from fretshelf.library import rescan
    from fretshelf.webapp import create_app
    app = create_app(config)
    db = app.extensions["fretshelf_db"]
    auth.set_user(db, "admin", PASSWORD, admin=True)
    rescan(config, db)
    return app


@pytest.fixture
def config(tmp_path):
    library = tmp_path / "library"
    (library / "SG" / "Artist - Tune").mkdir(parents=True)
    (library / "SG" / "Artist - Tune" / "song.mp3").write_bytes(b"0123456789")
    # a PDF with three pages
    import pypdfium2 as pdfium
    pdf = pdfium.PdfDocument.new()
    for _ in range(3):
        pdf.new_page(200, 200)
    pdf.save(str(library / "SG" / "Artist - Tune" / "tab.pdf"))
    return Config(library=library, data=tmp_path / "data", cache=tmp_path / "cache")


def wait_for(client, headers, url, state="ready"):
    for _ in range(100):
        found = client.get(url, headers=headers).get_json()["scores"]
        if found and found[0]["state"] == state:
            return found
        time.sleep(0.05)
    raise AssertionError(found)


def test_a_pdf_can_be_read_downloaded_and_forgotten(app, config):
    client, headers = login(app)
    pdf = next(i for i in first_lesson(client, headers)["items"] if i["kind"] == "pdf")
    url = f"/api/items/{pdf['id']}/score"
    assert client.get(url, headers=headers).get_json() == {"available": True, "pages": 3, "scores": []}
    assert client.post(url, json={"from": 2, "to": 9}, headers=headers).status_code == 400
    assert client.post(url, json={"from": 2, "to": 3}).status_code == 401
    assert client.post(url, json={"from": 2, "to": 3}, headers=headers).status_code == 200
    assert wait_for(client, headers, url) == [
        {"from": 2, "to": 3, "state": "ready", "tab": False, "tab_found": 0, "tab_notes": 0}]
    xml = client.get(f"{url}/musicxml?from=2&to=3&download=1", headers=headers)
    assert xml.status_code == 200 and b'id="P1"' in xml.data and b'id="P2"' not in xml.data
    assert "tab p2-3.musicxml" in xml.headers["Content-Disposition"]
    assert client.get(f"{url}/musicxml?from=1&to=1", headers=headers).status_code == 404
    assert client.get(f"{url}/audio?from=2&to=3&instrument=kazoo", headers=headers).status_code == 400
    # it counts in the cache the admin can see, and goes when it is cleared
    assert client.get("/api/cache", headers=headers).get_json()["files"] == 1
    assert client.delete(url + "?from=2&to=3", headers=headers).get_json()["scores"] == []
    assert not list((config.cache / "scores").glob("*"))


def test_audio_files_are_not_scores(app):
    client, headers = login(app)
    song = next(i for i in first_lesson(client, headers)["items"] if i["kind"] == "audio")
    assert client.post(f"/api/items/{song['id']}/score", json={"from": 1}, headers=headers).status_code == 400


def test_reports_when_it_is_not_installed(config, monkeypatch):
    from fretshelf import auth
    from fretshelf.library import rescan
    from fretshelf.webapp import create_app
    monkeypatch.setattr(score, "missing_tools", lambda: ["homr"])
    app = create_app(config)
    db = app.extensions["fretshelf_db"]
    auth.set_user(db, "admin", PASSWORD, admin=True)
    rescan(config, db)
    client, headers = login(app)
    pdf = next(i for i in first_lesson(client, headers)["items"] if i["kind"] == "pdf")
    assert client.get(f"/api/items/{pdf['id']}/score", headers=headers).get_json() == {
        "available": False, "scores": []}
    asked = client.post(f"/api/items/{pdf['id']}/score", json={"from": 1}, headers=headers)
    assert asked.get_json() == {"available": False, "scores": []}


@drawing
@pytest.mark.skipif(not shutil.which("fluidsynth") or not score.soundfont() or not shutil.which("ffmpeg"),
                    reason="needs fluidsynth, a soundfont and ffmpeg")
def test_audio_is_made_for_an_instrument(tmp_path):
    xml = tmp_path / "score.musicxml"
    xml.write_text(MUSICXML)
    score.build_layout(xml, tmp_path)
    score.make_audio(tmp_path / "score.mid", "nylon", tmp_path / "nylon.m4a")
    assert (tmp_path / "nylon.m4a").stat().st_size > 2000


def test_reading_carries_on_after_a_restart(tmp_path, reading, monkeypatch):
    source = tmp_path / "scan.png"
    source.touch()
    quick = score.run_homr
    stuck, stop = threading.Event(), threading.Event()

    def slow_homr(images, folder):
        stuck.set()
        stop.wait(10)
        raise RuntimeError("the server stopped")
    monkeypatch.setattr(score, "run_homr", slow_homr)
    before = score.Scores(tmp_path)
    before.request("a-1-1", source, "image", 1, 1)
    before.request("b-1-1", source, "image", 1, 1)
    assert stuck.wait(5)
    saved = (tmp_path / "scores" / "queue.json").read_text()
    stop.set()
    settle(before, "b-1-1", "failed")

    # The new server only has what was on disk.
    (tmp_path / "scores" / "queue.json").write_text(saved)
    monkeypatch.setattr(score, "run_homr", quick)
    after = score.Scores(tmp_path)
    assert after.resume() == 2
    settle(after, "a-1-1", "ready")
    settle(after, "b-1-1", "ready")
    assert score.Scores(tmp_path).resume() == 0


def test_music_that_keeps_stopping_the_server_is_given_up(tmp_path, reading):
    (tmp_path / "scores").mkdir()
    queue = tmp_path / "scores" / "queue.json"
    queue.write_text(json.dumps({"a-1-1": {"source": "x.png", "kind": "image", "first": 1,
                                           "last": 1, "tries": score.MAX_TRIES}}))
    scores = score.Scores(tmp_path)
    assert scores.resume() == 0
    assert scores.status("a-1-1")["state"] == "failed"
    assert not queue.exists()


@pytest.mark.parametrize("text", ["", "[]", '{"a-1-1": {}}', '{"a-1-1": 3}'])
def test_a_damaged_queue_does_not_stop_the_server(tmp_path, text):
    (tmp_path / "scores").mkdir()
    (tmp_path / "scores" / "queue.json").write_text(text)
    assert score.Scores(tmp_path).resume() == 0


def settle(scores, key, state):
    for _ in range(100):
        with scores._lock:
            found = scores._state.get(key, {}).get("state")
        if found == state:
            return
        time.sleep(0.05)
    raise AssertionError(found)
