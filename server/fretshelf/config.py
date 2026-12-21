import os
from dataclasses import dataclass
from pathlib import Path


@dataclass
class Config:
    library: Path  # your files; only ever read
    data: Path  # database: users, favourites, progress, folder rules
    cache: Path  # converted videos; safe to delete
    web: Path | None = None  # built Flutter web app
    cache_days: float = 30  # converted videos unused this long are deleted; 0 keeps them
    scan_hours: float = 24  # re-read the library this often; 0 turns it off

    @classmethod
    def from_env(cls) -> "Config":
        web = os.environ.get("FRETSHELF_WEB")
        return cls(
            library=Path(os.environ.get("FRETSHELF_LIBRARY", "/library")),
            data=Path(os.environ.get("FRETSHELF_DATA", "/data")),
            cache=Path(os.environ.get("FRETSHELF_CACHE", "/cache")),
            web=Path(web) if web else None,
            cache_days=float(os.environ.get("FRETSHELF_CACHE_DAYS", "30")),
            scan_hours=float(os.environ.get("FRETSHELF_SCAN_HOURS", "24")),
        )
