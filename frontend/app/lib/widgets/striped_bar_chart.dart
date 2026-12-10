import 'package:material_ui/material_ui.dart';

/// Bars filled with diagonal stripes, in the soft-gradient style.
///
/// [values] are plain numbers (for example money per day). A day with a value
/// of zero draws no bar. The chart has a text summary through [semanticsLabel]
/// for screen readers.
class StripedBarChart extends StatelessWidget {
  const StripedBarChart({
    super.key,
    required this.values,
    required this.color,
    this.height = 140,
    this.semanticsLabel,
  });

  final List<num> values;
  final Color color;
  final double height;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticsLabel,
      image: true,
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: CustomPaint(
          painter: _StripedBarPainter(values: values, color: color),
        ),
      ),
    );
  }
}

class _StripedBarPainter extends CustomPainter {
  _StripedBarPainter({required this.values, required this.color});

  final List<num> values;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final maxValue = values.fold<num>(0, (a, b) => b > a ? b : a);

    final basePaint = Paint()
      ..color = Color.alphaBlend(color.withValues(alpha: 0.14), Colors.white);
    final stripePaint = Paint()
      ..color = color.withValues(alpha: 0.75)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final guide = Paint()
      ..color = const Color(0xFFE6E5F6)
      ..strokeWidth = 1;

    canvas.drawLine(
        Offset(0, size.height), Offset(size.width, size.height), guide);
    if (maxValue <= 0) return;

    final slot = size.width / values.length;
    final barWidth = (slot * 0.62).clamp(2.0, 18.0);
    for (var i = 0; i < values.length; i++) {
      final value = values[i];
      if (value <= 0) continue;
      final barHeight =
          ((value / maxValue) * (size.height - 4)).clamp(4.0, size.height);
      final left = slot * i + (slot - barWidth) / 2;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, size.height - barHeight, barWidth, barHeight),
        Radius.circular(barWidth / 2.5),
      );
      canvas.save();
      canvas.clipRRect(rect);
      canvas.drawRRect(rect, basePaint);
      // Diagonal stripes across the bar.
      for (double x = rect.left - barHeight;
          x < rect.right + barHeight;
          x += 6) {
        canvas.drawLine(
          Offset(x, rect.bottom),
          Offset(x + barHeight, rect.bottom - barHeight),
          stripePaint,
        );
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_StripedBarPainter old) =>
      old.color != color || old.values != values;
}
