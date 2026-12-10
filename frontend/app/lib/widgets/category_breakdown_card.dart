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
          else ...[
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
