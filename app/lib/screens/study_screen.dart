import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../fullscreen.dart';
import '../models.dart';
import '../offline.dart';
import '../widgets/document_pane.dart';
import '../widgets/media_pane.dart';
import '../widgets/split_view.dart';
import '../widgets/theme_button.dart';

class StudyScreen extends StatefulWidget {
  const StudyScreen({
    super.key,
    required this.api,
    required this.offline,
    required this.lesson,
  });

  final Api api;
  final Offline offline;
  final Lesson lesson;

  @override
  State<StudyScreen> createState() => _StudyScreenState();
}

class _StudyScreenState extends State<StudyScreen> {
  final _player = GlobalKey<MediaPaneState>();
  final _viewer = GlobalKey<DocumentPaneState>();
  late final void Function() _stopListening;
  bool _fullscreen = false;
  late final List<LessonItem> _media = widget.lesson.media;
  late final List<LessonItem> _documents = widget.lesson.documents;
  late ViewMode _mode;
  int _track = 0;
  int _document = 0;
  bool _autoPlay = false;
  String? _downloading;

  @override
  void initState() {
    super.initState();
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    final portrait = view.physicalSize.height > view.physicalSize.width;
    final saved = widget.api.prefs.getInt('view_mode') ??
        (portrait ? ViewMode.stacked : ViewMode.sideBySide).index;
    _mode = _media.isEmpty
        ? ViewMode.document
        : _documents.isEmpty
            ? ViewMode.video
            : ViewMode.values[saved.clamp(0, ViewMode.values.length - 1)];
    // Resume at the last part that was started.
    final started =
        _media.lastIndexWhere((i) => (i.progress ?? 0) > 0);
    if (started >= 0) _track = started;
    _stopListening = listenFullscreenExit(() {
      if (mounted) setState(() => _fullscreen = false);
    });
  }

  @override
  void dispose() {
    _stopListening();
    if (_fullscreen) setFullscreen(false);
    super.dispose();
  }

  void _toggleFullscreen() {
    setState(() => _fullscreen = !_fullscreen);
    setFullscreen(_fullscreen);
  }

  /// Arrow keys turn pages, or skip the video when only the video is shown.
  void _arrow(int direction) {
    if (_mode == ViewMode.video) {
      _player.currentState?.skip(5 * direction);
    } else if (direction < 0) {
      _viewer.currentState?.previousPage();
    } else {
      _viewer.currentState?.nextPage();
    }
  }

  void _setMode(ViewMode mode) {
    setState(() => _mode = mode);
    widget.api.prefs.setInt('view_mode', mode.index);
  }

  /// Flip between video and tab; from a split view, go to the tab.
  void _swap() => _setMode(
      _mode == ViewMode.document ? ViewMode.video : ViewMode.document);

  void _play(int track) => setState(() {
        _track = track;
        _autoPlay = true;
      });

  void _message(String text) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text)));

  Future<void> _toggleFavourite() async {
    final lesson = widget.lesson;
    final wanted = !lesson.favourite;
    try {
      await widget.api
          .call(wanted ? 'PUT' : 'DELETE', '/favourites/${lesson.id}');
      if (mounted) setState(() => lesson.favourite = wanted);
    } catch (_) {
      if (mounted) _message('Could not save favourite');
    }
  }

  Future<void> _toggleDownload() async {
    final id = widget.lesson.id;
    if (widget.offline.lessonIds.contains(id)) {
      await widget.offline.remove(id);
      if (mounted) setState(() {});
      return;
    }
    try {
      await widget.offline.download(widget.lesson, (status) {
        if (mounted) setState(() => _downloading = status);
      });
      if (mounted) _message('Saved for offline use');
    } catch (e) {
      if (mounted) _message('Download failed: $e');
    } finally {
      if (mounted) setState(() => _downloading = null);
    }
  }

  void _showFiles() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) {
        Widget tile(LessonItem item, IconData icon, bool selected,
                VoidCallback onTap) =>
            ListTile(
              leading: Icon(icon),
              title: Text(item.label),
              selected: selected,
              onTap: () {
                Navigator.pop(context);
                onTap();
              },
            );
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          builder: (context, controller) => ListView(
            controller: controller,
            children: [
              for (final (n, item) in _media.indexed)
                tile(
                    item,
                    item.kind == 'audio'
                        ? Icons.audiotrack
                        : Icons.movie_outlined,
                    n == _track,
                    () => _play(n)),
              if (_documents.isNotEmpty) const Divider(),
              for (final (n, item) in _documents.indexed)
                tile(item, Icons.description_outlined, n == _document, () {
                  setState(() => _document = n);
                  if (_mode == ViewMode.video) _setMode(ViewMode.document);
                }),
              if (widget.lesson.others.isNotEmpty) const Divider(),
              for (final item in widget.lesson.others)
                tile(item, Icons.download_outlined, false, () {
                  launchUrl(widget.api.fileUri(item.id, download: true),
                      mode: LaunchMode.externalApplication);
                }),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final lesson = widget.lesson;
    final downloaded = widget.offline.lessonIds.contains(lesson.id);
    final media = _media.isEmpty
        ? const Center(child: Text('No video or audio in this lesson'))
        : MediaPane(
            key: _player,
            api: widget.api,
            offline: widget.offline,
            lessonId: lesson.id,
            item: _media[_track],
            autoPlay: _autoPlay,
            onFinished: () {
              if (_track + 1 < _media.length) _play(_track + 1);
            },
          );
    final document = _documents.isEmpty
        ? const Center(child: Text('No PDF in this lesson'))
        // A new file means a new viewer, while the GlobalKey still reaches it.
        : KeyedSubtree(
            key: ValueKey(_documents[_document].id),
            child: DocumentPane(
              key: _viewer,
              api: widget.api,
              offline: widget.offline,
              lessonId: lesson.id,
              item: _documents[_document],
              onPreviousDocument: _document > 0
                  ? () => setState(() => _document--)
                  : null,
              onNextDocument: _document + 1 < _documents.length
                  ? () => setState(() => _document++)
                  : null,
            ),
          );
    // A new file means a new player, while the GlobalKey still reaches it.
    final player = KeyedSubtree(
      key: ValueKey(_media.isEmpty ? '' : _media[_track].id),
      child: media,
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS): _swap,
        const SingleActivator(LogicalKeyboardKey.space): () =>
            _player.currentState?.togglePlay(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _arrow(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _arrow(1),
        const SingleActivator(LogicalKeyboardKey.keyJ): () =>
            _player.currentState?.skip(-5),
        const SingleActivator(LogicalKeyboardKey.keyL): () =>
            _player.currentState?.skip(5),
        const SingleActivator(LogicalKeyboardKey.keyF): _toggleFullscreen,
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_fullscreen) _toggleFullscreen();
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: _fullscreen ? null : AppBar(
            title: Text(lesson.title),
            actions: [
              ThemeButton(api: widget.api),
              IconButton(
                tooltip: 'Favourite',
                onPressed: _toggleFavourite,
                icon: Icon(
                    lesson.favourite ? Icons.favorite : Icons.favorite_border),
                color: lesson.favourite ? Colors.redAccent : null,
              ),
              if (widget.offline.supported)
                IconButton(
                  tooltip: downloaded ? 'Remove download' : 'Download',
                  onPressed: _downloading == null ? _toggleDownload : null,
                  icon: Icon(downloaded
                      ? Icons.download_done
                      : Icons.download_outlined),
                ),
              IconButton(
                  tooltip: 'All files',
                  onPressed: _showFiles,
                  icon: const Icon(Icons.folder_open)),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                if (_downloading != null)
                  Column(children: [
                    const LinearProgressIndicator(),
                    Text(_downloading!),
                  ]),
                Expanded(
                  child: SplitView(mode: _mode, first: player, second: document),
                ),
                Padding(
                  padding: const EdgeInsets.all(4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_media.length > 1)
                        IconButton(
                          tooltip: 'Previous part',
                          onPressed:
                              _track > 0 ? () => _play(_track - 1) : null,
                          icon: const Icon(Icons.skip_previous),
                        ),
                      SegmentedButton<ViewMode>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(
                              value: ViewMode.video,
                              icon: Icon(Icons.movie_outlined),
                              tooltip: 'Video only'),
                          ButtonSegment(
                              value: ViewMode.document,
                              icon: Icon(Icons.description_outlined),
                              tooltip: 'PDF only'),
                          ButtonSegment(
                              value: ViewMode.sideBySide,
                              icon: Icon(Icons.vertical_split),
                              tooltip: 'Side by side'),
                          ButtonSegment(
                              value: ViewMode.stacked,
                              icon: Icon(Icons.horizontal_split),
                              tooltip: 'Top and bottom'),
                        ],
                        selected: {_mode},
                        onSelectionChanged: (s) => _setMode(s.first),
                      ),
                      if (_media.length > 1)
                        IconButton(
                          tooltip: 'Next part',
                          onPressed: _track + 1 < _media.length
                              ? () => _play(_track + 1)
                              : null,
                          icon: const Icon(Icons.skip_next),
                        ),
                      IconButton(
                        tooltip: _fullscreen
                            ? 'Exit full screen (F)'
                            : 'Full screen (F)',
                        onPressed: _toggleFullscreen,
                        icon: Icon(_fullscreen
                            ? Icons.fullscreen_exit
                            : Icons.fullscreen),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
