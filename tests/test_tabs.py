import xml.etree.ElementTree as ET

from fretshelf import tabs

HEIGHT = 792.0


class Obj:
    def __init__(self, left, bottom, right, top):
        self.box = (left, bottom, right, top)

    def get_bounds(self):
        return self.box


class Text:
    def __init__(self, chars):
        self.chars = chars  # (char, x)

    def count_chars(self):
        return len(self.chars)

    def get_text_range(self, i, n=1):
        return self.chars[i][0]

    def get_charbox(self, i):
        x, y = self.chars[i][1], self.chars[i][2]
        return (x, y - 2, x + 4, y + 2)


class Page:
    """A page with one line of music: five lines at 700 down, six tab lines at 600 down."""

    def __init__(self, digits):
        self.digits = digits  # (text, x, string)

    def get_size(self):
        return (612.0, HEIGHT)

    def get_objects(self, filter=None):
        staff = [Obj(50, 700 - 5 * i, 500, 700 - 5 * i) for i in range(5)]
        tab = [Obj(50, 600 - 7.4 * i, 500, 600 - 7.4 * i) for i in range(6)]
        return staff + tab

    def get_textpage(self):
        chars = []
        for text, x, string in self.digits:
            for k, c in enumerate(text):
                chars.append((c, x + 4 * k, 600 - 7.4 * (string - 1)))
        return Text(chars)


def homr_xml(pitches):
    """Notes in a row, each with where homr saw it (a picture the size of the page)."""
    notes = ""
    for k, (step, octave, alter) in enumerate(pitches):
        x, y = 100 + 40 * k, HEIGHT - 700
        notes += (f"<note><pitch><step>{step}</step>"
                  + (f"<alter>{alter}</alter>" if alter else "")
                  + f"<octave>{octave}</octave></pitch><duration>2</duration><voice>1</voice>"
                    f"<type>eighth</type><staff>1</staff><!-- imgpos: {x}, {y} --></note>")
    return ('<score-partwise><part-list><score-part id="P1"/></part-list><part id="P1">'
            '<measure number="1"><attributes><divisions>2</divisions>'
            '<clef number="1"><sign>G</sign><line>2</line></clef></attributes>'
            + notes + "</measure></part></score-partwise>")


def frets(root):
    return [(n.findtext("pitch/step"), n.findtext("notations/technical/string"),
             n.findtext("notations/technical/fret")) for n in root.iter("note")
            if n.findtext("staff") != "2"]


def test_the_tab_numbers_confirm_correct_and_fill_in_the_notes():
    # C#5 = string 3 fret 6. D5 = 3/7. homr read the third as F5 but the tab says
    # 3/8 (D#5). The fourth (A4) has no number printed: it gets a fingering.
    text = homr_xml([("C", 5, 1), ("D", 5, 0), ("F", 5, 0), ("A", 4, 0)])
    root = ET.fromstring(text)
    page = Page([("6", 100, 3), ("7", 140, 3), ("8", 180, 3)])
    stats = tabs.attach(root, text, page, scale=1.0)
    assert stats == {"confirmed": 2, "corrected": 1, "guessed": 1, "none": 0}
    notes = list(root.iter("note"))
    assert [(n.findtext("notations/technical/string"), n.findtext("notations/technical/fret"))
            for n in notes[:3]] == [("3", "6"), ("3", "7"), ("3", "8")]
    # the wrong note now says what the tab says: D#5
    assert (notes[2].findtext("pitch/step"), notes[2].findtext("pitch/alter")) == ("D", "1")
    assert tabs.OPEN[int(notes[3].findtext("notations/technical/string")) - 1] \
        + int(notes[3].findtext("notations/technical/fret")) == 69


def test_a_page_without_tab_numbers_is_left_alone():
    text = homr_xml([("C", 5, 0)])
    root = ET.fromstring(text)
    assert tabs.attach(root, text, Page([]), 1.0) == \
        {"confirmed": 0, "corrected": 0, "guessed": 0, "none": 0}
    assert root.find(".//technical") is None


def test_chords_take_one_number_each():
    # two notes sounding together; the page prints an open E on strings 1 and 6,
    # but only the high one (E5) is what homr read, the other is not matched
    text = homr_xml([("E", 5, 0), ("E", 4, 0)])
    root = ET.fromstring(text)
    note = list(root.iter("note"))[1]
    ET.SubElement(note, "chord")
    note.insert(0, note.find("chord"))
    page = Page([("0", 100, 1), ("0", 100, 6)])
    page_stats = tabs.attach(root, text, page, 1.0)
    assert page_stats["confirmed"] == 1  # only the pitch that matches a printed number counts


def test_tab_staff_repeats_the_notes_and_can_be_taken_off_again():
    text = homr_xml([("C", 5, 1), ("D", 5, 0)])
    root = ET.fromstring(text)
    tabs.attach(root, text, Page([("6", 100, 3), ("7", 140, 3)]), 1.0)
    assert tabs.add_tab_staff(root)
    measure = root.find("part/measure")
    assert measure.findtext("attributes/staves") == "2"
    assert [c.findtext("sign") for c in measure.findall("attributes/clef")] == ["G", "TAB"]
    assert measure.find("backup/duration").text == "4"
    assert [n.findtext("staff") for n in measure.findall("note")] == ["1", "1", "2", "2"]
    tabs.drop_tab_staff(root)
    assert [n.findtext("staff") for n in measure.findall("note")] == ["1", "1"]
    assert measure.find("backup") is None and measure.find("attributes/staves") is None


def test_pages_are_joined_into_one_score():
    pages = [ET.fromstring(homr_xml([("C", 5, 0)])) for _ in range(3)]
    merged = tabs.merge_pages(pages)
    measures = merged.findall("part/measure")
    assert [m.get("number") for m in measures] == ["1", "2", "3"]
    assert measures[1].find("print").get("new-system") == "yes"


def test_a_fingering_stays_low_on_the_neck():
    assert tabs.fingering(40 + 12) == (6, 0)  # low E, open
    assert tabs.fingering(76 + 12 + 3)[1] <= 15  # always playable
    assert tabs.fingering(10) is None
