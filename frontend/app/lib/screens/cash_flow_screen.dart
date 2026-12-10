import '../models/money_format.dart';
import 'dart:math' as math;

import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Cash-flow analytics for one household.
///
/// Reversals and the original transactions they reverse are excluded from
/// income and expense reporting. Transfers are not queried because they do
/// not represent money entering or leaving the household as a whole.
class CashFlowScreen extends StatefulWidget {
  const CashFlowScreen({
    super.key,
    required this.householdId,
    required this.householdName,
    required this.accounts,
    required this.initialCurrency,
  });

  final String householdId;
  final String householdName;
  final List<Map<String, dynamic>> accounts;
  final String initialCurrency;

  @override
  State<CashFlowScreen> createState() => _CashFlowScreenState();
}

class _CashFlowScreenState extends State<CashFlowScreen> {
  final SupabaseClient _client = Supabase.instance.client;

  static const _incomeColor = AppColors.positive;
  static const _expenseColor = AppColors.pinkText;
  static const _primaryColor = AppColors.violet;

  static const List<String> _periodOptions = [
    'This month',
    'Last month',
    'Last 3 months',
    'This year',
    'Custom range',
  ];

  String _period = 'This month';
  late String _currency;
  DateTimeRange? _customRange;
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _transactions = [];
  Set<String> _reversedTransactionIds = <String>{};

  @override
  void initState() {
    super.initState();
    final currencies = _availableCurrencies;
    _currency = currencies.contains(widget.initialCurrency)
        ? widget.initialCurrency
        : currencies.first;
    _loadCashFlow();
  }

  @override
  void didUpdateWidget(covariant CashFlowScreen oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.initialCurrency != widget.initialCurrency) {
      _currency = widget.initialCurrency;
    }
  }

  List<String> get _availableCurrencies {
    final values = widget.accounts
        .map((account) => account['currency_code']?.toString() ?? '')
        .where((value) => value.isNotEmpty)
        .toSet();

    values.add(widget.initialCurrency);

    final currencies = values.toList()..sort();
    return currencies;
  }

  Map<String, dynamic> get _accountsById => {
        for (final account in widget.accounts)
          account['id'].toString(): account,
      };

  DateTimeRange get _effectiveRange {
    final now = DateTime.now();
    switch (_period) {
      case 'Last month':
        final firstOfThisMonth = DateTime(now.year, now.month, 1);
        return DateTimeRange(
          start: DateTime(now.year, now.month - 1, 1),
          end: firstOfThisMonth.subtract(const Duration(days: 1)),
        );
      case 'Last 3 months':
        return DateTimeRange(
          start: DateTime(now.year, now.month - 2, 1),
          end: DateTime(now.year, now.month, now.day),
        );
      case 'This year':
        return DateTimeRange(
          start: DateTime(now.year, 1, 1),
          end: DateTime(now.year, now.month, now.day),
        );
      case 'Custom range':
        return _customRange ??
            DateTimeRange(
              start: DateTime(now.year, now.month, 1),
              end: DateTime(now.year, now.month, now.day),
            );
      default:
        return DateTimeRange(
          start: DateTime(now.year, now.month, 1),
          end: DateTime(now.year, now.month, now.day),
        );
    }
  }

  Future<void> _loadCashFlow() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final range = _effectiveRange;
      final start = DateFormat('yyyy-MM-dd').format(range.start);
      final end = DateFormat('yyyy-MM-dd').format(range.end);

      // Transfers are intentionally excluded from cash-flow totals.
      final rows = await _client
          .from('transactions')
          .select(
            'id, transaction_type, account_id, amount_minor, currency_code, '
            'category_name, description, transaction_date, reversal_of_id',
          )
          .eq('household_id', widget.householdId)
          .inFilter('transaction_type', ['income', 'expense'])
          .gte('transaction_date', start)
          .lte('transaction_date', end)
          .order('transaction_date', ascending: false);

      // Fetch all reversal links for this household, including reversals
      // whose original transaction may be outside the selected date range.
      final reversalRows = await _client
          .from('transactions')
          .select('reversal_of_id')
          .eq('household_id', widget.householdId)
          .not('reversal_of_id', 'is', null);

      final reversedIds = reversalRows
          .map((row) => row['reversal_of_id']?.toString())
          .whereType<String>()
          .toSet();

      if (!mounted) return;
      setState(() {
        _transactions = List<Map<String, dynamic>>.from(rows);
        _reversedTransactionIds = reversedIds;
        _loading = false;
      });
    } on PostgrestException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  List<Map<String, dynamic>> get _eligibleTransactions =>
      _transactions.where((row) {
        final isReversal = row['reversal_of_id'] != null;
        final originalWasReversed =
            _reversedTransactionIds.contains(row['id']?.toString());
        return !isReversal && !originalWasReversed;
      }).toList();

  List<Map<String, dynamic>> get _currencyTransactions => _eligibleTransactions
      .where((row) => row['currency_code'] == _currency)
      .toList();

  int _totalFor(String type) => _currencyTransactions
      .where((row) => row['transaction_type'] == type)
      .fold<int>(
        0,
        (total, row) => total + ((row['amount_minor'] as num?)?.toInt() ?? 0),
      );

  int get _incomeTotal => _totalFor('income');
  int get _expenseTotal => _totalFor('expense');
  int get _netCashFlow => _incomeTotal - _expenseTotal;

  String _money(int minor, String currency) {
    final amount = minor / 100;
    try {
      return moneyFormat(currency, decimalDigits: 2)
          .format(amount);
    } catch (_) {
      return '$currency ${amount.toStringAsFixed(2)}';
    }
  }

  String _accountName(Object? id) {
    if (id == null) return 'Account';
    return _accountsById[id.toString()]?['name']?.toString() ?? 'Account';
  }

  Future<void> _changePeriod(String? value) async {
    if (value == null) return;
    if (value == 'Custom range') {
      final now = DateTime.now();
      final picked = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2000),
        lastDate: DateTime(now.year + 1, 12, 31),
        initialDateRange: _customRange ?? _effectiveRange,
        helpText: 'Choose cash-flow date range',
      );
      if (picked == null || !mounted) return;
      setState(() {
        _customRange = picked;
        _period = value;
      });
    } else {
      setState(() => _period = value);
    }
    await _loadCashFlow();
  }

  Future<void> _changeCurrency(String? value) async {
    if (value == null || value == _currency) return;
    setState(() => _currency = value);
  }

  bool get _usesDailyBuckets {
    final range = _effectiveRange;
    return range.end.difference(range.start).inDays + 1 <= 35;
  }

  List<_FlowBucket> get _chartBuckets {
    final range = _effectiveRange;
    final useDaily = _usesDailyBuckets;

    DateTime cursor = useDaily
        ? DateTime(range.start.year, range.start.month, range.start.day)
        : DateTime(range.start.year, range.start.month);

    final lastBucket = useDaily
        ? DateTime(range.end.year, range.end.month, range.end.day)
        : DateTime(range.end.year, range.end.month);

    final buckets = <DateTime, _FlowBucket>{};

    // Create an empty bucket for every day or month.
    while (!cursor.isAfter(lastBucket)) {
      buckets[cursor] = _FlowBucket(startDate: cursor);

      cursor = useDaily
          ? cursor.add(const Duration(days: 1))
          : DateTime(cursor.year, cursor.month + 1);
    }

    // Add eligible transactions to their respective buckets.
    for (final row in _currencyTransactions) {
      final date = DateTime.tryParse(
        row['transaction_date']?.toString() ?? '',
      );

      if (date == null) continue;

      final key = useDaily
          ? DateTime(date.year, date.month, date.day)
          : DateTime(date.year, date.month);

      final bucket = buckets[key];
      if (bucket == null) continue;

      final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;

      if (row['transaction_type'] == 'income') {
        bucket.income += amount;
      } else if (row['transaction_type'] == 'expense') {
        bucket.expenses += amount;
      }
    }

    return buckets.values.toList();
  }

  List<_CategoryTotal> get _categoryTotals {
    final totals = <String, int>{};
    for (final row in _currencyTransactions) {
      if (row['transaction_type'] != 'expense') continue;
      final category = row['category_name']?.toString().trim();
      final label =
          (category == null || category.isEmpty) ? 'Uncategorised' : category;
      totals[label] =
          (totals[label] ?? 0) + ((row['amount_minor'] as num?)?.toInt() ?? 0);
    }
    final result = totals.entries
        .map(
            (entry) => _CategoryTotal(category: entry.key, amount: entry.value))
        .toList()
      ..sort((a, b) => b.amount.compareTo(a.amount));
    return result.take(8).toList();
  }

  Widget _metricCard({
    required String label,
    required String value,
    required IconData icon,
    required Color color,
    String? footnote,
  }) {
    return SoftCard(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.11),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12)),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(value,
                      maxLines: 1,
                      style: const TextStyle(
                          fontSize: 19, fontWeight: FontWeight.w700)),
                ),
                if (footnote != null) ...[
                  const SizedBox(height: 2),
                  Text(footnote,
                      style: const TextStyle(
                          color: AppColors.inkSoft, fontSize: 11)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metricRow(List<Widget> cards) {
    return LayoutBuilder(builder: (context, c) {
      const gap = 14.0;
      final cols = c.maxWidth >= 900 ? 4 : 2;
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final card in cards) SizedBox(width: w, child: card)],
      );
    });
  }

  Widget _sectionCard(
      {required String title, required Widget child, IconData? icon}) {
    return SoftCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, color: AppColors.violet, size: 20),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(title,
                    style: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  Widget _monthlyChart() {
    final buckets = _chartBuckets;
    final useDaily = _usesDailyBuckets;

    final maxValue = buckets.fold<int>(
      0,
      (largest, item) =>
          math.max(largest, math.max(item.income, item.expenses)),
    );

    final chartTitle =
        useDaily ? 'Daily income vs expenses' : 'Monthly income vs expenses';

    if (buckets.isEmpty ||
        buckets.every(
          (item) => item.income == 0 && item.expenses == 0,
        )) {
      return _sectionCard(
        title: chartTitle,
        icon: Icons.bar_chart_rounded,
        child: const Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Center(
            child: Text('No income or expense activity in this period.'),
          ),
        ),
      );
    }

    final minChartWidth = buckets.length * (useDaily ? 38.0 : 82.0);

    return _sectionCard(
      title: chartTitle,
      icon: Icons.bar_chart_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 18,
            children: [
              _legendDot('Income', _incomeColor),
              _legendDot('Expenses', _expenseColor),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            useDaily
                ? 'Daily totals · Hover or tap a bar for details'
                : 'Monthly totals · Hover or tap a bar for details',
            style: TextStyle(
              color: AppColors.inkSoft,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context, constraints) {
            final chartWidth = math.max(constraints.maxWidth, minChartWidth);
            return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Container(
              width: chartWidth,
              height: 200,
              padding: const EdgeInsets.only(top: 6),
              decoration: BoxDecoration(
                color: AppColors.background.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: buckets.map((item) {
                  final incomeHeight =
                      maxValue == 0 ? 0.0 : item.income / maxValue * 132;

                  final expenseHeight =
                      maxValue == 0 ? 0.0 : item.expenses / maxValue * 132;

                  final label = useDaily
                      ? DateFormat('d').format(item.startDate)
                      : DateFormat('MMM yy').format(item.startDate);

                  final fullDate = useDaily
                      ? DateFormat('EEE, d MMM yyyy').format(item.startDate)
                      : DateFormat('MMMM yyyy').format(item.startDate);

                  return Expanded(
                    child: Tooltip(
                      message: '$fullDate\n'
                          'Income: ${_money(item.income, _currency)}\n'
                          'Expenses: ${_money(item.expenses, _currency)}',
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: useDaily ? 3 : 7,
                        ),
                        child: Column(
                          children: [
                            Expanded(
                              child: Align(
                                alignment: Alignment.bottomCenter,
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    _chartBar(
                                      incomeHeight,
                                      _incomeColor,
                                      width: useDaily ? 8 : 17,
                                    ),
                                    SizedBox(width: useDaily ? 3 : 5),
                                    _chartBar(
                                      expenseHeight,
                                      _expenseColor,
                                      width: useDaily ? 8 : 17,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 9),
                            Text(
                              label,
                              style: TextStyle(
                                color: AppColors.inkSoft,
                                fontSize: useDaily ? 10 : 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          );
          }),
        ],
      ),
    );
  }

  Widget _chartBar(
    double height,
    Color color, {
    double width = 17,
  }) {
    return Container(
      width: width,
      height: height == 0 ? 2.0 : math.max(4.0, height),
      decoration: BoxDecoration(
        color: color,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(5),
        ),
      ),
    );
  }

  Widget _legendDot(String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 7),
        Text(label,
            style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
      ],
    );
  }

  Widget _categoryBreakdown() {
    final categories = _categoryTotals;

    if (categories.isEmpty) {
      return _sectionCard(
        title: 'Expenses by category',
        icon: Icons.pie_chart_outline_rounded,
        child: const Padding(
          padding: EdgeInsets.symmetric(vertical: 22),
          child: Center(
            child: Text('No expense categories in this period.'),
          ),
        ),
      );
    }

    final totalExpenses = _expenseTotal;

    return _sectionCard(
      title: 'Expenses by category',
      icon: Icons.pie_chart_outline_rounded,
      child: Column(
        children: categories.map((item) {
          final percentage =
              totalExpenses == 0 ? 0.0 : (item.amount / totalExpenses) * 100;

          final progress = (percentage / 100).clamp(0.0, 1.0);

          return Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.category,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          _money(item.amount, _currency),
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          '${percentage.toStringAsFixed(1)}% of total',
                          style: TextStyle(
                            color: AppColors.inkSoft,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 7),
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 9,
                    color: _expenseColor,
                    backgroundColor: AppColors.outline,
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _recentActivity() {
    final rows = _currencyTransactions.take(10).toList();
    return _sectionCard(
      title: 'Included transactions',
      icon: Icons.receipt_long_outlined,
      child: rows.isEmpty
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                  child: Text('No eligible transactions in this period.')),
            )
          : Column(
              children: rows.map((row) {
                final isIncome = row['transaction_type'] == 'income';
                final color = isIncome ? _incomeColor : _expenseColor;
                final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;
                final date = DateTime.tryParse(
                    row['transaction_date']?.toString() ?? '');
                final category = row['category_name']?.toString();
                final description = row['description']?.toString().trim();
                final title = (description == null || description.isEmpty)
                    ? ((category == null || category.isEmpty)
                        ? 'Transaction'
                        : category)
                    : description;
                return Container(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  decoration: const BoxDecoration(
                    border:
                        Border(bottom: BorderSide(color: AppColors.outline)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.11),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                            isIncome ? Icons.south_west : Icons.north_east,
                            color: color,
                            size: 20),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 15)),
                            const SizedBox(height: 3),
                            Text(
                              '${category ?? 'Uncategorised'} · ${_accountName(row['account_id'])} · ${date == null ? '' : DateFormat('d MMM yyyy').format(date)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: AppColors.inkSoft, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        '${isIncome ? '+' : '−'}${_money(amount, _currency)}',
                        style: TextStyle(
                            color: color,
                            fontWeight: FontWeight.w700,
                            fontSize: 15),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final range = _effectiveRange;
    final dateLabel =
        '${DateFormat('d MMM yyyy').format(range.start)} – ${DateFormat('d MMM yyyy').format(range.end)}';

    return RefreshIndicator(
      onRefresh: _loadCashFlow,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1250),
          child: ListView(
            key: const PageStorageKey<String>('cash-flow-page-list'),
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 40),
            children: [
              ScreenTitle(title: 'Cash Flow', subtitle: 'Understand money coming in and going out of ${widget.householdName}.'),
              const SizedBox(height: 18),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 190,
                    child: DropdownButtonFormField<String>(
                      initialValue: _period,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Reporting period',
                        prefixIcon: Icon(Icons.date_range),
                      ),
                      items: _periodOptions
                          .map((value) => DropdownMenuItem(
                                value: value,
                                child: Text(value),
                              ))
                          .toList(),
                      onChanged: _loading ? null : _changePeriod,
                    ),
                  ),
                  SizedBox(
                    width: 145,
                    child: DropdownButtonFormField<String>(
                      initialValue: _currency,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Currency',
                        prefixIcon: Icon(Icons.currency_exchange),
                      ),
                      items: _availableCurrencies
                          .map((value) => DropdownMenuItem(
                                value: value,
                                child: Text(value),
                              ))
                          .toList(),
                      onChanged: _loading ? null : _changeCurrency,
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _loading ? null : _loadCashFlow,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Refresh'),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(dateLabel,
                        style: TextStyle(
                            color: AppColors.inkSoft, fontSize: 12)),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(48),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_error != null)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        const Icon(Icons.cloud_off_outlined, size: 36),
                        const SizedBox(height: 8),
                        const Text('Could not load cash-flow data'),
                        const SizedBox(height: 6),
                        SelectableText(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: _loadCashFlow,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Try again'),
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                _metricRow([
                    _metricCard(
                      label: 'Total income',
                      value: _money(_incomeTotal, _currency),
                      icon: Icons.trending_up,
                      color: _incomeColor,
                    ),
                    _metricCard(
                      label: 'Total expenses',
                      value: _money(_expenseTotal, _currency),
                      icon: Icons.trending_down,
                      color: _expenseColor,
                    ),
                    _metricCard(
                      label: 'Net cash flow',
                      value:
                          '${_netCashFlow < 0 ? '−' : '+'}${_money(_netCashFlow.abs(), _currency)}',
                      icon: _netCashFlow >= 0
                          ? Icons.account_balance_wallet_outlined
                          : Icons.warning_amber_rounded,
                      color: _netCashFlow >= 0 ? _incomeColor : _expenseColor,
                      footnote: _netCashFlow < 0 ? 'Net outflow' : 'Net inflow',
                    ),
                    _metricCard(
                      label: 'Transactions included',
                      value: '${_currencyTransactions.length}',
                      icon: Icons.receipt_long_outlined,
                      color: _primaryColor,
                      footnote: 'Income and expenses only',
                    ),
                ]),
                const SizedBox(height: 18),
                _monthlyChart(),
                const SizedBox(height: 16),
                _categoryBreakdown(),
                const SizedBox(height: 16),
                _recentActivity(),
                const SizedBox(height: 12),
                Text(
                  'Reporting note: transfers are excluded. Reversal entries and the original transactions they reverse are both excluded from income and expense totals. Account balances are not changed by this report.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _FlowBucket {
  _FlowBucket({required this.startDate});

  final DateTime startDate;
  int income = 0;
  int expenses = 0;
}

class _CategoryTotal {
  const _CategoryTotal({required this.category, required this.amount});

  final String category;
  final int amount;
}
