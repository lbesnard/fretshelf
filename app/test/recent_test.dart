import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fretshelf/api.dart';
import 'package:fretshelf/screens/library_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _lesson(String id, {int? opened}) => {
      'id': id,
      'title': 'Lesson $id',
      'path': 'Folder/$id',
      'last_opened': opened,
      'items': <Object>[],
    };

void main() {
  late bool reachable;
  late List<String> sent;

  Future<void> pumpLibrary(WidgetTester tester,
      {Map<String, Object> prefs = const {}}) async {
    SharedPreferences.setMockInitialValues({'server': 'http://x', ...prefs});
    final api = Api(await SharedPreferences.getInstance(),
        client: MockClient((request) async {
      if (!reachable) throw http.ClientException('no route');
      final path = request.url.path;
      if (request.method == 'PUT') sent.add(path);
      final body = switch (path) {
        '/api/lessons' => [
            _lesson('a', opened: 100),
            _lesson('b', opened: 200),
            _lesson('c'),
          ],
        '/api/lessons/c' => _lesson('c'),
        _ => <String, Object>{},
      };
      return http.Response(jsonEncode(body), 200);
    }));
    await tester.pumpWidget(MaterialApp(home: LibraryScreen(api: api)));
    await tester.pumpAndSettle();
  }

  List<String> shown(WidgetTester tester) => [
        for (final text in tester.widgetList<Text>(find.byType(Text)))
          if (text.data?.startsWith('Lesson ') ?? false) text.data!,
      ];

  setUp(() {
    reachable = true;
    sent = [];
  });

  testWidgets('opening a lesson, and nothing more, records it', (tester) async {
    await pumpLibrary(tester);
    await tester.tap(find.text('Lesson c'));
    await tester.pumpAndSettle();
    expect(sent, ['/api/lessons/c/opened']);
  });

  testWidgets('recent is latest first, also in folder view', (tester) async {
    await pumpLibrary(tester, prefs: {'tree_view': true});
    await tester.tap(find.text('Recent'));
    await tester.pumpAndSettle();
    expect(shown(tester), ['Lesson b', 'Lesson a']);
  });

  testWidgets('offline, the list you picked stays and shows what you opened',
      (tester) async {
    reachable = false;
    await pumpLibrary(tester, prefs: {
      'library': jsonEncode([_lesson('a', opened: 100), _lesson('c')]),
      'sync_queue': jsonEncode([
        {
          'key': 'opened:c',
          'method': 'PUT',
          'path': '/lessons/c/opened',
          'body': {'at': 300},
        }
      ]),
    });
    await tester.tap(find.text('Recent'));
    await tester.pumpAndSettle();
    expect(shown(tester), ['Lesson c', 'Lesson a']);
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(shown(tester), ['Lesson c', 'Lesson a']);
  });
}
