from .config import Config
from .db import Database
from .scanner import list_files, scan_paths


class LibraryUnavailable(RuntimeError):
    pass


def rescan(config: Config, db: Database) -> int:
    files = list_files(str(config.library))
    if not files:
        # Most likely an unmounted disk: keep the previous index.
        raise LibraryUnavailable(f"No files found in {config.library}")
    rules = {r["path"]: r["rule"] for r in db.query("SELECT * FROM folder_rules")}
    lessons = scan_paths(files, rules)
    with db.connect() as conn:
        conn.execute("DELETE FROM lessons")
        for lesson in lessons:
            conn.execute(
                "INSERT OR REPLACE INTO lessons VALUES (?,?,?,?,?)",
                (lesson.id, lesson.path, lesson.title, lesson.artist, lesson.category),
            )
            conn.executemany(
                "INSERT OR REPLACE INTO items VALUES (?,?,?,?,?,?,?)",
                [
                    (item.id, lesson.id, n, item.path, item.kind, item.title, item.section)
                    for n, item in enumerate(lesson.items)
                ],
            )
    return len(lessons)
