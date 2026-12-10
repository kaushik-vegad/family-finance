import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// One category and the amount (in minor units) it adds up to.
class BreakdownItem {
  const BreakdownItem(this.name, this.amount);

  final String name;
  final int amount;
}

const _incomePalette = <Color>[
  Color(0xFF15803D),
  Color(0xFF22C7B8),
  Color(0xFF38BDF8),
  Color(0xFF0C7FB0),
  Color(0xFF4ADE80),
  Color(0xFF14B8A6),
  Color(0xFF94A3B8),
];

const _expensePalette = <Color>[
  Color(0xFFC026A3),
  Color(0xFF8B5CF6),
  Color(0xFFEC4899),
  Color(0xFF6366F1),
  Color(0xFFF59E0B),
  Color(0xFFF472B6),
  Color(0xFF94A3B8),
];

/// Where your money came from and where it went, as one flow chart: income on
/// the left, a single line in the middle, expenses on the right. The list
/// underneath shows the categories of whichever side is selected.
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

  /// False: income and expenses together. True: only the side selected below.
  bool _oneSide = false;

  /// Which ribbon the pointer is over, in the both-sides chart.
  final List<Path> _incomePaths = [];
  final List<Path> _expensePaths = [];
  bool? _hoverLeft;
  int? _hoverIndex;

  /// Largest six categories, everything else grouped as "Other".
  List<BreakdownItem> _grouped(List<BreakdownItem> items) {
    final sorted = [...items.where((i) => i.amount > 0)]
      ..sort((a, b) => b.amount.compareTo(a.amount));
    if (sorted.length <= 7) return sorted;
    final top = sorted.take(6).toList();
    final rest = sorted.skip(6).fold<int>(0, (sum, i) => sum + i.amount);
    return [...top, BreakdownItem('Other', rest)];
  }

  int _total(List<BreakdownItem> items) =>
      items.fold<int>(0, (sum, i) => sum + i.amount);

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
      message: tip,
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

  @override
  Widget build(BuildContext context) {
    final income = _grouped(widget.income);
    final expenses = _grouped(widget.expenses);
    final incomeTotal = _total(income);
    final expenseTotal = _total(expenses);

    final items = _showIncome ? income : expenses;
    final total = _showIncome ? incomeTotal : expenseTotal;
    final accent = _showIncome ? AppColors.positive : AppColors.pinkText;
    final net = incomeTotal - expenseTotal;

    final rows = _oneSide ? items.length : math.max(income.length, expenses.length);
    final double chartHeight = (rows * 58.0).clamp(220.0, 430.0).toDouble();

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
              Flexible(
                child: Text(widget.periodLabel,
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (income.isEmpty && expenses.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 30),
              child: Center(
                child: Text('Nothing recorded in this period.',
                    style: TextStyle(color: AppColors.inkSoft)),
              ),
            )
          else ...[
            SizedBox(
              height: chartHeight,
              width: double.infinity,
              child: MouseRegion(
                onHover: _oneSide ? null : (event) => _pick(event.localPosition),
                onExit: _oneSide ? null : (_) => _clearPick(),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown:
                      _oneSide ? null : (details) => _pick(details.localPosition),
                  child: ClipRect(
                child: CustomPaint(
                painter: _oneSide
                    ? _SideFlowPainter(
                        values: [for (final i in items) i.amount.toDouble()],
                        names: [for (final i in items) i.name],
                        amounts: [for (final i in items) widget.money(i.amount)],
                        palette:
                            _showIncome ? _incomePalette : _expensePalette,
                        headLabel: _showIncome ? 'Earned' : 'Spent',
                        headAmount: widget.money(total),
                      )
                    : _CombinedFlowPainter(
                        income: [for (final i in income) i.amount.toDouble()],
                        incomeNames: [for (final i in income) i.name],
                        incomeAmounts: [
                          for (final i in income) widget.money(i.amount),
                        ],
                        expenses: [
                          for (final i in expenses) i.amount.toDouble(),
                        ],
                        expenseNames: [for (final i in expenses) i.name],
                        expenseAmounts: [
                          for (final i in expenses) widget.money(i.amount),
                        ],
                        incomePaths: _incomePaths,
                        expensePaths: _expensePaths,
                        highlightLeft: _hoverLeft,
                        highlightIndex: _hoverIndex,
                        tooltip: _hoverTooltip(income, expenses,
                            incomeTotal, expenseTotal),
                      ),
              ),
                ),
              ),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Wrap(
                spacing: 16,
                runSpacing: 4,
                children: [
                  _caption('In', widget.money(incomeTotal),
                      AppColors.positive),
                  _caption('Out', widget.money(expenseTotal),
                      AppColors.pinkText),
                  _caption(
                    net < 0 ? 'Short by' : 'Left over',
                    widget.money(net.abs()),
                    net < 0 ? AppColors.negative : AppColors.positive,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                _tab('Expenses', !_showIncome,
                    () => setState(() => _showIncome = false)),
                const SizedBox(width: 8),
                _tab('Income', _showIncome,
                    () => setState(() => _showIncome = true)),
                const Spacer(),
                _viewToggle(Icons.swap_horiz_rounded, 'Income and expenses',
                    !_oneSide, () => setState(() => _oneSide = false)),
                const SizedBox(width: 6),
                _viewToggle(Icons.call_split_rounded, 'Selected side only',
                    _oneSide, () => setState(() => _oneSide = true)),
              ],
            ),
            const SizedBox(height: 14),
            if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Text(
                  _showIncome
                      ? 'No income in this period.'
                      : 'No expenses in this period.',
                  style: const TextStyle(color: AppColors.inkSoft),
                ),
              )
            else
              for (var i = 0; i < items.length; i++)
                _row(i, items[i], total, accent, i == items.length - 1),
          ],
        ],
      ),
    );
  }

  void _pick(Offset position) {
    for (var i = 0; i < _incomePaths.length; i++) {
      if (_incomePaths[i].contains(position)) {
        if (_hoverLeft != true || _hoverIndex != i) {
          setState(() {
            _hoverLeft = true;
            _hoverIndex = i;
          });
        }
        return;
      }
    }
    for (var i = 0; i < _expensePaths.length; i++) {
      if (_expensePaths[i].contains(position)) {
        if (_hoverLeft != false || _hoverIndex != i) {
          setState(() {
            _hoverLeft = false;
            _hoverIndex = i;
          });
        }
        return;
      }
    }
    _clearPick();
  }

  void _clearPick() {
    if (_hoverIndex == null) return;
    setState(() {
      _hoverLeft = null;
      _hoverIndex = null;
    });
  }

  String? _hoverTooltip(List<BreakdownItem> income,
      List<BreakdownItem> expenses, int incomeTotal, int expenseTotal) {
    final index = _hoverIndex;
    final left = _hoverLeft;
    if (index == null || left == null) return null;
    final items = left ? income : expenses;
    if (index >= items.length) return null;
    final item = items[index];
    final total = left ? incomeTotal : expenseTotal;
    final share = total == 0 ? 0.0 : item.amount / total * 100;
    return '${item.name} · ${widget.money(item.amount)} · '
        '${share.toStringAsFixed(share < 10 ? 1 : 0)}% of '
        '${left ? 'income' : 'spending'}';
  }

  Widget _caption(String label, String value, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('$label ',
            style: const TextStyle(color: AppColors.inkSoft, fontSize: 12)),
        Text(value,
            style: TextStyle(
                color: color, fontSize: 13, fontWeight: FontWeight.w700)),
      ],
    );
  }

  Widget _row(
      int i, BreakdownItem item, int total, Color accent, bool last) {
    final palette = _showIncome ? _incomePalette : _expensePalette;
    final color = palette[i % palette.length];
    final double share =
        total == 0 ? 0.0 : (item.amount / total).clamp(0.0, 1.0).toDouble();
    final initial = item.name.trim().isEmpty
        ? '?'
        : item.name.trim().substring(0, 1).toUpperCase();

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: last
            ? null
            : const Border(bottom: BorderSide(color: AppColors.outline)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(14),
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
                            fontWeight: FontWeight.w600, fontSize: 15)),
                    const SizedBox(height: 3),
                    Text(
                      _showIncome ? 'Income category' : 'Expense category',
                      style: const TextStyle(
                          color: AppColors.inkSoft, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '${_showIncome ? '+' : ''}${widget.money(item.amount)}',
                    style: TextStyle(
                        color: accent,
                        fontWeight: FontWeight.w700,
                        fontSize: 15),
                  ),
                  const SizedBox(height: 3),
                  Text('${(share * 100).round()}% of total',
                      style: const TextStyle(
                          color: AppColors.inkSoft, fontSize: 11)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: share,
              minHeight: 6,
              color: color,
              backgroundColor: AppColors.outline,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Painting helpers
// ---------------------------------------------------------------------------

void _label(Canvas canvas, String text, Offset at,
    {Color color = AppColors.ink,
    double size = 12,
    FontWeight weight = FontWeight.w600,
    bool alignRight = false,
    double maxWidth = 200}) {
  if (maxWidth < 24) return;
  final tp = TextPainter(
    text: TextSpan(
        text: text,
        style: TextStyle(color: color, fontSize: size, fontWeight: weight)),
    textDirection: ui.TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth);
  tp.paint(canvas, Offset(alignRight ? at.dx - tp.width : at.dx, at.dy));
}

void _percentPill(Canvas canvas, double share, Offset topLeft, Color color) {
  const w = 46.0;
  const h = 24.0;
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(topLeft.dx, topLeft.dy, w, h),
      const Radius.circular(9),
    ),
    Paint()..color = color.withValues(alpha: 0.20),
  );
  final pct = share * 100;
  final tp = TextPainter(
    text: TextSpan(
      text: '${pct.toStringAsFixed(pct < 10 ? 1 : 0)}%',
      style:
          TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700),
    ),
    textDirection: ui.TextDirection.ltr,
  )..layout();
  tp.paint(canvas,
      Offset(topLeft.dx + (w - tp.width) / 2, topLeft.dy + (h - tp.height) / 2));
}

Path _ribbon(double x0, double y0a, double y0b, double x1, double y1a,
    double y1b) {
  final mid = (x0 + x1) / 2;
  return Path()
    ..moveTo(x0, y0a)
    ..cubicTo(mid, y0a, mid, y1a, x1, y1a)
    ..lineTo(x1, y1b)
    ..cubicTo(mid, y1b, mid, y0b, x0, y0b)
    ..close();
}

/// Income flows in from the left, meets one line in the middle, and expenses
/// fan out to the right.
class _CombinedFlowPainter extends CustomPainter {
  _CombinedFlowPainter({
    required this.income,
    required this.incomeNames,
    required this.incomeAmounts,
    required this.expenses,
    required this.expenseNames,
    required this.expenseAmounts,
    required this.incomePaths,
    required this.expensePaths,
    this.highlightLeft,
    this.highlightIndex,
    this.tooltip,
  });

  final List<double> income;
  final List<String> incomeNames;
  final List<String> incomeAmounts;
  final List<double> expenses;
  final List<String> expenseNames;
  final List<String> expenseAmounts;

  /// Filled in while painting so the card can tell what the pointer is over.
  final List<Path> incomePaths;
  final List<Path> expensePaths;

  final bool? highlightLeft;
  final int? highlightIndex;
  final String? tooltip;

  @override
  void paint(Canvas canvas, Size size) {
    final inTotal = income.fold<double>(0, (a, b) => a + b);
    final outTotal = expenses.fold<double>(0, (a, b) => a + b);
    final biggest = math.max(inTotal, outTotal);
    incomePaths.clear();
    expensePaths.clear();
    if (biggest <= 0 || size.width < 200 || size.height <= 0) return;

    const pillW = 46.0;
    const pillH = 24.0;
    final double gutter = (size.width * 0.3).clamp(84.0, 190.0).toDouble();
    final xLeft = gutter;
    final xRight = size.width - gutter;
    final cx = (xLeft + xRight) / 2;
    // The block in the middle that everything flows through.
    final double half =
        ((xRight - xLeft) * 0.18).clamp(26.0, 90.0).toDouble();

    final usable = size.height * 0.84;
    final scale = usable / biggest;

    // One pipe in the middle. Its left face is as tall as everything coming
    // in, its right face as tall as everything going out, so a month that
    // spends more than it earns has a pipe that widens.
    final trunkLeft = cx - half;
    final trunkRight = cx + half;
    final inH = math.max(4.0, inTotal * scale);
    final outH = math.max(4.0, outTotal * scale);
    final inTop = (size.height - inH) / 2;
    final outTop = (size.height - outH) / 2;
    const pipeIn = Color(0xFF3E9E7A);
    const pipeOut = Color(0xFFC44BA6);

    final pipe = Path()
      ..moveTo(trunkLeft, inTop)
      ..cubicTo(cx, inTop, cx, outTop, trunkRight, outTop)
      ..lineTo(trunkRight, outTop + outH)
      ..cubicTo(cx, outTop + outH, cx, inTop + inH, trunkLeft, inTop + inH)
      ..close();
    canvas.drawPath(
      pipe,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [pipeIn, Color(0xFF8B5CF6), pipeOut],
          stops: [0.0, 0.5, 1.0],
        ).createShader(Rect.fromLTRB(
            trunkLeft, 0, trunkRight, size.height)),
    );

    void side({
      required List<double> values,
      required List<String> names,
      required List<String> amounts,
      required List<Color> palette,
      required double total,
      required bool left,
    }) {
      if (values.isEmpty || total <= 0) return;
      final n = values.length;
      final slot = size.height / n;
      final xEdge = left ? xLeft : xRight;
      final xStem = left ? trunkLeft + 0.5 : trunkRight - 0.5;
      var stackY = left ? inTop : outTop;

      for (var i = 0; i < n; i++) {
        final share = values[i] / total;
        final color = palette[i % palette.length];
        // The outer end stays inside its own lane so nothing spills over the
        // card when one category dwarfs the rest.
        final thick =
            math.min(math.max(6.0, values[i] * scale), math.max(6.0, slot - 16))
                .toDouble();
        final cy = slot * (i + 0.5);
        final e0 = cy - thick / 2;
        final e1 = cy + thick / 2;
        final s0 = stackY;
        final s1 = stackY + math.max(2.0, values[i] * scale);
        stackY = s1;

        // The curve from the category to the edge of the trunk, then the
        // straight part inside the trunk: one path, so there is no join.
        // Each ribbon runs from its category to the face of the pipe.
        final path = left
            ? _ribbon(xEdge, e0, e1, xStem, s0, s1)
            : _ribbon(xStem, s0, s1, xEdge, e0, e1);
        (left ? incomePaths : expensePaths).add(path);

        final dim = highlightIndex != null &&
            !(highlightLeft == left && highlightIndex == i);
        final strong = highlightLeft == left && highlightIndex == i;
        canvas.drawPath(
          path,
          Paint()
            ..shader = LinearGradient(
              // Its own colour at the category, the pipe's colour where it
              // joins, so the strands melt into one pipe.
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: left
                  ? [
                      color.withValues(
                          alpha: dim ? 0.12 : (strong ? 0.8 : 0.55)),
                      pipeIn.withValues(
                          alpha: dim ? 0.12 : (strong ? 1.0 : 0.85)),
                    ]
                  : [
                      pipeOut.withValues(
                          alpha: dim ? 0.12 : (strong ? 1.0 : 0.85)),
                      color.withValues(
                          alpha: dim ? 0.12 : (strong ? 0.8 : 0.55)),
                    ],
            ).createShader(
              left
                  ? Rect.fromLTRB(xEdge, 0, xStem, size.height)
                  : Rect.fromLTRB(xStem, 0, xEdge, size.height),
            ),
        );

        // Percentage pill tucked against the end of the ribbon, with the name
        // and amount beside it.
        final pillX = left ? xEdge - pillW - 6 : xEdge + 6;
        _percentPill(canvas, share, Offset(pillX, cy - pillH / 2),
            dim ? color.withValues(alpha: 0.35) : color);

        final textX = left ? pillX - 8 : pillX + pillW + 8;
        final maxW = left ? textX - 2 : size.width - textX - 2;
        _label(canvas, names[i], Offset(textX, cy - 15),
            color: dim
                ? AppColors.ink.withValues(alpha: 0.35)
                : AppColors.ink,
            alignRight: left, maxWidth: math.max(24.0, maxW));
        _label(canvas, amounts[i], Offset(textX, cy + 1),
            color: AppColors.inkSoft,
            size: 11,
            weight: FontWeight.w500,
            alignRight: left,
            maxWidth: math.max(24.0, maxW));
      }
    }

    side(
      values: income,
      names: incomeNames,
      amounts: incomeAmounts,
      palette: _incomePalette,
      total: inTotal,
      left: true,
    );
    side(
      values: expenses,
      names: expenseNames,
      amounts: expenseAmounts,
      palette: _expensePalette,
      total: outTotal,
      left: false,
    );

    final text = tooltip;
    if (text != null) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: const TextStyle(
              color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
        ),
        textDirection: ui.TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: size.width - 24);
      const padH = 12.0;
      const padV = 8.0;
      final w = tp.width + padH * 2;
      final h = tp.height + padV * 2;
      final left =
          (cx - w / 2).clamp(4.0, math.max(4.0, size.width - w - 4)).toDouble();
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(left, 6, w, h), const Radius.circular(10)),
        Paint()..color = const Color(0xE61B1840),
      );
      tp.paint(canvas, Offset(left + padH, 6 + padV));
    }
  }

  @override
  bool shouldRepaint(covariant _CombinedFlowPainter old) =>
      old.income != income ||
      old.expenses != expenses ||
      old.highlightLeft != highlightLeft ||
      old.highlightIndex != highlightIndex ||
      old.tooltip != tooltip;
}

/// One total on the left fanning out into each category on the right.
class _SideFlowPainter extends CustomPainter {
  _SideFlowPainter({
    required this.values,
    required this.names,
    required this.amounts,
    required this.palette,
    required this.headLabel,
    required this.headAmount,
  });

  final List<double> values;
  final List<String> names;
  final List<String> amounts;
  final List<Color> palette;
  final String headLabel;
  final String headAmount;

  @override
  void paint(Canvas canvas, Size size) {
    final total = values.fold<double>(0, (a, b) => a + b);
    final n = values.length;
    if (total <= 0 || n == 0 || size.width < 200 || size.height <= 0) return;

    const pillW = 46.0;
    const pillH = 24.0;
    final double x0 = (size.width * 0.16).clamp(60.0, 130.0).toDouble();
    final double gutter = (size.width * 0.32).clamp(96.0, 220.0).toDouble();
    final x1 = size.width - gutter;
    if (x1 <= x0 + 20) return;

    final stackH = size.height * 0.84;
    var stackY = (size.height - stackH) / 2;
    final slot = size.height / n;

    // The single line everything comes from.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x0 - 7, stackY, 14, stackH),
        const Radius.circular(7),
      ),
      Paint()..color = palette.first.withValues(alpha: 0.65),
    );
    _label(canvas, headLabel, Offset(x0 - 14, size.height / 2 - 18),
        color: AppColors.inkSoft,
        size: 11,
        weight: FontWeight.w500,
        alignRight: true,
        maxWidth: x0 - 16);
    _label(canvas, headAmount, Offset(x0 - 14, size.height / 2 - 4),
        size: 13, alignRight: true, maxWidth: x0 - 16);

    for (var i = 0; i < n; i++) {
      final share = values[i] / total;
      final color = palette[i % palette.length];
      final thick = math.min(
              math.max(6.0, stackH * share), math.max(6.0, slot - 16))
          .toDouble();
      final s0 = stackY;
      final s1 = stackY + stackH * share;
      stackY = s1;
      final cy = slot * (i + 0.5);

      canvas.drawPath(
        _ribbon(x0, s0, s1, x1, cy - thick / 2, cy + thick / 2),
        Paint()
          ..shader = LinearGradient(
            colors: [
              color.withValues(alpha: 0.18),
              color.withValues(alpha: 0.55),
            ],
          ).createShader(Rect.fromLTWH(x0, 0, x1 - x0, size.height)),
      );

      _percentPill(canvas, share, Offset(x1 + 6, cy - pillH / 2), color);
      final textX = x1 + 6 + pillW + 8;
      final maxW = size.width - textX - 2;
      _label(canvas, names[i], Offset(textX, cy - 15),
          maxWidth: math.max(24.0, maxW));
      _label(canvas, amounts[i], Offset(textX, cy + 1),
          color: AppColors.inkSoft,
          size: 11,
          weight: FontWeight.w500,
          maxWidth: math.max(24.0, maxW));
    }
  }

  @override
  bool shouldRepaint(covariant _SideFlowPainter old) =>
      old.values != values || old.palette != palette;
}
