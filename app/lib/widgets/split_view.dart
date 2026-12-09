import 'package:flutter/material.dart';

enum ViewMode { video, document, sideBySide, stacked }

/// Shows two panes, together or one at a time.
///
/// Both children stay in the widget tree in every mode, which is what keeps
/// the video position and the PDF page when the view changes.
class SplitView extends StatefulWidget {
  const SplitView({
    super.key,
    required this.mode,
    required this.first,
    required this.second,
  });

  final ViewMode mode;
  final Widget first;
  final Widget second;

  @override
  State<SplitView> createState() => _SplitViewState();
}

class _SplitViewState extends State<SplitView> {
  static const _handle = 12.0;
  double _ratio = 0.5;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final mode = widget.mode;
      final full = Offset.zero & box.biggest;
      var first = full;
      var second = full;
      Rect? divider;
      final horizontal = mode == ViewMode.sideBySide;
      if (horizontal || mode == ViewMode.stacked) {
        final total = (horizontal ? box.maxWidth : box.maxHeight) - _handle;
        final size = total * _ratio;
        if (horizontal) {
          first = Rect.fromLTWH(0, 0, size, box.maxHeight);
          divider = Rect.fromLTWH(size, 0, _handle, box.maxHeight);
          second =
              Rect.fromLTWH(size + _handle, 0, total - size, box.maxHeight);
        } else {
          first = Rect.fromLTWH(0, 0, box.maxWidth, size);
          divider = Rect.fromLTWH(0, size, box.maxWidth, _handle);
          second = Rect.fromLTWH(0, size + _handle, box.maxWidth, total - size);
        }
      }
      return Stack(
        children: [
          Positioned.fromRect(
            key: const ValueKey('first'),
            rect: first,
            child: Offstage(
              offstage: mode == ViewMode.document,
              child: widget.first,
            ),
          ),
          Positioned.fromRect(
            key: const ValueKey('second'),
            rect: second,
            child: Offstage(
              offstage: mode == ViewMode.video,
              child: widget.second,
            ),
          ),
          if (divider != null)
            Positioned.fromRect(
              key: const ValueKey('divider'),
              rect: divider,
              child: MouseRegion(
                cursor: horizontal
                    ? SystemMouseCursors.resizeColumn
                    : SystemMouseCursors.resizeRow,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: (d) => setState(() {
                    final delta = horizontal
                        ? d.delta.dx / box.maxWidth
                        : d.delta.dy / box.maxHeight;
                    _ratio = (_ratio + delta).clamp(0.2, 0.8);
                  }),
                  child: ColoredBox(
                    color: Theme.of(context).dividerColor,
                    child: Icon(
                        horizontal ? Icons.drag_indicator : Icons.drag_handle,
                        size: _handle),
                  ),
                ),
              ),
            ),
        ],
      );
    });
  }
}
