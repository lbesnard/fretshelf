"""HTTP API, and static hosting of the Flutter web app."""

import functools
import json
import logging
import os
import threading
import time
from pathlib import Path

from flask import Flask, abort, g, jsonify, request, send_file, send_from_directory
from werkzeug.exceptions import HTTPException
from werkzeug.middleware.proxy_fix import ProxyFix

from . import __version__, auth, covers, media, score, stream
from .config import Config
from .db import Database
from .library import LibraryUnavailable, rescan
from .matching import MEDIA, suggest_links
from .scanner import RULES

COOKIE = "fretshelf_token"
log = logging.getLogger("fretshelf")

MAX_FAILURES = 10
FAILURE_WINDOW = 300


def create_app(config: Config) -> Flask:
    app = Flask(__name__, static_folder=None)
    # Behind Traefik: take the real client address and https from its headers.
    if os.environ.get("FRETSHELF_BEHIND_PROXY") == "1":
        app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1, x_proto=1, x_host=1)
    db = Database(config.data / "fretshelf.db")
    converter = media.Converter(config.cache)
    scores = score.Scores(config.cache)
    streams = stream.Streams(config.cache)
    scan_lock = threading.Lock()
    failures: dict[str, list[float]] = {}
    probes: dict[tuple, dict] = {}
    app.extensions["fretshelf_db"] = db
    app.extensions["fretshelf_converter"] = converter
    app.extensions["fretshelf_scores"] = scores
    app.extensions["fretshelf_streams"] = streams
    missing_for_scores = score.missing_tools()
    if missing_for_scores:
        log.info("Reading sheet music is off: not installed: %s", ", ".join(missing_for_scores))
    else:
        scores.resume()

    def body() -> dict:
        data = request.get_json(silent=True)
        if not isinstance(data, dict):
            abort(400, "Expected a JSON object")
        return data

    def number(value) -> float:
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not 0 <= value < 1e9:
            abort(400, "Expected a positive number")
        return float(value)

    def token_from_request() -> str:
        header = request.headers.get("Authorization", "")
        if header.startswith("Bearer "):
            return header[7:]
        # <video> tags cannot send headers, so media GETs may use the cookie or ?token=.
        if request.method == "GET":
            return request.args.get("token") or request.cookies.get(COOKIE, "")
        return ""

    def logged_in(admin=False):
        def decorate(view):
            @functools.wraps(view)
            def wrapped(*args, **kwargs):
                user = auth.user_for_token(db, token_from_request())
                if not user:
                    abort(401, "Please log in")
                if admin and not user["is_admin"]:
                    abort(403, "Admin only")
                g.user = user
                return view(*args, **kwargs)
            return wrapped
        return decorate

    @app.errorhandler(HTTPException)
    def http_error(error):
        return jsonify(error=error.description), error.code

    @app.before_request
    def start_timer():
        g.started = time.monotonic()

    @app.after_request
    def log_request(response):
        path = request.path
        if path != "/api/health":
            # Frequent and uninteresting unless something goes wrong.
            routine = path.endswith(("/cover", "/progress")) or not path.startswith("/api/")
            level = logging.DEBUG if routine and response.status_code < 500 else logging.INFO
            user = g.get("user")
            log.log(level, "%s %s %s %dms %s", request.method, path, response.status_code,
                    (time.monotonic() - g.get("started", time.monotonic())) * 1000,
                    user["username"] if user else "-")
        return response

    @app.after_request
    def cors(response):
        # Lets `flutter run -d chrome` talk to the API during development.
        origin = os.environ.get("FRETSHELF_CORS_ORIGIN")
        if origin:
            response.headers["Access-Control-Allow-Origin"] = origin
            response.headers["Access-Control-Allow-Headers"] = "Authorization, Content-Type"
            response.headers["Access-Control-Allow-Methods"] = "GET, POST, PUT, DELETE"
        return response

    @app.get("/api/health")
    def health():
        return jsonify(status="ok", version=__version__)

    # ── accounts ────────────────────────────────────────────────────────────
    @app.post("/api/login")
    def login():
        data = body()
        who = request.remote_addr or "?"
        recent = [t for t in failures.get(who, []) if t > time.time() - FAILURE_WINDOW]
        if len(recent) >= MAX_FAILURES:
            abort(429, "Too many failed logins, wait a few minutes")
        remember = bool(data.get("remember"))
        token = auth.login(db, str(data.get("username", "")), str(data.get("password", "")), remember)
        if not token:
            failures[who] = recent + [time.time()]
            log.warning("Failed login for '%s' from %s", str(data.get("username", ""))[:50], who)
            abort(401, "Wrong username or password")
        failures.pop(who, None)
        user = auth.user_for_token(db, token)
        response = jsonify(token=token, username=user["username"], is_admin=bool(user["is_admin"]))
        response.set_cookie(
            COOKIE, token, httponly=True, samesite="Lax", secure=request.is_secure,
            max_age=auth.REMEMBER_SECONDS if remember else None,
        )
        return response

    @app.post("/api/logout")
    @logged_in()
    def logout():
        auth.logout(db, token_from_request())
        response = jsonify(ok=True)
        response.delete_cookie(COOKIE)
        return response

    @app.get("/api/me")
    @logged_in()
    def me():
        return jsonify(username=g.user["username"], is_admin=bool(g.user["is_admin"]))

    # ── library ─────────────────────────────────────────────────────────────
    @app.get("/api/lessons")
    @logged_in()
    def lessons():
        rows = db.query(
            """
            SELECT l.*, f.lesson_id IS NOT NULL AS favourite,
                   (SELECT group_concat(DISTINCT kind) FROM items i WHERE i.lesson_id = l.id) AS kinds,
                   -- Progress: for lessons opened before `opened` existed.
                   coalesce(o.opened_at,
                            (SELECT max(updated_at) FROM progress p
                              WHERE p.lesson_id = l.id AND p.user_id = ?)) AS last_opened
            FROM lessons l
            LEFT JOIN opened o ON o.lesson_id = l.id AND o.user_id = ?
            LEFT JOIN favourites f ON f.lesson_id = l.id AND f.user_id = ?
            ORDER BY l.category COLLATE NOCASE, l.artist COLLATE NOCASE, l.title COLLATE NOCASE
            """,
            g.user["id"], g.user["id"], g.user["id"],
        )
        for row in rows:
            row["favourite"] = bool(row["favourite"])
            row["kinds"] = sorted((row["kinds"] or "").split(","))
        return jsonify(rows)

    @app.get("/api/lessons/<lesson_id>")
    @logged_in()
    def lesson(lesson_id):
        row = db.one("SELECT * FROM lessons WHERE id = ?", lesson_id)
        if not row:
            abort(404, "Lesson not found")
        row["favourite"] = bool(
            db.one("SELECT 1 FROM favourites WHERE user_id = ? AND lesson_id = ?", g.user["id"], lesson_id)
        )
        row["items"] = db.query(
            """
            SELECT i.id, i.path, i.kind, i.title, i.section, p.position AS progress
            FROM items i LEFT JOIN progress p ON p.item_id = i.id AND p.user_id = ?
            WHERE i.lesson_id = ? ORDER BY i.position
            """,
            g.user["id"], lesson_id,
        )
        for i in row["items"]:
            # So the app can say how big a download will be.
            try:
                i["size"] = find_item(i["id"])[1].stat().st_size
            except (HTTPException, OSError):
                i["size"] = None
        present = {i["id"] for i in row["items"]}
        row["links"] = [
            link for link in db.query(
                "SELECT media_id, document_id, page FROM links WHERE lesson_id = ?", lesson_id)
            if link["media_id"] in present and link["document_id"] in present
        ]
        linked = {link["media_id"] for link in row["links"]}
        row["suggestions"] = [s for s in suggest_links(row["items"]) if s["media_id"] not in linked]
        return jsonify(row)

    bad_covers: set[Path] = set()  # files that cannot be turned into a picture
    warm_lock = threading.Lock()

    def cover_files(lesson_id) -> tuple[str, Path, Path] | None:
        """(kind, source file, thumbnail) of a lesson's cover."""
        items = db.query("SELECT id, kind, path FROM items WHERE lesson_id = ? ORDER BY position", lesson_id)
        chosen = covers.pick_cover(items)
        if not chosen:
            return None
        _, source = find_item(chosen["id"])
        # A changed file gets a new thumbnail.
        target = config.cache / "covers" / f"{chosen['id']}-{source.stat().st_mtime_ns}.jpg"
        return chosen["kind"], source, target

    def make_cover(kind, source, target, wait=-1) -> bool:
        try:
            return covers.make_thumbnail(source, kind, target, wait)
        except PermissionError:
            raise
        except Exception as error:  # damaged or password-protected file
            bad_covers.add(target)
            log.warning("No cover from %s: %s", source, error)
            return False

    def warm_covers():
        """Makes the missing covers ahead of time, one by one."""
        if not warm_lock.acquire(blocking=False):
            return
        try:
            lessons = db.query("SELECT id FROM lessons")
            made = 0
            started = time.monotonic()
            for number, row in enumerate(lessons, start=1):
                try:
                    files = cover_files(row["id"])
                    if files and not files[2].exists() and files[2] not in bad_covers:
                        made += make_cover(*files)
                        if made and made % 50 == 0:
                            log.info("Covers: %d made, %d of %d lessons checked", made, number, len(lessons))
                        time.sleep(0.05)  # let waiting requests have a turn
                except PermissionError as error:
                    log.error("Cannot write covers: %s", error)
                    return
                except (HTTPException, OSError) as error:  # file gone since the scan
                    log.warning("Cover skipped: %s", error)
            log.info("Covers ready: %d new in %.0f s", made, time.monotonic() - started)
        finally:
            warm_lock.release()

    def warm_covers_in_background():
        threading.Thread(target=warm_covers, daemon=True).start()

    app.extensions["fretshelf_warm_covers"] = warm_covers_in_background

    @app.get("/api/lessons/<lesson_id>/cover")
    @logged_in()
    def cover(lesson_id):
        files = cover_files(lesson_id)
        if not files or files[2] in bad_covers:
            abort(404, "No cover")
        target = files[2]
        if not target.exists():
            try:
                # Give up quickly: scrolling asks for dozens at once, and
                # waiting for each other would use up every server thread.
                made = make_cover(*files, wait=0.5)
            except PermissionError as error:
                log.error("Cannot write covers: %s", error)
                abort(503, "The server cannot write to its cache folder")
            if not made:
                abort(404 if target in bad_covers else 503, "No cover yet")
        return send_file(target.resolve(), mimetype="image/jpeg", max_age=86400)

    @app.route("/api/lessons/<lesson_id>/links/<media_id>", methods=["PUT", "DELETE"])
    @logged_in()
    def link(lesson_id, media_id):
        if request.method == "DELETE":
            db.execute("DELETE FROM links WHERE lesson_id = ? AND media_id = ?", lesson_id, media_id)
            return jsonify(linked=False)
        data = body()
        document_id = data.get("document_id")
        page = int(number(data.get("page")))

        def kind(item_id):
            found = db.one("SELECT kind FROM items WHERE lesson_id = ? AND id = ?", lesson_id, item_id)
            return found and found["kind"]

        if not isinstance(document_id, str) or page < 1:
            abort(400, "Expected a document and a page")
        if kind(media_id) not in MEDIA or kind(document_id) not in ("pdf", "image"):
            abort(404, "File not found")
        db.execute("INSERT OR REPLACE INTO links VALUES (?,?,?,?)", lesson_id, media_id, document_id, page)
        return jsonify(linked=True)

    @app.route("/api/favourites/<lesson_id>", methods=["PUT", "DELETE"])
    @logged_in()
    def favourite(lesson_id):
        if request.method == "PUT":
            if not db.one("SELECT 1 FROM lessons WHERE id = ?", lesson_id):
                abort(404, "Lesson not found")
            db.execute("INSERT OR IGNORE INTO favourites VALUES (?,?)", g.user["id"], lesson_id)
        else:
            db.execute("DELETE FROM favourites WHERE user_id = ? AND lesson_id = ?", g.user["id"], lesson_id)
        return jsonify(favourite=request.method == "PUT")

    @app.put("/api/lessons/<lesson_id>/opened")
    @logged_in()
    def opened(lesson_id):
        # The device says when: it may have been offline at the time.
        at = body().get("at")
        now = int(time.time())
        if isinstance(at, bool) or not isinstance(at, int) or at < 0:
            abort(400, "Expected a time")
        if not db.one("SELECT 1 FROM lessons WHERE id = ?", lesson_id):
            abort(404, "Lesson not found")
        db.execute(
            """
            INSERT INTO opened VALUES (?,?,?)
            ON CONFLICT DO UPDATE SET opened_at = max(opened_at, excluded.opened_at)
            """,
            g.user["id"], lesson_id, min(at, now),
        )
        return jsonify(ok=True)

    # ── media ───────────────────────────────────────────────────────────────
    def find_item(item_id) -> tuple[dict, Path]:
        item = db.one("SELECT * FROM items WHERE id = ? LIMIT 1", item_id)
        if not item:
            abort(404, "File not found")
        root = config.library.resolve()
        path = (root / item["path"]).resolve()
        if not path.is_relative_to(root) or not path.is_file():
            abort(404, "File not found")
        return item, path

    def probe_cached(path: Path) -> dict:
        key = (str(path), path.stat().st_mtime)
        if key not in probes:
            probes[key] = media.probe(path)
        return probes[key]

    def playback(item, path) -> tuple[str, dict]:
        """(mode, status) for an item."""
        info = probe_cached(path) if item["kind"] == "video" else {}
        mode = media.plan(path, item["kind"], info)
        if mode in ("direct", "manual"):
            status = {"state": "ready" if mode == "direct" else "manual"}
        else:
            status = converter.status(item["id"])
        return mode, status

    def requested_quality(item) -> str | None:
        """A smaller copy asked for with ?quality=480. Only videos have them."""
        quality = request.args.get("quality")
        if not quality:
            return None
        if quality not in media.QUALITIES or item["kind"] != "video":
            abort(400, "No such quality for this file")
        return quality

    @app.get("/api/items/<item_id>")
    @logged_in()
    def item_info(item_id):
        item, path = find_item(item_id)
        mode, status = playback(item, path)
        chapters = []
        if item["kind"] in ("video", "audio"):
            chapters = media.chapters_from_probe(probe_cached(path))
        bookmarks = db.query(
            "SELECT id, start, title FROM bookmarks WHERE user_id = ? AND item_id = ? ORDER BY start",
            g.user["id"], item_id,
        )
        return jsonify(mode=mode, status=status, chapters=chapters, bookmarks=bookmarks,
                       qualities=stream_qualities(item, path, mode))

    def stream_qualities(item, path, mode) -> dict[str, str]:
        """How each smaller size of a video would be sent: 'file' (already
        converted), 'live' (converted while it plays) or 'original' (which is
        no bigger)."""
        if item["kind"] != "video":
            return {}
        info = probe_cached(path)
        if not stream.video_duration(info):
            return {}  # a playlist needs to know the length
        found = {}
        for quality in media.QUALITIES:
            if mode == "direct" and not stream.is_smaller(info, quality):
                found[quality] = "original"
            elif converter.target(f"{item['id']}-{quality}").exists():
                found[quality] = "file"
            else:
                found[quality] = "live"
        return found

    def stream_source(item_id, quality) -> tuple[Path, float]:
        item, path = find_item(item_id)
        if quality not in media.QUALITIES or item["kind"] != "video":
            abort(404, "No such quality for this file")
        duration = stream.video_duration(probe_cached(path))
        if not duration:
            abort(409, "This file cannot be streamed in a smaller size")
        return path, duration

    @app.get("/api/items/<item_id>/stream/<quality>/index.m3u8")
    @logged_in()
    def stream_playlist(item_id, quality):
        _, duration = stream_source(item_id, quality)
        return app.response_class(stream.playlist(duration, token_from_request()),
                                  mimetype="application/vnd.apple.mpegurl",
                                  headers={"Cache-Control": "no-store"})

    @app.get("/api/items/<item_id>/stream/<quality>/<int:number>.ts")
    @logged_in()
    def stream_piece(item_id, quality, number):
        path, duration = stream_source(item_id, quality)
        if number >= stream.piece_count(duration):
            abort(404, "The video is shorter than that")
        try:
            piece = streams.piece(f"{item_id}-{quality}", path, quality, duration, number, g.user["id"])
        except (OSError, RuntimeError) as error:
            log.error("Streaming failed: %s: %s", path, error)
            abort(500, "The video could not be converted")
        if not piece:
            abort(503, "The server is still converting this part")
        return send_file(piece.resolve(), mimetype="video/mp2t", max_age=3600)

    @app.post("/api/items/<item_id>/prepare")
    @logged_in()
    def prepare(item_id):
        item, path = find_item(item_id)
        quality = requested_quality(item)
        if quality:
            return jsonify(converter.request(f"{item_id}-{quality}", path, item["kind"], quality))
        mode, status = playback(item, path)
        if mode not in ("direct", "manual"):
            status = converter.request(item_id, path, item["kind"], mode)
        return jsonify(status)

    @app.route("/api/items/<item_id>/prepare", methods=["GET", "DELETE"])
    @logged_in()
    def prepared(item_id):
        """How a conversion is going, without starting one; or delete its result."""
        item, _ = find_item(item_id)
        quality = requested_quality(item)
        key = f"{item_id}-{quality}" if quality else item_id
        if request.method == "DELETE":
            if not converter.discard(key):
                abort(409, "This file is still being converted")
            log.info("%s deleted the converted copy of '%s' (%s)",
                     g.user["username"], item["path"], quality or "original")
        return jsonify(converter.status(key))

    @app.route("/api/cache", methods=["GET", "DELETE"])
    @logged_in(admin=True)
    def cache():
        """What converted videos take on disk; or delete them all."""
        if request.method == "DELETE":
            removed, freed = converter.clean()
            for other in (scores, streams):
                more, more_freed = other.clean()
                removed, freed = removed + more, freed + more_freed
            log.info("%s cleared the cache: %d files, %.0f MB", g.user["username"], removed, freed / 1e6)
        files, size = converter.usage()
        for other in (scores, streams):
            more, more_size = other.usage()
            files, size = files + more, size + more_size
        return jsonify(files=files, size=size, days=config.cache_days)

    # ── sheet music → MusicXML, pictures and sound ─────────────────────────
    def score_item(item_id) -> tuple[dict, Path, int]:
        if missing_for_scores:
            abort(501, "Reading sheet music is not installed on this server")
        item, path = find_item(item_id)
        if item["kind"] not in ("pdf", "image"):
            abort(400, "Only PDFs and pictures can be read")
        total = pdf_pages(path) if item["kind"] == "pdf" else 1
        return item, path, total

    def pdf_pages(path: Path) -> int:
        import pypdfium2 as pdfium
        document = pdfium.PdfDocument(str(path))
        try:
            return len(document)
        finally:
            document.close()

    def score_range(total) -> tuple[int, int]:
        data = request.get_json(silent=True) if request.method in ("POST", "PUT") else None
        source = data if isinstance(data, dict) else request.args
        try:
            return score.parse_pages(source.get("from"), source.get("to"), total)
        except ValueError as error:
            abort(400, str(error))

    @app.route("/api/items/<item_id>/score", methods=["GET", "POST", "DELETE"])
    @logged_in()
    def item_scores(item_id):
        """GET: what has been read from this file. POST {from, to}: read pages
        (slow: it runs in the background). DELETE ?from=&to=: forget one."""
        if missing_for_scores:
            return jsonify(available=False, scores=[])
        item, path, total = score_item(item_id)
        if request.method == "POST":
            first, last = score_range(total)
            scores.request(scores.key(item_id, first, last), path, item["kind"], first, last)
        elif request.method == "DELETE":
            first, last = score_range(total)
            if not scores.discard(scores.key(item_id, first, last)):
                abort(409, "This is still being read")
        return jsonify(available=True, pages=total, scores=scores.listing(item_id))

    def ready_score(item_id) -> tuple[str, dict, Path]:
        item, path, total = score_item(item_id)
        first, last = score_range(total)
        key = scores.key(item_id, first, last)
        if scores.status(key)["state"] != "ready":
            abort(404, "This has not been read yet")
        return key, item, path

    @app.get("/api/items/<item_id>/score/musicxml")
    @logged_in()
    def score_musicxml(item_id):
        key, item, _ = ready_score(item_id)
        scores.touch(key)
        stem = Path(item["path"]).stem
        _, _, label = key.partition("-")
        return send_file(scores.musicxml(key), mimetype="application/vnd.recordare.musicxml+xml",
                         as_attachment="download" in request.args,
                         download_name=f"{stem} p{label}.musicxml")

    @app.get("/api/items/<item_id>/score/layout")
    @logged_in()
    def score_layout(item_id):
        key, _, _ = ready_score(item_id)
        try:
            return jsonify(scores.layout(key))
        except Exception as error:
            log.error("Cannot draw the score: %s", error)
            abort(500, "The score could not be drawn")

    @app.get("/api/items/<item_id>/score/page/<int:number>")
    @logged_in()
    def score_page(item_id, number):
        key, _, _ = ready_score(item_id)
        scores.layout(key)
        target = scores.folder(key) / f"page{number}.png"
        if not target.exists():
            abort(404, "No such page")
        return send_file(target, mimetype="image/png", max_age=3600)

    @app.get("/api/items/<item_id>/score/audio")
    @logged_in()
    def score_audio(item_id):
        key, _, _ = ready_score(item_id)
        instrument = request.args.get("instrument", "piano")
        if instrument not in score.INSTRUMENTS:
            abort(400, "Unknown instrument")
        try:
            target = scores.audio(key, instrument)
        except Exception as error:
            log.error("Cannot play the score: %s", error)
            abort(500, "The score could not be played")
        return send_file(target, mimetype="audio/mp4", conditional=True)

    @app.get("/api/items/<item_id>/file")
    @logged_in()
    def item_file(item_id):
        item, path = find_item(item_id)
        quality = requested_quality(item)
        if quality:
            key = f"{item_id}-{quality}"
            if converter.status(key)["state"] != "ready":
                abort(409, "This file needs converting first")
            path = converter.target(key)
        else:
            mode, status = playback(item, path)
            if mode == "manual":
                abort(409, "Convert this DVD with: fretshelf convert-dvds")
            if mode != "direct":
                if status["state"] != "ready":
                    abort(409, "This file needs converting first")
                path = converter.target(item_id)
        mimetype = None
        if item["kind"] in ("video", "dvd") and path.suffix.lower() in (".mp4", ".m4v", ".mov"):
            mimetype = "video/mp4"
        return send_file(
            path, mimetype=mimetype, conditional=True,
            as_attachment="download" in request.args, download_name=path.name,
        )

    @app.put("/api/items/<item_id>/progress")
    @logged_in()
    def save_progress(item_id):
        position = number(body().get("position"))
        item, _ = find_item(item_id)
        db.execute(
            "INSERT OR REPLACE INTO progress VALUES (?,?,?,?,?)",
            g.user["id"], item_id, item["lesson_id"], position, int(time.time()),
        )
        return jsonify(ok=True)

    @app.post("/api/items/<item_id>/bookmarks")
    @logged_in()
    def add_bookmark(item_id):
        data = body()
        start = number(data.get("start"))
        title = str(data.get("title", "")).strip()[:200] or "Bookmark"
        find_item(item_id)
        new_id = db.execute(
            "INSERT INTO bookmarks (user_id, item_id, start, title) VALUES (?,?,?,?)",
            g.user["id"], item_id, start, title,
        )
        return jsonify(id=new_id, start=start, title=title), 201

    @app.put("/api/bookmarks/<int:bookmark_id>")
    @logged_in()
    def rename_bookmark(bookmark_id):
        title = str(body().get("title", "")).strip()[:200]
        if not title:
            abort(400, "Expected a name")
        if not db.one("SELECT 1 FROM bookmarks WHERE id = ? AND user_id = ?", bookmark_id, g.user["id"]):
            abort(404, "Chapter not found")
        db.execute("UPDATE bookmarks SET title = ? WHERE id = ?", title, bookmark_id)
        return jsonify(title=title)

    @app.delete("/api/bookmarks/<int:bookmark_id>")
    @logged_in()
    def delete_bookmark(bookmark_id):
        db.execute("DELETE FROM bookmarks WHERE id = ? AND user_id = ?", bookmark_id, g.user["id"])
        return jsonify(ok=True)

    # ── tuner ───────────────────────────────────────────────────────────────
    @app.get("/api/tunings")
    @logged_in()
    def tunings():
        rows = db.query("SELECT id, name, notes FROM tunings WHERE user_id = ? ORDER BY name COLLATE NOCASE",
                        g.user["id"])
        return jsonify([{**row, "notes": json.loads(row["notes"])} for row in rows])

    @app.put("/api/tunings/<tuning_id>")
    @logged_in()
    def save_tuning(tuning_id):
        data = body()
        name = str(data.get("name", "")).strip()[:100]
        notes = data.get("notes")
        if not name or len(tuning_id) > 64:
            abort(400, "Expected a name")
        # MIDI note numbers, one for each string.
        if (not isinstance(notes, list) or not 1 <= len(notes) <= 24
                or not all(type(n) is int and 0 <= n <= 127 for n in notes)):
            abort(400, "Expected 1 to 24 notes")
        db.execute("INSERT OR REPLACE INTO tunings (user_id, id, name, notes) VALUES (?,?,?,?)",
                   g.user["id"], tuning_id, name, json.dumps(notes))
        return jsonify(id=tuning_id, name=name, notes=notes)

    @app.delete("/api/tunings/<tuning_id>")
    @logged_in()
    def delete_tuning(tuning_id):
        db.execute("DELETE FROM tunings WHERE user_id = ? AND id = ?", g.user["id"], tuning_id)
        return jsonify(ok=True)

    # ── organising (admin) ──────────────────────────────────────────────────
    def do_rescan():
        if not scan_lock.acquire(blocking=False):
            abort(409, "A scan is already running")
        try:
            found = rescan(config, db)
        except LibraryUnavailable as error:
            log.error("%s", error)
            abort(503, str(error))
        finally:
            scan_lock.release()
        warm_covers_in_background()
        return found

    def scan_every(hours: float) -> None:
        """Re-reads the library on a timer, so new files appear without anyone asking."""
        def loop():
            while True:
                time.sleep(hours * 3600)
                try:
                    do_rescan()
                except (HTTPException, LibraryUnavailable, OSError) as error:
                    log.warning("Scheduled scan skipped: %s", error)

        threading.Thread(target=loop, daemon=True, name="scheduled-scan").start()

    app.extensions["fretshelf_scan_every"] = scan_every

    @app.post("/api/scan")
    @logged_in(admin=True)
    def scan():
        return jsonify(lessons=do_rescan())

    @app.get("/api/folders")
    @logged_in(admin=True)
    def folders():
        root = config.library.resolve()
        here = (root / request.args.get("path", "")).resolve()
        if not here.is_relative_to(root) or not here.is_dir():
            abort(404, "Folder not found")
        rules = {r["path"]: r["rule"] for r in db.query("SELECT * FROM folder_rules")}
        lesson_paths = {r["path"] for r in db.query("SELECT path FROM lessons")}
        children = []
        for child in sorted(here.iterdir(), key=lambda p: p.name.lower()):
            if child.is_dir() and not child.name.startswith("."):
                rel = child.relative_to(root).as_posix()
                children.append(
                    {"name": child.name, "path": rel, "rule": rules.get(rel), "is_lesson": rel in lesson_paths}
                )
        return jsonify(children)

    @app.put("/api/folders/rule")
    @logged_in(admin=True)
    def set_rule():
        data = body()
        path, rule = str(data.get("path", "")).strip("/"), data.get("rule")
        if not path or (rule is not None and rule not in RULES):
            abort(400, f"Need a path, and a rule of {', '.join(RULES)} or null")
        if rule is not None and not (config.library / path).is_dir():
            abort(404, "That is not a folder")
        log.info("%s set folder '%s' to %s", g.user["username"], path, rule or "automatic")
        if rule is None:
            db.execute("DELETE FROM folder_rules WHERE path = ?", path)
        else:
            db.execute("INSERT OR REPLACE INTO folder_rules VALUES (?,?)", path, rule)
        return jsonify(lessons=do_rescan())

    # ── web app ─────────────────────────────────────────────────────────────
    @app.get("/")
    @app.get("/<path:name>")
    def web(name="index.html"):
        if name.startswith("api/"):
            abort(404, "Not found")
        if not config.web or not config.web.is_dir():
            abort(404, "Web app not built")
        if not (config.web / name).is_file():
            name = "index.html"
        return send_from_directory(config.web.resolve(), name)

    return app
