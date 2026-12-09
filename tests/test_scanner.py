from fretshelf.scanner import parse_tree_listing, scan_paths, split_artist


def lessons(paths, rules=None):
    return {lesson.path: lesson for lesson in scan_paths(paths, rules)}


def test_split_video_files_make_one_lesson_in_natural_order():
    found = lessons([f"SG/Duck Baker - Swing To Bop/part_{n}.mov" for n in (10, 2, 1)])
    lesson = found["SG/Duck Baker - Swing To Bop"]
    assert (lesson.artist, lesson.title, lesson.category) == ("Duck Baker", "Swing To Bop", "SG")
    assert [i.title for i in lesson.items] == ["part_1", "part_2", "part_10"]


def test_disc_folders_belong_to_the_lesson_above():
    found = lessons([
        "SG/Son House/Son House 1.pdf",
        "SG/Son House/DVD1/disc.iso",
        "SG/Son House/DVD1/SH1 - MP3/01.mp3",
        "SG/Son House/DVD2/disc.iso",
    ])
    assert list(found) == ["SG/Son House"]
    assert [i.kind for i in found["SG/Son House"].items] == ["pdf", "dvd", "audio", "dvd"]


def test_video_ts_becomes_one_item_per_title_set():
    base = "Blues/Muddy Waters/VIDEO_TS"
    found = lessons([f"{base}/{n}" for n in (
        "VIDEO_TS.IFO", "VIDEO_TS.VOB", "VTS_01_0.VOB", "VTS_01_1.VOB", "VTS_01_2.VOB", "VTS_02_1.VOB",
    )])
    items = found["Blues/Muddy Waters"].items
    assert [(i.kind, i.title) for i in items] == [("dvd", "DVD title 1"), ("dvd", "DVD title 2")]
    assert items[0].path == f"{base}/VTS_01_1.VOB"


def test_folder_of_lessons_is_a_collection():
    found = lessons(["Jazz/Play Along/Autumn Leaves/a.mp3", "Jazz/Play Along/Blue Bossa/b.mp3"])
    assert set(found) == {"Jazz/Play Along/Autumn Leaves", "Jazz/Play Along/Blue Bossa"}


def test_loose_files_pair_by_name():
    found = lessons(["Jazz/Comping.pdf", "Jazz/Comping.mp4", "Jazz/Other.pdf"])
    assert len(found["Jazz/Comping"].items) == 2
    assert len(found) == 2


def test_free_tabs_folder_gives_one_lesson_per_file():
    found = lessons(["SG/AAA -  FREE_TABS/Ernie - Basin Street.pdf", "SG/AAA -  FREE_TABS/Pat - Misbehavin.pdf"])
    assert len(found) == 2


def test_file_and_folder_with_same_name_get_distinct_ids():
    found = scan_paths(["Jazz/Comping.pdf", "Jazz/Comping/a.mp3"])
    assert len({lesson.id for lesson in found}) == 2


def test_junk_and_art_only_folders_are_skipped():
    assert scan_paths(["A/B/Thumbs.db", "A/C/cover.jpg", "A/D/Player.app/Contents/x.mp3"]) == []


def test_rules_override_the_guess():
    paths = ["Jazz/Course/Week A/a.mp4", "Jazz/Course/Week B/b.mp4"]
    assert len(lessons(paths)) == 2
    assert list(lessons(paths, {"Jazz/Course": "lesson"})) == ["Jazz/Course"]
    assert lessons(paths, {"Jazz/Course": "ignore"}) == {}


def test_split_artist_without_separator():
    assert split_artist("Fretboard_Logic") == ("", "Fretboard Logic")


def test_parse_tree_listing_handles_non_breaking_spaces():
    text = ".\n├── Jazz\n│   └── a.pdf\n└── b.mp3\n\n1 directory, 2 files\n"
    assert parse_tree_listing(text) == ["Jazz/a.pdf", "b.mp3"]


def test_dvd_is_hidden_when_a_video_copy_exists():
    paths = [
        "SG/House/DVD1/a.iso", "SG/House/DVD2/b.iso",
        "SG/House/disc 1.m4v", "SG/House/disc 2.m4v",
    ]
    assert [i.kind for i in lessons(paths)["SG/House"].items] == ["video", "video"]
    # Only one of two discs converted: keep showing the DVDs.
    assert "dvd" in {i.kind for i in lessons(paths[:3])["SG/House"].items}
