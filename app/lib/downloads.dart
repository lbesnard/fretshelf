import 'package:flutter/material.dart';

import 'models.dart';
import 'offline.dart';

/// For messages that must show up whichever screen is open.
final messengerKey = GlobalKey<ScaffoldMessengerState>();

/// True if the user really wants the copy on this device deleted.
Future<bool> confirmRemoveDownload(BuildContext context, String title) async {
  final remove = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Remove download?'),
      content: Text('The copy of "$title" on this device will be deleted. '
          'The lesson stays on your server.'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep')),
        FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove')),
      ],
    ),
  );
  return remove ?? false;
}

/// Downloads in progress. They belong to the app, not to a screen, so they
/// carry on when you leave the lesson.
class Downloads extends ChangeNotifier {
  Downloads(this.offline);

  final Offline offline;
  final _active = <String, String>{};

  /// What the lesson's download is doing, or null if it is not downloading.
  String? status(String lessonId) => _active[lessonId];

  Future<void> start(Lesson lesson, {String? quality}) async {
    final id = lesson.id;
    if (_active.containsKey(id)) return;
    _set(id, 'Starting download…');
    try {
      await offline.download(lesson, (status) => _set(id, status),
          quality: quality);
      _message('Saved "${lesson.title}" for offline use');
    } catch (e) {
      _message('Download of "${lesson.title}" failed: $e');
    } finally {
      _active.remove(id);
      notifyListeners();
    }
  }

  void _set(String id, String status) {
    _active[id] = status;
    notifyListeners();
  }

  void _message(String text) =>
      messengerKey.currentState?.showSnackBar(SnackBar(content: Text(text)));
}
