import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fretshelf/api.dart';
import 'package:fretshelf/downloads.dart';
import 'package:fretshelf/score_watch.dart';
import 'package:fretshelf/screens/library_screen.dart';
import 'package:fretshelf/widgets/score_sheet.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Api api;
  late List<Map<String, Object>> scores;
  late bool reachable;

  setUp(() async {
    reachable = true;
    scores = [];
    SharedPreferences.setMockInitialValues({'server': 'http://x'});
    api = Api(await SharedPreferences.getInstance(),
        client: MockClient((request) async {
      if (!reachable) throw http.ClientException('no route');
      if (request.url.path == '/api/lessons') return http.Response('[]', 200);
      if (request.url.path == '/api/items/gone/score') {
        return http.Response('{"error":"No such file"}', 404);
      }
      if (request.method == 'POST') {
        final pages = jsonDecode(request.body) as Map;
        scores = [
          {'from': pages['from'], 'to': pages['to'], 'state': 'running'}
        ];
      }
      return http.Response(
          jsonEncode({'available': true, 'pages': 5, 'scores': scores}), 200);
    }));
  });

  Map<String, Object> page3(String state) =>
      {'from': 3, 'to': 3, 'state': state};

  Future<void> openSheet(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showScoreSheet(context,
                        api: api, itemId: 'i1', title: 'Blues', page: 3),
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> openLibrary(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        scaffoldMessengerKey: messengerKey, home: LibraryScreen(api: api)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  const leave = 'You can leave this page or close the app';

  testWidgets('says you can leave, and tells you elsewhere when it is ready',
      (tester) async {
    await openSheet(tester);
    expect(find.text(leave), findsNothing);
    await tester.tap(find.text('Read page 3'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(leave), findsOneWidget);

    await tester.pumpWidget(const SizedBox()); // leaves the page
    await openLibrary(tester);
    expect(find.byType(SnackBar), findsNothing);
    scores = [page3('ready')];
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(find.textContaining('Sheet music ready: "Blues", page 3'),
        findsOneWidget);
    expect(ScoreWatch(api).isEmpty, isTrue);
  });

  testWidgets('says nothing when you saw it finish', (tester) async {
    scores = [page3('running')];
    await openSheet(tester);
    expect(ScoreWatch(api).isEmpty, isFalse);
    scores = [page3('ready')];
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Ready to play'), findsOneWidget);
    expect(ScoreWatch(api).isEmpty, isTrue);
  });

  testWidgets('the list recovers from a lost connection', (tester) async {
    scores = [page3('running')];
    await openSheet(tester);
    reachable = false;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    reachable = true;
    scores = [page3('ready')];
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Ready to play'), findsOneWidget);
  });

  test('keeps waiting without a connection, and drops files that are gone',
      () async {
    await api.prefs.setString('score_watch',
        '{"i1":{"3-3":"Blues","4-5":"Blues"},"gone":{"1-1":"Old"}}');
    reachable = false;
    expect(await ScoreWatch(api).check(), isEmpty);
    expect(ScoreWatch(api).isEmpty, isFalse);

    reachable = true;
    scores = [page3('failed')];
    expect(await ScoreWatch(api).check(), [
      'Could not read the sheet music of "Blues", page 3',
      'The sheet music of "Blues", pages 4–5 was not finished. '
          'Start it again from the PDF.',
    ]);
    expect(ScoreWatch(api).isEmpty, isTrue);
  });
}
