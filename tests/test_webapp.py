import shutil
import subprocess
import time

import pytest
from PIL import Image

from fretshelf import auth
from fretshelf.config import Config
from fretshelf.library import LibraryUnavailable, rescan
from fretshelf.webapp import create_app

PASSWORD = "correct horse"


@pytest.fixture
def config(tmp_path):
    library = tmp_path / "library"
    (library / "SG" / "Artist - Tune").mkdir(parents=True)
    (library / "SG" / "Artist - Tune" / "tab.pdf").write_bytes(b"%PDF-1.4 test")
    (library / "SG" / "Artist - Tune" / "song.mp3").write_bytes(b"0123456789")
    return Config(library=library, data=tmp_path / "data", cache=tmp_path / "cache")


@pytest.fixture
def app(config):
    app = create_app(config)
    db = app.extensions["fretshelf_db"]
    auth.set_user(db, "admin", PASSWORD, admin=True)
    auth.set_user(db, "kid", PASSWORD)
    rescan(config, db)
    return app


def login(app, name="admin", remember=True):
    client = app.test_client()
    response = client.post("/api/login", json={"username": name, "password": PASSWORD, "remember": remember})
    assert response.status_code == 200
    return client, {"Authorization": f"Bearer {response.get_json()['token']}"}


def first_lesson(client, headers):
    lesson_id = client.get("/api/lessons", headers=headers).get_json()[0]["id"]
    return client.get(f"/api/lessons/{lesson_id}", headers=headers).get_json()


def test_login_required(app):
    assert app.test_client().get("/api/lessons").status_code == 401


def test_wrong_password_then_rate_limit(app):
    client = app.test_client()
    codes = [client.post("/api/login", json={"username": "admin", "password": "nope"}).status_code
             for _ in range(11)]
    assert codes == [401] * 10 + [429]


def test_session_survives_restart(app, config):
    _, headers = login(app)
    restarted = create_app(config).test_client()
    assert restarted.get("/api/me", headers=headers).status_code == 200


def test_logout_revokes_token(app):
    client, headers = login(app)
    client.post("/api/logout", headers=headers)
    assert client.get("/api/me", headers=headers).status_code == 401


def test_favourite_is_per_user_and_survives_rescan(app, config):
    client, headers = login(app)
    lesson = first_lesson(client, headers)
    assert client.put(f"/api/favourites/{lesson['id']}", headers=headers).status_code == 200
    rescan(config, app.extensions["fretshelf_db"])
    assert first_lesson(client, headers)["favourite"] is True
    other, other_headers = login(app, "kid")
    assert first_lesson(other, other_headers)["favourite"] is False


def test_unmounted_library_keeps_the_index(app, config):
    shutil.rmtree(config.library / "SG")
    with pytest.raises(LibraryUnavailable):
        rescan(config, app.extensions["fretshelf_db"])
    client, headers = login(app)
    assert len(client.get("/api/lessons", headers=headers).get_json()) == 1


def test_file_download_supports_seeking(app):
    client, headers = login(app)
    song = next(i for i in first_lesson(client, headers)["items"] if i["kind"] == "audio")
    response = client.get(f"/api/items/{song['id']}/file", headers={**headers, "Range": "bytes=2-5"})
    assert (response.status_code, response.data) == (206, b"2345")


def test_symlink_out_of_library_is_refused(app, config, tmp_path):
    secret = tmp_path / "secret.pdf"
    secret.write_bytes(b"private")
    (config.library / "SG" / "Artist - Tune" / "leak.pdf").symlink_to(secret)
    rescan(config, app.extensions["fretshelf_db"])
    client, headers = login(app)
    leak = next(i for i in first_lesson(client, headers)["items"] if i["title"] == "leak")
    assert client.get(f"/api/items/{leak['id']}/file", headers=headers).status_code == 404


def test_progress_and_bookmarks(app):
    client, headers = login(app)
    item = first_lesson(client, headers)["items"][0]
    url = f"/api/items/{item['id']}"
    assert client.put(f"{url}/progress", json={"position": 12}, headers=headers).status_code == 200
    assert client.put(f"{url}/progress", json={"position": "x"}, headers=headers).status_code == 400
    assert first_lesson(client, headers)["items"][0]["progress"] == 12
    created = client.post(f"{url}/bookmarks", json={"start": 3, "title": "Turnaround"}, headers=headers)
    assert created.status_code == 201
    bookmark = f"/api/bookmarks/{created.get_json()['id']}"
    other, other_headers = login(app, "kid")
    assert other.put(bookmark, json={"title": "Mine"}, headers=other_headers).status_code == 404
    assert client.put(bookmark, json={"title": " "}, headers=headers).status_code == 400
    assert client.put(bookmark, json={"title": "Intro"}, headers=headers).status_code == 200
    assert [b["title"] for b in client.get(url, headers=headers).get_json()["bookmarks"]] == ["Intro"]
    client.delete(bookmark, headers=headers)


def test_last_opened(app):
    client, headers = login(app)
    lesson = first_lesson(client, headers)

    def last_opened(client=client, headers=headers):
        return client.get("/api/lessons", headers=headers).get_json()[0]["last_opened"]

    def opened(at, lesson_id=lesson["id"]):
        return client.put(f"/api/lessons/{lesson_id}/opened", json={"at": at}, headers=headers).status_code

    assert last_opened() is None
    # Before openings were recorded, progress is all there is.
    client.put(f"/api/items/{lesson['items'][0]['id']}/progress", json={"position": 2}, headers=headers)
    assert last_opened() >= time.time() - 60
    # Opened offline a while ago and only sent now: the time it was opened counts.
    assert opened(1_700_000_000) == 200
    assert last_opened() == 1_700_000_000
    assert opened(1_600_000_000) == 200  # another device catching up
    assert last_opened() == 1_700_000_000
    assert opened(int(time.time()) + 99_999) == 200  # a clock that runs ahead
    assert last_opened() <= time.time()
    assert [opened("x"), opened(None), opened(-1), opened(1, "nope")] == [400, 400, 400, 404]
    assert last_opened(*login(app, "kid")) is None


def test_https_behind_proxy_gives_secure_cookie(config, monkeypatch):
    monkeypatch.setenv("FRETSHELF_BEHIND_PROXY", "1")
    app = create_app(config)
    auth.set_user(app.extensions["fretshelf_db"], "admin", PASSWORD)
    response = app.test_client().post(
        "/api/login", json={"username": "admin", "password": PASSWORD},
        headers={"X-Forwarded-Proto": "https"},
    )
    assert "Secure" in response.headers["Set-Cookie"]


def test_only_admin_can_organise(app):
    client, headers = login(app, "kid")
    assert client.post("/api/scan", headers=headers).status_code == 403


def test_folder_rule_rescans(app):
    client, headers = login(app)
    response = client.put("/api/folders/rule", json={"path": "SG/Artist - Tune", "rule": "ignore"}, headers=headers)
    assert response.get_json() == {"lessons": 0}


def test_folder_listing_cannot_escape(app):
    client, headers = login(app)
    assert client.get("/api/folders?path=../..", headers=headers).status_code == 404


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="needs ffmpeg")
def test_avi_is_converted_with_chapters_available(app, config):
    video = config.library / "SG" / "Artist - Tune" / "clip.avi"
    subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=duration=1:size=160x120:rate=10",
         "-c:v", "mpeg4", str(video)], check=True,
    )
    rescan(config, app.extensions["fretshelf_db"])
    client, headers = login(app)
    clip = next(i for i in first_lesson(client, headers)["items"] if i["title"] == "clip")
    url = f"/api/items/{clip['id']}"
    assert client.get(url, headers=headers).get_json()["mode"] == "transcode"
    assert client.get(f"{url}/file", headers=headers).status_code == 409
    client.post(f"{url}/prepare", headers=headers)
    for _ in range(100):
        status = client.get(url, headers=headers).get_json()["status"]
        if status["state"] in ("ready", "failed"):
            break
        time.sleep(0.1)
    assert status == {"state": "ready"}
    assert client.get(f"{url}/file", headers=headers).status_code == 200


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="needs ffmpeg")
def test_smaller_copy_for_download(app, config, tmp_path):
    video = config.library / "SG" / "Artist - Tune" / "clip.mp4"
    subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=duration=1:size=1280x720:rate=10",
         "-pix_fmt", "yuv420p", str(video)], check=True,
    )
    rescan(config, app.extensions["fretshelf_db"])
    client, headers = login(app)
    items = {i["title"]: i["id"] for i in first_lesson(client, headers)["items"]}
    url = f"/api/items/{items['clip']}"
    assert client.get(f"{url}/file?quality=360", headers=headers).status_code == 409
    for _ in range(100):
        status = client.post(f"{url}/prepare?quality=360", headers=headers).get_json()
        if status["state"] in ("ready", "failed"):
            break
        time.sleep(0.1)
    assert status == {"state": "ready"}
    small = tmp_path / "small.mp4"
    small.write_bytes(client.get(f"{url}/file?quality=360", headers=headers).data)
    height = subprocess.run(
        ["ffprobe", "-v", "error", "-show_entries", "stream=height", "-of", "csv=p=0", str(small)],
        capture_output=True, text=True, check=True,
    ).stdout.strip()
    assert height == "360"
    # The original is untouched, and bad requests are refused.
    assert client.get(f"{url}/file", headers=headers).data == video.read_bytes()
    assert client.get(f"{url}/file?quality=999", headers=headers).status_code == 400
    assert client.get(f"/api/items/{items['song']}/file?quality=360", headers=headers).status_code == 400


def test_cover(app, config):
    client, headers = login(app)
    url = f"/api/lessons/{first_lesson(client, headers)['id']}/cover"
    # The fixture's PDF is not a real one: no cover rather than an error.
    assert client.get(url, headers=headers).status_code == 404
    Image.new("RGB", (400, 400), "blue").save(config.library / "SG" / "Artist - Tune" / "cover.jpg")
    rescan(config, app.extensions["fretshelf_db"])
    response = client.get(url, headers=headers)
    assert response.status_code == 200 and response.mimetype == "image/jpeg"
    assert app.test_client().get(url).status_code == 401


def test_covers_are_made_ahead_of_time(app, config):
    Image.new("RGB", (40, 40), "blue").save(config.library / "SG" / "Artist - Tune" / "cover.jpg")
    rescan(config, app.extensions["fretshelf_db"])
    app.extensions["fretshelf_warm_covers"]()
    for _ in range(100):
        if list((config.cache / "covers").glob("*.jpg")):
            break
        time.sleep(0.05)
    assert len(list((config.cache / "covers").glob("*.jpg"))) == 1


def test_request_log_has_no_token(app, caplog):
    client, headers = login(app)
    token = headers["Authorization"].split()[1]
    with caplog.at_level("DEBUG", logger="fretshelf"):
        client.get(f"/api/lessons?token={token}")
    assert "GET /api/lessons 200" in caplog.text
    assert token not in caplog.text


def test_rule_for_something_that_is_not_a_folder(app):
    client, headers = login(app)
    response = client.put("/api/folders/rule", json={"path": "SG/nope", "rule": "lesson"}, headers=headers)
    assert response.status_code == 404


def test_link_is_shared_and_survives_rescan(app, config):
    client, headers = login(app)
    lesson = first_lesson(client, headers)
    ids = {i["kind"]: i["id"] for i in lesson["items"]}
    url = f"/api/lessons/{lesson['id']}/links/{ids['audio']}"
    assert client.put(url, json={"document_id": ids["pdf"], "page": 3}, headers=headers).status_code == 200
    rescan(config, app.extensions["fretshelf_db"])
    other, other_headers = login(app, "kid")
    assert first_lesson(other, other_headers)["links"] == [
        {"media_id": ids["audio"], "document_id": ids["pdf"], "page": 3}
    ]
    assert other.delete(url, headers=other_headers).status_code == 200
    assert first_lesson(client, headers)["links"] == []


def test_link_rejects_bad_input(app):
    client, headers = login(app)
    lesson = first_lesson(client, headers)
    ids = {i["kind"]: i["id"] for i in lesson["items"]}
    url = f"/api/lessons/{lesson['id']}/links/{ids['audio']}"
    assert client.put(url, json={"document_id": ids["pdf"], "page": 0}, headers=headers).status_code == 400
    assert client.put(url, json={"document_id": ids["audio"], "page": 1}, headers=headers).status_code == 404
    assert app.test_client().put(url, json={}).status_code == 401


def test_lesson_files_come_with_their_size(app, config):
    client, headers = login(app)
    sizes = {i["kind"]: i["size"] for i in first_lesson(client, headers)["items"]}
    assert sizes == {"audio": 10, "pdf": 13}
    (config.library / "SG" / "Artist - Tune" / "song.mp3").unlink()
    sizes = {i["kind"]: i["size"] for i in first_lesson(client, headers)["items"]}
    assert sizes == {"audio": None, "pdf": 13}


def test_converted_copy_can_be_checked_and_deleted(app, config):
    client, headers = login(app)
    song = next(i for i in first_lesson(client, headers)["items"] if i["kind"] == "audio")
    url = f"/api/items/{song['id']}/prepare"
    assert client.get(url, headers=headers).get_json() == {"state": "needed"}
    config.cache.mkdir(parents=True, exist_ok=True)
    converted = config.cache / f"{song['id']}.mp4"
    converted.write_bytes(b"converted")
    assert client.get(url, headers=headers).get_json() == {"state": "ready"}
    assert app.test_client().delete(url).status_code == 401
    assert converted.exists()
    assert client.delete(url, headers=headers).get_json() == {"state": "needed"}
    assert not converted.exists()
    assert (config.library / "SG" / "Artist - Tune" / "song.mp3").exists()


def test_admin_can_see_and_clear_the_cache(app, config):
    client, headers = login(app)
    config.cache.mkdir(parents=True, exist_ok=True)
    (config.cache / "a.mp4").write_bytes(b"x" * 100)
    (config.cache / "b-360.mp4").write_bytes(b"x" * 50)
    (config.cache / "covers").mkdir()
    (config.cache / "covers" / "c.jpg").write_bytes(b"cover")
    assert client.get("/api/cache", headers=headers).get_json() == {"files": 2, "size": 150, "days": 30}
    kid, kid_headers = login(app, "kid")
    assert kid.get("/api/cache", headers=kid_headers).status_code == 403
    assert kid.delete("/api/cache", headers=kid_headers).status_code == 403
    assert (config.cache / "a.mp4").exists()
    assert client.delete("/api/cache", headers=headers).get_json() == {"files": 0, "size": 0, "days": 30}
    assert not list(config.cache.glob("*.mp4"))
    assert (config.cache / "covers" / "c.jpg").exists()


def test_scheduled_scan_picks_up_new_files(app, config, monkeypatch):
    import threading
    import time as real_time
    from fretshelf import webapp

    pause = real_time.sleep
    waits = []

    def fake_sleep(seconds):
        # Only the scan thread is sped up; the rest of the process sleeps for real.
        if threading.current_thread().name != "scheduled-scan":
            return pause(seconds)
        waits.append(seconds)
        if len(waits) > 1:
            threading.Event().wait()  # park the loop after its first scan

    monkeypatch.setattr(webapp.time, "sleep", fake_sleep)
    (config.library / "SG" / "New - Lesson").mkdir()
    (config.library / "SG" / "New - Lesson" / "tab.pdf").write_bytes(b"%PDF-1.4 test")
    app.extensions["fretshelf_scan_every"](2)
    db = app.extensions["fretshelf_db"]
    for _ in range(100):
        if db.one("SELECT 1 FROM lessons WHERE title = 'Lesson'"):
            break
        pause(0.05)
    assert db.one("SELECT 1 FROM lessons WHERE title = 'Lesson'")
    assert waits[0] == 2 * 3600


def test_tunings_are_per_user_and_safe_to_send_twice(app):
    client, admin = login(app)
    kid_client, kid = login(app, "kid")
    tuning = {"name": "Drop C", "notes": [36, 43, 48, 53, 57, 62]}
    for _ in range(2):
        assert client.put("/api/tunings/abc", headers=admin, json=tuning).status_code == 200
    assert client.get("/api/tunings", headers=admin).get_json() == [{"id": "abc", **tuning}]
    assert kid_client.get("/api/tunings", headers=kid).get_json() == []

    kid_client.put("/api/tunings/abc", headers=kid, json={"name": "Kid's", "notes": [40]})
    kid_client.delete("/api/tunings/abc", headers=kid)
    assert client.get("/api/tunings", headers=admin).get_json()[0]["name"] == "Drop C"
    client.delete("/api/tunings/abc", headers=admin)
    assert client.get("/api/tunings", headers=admin).get_json() == []


def test_bad_tunings_are_refused(app):
    client, headers = login(app)
    for bad in ({"name": "", "notes": [40]}, {"name": "x", "notes": []}, {"name": "x", "notes": ["E"]},
                {"name": "x", "notes": [True]}, {"name": "x", "notes": [200]}, {"name": "x"}):
        assert client.put("/api/tunings/abc", headers=headers, json=bad).status_code == 400
    assert app.test_client().get("/api/tunings").status_code == 401
