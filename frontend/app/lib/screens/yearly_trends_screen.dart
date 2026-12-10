import '../models/money_format.dart';
import 'dart:math' as math;

import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import '../widgets/category_breakdown_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Year-by-year income, expense and savings trends for one household.
///
/// Data is read through the signed-in user's existing RLS policies. Transfers,
/// reversal rows and the original transactions cancelled by reversals are
/// excluded from all totals and charts. Currency values are never converted.
class YearlyTrendsScreen extends StatefulWidget {
  const YearlyTrendsScreen({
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
  State<YearlyTrendsScreen> createState() => _YearlyTrendsScreenState();
}

class _YearlyTrendsScreenState extends State<YearlyTrendsScreen> {
  static const _incomeColor = AppColors.positive;
  static const _expenseColor = AppColors.pinkText;
  static const _primaryColor = AppColors.violet;

  final SupabaseClient _client = Supabase.instance.client;

  late int _year;
  late String _currency;
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _transactions = [];
  Set<String> _reversedIds = <String>{};

  @override
  void initState() {
    super.initState();
    final currencies = _availableCurrencies;
    _currency = currencies.contains(widget.initialCurrency)
        ? widget.initialCurrency
        : currencies.first;
    _year = DateTime.now().year;
    _loadYear();
  }

  @override
  void didUpdateWidget(covariant YearlyTrendsScreen oldWidget) {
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

  List<int> get _availableYears {
    final currentYear = DateTime.now().year;
    return List<int>.generate(10, (index) => currentYear - index);
  }

  DateTime get _queryStart => DateTime(_year - 1, 1, 1);

  DateTime get _rangeEnd {
    final now = DateTime.now();
    return _year == now.year
        ? DateTime(now.year, now.month, now.day)
        : DateTime(_year, 12, 31);
  }

  DateTime get _previousYearEnd {
    final end = _rangeEnd;
    final lastDay = DateTime(_year - 1, end.month + 1, 0).day;
    final day = end.day < lastDay ? end.day : lastDay;
    return DateTime(_year - 1, end.month, day);
  }

  String _dateKey(DateTime date) => DateFormat('yyyy-MM-dd').format(date);

  Future<List<Map<String, dynamic>>> _fetchYearTransactions(
    String start,
    String end,
  ) async {
    const pageSize = 500;
    final result = <Map<String, dynamic>>[];
    var offset = 0;

    while (true) {
      final rows = await _client
          .from('transactions')
          .select(
            'id, transaction_type, amount_minor, currency_code, '
            'category_name, description, transaction_date, reversal_of_id',
          )
          .eq('household_id', widget.householdId)
          .inFilter('transaction_type', ['income', 'expense'])
          .gte('transaction_date', start)
          .lte('transaction_date', end)
          .order('transaction_date', ascending: true)
          .order('id', ascending: true)
          .range(offset, offset + pageSize - 1);

      final page = List<Map<String, dynamic>>.from(rows);
      result.addAll(page);
      if (page.length < pageSize) break;
      offset += pageSize;
    }

    return result;
  }

  Future<Set<String>> _fetchReversedIds() async {
    const pageSize = 500;
    final result = <String>{};
    var offset = 0;

    while (true) {
      final rows = await _client
          .from('transactions')
          .select('reversal_of_id')
          .eq('household_id', widget.householdId)
          .not('reversal_of_id', 'is', null)
          .order('id', ascending: true)
          .range(offset, offset + pageSize - 1);

      final page = List<Map<String, dynamic>>.from(rows);
      result.addAll(
        page
            .map((row) => row['reversal_of_id']?.toString())
            .whereType<String>(),
      );
      if (page.length < pageSize) break;
      offset += pageSize;
    }

    return result;
  }

  Future<void> _loadYear() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final results = await Future.wait([
        _fetchYearTransactions(_dateKey(_queryStart), _dateKey(_rangeEnd)),
        _fetchReversedIds(),
      ]);

      if (!mounted) return;
      setState(() {
        _transactions = results[0] as List<Map<String, dynamic>>;
        _reversedIds = results[1] as Set<String>;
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

  List<Map<String, dynamic>> get _eligibleTransactions => _transactions
      .where((row) =>
          row['reversal_of_id'] == null &&
          !_reversedIds.contains(row['id']?.toString()))
      .toList();

  List<Map<String, dynamic>> get _currencyTransactions =>
      _eligibleTransactions.where((row) {
        final date =
            DateTime.tryParse(row['transaction_date']?.toString() ?? '');
        return row['currency_code'] == _currency && date?.year == _year;
      }).toList();

  List<Map<String, dynamic>> get _previousYearCurrencyTransactions =>
      _eligibleTransactions.where((row) {
        final date =
            DateTime.tryParse(row['transaction_date']?.toString() ?? '');
        return row['currency_code'] == _currency &&
            date?.year == _year - 1 &&
            date != null &&
            !date.isAfter(_previousYearEnd);
      }).toList();

  int _totalFor(String type) => _currencyTransactions
      .where((row) => row['transaction_type'] == type)
      .fold<int>(
        0,
        (total, row) => total + ((row['amount_minor'] as num?)?.toInt() ?? 0),
      );

  int get _incomeTotal => _totalFor('income');
  int get _expenseTotal => _totalFor('expense');
  int get _netTotal => _incomeTotal - _expenseTotal;

  int _previousTotalFor(String type) => _previousYearCurrencyTransactions
      .where((row) => row['transaction_type'] == type)
      .fold<int>(
        0,
        (total, row) => total + ((row['amount_minor'] as num?)?.toInt() ?? 0),
      );

  int get _previousIncomeTotal => _previousTotalFor('income');
  int get _previousExpenseTotal => _previousTotalFor('expense');
  int get _previousNetTotal => _previousIncomeTotal - _previousExpenseTotal;

  int get _monthsElapsed {
    final now = DateTime.now();
    return _year == now.year ? now.month : 12;
  }

  double get _savingsRate =>
      _incomeTotal == 0 ? 0 : (_netTotal / _incomeTotal) * 100;

  String _money(int minor) {
    final amount = minor / 100;
    try {
      return moneyFormat(_currency, decimalDigits: 2)
          .format(amount);
    } catch (_) {
      return '$_currency ${amount.toStringAsFixed(2)}';
    }
  }

  List<_YearMonth> get _monthlyTotals {
    final buckets = <_YearMonth>[
      for (var month = 1; month <= _monthsElapsed; month++)
        _YearMonth(month: DateTime(_year, month)),
    ];
    final byMonth = {for (final bucket in buckets) bucket.month.month: bucket};

    for (final row in _currencyTransactions) {
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
      if (date == null || date.year != _year) continue;
      final bucket = byMonth[date.month];
      if (bucket == null) continue;
      final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;
      if (row['transaction_type'] == 'income') {
        bucket.income += amount;
      } else if (row['transaction_type'] == 'expense') {
        bucket.expenses += amount;
      }
    }

    return buckets;
  }

  List<_YearCategory> _categoryTotals(String type) {
    final totals = <String, int>{};
    for (final row in _currencyTransactions) {
      if (row['transaction_type'] != type) continue;
      final raw = row['category_name']?.toString().trim();
      final category = raw == null || raw.isEmpty ? 'Uncategorised' : raw;
      totals[category] = (totals[category] ?? 0) +
          ((row['amount_minor'] as num?)?.toInt() ?? 0);
    }

    final items = totals.entries
        .map((entry) => _YearCategory(category: entry.key, amount: entry.value))
        .toList()
      ..sort((a, b) => b.amount.compareTo(a.amount));
    return items.take(6).toList();
  }

  Future<void> _changeYear(int? value) async {
    if (value == null || value == _year) return;
    setState(() => _year = value);
    await _loadYear();
  }

  void _changeCurrency(String? value) {
    if (value == null || value == _currency) return;
    setState(() => _currency = value);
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

  Widget _sectionCard({
    required String title,
    required IconData icon,
    required Widget child,
  }) {
    return SoftCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: AppColors.violet, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(title,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    )),
              ),
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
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

  Widget _chartBar(double height, Color color) {
    return Container(
      width: 15,
      height: height <= 0 ? 2.0 : math.max(4.0, height),
      decoration: BoxDecoration(
        color: color,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(5)),
      ),
    );
  }

  Widget _monthlyChart() {
    final months = _monthlyTotals;
    var maxValue = 0;
    for (final item in months) {
      if (item.income > maxValue) maxValue = item.income;
      if (item.expenses > maxValue) maxValue = item.expenses;
    }

    return _sectionCard(
      title: 'Monthly income vs expenses',
      icon: Icons.bar_chart_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 18,
            runSpacing: 8,
            children: [
              _legendDot('Income', _incomeColor),
              _legendDot('Expenses', _expenseColor),
            ],
          ),
          const SizedBox(height: 16),
          if (months.every((item) => item.income == 0 && item.expenses == 0))
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 22),
              child: Center(child: Text('No monthly activity for this year.')),
            )
          else
            LayoutBuilder(builder: (context, constraints) {
              return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Container(
                width: math.max(constraints.maxWidth, months.length * 62.0),
                height: 230,
                padding: const EdgeInsets.only(top: 8),
                decoration: BoxDecoration(
                  color: AppColors.background.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: months.map((item) {
                    final incomeHeight =
                        maxValue == 0 ? 0.0 : item.income / maxValue * 145;
                    final expenseHeight =
                        maxValue == 0 ? 0.0 : item.expenses / maxValue * 145;
                    return Expanded(
                      child: Tooltip(
                        message:
                            '${DateFormat('MMMM yyyy').format(item.month)}\n'
                            'Income: ${_money(item.income)}\n'
                            'Expenses: ${_money(item.expenses)}\n'
                            'Net: ${_money(item.income - item.expenses)}',
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 5),
                          child: Column(
                            children: [
                              Expanded(
                                child: Align(
                                  alignment: Alignment.bottomCenter,
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      _chartBar(incomeHeight, _incomeColor),
                                      const SizedBox(width: 4),
                                      _chartBar(expenseHeight, _expenseColor),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 9),
                              Text(
                                DateFormat('MMM').format(item.month),
                                style: TextStyle(
                                  color: AppColors.inkSoft,
                                  fontSize: 11,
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

  Widget _categorySection(String type) {
    final items = _categoryTotals(type);
    final total = type == 'income' ? _incomeTotal : _expenseTotal;
    final color = type == 'income' ? _incomeColor : _expenseColor;
    final label =
        type == 'income' ? 'Top income categories' : 'Top expense categories';

    if (items.isEmpty) {
      return _sectionCard(
        title: label,
        icon: Icons.pie_chart_outline_rounded,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Center(
            child: Text(
                'No ${type == 'income' ? 'income' : 'expense'} records for this year.'),
          ),
        ),
      );
    }

    return _sectionCard(
      title: label,
      icon: Icons.pie_chart_outline_rounded,
      child: Column(
        children: items.map((item) {
          final percentage = total == 0 ? 0.0 : item.amount / total * 100;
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
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(_money(item.amount),
                            style:
                                const TextStyle(fontWeight: FontWeight.w700)),
                        Text('${percentage.toStringAsFixed(1)}%',
                            style: TextStyle(
                                color: AppColors.inkSoft, fontSize: 11)),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 7),
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: LinearProgressIndicator(
                    value: (percentage / 100).clamp(0.0, 1.0),
                    minHeight: 9,
                    color: color,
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

  Widget _yearComparisonTile({
    required String label,
    required int current,
    required int previous,
    required Color color,
    required bool increaseIsPositive,
  }) {
    final difference = current - previous;
    final differenceColor = difference == 0
        ? AppColors.inkSoft
        : ((difference > 0) == increaseIsPositive
            ? _incomeColor
            : _expenseColor);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(
                  color: AppColors.inkSoft,
                  fontSize: 12,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(_money(current),
                style: TextStyle(
                    color: color, fontSize: 20, fontWeight: FontWeight.w700)),
          ),
          const SizedBox(height: 4),
          Text('Previous year: ${_money(previous)}',
              style:
                  const TextStyle(color: AppColors.inkSoft, fontSize: 12)),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: differenceColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(
              '${difference < 0 ? '−' : '+'}${_money(difference.abs())}',
              style: TextStyle(
                color: differenceColor,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _yearOverYearSection() {
    final previousPeriod = '1 Jan ${_year - 1} – '
        '${DateFormat('d MMM yyyy').format(_previousYearEnd)}';

    return _sectionCard(
      title: 'Compared with previous year',
      icon: Icons.compare_arrows_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Current period: $yearLabel · Previous period: $previousPeriod',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
          ),
          const SizedBox(height: 12),
          _comparisonRow([
              _yearComparisonTile(
                label: 'Income',
                current: _incomeTotal,
                previous: _previousIncomeTotal,
                color: _incomeColor,
                increaseIsPositive: true,
              ),
              _yearComparisonTile(
                label: 'Expenses',
                current: _expenseTotal,
                previous: _previousExpenseTotal,
                color: _expenseColor,
                increaseIsPositive: false,
              ),
              _yearComparisonTile(
                label: 'Net savings',
                current: _netTotal,
                previous: _previousNetTotal,
                color: _netTotal < 0 ? _expenseColor : _incomeColor,
                increaseIsPositive: true,
              ),
          ]),
        ],
      ),
    );
  }

  Widget _comparisonRow(List<Widget> cards) {
    return LayoutBuilder(builder: (context, c) {
      const gap = 12.0;
      final cols = c.maxWidth >= 640 ? cards.length : 1;
      final w = (c.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final card in cards) SizedBox(width: w, child: card)],
      );
    });
  }

  String get yearLabel => _year == DateTime.now().year
      ? '1 Jan $_year – ${DateFormat('d MMM yyyy').format(_rangeEnd)}'
      : '1 Jan $_year – 31 Dec $_year';

  Widget _monthlyBreakdown() {
    final months = _monthlyTotals;
    final activeMonths =
        months.where((item) => item.income > 0 || item.expenses > 0).length;

    return _sectionCard(
      title: 'Month-by-month breakdown',
      icon: Icons.calendar_month_outlined,
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '$activeMonths active month${activeMonths == 1 ? '' : 's'} out of ${months.length}',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
              ),
              Text('Net = income − expenses',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 11)),
            ],
          ),
          const SizedBox(height: 8),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Container(
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.outline),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                children: [
                  Container(
                    color: AppColors.background,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    child: const Row(
                      children: [
                        Expanded(
                            flex: 2,
                            child: Text('Month',
                                style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13))),
                        Expanded(
                            flex: 3,
                            child: Text('Income',
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13))),
                        Expanded(
                            flex: 3,
                            child: Text('Expenses',
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13))),
                        Expanded(
                            flex: 3,
                            child: Text('Net',
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13))),
                      ],
                    ),
                  ),
                  for (var i = 0; i < months.length; i++)
                    _breakdownRow(months[i], i.isOdd),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _breakdownRow(_YearMonth item, bool shaded) {
    final net = item.income - item.expenses;
    final idle = item.income == 0 && item.expenses == 0;
    final netColor = idle
        ? AppColors.inkSoft
        : (net < 0 ? _expenseColor : _incomeColor);
    Widget cell(String text, int flex, {Color? color, bool bold = false}) =>
        Expanded(
          flex: flex,
          child: Text(
            text,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
              color: idle ? AppColors.inkSoft.withValues(alpha: 0.6) : color,
            ),
          ),
        );
    return Container(
      color: shaded ? AppColors.background.withValues(alpha: 0.5) : Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(
              DateFormat('MMM').format(item.month),
              style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: idle ? AppColors.inkSoft : AppColors.ink),
            ),
          ),
          cell(_money(item.income), 3, color: _incomeColor),
          cell(_money(item.expenses), 3, color: _expenseColor),
          cell('${net < 0 ? '−' : '+'}${_money(net.abs())}', 3,
              color: netColor, bold: true),
        ],
      ),
    );
  }

  Widget _miniAmount(String label, int amount, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('$label ',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 11)),
        Text(
          _money(amount),
          style: TextStyle(
              color: color, fontSize: 11, fontWeight: FontWeight.w700),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final dateLabel = yearLabel;
    final monthsLabel =
        _year == DateTime.now().year ? 'Year to date' : 'Full year';

    return RefreshIndicator(
      onRefresh: _loadYear,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1250),
          child: ListView(
            key: const PageStorageKey<String>('yearly-trends-page-list'),
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 40),
            children: [
              ScreenTitle(title: 'Yearly Trends', subtitle: 'Explore yearly income, expenses and savings patterns for ${widget.householdName}.'),
              const SizedBox(height: 18),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 150,
                    child: DropdownButtonFormField<int>(
                      initialValue: _year,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Year',
                        prefixIcon: Icon(Icons.calendar_today_outlined),
                      ),
                      items: _availableYears
                          .map((value) => DropdownMenuItem(
                                value: value,
                                child: Text(value.toString()),
                              ))
                          .toList(),
                      onChanged: _loading ? null : _changeYear,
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
                    onPressed: _loading ? null : _loadYear,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Refresh'),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      '$dateLabel · $monthsLabel',
                      style:
                          TextStyle(color: AppColors.inkSoft, fontSize: 12),
                    ),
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
                        const Text('Could not load yearly trend data'),
                        const SizedBox(height: 6),
                        SelectableText(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: _loadYear,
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
                      label: 'Yearly income',
                      value: _money(_incomeTotal),
                      icon: Icons.trending_up,
                      color: _incomeColor,
                      footnote: '$_monthsElapsed months',
                    ),
                    _metricCard(
                      label: 'Yearly expenses',
                      value: _money(_expenseTotal),
                      icon: Icons.trending_down,
                      color: _expenseColor,
                      footnote: '$_monthsElapsed months',
                    ),
                    _metricCard(
                      label: _netTotal < 0 ? 'Net deficit' : 'Net savings',
                      value:
                          '${_netTotal < 0 ? '−' : '+'}${_money(_netTotal.abs())}',
                      icon: Icons.account_balance_wallet_outlined,
                      color: _netTotal < 0 ? _expenseColor : _incomeColor,
                      footnote: _netTotal < 0
                          ? 'Expenses exceed income'
                          : 'Income exceeds expenses',
                    ),
                    _metricCard(
                      label: 'Savings rate',
                      value: '${_savingsRate.toStringAsFixed(1)}%',
                      icon: Icons.savings_outlined,
                      color: _savingsRate < 0 ? _expenseColor : _primaryColor,
                      footnote: 'Net savings ÷ income',
                    ),
                ]),
                const SizedBox(height: 16),
                _monthlyChart(),
                const SizedBox(height: 16),
                _yearOverYearSection(),
                const SizedBox(height: 16),
                CategoryBreakdownCard(
                  income: [
                    for (final i in _categoryTotals('income'))
                      BreakdownItem(i.category, i.amount),
                  ],
                  expenses: [
                    for (final i in _categoryTotals('expense'))
                      BreakdownItem(i.category, i.amount),
                  ],
                  money: (v) => _money(v),
                  periodLabel: yearLabel,
                ),
                const SizedBox(height: 16),
                LayoutBuilder(builder: (context, c) {
                  if (c.maxWidth < 900) {
                    return Column(children: [
                      _categorySection('expense'),
                      const SizedBox(height: 16),
                      _categorySection('income'),
                    ]);
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _categorySection('expense')),
                      const SizedBox(width: 16),
                      Expanded(child: _categorySection('income')),
                    ],
                  );
                }),
                const SizedBox(height: 16),
                _monthlyBreakdown(),
                const SizedBox(height: 12),
                Text(
                  'Reporting note: transfers are excluded. Reversal entries and the original transactions they reverse are excluded from yearly totals. Data is limited to transactions visible under your household role. Currency totals are kept separate and are not converted. The current year includes activity through today only.',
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

class _YearMonth {
  _YearMonth({required this.month});
  final DateTime month;
  int income = 0;
  int expenses = 0;
}

class _YearCategory {
  const _YearCategory({required this.category, required this.amount});
  final String category;
  final int amount;
}
