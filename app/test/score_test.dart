import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fretshelf/api.dart';
import 'package:fretshelf/score.dart';
import 'package:fretshelf/widgets/score_pane.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

final layoutJson = {
  'bpm': 100.0,
  'duration': 4000.0,
  'pages': [
    {
      'width': 21000.0,
      'height': 10000.0,
      'systems': [
        {'y0': 1000.0, 'y1': 3000.0},
        {'y0': 5000.0, 'y1': 7000.0},
      ]
    }
  ],
  'cues': [
    {'ms': 0.0, 'page': 0, 'system': 0, 'x': 2000.0},
    {'ms': 1000.0, 'page': 0, 'system': 0, 'x': 8000.0},
    {'ms': 2000.0, 'page': 0, 'system': 1, 'x': 2000.0},
    {'ms': 3000.0, 'page': 0, 'system': 1, 'x': 9000.0},
  ],
};

class FakePlayer implements ScorePlayer {
  final calls = <String>[];
  final position = StreamController<Duration>.broadcast();
  final done = StreamController<void>.broadcast();
  @override
  Future<void> load(Uri url) async => calls.add('load ${url.queryParameters['instrument']}');
  @override
  Future<void> play() async => calls.add('play');
  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> seek(Duration to) async => calls.add('seek ${to.inMilliseconds}');
  @override
  Future<void> setSpeed(double speed) async => calls.add('speed ${speed.toStringAsFixed(2)}');
  @override
  Stream<Duration> get positions => position.stream;
  @override
  Stream<void> get finished => done.stream;
  @override
  Future<void> dispose() async {}
}

void main() {
  tabTests();
  final layout = ScoreLayout.fromJson(layoutJson);

  test('the cue is the last note that has started', () {
    expect(layout.cueAt(-1), isNull);
    expect(layout.cueAt(0)!.x, 2000);
    expect(layout.cueAt(999)!.ms, 0);
    expect(layout.cueAt(1000)!.x, 8000);
    expect(layout.cueAt(99999)!.ms, 3000);
  });

  test('tapping finds the nearest note on the nearest line', () {
    // Just below the second line, near its far end.
    final cue = layout.cueNear(0, 8500, 7500)!;
    expect(cue.ms, 3000);
    // Between the lines but closer to the first.
    expect(layout.cueNear(0, 7500, 3500)!.ms, 1000);
  });

  test('tempo changes the speed against the score\'s own', () {
    expect(layout.speed(100), 1);
    expect(layout.speed(50), 0.5);
  });

  group('score view', () {
    late FakePlayer player;
    late Api api;
    late List<String> asked;

    setUp(() async {
      player = FakePlayer();
      asked = [];
      SharedPreferences.setMockInitialValues({});
      api = Api(await SharedPreferences.getInstance(),
          client: MockClient((request) async {
        asked.add(request.url.path);
        return http.Response(jsonEncode(layoutJson), 200);
      }))
        ..server = 'http://test';
    });

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ScorePane(
                  api: api,
                  itemId: 'i1',
                  entry: ScoreEntry(2, 3, 'ready'),
                  player: player))));
      await tester.pumpAndSettle();
    }

    testWidgets('loads the music and plays it at the chosen tempo',
        (tester) async {
      await open(tester);
      expect(asked, ['/api/items/i1/score/layout']);
      expect(player.calls, ['load nylon', 'speed 1.00']);

      await tester.tap(find.byIcon(Icons.play_arrow));
      await tester.pump();
      expect(player.calls.last, 'play');
      expect(find.byIcon(Icons.pause), findsOneWidget);

      // Half speed: the player is told, and the clock shows twice as long.
      expect(find.textContaining('0:04'), findsOneWidget);
      final slider = tester.widget<Slider>(find.byType(Slider).last);
      slider.onChanged!(50);
      await tester.pump();
      expect(player.calls.last, 'speed 0.50');
      expect(find.textContaining('0:08'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.pause));
      await tester.pump();
      expect(player.calls.last, 'pause');
    });

    testWidgets('another instrument reloads the sound where it was',
        (tester) async {
      await open(tester);
      await tester.tap(find.text('Nylon guitar'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Piano').last);
      await tester.pumpAndSettle();
      expect(player.calls, containsAllInOrder(['load piano', 'seek 0']));
      expect(api.prefs.getString('score_instrument'), 'piano');
    });

    testWidgets('tapping the music jumps there', (tester) async {
      await open(tester);
      final page = find.byType(GestureDetector).first;
      final box = tester.getRect(page);
      // Bottom-right area of the picture: the last note of the second line.
      await tester.tapAt(Offset(box.left + box.width * 0.43, box.top + box.height * 0.6));
      await tester.pump();
      expect(player.calls.last, 'seek 3000');
    });

    testWidgets('says when the music cannot be loaded', (tester) async {
      api = Api(await SharedPreferences.getInstance(),
          client: MockClient((_) async => http.Response('{"error":"nope"}', 404)))
        ..server = 'http://test';
      await open(tester);
      expect(find.text('nope'), findsOneWidget);
    });
  });
}

void tabTests() {
  test('says how much of the tab came from the PDF', () {
    final entry = ScoreEntry.fromJson({
      'from': 2,
      'to': 3,
      'state': 'ready',
      'tab': true,
      'tab_found': 226,
      'tab_notes': 245,
    });
    expect(entry.tab, isTrue);
    expect([entry.tabFound, entry.tabNotes], [226, 245]);
    expect(ScoreEntry.fromJson({'from': 1, 'to': 1, 'state': 'ready'}).tab,
        isFalse);
  });
}
