from PIL import Image

from fretshelf.covers import make_thumbnail, pick_cover


def item(kind, path):
    return {"kind": kind, "path": path}


def test_cover_file_wins_over_pdf():
    items = [item("pdf", "L/tab.pdf"), item("image", "L/scans/front.png"), item("image", "L/Cover.jpg")]
    assert pick_cover(items)["path"] == "L/Cover.jpg"


def test_pdf_before_other_pictures():
    items = [item("image", "L/photo.jpg"), item("pdf", "L/tab.pdf")]
    assert pick_cover(items)["path"] == "L/tab.pdf"


def test_nothing_to_show():
    assert pick_cover([item("video", "L/a.mp4")]) is None


def test_thumbnail_of_a_pdf_page(tmp_path):
    pdf = tmp_path / "tab.pdf"
    Image.new("RGB", (600, 800), "red").save(pdf)
    target = tmp_path / "cache" / "thumb.jpg"
    make_thumbnail(pdf, "pdf", target)
    with Image.open(target) as thumb:
        assert thumb.width == 240
        assert thumb.getpixel((120, 150))[0] > 200
