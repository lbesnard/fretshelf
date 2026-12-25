import 'dart:convert';
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fretshelf/api.dart';
import 'package:fretshelf/tuner/controller.dart';
import 'package:fretshelf/tuner/microphone.dart';
import 'package:fretshelf/tuner/pitch.dart';
import 'package:fretshelf/tuner/tuning_store.dart';
import 'package:fretshelf/tuner/tunings.dart';
import 'package:fretshelf/widgets/tuner_drawer.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A plucked string: overtones that fade, a little sharp of whole multiples
/// as on a real string, and some hiss. [weakBase] is what a phone's small
/// microphone makes of the low strings.
Float64List pluck(double frequency, double seconds,
    {bool weakBase = false, double hiss = 0.003}) {
  final random = Random(1);
  final out = Float64List((seconds * micSampleRate).round());
  for (var i = 0; i < out.length; i++) {
    final t = i / micSampleRate;
    var v = 0.0;
    for (var n = 1; n <= 10; n++) {
      final f = frequency * n * sqrt(1 + 0.00005 * n * n);
      final loud = weakBase && n == 1 ? 0.05 : 1 / n;
      v += loud * exp(-t * (0.5 + 0.3 * n)) * sin(2 * pi * f * t + n);
    }
    out[i] = 0.15 * v + hiss * (random.nextDouble() * 2 - 1);
  }
  return out;
}

Uint8List pcm(Float64List samples) {
  final data = ByteData(samples.length * 2);
  for (var i = 0; i < samples.length; i++) {
    data.setInt16(i * 2, (samples[i] * 32767).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}

double centsOff(double heard, double real) => 1200 * log(heard / real) / ln2;

class FakeMicrophone implements Microphone {
  StreamController<Uint8List>? sound;
  int stops = 0;
  Object? error;

  @override
  Future<Stream<Uint8List>> start() async {
    if (error != null) throw error!;
    return (sound = StreamController(sync: true)).stream;
  }

  @override
  Future<void> stop() async => stops++;

  @override
  void dispose() {}
}

Future<Api> makeApi(
    [Future<http.Response> Function(http.Request)? handler]) async {
  SharedPreferences.setMockInitialValues({'server': 'http://x'});
  return Api(await SharedPreferences.getInstance(),
      client: MockClient(
          handler ?? (_) async => throw http.ClientException('no route')));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pitch', () {
    double hear(Float64List sound, [int size = 4096]) {
      final detector = PitchDetector(size: size);
      final smoother = PitchSmoother();
      var last = 0.0;
      for (var at = 0; at + size <= sound.length; at += 3072) {
        final r =
            detector.detect(Float64List.sublistView(sound, at, at + size), at);
        if (isClear(r)) last = smoother.add(r.frequency);
      }
      return last;
    }

    test('every built-in string is heard to within two cents', () {
      final notes = {for (final t in builtInTunings) ...t.notes};
      for (final note in notes) {
        for (final detune in const [-30.0, 0.0, 12.0]) {
          final real = noteFrequency(note + detune / 100, 440);
          // As the controller does for a 5-string bass.
          final heard = hear(pluck(real, 0.8), note < 28 ? 8192 : 4096);
          expect(centsOff(heard, real).abs(), lessThan(2),
              reason: '${noteWithOctave(note)} $detune: $heard for $real');
        }
      }
    });

    test('low strings are right when their base tone is faint', () {
      for (final note in const [28, 33, 38, 40, 45]) {
        final real = noteFrequency(note, 440);
        expect(centsOff(hear(pluck(real, 0.8, weakBase: true)), real).abs(),
            lessThan(2),
            reason: noteWithOctave(note));
      }
    });

    test('silence and hiss are not notes', () {
      expect(hear(Float64List(20000)), 0);
      final random = Random(2);
      expect(
          hear(Float64List.fromList([
            for (var i = 0; i < 40000; i++) 0.2 * (random.nextDouble() * 2 - 1),
          ])),
          0);
    });

    test('one wild value is left out, a new note is taken over', () {
      final smoother = PitchSmoother();
      for (var i = 0; i < 3; i++) {
        smoother.add(100);
      }
      expect(smoother.add(200), 0);
      expect(smoother.add(100), 100);
      final heard = [for (var i = 0; i < 6; i++) smoother.add(300)];
      expect(heard.last, 300);
    });
  });

  group('tunings', () {
    test('names', () {
      expect(noteWithOctave(40), 'E2');
      expect(noteWithOctave(69), 'A4');
      expect(noteWithOctave(39), 'D♯2');
      expect(noteWithOctave(39, flats: true), 'E♭2');
      expect(noteFrequency(40, 440), closeTo(82.41, 0.01));
      expect(exactNote(442, 442), 69);
    });

    test('the nearest string, held on to until another is clearly nearer', () {
      const guitar = Tuning(id: 'g', name: '', notes: [40, 45, 50, 55, 59, 64]);
      double f(double note) => noteFrequency(note, 440);
      expect(targetNote(f(43), guitar, 440), 45);
      expect(targetNote(f(42.6), guitar, 440, 40), 40);
      expect(targetNote(f(43.1), guitar, 440, 40), 45);
      expect(targetNote(f(20), guitar, 440, 40), 40);
      const any = Tuning(id: 'a', name: '', notes: []);
      expect(targetNote(f(43.55), any, 440), 44);
      expect(targetNote(f(43.55), any, 440, 43), 43);
      expect(targetNote(f(43.65), any, 440, 43), 44);
    });

    test("reads the Tuner app's export", () {
      String note(String base, String modifier, int octave,
              [String rest =
                  'octaveOffset=0,enharmonicBase=None,enharmonicModifier=None,enharmonicOctaveOffset=0']) =>
          'MusicalNote(base=$base,modifier=$modifier,octave=$octave,$rest)';
      final text = '''
Version=8.1.0

Instrument 123
Length of name=6
Name=Drop C
Icon=guitar
Strings=[${note('C', 'None', 2)};${note('G', 'None', 2)};${note('A', 'Sharp', 3)}]

Instrument 124
Length of name=4
Name=Odd 
Icon=guitar
Strings=[${note('C', 'SharpUp', 2)}]

Instrument 125
Length of name=1
Name=C
Icon=guitar
Strings=[${note('C', 'Flat', 3, 'octaveOffset=1,enharmonicBase=B,enharmonicModifier=None,enharmonicOctaveOffset=0')}]
''';
      final read = readTunerExport(text);
      expect(read.tunings.map((t) => t.name), ['Drop C', 'C']);
      expect(read.tunings.first.notes, [36, 43, 58]);
      expect(read.tunings.last.notes, [59]); // C flat 4 is B3
      expect(read.skipped, 1);
      expect(readTunerExport('shopping list').tunings, isEmpty);
    });
  });

  group('your own tunings', () {
    /// A server with tunings that several devices can share.
    Future<http.Response> Function(http.Request) server(Map<String, Map> kept,
            {required bool Function() online}) =>
        (request) async {
          if (!online()) throw http.ClientException('no route');
          final id = request.url.pathSegments.last;
          switch (request.method) {
            case 'PUT':
              kept[id] = {'id': id, ...jsonDecode(request.body) as Map};
            case 'DELETE':
              kept.remove(id);
          }
          return http.Response(jsonEncode(kept.values.toList()), 200);
        };

    test('are kept offline, then sent; other devices win and delete', () async {
      final kept = <String, Map>{};
      var online = false;
      final api = await makeApi(server(kept, online: () => online));
      final store = TuningStore(api);
      final mine = Tuning.own('Mine', [38, 45]);
      await store.save(mine);
      await store.refresh();
      expect(store.read().single.name, 'Mine');
      expect(kept, isEmpty);

      online = true;
      await store.refresh();
      expect(kept[mine.id]!['notes'], [38, 45]);

      // Another device renames it and adds one.
      kept[mine.id]!['name'] = 'Renamed';
      kept['b'] = {'id': 'b', 'name': 'B', 'notes': [40]};
      await store.refresh();
      expect(store.read().map((t) => t.name), ['B', 'Renamed']);

      // Deleted elsewhere: gone here. Deleted here offline: gone there later.
      kept.remove(mine.id);
      await store.refresh();
      expect(store.read().map((t) => t.name), ['B']);
      online = false;
      await store.remove('b');
      online = true;
      await store.refresh();
      expect(kept, isEmpty);
      expect(store.read(), isEmpty);
    });

    test('survive a server too old to keep them, and reach it once updated',
        () async {
      final kept = <String, Map>{};
      var old = true;
      final up = server(kept, online: () => true);
      final api = await makeApi((r) async =>
          old ? http.Response('{"error":"Not found"}', 404) : await up(r));
      final store = TuningStore(api);
      await store.save(Tuning.own('Mine', [38]));
      await store.refresh();
      expect(store.read(), hasLength(1));
      old = false;
      await store.refresh();
      await Future<void>.delayed(Duration.zero);
      expect(kept, hasLength(1));
      expect(store.read(), hasLength(1));
    });
  });

  group('controller', () {
    test('hears a string in uneven pieces and says how far off it is',
        () async {
      final mic = FakeMicrophone();
      final tuner = TunerController(await makeApi(), mic);
      await tuner.start();
      final bytes = pcm(pluck(noteFrequency(44.8, 440), 1));
      for (var i = 0; i < bytes.length; i += 1001) {
        mic.sound!.add(
            Uint8List.sublistView(bytes, i, min(i + 1001, bytes.length)));
      }
      expect(tuner.target, 45);
      expect(tuner.cents, closeTo(-20, 2));
      expect(tuner.sounding, isTrue);
      expect(tuner.inTune, isFalse);

      mic.sound!.add(Uint8List(micSampleRate * 2)); // a second of silence
      expect(tuner.sounding, isFalse);
      expect(tuner.target, 45); // still there to read

      tuner.toggleLock(40);
      expect(tuner.target, 40);
      tuner.toggleLock(40);
      expect(tuner.target, 45);

      await tuner.stop();
      expect(mic.stops, 1);
      tuner.dispose();
    });

    test('settings and the chosen tuning are remembered', () async {
      final api = await makeApi();
      final tuner = TunerController(api, FakeMicrophone());
      await tuner.save(Tuning.own('Mine', [38, 45]));
      tuner.setA4(432);
      tuner.setFlats(true);
      final again = TunerController(api, FakeMicrophone());
      expect(again.tuning.name, 'Mine');
      expect(again.a4, 432);
      expect(again.flats, isTrue);
      await again.remove(again.tuning);
      expect(again.tuning.id, 'guitar');
    });
  });

  testWidgets('the drawer: a problem, a new tuning, and choosing one',
      (tester) async {
    final mic = FakeMicrophone()..error = MicrophoneException('No mic');
    final tuner = TunerController(await makeApi(), mic);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: TunerDrawer(tuner: tuner))));
    await tuner.start();
    await tester.pump();
    expect(find.text('No mic'), findsOneWidget);
    mic.error = null;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Play a string'), findsOneWidget);
    expect(find.text('E2'), findsOneWidget);

    await tester.tap(find.byTooltip('Your tunings'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this tuning'), findsNothing);
    await tester.tap(find.text('New tuning'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Drop C');
    await tester.pump();
    await tester.tap(find.byTooltip('Half step lower').first);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(tuner.tuning.name, 'Drop C');
    expect(tuner.tuning.notes, [39, 45, 50, 55, 59, 64]);
    expect(find.text('D♯2'), findsOneWidget);

    await tester.tap(find.text('Drop C'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guitar, drop D'));
    await tester.pumpAndSettle();
    expect(find.text('D2'), findsOneWidget);
    tuner.dispose();
  });
}
