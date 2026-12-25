import 'package:flutter/material.dart';

/// A tuning fork. Takes its size and colour from the surrounding [IconTheme],
/// like an Icon.
class TunerIcon extends StatelessWidget {
  const TunerIcon({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    return SizedBox.square(
      dimension: theme.size ?? 24,
      child: CustomPaint(
        painter: _TunerPainter(
            theme.color ?? Theme.of(context).colorScheme.onSurface),
      ),
    );
  }
}

class _TunerPainter extends CustomPainter {
  _TunerPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 24; // drawn on a 24 unit grid
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 * u
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(
        Path()
          ..moveTo(8 * u, 3 * u)
          ..lineTo(8 * u, 10 * u)
          ..arcToPoint(Offset(16 * u, 10 * u),
              radius: Radius.circular(4 * u), clockwise: false)
          ..lineTo(16 * u, 3 * u),
        stroke);
    canvas.drawLine(Offset(12 * u, 14 * u), Offset(12 * u, 21 * u), stroke);
  }

  @override
  bool shouldRepaint(_TunerPainter old) => old.color != color;
}
