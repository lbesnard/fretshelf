import 'dart:math';
import 'dart:typed_data';

import 'sounds.dart';

/// Clicks between beats.
enum Subdivision {
  none('Off', 1),
  eighths('8ths', 2),
  triplets('Triplets', 3),
  sixteenths('16ths', 4);

  const Subdivision(this.label, this.perBeat);
  final String label;
  final int perBeat;
}

const minBpm = 20;
const maxBpm = 300;

class MetronomeSettings {
  const MetronomeSettings({
    this.bpm = 100,
    this.beats = 4,
    this.subdivision = Subdivision.none,
    this.sound = ClickSound.click,
    this.volume = 0.8,
    this.accent = true,
  });

  final int bpm;

  /// Beats in a bar, such as 4 for 4/4 and 3 for waltz time.
  final int beats;
  final Subdivision subdivision;
  final ClickSound sound;
  final double volume;

  /// Whether the first beat of each bar sounds different.
  final bool accent;

  MetronomeSettings copyWith({
    int? bpm,
    int? beats,
    Subdivision? subdivision,
    ClickSound? sound,
    double? volume,
    bool? accent,
  }) =>
      MetronomeSettings(
        bpm: (bpm ?? this.bpm).clamp(minBpm, maxBpm),
        beats: (beats ?? this.beats).clamp(1, 12),
        subdivision: subdivision ?? this.subdivision,
        sound: sound ?? this.sound,
        volume: (volume ?? this.volume).clamp(0.0, 1.0),
        accent: accent ?? this.accent,
      );

  List<String> save() => [
        '$bpm',
        '$beats',
        '${subdivision.index}',
        '${sound.index}',
        '$volume',
        '$accent',
      ];

  factory MetronomeSettings.load(List<String>? saved) {
    if (saved == null || saved.length != 6) return const MetronomeSettings();
    T pick<T>(List<T> values, String text, T fallback) {
      final i = int.tryParse(text);
      return i != null && i >= 0 && i < values.length ? values[i] : fallback;
    }

    const base = MetronomeSettings();
    return base.copyWith(
      bpm: int.tryParse(saved[0]),
      beats: int.tryParse(saved[1]),
      subdivision: pick(Subdivision.values, saved[2], base.subdivision),
      sound: pick(ClickSound.values, saved[3], base.sound),
      volume: double.tryParse(saved[4]),
      accent: saved[5] == 'true',
    );
  }

  /// Seconds in one beat.
  double get beatSeconds => 60 / bpm;

  /// Seconds in one bar.
  double get barSeconds => beatSeconds * beats;

  int get ticksPerBar => beats * subdivision.perBeat;

  /// One bar of audio, ready to be played over and over. Every click is placed
  /// by its sample position, so the beat is exact however the player loops.
  Float32List bar([int rate = sampleRate]) {
    final length = (barSeconds * rate).round();
    final out = Float32List(length);
    final sounds = {
      for (final tick in Tick.values) tick: clickSamples(sound, tick, rate),
    };
    final per = subdivision.perBeat;
    final spacing = beatSeconds * rate / per;
    for (var i = 0; i < ticksPerBar; i++) {
      final tick = i == 0 && accent
          ? Tick.strong
          : i % per == 0
              ? Tick.beat
              : Tick.sub;
      final start = (i * spacing).round();
      final click = sounds[tick]!;
      for (var n = 0; n < click.length && start + n < length; n++) {
        out[start + n] += click[n];
      }
    }
    for (var n = 0; n < length; n++) {
      out[n] = out[n].clamp(-1.0, 1.0);
    }
    return out;
  }
}

/// 16-bit mono WAV file bytes, for players that want a file.
Uint8List wavBytes(Float32List samples, [int rate = sampleRate]) {
  final data = ByteData(44 + samples.length * 2);
  void text(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      data.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  data.setUint32(4, 36 + samples.length * 2, Endian.little);
  text(8, 'WAVEfmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little); // PCM
  data.setUint16(22, 1, Endian.little); // mono
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  text(36, 'data');
  data.setUint32(40, samples.length * 2, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    data.setInt16(44 + i * 2, (samples[i] * 32767).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}

/// The tempo from the times of recent taps, or null with fewer than two taps.
/// Uses the last few taps, so one wobbly tap fades out.
int? tempoFromTaps(List<DateTime> taps) {
  if (taps.length < 2) return null;
  final recent = taps.sublist(max(0, taps.length - 6));
  final span = recent.last.difference(recent.first).inMicroseconds;
  if (span <= 0) return null;
  final seconds = span / 1e6 / (recent.length - 1);
  return (60 / seconds).round().clamp(minBpm, maxBpm);
}

/// The classical name for a tempo.
String tempoName(int bpm) {
  const names = [
    (40, 'Grave'),
    (60, 'Largo'),
    (66, 'Larghetto'),
    (76, 'Adagio'),
    (108, 'Andante'),
    (120, 'Moderato'),
    (156, 'Allegro'),
    (176, 'Vivace'),
    (200, 'Presto'),
  ];
  for (final (limit, name) in names) {
    if (bpm < limit) return name;
  }
  return 'Prestissimo';
}
