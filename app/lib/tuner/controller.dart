import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../api.dart';
import 'microphone.dart';
import 'pitch.dart';
import 'tuning_store.dart';
import 'tunings.dart';

const minA4 = 400.0;
const maxA4 = 480.0;

/// Within this many cents a string counts as in tune.
const inTuneCents = 5;

/// The tuner: listens while its drawer is open and says how far off you are.
class TunerController extends ChangeNotifier {
  TunerController(Api api, [Microphone? microphone])
      : store = TuningStore(api),
        _microphone = microphone ?? DeviceMicrophone() {
    final prefs = api.prefs;
    a4 = (prefs.getDouble('tuner_a4') ?? 440).clamp(minA4, maxA4);
    flats = prefs.getBool('tuner_flats') ?? false;
    own = store.read();
    _pick(prefs.getString('tuner_tuning'));
  }

  final TuningStore store;
  final Microphone _microphone;

  late double a4;
  late bool flats;
  late List<Tuning> own;
  Tuning tuning = builtInTunings.first;

  /// The string you tapped, or null to find it by ear.
  int? locked;

  bool listening = false;
  String? problem;

  /// The last tone heard, or null before the first one.
  double? frequency;
  int? target;

  /// False once the tone has faded; the last reading stays on the screen.
  bool sounding = false;

  /// Cents off over the last seconds; null where nothing was heard.
  final history = <double?>[];
  static const historyLength = 70; // about five seconds

  /// Samples listened to at a time. A 5-string bass goes so low that a short
  /// window holds under three of its waves, too few to be exact.
  int get _window => tuning.notes.any((n) => n < 28) ? 8192 : 4096;
  static const _step = 3072;
  final _samples = <double>[];
  int _position = 0;
  int? _oddByte;
  int _silent = 0;
  PitchDetector _detector = PitchDetector(sampleRate: micSampleRate);
  PitchSmoother _smoother = PitchSmoother();
  StreamSubscription<Uint8List>? _sound;

  /// Goes up with each start and stop, so a slow start that was overtaken
  /// (the drawer closed during the permission question) is dropped.
  int _turn = 0;
  bool _disposed = false;
  Future<void> _stopped = Future.value();

  double? get cents {
    final f = frequency, t = target;
    if (f == null || t == null) return null;
    return 100 * (exactNote(f, a4) - t);
  }

  bool get inTune => sounding && (cents?.abs() ?? 999) <= inTuneCents;

  Future<void> start() async {
    if (listening) return;
    final turn = ++_turn;
    listening = true;
    problem = null;
    _clear();
    notifyListeners();
    _refreshTunings().ignore();
    try {
      await _stopped; // closed and opened again at once
      final stream = await _microphone.start();
      if (turn != _turn) {
        if (!listening) await _microphone.stop();
        return;
      }
      _sound = stream.listen(addSound, onError: (Object e) => _failed(e));
    } catch (e) {
      if (turn == _turn) _failed(e);
    }
  }

  void _failed(Object error) {
    listening = false;
    sounding = false;
    problem = error is MicrophoneException
        ? error.message
        : 'Could not use the microphone. Is another app using it?';
    if (!_disposed) notifyListeners();
  }

  Future<void> stop() async {
    if (!listening) return;
    _turn++;
    listening = false;
    sounding = false;
    if (!_disposed) notifyListeners();
    final sound = _sound;
    _sound = null;
    _stopped = () async {
      try {
        await sound?.cancel();
        await _microphone.stop();
      } catch (_) {
        // It was gone already.
      }
    }();
    await _stopped;
  }

  void _clear() {
    _samples.clear();
    _position = 0;
    _oddByte = null;
    _silent = 0;
    _detector = PitchDetector(size: _window, sampleRate: micSampleRate);
    _smoother = PitchSmoother();
    frequency = null;
    target = null;
    sounding = false;
    history.clear();
  }

  /// Takes 16-bit little-endian samples in pieces of any length.
  @visibleForTesting
  void addSound(Uint8List bytes) {
    var i = 0;
    void add(int low, int high) =>
        _samples.add(((high << 8 | low).toSigned(16)) / 32768);
    if (_oddByte != null && bytes.isNotEmpty) {
      add(_oddByte!, bytes[i++]);
      _oddByte = null;
    }
    for (; i + 1 < bytes.length; i += 2) {
      add(bytes[i], bytes[i + 1]);
    }
    if (i < bytes.length) _oddByte = bytes[i];

    var changed = false;
    if (_detector.size != _window) {
      _detector = PitchDetector(size: _window, sampleRate: micSampleRate);
    }
    while (_samples.length >= _window) {
      _hear(_detector.detect(
          Float64List.fromList(_samples.sublist(0, _window)), _position));
      _samples.removeRange(0, _step);
      _position += _step;
      changed = true;
    }
    if (changed && !_disposed) notifyListeners();
  }

  void _hear(PitchResult result) {
    final smooth = isClear(result) ? _smoother.add(result.frequency) : 0.0;
    if (smooth > 0) {
      frequency = smooth;
      target = locked ?? targetNote(smooth, tuning, a4, target);
      sounding = true;
      _silent = 0;
    } else if (++_silent > 4) {
      sounding = false;
    }
    history.add(smooth > 0 ? cents : null);
    if (history.length > historyLength) {
      history.removeRange(0, history.length - historyLength);
    }
  }

  void _retarget() {
    final f = frequency;
    if (f != null) target = locked ?? targetNote(f, tuning, a4);
    history.clear();
    notifyListeners();
  }

  /// Tapping a string holds the tuner on it; tapping it again lets go.
  void toggleLock(int note) {
    locked = locked == note ? null : note;
    _retarget();
  }

  void setA4(double value) {
    a4 = value.clamp(minA4, maxA4);
    store.api.prefs.setDouble('tuner_a4', a4);
    _retarget();
  }

  void setFlats(bool value) {
    flats = value;
    store.api.prefs.setBool('tuner_flats', value);
    notifyListeners();
  }

  void choose(Tuning next) {
    tuning = next;
    locked = null;
    store.api.prefs.setString('tuner_tuning', next.id);
    _retarget();
  }

  /// Points [tuning] at the one with this id, or the guitar if it is gone.
  void _pick(String? id) {
    tuning = [...own, ...builtInTunings].firstWhere((t) => t.id == id,
        orElse: () => builtInTunings.first);
    if (locked != null && !tuning.notes.contains(locked)) locked = null;
  }

  Future<void> save(Tuning next) async {
    await store.save(next);
    own = store.read();
    choose(next);
  }

  Future<void> remove(Tuning gone) async {
    await store.remove(gone.id);
    own = store.read();
    if (tuning.id == gone.id) {
      choose(builtInTunings.first);
    } else {
      notifyListeners();
    }
  }

  /// Adds tunings from the Tuner app, leaving out ones you already have.
  /// Returns how many were new.
  Future<int> import(List<Tuning> tunings) async {
    var added = 0;
    for (final t in tunings) {
      if (own.any((o) => o.name == t.name && listEquals(o.notes, t.notes))) {
        continue;
      }
      await store.save(t);
      own = store.read();
      added++;
    }
    notifyListeners();
    return added;
  }

  Future<void> _refreshTunings() async {
    await store.refresh();
    if (_disposed) return;
    own = store.read();
    _pick(tuning.id);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _turn++;
    listening = false;
    _sound?.cancel();
    _microphone.dispose();
    super.dispose();
  }
}

/// How far along the meter to draw a reading, from -1 to 1. Finer near the
/// middle, where it matters.
double meterPosition(double cents) {
  final part = min(cents.abs() / 50, 1.0);
  return cents.sign * pow(part, 0.7).toDouble();
}
