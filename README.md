# <img src="docs/icon.svg" width="48" height="48" alt="" align="top"> FretShelf

A self-hosted home for the guitar lessons you own: videos, audio, PDF tabs.
Web app and Android app, with offline downloads.

- Video and PDF side by side, top and bottom, or one at a time, without losing
  your place in either (press `S` to flip)
- Chapters from the file, plus your own; A–B looping; slow-down
- A metronome in a side drawer: tempo, tap tempo, beats per bar, subdivisions,
  six click sounds (`N` starts and stops it)
- Favourites, resume where you left off, per user
- Reads your folders as they are, from a **read-only** mount
  ([how](docs/LIBRARY.md))

## Run it

```bash
cp docker-compose.example.yml docker-compose.yml
# edit the library path and the admin password
mkdir -p data cache          # must be writable by user 1000
docker compose up -d --build # add `build: .` in the file until a release exists
```

Open <http://localhost:8085>.

Add more users (or reset a password):

```bash
docker compose exec fretshelf fretshelf user alice
```

## Android

Install the APK from the Releases page, enter your server address and log in.
A domain such as `guitar.example.com` uses https; an IP such as
`192.168.1.10:8085` uses plain http. The web app needs no address. Tap the download icon on a lesson to keep
it offline: all of it, or only the files and folders you pick (the PDF without
the videos, say). Tap it again later to fetch what is missing or to free space.

## Behind Traefik

Set `FRETSHELF_BEHIND_PROXY=1` and use the labels in
`docker-compose.example.yml`.

## Cache

Converted videos are kept in the cache folder so each is made only once.
Ones not used for 30 days are deleted automatically (change it with
`FRETSHELF_CACHE_DAYS`; `0` turns it off). An admin can also see its size and
empty it from the app's Settings. Either way they are made again when needed.

## Library changes

The library is re-read once a day (`FRETSHELF_SCAN_HOURS`, `0` turns it off), and
an admin can do it at any time with *Rescan library* in the app. Favourites and
progress follow a file as long as it keeps its path.

## Logs

`docker logs -f fretshelf` shows requests, scans, conversions, cover progress
and errors. Set `FRETSHELF_LOG_LEVEL=DEBUG` to also see every cover and
progress request.

## Upgrades

Accounts, logins, favourites, progress and chapters live in `./data`. Keep that
folder and they carry over to new versions.

## Develop

```bash
python -m venv .venv && . .venv/bin/activate
pip install -e '.[dev]'
pytest

FRETSHELF_LIBRARY=~/Music/guitar FRETSHELF_DATA=./data FRETSHELF_CACHE=./cache fretshelf serve

cd app && flutter test && flutter run -d chrome \
  --dart-define=FRETSHELF_SERVER=http://localhost:8085
# (start the server with FRETSHELF_CORS_ORIGIN=* for this)
```

## Releases

Run the **Release** workflow on GitHub and pick patch / minor / major. It tests,
bumps the version, publishes the Docker image to GHCR and attaches a signed APK.

Create the signing key once and keep a backup — Android only updates an app
signed with the same key:

```bash
keytool -genkey -v -keystore release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias fretshelf
base64 -w0 release.jks | gh secret set ANDROID_KEYSTORE_FILE
gh secret set KEYSTORE_PASSWORD
gh secret set KEY_PASSWORD
gh secret set KEY_ALIAS --body fretshelf
```

## Licence

FretShelf is free software under the
[GNU Affero General Public License v3.0](LICENSE) or, at your option, any
later version. If you run a modified version as a service for others, you must
offer them its source. Your lessons are yours and are never covered by it.
