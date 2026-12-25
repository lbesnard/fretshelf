import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../tuner/controller.dart';
import '../tuner/tunings.dart';

/// The tuner, in a drawer from the right like the metronome.
class TunerDrawer extends StatelessWidget {
  const TunerDrawer({super.key, required this.tuner});

  final TunerController tuner;

  @override
  Widget build(BuildContext context) {
    return Drawer(
      width: 340,
      child: SafeArea(
        child: ListenableBuilder(
          listenable: tuner,
          builder: (context, _) => _content(context),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final problem = tuner.problem;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(child: Text('Tuner', style: text.titleLarge)),
            IconButton(
              tooltip: 'Close',
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (problem != null)
          Card(
            color: colors.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(problem,
                      style: TextStyle(color: colors.onErrorContainer)),
                  TextButton(
                      onPressed: tuner.start, child: const Text('Try again')),
                ],
              ),
            ),
          )
        else
          _Reading(tuner: tuner),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => _chooseTuning(context),
                child: Row(
                  children: [
                    Expanded(
                        child: Text(tuner.tuning.name,
                            overflow: TextOverflow.ellipsis)),
                    const Icon(Icons.arrow_drop_down),
                  ],
                ),
              ),
            ),
            PopupMenuButton<VoidCallback>(
              tooltip: 'Your tunings',
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                PopupMenuItem(
                    value: () => _edit(context, null),
                    child: const Text('New tuning')),
                if (tuner.own.any((t) => t.id == tuner.tuning.id)) ...[
                  PopupMenuItem(
                      value: () => _edit(context, tuner.tuning),
                      child: const Text('Edit this tuning')),
                  PopupMenuItem(
                      value: () => _remove(context, tuner.tuning),
                      child: const Text('Delete this tuning')),
                ],
                PopupMenuItem(
                    value: () => _import(context),
                    child: const Text('Import from the Tuner app')),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (tuner.tuning.chromatic)
          Text('Play any note.', style: text.bodyMedium)
        else ...[
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final note in tuner.tuning.notes)
                ChoiceChip(
                  showCheckmark: false,
                  avatar: tuner.locked == note
                      ? const Icon(Icons.lock, size: 16)
                      : null,
                  label: Text(noteWithOctave(note, flats: tuner.flats)),
                  selected: tuner.target == note || tuner.locked == note,
                  onSelected: (_) => tuner.toggleLock(note),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
              tuner.locked == null
                  ? 'Finds the string by itself. Tap one to stay on it.'
                  : 'Staying on this string. Tap it again to let go.',
              style: text.bodySmall),
        ],
        const Divider(height: 32),
        Row(
          children: [
            Expanded(child: Text('Concert pitch (A4)', style: text.labelLarge)),
            IconButton(
              tooltip: 'Lower',
              onPressed: tuner.a4 > minA4
                  ? () => tuner.setA4(tuner.a4 - 1)
                  : null,
              icon: const Icon(Icons.remove_circle_outline),
            ),
            Text('${tuner.a4.round()} Hz'),
            IconButton(
              tooltip: 'Higher',
              onPressed: tuner.a4 < maxA4
                  ? () => tuner.setA4(tuner.a4 + 1)
                  : null,
              icon: const Icon(Icons.add_circle_outline),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
                child: Text('Write black keys as flats',
                    style: text.labelLarge)),
            Switch(value: tuner.flats, onChanged: tuner.setFlats),
          ],
        ),
        const SizedBox(height: 8),
        Text(
            'Pitch detection from Tuner by Michael Moessner '
            '(codeberg.org/thetwom/Tuner), GPL-3.0-or-later.',
            style: text.bodySmall),
      ],
    );
  }

  Future<void> _chooseTuning(BuildContext context) async {
    Widget tile(BuildContext context, Tuning t) => ListTile(
          title: Text(t.name),
          subtitle: t.chromatic
              ? null
              : Text(t.notes
                  .map((n) => noteWithOctave(n, flats: tuner.flats))
                  .join('  ')),
          selected: t.id == tuner.tuning.id,
          onTap: () => Navigator.pop(context, t),
        );
    final picked = await showDialog<Tuning>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Tuning'),
        children: [
          for (final t in tuner.own) tile(context, t),
          if (tuner.own.isNotEmpty) const Divider(),
          for (final t in builtInTunings) tile(context, t),
        ],
      ),
    );
    if (picked != null) tuner.choose(picked);
  }

  Future<void> _edit(BuildContext context, Tuning? old) async {
    final made = await showDialog<Tuning>(
      context: context,
      builder: (context) => TuningEditor(
          old: old,
          // A new one starts from the strings you have now.
          notes: tuner.tuning.chromatic
              ? builtInTunings.first.notes
              : tuner.tuning.notes,
          flats: tuner.flats),
    );
    if (made != null) await tuner.save(made);
  }

  Future<void> _remove(BuildContext context, Tuning tuning) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete “${tuning.name}”?'),
        content: const Text('It goes from your other devices too.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (sure == true) await tuner.remove(tuning);
  }

  Future<void> _import(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    String message;
    try {
      final file = await openFile();
      if (file == null) return;
      final read = readTunerExport(
          utf8.decode(await file.readAsBytes(), allowMalformed: true));
      final added = await tuner.import(read.tunings);
      message = read.tunings.isEmpty && read.skipped == 0
          ? 'No tunings in that file. Export them from the Tuner app first.'
          : [
              'Added $added ${added == 1 ? 'tuning' : 'tunings'}.',
              if (read.tunings.length > added)
                '${read.tunings.length - added} you already had.',
              if (read.skipped > 0)
                '${read.skipped} left out: they have no strings, or notes '
                    'this tuner does not know.',
            ].join(' ');
    } catch (_) {
      message = 'Could not read that file.';
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }
}

/// The note, how far off it is, and the last few seconds.
class _Reading extends StatelessWidget {
  const _Reading({required this.tuner});

  final TunerController tuner;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final good = Theme.of(context).brightness == Brightness.dark
        ? Colors.green.shade300
        : Colors.green.shade700;
    final cents = tuner.cents;
    final target = tuner.target;
    final color = !tuner.sounding
        ? colors.outline
        : tuner.inTune
            ? good
            : colors.primary;
    final advice = cents == null
        ? 'Play a string'
        : tuner.inTune || (!tuner.sounding && cents.abs() <= inTuneCents)
            ? 'In tune'
            : cents < 0
                ? 'Too low: tighten'
                : 'Too high: loosen';

    return Column(
      children: [
        Text(
            target == null
                ? '–'
                : noteWithOctave(target, flats: tuner.flats),
            style: text.displayLarge
                ?.copyWith(color: color, fontWeight: FontWeight.w300)),
        Text(advice, style: text.titleMedium?.copyWith(color: color)),
        const SizedBox(height: 12),
        SizedBox(
          height: 44,
          width: double.infinity,
          child: CustomPaint(
              painter: _MeterPainter(
                  cents: cents,
                  color: color,
                  scale: colors.outlineVariant,
                  good: good.withValues(alpha: 0.25))),
        ),
        const SizedBox(height: 4),
        Text(
            cents == null
                ? ' '
                : '${cents >= 0 ? '+' : '−'}${cents.abs().toStringAsFixed(0)} '
                    'cents · ${tuner.frequency!.toStringAsFixed(1)} Hz',
            style: text.bodyMedium),
        const SizedBox(height: 12),
        SizedBox(
          height: 72,
          width: double.infinity,
          child: CustomPaint(
              painter: _HistoryPainter(
                  history: List.of(tuner.history),
                  line: colors.primary,
                  scale: colors.outlineVariant,
                  good: good.withValues(alpha: 0.25))),
        ),
      ],
    );
  }
}

/// Flat on the left, sharp on the right, in tune in the middle.
class _MeterPainter extends CustomPainter {
  _MeterPainter(
      {required this.cents,
      required this.color,
      required this.scale,
      required this.good});

  final double? cents;
  final Color color;
  final Color scale;
  final Color good;

  @override
  void paint(Canvas canvas, Size size) {
    double x(double cents) =>
        size.width / 2 + meterPosition(cents) * (size.width / 2 - 8);
    canvas.drawRect(
        Rect.fromLTRB(x(-inTuneCents.toDouble()), 0, x(inTuneCents.toDouble()),
            size.height),
        Paint()..color = good);
    final mark = Paint()
      ..color = scale
      ..strokeWidth = 2;
    for (final c in const [-50, -20, -10, 0, 10, 20, 50]) {
      final tall = c == 0 ? 0.0 : size.height * 0.25;
      canvas.drawLine(Offset(x(c.toDouble()), tall),
          Offset(x(c.toDouble()), size.height - tall), mark);
    }
    if (cents case final c?) {
      canvas.drawLine(
          Offset(x(c), 2),
          Offset(x(c), size.height - 2),
          Paint()
            ..color = color
            ..strokeWidth = 6
            ..strokeCap = StrokeCap.round);
    }
  }

  @override
  bool shouldRepaint(_MeterPainter old) =>
      old.cents != cents || old.color != color || old.scale != scale;
}

/// The last seconds, newest on the right, sharp at the top.
class _HistoryPainter extends CustomPainter {
  _HistoryPainter(
      {required this.history,
      required this.line,
      required this.scale,
      required this.good});

  final List<double?> history;
  final Color line;
  final Color scale;
  final Color good;

  @override
  void paint(Canvas canvas, Size size) {
    double y(double cents) =>
        size.height / 2 - meterPosition(cents) * (size.height / 2 - 2);
    canvas.drawRect(
        Rect.fromLTRB(0, y(inTuneCents.toDouble()), size.width,
            y(-inTuneCents.toDouble())),
        Paint()..color = good);
    canvas.drawLine(Offset(0, size.height / 2),
        Offset(size.width, size.height / 2), Paint()..color = scale);
    final paint = Paint()
      ..color = line
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final step = size.width / TunerController.historyLength;
    Offset? last;
    for (var i = 0; i < history.length; i++) {
      final cents = history[i];
      if (cents == null) {
        last = null;
        continue;
      }
      final at = Offset(size.width - (history.length - 1 - i) * step, y(cents));
      canvas.drawLine(last ?? at, at, paint);
      last = at;
    }
  }

  @override
  bool shouldRepaint(_HistoryPainter old) => true;
}

/// Names a tuning and sets each string's note.
class TuningEditor extends StatefulWidget {
  const TuningEditor(
      {super.key, this.old, required this.notes, this.flats = false});

  /// The one being changed, or null for a new one.
  final Tuning? old;
  final List<int> notes;
  final bool flats;

  @override
  State<TuningEditor> createState() => _TuningEditorState();
}

class _TuningEditorState extends State<TuningEditor> {
  late final _name = TextEditingController(text: widget.old?.name ?? '');
  late final _notes = [...widget.notes];

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _move(int i, int by) => setState(
      () => _notes[i] = (_notes[i] + by).clamp(lowestNote, highestNote));

  void _save() {
    final name = _name.text.trim();
    final old = widget.old;
    Navigator.pop(
        context,
        old == null
            ? Tuning.own(name, _notes)
            : Tuning(id: old.id, name: name, notes: _notes));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.old == null ? 'New tuning' : 'Edit tuning'),
      content: SizedBox(
        width: 300,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                autofocus: widget.old == null,
                maxLength: 100,
                decoration: const InputDecoration(labelText: 'Name'),
                onChanged: (_) => setState(() {}),
              ),
              for (var i = 0; i < _notes.length; i++)
                Row(
                  children: [
                    IconButton(
                      tooltip: 'Half step lower',
                      onPressed: () => _move(i, -1),
                      icon: const Icon(Icons.remove),
                    ),
                    Expanded(
                      child: Text(noteWithOctave(_notes[i], flats: widget.flats),
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    IconButton(
                      tooltip: 'Half step higher',
                      onPressed: () => _move(i, 1),
                      icon: const Icon(Icons.add),
                    ),
                    IconButton(
                      tooltip: 'Remove this string',
                      onPressed: _notes.length > 1
                          ? () => setState(() => _notes.removeAt(i))
                          : null,
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              TextButton.icon(
                onPressed: _notes.length < maxStrings
                    ? () => setState(() => _notes.add(_notes.last))
                    : null,
                icon: const Icon(Icons.add),
                label: const Text('Add a string'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: _name.text.trim().isEmpty ? null : _save,
            child: const Text('Save')),
      ],
    );
  }
}
