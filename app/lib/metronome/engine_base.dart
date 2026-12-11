import 'dart:typed_data';

/// Plays one bar of clicks over and over.
abstract class ClickEngine {
  /// Starts from the beginning of [bar], replacing what was playing.
  Future<void> play(Float32List bar, int rate, double volume);

  Future<void> setVolume(double volume);

  Future<void> stop();

  void dispose();
}
