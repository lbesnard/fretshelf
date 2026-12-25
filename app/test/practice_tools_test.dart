import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fretshelf/api.dart';
import 'package:fretshelf/metronome/controller.dart';
import 'package:fretshelf/metronome/engine_base.dart';
import 'package:fretshelf/screens/library_screen.dart';
import 'package:fretshelf/tuner/controller.dart';
import 'package:fretshelf/tuner/microphone.dart';
import 'package:fretshelf/widgets/practice_tools.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SilentEngine implements ClickEngine {
  @override
  Future<void> play(Float32List bar, int rate, double volume) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> stop() async {}
  @override
  void dispose() {}
}

class SilentMicrophone implements Microphone {
  @override
  Future<Stream<Uint8List>> start() async => const Stream.empty();
  @override
  Future<void> stop() async {}
  @override
  void dispose() {}
}

Future<Api> makeApi() async {
  SharedPreferences.setMockInitialValues(
      {'server': 'http://x', 'token': 't', 'is_admin': true});
  return Api(await SharedPreferences.getInstance(),
      client: MockClient((_) async => http.Response(jsonEncode([]), 200)));
}

void main() {
  testWidgets('the microphone is on only while the tuner shows',
      (tester) async {
    final api = await makeApi();
    final metronome = MetronomeController(api.prefs, SilentEngine());
    final tuner = TunerController(api, SilentMicrophone());
    final tools = PracticeTools(metronome, tuner);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        key: tools.scaffold,
        appBar: AppBar(actions: tools.buttons()),
        endDrawer: tools.drawer,
        onEndDrawerChanged: tools.drawerChanged,
      ),
    ));

    await tester.tap(find.byTooltip('Metronome'));
    await tester.pumpAndSettle();
    expect(find.text('Tap tempo'), findsOneWidget);
    expect(tuner.listening, isFalse);

    tools.openTuner(); // as the T key does with the metronome open
    await tester.pumpAndSettle();
    expect(find.text('Play a string'), findsOneWidget);
    expect(tuner.listening, isTrue);

    tools.openMetronome();
    await tester.pumpAndSettle();
    expect(tuner.listening, isFalse);

    tools.openTuner();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(tuner.listening, isFalse);

    await tester.pumpWidget(const SizedBox());
    tools.dispose();
    metronome.dispose();
    tuner.dispose();
  });

  for (final (name, width) in [('phone', 360.0), ('desktop', 1280.0)]) {
    testWidgets('the library has both buttons on a $name', (tester) async {
      tester.view.physicalSize = Size(width, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = await makeApi();
      await tester.pumpWidget(MaterialApp(home: LibraryScreen(api: api)));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Tuner'), findsOneWidget);
      await tester.tap(find.byTooltip('Metronome'));
      await tester.pumpAndSettle();
      expect(find.text('Tap tempo'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      // On a phone these two are in the menu instead.
      expect(find.byTooltip('Refresh'),
          width < 600 ? findsNothing : findsOneWidget);
    });
  }
}
