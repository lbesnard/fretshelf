import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'api.dart';
import 'models.dart';

/// Lessons saved on the device. The index lives in preferences, so it
/// survives app updates just like the files do.
class Offline {
  Offline(this.api);

  final Api api;
  static const _prefix = 'offline.';

  bool get supported => true;

  Set<String> get lessonIds => api.prefs
      .getKeys()
      .where((k) => k.startsWith(_prefix))
      .map((k) => k.substring(_prefix.length))
      .toSet();

  Map<String, dynamic>? _entry(String id) {
    final raw = api.prefs.getString('$_prefix$id');
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  Lesson? lesson(String id) {
    final entry = _entry(id);
    return entry == null
        ? null
        : Lesson.fromJson(entry['lesson'] as Map<String, dynamic>);
  }

  String? filePath(String lessonId, String itemId) {
    final path = (_entry(lessonId)?['files'] as Map?)?[itemId] as String?;
    return path != null && File(path).existsSync() ? path : null;
  }

  /// The saved cover picture, if the lesson is downloaded and had one.
  String? coverPath(String lessonId) {
    final path = _entry(lessonId)?['cover'] as String?;
    return path != null && File(path).existsSync() ? path : null;
  }

  /// Saves the cover of a downloaded lesson (also those downloaded before
  /// covers were kept). Needs the server; quietly does nothing without it.
  Future<void> ensureCover(String lessonId) async {
    final entry = _entry(lessonId);
    if (entry == null || coverPath(lessonId) != null || api.offlineMode) return;
    try {
      final response = await http.Client()
          .get(api.coverUri(lessonId))
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final folder = await _folder(lessonId);
        await folder.create(recursive: true);
        final file = File('${folder.path}/cover.jpg');
        await file.writeAsBytes(response.bodyBytes);
        entry['cover'] = file.path;
        await api.prefs.setString('$_prefix$lessonId', jsonEncode(entry));
      }
    } catch (_) {
      // Offline, or still being rendered: next time.
    }
  }

  Future<Directory> _folder(String lessonId) async {
    final root = await getApplicationDocumentsDirectory();
    return Directory('${root.path}/lessons/$lessonId');
  }

  /// [quality] ('720', '480' or '360') downloads smaller copies of the
  /// videos, converted by the server. Null keeps the originals.
  Future<void> download(Lesson lesson, void Function(String) onStatus,
      {String? quality}) async {
    final folder = await _folder(lesson.id);
    await folder.create(recursive: true);
    final files = <String, String>{};
    final wanted = lesson.items
        .where((i) => (i.isMedia && i.kind != 'dvd') || i.isDocument)
        .toList();
    for (var n = 0; n < wanted.length; n++) {
      final item = wanted[n];
      final step = '${n + 1}/${wanted.length}';
      var extension = item.path.split('.').last.toLowerCase();
      final smaller = item.kind == 'video' ? quality : null;
      if (item.isMedia) {
        var convert = smaller != null;
        var state = 'needed';
        if (!convert) {
          final info = await api.call('GET', '/items/${item.id}') as Map;
          convert = info['mode'] != 'direct';
          state = (info['status'] as Map)['state'] as String;
        }
        if (convert) {
          extension = 'mp4';
          final prepare = '/items/${item.id}/prepare'
              '${smaller == null ? '' : '?quality=$smaller'}';
          onStatus('Converting $step…');
          while (state != 'ready') {
            final status = await api.call('POST', prepare) as Map;
            state = status['state'] as String;
            if (state == 'failed') {
              throw ApiException(500, 'Could not convert ${item.title}');
            }
            if (state != 'ready') {
              onStatus('$step · ${conversionText(status)}');
              await Future<void>.delayed(const Duration(seconds: 5));
            }
          }
        }
      }
      final suffix = smaller == null ? '' : '-$smaller';
      final target = File('${folder.path}/${item.id}$suffix.$extension');
      if (!target.existsSync()) {
        onStatus('Downloading $step…');
        final partial = File('${target.path}.part');
        final response = await http.Client()
            .send(http.Request('GET', api.fileUri(item.id, quality: smaller)));
        if (response.statusCode != 200) {
          throw ApiException(response.statusCode, 'Download failed');
        }
        await response.stream.pipe(partial.openWrite());
        await partial.rename(target.path);
      }
      files[item.id] = target.path;
    }
    await api.prefs.setString(
      '$_prefix${lesson.id}',
      jsonEncode({'lesson': lesson.toJson(), 'files': files}),
    );
    await ensureCover(lesson.id);
  }

  Future<void> remove(String lessonId) async {
    final folder = await _folder(lessonId);
    if (folder.existsSync()) await folder.delete(recursive: true);
    await api.prefs.remove('$_prefix$lessonId');
  }

  ImageProvider fileImage(String path) => FileImage(File(path));

  VideoPlayerController fileController(String path) =>
      VideoPlayerController.file(File(path));
}
