import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:record/record.dart';

const micSampleRate = 44100;

class MicrophoneException implements Exception {
  MicrophoneException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Gives the sound from the microphone as 16-bit mono samples.
abstract class Microphone {
  Future<Stream<Uint8List>> start();
  Future<void> stop();
  void dispose();
}

class DeviceMicrophone implements Microphone {
  AudioRecorder? _recorder;

  @override
  Future<Stream<Uint8List>> start() async {
    if (kIsWeb && !_secure(Uri.base)) {
      throw MicrophoneException('Browsers only share the microphone with '
          'https pages. Open FretShelf over https, or use the Android app.');
    }
    final recorder = _recorder ??= AudioRecorder();
    if (!await recorder.hasPermission()) {
      throw MicrophoneException('The tuner needs the microphone. '
          'Allow it in the settings, then try again.');
    }
    return recorder.startStream(const RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: micSampleRate,
      numChannels: 1,
      // A lesson that is playing carries on, as with the metronome.
      audioInterruption: AudioInterruptionMode.none,
    ));
  }

  static bool _secure(Uri page) =>
      page.scheme == 'https' ||
      page.host == 'localhost' ||
      page.host == '127.0.0.1';

  @override
  Future<void> stop() async => await _recorder?.stop();

  @override
  void dispose() {
    _recorder?.dispose();
    _recorder = null;
  }
}
