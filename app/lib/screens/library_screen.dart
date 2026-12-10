import 'dart:convert';

import 'package:flutter/material.dart';

import '../api.dart';
import '../models.dart';
import '../offline.dart';
import '../widgets/theme_button.dart';
import 'folders_screen.dart';
import 'study_screen.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.api});

  final Api api;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  late final Offline _offline = Offline(widget.api);
  List<LessonSummary> _lessons = [];
  LibraryFilter _filter = LibraryFilter.all;
  String _query = '';
  String? _category;
  bool _loading = true;
  bool _isOffline = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    List<dynamic>? data;
    var offline = false;
    try {
      data = await widget.api.call('GET', '/lessons') as List;
      await widget.api.prefs.setString('library', jsonEncode(data));
    } catch (_) {
      offline = true;
      final cached = widget.api.prefs.getString('library');
      if (cached != null) data = jsonDecode(cached) as List;
    }
    if (!mounted) return;
    setState(() {
      _lessons = [
        for (final l in data ?? [])
          LessonSummary.fromJson(l as Map<String, dynamic>),
      ];
      _loading = false;
      _isOffline = offline;
      if (offline && _offline.supported) _filter = LibraryFilter.downloaded;
    });
  }

  void _message(String text) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text)));

  Future<void> _toggleFavourite(LessonSummary lesson) async {
    final wanted = !lesson.favourite;
    setState(() => lesson.favourite = wanted);
    try {
      await widget.api
          .call(wanted ? 'PUT' : 'DELETE', '/favourites/${lesson.id}');
    } catch (_) {
      if (!mounted) return;
      setState(() => lesson.favourite = !wanted);
      _message('Could not save favourite');
    }
  }

  Future<void> _open(LessonSummary summary) async {
    Lesson? lesson = _offline.lesson(summary.id);
    try {
      lesson = Lesson.fromJson(await widget.api
          .call('GET', '/lessons/${summary.id}') as Map<String, dynamic>);
    } catch (_) {
      // Fall back to the downloaded copy.
    }
    if (!mounted) return;
    if (lesson == null) {
      _message('This lesson is not available offline');
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) =>
          StudyScreen(api: widget.api, offline: _offline, lesson: lesson!),
    ));
    await _load();
  }

  Future<void> _rescan() async {
    _message('Scanning library…');
    try {
      final result = await widget.api.call('POST', '/scan') as Map;
      await _load();
      if (mounted) _message('Found ${result['lessons']} lessons');
    } catch (e) {
      if (mounted) _message('$e');
    }
  }

  IconData _icon(List<String> kinds) {
    if (kinds.contains('video') || kinds.contains('dvd')) {
      return Icons.smart_display_outlined;
    }
    if (kinds.contains('audio')) return Icons.headphones_outlined;
    return Icons.description_outlined;
  }

  /// The cover, or an icon while it loads and when there is none.
  Widget _cover(LessonSummary lesson) {
    final icon = Center(child: Icon(_icon(lesson.kinds)));
    return SizedBox(
      width: 40,
      height: 56,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: Image.network(
          widget.api.coverUri(lesson.id).toString(),
          fit: BoxFit.cover,
          frameBuilder: (_, image, frame, __) => frame == null ? icon : image,
          errorBuilder: (_, __, ___) => icon,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final categories = {for (final l in _lessons) l.category}
        .where((c) => c.isNotEmpty)
        .toList()
      ..sort();
    final shown = filterLessons(
      _lessons,
      query: _query,
      category: _category,
      filter: _filter,
      downloaded: _offline.lessonIds,
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(_isOffline ? 'FretShelf (offline)' : 'FretShelf'),
        actions: [
          ThemeButton(api: widget.api),
          IconButton(
              tooltip: 'Refresh',
              onPressed: _load,
              icon: const Icon(Icons.refresh)),
          PopupMenuButton<String>(
            onSelected: (choice) async {
              if (choice == 'logout') await widget.api.logout();
              if (choice == 'scan') await _rescan();
              if (choice == 'folders' && context.mounted) {
                await Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => FoldersScreen(api: widget.api)));
                await _load();
              }
            },
            itemBuilder: (_) => [
              if (widget.api.isAdmin) ...[
                const PopupMenuItem(
                    value: 'folders', child: Text('Organise folders')),
                const PopupMenuItem(
                    value: 'scan', child: Text('Rescan library')),
              ],
              PopupMenuItem(
                  value: 'logout',
                  child: Text('Log out ${widget.api.username}')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search artist, title…',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                for (final (filter, label) in [
                  (LibraryFilter.all, 'All'),
                  (LibraryFilter.favourites, 'Favourites'),
                  (LibraryFilter.recent, 'Recent'),
                  if (_offline.supported)
                    (LibraryFilter.downloaded, 'Downloaded'),
                ])
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(
                      label: Text(label),
                      selected: _filter == filter,
                      onSelected: (_) => setState(() => _filter = filter),
                    ),
                  ),
                const SizedBox(width: 12),
                DropdownButton<String?>(
                  value: categories.contains(_category) ? _category : null,
                  items: [
                    const DropdownMenuItem(child: Text('All categories')),
                    for (final c in categories)
                      DropdownMenuItem(
                          value: c, child: Text(c.replaceAll('_', ' '))),
                  ],
                  onChanged: (v) => setState(() => _category = v),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : shown.isEmpty
                    ? const Center(child: Text('No lessons here'))
                    : ListView.builder(
                        itemCount: shown.length,
                        itemBuilder: (context, index) {
                          final lesson = shown[index];
                          return ListTile(
                            leading: _cover(lesson),
                            title: Text(lesson.title),
                            subtitle: Text([
                              if (lesson.artist.isNotEmpty) lesson.artist,
                              lesson.category.replaceAll('_', ' '),
                            ].join(' · ')),
                            trailing: IconButton(
                              tooltip: 'Favourite',
                              icon: Icon(lesson.favourite
                                  ? Icons.favorite
                                  : Icons.favorite_border),
                              color: lesson.favourite ? Colors.redAccent : null,
                              onPressed: () => _toggleFavourite(lesson),
                            ),
                            onTap: () => _open(lesson),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
