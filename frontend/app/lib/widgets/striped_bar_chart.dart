import 'dart:math' as math;
import 'dart:ui' as ui;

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
    this.amountLabel,
    this.bottomLabels,
  });

  final List<num> values;
  final Color color;
  final double height;
  final String? semanticsLabel;

  /// Turns a value into the short text shown on the left, e.g. "₹2.4K".
  final String Function(num value)? amountLabel;

  /// One label per value; only a few are drawn so they never overlap.
  final List<String>? bottomLabels;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticsLabel,
      image: true,
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: CustomPaint(
          painter: _StripedBarPainter(
            values: values,
            color: color,
            amountLabel: amountLabel,
            bottomLabels: bottomLabels,
          ),
        ),
      ),
    );
  }
}

class _StripedBarPainter extends CustomPainter {
  _StripedBarPainter({
    required this.values,
    required this.color,
    this.amountLabel,
    this.bottomLabels,
  });

  final List<num> values;
  final Color color;
  final String Function(num value)? amountLabel;
  final List<String>? bottomLabels;

  void _text(Canvas canvas, String text, Offset at, {bool alignRight = false}) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(color: Color(0xFF4B4A74), fontSize: 11),
      ),
      textDirection: ui.TextDirection.ltr,
      maxLines: 1,
    )..layout();
    tp.paint(canvas,
        Offset(alignRight ? at.dx - tp.width : at.dx, at.dy - tp.height / 2));
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final maxValue = values.fold<num>(0, (a, b) => b > a ? b : a);
    final gutter = amountLabel == null ? 0.0 : 52.0;
    final footer = bottomLabels == null ? 0.0 : 18.0;
    final plot = Rect.fromLTWH(
        gutter, 0, math.max(1.0, size.width - gutter), math.max(1.0, size.height - footer));

    final basePaint = Paint()
      ..color = Color.alphaBlend(color.withValues(alpha: 0.14), Colors.white);
    final stripePaint = Paint()
      ..color = color.withValues(alpha: 0.75)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final guide = Paint()
      ..color = const Color(0xFFE6E5F6)
      ..strokeWidth = 1;

    canvas.drawLine(Offset(plot.left, plot.bottom),
        Offset(plot.right, plot.bottom), guide);

    if (amountLabel != null) {
      // Three light gridlines with the amount at each.
      for (var g = 0; g < 3; g++) {
        final y = plot.top + plot.height * g / 3;
        canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), guide);
        _text(canvas, amountLabel!(maxValue * (1 - g / 3)),
            Offset(gutter - 8, y),
            alignRight: true);
      }
      _text(canvas, amountLabel!(0), Offset(gutter - 8, plot.bottom),
          alignRight: true);
    }

    if (maxValue <= 0) return;

    final slot = plot.width / values.length;
    final barWidth = (slot * 0.62).clamp(2.0, 18.0);
    for (var i = 0; i < values.length; i++) {
      final value = values[i];
      if (value <= 0) continue;
      final barHeight =
          ((value / maxValue) * (plot.height - 4)).clamp(4.0, plot.height);
      final left = plot.left + slot * i + (slot - barWidth) / 2;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, plot.bottom - barHeight, barWidth, barHeight),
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

    final labels = bottomLabels;
    if (labels != null && labels.length == values.length) {
      final every = (values.length / 6).ceil().clamp(1, 31);
      for (var i = 0; i < values.length; i++) {
        if (i % every != 0 && i != values.length - 1) continue;
        final tp = TextPainter(
          text: TextSpan(
            text: labels[i],
            style: const TextStyle(color: Color(0xFF4B4A74), fontSize: 11),
          ),
          textDirection: ui.TextDirection.ltr,
          maxLines: 1,
        )..layout();
        final cx = plot.left + slot * (i + 0.5);
        tp.paint(canvas,
            Offset(cx - tp.width / 2, size.height - footer / 2 - tp.height / 2));
      }
    }
  }

  @override
  bool shouldRepaint(_StripedBarPainter old) =>
      old.color != color || old.values != values;
}
