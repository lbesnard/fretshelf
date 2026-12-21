import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../score.dart';

/// What the score view needs from a sound player, so tests can use their own.
abstract class ScorePlayer {
  Future<void> load(Uri url);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);
  Future<void> setSpeed(double speed);

  /// Where in the file it is, now and then.
  Stream<Duration> get positions;
  Stream<void> get finished;
  Future<void> dispose();
}

class AudioScorePlayer implements ScorePlayer {
  final _player = AudioPlayer();

  @override
  Future<void> load(Uri url) => _player.setSourceUrl(url.toString());
  @override
  Future<void> play() => _player.resume();
  @override
  Future<void> pause() => _player.pause();
  @override
  Future<void> seek(Duration to) => _player.seek(to);
  @override
  Future<void> setSpeed(double speed) => _player.setPlaybackRate(speed);
  @override
  Stream<Duration> get positions => _player.onPositionChanged;
  @override
  Stream<void> get finished => _player.onPlayerComplete;
  @override
  Future<void> dispose() => _player.dispose();
}

/// Sheet music read from a PDF, drawn as pictures, with a cursor that moves
/// as the notes play. Tap a bar to start from there.
class ScorePane extends StatefulWidget {
  const ScorePane({
    super.key,
    required this.api,
    required this.itemId,
    required this.entry,
    this.player,
  });

  final Api api;
  final String itemId;
  final ScoreEntry entry;
  final ScorePlayer? player;

  @override
  State<ScorePane> createState() => _ScorePaneState();
}

class _ScorePaneState extends State<ScorePane>
    with SingleTickerProviderStateMixin {
  late final ScorePlayer _player = widget.player ?? AudioScorePlayer();
  final _scroll = ScrollController();
  final _pageKeys = <int, GlobalKey>{};
  late final Ticker _ticker;
  final _cursor = ValueNotifier<Cue?>(null);

  ScoreLayout? _layout;
  String? _error;
  String _instrument = 'nylon';
  double _bpm = 100;
  bool _playing = false;
  bool _loadingSound = true;

  // The sound file's own clock, and when we last heard it.
  double _anchor = 0; // ms
  Duration _anchorAt = Duration.zero;
  double _ms = 0;
  StreamSubscription<Duration>? _positions;
  StreamSubscription<void>? _finished;

  ScoreEntry get _entry => widget.entry;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    final saved = widget.api.prefs.getString('score_instrument');
    if (scoreInstruments.containsKey(saved)) _instrument = saved!;
    _positions = _player.positions.listen((p) {
      _anchor = p.inMicroseconds / 1000;
      _anchorAt = _now;
    });
    _finished = _player.finished.listen((_) {
      if (!mounted) return;
      _ticker.stop();
      setState(() => _playing = false);
      _moveTo(0, seek: false);
    });
    _open();
  }

  final _wall = Stopwatch()..start();
  Duration get _now => _wall.elapsed;

  @override
  void dispose() {
    _positions?.cancel();
    _finished?.cancel();
    _ticker.dispose();
    _player.dispose();
    _scroll.dispose();
    _cursor.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    try {
      final data = await widget.api.call('GET',
          '/items/${widget.itemId}/score/layout?from=${_entry.from}&to=${_entry.to}');
      final layout = ScoreLayout.fromJson(data as Map<String, dynamic>);
      if (!mounted) return;
      setState(() {
        _layout = layout;
        _bpm = layout.bpm.roundToDouble();
      });
      await _loadSound();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _loadSound() async {
    setState(() => _loadingSound = true);
    try {
      await _player.load(widget.api.scoreUri(widget.itemId, 'audio',
          from: _entry.from,
          to: _entry.to,
          extra: {'instrument': _instrument}));
      await _player.setSpeed(_layout!.speed(_bpm));
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not make the sound: $e');
    }
    if (mounted) setState(() => _loadingSound = false);
  }

  void _tick(Duration _) {
    final layout = _layout;
    if (layout == null) return;
    // Between the player's reports, move at the speed it is going.
    final speed = layout.speed(_bpm);
    _moveTo(_anchor + (_now - _anchorAt).inMicroseconds / 1000 * speed,
        seek: false);
  }

  void _moveTo(double ms, {required bool seek}) {
    final layout = _layout;
    if (layout == null) return;
    _ms = ms.clamp(0, layout.duration + 500).toDouble();
    if (seek) {
      _anchor = _ms;
      _anchorAt = _now;
      _player.seek(Duration(microseconds: (_ms * 1000).round()));
    }
    final cue = layout.cueAt(_ms);
    if (cue != _cursor.value) {
      _cursor.value = cue;
      if (cue != null) _show(cue);
    }
    if (mounted && !_ticker.isActive) setState(() {});
  }

  /// Keeps the line being played in view.
  void _show(Cue cue) {
    final key = _pageKeys[cue.page];
    final layout = _layout!;
    if (key?.currentContext == null || !_scroll.hasClients) return;
    final box = key!.currentContext!.findRenderObject()! as RenderBox;
    final scrollBox = _scroll.position.context.storageContext
        .findRenderObject()! as RenderBox;
    final top = box.localToGlobal(Offset.zero, ancestor: scrollBox).dy;
    final k = box.size.width / layout.pages[cue.page].width;
    final system = layout.pages[cue.page].systems[cue.system];
    final from = top + system.y0 * k - 24;
    final to = top + system.y1 * k + 24;
    final view = scrollBox.size.height - 150; // room for the controls
    if (from < 0 || to > view) {
      _scroll.animateTo(
          (_scroll.offset + from - 16)
              .clamp(0, _scroll.position.maxScrollExtent),
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOut);
    }
  }

  Future<void> _toggle() async {
    if (_loadingSound || _layout == null) return;
    if (_playing) {
      await _player.pause();
      _ticker.stop();
    } else {
      if (_ms >= _layout!.duration) _moveTo(0, seek: true);
      await _player.play();
      _anchorAt = _now;
      _ticker.start();
    }
    if (mounted) setState(() => _playing = !_playing);
  }

  Future<void> _setBpm(double bpm) async {
    final layout = _layout!;
    // Keep the clock honest across the change.
    _anchor = _ms;
    _anchorAt = _now;
    setState(() => _bpm = bpm);
    await _player.setSpeed(layout.speed(bpm));
  }

  Future<void> _setInstrument(String name) async {
    widget.api.prefs.setString('score_instrument', name);
    final was = _playing;
    if (was) await _toggle();
    setState(() => _instrument = name);
    await _loadSound();
    await _player.seek(Duration(microseconds: (_ms * 1000).round()));
    if (was && mounted) await _toggle();
  }

  void _download() => launchUrl(
      widget.api.scoreUri(widget.itemId, 'musicxml',
          from: _entry.from, to: _entry.to, extra: {'download': '1'}),
      mode: LaunchMode.externalApplication);

  String _clock(double ms) {
    final s = (ms / 1000 / (_layout?.speed(_bpm) ?? 1)).round();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final layout = _layout;
    if (_error != null && layout == null) {
      return Center(
          child:
              Padding(padding: const EdgeInsets.all(24), child: Text(_error!)));
    }
    if (layout == null) return const Center(child: CircularProgressIndicator());
    return Stack(children: [
      Positioned.fill(
        child: ListView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(8, 56, 8, 150),
          children: [
            for (var i = 0; i < layout.pages.length; i++) _page(layout, i),
          ],
        ),
      ),
      Positioned(left: 8, right: 8, bottom: 8, child: _controls(layout)),
    ]);
  }

  Widget _page(ScoreLayout layout, int index) {
    final page = layout.pages[index];
    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth;
      final height = width * page.height / page.width;
      final k = width / page.width;
      return Padding(
        key: _pageKeys.putIfAbsent(index, GlobalKey.new),
        padding: const EdgeInsets.only(bottom: 8),
        child: SizedBox(
          width: width,
          height: height,
          child: GestureDetector(
            onTapUp: (d) {
              final cue = layout.cueNear(
                  index, d.localPosition.dx / k, d.localPosition.dy / k);
              if (cue != null) _moveTo(cue.ms, seek: true);
            },
            child: Stack(children: [
              Positioned.fill(
                child: Container(
                  color: Colors.white,
                  child: Image.network(
                    widget.api
                        .scoreUri(widget.itemId, 'page/${index + 1}',
                            from: _entry.from, to: _entry.to)
                        .toString(),
                    fit: BoxFit.fill,
                    errorBuilder: (_, __, ___) =>
                        const Center(child: Icon(Icons.broken_image)),
                  ),
                ),
              ),
              Positioned.fill(
                child: ValueListenableBuilder<Cue?>(
                  valueListenable: _cursor,
                  builder: (context, cue, _) => CustomPaint(
                      painter: _CursorPainter(
                          cue != null && cue.page == index
                              ? page.systems[cue.system]
                              : null,
                          cue?.x ?? 0,
                          k,
                          Theme.of(context).colorScheme.primary)),
                ),
              ),
            ]),
          ),
        ),
      );
    });
  }

  Widget _controls(ScoreLayout layout) {
    final theme = Theme.of(context);
    return Material(
      elevation: 3,
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.95),
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            IconButton.filled(
              tooltip: _playing ? 'Pause' : 'Play',
              onPressed: _loadingSound ? null : _toggle,
              icon: _loadingSound
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(_playing ? Icons.pause : Icons.play_arrow),
            ),
            Expanded(
              child: Slider(
                value: _ms.clamp(0, layout.duration).toDouble(),
                max: layout.duration <= 0 ? 1 : layout.duration,
                onChanged: (v) => _moveTo(v, seek: true),
              ),
            ),
            Text('${_clock(_ms)} / ${_clock(layout.duration)}'),
          ]),
          Row(children: [
            const Padding(
                padding: EdgeInsets.only(left: 8, right: 4),
                child: Icon(Icons.speed, size: 20)),
            Expanded(
              child: Slider(
                min: 30,
                max: 240,
                divisions: 210,
                value: _bpm.clamp(30, 240).toDouble(),
                label: '${_bpm.round()} bpm',
                onChanged: _setBpm,
              ),
            ),
            SizedBox(
                width: 58,
                child:
                    Text('${_bpm.round()} bpm', textAlign: TextAlign.center)),
            IconButton(
              tooltip: 'Original tempo (${layout.bpm.round()} bpm)',
              onPressed: () => _setBpm(layout.bpm.roundToDouble()),
              icon: const Icon(Icons.restart_alt),
            ),
            DropdownButton<String>(
              value: _instrument,
              underline: const SizedBox.shrink(),
              onChanged: (v) => v == null ? null : _setInstrument(v),
              items: [
                for (final e in scoreInstruments.entries)
                  DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
            ),
            IconButton(
              tooltip: 'Download the MusicXML file',
              onPressed: _download,
              icon: const Icon(Icons.download),
            ),
          ]),
        ]),
      ),
    );
  }
}

class _CursorPainter extends CustomPainter {
  _CursorPainter(this.system, this.x, this.scale, this.color);

  final ScoreSystem? system;
  final double x, scale;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = system;
    if (s == null) return;
    final pad = 140 * scale;
    final left = x * scale;
    canvas.drawRect(
        Rect.fromLTRB(left - 40 * scale, s.y0 * scale - pad, left + 40 * scale,
            s.y1 * scale + pad),
        Paint()..color = color.withValues(alpha: 0.28));
    canvas.drawLine(
        Offset(left, s.y0 * scale - pad),
        Offset(left, s.y1 * scale + pad),
        Paint()
          ..color = color
          ..strokeWidth = 2.5);
  }

  @override
  bool shouldRepaint(_CursorPainter old) =>
      old.system != system || old.x != x || old.scale != scale;
}
