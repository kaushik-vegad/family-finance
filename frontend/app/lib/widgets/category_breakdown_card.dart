import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// One category and the amount (in minor units) it adds up to.
class BreakdownItem {
  const BreakdownItem(this.name, this.amount);

  final String name;
  final int amount;
}

const _palette = <Color>[
  Color(0xFF38BDF8),
  Color(0xFF8B5CF6),
  Color(0xFFEC4899),
  Color(0xFF6366F1),
  Color(0xFF22C7B8),
  Color(0xFFF59E0B),
  Color(0xFF94A3B8),
];

/// A donut chart with a Income / Expenses switch and a card per category.
/// Tap a card to show that category in the middle of the donut.
class CategoryBreakdownCard extends StatefulWidget {
  const CategoryBreakdownCard({
    super.key,
    required this.income,
    required this.expenses,
    required this.money,
    this.title = 'Category breakdown',
    this.periodLabel = 'This period',
  });

  final List<BreakdownItem> income;
  final List<BreakdownItem> expenses;
  final String Function(int minor) money;
  final String title;
  final String periodLabel;

  @override
  State<CategoryBreakdownCard> createState() => _CategoryBreakdownCardState();
}

class _CategoryBreakdownCardState extends State<CategoryBreakdownCard> {
  bool _showIncome = false;
  bool _flow = false;
  int? _picked;

  /// Largest six categories, everything else grouped as "Other".
  List<BreakdownItem> _grouped(List<BreakdownItem> items) {
    final sorted = [...items.where((i) => i.amount > 0)]
      ..sort((a, b) => b.amount.compareTo(a.amount));
    if (sorted.length <= 7) return sorted;
    final top = sorted.take(6).toList();
    final rest = sorted.skip(6).fold<int>(0, (sum, i) => sum + i.amount);
    return [...top, BreakdownItem('Other', rest)];
  }

  Widget _tab(String label, bool selected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: BoxDecoration(
          gradient: selected ? AppGradients.primary : null,
          color: selected ? null : Colors.white,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
              color: selected ? Colors.transparent : AppColors.outline),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }

  Widget _viewToggle(
      IconData icon, String tip, bool selected, VoidCallback onTap) {
    return Tooltip(
      message: '$tip view',
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          width: 38,
          height: 34,
          decoration: BoxDecoration(
            color: selected ? AppColors.background : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: selected ? AppColors.violetSoft : AppColors.outline),
          ),
          child: Icon(icon,
              size: 18,
              color: selected ? AppColors.violet : AppColors.inkSoft),
        ),
      ),
    );
  }

  Widget _flowChart(List<BreakdownItem> items, int total) {
    final n = items.length;
    final height = (n * 54.0).clamp(230.0, 400.0);
    return SizedBox(
      height: height,
      child: Row(
        children: [
          SizedBox(
            width: 96,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_showIncome ? 'Earned' : 'Spent',
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12)),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(widget.money(total),
                      style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          color: AppColors.ink)),
                ),
              ],
            ),
          ),
          Expanded(
            child: CustomPaint(
              size: Size.infinite,
              painter: _FlowPainter(
                values: [for (final i in items) i.amount.toDouble()],
                names: [for (final i in items) i.name],
                amounts: [for (final i in items) widget.money(i.amount)],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _grouped(_showIncome ? widget.income : widget.expenses);
    final total = items.fold<int>(0, (sum, i) => sum + i.amount);
    final accent = _showIncome ? AppColors.positive : AppColors.pinkText;
    final picked = (_picked != null && _picked! < items.length) ? _picked : null;

    final centreTop = picked == null ? widget.money(total) : widget.money(items[picked].amount);
    final centreBottom = picked == null
        ? (_showIncome ? 'Earned' : 'Spent')
        : items[picked].name;

    return SoftCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(widget.title.toUpperCase(),
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                        color: AppColors.ink)),
              ),
              Text(widget.periodLabel,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 12)),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              _tab('Expenses', !_showIncome, () {
                setState(() {
                  _showIncome = false;
                  _picked = null;
                });
              }),
              const SizedBox(width: 8),
              _tab('Income', _showIncome, () {
                setState(() {
                  _showIncome = true;
                  _picked = null;
                });
              }),
              const Spacer(),
              _viewToggle(Icons.donut_large_rounded, 'Donut', !_flow, () {
                setState(() => _flow = false);
              }),
              const SizedBox(width: 6),
              _viewToggle(Icons.account_tree_outlined, 'Flow', _flow, () {
                setState(() {
                  _flow = true;
                  _picked = null;
                });
              }),
            ],
          ),
          const SizedBox(height: 18),
          if (items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 30),
              child: Center(
                child: Text('Nothing recorded in this period.',
                    style: TextStyle(color: AppColors.inkSoft)),
              ),
            )
          else if (_flow) ...[
            _flowChart(items, total),
            const SizedBox(height: 18),
            for (var i = 0; i < items.length; i++)
              _row(i, items[i], total, accent, false),
          ] else ...[
            Center(
              child: SizedBox(
                width: 220,
                height: 220,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    CustomPaint(
                      size: const Size(220, 220),
                      painter: _DonutPainter(
                        values: [for (final i in items) i.amount.toDouble()],
                        picked: picked,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 44),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(centreTop,
                                style: const TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.ink)),
                          ),
                          const SizedBox(height: 2),
                          Text(centreBottom,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 12, color: AppColors.inkSoft)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),
            for (var i = 0; i < items.length; i++)
              _row(i, items[i], total, accent, picked == i),
          ],
        ],
      ),
    );
  }

  Widget _row(int i, BreakdownItem item, int total, Color accent, bool on) {
    final color = _palette[i % _palette.length];
    final share = total == 0 ? 0.0 : item.amount / total * 100;
    final initial = item.name.trim().isEmpty
        ? '?'
        : item.name.trim().substring(0, 1).toUpperCase();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => setState(() => _picked = on ? null : i),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: on ? color.withValues(alpha: 0.08) : Colors.white,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: on ? color : AppColors.outline),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Text(initial,
                    style: TextStyle(
                        color: color,
                        fontWeight: FontWeight.w700,
                        fontSize: 16)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 14)),
                    const SizedBox(height: 2),
                    Text(
                        '${share.toStringAsFixed(share < 10 ? 1 : 0)}% of '
                        '${_showIncome ? 'income' : 'spending'}',
                        style: const TextStyle(
                            color: AppColors.inkSoft, fontSize: 12)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${_showIncome ? '+' : ''}${widget.money(item.amount)}',
                style: TextStyle(
                    color: accent, fontWeight: FontWeight.w700, fontSize: 14),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DonutPainter extends CustomPainter {
  _DonutPainter({required this.values, required this.picked});

  final List<double> values;
  final int? picked;

  @override
  void paint(Canvas canvas, Size size) {
    final total = values.fold<double>(0, (a, b) => a + b);
    if (total <= 0) return;
    const stroke = 26.0;
    final rect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: (size.shortestSide - stroke) / 2 - 4,
    );
    // Soft track behind the segments.
    canvas.drawArc(
      rect,
      0,
      math.pi * 2,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = AppColors.outline.withValues(alpha: 0.5),
    );
    var start = -math.pi / 2;
    const gap = 0.035;
    for (var i = 0; i < values.length; i++) {
      final sweep = values[i] / total * math.pi * 2;
      final color = _palette[i % _palette.length];
      final dim = picked != null && picked != i;
      final drawSweep = values.length == 1 ? sweep : math.max(0.001, sweep - gap);
      canvas.drawArc(
        rect,
        start + (values.length == 1 ? 0 : gap / 2),
        drawSweep,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.butt
          ..strokeWidth = picked == i ? stroke + 6 : stroke
          ..color = dim ? color.withValues(alpha: 0.28) : color,
      );
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter old) =>
      old.values != values || old.picked != picked;
}


/// Ribbons that fan out from one total into each category, like a Sankey.
class _FlowPainter extends CustomPainter {
  _FlowPainter({
    required this.values,
    required this.names,
    required this.amounts,
  });

  final List<double> values;
  final List<String> names;
  final List<String> amounts;

  void _text(Canvas canvas, String text, Offset at,
      {Color color = AppColors.inkSoft,
      double size = 11,
      FontWeight weight = FontWeight.w500,
      bool alignRight = false,
      double maxWidth = 200}) {
    final tp = TextPainter(
      text: TextSpan(
          text: text,
          style: TextStyle(color: color, fontSize: size, fontWeight: weight)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth);
    tp.paint(canvas, Offset(alignRight ? at.dx - tp.width : at.dx, at.dy));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final total = values.fold<double>(0, (a, b) => a + b);
    final n = values.length;
    if (total <= 0 || n == 0 || size.width < 120) return;

    const pillW = 50.0;
    const pillH = 26.0;
    final x0 = 0.0;
    final x1 = size.width - pillW - 6;
    final slot = size.height / n;
    final leftH = size.height * 0.62;
    var leftY = (size.height - leftH) / 2;

    for (var i = 0; i < n; i++) {
      final share = values[i] / total;
      final color = _palette[i % _palette.length];
      final thick = math.max(6.0, leftH * share);
      final ly0 = leftY;
      final ly1 = leftY + leftH * share;
      leftY = ly1;
      final cy = slot * (i + 0.5);
      final ry0 = cy - thick / 2;
      final ry1 = cy + thick / 2;
      final mid = (x0 + x1) / 2;

      final path = Path()
        ..moveTo(x0, ly0)
        ..cubicTo(mid, ly0, mid, ry0, x1, ry0)
        ..lineTo(x1, ry1)
        ..cubicTo(mid, ry1, mid, ly1, x0, ly1)
        ..close();
      canvas.drawPath(
        path,
        Paint()
          ..shader = LinearGradient(
            colors: [
              color.withValues(alpha: 0.18),
              color.withValues(alpha: 0.55),
            ],
          ).createShader(Rect.fromLTWH(x0, 0, x1 - x0, size.height)),
      );

      // Name and amount above the end of the ribbon.
      _text(canvas, '${names[i]} · ${amounts[i]}',
          Offset(x1 - 4, math.max(0, ry0 - 17)),
          color: AppColors.ink,
          size: 12,
          weight: FontWeight.w600,
          alignRight: true,
          maxWidth: math.max(40, x1 - 20));

      // Percentage pill.
      final pill = RRect.fromRectAndRadius(
        Rect.fromLTWH(x1, cy - pillH / 2, pillW, pillH),
        const Radius.circular(10),
      );
      canvas.drawRRect(pill, Paint()..color = color.withValues(alpha: 0.22));
      final pct = share * 100;
      final label = '${pct.toStringAsFixed(pct < 10 ? 1 : 0)}%';
      final tp = TextPainter(
        text: TextSpan(
            text: label,
            style: TextStyle(
                color: color, fontSize: 12, fontWeight: FontWeight.w700)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas,
          Offset(x1 + (pillW - tp.width) / 2, cy - tp.height / 2));
    }
  }

  @override
  bool shouldRepaint(covariant _FlowPainter old) =>
      old.values != values || old.names != names || old.amounts != amounts;
}
