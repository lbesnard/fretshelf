import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../api.dart';
import '../models.dart';
import '../offline.dart';

/// Plays one video or audio file, with chapters, speed and A–B looping.
class MediaPane extends StatefulWidget {
  const MediaPane({
    super.key,
    required this.api,
    required this.offline,
    required this.lessonId,
    required this.item,
    required this.autoPlay,
    required this.onFinished,
  });

  final Api api;
  final Offline offline;
  final String lessonId;
  final LessonItem item;
  final bool autoPlay;
  final VoidCallback onFinished;

  @override
  State<MediaPane> createState() => MediaPaneState();
}

class MediaPaneState extends State<MediaPane> {
  VideoPlayerController? _video;
  List<Chapter> _chapters = [];
  String? _status;
  Duration? _loopStart;
  Duration? _loopEnd;
  Timer? _saver;
  bool _finished = false;
  double _speed = 1;

  String get _itemPath => '/items/${widget.item.id}';

  @override
  void initState() {
    super.initState();
    _open();
    _saver = Timer.periodic(const Duration(seconds: 10), (_) => _save());
  }

  @override
  void dispose() {
    _saver?.cancel();
    _save();
    _video?.dispose();
    super.dispose();
  }

  void _save() {
    final video = _video;
    if (video == null || !video.value.isInitialized) return;
    final position = video.value.position;
    // Near the end counts as watched: start over next time.
    final done = video.value.duration - position < const Duration(seconds: 5);
    final seconds = done ? 0.0 : position.inMilliseconds / 1000;
    widget.item.progress = seconds;
    widget.api.call(
        'PUT', '$_itemPath/progress', {'position': seconds}).ignore();
  }

  Future<void> _open() async {
    if (widget.item.kind == 'dvd') {
      setState(() => _status =
          'This DVD has not been converted yet.\n\nOn the server, run:\nfretshelf convert-dvds /library --run\nthen rescan the library.');
      return;
    }
    try {
      final local =
          widget.offline.filePath(widget.lessonId, widget.item.id);
      if (local == null) await _waitUntilPlayable();
      if (!mounted) return;
      final video = local != null
          ? widget.offline.fileController(local)
          : VideoPlayerController.networkUrl(
              widget.api.fileUri(widget.item.id));
      await video.initialize();
      if (!mounted) {
        await video.dispose();
        return;
      }
      final resume = widget.item.progress ?? 0;
      if (resume > 0) {
        await video.seekTo(Duration(milliseconds: (resume * 1000).round()));
      }
      video.addListener(_onTick);
      setState(() {
        _video = video;
        _status = null;
      });
      // Browsers may refuse to autoplay; the play button still works.
      if (widget.autoPlay) await video.play();
      await _loadChapters();
    } catch (e) {
      if (mounted) setState(() => _status = 'Cannot play this file.\n$e');
    }
  }

  /// Old formats (AVI, DVD…) are converted by the server on first use.
  Future<void> _waitUntilPlayable() async {
    final info = await widget.api.call('GET', _itemPath) as Map;
    var status = info['status'] as Map;
    while (mounted && status['state'] != 'ready') {
      setState(() => _status =
          'Converting for playback…\nThis happens once and can take a few minutes.');
      status = await widget.api.call('POST', '$_itemPath/prepare') as Map;
      if (status['state'] == 'failed') {
        throw ApiException(500, '${status['error']}');
      }
      if (status['state'] != 'ready') {
        await Future<void>.delayed(const Duration(seconds: 3));
      }
    }
  }

  Future<void> _loadChapters() async {
    try {
      final info = await widget.api.call('GET', _itemPath) as Map;
      final all = [
        for (final c in [
          ...info['chapters'] as List,
          ...info['bookmarks'] as List,
        ])
          Chapter.fromJson(c as Map<String, dynamic>),
      ]..sort((a, b) => a.start.compareTo(b.start));
      if (mounted) setState(() => _chapters = all);
    } catch (_) {
      // Offline: playback works without chapters.
    }
  }

  void _onTick() {
    final value = _video!.value;
    final start = _loopStart;
    final end = _loopEnd;
    if (start != null && end != null && value.position >= end) {
      _video!.seekTo(start);
    }
    if (!_finished &&
        value.duration > Duration.zero &&
        value.position >= value.duration) {
      _finished = true;
      widget.onFinished();
    }
  }

  void togglePlay() {
    final video = _video;
    if (video == null) return;
    video.value.isPlaying ? video.pause() : video.play();
  }

  void skip(int seconds) {
    final video = _video;
    if (video == null) return;
    video.seekTo(video.value.position + Duration(seconds: seconds));
  }

  void _cycleLoop() {
    final now = _video!.value.position;
    setState(() {
      if (_loopStart == null) {
        _loopStart = now;
      } else if (_loopEnd == null && now > _loopStart!) {
        _loopEnd = now;
      } else {
        _loopStart = null;
        _loopEnd = null;
      }
    });
  }

  Future<void> _addBookmark() async {
    final at = _video!.value.position;
    final name = TextEditingController(text: 'At ${formatTime(at)}');
    final title = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New chapter'),
        content: TextField(
          controller: name,
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, name.text),
              child: const Text('Save')),
        ],
      ),
    );
    if (title == null) return;
    try {
      await widget.api.call('POST', '$_itemPath/bookmarks',
          {'start': at.inMilliseconds / 1000, 'title': title});
      await _loadChapters();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  void _showChapters() {
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.add),
            title: const Text('Add a chapter here'),
            onTap: () {
              Navigator.pop(context);
              _addBookmark();
            },
          ),
          for (final chapter in _chapters)
            ListTile(
              leading: Text(formatTime(
                  Duration(milliseconds: (chapter.start * 1000).round()))),
              title: Text(chapter.title),
              onTap: () {
                Navigator.pop(context);
                _video!.seekTo(
                    Duration(milliseconds: (chapter.start * 1000).round()));
              },
              trailing: chapter.bookmarkId == null
                  ? null
                  : IconButton(
                      tooltip: 'Delete chapter',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        Navigator.pop(context);
                        await widget.api.call(
                            'DELETE', '/bookmarks/${chapter.bookmarkId}');
                        await _loadChapters();
                      },
                    ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    if (video == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_status == null || _status!.startsWith('Converting'))
              const CircularProgressIndicator(),
            if (_status != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(_status!, textAlign: TextAlign.center),
              ),
          ],
        ),
      );
    }
    return Column(
      children: [
        Expanded(
          child: ColoredBox(
            color: Colors.black,
            child: Center(
              child: widget.item.kind == 'audio'
                  ? const Icon(Icons.music_note, size: 64, color: Colors.white54)
                  : AspectRatio(
                      aspectRatio: video.value.aspectRatio,
                      child: GestureDetector(
                          onTap: togglePlay, child: VideoPlayer(video)),
                    ),
            ),
          ),
        ),
        VideoProgressIndicator(video,
            allowScrubbing: true,
            padding: const EdgeInsets.symmetric(vertical: 8)),
        ValueListenableBuilder(
          valueListenable: video,
          builder: (context, value, _) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                IconButton(
                    tooltip: 'Back 10 seconds',
                    onPressed: () => skip(-10),
                    icon: const Icon(Icons.replay_10)),
                IconButton(
                    tooltip: 'Play / pause',
                    onPressed: togglePlay,
                    icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow)),
                IconButton(
                    tooltip: 'Forward 10 seconds',
                    onPressed: () => skip(10),
                    icon: const Icon(Icons.forward_10)),
                Text(
                    '${formatTime(value.position)} / ${formatTime(value.duration)}'),
                const SizedBox(width: 8),
                PopupMenuButton<double>(
                  tooltip: 'Speed',
                  onSelected: (s) {
                    setState(() => _speed = s);
                    video.setPlaybackSpeed(s);
                  },
                  itemBuilder: (_) => [
                    for (final s in [0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.25])
                      PopupMenuItem(value: s, child: Text('$s×')),
                  ],
                  child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text('$_speed×')),
                ),
                TextButton.icon(
                  onPressed: _cycleLoop,
                  icon: const Icon(Icons.repeat),
                  label: Text(_loopStart == null
                      ? 'Loop: set A'
                      : _loopEnd == null
                          ? 'Set B'
                          : 'Stop loop'),
                ),
                TextButton.icon(
                  onPressed: _showChapters,
                  icon: const Icon(Icons.list),
                  label: Text('Chapters (${_chapters.length})'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
