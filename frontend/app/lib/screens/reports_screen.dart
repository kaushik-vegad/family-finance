import '../models/money_format.dart';
import 'dart:math' as math;

import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import '../widgets/category_breakdown_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:family_finance/services/currency_conversion_service.dart';

/// Household income and expense reports.
///
/// The report uses only transactions visible through the signed-in user's
/// existing Supabase RLS policies. Transfers, reversal rows, and the original
/// transactions those reversals cancel are excluded from report totals.
class ReportsScreen extends StatefulWidget {
  const ReportsScreen({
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
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  static const _incomeColor = AppColors.positive;
  static const _expenseColor = AppColors.pinkText;
  static const _primaryColor = AppColors.violet;

  static const _periodOptions = <String>[
    'This month',
    'Last month',
    'Last 3 months',
    'This year',
    'Last 12 months',
    'Custom range',
  ];

  final SupabaseClient _client = Supabase.instance.client;
  String _period = 'This month';
  late String _currency;
  DateTimeRange? _customRange;
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _transactions = [];
  Set<String> _reversedIds = <String>{};
  Map<String, FxConversionResult> _conversionsById = {};

  @override
  void initState() {
    super.initState();
    _currency = widget.initialCurrency.toUpperCase();
    _loadReport();
  }

  @override
  void didUpdateWidget(covariant ReportsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.initialCurrency != widget.initialCurrency ||
        oldWidget.householdId != widget.householdId) {
      _currency = widget.initialCurrency;

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadReport();
      });
    }
  }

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
      case 'Last 12 months':
        return DateTimeRange(
          start: DateTime(now.year, now.month - 11, 1),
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

  Future<List<Map<String, dynamic>>> _fetchAllTransactions(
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

  Future<void> _loadReport() async {
    if (!mounted) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final range = _effectiveRange;
      final start = DateFormat('yyyy-MM-dd').format(range.start);
      final end = DateFormat('yyyy-MM-dd').format(range.end);

      final results = await Future.wait([
        _fetchAllTransactions(start, end),
        _fetchReversedIds(),
      ]);

      final transactions = results[0] as List<Map<String, dynamic>>;
      final reversedIds = results[1] as Set<String>;

      final eligible = transactions.where((row) =>
          row['reversal_of_id'] == null &&
          !reversedIds.contains(row['id']?.toString()));

      final sourceCurrencies = eligible
          .map((row) => row['currency_code']?.toString() ?? '')
          .where((value) => value.isNotEmpty)
          .toSet();

      final rateBook =
          await CurrencyConversionService(client: _client).loadRateBook(
        baseCurrency: _currency,
        sourceCurrencies: sourceCurrencies,
        fromDate: range.start,
        toDate: range.end,
      );

      final conversions = <String, FxConversionResult>{};

      for (final row in eligible) {
        final id = row['id']?.toString();
        final date = DateTime.tryParse(
          row['transaction_date']?.toString() ?? '',
        );

        if (id == null || date == null) continue;

        final result = rateBook.convertToBase(
          amountMinor: (row['amount_minor'] as num?)?.toInt() ?? 0,
          sourceCurrency: row['currency_code']?.toString() ?? '',
          asOfDate: date,
        );

        if (result != null) {
          conversions[id] = result;
        }
      }

      if (!mounted) return;

      setState(() {
        _transactions = transactions;
        _reversedIds = reversedIds;
        _conversionsById = conversions;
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

  List<Map<String, dynamic>> get _currencyTransactions {
    return _eligibleTransactions.where((row) {
      final id = row['id']?.toString();
      return id != null && _conversionsById.containsKey(id);
    }).toList();
  }

  int _convertedAmountOf(Map<String, dynamic> row) {
    final id = row['id']?.toString();
    return id == null ? 0 : (_conversionsById[id]?.convertedAmountMinor ?? 0);
  }

  int get _missingConversionCount {
    return _eligibleTransactions.length - _currencyTransactions.length;
  }

  int _totalFor(String type) {
    return _currencyTransactions
        .where((row) => row['transaction_type'] == type)
        .fold<int>(0, (total, row) => total + _convertedAmountOf(row));
  }

  int get _incomeTotal => _totalFor('income');
  int get _expenseTotal => _totalFor('expense');
  int get _net => _incomeTotal - _expenseTotal;

  String _money(int minor, {String? currency}) {
    final code = (currency ?? _currency).toUpperCase();
    final amount = minor / 100;

    try {
      return moneyFormat(code, decimalDigits: 2).format(amount);
    } catch (_) {
      return '$code ${amount.toStringAsFixed(2)}';
    }
  }

  List<_CategoryAmount> _categoryTotals(String type) {
    final totals = <String, int>{};
    for (final row in _currencyTransactions) {
      if (row['transaction_type'] != type) continue;
      final rawCategory = row['category_name']?.toString().trim();
      final category = rawCategory == null || rawCategory.isEmpty
          ? 'Uncategorised'
          : rawCategory;
      totals[category] = totals[category] ?? 0;
      totals[category] = totals[category]! + _convertedAmountOf(row);
    }

    final items = totals.entries
        .map((entry) => _CategoryAmount(
              category: entry.key,
              amount: entry.value,
            ))
        .toList()
      ..sort((a, b) => b.amount.compareTo(a.amount));
    return items;
  }

  List<_MonthAmount> get _monthlyTotals {
    final range = _effectiveRange;
    var cursor = DateTime(range.start.year, range.start.month);
    final last = DateTime(range.end.year, range.end.month);
    final buckets = <DateTime, _MonthAmount>{};

    while (!cursor.isAfter(last)) {
      buckets[cursor] = _MonthAmount(month: cursor);
      cursor = DateTime(cursor.year, cursor.month + 1);
    }

    for (final row in _currencyTransactions) {
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
      if (date == null) continue;
      final key = DateTime(date.year, date.month);
      final bucket = buckets[key];
      if (bucket == null) continue;
      final amount = _convertedAmountOf(row);
      if (row['transaction_type'] == 'income') {
        bucket.income += amount;
      } else if (row['transaction_type'] == 'expense') {
        bucket.expenses += amount;
      }
    }

    return buckets.values.toList();
  }

  Future<void> _changePeriod(String? value) async {
    if (value == null || value == _period) return;
    if (value == 'Custom range') {
      final now = DateTime.now();
      final selected = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2000),
        lastDate: DateTime(now.year + 1, 12, 31),
        initialDateRange: _customRange ?? _effectiveRange,
        helpText: 'Choose report date range',
      );
      if (selected == null || !mounted) return;
      setState(() {
        _customRange = selected;
        _period = value;
      });
    } else {
      setState(() => _period = value);
    }
    await _loadReport();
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
                  child: Text(
                    value,
                    maxLines: 1,
                    style: const TextStyle(
                        fontSize: 19, fontWeight: FontWeight.w700),
                  ),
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

  Widget _categorySection(String type) {
    final items = _categoryTotals(type);
    final total = type == 'income' ? _incomeTotal : _expenseTotal;
    final color = type == 'income' ? _incomeColor : _expenseColor;
    final label =
        type == 'income' ? 'Income by category' : 'Expenses by category';

    if (items.isEmpty) {
      return _sectionCard(
        title: label,
        icon: Icons.pie_chart_outline_rounded,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Center(
            child: Text(
                'No ${type == 'income' ? 'income' : 'expense'} records in this period.'),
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
          final progress = (percentage / 100).clamp(0.0, 1.0);
          return Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(item.category,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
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
                    value: progress,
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

  Widget _monthlySection() {
    final months = _monthlyTotals;
    final maxValue = months.fold<int>(
      0,
      (largest, item) =>
          math.max(largest, math.max(item.income, item.expenses)),
    );

    return _sectionCard(
      title: 'Monthly income vs expenses',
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
          const SizedBox(height: 14),
          if (months.every((item) => item.income == 0 && item.expenses == 0))
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(child: Text('No monthly activity in this period.')),
            )
          else
            LayoutBuilder(builder: (context, constraints) {
              final barWidth = months.length <= 3 ? 30.0 : 17.0;
              return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Container(
                width: math.max(constraints.maxWidth, months.length * 92.0),
                height: 215,
                padding: const EdgeInsets.only(top: 8),
                decoration: BoxDecoration(
                  color: AppColors.background.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: months.map((item) {
                    final incomeHeight =
                        maxValue == 0 ? 0.0 : item.income / maxValue * 138;
                    final expenseHeight =
                        maxValue == 0 ? 0.0 : item.expenses / maxValue * 138;
                    return Expanded(
                      child: Tooltip(
                        message:
                            '${DateFormat('MMMM yyyy').format(item.month)}\n'
                            'Income: ${_money(item.income)}\n'
                            'Expenses: ${_money(item.expenses)}',
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Column(
                            children: [
                              Expanded(
                                child: Align(
                                  alignment: Alignment.bottomCenter,
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      _chartBar(incomeHeight, _incomeColor,
                                          barWidth),
                                      const SizedBox(width: 5),
                                      _chartBar(expenseHeight, _expenseColor,
                                          barWidth),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 9),
                              Text(DateFormat('MMM yy').format(item.month),
                                  style: TextStyle(
                                      color: AppColors.inkSoft,
                                      fontSize: 11)),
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

  Widget _chartBar(double height, Color color, [double width = 17]) {
    return Container(
      width: width,
      height: height == 0 ? 2.0 : math.max(4.0, height),
      decoration: BoxDecoration(
        color: color,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(5)),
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

  Widget _recentRows() {
    final rows =
        _eligibleTransactions.reversed.take(10).toList().reversed.toList();

    return _sectionCard(
      title: 'Included transactions',
      icon: Icons.receipt_long_outlined,
      child: rows.isEmpty
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: Text('No eligible transactions in this period.'),
              ),
            )
          : Column(
              children: rows.map((row) {
                final isIncome = row['transaction_type'] == 'income';
                final color = isIncome ? _incomeColor : _expenseColor;

                final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;

                final originalCurrency =
                    (row['currency_code']?.toString() ?? _currency)
                        .toUpperCase();

                final id = row['id']?.toString();
                final conversion = id == null ? null : _conversionsById[id];

                final date = DateTime.tryParse(
                  row['transaction_date']?.toString() ?? '',
                );

                final description = row['description']?.toString().trim();
                final rawCategory = row['category_name']?.toString().trim();

                final category = rawCategory == null || rawCategory.isEmpty
                    ? 'Uncategorised'
                    : rawCategory;

                final title = description == null || description.isEmpty
                    ? category
                    : description;

                final subtitleLines = <String>[
                  '$category · ${date == null ? '' : DateFormat('d MMM yyyy').format(date)}',
                  'Original: ${_money(amount, currency: originalCurrency)}',
                ];

                if (conversion == null) {
                  subtitleLines.add(
                    'Not converted — exchange rate unavailable or too old',
                  );
                } else if (originalCurrency != _currency &&
                    conversion.rate > 0) {
                  final parsedRateDate = DateTime.tryParse(conversion.rateDate);
                  final rateDate = parsedRateDate == null
                      ? conversion.rateDate
                      : DateFormat('d MMM yyyy').format(parsedRateDate);

                  final baseAmount = 1 / conversion.rate;

                  subtitleLines.add(
                    'Rate: 1 $originalCurrency = '
                    '${baseAmount.toStringAsFixed(4)} $_currency '
                    '($rateDate)',
                  );
                }

                final displayAmount = conversion == null
                    ? _money(amount, currency: originalCurrency)
                    : _money(conversion.convertedAmountMinor);

                final errorColor = Theme.of(context).colorScheme.error;
                return Container(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  decoration: const BoxDecoration(
                    border:
                        Border(bottom: BorderSide(color: AppColors.outline)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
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
                            for (final line in subtitleLines)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 1),
                                child: Text(
                                  line,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: line.startsWith('Not converted')
                                        ? errorColor
                                        : AppColors.inkSoft,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        '${isIncome ? '+' : '−'}$displayAmount',
                        style: TextStyle(
                          color: conversion == null ? errorColor : color,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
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
    final rangeLabel = '${DateFormat('d MMM yyyy').format(range.start)} – '
        '${DateFormat('d MMM yyyy').format(range.end)}';

    return RefreshIndicator(
      onRefresh: _loadReport,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1250),
          child: ListView(
            key: const PageStorageKey<String>('reports-page-list'),
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 40),
            children: [
              ScreenTitle(title: 'Reports', subtitle: 'Review income, expenses and spending patterns for ${widget.householdName}.'),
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
                    width: 180,
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Reporting currency',
                        prefixIcon: Icon(Icons.currency_exchange),
                      ),
                      child: Text(
                        _currency,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _loading ? null : _loadReport,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Refresh'),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(rangeLabel,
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
                        const Text('Could not load report data'),
                        const SizedBox(height: 6),
                        SelectableText(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: _loadReport,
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
                      value: _money(_incomeTotal),
                      icon: Icons.trending_up,
                      color: _incomeColor,
                    ),
                    _metricCard(
                      label: 'Total expenses',
                      value: _money(_expenseTotal),
                      icon: Icons.trending_down,
                      color: _expenseColor,
                    ),
                    _metricCard(
                      label: _net < 0 ? 'Net deficit' : 'Net surplus',
                      value: '${_net < 0 ? '−' : '+'}${_money(_net.abs())}',
                      icon: Icons.account_balance_wallet_outlined,
                      color: _net < 0 ? _expenseColor : _incomeColor,
                      footnote: _net < 0
                          ? 'Expenses exceed income'
                          : 'Income exceeds expenses',
                    ),
                    _metricCard(
                      label: 'Transactions converted',
                      value: '${_currencyTransactions.length}',
                      icon: Icons.receipt_long_outlined,
                      color: _primaryColor,
                      footnote: 'Income and expenses with valid exchange rates',
                    ),
                ]),
                const SizedBox(height: 16),
                if (_missingConversionCount > 0) ...[
                  Container(
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .error
                          .withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: ListTile(
                      leading: Icon(
                        Icons.warning_amber_rounded,
                        color: Theme.of(context).colorScheme.error,
                      ),
                      title: Text(
                        '$_missingConversionCount transactions could not be converted',
                      ),
                      subtitle: const Text(
                        'These transactions are excluded from converted income and '
                        'expense totals because a valid exchange rate is unavailable '
                        'or too old. Their original amounts remain visible below.',
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                _monthlySection(),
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
                  periodLabel: rangeLabel,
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
                _recentRows(),
                const SizedBox(height: 12),
                Text(
                  'Reporting note: Transfers are excluded. Reversal entries and the original transactions they reverse are excluded. Eligible income and expense transactions are converted into the household base currency using the latest available exchange rate on or before the transaction date. Transactions without a sufficiently recent rate are excluded from converted totals, but their original amounts remain visible. Data is limited to transactions visible under your household role.',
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

class _CategoryAmount {
  const _CategoryAmount({required this.category, required this.amount});
  final String category;
  final int amount;
}

class _MonthAmount {
  _MonthAmount({required this.month});
  final DateTime month;
  int income = 0;
  int expenses = 0;
}
