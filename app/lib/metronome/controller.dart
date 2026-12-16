import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'engine.dart';
import 'settings.dart';
import 'sounds.dart';

/// The metronome: its settings, whether it is running, and which beat it is on.
class MetronomeController extends ChangeNotifier {
  MetronomeController(this._prefs, [ClickEngine? engine])
      : engine = engine ?? createEngine(),
        settings = MetronomeSettings.load(_prefs.getStringList(_key));

  static const _key = 'metronome';

  final SharedPreferences _prefs;
  final ClickEngine engine;

  MetronomeSettings settings;
  bool running = false;

  /// The beat now sounding, from 0, or null when stopped.
  int? beat;

  final _clock = Stopwatch();
  Timer? _ticker;
  Timer? _restart;
  final _taps = <DateTime>[];

  Future<void> toggle() => running ? stop() : start();

  Future<void> start() async {
    running = true;
    notifyListeners();
    await _play();
    _ticker?.cancel();
    _ticker =
        Timer.periodic(const Duration(milliseconds: 30), (_) => _follow());
  }

  Future<void> _play() async {
    _clock
      ..reset()
      ..stop();
    await engine.play(settings.bar(), sampleRate, settings.volume);
    // The beat display counts from when the sound really began.
    if (running) _clock.start();
  }

  void _follow() {
    final bar = settings.barSeconds;
    final inBar = (_clock.elapsedMicroseconds / 1e6) % bar;
    final now =
        (inBar / settings.beatSeconds).floor().clamp(0, settings.beats - 1);
    if (now != beat) {
      beat = now;
      notifyListeners();
    }
  }

  Future<void> stop() async {
    running = false;
    beat = null;
    _ticker?.cancel();
    _restart?.cancel();
    _clock.stop();
    notifyListeners();
    await engine.stop();
  }

  /// Changes a setting. Tempo, beats and sound make a new bar, so playing
  /// starts again from beat one; volume changes at once.
  void change(MetronomeSettings next) {
    final sameBar = next.bpm == settings.bpm &&
        next.beats == settings.beats &&
        next.subdivision == settings.subdivision &&
        next.sound == settings.sound &&
        next.accent == settings.accent;
    settings = next;
    _prefs.setStringList(_key, next.save());
    notifyListeners();
    if (!running) return;
    if (sameBar) {
      engine.setVolume(next.volume);
    } else {
      // Dragging a slider changes many times a second: wait for it to settle.
      _restart?.cancel();
      _restart = Timer(const Duration(milliseconds: 150), _play);
    }
  }

  /// Call on each tap of the tap-tempo button.
  void tap([DateTime? at]) {
    final now = at ?? DateTime.now();
    if (_taps.isNotEmpty && now.difference(_taps.last).inMilliseconds > 2000) {
      _taps.clear();
    }
    _taps.add(now);
    final bpm = tempoFromTaps(_taps);
    if (bpm != null) change(settings.copyWith(bpm: bpm));
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _restart?.cancel();
    engine.dispose();
    super.dispose();
  }
}
