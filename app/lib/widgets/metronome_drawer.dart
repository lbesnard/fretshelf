import 'package:flutter/material.dart';

import '../metronome/controller.dart';
import '../metronome/settings.dart';
import '../metronome/sounds.dart';

/// The metronome's controls, in a drawer from the right.
class MetronomeDrawer extends StatelessWidget {
  const MetronomeDrawer({super.key, required this.metronome});

  final MetronomeController metronome;

  @override
  Widget build(BuildContext context) {
    return Drawer(
      width: 340,
      child: SafeArea(
        child: ListenableBuilder(
          listenable: metronome,
          builder: (context, _) => _content(context),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final s = metronome.settings;
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    void set(MetronomeSettings next) => metronome.change(next);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(child: Text('Metronome', style: text.titleLarge)),
            IconButton(
              tooltip: 'Close',
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        const SizedBox(height: 8),
        // The beats of the bar, lit one after another.
        SizedBox(
          height: 28,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < s.beats; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 80),
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  width: i == 0 && s.accent ? 24 : 18,
                  height: i == 0 && s.accent ? 24 : 18,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: metronome.beat == i
                        ? (i == 0 && s.accent ? colors.error : colors.primary)
                        : colors.surfaceContainerHighest,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton.filledTonal(
              tooltip: 'Slower',
              onPressed: () => set(s.copyWith(bpm: s.bpm - 1)),
              icon: const Icon(Icons.remove),
            ),
            SizedBox(
              width: 140,
              child: Column(
                children: [
                  Text('${s.bpm}',
                      style: text.displayMedium
                          ?.copyWith(fontWeight: FontWeight.w300)),
                  Text('BPM · ${tempoName(s.bpm)}', style: text.bodyMedium),
                ],
              ),
            ),
            IconButton.filledTonal(
              tooltip: 'Faster',
              onPressed: () => set(s.copyWith(bpm: s.bpm + 1)),
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        Slider(
          min: minBpm.toDouble(),
          max: maxBpm.toDouble(),
          value: s.bpm.toDouble(),
          onChanged: (v) => set(s.copyWith(bpm: v.round())),
        ),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: metronome.toggle,
                icon: Icon(metronome.running ? Icons.stop : Icons.play_arrow),
                label: Text(metronome.running ? 'Stop  (N)' : 'Start  (N)'),
              ),
            ),
            const SizedBox(width: 12),
            OutlinedButton.icon(
              onPressed: metronome.tap,
              icon: const Icon(Icons.touch_app_outlined),
              label: const Text('Tap tempo'),
            ),
          ],
        ),
        const Divider(height: 32),
        Text('Beats per bar', style: text.labelLarge),
        Row(
          children: [
            IconButton(
              tooltip: 'Fewer beats',
              onPressed: s.beats > 1
                  ? () => set(s.copyWith(beats: s.beats - 1))
                  : null,
              icon: const Icon(Icons.remove_circle_outline),
            ),
            SizedBox(
                width: 36,
                child: Text('${s.beats}',
                    textAlign: TextAlign.center, style: text.titleLarge)),
            IconButton(
              tooltip: 'More beats',
              onPressed: s.beats < 12
                  ? () => set(s.copyWith(beats: s.beats + 1))
                  : null,
              icon: const Icon(Icons.add_circle_outline),
            ),
            // Wraps when the device's text size is large.
            const Expanded(
                child: Text('Accent the first', textAlign: TextAlign.end)),
            Switch(
              value: s.accent,
              onChanged: (v) => set(s.copyWith(accent: v)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text('Clicks between beats', style: text.labelLarge),
        const SizedBox(height: 4),
        SegmentedButton<Subdivision>(
          showSelectedIcon: false,
          segments: [
            for (final d in Subdivision.values)
              ButtonSegment(
                  value: d,
                  label: Text(d.label, style: const TextStyle(fontSize: 12))),
          ],
          selected: {s.subdivision},
          onSelectionChanged: (v) => set(s.copyWith(subdivision: v.first)),
        ),
        const SizedBox(height: 16),
        Text('Sound', style: text.labelLarge),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          children: [
            for (final sound in ClickSound.values)
              ChoiceChip(
                label: Text(sound.label),
                selected: s.sound == sound,
                onSelected: (_) => set(s.copyWith(sound: sound)),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Icon(s.volume == 0 ? Icons.volume_off : Icons.volume_up),
            Expanded(
              child: Slider(
                value: s.volume,
                onChanged: (v) => set(s.copyWith(volume: v)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
