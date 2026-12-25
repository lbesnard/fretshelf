import 'package:flutter/material.dart';

import '../metronome/controller.dart';
import '../tuner/controller.dart';
import 'metronome_drawer.dart';
import 'metronome_icon.dart';
import 'tuner_drawer.dart';
import 'tuner_icon.dart';

/// The metronome and the tuner for one screen: two buttons, and the side
/// drawer they share. The screens pass the same two controllers around, so a
/// change made on one shows on the other.
class PracticeTools {
  PracticeTools(this.metronome, this.tuner) {
    _lifecycle = AppLifecycleListener(
      // Don't listen from the background.
      onHide: tuner.stop,
      onShow: () {
        if (_isOpen && _showsTuner.value) tuner.start();
      },
    );
  }

  final MetronomeController metronome;
  final TunerController tuner;

  /// Goes on the screen's [Scaffold].
  final scaffold = GlobalKey<ScaffoldState>();

  final _showsTuner = ValueNotifier(false);
  late final AppLifecycleListener _lifecycle;

  bool get _isOpen => scaffold.currentState?.isEndDrawerOpen ?? false;

  void openMetronome() => _open(tuner: false);
  void openTuner() => _open(tuner: true);

  void _open({required bool tuner}) {
    _showsTuner.value = tuner;
    if (_isOpen) {
      // Already open with the other one in it: no "opened" event follows.
      drawerChanged(true);
    } else {
      scaffold.currentState?.openEndDrawer();
    }
  }

  /// For [Scaffold.onEndDrawerChanged]: the microphone is only on while you
  /// can see the tuner.
  void drawerChanged(bool open) =>
      open && _showsTuner.value ? tuner.start() : tuner.stop();

  /// For [Scaffold.endDrawer].
  late final Widget drawer = ValueListenableBuilder(
    valueListenable: _showsTuner,
    builder: (_, showsTuner, __) => showsTuner
        ? TunerDrawer(tuner: tuner)
        : MetronomeDrawer(metronome: metronome),
  );

  /// For the app bar. [shortcuts] tells of the keys, where they work.
  List<Widget> buttons({bool shortcuts = false}) => [
        ListenableBuilder(
          listenable: metronome,
          builder: (context, _) => IconButton(
            tooltip:
                shortcuts ? 'Metronome (N starts and stops it)' : 'Metronome',
            isSelected: metronome.running,
            onPressed: openMetronome,
            icon: const MetronomeIcon(),
            selectedIcon: const MetronomeIcon(filled: true),
          ),
        ),
        IconButton(
          tooltip: shortcuts ? 'Tuner (T)' : 'Tuner',
          onPressed: openTuner,
          icon: const TunerIcon(),
        ),
      ];

  /// Leaves the controllers alone: they belong to whoever made them.
  void dispose() {
    _lifecycle.dispose();
    _showsTuner.dispose();
  }
}
