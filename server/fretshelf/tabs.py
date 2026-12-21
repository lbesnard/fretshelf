"""Guitar tab for a score read by homr, from the numbers printed in the PDF.

homr cannot read tablature, but a PDF made by notation software keeps the fret
numbers as text, with their position. Lining those up with the notes homr read
gives each note its string and fret, corrects notes homr got wrong (the tab is
exact), and lets the score show a tab staff. Scans without that text give
nothing: the score is then just the notation.
"""

import re
import xml.etree.ElementTree as ET
from copy import deepcopy

# Written pitch (guitars sound an octave lower) of the open strings, 1 to 6.
OPEN = [64 + 12, 59 + 12, 55 + 12, 50 + 12, 45 + 12, 40 + 12]
STEP = {"C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11}
NAMES = ["C", "C", "D", "D", "E", "F", "F", "G", "G", "A", "A", "B"]
SHARP = {1, 3, 6, 8, 10}
MAX_FRET = 24


# ── what the PDF says ───────────────────────────────────────────────────────
def staff_groups(page) -> tuple[list[list[float]], list[list[float]]]:
    """(tab staves, notation staves) as lists of line heights, top line first."""
    import pypdfium2.raw as raw

    heights = set()
    for obj in page.get_objects(filter=[raw.FPDF_PAGEOBJ_PATH]):
        left, bottom, right, top = obj.get_bounds()
        if right - left > 60 and top - bottom < 1.5:  # a long flat line
            heights.add(round((bottom + top) / 2, 1))
    if not heights:
        return [], []
    ordered = sorted(heights, reverse=True)
    groups, current = [], [ordered[0]]
    for y in ordered[1:]:
        step = current[-2] - current[-1] if len(current) > 1 else None
        if current[-1] - y < 9 and (step is None or abs((current[-1] - y) - step) < 1.0):
            current.append(y)
        else:
            groups.append(current)
            current = [y]
    groups.append(current)
    return [g for g in groups if len(g) == 6], [g for g in groups if len(g) == 5]


def fret_numbers(page, tabs) -> list[dict]:
    """Every number on a tab staff: its tab staff, string (1 is the thinnest),
    fret and horizontal position, in PDF points."""
    text = page.get_textpage()
    digits = []
    for i in range(text.count_chars()):
        char = text.get_text_range(i, 1)
        if char.isdigit():
            box = text.get_charbox(i)
            digits.append([char, box[0], box[2], (box[1] + box[3]) / 2])
    numbers = []
    for char, left, right, y in sorted(digits, key=lambda d: (round(d[3]), d[1])):
        if numbers and abs(numbers[-1]["y"] - y) < 1 and left - numbers[-1]["right"] < 1.5:
            numbers[-1]["text"] += char
            numbers[-1]["right"] = right
        else:
            numbers.append({"text": char, "left": left, "right": right, "y": y})
    found = []
    for number in numbers:
        for index, tab in enumerate(tabs):
            if tab[-1] - 3 <= number["y"] <= tab[0] + 3:
                string = min(range(6), key=lambda i: abs(tab[i] - number["y"])) + 1
                fret = int(number["text"])
                if fret <= MAX_FRET:
                    found.append({"tab": index, "string": string, "fret": fret,
                                  "x": (number["left"] + number["right"]) / 2,
                                  "midi": OPEN[string - 1] + fret})
    return found


# ── what homr read ──────────────────────────────────────────────────────────
def _midi(note) -> int | None:
    pitch = note.find("pitch")
    if pitch is None:
        return None
    alter = pitch.find("alter")
    return (12 * (int(pitch.find("octave").text) + 1) + STEP[pitch.find("step").text]
            + (int(float(alter.text)) if alter is not None else 0))


def _set_pitch(note, midi: int) -> None:
    pitch = note.find("pitch")
    for child in list(pitch):
        pitch.remove(child)
    name, octave = NAMES[midi % 12], midi // 12 - 1
    ET.SubElement(pitch, "step").text = name
    if midi % 12 in SHARP:
        ET.SubElement(pitch, "alter").text = "1"
    ET.SubElement(pitch, "octave").text = str(octave)
    for old in note.findall("accidental"):
        note.remove(old)


def positions(source: str) -> list[tuple[int, int]]:
    """homr notes where on the picture each note was, as comments in the file."""
    first_part = source.split('<part id="P2"')[0]
    return [(int(x), int(y)) for x, y in re.findall(r"imgpos: (\d+), (\d+)", first_part)]


def _groups(notes, sites, staves, height, scale):
    """Notes that sound together, by line of music, in order."""
    systems: dict[int, list[dict]] = {}
    for note, (px, py) in zip(notes, sites):
        midi = _midi(note)
        if midi is None or note.find("grace") is not None:
            continue
        x, y = px / scale, height - py / scale
        system = min(range(len(staves)), key=lambda i: abs(sum(staves[i]) / 5 - y))
        group = systems.setdefault(system, [])
        if note.find("chord") is None or not group:
            group.append({"notes": [], "x": x})
        group[-1]["notes"].append({"el": note, "midi": midi})
    return systems


def _align(groups, columns) -> list[tuple[int, int]]:
    """Pairs (group, column) that go together: a sequence alignment where
    sharing pitches counts, and so does standing in the same place."""
    n, m = len(groups), len(columns)
    gap = 4.0

    def cost(i, j):
        mine = [x["midi"] for x in groups[i]["notes"]]
        theirs = [d["midi"] for d in columns[j]["digits"]]
        shared = 0
        for midi in mine:
            if midi in theirs:
                theirs.remove(midi)
                shared += 1
        return 3.0 * (max(len(mine), len(columns[j]["digits"])) - shared) \
            + 0.15 * abs(groups[i]["x"] - columns[j]["x"])

    best = [[0.0] * (m + 1) for _ in range(n + 1)]
    for i in range(1, n + 1):
        best[i][0] = i * gap
    for j in range(1, m + 1):
        best[0][j] = j * gap
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            best[i][j] = min(best[i - 1][j - 1] + cost(i - 1, j - 1),
                             best[i - 1][j] + gap, best[i][j - 1] + gap)
    pairs, i, j = [], n, m
    while i > 0 and j > 0:
        here = best[i][j]
        if abs(here - (best[i - 1][j - 1] + cost(i - 1, j - 1))) < 1e-9:
            pairs.append((i - 1, j - 1))
            i, j = i - 1, j - 1
        elif abs(here - (best[i - 1][j] + gap)) < 1e-9:
            i -= 1
        else:
            j -= 1
    return pairs[::-1]


def columns_of(digits, tab) -> list[dict]:
    """The numbers of one tab staff, those that sound together in one column."""
    mine = sorted((d for d in digits if d["tab"] == tab), key=lambda d: d["x"])
    columns: list[dict] = []
    for digit in mine:
        if columns and digit["x"] - columns[-1]["digits"][-1]["x"] < 2.0:
            columns[-1]["digits"].append(digit)
        else:
            columns.append({"digits": [digit], "x": digit["x"]})
    for column in columns:
        column["x"] = sum(d["x"] for d in column["digits"]) / len(column["digits"])
    return columns


def fingering(midi: int, near: int = 5) -> tuple[int, int] | None:
    """A playable (string, fret) for a note nobody printed a number for: the
    lowest fret, but staying around `near` when there is a choice."""
    options = [(s + 1, midi - OPEN[s]) for s in range(6) if 0 <= midi - OPEN[s] <= 15]
    if not options:
        return None
    return min(options, key=lambda o: (o[1] > 12, abs(o[1] - near) if o[1] else 0, o[1]))


def attach(root, source: str, page, scale: float) -> dict:
    """Puts string and fret on the notes of homr's first part, and returns
    counts: confirmed, corrected, guessed, no_fingering."""
    tabs, staves = staff_groups(page)
    stats = {"confirmed": 0, "corrected": 0, "guessed": 0, "none": 0}
    if not tabs or not staves:
        return stats
    digits = fret_numbers(page, tabs)
    if not digits:
        return stats
    height = page.get_size()[1]
    part = root.find("part")
    notes = [n for m in part.findall("measure") for n in m.findall("note")]
    sites = positions(source)
    if len(notes) != len(sites):
        return stats
    systems = _groups(notes, sites, staves, height, scale)
    for system, groups in systems.items():
        # the tab staff just under this line of music
        top = staves[system][-1]
        below = [k for k, t in enumerate(tabs) if t[0] < top + 2]
        if not below:
            continue
        columns = columns_of(digits, max(below, key=lambda k: tabs[k][0]))
        for gi, ci in _align(groups, columns):
            left = list(columns[ci]["digits"])
            unmatched = []
            for item in groups[gi]["notes"]:
                hit = next((d for d in left if d["midi"] == item["midi"]), None)
                if hit:
                    left.remove(hit)
                    _write(item["el"], hit)
                    stats["confirmed"] += 1
                else:
                    unmatched.append(item)
            # Same number left on both sides: homr misread the pitch, the tab is right.
            if unmatched and len(unmatched) == len(left):
                for item, hit in zip(sorted(unmatched, key=lambda i: i["midi"]),
                                     sorted(left, key=lambda d: d["midi"])):
                    _set_pitch(item["el"], hit["midi"])
                    _write(item["el"], hit)
                    stats["corrected"] += 1
                unmatched = []
            for item in unmatched:
                item["guess"] = True
    for groups in systems.values():
        for group in groups:
            for item in group["notes"]:
                if item["el"].find("notations/technical/fret") is None:
                    found = fingering(item["midi"])
                    if found:
                        _write(item["el"], {"string": found[0], "fret": found[1]})
                        stats["guessed"] += 1
                    else:
                        stats["none"] += 1
    return stats


def _write(note, digit) -> None:
    notations = note.find("notations")
    if notations is None:
        notations = ET.SubElement(note, "notations")
    technical = notations.find("technical")
    if technical is None:
        technical = ET.SubElement(notations, "technical")
    for old in technical.findall("string") + technical.findall("fret"):
        technical.remove(old)
    ET.SubElement(technical, "string").text = str(digit["string"])
    ET.SubElement(technical, "fret").text = str(digit["fret"])


# ── showing it ──────────────────────────────────────────────────────────────
def add_tab_staff(root) -> bool:
    """Gives the first part a second staff, TAB, that repeats its notes with
    their strings and frets. Skipped if a measure has more than one voice."""
    part = root.find("part")
    measures = part.findall("measure")
    for measure in measures:
        if len({n.findtext("voice", "1") for n in measure.findall("note")}) > 1:
            return False
        if any(n.find("pitch") is not None and n.find("notations/technical/fret") is None
               and n.find("grace") is None for n in measure.findall("note")):
            return False
    for index, measure in enumerate(measures):
        notes = measure.findall("note")
        length = sum(int(n.findtext("duration", "0")) for n in notes
                     if n.find("chord") is None and n.find("grace") is None)
        attributes = measure.find("attributes")
        if index == 0:
            if attributes is None:
                attributes = ET.Element("attributes")
                measure.insert(0, attributes)
            ET.SubElement(attributes, "staves").text = "2"
            for clef in attributes.findall("clef"):
                clef.set("number", "1")
            tab = ET.SubElement(attributes, "clef", number="2")
            ET.SubElement(tab, "sign").text = "TAB"
            ET.SubElement(tab, "line").text = "5"
        extra = [ET.Element("backup")]
        ET.SubElement(extra[0], "duration").text = str(length)
        for note in notes:
            if note.find("grace") is not None:
                continue
            copy = deepcopy(note)
            for tag in ("beam", "tie", "accidental", "stem"):
                for old in copy.findall(tag):
                    copy.remove(old)
            for old in copy.findall("notations/slur") + copy.findall("notations/tied"):
                copy.find("notations").remove(old)
            staff = copy.find("staff")
            if staff is None:
                staff = ET.SubElement(copy, "staff")
            staff.text = "2"
            voice = copy.find("voice")
            if voice is not None:
                voice.text = "5"
            extra.append(copy)
        # Before a closing barline, which has to come last.
        at = next((i for i, e in enumerate(measure) if e.tag == "barline"), len(measure))
        for offset, element in enumerate(extra):
            measure.insert(at + offset, element)
    return True


def drop_tab_staff(root) -> None:
    """The score without its tab staff, for making sound: the tab repeats the
    notes, and would play them twice."""
    part = root.find("part")
    for measure in part.findall("measure"):
        for element in list(measure):
            if element.tag == "backup" or (element.tag == "note"
                                           and element.findtext("staff") == "2"):
                measure.remove(element)
        attributes = measure.find("attributes")
        if attributes is not None:
            for old in attributes.findall("staves"):
                attributes.remove(old)
            for clef in attributes.findall("clef"):
                if clef.get("number") == "2":
                    attributes.remove(clef)


def merge_pages(roots):
    """One score from several pages' scores, one after the other."""
    first = roots[0]
    part = first.find("part")
    count = len(part.findall("measure"))
    for root in roots[1:]:
        for measure in root.find("part").findall("measure"):
            count += 1
            measure.set("number", str(count))
            if measure is root.find("part").find("measure"):
                printing = measure.find("print")
                if printing is None:
                    printing = ET.Element("print")
                    measure.insert(0, printing)
                printing.set("new-system", "yes")
            part.append(measure)
    return first
