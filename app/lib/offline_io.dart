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

  /// Bytes the file takes on this device, or null if it is not downloaded.
  int? fileSize(String lessonId, String itemId) {
    final path = filePath(lessonId, itemId);
    return path == null ? null : File(path).lengthSync();
  }

  /// Bytes the whole lesson takes on this device.
  int lessonSize(String lessonId) {
    final entry = _entry(lessonId);
    if (entry == null) return 0;
    final paths = [
      ...(entry['files'] as Map? ?? const {}).values,
      if (entry['cover'] != null) entry['cover'],
    ];
    var total = 0;
    for (final path in paths) {
      final file = File(path as String);
      if (file.existsSync()) total += file.lengthSync();
    }
    return total;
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
        // Read again: files may have been added or deleted while we waited.
        final current = _entry(lessonId);
        if (current == null) return;
        current['cover'] = file.path;
        await api.prefs.setString('$_prefix$lessonId', jsonEncode(current));
      }
    } catch (_) {
      // Offline, or still being rendered: next time.
    }
  }

  static const _storageKey = 'offline_storage';

  /// Whether downloads go to the 'internal' storage (the default) or to
  /// 'external' storage, such as an SD card.
  String get storage =>
      api.prefs.getString(_storageKey) == 'external' ? 'external' : 'internal';

  Future<Directory> _internalRoot() => getApplicationDocumentsDirectory();

  /// App folder on external storage. Prefers a removable card to the
  /// device's shared storage. Null when the device has neither.
  Future<Directory?> externalRoot() async {
    try {
      final dirs = await getExternalStorageDirectories();
      if (dirs == null || dirs.isEmpty) return null;
      return dirs.length > 1 ? dirs.last : dirs.first;
    } catch (_) {
      return null;
    }
  }

  Future<Directory> _root() async {
    if (storage == 'external') {
      final external = await externalRoot();
      if (external != null) return external;
    }
    return _internalRoot();
  }

  Future<Directory> _folder(String lessonId) async {
    final root = await _root();
    return Directory('${root.path}/lessons/$lessonId');
  }

  /// Moves every downloaded lesson to [target] ('internal' or 'external')
  /// and makes it the place for new downloads. Nothing is deleted from the
  /// old place until the copy is complete, so a failure loses nothing.
  Future<void> moveStorage(String target, void Function(String) onStatus) async {
    if (target == storage) return;
    final from = await _root();
    final to = target == 'external' ? await externalRoot() : await _internalRoot();
    if (to == null) throw StateError('No external storage found');
    final source = Directory('${from.path}/lessons');
    final destination = Directory('${to.path}/lessons');
    if (source.path == destination.path) {
      await api.prefs.setString(_storageKey, target);
      return;
    }
    final ids = lessonIds.toList();
    final copied = <String>[];
    try {
      for (var n = 0; n < ids.length; n++) {
        onStatus('Moving lesson ${n + 1}/${ids.length}…');
        final old = Directory('${source.path}/${ids[n]}');
        if (!old.existsSync()) continue;
        await _copyFolder(old, Directory('${destination.path}/${ids[n]}'));
        copied.add(ids[n]);
      }
    } catch (_) {
      // Put things back as they were.
      for (final id in copied) {
        final partial = Directory('${destination.path}/$id');
        if (partial.existsSync()) await partial.delete(recursive: true);
      }
      rethrow;
    }
    // Point the saved lessons at their new files.
    for (final id in ids) {
      final entry = _entry(id);
      if (entry == null) continue;
      String? moved(String? path) => path != null &&
              path.startsWith('${source.path}/')
          ? '${destination.path}${path.substring(source.path.length)}'
          : path;
      final files = entry['files'] as Map?;
      if (files != null) {
        entry['files'] = {
          for (final e in files.entries) e.key: moved(e.value as String?),
        };
      }
      if (entry['cover'] != null) entry['cover'] = moved(entry['cover'] as String?);
      await api.prefs.setString('$_prefix$id', jsonEncode(entry));
    }
    await api.prefs.setString(_storageKey, target);
    onStatus('Cleaning up…');
    for (final id in copied) {
      final old = Directory('${source.path}/$id');
      if (old.existsSync()) await old.delete(recursive: true);
    }
  }

  Future<void> _copyFolder(Directory from, Directory to) async {
    await to.create(recursive: true);
    await for (final entity in from.list(followLinks: false)) {
      final name = entity.path.substring(from.path.length + 1);
      if (entity is File) {
        final partial = File('${to.path}/$name.moving');
        await entity.copy(partial.path);
        await partial.rename('${to.path}/$name');
      } else if (entity is Directory) {
        await _copyFolder(entity, Directory('${to.path}/$name'));
      }
    }
  }

  /// Downloads the files of [lesson] that are not on the device yet, or only
  /// those of them whose id is in [only]. Files already saved are kept.
  ///
  /// [quality] ('720', '480' or '360') downloads smaller copies of the
  /// videos, converted by the server. Null keeps the originals.
  Future<void> download(Lesson lesson, void Function(String) onStatus,
      {String? quality, Set<String>? only}) async {
    final folder = await _folder(lesson.id);
    await folder.create(recursive: true);
    final wanted = lesson.items
        .where((i) =>
            i.isDownloadable &&
            (only == null || only.contains(i.id)) &&
            filePath(lesson.id, i.id) == null)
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
        await _withProgress(response,
                (percent) => onStatus('Downloading $step… $percent%'))
            .pipe(partial.openWrite());
        await partial.rename(target.path);
      }
      // Recorded file by file, so a failure later keeps what has arrived.
      await _record(lesson, item.id, target.path);
    }
    await ensureCover(lesson.id);
  }

  /// Passes the download through, reporting each new whole percent.
  Stream<List<int>> _withProgress(
      http.StreamedResponse response, void Function(int) onPercent) {
    final total = response.contentLength ?? 0;
    if (total <= 0) return response.stream;
    var received = 0;
    var shown = -1;
    return response.stream.map((chunk) {
      received += chunk.length;
      final percent = received * 100 ~/ total;
      if (percent != shown) onPercent(shown = percent);
      return chunk;
    });
  }

  Future<void> _record(Lesson lesson, String itemId, String path) async {
    final entry = _entry(lesson.id) ?? <String, dynamic>{};
    entry['lesson'] = lesson.toJson();
    entry['files'] = {...entry['files'] as Map? ?? const {}, itemId: path};
    await api.prefs.setString('$_prefix${lesson.id}', jsonEncode(entry));
  }

  /// Deletes some of a lesson's files from the device. Deleting the last one
  /// removes the lesson from the downloads altogether.
  Future<void> removeFiles(String lessonId, Set<String> itemIds) async {
    final entry = _entry(lessonId);
    if (entry == null) return;
    final files = Map<String, dynamic>.from(entry['files'] as Map? ?? const {});
    for (final id in itemIds) {
      final path = files[id] as String?;
      if (path != null && File(path).existsSync()) await File(path).delete();
      files.remove(id);
    }
    if (!files.values.any((path) => File(path as String).existsSync())) {
      return remove(lessonId);
    }
    entry['files'] = files;
    await api.prefs.setString('$_prefix$lessonId', jsonEncode(entry));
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
