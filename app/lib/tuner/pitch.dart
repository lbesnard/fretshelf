// Ported to Dart from Tuner 8.1.0 (https://codeberg.org/thetwom/Tuner),
// Copyright 2020-2025 Michael Moessner. Changed for FretShelf in 2026:
// rewritten in Dart, without memory pools or coroutines, with its own FFT.
//
// This file is free software: you can redistribute it and/or modify it under
// the terms of the GNU General Public License as published by the Free
// Software Foundation, either version 3 of the License, or (at your option)
// any later version. It comes WITHOUT ANY WARRANTY; without even the implied
// warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See
// <https://www.gnu.org/licenses/> for the full text.

import 'dart:math';
import 'dart:typed_data';

const minFrequency = 16.0;
const maxFrequency = 16000.0;

/// What was heard in one window of sound.
class PitchResult {
  const PitchResult({
    required this.frequency,
    required this.noise,
    required this.harmonicShare,
    required this.harmonicEnergy,
  });

  /// In hertz, 0 when nothing was found.
  final double frequency;

  /// 0 for a clean tone, towards 1 for noise.
  final double noise;

  /// How much of the sound belongs to the tone and its overtones, 0 to 1.
  final double harmonicShare;

  /// The tone's loudness as energy.
  final double harmonicEnergy;
}

/// Finds the pitch in windows of sound. The autocorrelation gives a first
/// guess; the overtones in the spectrum then make it exact, using how far each
/// one's phase moved since the window before.
class PitchDetector {
  PitchDetector({this.size = 4096, this.sampleRate = 44100})
      : _fft = _Fft(2 * size),
        _spectrum = _Spectrum(size + 1, sampleRate / (2 * size)),
        _previous = _Spectrum(size + 1, sampleRate / (2 * size));

  /// Samples in a window; a power of two.
  final int size;
  final int sampleRate;

  final _Fft _fft;
  _Spectrum _spectrum;
  _Spectrum _previous;
  int? _previousPosition;

  /// [position] is where the window starts in the recording, in samples.
  PitchResult detect(Float64List samples, int position) {
    assert(samples.length == size);
    // Keep the last spectrum to compare phases with.
    final swap = _previous;
    _previous = _spectrum;
    _spectrum = swap;
    final before = _previousPosition;
    _previousPosition = position;

    final correlation = _correlate(samples);
    if (correlation[0] <= 0) {
      return const PitchResult(
          frequency: 0, noise: 1, harmonicShare: 0, harmonicEnergy: 0);
    }
    final noise = 1 - correlation[1] / correlation[0];
    final guess = findCorrelationFrequency(correlation, 1 / sampleRate);
    if (guess == null) {
      return PitchResult(
          frequency: 0, noise: noise, harmonicShare: 0, harmonicEnergy: 0);
    }

    final shift = before == null ? 0.0 : (position - before) / sampleRate;
    final harmonics = _bestHarmonics(guess, correlation, shift);
    var energy = 0.0;
    var weights = 0.0;
    var sum = 0.0;
    final power = _spectrum.power;
    for (final h in harmonics) {
      final weight = sqrt(h.power);
      weights += weight;
      sum += weight * h.frequency / h.number;
      for (var i = max(0, h.index - 1);
          i < min(power.length, h.index + 2);
          i++) {
        energy += power[i];
      }
    }
    final total = power.fold(0.0, (a, b) => a + b);
    return PitchResult(
      frequency: weights > 0 ? sum / weights : guess.frequency,
      noise: noise,
      harmonicShare: total > 0 ? energy / total : 0,
      harmonicEnergy: energy,
    );
  }

  /// Fills [_spectrum] and returns the autocorrelation. The samples are padded
  /// with zeros to twice their length, so the end does not wrap to the start.
  Float64List _correlate(Float64List samples) {
    final n = 2 * size;
    final re = Float64List(n)..setAll(0, samples);
    final im = Float64List(n);
    _fft.run(re, im);
    final scale = pow(2 / size, 2);
    for (var i = 0; i <= size; i++) {
      _spectrum.re[i] = re[i];
      _spectrum.im[i] = im[i];
      _spectrum.power[i] = scale * (re[i] * re[i] + im[i] * im[i]);
    }
    for (var i = 0; i < n; i++) {
      re[i] = re[i] * re[i] + im[i] * im[i];
      im[i] = 0;
    }
    _fft.run(re, im); // of an even signal: the same as going backwards
    return Float64List.sublistView(re, 0, size + 1);
  }

  /// The frequency of the peak at [index], finer than the spectrum's steps:
  /// the phase it moved by in [shift] seconds says how many waves went by.
  double _exact(int index, double shift) {
    final rough = index * _spectrum.step;
    if (shift == 0) return rough;
    final turned = (atan2(_spectrum.im[index], _spectrum.re[index]) -
            atan2(_previous.im[index], _previous.re[index])) /
        (2 * pi);
    return ((shift * rough - turned).round() + turned) / shift;
  }

  List<Harmonic> _bestHarmonics(
      CorrelationPeak guess, Float64List correlation, double shift) {
    final power = _spectrum.power;
    final step = _spectrum.step;
    final loudest = _loudestPeak(power, (minFrequency / step).ceil(),
        min(power.length, (maxFrequency / step).floor() + 1));
    if (loudest <= 0) return const [];

    var best = const <Harmonic>[];
    var bestRating = 0.0;
    final lower = min(6, (guess.frequency / minFrequency).ceil() - 1);
    final higher = min(2, (maxFrequency / guess.frequency).ceil() - 1);
    // The guess may be an octave or so off: also try fractions and multiples.
    for (var variant = -(lower - 1); variant <= higher; variant++) {
      final base = variant < 0
          ? guess.frequency / (1 - variant)
          : guess.frequency * (variant + 1);
      final at = (sampleRate / base).round();
      if (at >= correlation.length ||
          correlation[at] <= 0.3 * guess.correlation) {
        continue;
      }
      final first = _firstHarmonic(base, loudest, shift);
      if (first == null) continue;
      final found = _harmonicsAround(first, loudest, shift);
      final rating = _rating(found);
      if (rating > bestRating && !_haveCommonDivisor(found)) {
        best = found;
        bestRating = rating;
      }
    }
    return best;
  }

  /// A clear overtone of [base] to start looking for the others from.
  Harmonic? _firstHarmonic(double base, int loudest, double shift) {
    const tolerance = 0.1;
    final power = _spectrum.power;
    final step = _spectrum.step;
    final loudestFrequency = _exact(loudest, shift);
    final number = (loudestFrequency / base).round();
    final atLoudest =
        Harmonic(number, loudestFrequency, loudest, power[loudest]);
    if (number > 0 && (number - loudestFrequency / base).abs() < tolerance) {
      return atLoudest;
    }

    final meanRadius = min(max(1, (base / (2 * step)).round()), 5);
    final end = max(2, (loudest * step * 1.2 / base).ceil());
    var smallest = 1.0;
    Harmonic? closest;
    for (var n = 1; n < end; n++) {
      final expected = base * n;
      if (expected > maxFrequency) break;
      final index = _peakNear(expected / step, 0.2 * base / step + 1, 3,
          meanRadius, power[loudest] * _peakThreshold);
      if (index <= 0) continue;
      final frequency = _exact(index, shift);
      final off = (expected - frequency).abs() / base;
      final h = Harmonic(n, frequency, index, power[index]);
      if (off < tolerance) return h;
      if (off < smallest) {
        smallest = off;
        closest = h;
      }
    }
    return number > 0 ? atLoudest : closest;
  }

  /// Walks down and up from [first], overtone by overtone.
  List<Harmonic> _harmonicsAround(Harmonic first, int loudest, double shift) {
    const tolerance = 0.11;
    const maxGap = 5;
    final power = _spectrum.power;
    final step = _spectrum.step;
    final base = first.frequency / first.number;
    final radius = tolerance * first.index / first.number + 1;
    final meanRadius = min(max(1, (base / (2 * step)).round()), 15);
    final threshold = power[loudest] * _peakThreshold;
    final predictor = _HarmonicPredictor()..add(first.number, first.frequency);
    final found = [first];

    for (final direction in const [-1, 1]) {
      var last = first;
      var number = first.number + direction;
      var missed = 0;
      while (missed < maxGap && number > 0) {
        final expected = predictor.predict(number);
        final index =
            _peakNear(expected / step, radius, 3, meanRadius, threshold);
        if (index > 0 && index != last.index) {
          final frequency = _exact(index, shift);
          if (frequency < minFrequency || frequency > maxFrequency) break;
          if ((frequency - expected).abs() <= tolerance * base) {
            last = Harmonic(number, frequency, index, power[index]);
            found.add(last);
            predictor.add(number, frequency);
            missed = 0;
          } else {
            missed++;
          }
        } else if (expected < minFrequency || expected > maxFrequency) {
          break;
        } else {
          missed++;
        }
        number += direction;
      }
    }
    return found;
  }

  /// The top of the peak within [radius] of [centre], or -1. It must stand out
  /// [factor] times above the average around it.
  int _peakNear(double centre, double radius, double factor, int meanRadius,
      double threshold) {
    final values = _spectrum.power;
    final begin = max((centre - radius).ceil(), 1);
    final end = min((centre + radius).floor() + 1, values.length - 1);
    if (end <= begin) return -1;
    var top = begin;
    for (var i = begin; i < end; i++) {
      if (values[i] > values[top]) top = i;
    }
    if (values[top - 1] >= values[top] || values[top + 1] >= values[top]) {
      return -1;
    }
    final from = max(top - meanRadius, 0);
    final to = min(top + meanRadius + 1, values.length);
    var sum = 0.0;
    for (var i = from; i < to; i++) {
      if (i != top) sum += values[i];
    }
    final mean = sum / max(1, to - from - 1);
    return values[top] < max(mean * factor, threshold) ? -1 : top;
  }

  static const _peakThreshold = 5e-3;
}

/// An overtone found in the spectrum; number 1 is the tone itself.
class Harmonic {
  const Harmonic(this.number, this.frequency, this.index, this.power);
  final int number;
  final double frequency;
  final int index;
  final double power;
}

class _Spectrum {
  _Spectrum(int length, this.step)
      : re = Float64List(length),
        im = Float64List(length),
        power = Float64List(length);

  /// Hertz between two entries.
  final double step;
  final Float64List re;
  final Float64List im;

  /// Squared amplitudes.
  final Float64List power;
}

int _loudestPeak(Float64List values, int begin, int end) {
  var top = -1;
  for (var i = max(begin, 1); i < min(end, values.length - 1); i++) {
    if ((top < 0 || values[i] > values[top]) &&
        values[i] >= values[i - 1] &&
        values[i] >= values[i + 1]) {
      top = i;
    }
  }
  return top;
}

/// True for, say, overtones 2, 4 and 6: the real tone is then an octave up.
bool _haveCommonDivisor(List<Harmonic> harmonics) =>
    (harmonics.length == 1 && harmonics.first.number > 1) ||
    harmonics.every((h) => h.number % 2 == 0) ||
    harmonics.every((h) => h.number % 3 == 0);

/// Higher is better; the value itself means nothing.
double _rating(List<Harmonic> harmonics) {
  if (harmonics.isEmpty) return 0;
  var sum = 0.0;
  var bases = 0.0;
  var loudest = 0.0;
  for (final h in harmonics) {
    sum += pow(h.power, 0.25);
    loudest = max(loudest, h.power);
    bases += h.frequency / h.number;
  }
  sum += harmonics.length * pow(loudest, 0.25) * 0.05;
  return pow(bases / harmonics.length, 0.4) * sum;
}

/// Predicts where the next overtone is. Those of a stiff string lie a little
/// higher than whole multiples, so a curve is fitted through the ones found.
class _HarmonicPredictor {
  double _fh = 0, _fh2 = 0, _h2 = 0, _h3 = 0, _h4 = 0;
  double _bend = 0;
  double _base = 0;

  void add(int number, double frequency) {
    final n = number.toDouble();
    _fh += frequency * n;
    _fh2 += frequency * n * n;
    _h2 += n * n;
    _h3 += n * n * n;
    _h4 += n * n * n * n;
    if (_base == 0) {
      _base = frequency / n;
    } else {
      _bend = (_fh2 * _h2 - _fh * _h3) / (_h4 * _h2 - _h3 * _h3);
      _base = (_fh - _bend * _h3) / _h2;
    }
  }

  double predict(int number) => _base * number + _bend * number * number;
}

class CorrelationPeak {
  const CorrelationPeak(this.frequency, this.correlation);
  final double frequency;
  final double correlation;
}

/// The tone's frequency from how far the sound must be shifted to match
/// itself again. [dt] is the time between two samples.
CorrelationPeak? findCorrelationFrequency(Float64List values, double dt) {
  bool isPeak(int i) =>
      values[i] >= values[i - 1] && values[i] >= values[i + 1];

  final end = min(values.length - 1, 1 ~/ (dt * minFrequency) + 1);
  final begin =
      max((1 / (dt * maxFrequency)).ceil(), _firstMinimum(values));
  if (begin >= end) return null;

  var top = 0;
  for (var i = begin; i < end; i++) {
    if ((top == 0 || values[i] > values[top]) && isPeak(i)) top = i;
  }
  if (top == 0) return null;
  var (at, height) = _parabolaTop(values, top);

  // It also matches after 2, 3... periods: prefer the shortest good match.
  const tolerance = 0.1;
  for (var part = (at / begin).ceil(); part >= 2; part--) {
    var from = max((at / (part + tolerance)).ceil(), 1);
    var to = min(at ~/ (part - tolerance) + 1, values.length - 1);
    if (to - from < 1) {
      from = max((at / part).round(), 1);
      to = from + 1;
    }
    var local = 0;
    for (var i = from; i < to; i++) {
      if ((local == 0 || values[i] > values[local]) && isPeak(i)) local = i;
    }
    if (local == 0) continue;
    final (localAt, localHeight) = _parabolaTop(values, local);
    if (localHeight >= 0.75 * height) {
      at = localAt;
      height = localHeight;
      break;
    }
  }
  return CorrelationPeak(1 / (at * dt), height);
}

int _firstMinimum(Float64List values) {
  for (var i = 2; i < values.length - 2; i++) {
    final v = values[i];
    if (values[i - 2] >= v &&
        values[i - 1] >= v &&
        values[i + 1] >= v &&
        values[i + 2] >= v) {
      return i;
    }
  }
  return values.length;
}

/// The top of the parabola through a peak and its neighbours: (place, height).
(double, double) _parabolaTop(Float64List values, int i) {
  if (i == 0 || i == values.length - 1) return (i.toDouble(), values[i]);
  final left = values[i - 1], centre = values[i], right = values[i + 1];
  final curve = left - 2 * centre + right;
  if (curve == 0) return (i.toDouble(), centre);
  final t = (left - right) / (2 * curve);
  return (i + t, curve / 2 * t * t + (right - left) / 2 * t + centre);
}

/// Averages the last few frequencies, leaving out single wild ones. Several
/// averages run side by side, so a new note takes over quickly.
class PitchSmoother {
  PitchSmoother({int size = 5, int maxOutliers = 3})
      : _buffers = List.generate(3, (_) => _SmoothBuffer(size, maxOutliers));

  final List<_SmoothBuffer> _buffers;

  /// The smoothed frequency, or 0 if [value] did not fit in.
  double add(double value) {
    var taken = false;
    for (final buffer in _buffers) {
      if (taken) {
        buffer.miss();
      } else {
        taken = buffer.add(value);
      }
    }
    if (_buffers.first.values.length < 2) {
      _buffers.sort((a, b) => b.values.length - a.values.length);
    }
    final best = _buffers.first;
    return best.misses == 0 && best.values.length >= 2 ? best.mean : 0;
  }
}

class _SmoothBuffer {
  _SmoothBuffer(this.size, this.maxMisses);
  final int size;
  final int maxMisses;
  final values = <double>[];
  double mean = 0;
  int misses = 0;

  bool add(double value) {
    if (value < minFrequency ||
        value > maxFrequency ||
        (values.isNotEmpty && (value - mean).abs() / mean > 0.1)) {
      miss();
      return false;
    }
    values.add(value);
    if (values.length > size) values.removeAt(0);
    mean = values.reduce((a, b) => a + b) / values.length;
    misses = 0;
    return true;
  }

  void miss() {
    if (++misses > maxMisses) {
      values.clear();
      mean = 0;
      misses = 0;
    }
  }
}

/// Whether a result is a clear enough tone to show.
bool isClear(PitchResult r, {double sensitivity = 90}) {
  // Loudness on a scale of 0 to 100, from very faint (1e-7) to loud (1e-2).
  final level = (20 * (log(max(r.harmonicEnergy, 1e-7)) / ln10 + 7))
      .clamp(0, 100);
  return r.frequency > 0 &&
      r.noise < 0.1 &&
      r.harmonicShare >= 0.1 &&
      level >= 100 - sensitivity - 0.0001;
}

/// Plain radix-2 FFT, in place.
class _Fft {
  _Fft(this.n)
      : _cos = Float64List(n ~/ 2),
        _sin = Float64List(n ~/ 2) {
    for (var i = 0; i < n ~/ 2; i++) {
      _cos[i] = cos(2 * pi * i / n);
      _sin[i] = -sin(2 * pi * i / n);
    }
  }

  final int n;
  final Float64List _cos;
  final Float64List _sin;

  void run(Float64List re, Float64List im) {
    for (var i = 1, j = 0; i < n; i++) {
      var bit = n >> 1;
      for (; j & bit != 0; bit >>= 1) {
        j ^= bit;
      }
      j ^= bit;
      if (i < j) {
        final r = re[i], m = im[i];
        re[i] = re[j];
        im[i] = im[j];
        re[j] = r;
        im[j] = m;
      }
    }
    for (var half = 1; half < n; half *= 2) {
      final stride = n ~/ (2 * half);
      for (var start = 0; start < n; start += 2 * half) {
        for (var k = 0; k < half; k++) {
          final a = start + k, b = a + half;
          final c = _cos[k * stride], s = _sin[k * stride];
          final r = re[b] * c - im[b] * s, m = re[b] * s + im[b] * c;
          re[b] = re[a] - r;
          im[b] = im[a] - m;
          re[a] += r;
          im[a] += m;
        }
      }
    }
  }
}
