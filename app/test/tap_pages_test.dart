import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fretshelf/api.dart';
import 'package:fretshelf/models.dart';
import 'package:fretshelf/offline.dart';
import 'package:fretshelf/widgets/document_pane.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A PDF of blank pages.
String blankPdf(int pages) {
  final objects = [
    '<</Type/Catalog/Pages 2 0 R>>',
    '<</Type/Pages/Count $pages/Kids[${[
      for (var i = 0; i < pages; i++) '${i + 3} 0 R'
    ].join(' ')}]>>',
    for (var i = 0; i < pages; i++)
      '<</Type/Page/Parent 2 0 R/MediaBox[0 0 600 800]>>',
  ];
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final (i, object) in objects.indexed) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj$object endobj\n');
  }
  final xref = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    out.write('${'$offset'.padLeft(10, '0')} 00000 n \n');
  }
  out.write('trailer<</Size ${objects.length + 1}/Root 1 0 R>>\n'
      'startxref\n$xref\n%%EOF');
  return out.toString();
}

void main() {
  late Directory folder;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
    // Built by `flutter test`, but the viewer does not look there by itself.
    Pdfrx.pdfiumModulePath = Directory('build/native_assets')
        .listSync(recursive: true)
        .whereType<File>()
        .firstWhere((f) => f.path.contains('libpdfium'))
        .absolute
        .path;
    // Start the reader here, where the clock is real.
    await pdfrxFlutterInitialize();
    await PdfDocument.openData(utf8.encode(blankPdf(1)));
  });

  setUp(() => folder = Directory.systemTemp.createTempSync('tap_pages'));
  tearDown(() => folder.deleteSync(recursive: true));

  /// Shows a five-page PDF, 600 wide, open at page 2.
  Future<void> open(WidgetTester tester, {VoidCallback? onNext}) async {
    tester.view.physicalSize = const Size(600, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final file = File('${folder.path}/tab.pdf')
      ..writeAsStringSync(blankPdf(5));
    final lesson = {
      'id': 'l',
      'title': 'T',
      'items': [
        {'id': 'p', 'path': 'tab.pdf', 'kind': 'pdf', 'title': 'Tab'}
      ],
    };
    SharedPreferences.setMockInitialValues({
      'offline.l': jsonEncode({
        'lesson': lesson,
        'files': {'p': file.path},
      }),
    });
    final api = Api(await SharedPreferences.getInstance(),
        client: MockClient((_) async => http.Response('{}', 200)))
      ..server = 'http://test';
    final offline = Offline(api);
    expect(offline.filePath('l', 'p'), file.path);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DocumentPane(
                api: api,
                offline: offline,
                lessonId: 'l',
                lessonTitle: 'T',
                item: LessonItem(
                    id: 'p',
                    path: 'tab.pdf',
                    kind: 'pdf',
                    title: 'Tab',
                    section: '',
                    progress: 2),
                onNextDocument: onNext,
                fullscreen: false,
                onFullscreen: () {}))));
    // The file is read outside the test's own clock.
    for (var i = 0; i < 100 && find.text('2 / 5').evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('2 / 5'), findsOneWidget);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  void testPdf(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        await body(tester);
        // The viewer keeps checking on its pages until it is gone.
        await tester.pumpWidget(const SizedBox());
        await settle(tester);
      });

  const left = Offset(100, 400);
  const middle = Offset(300, 400);
  const right = Offset(500, 400);

  testPdf('a tap on a side turns the page, the middle does not',
      (tester) async {
    await open(tester);
    await tester.tapAt(right);
    await tester.pump(); // at once, with no wait for a double tap
    expect(find.text('3 / 5'), findsOneWidget);
    await settle(tester);
    await tester.tapAt(middle);
    await settle(tester);
    expect(find.text('3 / 5'), findsOneWidget);
    await tester.tapAt(left);
    await settle(tester);
    expect(find.text('2 / 5'), findsOneWidget);
  });

  testPdf('quick taps each turn a page, then the next document opens',
      (tester) async {
    var next = 0;
    await open(tester, onNext: () => next++);
    for (var i = 0; i < 3; i++) {
      await tester.tapAt(right);
      await tester.pump(const Duration(milliseconds: 80));
    }
    await settle(tester);
    expect(find.text('5 / 5'), findsOneWidget);
    expect(next, 0);
    await tester.tapAt(right);
    await settle(tester);
    expect(next, 1);
  });

  testPdf('a swipe turns one page, whichever side it ends on',
      (tester) async {
    await open(tester);
    await tester.dragFrom(right, const Offset(-450, 0));
    await settle(tester);
    expect(find.text('3 / 5'), findsOneWidget);
  });

  testPdf('a long press, and the tap that closes its menu, turn nothing',
      (tester) async {
    await open(tester);
    final press = await tester.startGesture(right);
    await tester.pump(const Duration(milliseconds: 700));
    await press.up(timeStamp: const Duration(milliseconds: 700));
    await settle(tester);
    expect(find.text('2 / 5'), findsOneWidget);
    await tester.tapAt(right);
    await settle(tester);
    expect(find.text('2 / 5'), findsOneWidget);
    await tester.tapAt(right);
    await settle(tester);
    expect(find.text('3 / 5'), findsOneWidget);
  });

  testPdf('the toolbar buttons still turn one page', (tester) async {
    await open(tester);
    await tester.tap(find.byIcon(Icons.chevron_right));
    await settle(tester);
    expect(find.text('3 / 5'), findsOneWidget);
  });
}
