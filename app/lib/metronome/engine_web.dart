import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'engine_base.dart';

ClickEngine createEngine() => _WebEngine();

class _WebEngine implements ClickEngine {
  web.AudioContext? _context;
  web.GainNode? _gain;
  web.AudioBufferSourceNode? _source;

  @override
  Future<void> play(Float32List bar, int rate, double volume) async {
    // Created on a tap or click, as browsers insist.
    final context = _context ??= web.AudioContext();
    await context.resume().toDart;
    final gain = _gain ??= context.createGain()..connect(context.destination);
    gain.gain.value = volume;
    final buffer = context.createBuffer(1, bar.length, rate.toDouble());
    buffer.copyToChannel(bar.toJS, 0);
    _stopSource();
    _source = context.createBufferSource()
      ..buffer = buffer
      ..loop = true
      ..connect(gain)
      ..start();
  }

  void _stopSource() {
    try {
      _source?.stop();
      _source?.disconnect();
    } catch (_) {}
    _source = null;
  }

  @override
  Future<void> setVolume(double volume) async => _gain?.gain.value = volume;

  @override
  Future<void> stop() async => _stopSource();

  @override
  void dispose() {
    _stopSource();
    _context?.close();
  }
}
