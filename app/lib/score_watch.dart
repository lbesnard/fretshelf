import 'dart:async';
import 'dart:convert';

import 'api.dart';
import 'score.dart';

/// Pages the server is turning into sheet music, that the user wants to hear
/// about. The server works on its own: this only remembers, across restarts of
/// the app, what to say when it is done.
class ScoreWatch {
  ScoreWatch(this.api);

  final Api api;

  static const _prefKey = 'score_watch';
  static bool _checking = false;

  /// By file, then by pages ("2-3"): the title to call it by.
  Map<String, Map<String, String>> _read() {
    final raw = api.prefs.getString(_prefKey);
    if (raw == null) return {};
    return {
      for (final file in (jsonDecode(raw) as Map).entries)
        file.key as String: Map<String, String>.from(file.value as Map),
    };
  }

  Future<void> _write(Map<String, Map<String, String>> watched) {
    watched.removeWhere((_, pages) => pages.isEmpty);
    return watched.isEmpty
        ? api.prefs.remove(_prefKey)
        : api.prefs.setString(_prefKey, jsonEncode(watched));
  }

  bool get isEmpty => !api.prefs.containsKey(_prefKey);

  static String _key(ScoreEntry e) => '${e.from}-${e.to}';

  /// The user is looking at this file's list: follow what is still being
  /// read, and say nothing about the rest, which they can see.
  Future<void> seen(String itemId, String title, List<ScoreEntry> entries) =>
      _write(_read()
        ..[itemId] = {
          for (final e in entries)
            if (e.busy) _key(e): title,
        });

  /// Asks the server how it is going. Returns what to tell the user.
  Future<List<String>> check() async {
    if (_checking || isEmpty || api.offlineMode) return [];
    _checking = true;
    final news = <String>[];
    try {
      for (final itemId in _read().keys) {
        final List<ScoreEntry> entries;
        try {
          final data = await api.call('GET', '/items/$itemId/score', null,
              const Duration(seconds: 8)) as Map<String, dynamic>;
          entries = ScoreInfo.fromJson(data).entries;
        } on ApiException catch (e) {
          // The file is gone. Anything else may be better next time.
          if (e.status == 404) await _write(_read()..remove(itemId));
          continue;
        } catch (_) {
          return news; // no connection: try again later
        }
        // Read again: the list may have been looked at in the meantime.
        final watched = _read();
        final pages = watched[itemId];
        if (pages == null) continue;
        final byKey = {for (final e in entries) _key(e): e};
        for (final MapEntry(:key, value: title) in {...pages}.entries) {
          final entry = byKey[key];
          if (entry != null && entry.busy) continue;
          pages.remove(key);
          final [from, to] = key.split('-').map(int.parse).toList();
          final name = '"$title", ${ScoreEntry(from, to, '').pages}';
          news.add(switch (entry?.state) {
            'ready' => 'Sheet music ready: $name. '
                'Open it with the music note button.',
            'failed' => 'Could not read the sheet music of $name',
            // An interrupted server, or a cleared cache.
            _ => 'The sheet music of $name was not finished. '
                'Start it again from the PDF.',
          });
        }
        await _write(watched);
      }
    } finally {
      _checking = false;
    }
    return news;
  }
}
