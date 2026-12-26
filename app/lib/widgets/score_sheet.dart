import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../score.dart';
import '../score_watch.dart';

/// Lists what has been read from this file, and reads more. Closes with the
/// one to show, if any.
Future<ScoreEntry?> showScoreSheet(BuildContext context,
    {required Api api,
    required String itemId,
    required String title,
    required int page}) {
  return showModalBottomSheet<ScoreEntry>(
    context: context,
    isScrollControlled: true,
    builder: (_) =>
        _ScoreSheet(api: api, itemId: itemId, title: title, page: page),
  );
}

class _ScoreSheet extends StatefulWidget {
  const _ScoreSheet(
      {required this.api,
      required this.itemId,
      required this.title,
      required this.page});

  final Api api;
  final String itemId;
  final String title;
  final int page;

  @override
  State<_ScoreSheet> createState() => _ScoreSheetState();
}

class _ScoreSheetState extends State<_ScoreSheet> {
  ScoreInfo? _info;
  String? _error;
  Timer? _poll;

  String get _path => '/items/${widget.itemId}/score';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh([Future<dynamic>? change]) async {
    try {
      final data = await (change ?? widget.api.call('GET', _path));
      final info = ScoreInfo.fromJson(data as Map<String, dynamic>);
      // Closed while asking: still follow what was just started.
      if (!mounted && !info.entries.any((e) => e.busy)) return;
      ScoreWatch(widget.api).seen(widget.itemId, widget.title, info.entries);
      if (!mounted) return;
      setState(() {
        _info = info;
        _error = null;
      });
      _lookAgain();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
      // A lost connection comes back. A refused change has to stay readable.
      if (change == null) _lookAgain();
    }
  }

  /// Reading takes a while: keep looking until it is done.
  void _lookAgain() {
    _poll?.cancel();
    if (_info?.entries.any((e) => e.busy) ?? false) {
      _poll = Timer(const Duration(seconds: 3), _refresh);
    }
  }

  Future<void> _read(int from, int to) =>
      _refresh(widget.api.call('POST', _path, {'from': from, 'to': to}));

  Future<void> _forget(ScoreEntry e) =>
      _refresh(widget.api.call('DELETE', '$_path?from=${e.from}&to=${e.to}'));

  Future<void> _readRange() async {
    final total = _info?.pages ?? 1;
    final from = TextEditingController(text: '${widget.page}');
    final to =
        TextEditingController(text: '${(widget.page + 1).clamp(1, total)}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Read several pages'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('For a tune that runs over a few pages (up to 8). '
              'It takes about a minute a page.'),
          Row(children: [
            Expanded(
                child: TextField(
                    controller: from,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: 'From (1–$total)'))),
            const SizedBox(width: 16),
            Expanded(
                child: TextField(
                    controller: to,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: 'To (1–$total)'))),
          ]),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Read')),
        ],
      ),
    );
    final a = int.tryParse(from.text.trim());
    final b = int.tryParse(to.text.trim());
    if (ok == true && a != null && b != null) await _read(a, b);
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(
            title: Text('Sheet music'),
            subtitle: Text('The server reads the notes from the page, so you '
                'can play it back and follow along. It is a good guess, not '
                'perfect: check it against the page. If the PDF has its tab '
                'as text, the tab is read too.'),
          ),
          if (_error != null)
            ListTile(
                leading: const Icon(Icons.error_outline), title: Text(_error!)),
          if (info == null && _error == null)
            const Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator()),
          if (info != null && !info.available)
            const ListTile(
                leading: Icon(Icons.info_outline),
                title: Text('This server cannot read sheet music'),
                subtitle: Text('It needs the homr add-on installed.')),
          if (info != null && info.available) ...[
            for (final e in info.entries) _entry(e),
            if (info.entries.any((e) => e.busy))
              const ListTile(
                leading: Icon(Icons.info_outline),
                title: Text('You can leave this page or close the app'),
                subtitle: Text('Your server carries on by itself. The music '
                    'will be in this list, and the app tells you when it is '
                    'ready, or the next time you open it.'),
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.music_note),
              title: Text('Read page ${widget.page}'),
              onTap: () => _read(widget.page, widget.page),
            ),
            if (info.pages > 1)
              ListTile(
                leading: const Icon(Icons.library_music_outlined),
                title: const Text('Read several pages…'),
                onTap: _readRange,
              ),
          ],
        ]),
      ),
    );
  }

  Widget _entry(ScoreEntry e) {
    return ListTile(
      leading: e.busy
          ? const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2))
          : Icon(e.state == 'failed' ? Icons.error_outline : Icons.check_circle,
              color: e.state == 'failed' ? Colors.red : Colors.green),
      title: Text(e.pages),
      subtitle: Text(switch (e.state) {
        'ready' => e.tab
            ? 'Ready to play. Tab: ${e.tabFound} of ${e.tabNotes} notes '
                'from the PDF, the rest guessed'
            : 'Ready to play',
        'failed' => 'Could not read it: ${e.error ?? 'unknown error'}',
        'queued' => 'Waiting for its turn…',
        _ => 'Reading… about a minute a page',
      }),
      onTap: e.ready ? () => Navigator.pop(context, e) : null,
      trailing: e.busy
          ? null
          : Row(mainAxisSize: MainAxisSize.min, children: [
              if (e.ready)
                IconButton(
                  tooltip: 'Download the MusicXML file',
                  icon: const Icon(Icons.download),
                  onPressed: () => launchUrl(
                      widget.api.scoreUri(widget.itemId, 'musicxml',
                          from: e.from, to: e.to, extra: {'download': '1'}),
                      mode: LaunchMode.externalApplication),
                ),
              IconButton(
                tooltip: 'Forget it',
                icon: const Icon(Icons.delete_outline),
                onPressed: () => _forget(e),
              ),
            ]),
    );
  }
}
