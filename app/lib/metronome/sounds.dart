import 'dart:math';
import 'dart:typed_data';

/// How loud and high a click is: the first beat of the bar, the other beats,
/// or a subdivision between beats.
enum Tick { strong, beat, sub }

enum ClickSound {
  click('Click'),
  wood('Wood block'),
  beep('Beep'),
  hiHat('Hi-hat'),
  cowbell('Cowbell'),
  stick('Stick');

  const ClickSound(this.label);
  final String label;
}

const sampleRate = 44100;

/// One click, mono, between -1 and 1. Made from sums of sine waves and noise,
/// so there are no sound files to ship.
Float32List clickSamples(ClickSound sound, Tick tick, [int rate = sampleRate]) {
  final pick = switch (tick) {
    Tick.strong => 0,
    Tick.beat => 1,
    Tick.sub => 2,
  };
  final loudness = const [1.0, 0.8, 0.45][pick];
  final noise = _Noise();

  /// [length] and [decay] are in seconds.
  Float32List build(double length, double Function(double t) wave,
      {double decay = 0.01}) {
    final n = (length * rate).round();
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      final t = i / rate;
      // A 1 ms fade-in avoids a pop at the start.
      final attack = min(1.0, t / 0.001);
      out[i] = (wave(t) * exp(-t / decay) * attack * loudness * 0.9)
          .clamp(-1.0, 1.0);
    }
    return out;
  }

  double sine(double f, double t) => sin(2 * pi * f * t);

  switch (sound) {
    case ClickSound.click:
      final f = const [1800.0, 1200.0, 900.0][pick];
      return build(0.03, (t) => sine(f, t), decay: 0.006);
    case ClickSound.wood:
      final f = const [1000.0, 800.0, 650.0][pick];
      return build(0.08, (t) => sine(f, t) + 0.4 * sine(f * 2.4, t),
          decay: 0.012);
    case ClickSound.beep:
      final f = const [1320.0, 880.0, 660.0][pick];
      return build(0.07, (t) => sine(f, t), decay: 0.05);
    case ClickSound.hiHat:
      var previous = 0.0;
      return build(const [0.09, 0.05, 0.03][pick], (t) {
        final x = noise.next();
        final high = x - previous; // crude high-pass
        previous = x;
        return high * 0.7;
      }, decay: const [0.03, 0.015, 0.008][pick]);
    case ClickSound.cowbell:
      final shift = const [1.2, 1.0, 0.9][pick];
      return build(0.2, (t) {
        final both = sine(560 * shift, t) + sine(845 * shift, t);
        return (both * 1.4).clamp(-1.0, 1.0) * 0.8; // clipped, so it is harsh
      }, decay: 0.08);
    case ClickSound.stick:
      return build(
          0.04,
          (t) =>
              noise.next() * (t < 0.003 ? 1 : 0.1) +
              sine(const [2600.0, 2300.0, 2000.0][pick], t),
          decay: 0.004);
  }
}

/// The same noise every time, which keeps the sound and the tests steady.
class _Noise {
  int _state = 12345;
  double next() {
    _state = (_state * 1103515245 + 12345) & 0x7fffffff;
    return _state / 0x3fffffff - 1;
  }
}
