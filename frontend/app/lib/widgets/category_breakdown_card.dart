import 'dart:math' as math;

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

/// Where your money came from and where it went: one bar showing how the
/// month divides up, and a list of the categories behind it.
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

  /// The slice of the bar the person is pressing, if any.
  int? _activeIndex;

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
            _shareBar(items, total),
            const SizedBox(height: 14),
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
                _tab('Expenses', !_showIncome, () {
                  setState(() {
                    _showIncome = false;
                    _activeIndex = null;
                  });
                }),
                const SizedBox(width: 8),
                _tab('Income', _showIncome, () {
                  setState(() {
                    _showIncome = true;
                    _activeIndex = null;
                  });
                }),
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

  /// One bar, divided the way the month was. Pressing a slice names it.
  Widget _shareBar(List<BreakdownItem> items, int total) {
    if (items.isEmpty || total <= 0) return const SizedBox.shrink();
    final palette = _showIncome ? _incomePalette : _expensePalette;
    final active = _activeIndex != null && _activeIndex! < items.length
        ? items[_activeIndex!]
        : null;
    final share =
        active == null ? 0.0 : (active.amount / total).clamp(0.0, 1.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: SizedBox(
            height: 22,
            child: Row(
              children: [
                for (var i = 0; i < items.length; i++)
                  Expanded(
                    // Every slice stays visible, however small the category.
                    flex: math.max(6, (items[i].amount / total * 1000).round()),
                    child: GestureDetector(
                      onTapDown: (_) => setState(
                          () => _activeIndex = _activeIndex == i ? null : i),
                      child: Container(
                        height: double.infinity,
                        margin: EdgeInsets.only(
                            right: i == items.length - 1 ? 0 : 2),
                        decoration: BoxDecoration(
                          color: palette[i % palette.length].withValues(
                              alpha: _activeIndex == null || _activeIndex == i
                                  ? 1
                                  : 0.35),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          active == null
              ? '${items.length} ${items.length == 1 ? 'category' : 'categories'} · tap the bar to see one'
              : '${active.name} · ${widget.money(active.amount)} · '
                  '${(share * 100).toStringAsFixed(share < 0.1 ? 1 : 0)}%',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: active == null ? AppColors.inkSoft : AppColors.ink,
            fontSize: 12.5,
            fontWeight: active == null ? FontWeight.w400 : FontWeight.w600,
          ),
        ),
      ],
    );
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
