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

  Future<Directory> _folder(String lessonId) async {
    final root = await getApplicationDocumentsDirectory();
    return Directory('${root.path}/lessons/$lessonId');
  }

  Future<void> download(Lesson lesson, void Function(String) onStatus) async {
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
      if (item.isMedia) {
        final info = await api.call('GET', '/items/${item.id}') as Map;
        if (info['mode'] != 'direct') {
          extension = 'mp4';
          var state = (info['status'] as Map)['state'];
          while (state != 'ready') {
            onStatus('Converting $step…');
            final status =
                await api.call('POST', '/items/${item.id}/prepare') as Map;
            state = status['state'];
            if (state == 'failed') {
              throw ApiException(500, 'Could not convert ${item.title}');
            }
            if (state != 'ready') {
              await Future<void>.delayed(const Duration(seconds: 5));
            }
          }
        }
      }
      final target = File('${folder.path}/${item.id}.$extension');
      if (!target.existsSync()) {
        onStatus('Downloading $step…');
        final partial = File('${target.path}.part');
        final response = await http.Client()
            .send(http.Request('GET', api.fileUri(item.id)));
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
