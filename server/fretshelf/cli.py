import argparse
import getpass
import logging
import os
import sys
from pathlib import Path

from . import __version__, auth
from .config import Config
from .db import Database
from .dvd import convert_library
from .library import LibraryUnavailable, rescan
from .scanner import parse_tree_listing, scan_paths


log = logging.getLogger("fretshelf")


def setup_logging() -> None:
    """FRETSHELF_LOG_LEVEL=DEBUG also shows every cover and progress request."""
    level = os.environ.get("FRETSHELF_LOG_LEVEL", "INFO").upper()
    logging.basicConfig(format="%(asctime)s %(levelname)-7s %(message)s", datefmt="%Y-%m-%d %H:%M:%S")
    log.setLevel(level if level in ("DEBUG", "INFO", "WARNING", "ERROR") else "INFO")


def check_writable(folder: Path) -> bool:
    try:
        folder.mkdir(parents=True, exist_ok=True)
        probe = folder / ".write-test"
        probe.touch()
        probe.unlink()
        return True
    except OSError:
        user = f"{os.getuid()}:{os.getgid()}" if hasattr(os, "getuid") else "the server's user"
        log.error("Cannot write to %s. Fix it on the host with: sudo chown -R %s <the folder mounted there>",
                  folder, user)
        return False


def serve(config: Config, host: str, port: int) -> None:
    from waitress import serve as run

    from .webapp import create_app

    setup_logging()
    log.info("FretShelf %s starting. Library %s, data %s, cache %s",
             __version__, config.library, config.data, config.cache)
    check_writable(config.data)
    check_writable(config.cache)
    app = create_app(config)
    app.extensions["fretshelf_converter"].start_cleaning(
        config.cache_days, also=[app.extensions["fretshelf_scores"], app.extensions["fretshelf_streams"]])
    db = app.extensions["fretshelf_db"]
    admin = os.environ.get("FRETSHELF_ADMIN_USER")
    password = os.environ.get("FRETSHELF_ADMIN_PASSWORD")
    # Only used to bootstrap: it never overwrites an existing account.
    if admin and password and not db.one("SELECT 1 FROM users"):
        auth.set_user(db, admin, password, admin=True)
        log.info("Created admin account '%s'", admin)
    if not db.one("SELECT 1 FROM users"):
        log.warning("No accounts yet. Run: fretshelf user <name> --admin")
    if not db.one("SELECT 1 FROM lessons"):
        try:
            rescan(config, db)
        except LibraryUnavailable as error:
            log.error("%s", error)
    log.info("%d lessons. Listening on port %d",
             db.one("SELECT count(*) AS n FROM lessons")["n"], port)
    app.extensions["fretshelf_warm_covers"]()
    if config.scan_hours > 0:
        app.extensions["fretshelf_scan_every"](config.scan_hours)
    # Browsers open many connections at once for covers; the default is 100.
    run(app, host=host, port=port, threads=16, connection_limit=1000)


def main(argv=None) -> None:
    parser = argparse.ArgumentParser(prog="fretshelf")
    commands = parser.add_subparsers(dest="command", required=True)
    run = commands.add_parser("serve", help="start the web server")
    run.add_argument("--host", default="0.0.0.0")
    run.add_argument("--port", type=int, default=8085)
    user = commands.add_parser("user", help="add a user or reset a password")
    user.add_argument("name")
    user.add_argument("--admin", action="store_true")
    commands.add_parser("scan", help="re-index the library")
    preview = commands.add_parser("preview", help="show lessons found in a `tree` listing")
    preview.add_argument("listing")
    dvds = commands.add_parser("convert-dvds", help="turn DVDs into MP4 files next to them")
    dvds.add_argument("library", type=Path)
    dvds.add_argument("--run", action="store_true", help="convert (default: only list)")
    args = parser.parse_args(argv)

    if args.command == "convert-dvds":
        if not args.library.is_dir():
            sys.exit(f"Not a folder: {args.library}")
        sys.exit(1 if convert_library(args.library, args.run) else 0)

    if args.command == "preview":
        with open(args.listing, encoding="utf-8", errors="replace") as handle:
            for lesson in scan_paths(parse_tree_listing(handle.read())):
                print(f"{len(lesson.items):5}  {lesson.path}")
        return

    config = Config.from_env()
    if args.command == "serve":
        serve(config, args.host, args.port)
    elif args.command == "user":
        password = getpass.getpass("Password: ")
        if password != getpass.getpass("Again: "):
            sys.exit("Passwords do not match")
        try:
            auth.set_user(Database(config.data / "fretshelf.db"), args.name, password, args.admin)
        except ValueError as error:
            sys.exit(str(error))
        print("Saved")
    elif args.command == "scan":
        try:
            print(f"Found {rescan(config, Database(config.data / 'fretshelf.db'))} lessons")
        except LibraryUnavailable as error:
            sys.exit(str(error))


if __name__ == "__main__":
    main()
