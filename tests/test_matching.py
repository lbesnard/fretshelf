from fretshelf.matching import suggest_links


def item(id, kind, title, section=""):
    return {"id": id, "kind": kind, "title": title, "section": section}


def pairs(items):
    return {(s["media_id"], s["document_id"]) for s in suggest_links(items)}


def test_same_name_or_same_number():
    items = [
        item("v1", "video", "Lesson_01"), item("v2", "video", "Blues part 2"),
        item("p1", "pdf", "lesson 1"), item("p2", "pdf", "Tab 02"),
    ]
    assert pairs(items) == {("v1", "p1"), ("v2", "p2")}


def test_same_disc_wins():
    items = [
        item("v", "video", "01", "DVD2"),
        item("a", "pdf", "01", "DVD1"), item("b", "pdf", "01", "DVD2"),
    ]
    assert pairs(items) == {("v", "b")}


def test_no_guess_when_ambiguous_or_only_one_pdf():
    assert pairs([item("v", "video", "01"), item("a", "pdf", "Tab 1"), item("b", "pdf", "Notes 1")]) == set()
    assert pairs([item("v", "video", "Song"), item("a", "pdf", "Song")]) == set()
