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
    await _player.play(BytesSource(wavBytes(bar, rate), mimeType: 'audio/wav'));
  }

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> stop() => _player.stop();

  @override
  void dispose() => _player.dispose();
}
