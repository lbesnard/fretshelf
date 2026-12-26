# <img src="docs/icon.svg" width="48" height="48" alt="" align="top"> FretShelf

A self-hosted home for the guitar lessons you own: videos, audio, PDF tabs.
Web app and Android app, with offline downloads.

- Video and PDF side by side, top and bottom, or one at a time, without losing
  your place in either (press `S` to flip)
- Turn PDF pages quickly while playing: tap the right side for the next page,
  the left side for the previous one (or swipe, or use the arrow keys)
- Pick a smaller picture (720p, 480p or 360p) to save data. It starts within
  seconds, because the server converts the video while you watch
- Chapters from the file, plus your own; A–B looping; slow-down
- A metronome in a side drawer: tempo, tap tempo, beats per bar, subdivisions,
  six click sounds (`N` starts and stops it)
- A tuner next to it (`T` opens it): guitar and other tunings, or your own,
  saved to your account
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

<a href="https://apps.obtainium.imranr.dev/redirect?r=obtainium://app/%7B%22id%22%3A%22com.github.lbesnard.fretshelf%22%2C%22url%22%3A%22https%3A%2F%2Fgithub.com%2Flbesnard%2Ffretshelf%22%2C%22author%22%3A%22lbesnard%22%2C%22name%22%3A%22FretShelf%22%7D"><img src="docs/badge_obtainium.png" height="48" alt="Get it on Obtainium"></a>

Tap the badge on your phone to add FretShelf to
[Obtainium](https://github.com/ImranR98/Obtainium), which installs the APK and
tells you about new releases. Or install the APK from the
[Releases page](https://github.com/lbesnard/fretshelf/releases/latest) yourself.

Then enter your server address and log in.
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

A smaller size picked in the player is converted while it plays, from wherever
you jump to, and kept in the same cache. This works in the Android app, Safari,
and Chrome or Edge 142 and later. Other browsers play the original the first
time, while the smaller copy is made for the next.

## Library changes

The library is re-read once a day (`FRETSHELF_SCAN_HOURS`, `0` turns it off), and
an admin can do it at any time with *Rescan library* in the app. Favourites and
progress follow a file as long as it keeps its path.


## Sheet music: play along

Open a PDF and tap the music-note button (top right, it fades in with the
toolbar). The server reads the notes from the page or pages you pick
([homr](https://github.com/liebharc/homr), about 20 s to a minute a page), and
you can then switch between the PDF and the music, play it with a moving
cursor, set the tempo, pick a sound (nylon or steel guitar, electric, piano),
tap a bar to start there, and download the MusicXML file.

You can leave the page or close the app while it reads: the server carries on,
also after a restart, and the app tells you when the music is ready (if it was
closed, the next time you open it).

It is a good guess, not a perfect one: always check it against the page.
homr only reads standard notation, so **guitar tab** comes from the PDF
itself: if the fret numbers are text in the PDF (as when it was exported from
notation software), they are lined up with the notes homr read. That gives a
tab staff, corrects some wrong notes (the tab is exact), and tells you how many
notes had a printed number (the others get a guessed fingering). Scanned tabs
have no such text, so they give notation only. Chord names and diagrams are not
read.

Needs the `omr` extra (`pip install '.[omr]'`, then
`homr --init` to fetch its models) plus `fluidsynth` and a General MIDI
soundfont; the Docker image has them (build with `--build-arg OMR=0` to leave
them out, a lot smaller). Set `FRETSHELF_SOUNDFONT` to use another
soundfont. Results are kept in the cache and removed like converted videos.
homr is AGPL-3.0 licensed.

## Tuner

Built on the work of [Tuner](https://codeberg.org/thetwom/Tuner), the Android
app by Michael Moessner: its pitch detection is ported here
([licence](#licence)). If you like this one, try the original, which does more.

Tap the tuning fork next to the metronome, on the main screen or in a lesson. It finds the string you play; tap a
string to stay on that one. Tunings you add are kept on the device and on the
server, so they work offline and show up on your other devices. To bring yours
over from the Tuner app, export them there
and choose *Import from the Tuner app* in the tuner's menu.

In a browser the microphone only works over https (or on `localhost`). The
Android app has no such limit.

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

The tuner's pitch detection, note finding and import (`app/lib/tuner/pitch.dart`
and `app/lib/tuner/tunings.dart`) are ported from
[Tuner](https://codeberg.org/thetwom/Tuner) 8.1.0, copyright Michael Moessner,
and stay under the
[GNU General Public License v3.0](LICENSES/GPL-3.0-or-later.txt) or later.
