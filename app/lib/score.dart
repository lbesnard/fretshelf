import 'dart:math';

/// A tune read from pages of a PDF: pages `from` to `to`.
class ScoreEntry {
  ScoreEntry(this.from, this.to, this.state,
      [this.error, this.tab = false, this.tabFound = 0, this.tabNotes = 0]);

  factory ScoreEntry.fromJson(Map<String, dynamic> json) => ScoreEntry(
      json['from'] as int,
      json['to'] as int,
      json['state'] as String,
      json['error'] as String?,
      json['tab'] as bool? ?? false,
      json['tab_found'] as int? ?? 0,
      json['tab_notes'] as int? ?? 0);

  final int from, to;

  /// ready, queued, running or failed.
  final String state;
  final String? error;

  /// The PDF's guitar tab was found and lined up with the notes: [tabFound] of
  /// [tabNotes] notes have a number printed in the PDF; the rest are guessed.
  final bool tab;
  final int tabFound, tabNotes;

  bool get ready => state == 'ready';
  bool get busy => state == 'queued' || state == 'running';
  String get pages => from == to ? 'page $from' : 'pages $from–$to';
}

/// What the server knows about reading this file's music.
class ScoreInfo {
  ScoreInfo(this.available, this.pages, this.entries);

  factory ScoreInfo.fromJson(Map<String, dynamic> json) =>
      ScoreInfo(json['available'] as bool, json['pages'] as int? ?? 1, [
        for (final e in json['scores'] as List)
          ScoreEntry.fromJson(e as Map<String, dynamic>)
      ]);

  final bool available;
  final int pages;
  final List<ScoreEntry> entries;
}

/// Where the cursor is at a moment: [x] on [system] (a line of music) of [page].
class Cue {
  Cue(this.ms, this.page, this.system, this.x);

  factory Cue.fromJson(Map<String, dynamic> json) => Cue(
      (json['ms'] as num).toDouble(),
      json['page'] as int,
      json['system'] as int,
      (json['x'] as num).toDouble());

  final double ms;
  final int page, system;
  final double x;
}

class ScoreSystem {
  ScoreSystem(this.y0, this.y1);
  final double y0, y1;
}

class ScorePage {
  ScorePage(this.width, this.height, this.systems);

  factory ScorePage.fromJson(Map<String, dynamic> json) => ScorePage(
          (json['width'] as num).toDouble(),
          (json['height'] as num).toDouble(), [
        for (final s in json['systems'] as List)
          ScoreSystem(
              ((s as Map)['y0'] as num).toDouble(), (s['y1'] as num).toDouble())
      ]);

  final double width, height;
  final List<ScoreSystem> systems;
}

/// The drawn music, and when each note is played.
class ScoreLayout {
  ScoreLayout(this.pages, this.cues, this.duration, this.bpm);

  factory ScoreLayout.fromJson(Map<String, dynamic> json) => ScoreLayout([
        for (final p in json['pages'] as List)
          ScorePage.fromJson(p as Map<String, dynamic>)
      ], [
        for (final c in json['cues'] as List)
          Cue.fromJson(c as Map<String, dynamic>)
      ], (json['duration'] as num).toDouble(), (json['bpm'] as num).toDouble());

  final List<ScorePage> pages;
  final List<Cue> cues; // by time
  final double duration; // ms, at [bpm]
  final double bpm;

  /// The cue that is sounding at [ms], or null before the first note.
  Cue? cueAt(double ms) {
    var low = 0, high = cues.length - 1;
    Cue? found;
    while (low <= high) {
      final mid = (low + high) ~/ 2;
      if (cues[mid].ms <= ms) {
        found = cues[mid];
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return found;
  }

  /// The cue nearest to a tap at ([x], [y]) on [page], in the drawing's units.
  Cue? cueNear(int page, double x, double y) {
    if (cues.isEmpty) return null;
    final systems = pages[page].systems;
    // The line of music the tap is closest to.
    var system = 0;
    var best = double.infinity;
    for (var i = 0; i < systems.length; i++) {
      final s = systems[i];
      final away = y < s.y0 ? s.y0 - y : (y > s.y1 ? y - s.y1 : 0.0);
      if (away < best) {
        best = away;
        system = i;
      }
    }
    Cue? chosen;
    var distance = double.infinity;
    for (final c in cues) {
      if (c.page != page || c.system != system) continue;
      final d = (c.x - x).abs();
      if (d < distance) {
        distance = d;
        chosen = c;
      }
    }
    return chosen;
  }

  /// Where [bpm] puts the music compared with the score's own tempo.
  double speed(double bpm) => max(0.1, bpm / this.bpm);
}

/// The sounds on offer, as the server names them.
const scoreInstruments = {
  'nylon': 'Nylon guitar',
  'steel': 'Steel guitar',
  'electric': 'Electric guitar',
  'piano': 'Piano',
};
