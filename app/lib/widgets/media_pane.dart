import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../api.dart';
import '../hls.dart';
import '../sync_queue.dart';
import '../models.dart';
import '../offline.dart';
import 'page_bookmarks.dart' show askName;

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
  bool _converting = false;
  double? _converted; // 0 to 1, once the server knows
  Duration? _loopStart;
  Duration? _loopEnd;
  Timer? _saver;
  bool _finished = false;
  double _speed = 1;

  // How the server would send each smaller size of this video: 'file',
  // 'live' (converted while it plays) or 'original'. Empty: only one size.
  Map<String, String> _qualities = {};

  /// The size to stream videos in: 'original', or a height such as '480'.
  /// One choice for the whole app.
  String get _quality =>
      widget.api.prefs.getString('stream_quality') ?? 'original';

  // One volume for the whole app, remembered between lessons.
  late double _volume = widget.api.prefs.getDouble('volume') ?? 1;
  late bool _muted = widget.api.prefs.getBool('muted') ?? false;
  String? _notice; // shown briefly over the video
  Timer? _noticeTimer;
  bool _naming = false;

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
    _noticeTimer?.cancel();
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
    SyncQueue(widget.api).put('progress:${widget.item.id}', 'PUT',
        '$_itemPath/progress', {'position': seconds}).ignore();
  }

  /// [at] and [play] carry on from where another quality was.
  Future<void> _open({Duration? at, bool? play}) async {
    if (widget.item.kind == 'dvd') {
      setState(() => _status =
          'This DVD has not been converted yet.\n\nOn the server, run:\nfretshelf convert-dvds /library --run\nthen rescan the library.');
      return;
    }
    try {
      final local =
          widget.offline.filePath(widget.lessonId, widget.item.id);
      final video = local != null
          ? widget.offline.fileController(local)
          : await _stream();
      if (!mounted) return;
      try {
        await video.initialize();
      } catch (_) {
        await video.dispose();
        rethrow;
      }
      if (!mounted) {
        await video.dispose();
        return;
      }
      final resume = at ??
          Duration(milliseconds: ((widget.item.progress ?? 0) * 1000).round());
      if (resume > Duration.zero) await video.seekTo(resume);
      video.addListener(_onTick);
      await video.setVolume(_muted ? 0 : _volume);
      if (_speed != 1) await video.setPlaybackSpeed(_speed);
      setState(() {
        _video = video;
        _converting = false;
        _status = null;
      });
      // Browsers may refuse to autoplay; the play button still works.
      if (play ?? widget.autoPlay) await video.play();
      await _loadChapters();
    } catch (e) {
      if (mounted) {
        setState(() {
          _converting = false;
          _status = 'Cannot play this file.\n$e';
        });
      }
    }
  }

  /// The video from the server, in the size the user chose.
  Future<VideoPlayerController> _stream() async {
    final info = await widget.api.call('GET', _itemPath) as Map;
    // Older servers don't say, and only have the original.
    _qualities = Map<String, String>.from(info['qualities'] as Map? ?? {});
    final id = widget.item.id;
    switch (_qualities[_quality]) {
      case 'file':
        return VideoPlayerController.networkUrl(
            widget.api.fileUri(id, quality: _quality));
      case 'live' when canPlayHls:
        return VideoPlayerController.networkUrl(
            widget.api.streamUri(id, _quality),
            formatHint: VideoFormat.hls);
      case 'live':
        // This browser needs the whole file: have it ready for next time.
        widget.api
            .call('POST', '$_itemPath/prepare?quality=$_quality')
            .ignore();
        _flash('Original quality: the ${_quality}p copy is being made');
    }
    await _waitUntilPlayable(info);
    return VideoPlayerController.networkUrl(widget.api.fileUri(id));
  }

  Future<void> _setQuality(String quality) async {
    if (quality == _quality && _video != null) return;
    await widget.api.prefs.setString('stream_quality', quality);
    if (!mounted) return;
    final old = _video;
    old?.removeListener(_onTick);
    setState(() {
      _video = null;
      _status = null;
    });
    final value = old?.value;
    await old?.dispose();
    if (mounted) await _open(at: value?.position, play: value?.isPlaying);
  }

  /// Old formats (AVI, DVD…) are converted by the server on first use.
  Future<void> _waitUntilPlayable(Map info) async {
    var status = info['status'] as Map;
    while (mounted && status['state'] != 'ready') {
      setState(() {
        _converting = true;
        _converted = (status['progress'] as num?)?.toDouble();
        _status = '${conversionText(status)}\nThis only happens once.';
      });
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
      List<Chapter> read(String key) => [
            for (final c in info[key] as List)
              Chapter.fromJson(c as Map<String, dynamic>),
          ];
      final all = mergeChapters(read('chapters'), read('bookmarks'));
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

  static String _qualityName(String quality) =>
      quality == 'original' ? 'Original' : '${quality}p';

  void togglePlay() {
    final video = _video;
    if (video == null) return;
    video.value.isPlaying ? video.pause() : video.play();
  }

  void toggleMute() {
    // Unmuting at zero volume would stay silent.
    if (_muted && _volume == 0) _volume = 0.5;
    _applyVolume(muted: !_muted);
    _flash(_muted ? 'Muted  (M)' : 'Sound on  (M)');
  }

  void _applyVolume({double? volume, bool? muted}) {
    setState(() {
      _volume = volume ?? _volume;
      _muted = muted ?? _muted;
    });
    _video?.setVolume(_muted ? 0 : _volume);
    widget.api.prefs.setDouble('volume', _volume);
    widget.api.prefs.setBool('muted', _muted);
  }

  void _flash(String text) {
    _noticeTimer?.cancel();
    setState(() => _notice = text);
    _noticeTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _notice = null);
    });
  }

  void skip(int seconds) {
    final video = _video;
    if (video == null) return;
    video.seekTo(video.value.position + Duration(seconds: seconds));
  }

  double? _chapterFrom(Duration position, {required bool forward}) =>
      adjacentChapter(_chapters, position.inMilliseconds / 1000,
          forward: forward);

  Widget _chapterButton(Duration position, {required bool forward}) {
    final target = _chapterFrom(position, forward: forward);
    return IconButton(
      tooltip: forward ? 'Next chapter' : 'Previous chapter',
      onPressed: target == null
          ? null
          : () => _video!
              .seekTo(Duration(milliseconds: (target * 1000).round())),
      icon: Icon(forward
          ? Icons.keyboard_double_arrow_right
          : Icons.keyboard_double_arrow_left),
    );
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

  /// Adds a chapter at the current position. The video pauses while the
  /// name is typed; Enter on an empty box keeps the time as the name.
  Future<void> addChapter() async {
    final video = _video;
    if (video == null || _naming) return;
    _naming = true;
    final at = video.value.position;
    final wasPlaying = video.value.isPlaying;
    await video.pause();
    try {
      await _nameAndSave(at);
    } finally {
      _naming = false;
      if (mounted && wasPlaying) await video.play();
    }
  }

  Future<void> _nameAndSave(Duration at) async {
    if (!mounted) return;
    final fallback = 'At ${formatTime(at)}';
    final name = TextEditingController();
    final title = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('New chapter at ${formatTime(at)}'),
        content: TextField(
          controller: name,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Name (optional)'),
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
      await widget.api.call('POST', '$_itemPath/bookmarks', {
        'start': at.inMilliseconds / 1000,
        'title': title.trim().isEmpty ? fallback : title.trim(),
      });
      await _loadChapters();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  Future<void> _renameChapter(Chapter chapter) async {
    final title = await askName(context,
        title: 'Rename chapter', initial: chapter.title);
    if (title == null || title.trim().isEmpty) return;
    try {
      if (chapter.bookmarkId == null) {
        // The video file is never changed: the new name is saved as a chapter
        // of yours at the same moment.
        await widget.api.call('POST', '$_itemPath/bookmarks',
            {'start': chapter.start, 'title': title.trim()});
      } else {
        await widget.api.call(
            'PUT', '/bookmarks/${chapter.bookmarkId}', {'title': title.trim()});
      }
      await _loadChapters();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  /// Right-click or long-press on the video.
  Future<void> _showVideoMenu(Offset position) async {
    final screen = MediaQuery.sizeOf(context);
    // (chapter number, or -1 to add one; true to rename it)
    final choice = await showMenu<(int, bool)>(
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy,
          screen.width - position.dx, screen.height - position.dy),
      items: [
        PopupMenuItem(
          value: (-1, false),
          child: Text(
              'Add chapter at ${formatTime(_video!.value.position)}'),
        ),
        if (_chapters.isNotEmpty) const PopupMenuDivider(),
        for (final (n, chapter) in _chapters.indexed)
          PopupMenuItem(
            value: (n, false),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                      '${formatTime(Duration(milliseconds: (chapter.start * 1000).round()))}  ${chapter.title}',
                      overflow: TextOverflow.ellipsis),
                ),
                const SizedBox(width: 8),
                Builder(
                  builder: (menu) => IconButton(
                    tooltip: 'Rename chapter',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    onPressed: () => Navigator.pop(menu, (n, true)),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    if (choice == null || !mounted) return;
    final (n, rename) = choice;
    if (n < 0) {
      await addChapter();
    } else if (rename) {
      await _renameChapter(_chapters[n]);
    } else {
      await _video!.seekTo(
          Duration(milliseconds: (_chapters[n].start * 1000).round()));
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
              addChapter();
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
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Rename chapter',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () {
                      Navigator.pop(context);
                      _renameChapter(chapter);
                    },
                  ),
                  // The file's own chapters cannot be deleted.
                  if (chapter.bookmarkId != null)
                    IconButton(
                      tooltip: 'Delete chapter',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        Navigator.pop(context);
                        await widget.api.call(
                            'DELETE', '/bookmarks/${chapter.bookmarkId}');
                        await _loadChapters();
                      },
                    ),
                ],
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
            if (_status == null || _converting)
              CircularProgressIndicator(value: _converted),
            if (_status != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(_status!, textAlign: TextAlign.center),
              ),
            if (_status != null &&
                !_converting &&
                _qualities.containsKey(_quality))
              FilledButton(
                  onPressed: () => _setQuality('original'),
                  child: const Text('Play the original')),
          ],
        ),
      );
    }
    return Column(
      children: [
        Expanded(
          child: MouseRegion(
            // Keep the browser's own menu away from our right-click.
            onEnter: (_) {
              if (kIsWeb) BrowserContextMenu.disableContextMenu();
            },
            onExit: (_) {
              if (kIsWeb) BrowserContextMenu.enableContextMenu();
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: togglePlay,
              onSecondaryTapUp: (d) => _showVideoMenu(d.globalPosition),
              onLongPressStart: (d) => _showVideoMenu(d.globalPosition),
              child: ColoredBox(
                color: Colors.black,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Center(
                      child: widget.item.kind == 'audio'
                          ? const Icon(Icons.music_note,
                              size: 64, color: Colors.white54)
                          : AspectRatio(
                              aspectRatio: video.value.aspectRatio,
                              // The web video element would otherwise swallow
                              // clicks meant for the detector around it.
                              child: IgnorePointer(child: VideoPlayer(video)),
                            ),
                    ),
                    if (_notice != null)
                      Positioned(
                        top: 16,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 8),
                          decoration: BoxDecoration(
                              color: Colors.black87,
                              borderRadius: BorderRadius.circular(20)),
                          child: Text(_notice!,
                              style: const TextStyle(color: Colors.white)),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        VideoProgressIndicator(video,
            allowScrubbing: true,
            padding: const EdgeInsets.symmetric(vertical: 8)),
        LayoutBuilder(
          builder: (context, box) => IconButtonTheme(
            data: const IconButtonThemeData(
                style: ButtonStyle(visualDensity: VisualDensity.compact)),
            child: _controls(video, narrow: box.maxWidth < 800),
          ),
        ),
      ],
    );
  }

  /// The player bar. In a narrow pane, Loop and Chapters shrink to icons so
  /// everything stays visible; on a phone the bar can still be swiped.
  Widget _controls(VideoPlayerController video, {required bool narrow}) {
    Widget action(IconData icon, String label, String short,
            VoidCallback onPressed) =>
        narrow
            ? Tooltip(
                message: label,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                      minimumSize: const Size(40, 40),
                      padding: const EdgeInsets.symmetric(horizontal: 6)),
                  onPressed: onPressed,
                  icon: Icon(icon),
                  label: Text(short),
                ),
              )
            : TextButton.icon(
                onPressed: onPressed, icon: Icon(icon), label: Text(label));

    return ValueListenableBuilder(
          valueListenable: video,
          builder: (context, value, _) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _chapterButton(value.position, forward: false),
                IconButton(
                    tooltip: 'Back 10 seconds (H: 5 s)',
                    onPressed: () => skip(-10),
                    icon: const Icon(Icons.replay_10)),
                IconButton(
                    tooltip: 'Play / pause (Space)',
                    onPressed: togglePlay,
                    icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow)),
                IconButton(
                    tooltip: 'Forward 10 seconds (L: 5 s)',
                    onPressed: () => skip(10),
                    icon: const Icon(Icons.forward_10)),
                _chapterButton(value.position, forward: true),
                IconButton(
                    tooltip: _muted ? 'Unmute (M)' : 'Mute (M)',
                    onPressed: toggleMute,
                    icon: Icon(_muted || _volume == 0
                        ? Icons.volume_off
                        : _volume < 0.5
                            ? Icons.volume_down
                            : Icons.volume_up)),
                SizedBox(
                  width: narrow ? 72 : 110,
                  child: Slider(
                    value: _muted ? 0 : _volume,
                    onChanged: (v) => _applyVolume(volume: v, muted: false),
                  ),
                ),
                Text(
                    '${formatTime(value.position)} / ${formatTime(value.duration)}'),
                const SizedBox(width: 4),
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
                if (_qualities.isNotEmpty)
                  PopupMenuButton<String>(
                    tooltip: 'Quality',
                    initialValue: _quality,
                    onSelected: _setQuality,
                    itemBuilder: (_) => [
                      for (final q in ['original', ..._qualities.keys])
                        PopupMenuItem(value: q, child: Text(_qualityName(q))),
                    ],
                    child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(_qualityName(_quality))),
                  ),
                action(
                    Icons.repeat,
                    _loopStart == null
                        ? 'Loop: set A'
                        : _loopEnd == null
                            ? 'Set B'
                            : 'Stop loop',
                    _loopStart == null
                        ? ''
                        : _loopEnd == null
                            ? 'B?'
                            : 'on',
                    _cycleLoop),
                IconButton(
                    tooltip: 'Add chapter here (C)',
                    onPressed: addChapter,
                    icon: const Icon(Icons.bookmark_add_outlined)),
                action(Icons.list, 'Chapters (${_chapters.length})',
                    '${_chapters.length}', _showChapters),
              ],
            ),
          ),
    );
  }
}
