import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fretshelf/api.dart';
import 'package:fretshelf/fetcher.dart';
import 'package:fretshelf/models.dart';
import 'package:fretshelf/offline.dart';
import 'package:fretshelf/offline_io.dart' as io;
import 'package:fretshelf/screens/settings_screen.dart';
import 'package:fretshelf/widgets/media_pane.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Records what is opened; every video is 100 s long.
class FakePlayer extends VideoPlayerPlatform {
  final opened = <DataSource>[];
  final seeks = <Duration>[];
  var failing = false;
  var position = Duration.zero;

  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    opened.add(options.dataSource);
    return opened.length;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    // Without onCancel, disposing would wait outside the test's fake clock.
    final events = StreamController<VideoEvent>(onCancel: () async {});
    failing
        ? events.addError(PlatformException(code: 'broken', message: 'broken'))
        : events.add(VideoEvent(
            eventType: VideoEventType.initialized,
            duration: const Duration(seconds: 100),
            size: const Size(640, 480)));
    return events.stream;
  }

  @override
  Future<void> seekTo(int playerId, Duration to) async {
    position = to;
    seeks.add(to);
  }

  @override
  Future<Duration> getPosition(int playerId) async => position;
  @override
  Future<void> play(int playerId) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> dispose(int playerId) async {}
  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

class FakeFetcher implements Fetcher {
  bool? wifiOnly;
  @override
  bool get canWaitForWifi => true;
  @override
  Future<void> setWifiOnly(bool on) async => wifiOnly = on;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late FakePlayer player;

  setUp(() => VideoPlayerPlatform.instance = player = FakePlayer());

  Future<Api> api(Map<String, String>? qualities, {String? chosen}) async {
    SharedPreferences.setMockInitialValues(
        {'token': 't', if (chosen != null) 'stream_quality': chosen});
    return Api(await SharedPreferences.getInstance(),
        client: MockClient((_) async => http.Response(
            jsonEncode({
              'mode': 'direct',
              'status': {'state': 'ready'},
              'chapters': <Object>[],
              'bookmarks': <Object>[],
              if (qualities != null) 'qualities': qualities,
            }),
            200)))
      ..server = 'http://test';
  }

  Future<void> open(WidgetTester tester, Api api) async {
    final item = LessonItem.fromJson({
      'id': 'v', 'path': 'v.mp4', 'kind': 'video', 'title': 'V',
      'section': '', 'progress': 30.0, //
    });
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MediaPane(
                api: api,
                offline: Offline(api),
                lessonId: 'l',
                item: item,
                autoPlay: false,
                onFinished: () {}))));
    await tester.pump();
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) => tester.pumpWidget(const SizedBox());

  testWidgets('changing quality carries on from the same place',
      (tester) async {
    final a = await api({'720': 'original', '480': 'live', '360': 'file'});
    await open(tester, a);
    expect(player.opened.single.uri, contains('/items/v/file?'));
    expect(player.seeks, [const Duration(seconds: 30)]);

    await tester.ensureVisible(find.text('Original'));
    await tester.tap(find.text('Original'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('480p'));
    await tester.pumpAndSettle();
    expect(player.opened.last.uri, contains('/items/v/stream/480/index.m3u8'));
    expect(player.opened.last.formatHint, VideoFormat.hls);
    expect(player.seeks.last, const Duration(seconds: 30));
    expect(a.prefs.getString('stream_quality'), '480');
    await close(tester);
  });

  testWidgets('a copy already made is used, and a needless one is not',
      (tester) async {
    final qualities = {'720': 'original', '360': 'file'};
    await open(tester, await api(qualities, chosen: '360'));
    expect(player.opened.last.uri, contains('/file?token=t&quality=360'));
    await close(tester);
    await open(tester, await api(qualities, chosen: '720'));
    expect(player.opened.last.uri, isNot(contains('720')));
    await close(tester);
  });

  testWidgets('an older server plays the original', (tester) async {
    await open(tester, await api(null, chosen: '480'));
    expect(player.opened.single.uri, isNot(contains('480')));
    expect(find.byTooltip('Quality'), findsNothing);
    await close(tester);
  });

  testWidgets('if the small one fails, the original is a tap away',
      (tester) async {
    player.failing = true;
    await open(tester, await api({'480': 'live'}, chosen: '480'));
    await tester.pump();
    player.failing = false;
    await tester.tap(find.text('Play the original'));
    await tester.pumpAndSettle();
    expect(player.opened.last.uri, contains('/items/v/file?'));
    expect(player.seeks.last, const Duration(seconds: 30));
    await close(tester);
  });

  testWidgets('downloads can be kept to Wi-Fi', (tester) async {
    final a = await api(null);
    final fetcher = FakeFetcher();
    final dynamic offline = io.Offline(a, fetcher: fetcher);
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(offline: offline)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download on Wi-Fi only'));
    await tester.pumpAndSettle();
    expect(fetcher.wifiOnly, isTrue);
    expect(offline.wifiOnly, isTrue);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);
  });
}
