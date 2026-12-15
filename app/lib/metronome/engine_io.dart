import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';

import 'engine_base.dart';
import 'settings.dart';

ClickEngine createEngine() =>
    Platform.isAndroid ? _AndroidEngine() : _PlayerEngine();

/// Android: the bar is looped by an AudioTrack (see MainActivity.kt), which
/// repeats it with no gap. The media player used elsewhere hiccups at the
/// loop point.
class _AndroidEngine implements ClickEngine {
  static const _channel = MethodChannel('fretshelf/metronome');

  @override
  Future<void> play(Float32List bar, int rate, double volume) {
    final pcm = ByteData(bar.length * 2);
    for (var i = 0; i < bar.length; i++) {
      pcm.setInt16(i * 2, (bar[i] * 32767).round(), Endian.little);
    }
    return _channel.invokeMethod('play', {
      'pcm': pcm.buffer.asUint8List(),
      'rate': rate,
      'volume': volume,
    });
  }

  @override
  Future<void> setVolume(double volume) =>
      _channel.invokeMethod('volume', {'volume': volume});

  @override
  Future<void> stop() => _channel.invokeMethod('stop');

  @override
  void dispose() => _channel.invokeMethod('stop');
}

class _PlayerEngine implements ClickEngine {
  final _player = AudioPlayer();
  bool _configured = false;

  @override
  Future<void> play(Float32List bar, int rate, double volume) async {
    if (!_configured) {
      _configured = true;
      // Let the video's sound carry on instead of pausing it.
      await _player.setAudioContext(AudioContextConfig(
        focus: AudioContextConfigFocus.mixWithOthers,
      ).build());
      await _player.setReleaseMode(ReleaseMode.loop);
    }
    await _player.stop();
    await _player.setVolume(volume);
    await _player.play(BytesSource(wavBytes(bar, rate), mimeType: 'audio/wav'));
  }

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> stop() => _player.stop();

  @override
  void dispose() => _player.dispose();
}
