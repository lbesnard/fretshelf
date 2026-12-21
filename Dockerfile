# ── Stage 1: build the Flutter web app ───────────────────────────────────────
FROM ghcr.io/cirruslabs/flutter:3.44.0 AS web
WORKDIR /src
COPY app/pubspec.yaml app/pubspec.lock* ./
RUN flutter pub get
COPY app/ ./
RUN flutter build web --release --no-web-resources-cdn

# ── Stage 2: current SQLite ──────────────────────────────────────────────────
# Debian's SQLite predates the fix for the WAL-reset corruption bug (3.51.3).
# https://www.sqlite.org/wal.html
FROM python:3.12-slim-trixie AS sqlite
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev
WORKDIR /build
RUN python - <<'PY'
import hashlib, io, urllib.request, zipfile
url = "https://www.sqlite.org/2026/sqlite-amalgamation-3550000.zip"
data = urllib.request.urlopen(url).read()
assert hashlib.sha3_256(data).hexdigest() == "d1ae05ff834bde94ce8d795034d3727ea12fae09711b96703539ba580b824214"
zipfile.ZipFile(io.BytesIO(data)).extractall()
PY
RUN gcc -O2 -fPIC -shared -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE \
  sqlite-amalgamation-*/sqlite3.c -o libsqlite3.so.0 -lpthread -ldl -lm

# ── Stage 3: the server ──────────────────────────────────────────────────────
FROM python:3.12-slim-trixie
# fluidsynth and the soundfont are for playing back sheet music (see OMR below).
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg \
    fluidsynth fluid-soundfont-gm libcairo2 \
  && rm -rf /var/lib/apt/lists/*

COPY --from=sqlite /build/libsqlite3.so.0 /usr/local/lib/
RUN ldconfig && python -c "import sqlite3; assert sqlite3.sqlite_version_info >= (3, 51, 3), sqlite3.sqlite_version"

WORKDIR /app
COPY pyproject.toml README.md ./
COPY server/ ./server/
# Reading sheet music from pictures (homr) adds several hundred MB. Build without it
# with:  docker build --build-arg OMR=0 .
ARG OMR=1
RUN if [ "$OMR" = "1" ]; then pip install --no-cache-dir ".[omr]" && homr --init; \
    else pip install --no-cache-dir .; fi

COPY --from=web /src/build/web/ /app/web/

RUN mkdir -p /data /cache /library && chown 1000:1000 /data /cache
USER 1000:1000

ENV FRETSHELF_LIBRARY=/library \
    FRETSHELF_DATA=/data \
    FRETSHELF_CACHE=/cache \
    FRETSHELF_WEB=/app/web \
    PYTHONUNBUFFERED=1

EXPOSE 8085
HEALTHCHECK CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8085/api/health')"
ENTRYPOINT ["fretshelf"]
CMD ["serve"]
