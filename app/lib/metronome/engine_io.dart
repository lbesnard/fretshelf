import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';

import 'engine_base.dart';
import 'settings.dart';

ClickEngine createEngine() => _NativeEngine();

class _NativeEngine implements ClickEngine {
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
    // The player's own loop can hiccup where the file ends and starts again,
    // which was heard at the end of every bar. Many bars in one file move
    // that point to about every half minute.
    final copies = (30 * rate / bar.length).ceil().clamp(1, 64);
    final tiled = Float32List(bar.length * copies);
    for (var i = 0; i < copies; i++) {
      tiled.setRange(i * bar.length, (i + 1) * bar.length, bar);
    }
    await _player.play(BytesSource(wavBytes(tiled, rate), mimeType: 'audio/wav'));
  }

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> stop() => _player.stop();

  @override
  void dispose() => _player.dispose();
}
