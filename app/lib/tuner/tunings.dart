// Ported to Dart from Tuner 8.1.0 (https://codeberg.org/thetwom/Tuner),
// Copyright 2020-2025 Michael Moessner. Changed for FretShelf in 2026:
// rewritten in Dart for twelve equal notes, with more guitar tunings.
//
// This file is free software: you can redistribute it and/or modify it under
// the terms of the GNU General Public License as published by the Free
// Software Foundation, either version 3 of the License, or (at your option)
// any later version. It comes WITHOUT ANY WARRANTY; without even the implied
// warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See
// <https://www.gnu.org/licenses/> for the full text.

import 'dart:convert';
import 'dart:math';

/// Notes are MIDI numbers: 69 is the A above middle C, 1 is a half step.
const _sharps = ['C', 'C♯', 'D', 'D♯', 'E', 'F', 'F♯', 'G', 'G♯', 'A', 'A♯', 'B'];
const _flats = ['C', 'D♭', 'D', 'E♭', 'E', 'F', 'G♭', 'G', 'A♭', 'A', 'B♭', 'B'];

const lowestNote = 12; // C0
const highestNote = 108; // C8

String noteName(int note, {bool flats = false}) =>
    (flats ? _flats : _sharps)[note % 12];

int noteOctave(int note) => note ~/ 12 - 1;

String noteWithOctave(int note, {bool flats = false}) =>
    '${noteName(note, flats: flats)}${noteOctave(note)}';

double noteFrequency(num note, double a4) =>
    a4 * pow(2, (note - 69) / 12).toDouble();

/// The note as a number with a fraction, 69.5 being 50 cents above A4.
double exactNote(double frequency, double a4) =>
    69 + 12 * log(frequency / a4) / ln2;

/// The strings to tune, lowest first. No strings means every note will do.
class Tuning {
  const Tuning({required this.id, required this.name, required this.notes});

  final String id;
  final String name;
  final List<int> notes;

  bool get chromatic => notes.isEmpty;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'notes': notes};

  factory Tuning.fromJson(Map<String, dynamic> json) => Tuning(
        id: json['id'] as String,
        name: json['name'] as String,
        notes: (json['notes'] as List).cast<int>(),
      );

  /// A new one of your own, with an id no other device will come up with.
  factory Tuning.own(String name, List<int> notes) {
    final random = Random.secure();
    final id = [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
    return Tuning(id: id, name: name, notes: notes);
  }
}

const builtInTunings = [
  Tuning(id: 'guitar', name: 'Guitar', notes: [40, 45, 50, 55, 59, 64]),
  Tuning(
      id: 'guitar-half-down',
      name: 'Guitar, half step down',
      notes: [39, 44, 49, 54, 58, 63]),
  Tuning(id: 'drop-d', name: 'Guitar, drop D', notes: [38, 45, 50, 55, 59, 64]),
  Tuning(id: 'dadgad', name: 'Guitar, DADGAD', notes: [38, 45, 50, 55, 57, 62]),
  Tuning(id: 'open-g', name: 'Guitar, open G', notes: [38, 43, 50, 55, 59, 62]),
  Tuning(id: 'open-d', name: 'Guitar, open D', notes: [38, 45, 50, 54, 57, 62]),
  Tuning(id: 'chromatic', name: 'Any note', notes: []),
  Tuning(id: 'bass', name: '4-string bass', notes: [28, 33, 38, 43]),
  Tuning(id: 'bass-5', name: '5-string bass', notes: [23, 28, 33, 38, 43]),
  Tuning(id: 'ukulele', name: 'Ukulele', notes: [67, 60, 64, 69]),
  Tuning(id: 'violin', name: 'Violin', notes: [55, 62, 69, 76]),
  Tuning(id: 'viola', name: 'Viola', notes: [48, 55, 62, 69]),
  Tuning(id: 'cello', name: 'Cello', notes: [36, 43, 50, 57]),
  Tuning(id: 'double-bass', name: 'Double bass', notes: [28, 33, 38, 43]),
];

/// The note you are most likely tuning to. It holds on to [previous] until
/// you are clearly nearer another one, so the display does not flicker.
int targetNote(double frequency, Tuning tuning, double a4, [int? previous]) {
  final exact = exactNote(frequency, a4);
  if (tuning.chromatic) {
    if (previous != null && (exact - previous).abs() <= 0.6) return previous;
    return exact.round();
  }
  final notes = tuning.notes.toSet().toList()..sort();
  final at = previous == null ? -1 : notes.indexOf(previous);
  if (at >= 0) {
    final low = at == 0
        ? double.negativeInfinity
        : previous! - 0.6 * (previous - notes[at - 1]);
    final high = at == notes.length - 1
        ? double.infinity
        : previous! + 0.6 * (notes[at + 1] - previous);
    if (exact >= low && exact <= high) return previous!;
  }
  return notes
      .reduce((a, b) => (exact - a).abs() <= (exact - b).abs() ? a : b);
}

/// Reads the file the Tuner app makes when you export your instruments.
/// Ones with notes between the twelve usual ones are counted as skipped.
({List<Tuning> tunings, int skipped}) readTunerExport(String text) {
  final tunings = <Tuning>[];
  var skipped = 0;
  String? name;
  for (final line in const LineSplitter().convert(text)) {
    if (line.startsWith('Instrument')) {
      name = null;
    } else if (line.startsWith('Name=')) {
      name = line.substring(5).trim();
    } else if (line.startsWith('Strings=')) {
      final notes = _readNotes(line.substring(8).trim());
      if (notes == null || notes.isEmpty || notes.length > maxStrings) {
        skipped++;
      } else {
        tunings.add(Tuning.own(
            name == null || name.isEmpty ? 'My tuning' : name, notes));
      }
    }
  }
  return (tunings: tunings, skipped: skipped);
}

const maxStrings = 24;

const _bases = {'C': 0, 'D': 2, 'E': 4, 'F': 5, 'G': 7, 'A': 9, 'B': 11};
const _modifiers = {
  'FlatFlatFlat': -3,
  'FlatFlat': -2,
  'Flat': -1,
  'None': 0,
  'Sharp': 1,
  'SharpSharp': 2,
  'SharpSharpSharp': 3,
};

List<int>? _readNotes(String list) {
  if (!list.startsWith('[') || !list.endsWith(']')) return null;
  final inside = list.substring(1, list.length - 1).trim();
  if (inside.isEmpty) return const [];
  final notes = <int>[];
  for (final part in inside.split(';')) {
    final fields = {
      for (final m in RegExp(r'(\w+)=([\w-]+)').allMatches(part)) m[1]!: m[2]!,
    };
    var kind = '';
    // Some scales only name the other spelling of a note.
    if (fields['base'] == 'None') kind = 'enharmonic';
    String? field(String name) => fields[
        kind.isEmpty ? name : kind + name[0].toUpperCase() + name.substring(1)];
    final base = _bases[field('base')];
    final modifier = _modifiers[field('modifier')];
    final octave = int.tryParse(fields['octave'] ?? '');
    final offset = int.tryParse(field('octaveOffset') ?? '0');
    if (base == null || modifier == null || octave == null || offset == null) {
      return null;
    }
    final note = 12 * (octave + offset + 1) + base + modifier;
    if (note < lowestNote || note > highestNote) return null;
    notes.add(note);
  }
  return notes;
}
