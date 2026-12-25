"""SQLite storage.

Upgrades must never lose accounts or favourites: only ever *append* to
MIGRATIONS, never edit an entry that has been released.
"""

import sqlite3
from contextlib import contextmanager
from pathlib import Path

MIGRATIONS = [
    """
    CREATE TABLE users (
        id INTEGER PRIMARY KEY,
        username TEXT UNIQUE NOT NULL COLLATE NOCASE,
        password TEXT NOT NULL,
        is_admin INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE sessions (
        token_hash TEXT PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        remember INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
    );
    CREATE TABLE lessons (
        id TEXT PRIMARY KEY,
        path TEXT NOT NULL,
        title TEXT NOT NULL,
        artist TEXT NOT NULL,
        category TEXT NOT NULL
    );
    CREATE TABLE items (
        id TEXT NOT NULL,
        lesson_id TEXT NOT NULL REFERENCES lessons(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        path TEXT NOT NULL,
        kind TEXT NOT NULL,
        title TEXT NOT NULL,
        section TEXT NOT NULL,
        PRIMARY KEY (lesson_id, id)
    );
    CREATE INDEX items_id ON items(id);
    -- No foreign keys to lessons/items below: a rescan, or a temporarily
    -- unmounted disk, must not wipe what the user saved.
    CREATE TABLE favourites (
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        lesson_id TEXT NOT NULL,
        PRIMARY KEY (user_id, lesson_id)
    );
    CREATE TABLE progress (
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        item_id TEXT NOT NULL,
        lesson_id TEXT NOT NULL,
        position REAL NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (user_id, item_id)
    );
    CREATE TABLE bookmarks (
        id INTEGER PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        item_id TEXT NOT NULL,
        start REAL NOT NULL,
        title TEXT NOT NULL
    );
    CREATE TABLE folder_rules (
        path TEXT PRIMARY KEY,
        rule TEXT NOT NULL
    );
    """,
    # Which PDF (and page) goes with a video. Shared by all users.
    """
    CREATE TABLE links (
        lesson_id TEXT NOT NULL,
        media_id TEXT NOT NULL,
        document_id TEXT NOT NULL,
        page INTEGER NOT NULL,
        PRIMARY KEY (lesson_id, media_id)
    );
    """,
    # A user's own tunings for the tuner. The device makes the id, so one made
    # offline can be sent twice without appearing twice.
    """
    CREATE TABLE tunings (
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        id TEXT NOT NULL,
        name TEXT NOT NULL,
        notes TEXT NOT NULL,
        PRIMARY KEY (user_id, id)
    );
    """,
    # When a user last opened a lesson. Progress can't tell: it is only saved
    # once a page turns or a video plays, and late when the device was offline.
    """
    CREATE TABLE opened (
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        lesson_id TEXT NOT NULL,
        opened_at INTEGER NOT NULL,
        PRIMARY KEY (user_id, lesson_id)
    );
    """,
]


def wal_is_safe(version: tuple = sqlite3.sqlite_version_info) -> bool:
    """False for SQLite builds with the WAL-reset corruption bug.

    Fixed in 3.51.3, and backported to 3.50.7 and 3.44.6.
    https://www.sqlite.org/wal.html
    """
    return (
        version >= (3, 51, 3)
        or (3, 50, 7) <= version < (3, 51, 0)
        or (3, 44, 6) <= version < (3, 45, 0)
    )


class Database:
    def __init__(self, path: Path):
        path.parent.mkdir(parents=True, exist_ok=True)
        self.path = path
        self._migrate()

    @contextmanager
    def connect(self):
        conn = sqlite3.connect(self.path, timeout=30)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA foreign_keys = ON")
        try:
            with conn:
                yield conn
        finally:
            conn.close()

    def _migrate(self):
        with self.connect() as conn:
            # Old SQLite: the slower rollback journal is not affected by the bug.
            conn.execute(f"PRAGMA journal_mode = {'WAL' if wal_is_safe() else 'DELETE'}")
            done = conn.execute("PRAGMA user_version").fetchone()[0]
            for number, script in enumerate(MIGRATIONS[done:], start=done + 1):
                conn.executescript(f"BEGIN;{script};PRAGMA user_version = {number};COMMIT;")

    def query(self, sql, *args) -> list[dict]:
        with self.connect() as conn:
            return [dict(r) for r in conn.execute(sql, args)]

    def one(self, sql, *args) -> dict | None:
        rows = self.query(sql, *args)
        return rows[0] if rows else None

    def execute(self, sql, *args) -> int:
        with self.connect() as conn:
            return conn.execute(sql, args).lastrowid
