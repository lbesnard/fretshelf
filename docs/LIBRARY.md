# How FretShelf reads your folders

**You do not need to restructure your archive.** The scanner groups folders into
lessons, and you can correct it from the app (menu → *Organise folders*).
Corrections are stored in FretShelf's database; your files are never touched.

## Rules

| What it sees | What you get |
| --- | --- |
| Top-level folder (`Jazz/`) | A category |
| Folder of files (`Artist - Title/…`) | One lesson. `Artist - Title` is split into both fields |
| `DVD1`, `Disc 2`, `CD`, `Vol 1`, `… MP3`, `Audio` sub-folders | Parts of the lesson above |
| `VIDEO_TS`, `.iso` | A DVD. Hidden once the lesson has a video file for each disc |
| Folder holding only other lesson folders | A collection; each child is a lesson |
| Loose files `X.mp4` + `X.pdf` | One lesson "X" |
| Folders named *free tabs*, *songbook*, *magazines*, *to sort* | One lesson per file name |

Preview the result without the files, from the output of `tree`:

```bash
fretshelf preview music_list
```

## Covers

Each lesson in the list shows a cover: `cover.jpg` (or `folder.jpg`,
`front.jpg`) if the folder has one, otherwise the first page of its PDF.

## Matching videos with PDFs

In a lesson, each pane has a picker for its file. To remember that a PDF page
goes with a video, show both and press the link button above the PDF. Links are
shared by all users, and playing that video then opens that page.

When file names or numbers match (`Song 02.mp4` and `Tab 02.pdf`), FretShelf
suggests the link for you to confirm.

## For new additions

The layout your Stefan Grossman folders already use is the best one:

```
Category/
  Artist - Title/
    Artist - Title.pdf
    Artist - Title - 01 - Song name.mp4
    Artist - Title - 02 - Next song.mp4
```

## Formats

| Format | Playback |
| --- | --- |
| MP4 / M4V / MOV with H.264 + AAC, MP3, PDF, JPG | Instant |
| MKV with H.264 + AAC | Repackaged once (fast, no quality loss) |
| AVI, FLV, WMV, MPG, other codecs | Converted once on first play |
| DVD `VIDEO_TS`, `.iso` | Not played directly: [convert once](#dvds) |
| Guitar Pro / PowerTab / MIDI | Download and open in another app |
| `.zip`, `.rar` | Ignored: unpack them to use them |

Converted copies go to the cache volume.

## DVDs

DVDs are converted once, by you, into MP4 files saved next to the originals
(not into the cache). This needs a **writable** mount, so it is a separate
command from the server:

```bash
# list what would be converted
docker run --rm -v /path/to/library:/library ghcr.io/lbesnard/fretshelf convert-dvds /library
# convert
docker run --rm -v /path/to/library:/library ghcr.io/lbesnard/fretshelf convert-dvds /library --run
```

With a locally built image, use `fretshelf:local` as the image name
(`docker build -t fretshelf:local .`). Then choose *Rescan library* in the app.

Your original DVD files are never changed or deleted. DVDs that already have a
video copy are skipped.

## Optional tidy-ups

None are required.

1. Unpack the `.zip` / `.rar` files you want to see.
2. After checking the converted MP4s, you can archive the DVD originals elsewhere.
