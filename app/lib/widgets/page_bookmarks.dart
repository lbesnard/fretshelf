import 'package:flutter/material.dart';

import '../api.dart';
import '../models.dart';

/// Asks for a short name. Returns null if cancelled.
Future<String?> askName(BuildContext context,
    {required String title,
    String initial = '',
    String? hint,
    String action = 'Save',
    TextInputType? keyboard}) {
  final name = TextEditingController(text: initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: name,
        autofocus: true,
        keyboardType: keyboard,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(context, name.text),
            child: Text(action)),
      ],
    ),
  );
}

/// The user's bookmarks in one PDF. A bookmark's `start` is its page number.
class PageBookmarks {
  PageBookmarks(this.api, this.itemId, this.onChanged);

  final Api api;
  final String itemId;
  final VoidCallback onChanged;
  List<Chapter> all = [];

  bool has(int page) => all.any((b) => b.start.round() == page);

  Future<void> load() async {
    try {
      final info = await api.call('GET', '/items/$itemId') as Map;
      all = [
        for (final b in info['bookmarks'] as List)
          Chapter.fromJson(b as Map<String, dynamic>),
      ];
      onChanged();
    } catch (_) {
      // Offline: the PDF works without bookmarks.
    }
  }

  Future<void> _change(
      BuildContext context, Future<dynamic> Function() request) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await request();
      await load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  /// Asks for an optional name, then bookmarks [page].
  Future<void> add(BuildContext context, int page) async {
    final name = await askName(context,
        title: 'Bookmark page $page', hint: 'Name (optional)');
    if (name == null || !context.mounted) return;
    await _change(
        context,
        () => api.call('POST', '/items/$itemId/bookmarks', {
              'start': page,
              'title': name.trim().isEmpty ? 'Page $page' : name.trim(),
            }));
  }

  void show(BuildContext context, int page, ValueChanged<int> onGo) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.add),
            title: Text('Bookmark page $page (B)'),
            onTap: () {
              Navigator.pop(sheet);
              add(context, page);
            },
          ),
          for (final mark in all)
            ListTile(
              leading: Text('p. ${mark.start.round()}'),
              title: Text(mark.title),
              onTap: () {
                Navigator.pop(sheet);
                onGo(mark.start.round());
              },
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Rename bookmark',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () async {
                      Navigator.pop(sheet);
                      final name = await askName(context,
                          title: 'Rename bookmark', initial: mark.title);
                      if (name == null ||
                          name.trim().isEmpty ||
                          !context.mounted) {
                        return;
                      }
                      await _change(
                          context,
                          () => api.call('PUT', '/bookmarks/${mark.bookmarkId}',
                              {'title': name.trim()}));
                    },
                  ),
                  IconButton(
                    tooltip: 'Delete bookmark',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () {
                      Navigator.pop(sheet);
                      _change(
                          context,
                          () => api.call(
                              'DELETE', '/bookmarks/${mark.bookmarkId}'));
                    },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
