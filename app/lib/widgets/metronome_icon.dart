import 'package:flutter/material.dart';

/// A metronome: the tapering case with its swinging arm. Material has no such
/// icon, and a music note is easily mistaken for the audio files.
/// Takes its size and colour from the surrounding [IconTheme], like an Icon.
class MetronomeIcon extends StatelessWidget {
  const MetronomeIcon({super.key, this.filled = false});

  /// Solid case when the metronome is running.
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final size = theme.size ?? 24;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _MetronomePainter(
            theme.color ?? Theme.of(context).colorScheme.onSurface, filled),
      ),
    );
  }
}

class _MetronomePainter extends CustomPainter {
  _MetronomePainter(this.color, this.filled);

  final Color color;
  final bool filled;

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 24; // drawn on a 24 unit grid
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8 * u
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final case_ = Path()
      ..moveTo(8.5 * u, 3 * u)
      ..lineTo(15.5 * u, 3 * u)
      ..lineTo(20 * u, 21 * u)
      ..lineTo(4 * u, 21 * u)
      ..close();
    if (filled) {
      canvas.drawPath(case_, Paint()..color = color.withValues(alpha: 0.3));
    }
    canvas.drawPath(case_, stroke);
    // The arm, leaning, with its weight.
    canvas.drawLine(Offset(12 * u, 18 * u), Offset(16 * u, 6.5 * u), stroke);
    canvas.drawCircle(
        Offset(14.7 * u, 10.3 * u), 1.6 * u, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_MetronomePainter old) =>
      old.color != color || old.filled != filled;
}
