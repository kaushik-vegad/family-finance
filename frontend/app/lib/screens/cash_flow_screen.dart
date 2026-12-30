import '../services/perf_log.dart';
import '../models/money_format.dart';
import 'dart:math' as math;

import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:family_finance/services/currency_conversion_service.dart';
import '../models/cash_flow_chart.dart';
import '../services/report_export.dart';
import '../widgets/skeleton.dart';
import '../widgets/stat_tiles.dart';

/// Cash flow: money in and out over a period, and where it went. This was
/// Reports; the older Cash Flow screen was merged into it.
///
/// The report uses only transactions visible through the signed-in user's
/// existing Supabase RLS policies. Transfers, reversal rows, and the original
/// transactions those reversals cancel are excluded from report totals.
class CashFlowScreen extends StatefulWidget {
  const CashFlowScreen({
    super.key,
    required this.householdId,
    required this.householdName,
    required this.accounts,
    required this.initialCurrency,
    this.initialRange,
  });

  final String householdId;
  final String householdName;
  final List<Map<String, dynamic>> accounts;
  final String initialCurrency;

  /// Opens on these dates (e.g. one month from Yearly trends) instead of
  /// this month.
  final DateTimeRange? initialRange;

  @override
  State<CashFlowScreen> createState() => _CashFlowScreenState();
}

class _CashFlowScreenState extends State<CashFlowScreen> {
  static const _incomeColor = AppColors.positive;
  static const _expenseColor = AppColors.pinkText;

  final SupabaseClient _client = Supabase.instance.client;
  String _period = 'This month';
  late String _currency;
  DateTimeRange? _customRange;
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _transactions = [];
  Set<String> _reversedIds = <String>{};
  bool _exporting = false;
  final Set<String> _showAllCategories = {};

  /// The bar tapped on the chart, by position; null shows the busiest.
  int? _selectedBar;
  Map<String, FxConversionResult> _conversionsById = {};

  @override
  void initState() {
    super.initState();
    _currency = widget.initialCurrency.toUpperCase();
    if (widget.initialRange != null) {
      _period = 'Custom range';
      _customRange = widget.initialRange;
    }
    _loadReport();
  }

  @override
  void didUpdateWidget(covariant CashFlowScreen oldWidget) {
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
      return moneyFormat(code, decimalDigits: minor % 100 == 0 ? 0 : 2)
          .format(amount);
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

  Future<void> _changePeriod(String? value) async {
    if (value == null || (value == _period && value != 'Custom range')) return;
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
    _selectedBar = null;
    await _loadReport();
  }

  String _accountName(String? id) {
    if (id == null) return '';
    for (final account in widget.accounts) {
      if (account['id']?.toString() == id) {
        return account['name']?.toString() ?? '';
      }
    }
    return '';
  }

  /// How many entries the period has, for the download sheet.
  Future<int?> _entryCount() async {
    final range = _effectiveRange;
    try {
      final response = await _client
          .from('transactions')
          .select('id')
          .eq('household_id', widget.householdId)
          .gte('transaction_date', DateFormat('yyyy-MM-dd').format(range.start))
          .lte('transaction_date', DateFormat('yyyy-MM-dd').format(range.end))
          .count(CountOption.exact);
      return response.count;
    } catch (failure) {
      noteProblem('cash flow: entryCount', failure);
      return null;
    }
  }

  Future<void> _showDownload() async {
    final count = _entryCount();
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (sheetContext) {
        final range = _effectiveRange;
        var picked = 'pdf';
        return StatefulBuilder(builder: (context, setSheet) {
          Widget option(String value, IconData icon, String title,
              Widget subtitle) {
            final on = picked == value;
            return Tappable(
              borderRadius: BorderRadius.circular(16),
              onTap: () => setSheet(() => picked = value),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: on ? const Color(0xFFF5F0FF) : Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                      color: on ? AppColors.violet : const Color(0xFFE9E6F7),
                      width: on ? 1.5 : 1),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF3EEFF),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(icon, color: AppColors.violet, size: 21),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 14.5)),
                          DefaultTextStyle.merge(
                            style: const TextStyle(
                                color: AppColors.inkSoft, fontSize: 12.5),
                            child: subtitle,
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      on
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      color: on ? AppColors.violet : AppColors.inkSoft,
                    ),
                  ],
                ),
              ),
            );
          }

          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Download',
                    style:
                        TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(
                  '${DateFormat('d MMM').format(range.start)} – '
                  '${DateFormat('d MMM yyyy').format(range.end)} · every '
                  'entry in this period, not just what is on screen',
                  style:
                      const TextStyle(color: AppColors.inkSoft, fontSize: 13),
                ),
                const SizedBox(height: 14),
                option(
                  'pdf',
                  Icons.picture_as_pdf_outlined,
                  'PDF report',
                  const Text('Totals, chart and categories. To share or print.'),
                ),
                const SizedBox(height: 8),
                option(
                  'csv',
                  Icons.table_chart_outlined,
                  'Spreadsheet (CSV)',
                  FutureBuilder<int?>(
                    future: count,
                    builder: (_, snap) => Text(
                      '${snap.data == null ? 'Every entry' : 'All ${snap.data} entries'}'
                      ', transfers included. Opens in Excel or Google Sheets.',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'You choose where to save it, or share it on WhatsApp or '
                  'email.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  height: 50,
                  child: FilledButton.icon(
                    onPressed: () => Navigator.pop(sheetContext, picked),
                    style: FilledButton.styleFrom(
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16))),
                    icon: const Icon(Icons.ios_share_rounded, size: 19),
                    label: const Text('Save or share'),
                  ),
                ),
              ],
            ),
          );
        });
      },
    );
    if (choice == null || !mounted) return;
    setState(() => _exporting = true);
    try {
      final saved = choice == 'pdf' ? await _savePdf() : await _saveCsv();
      if (!mounted) return;
      if (saved != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(saved)));
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not download: $error')));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// Every entry in the period, transfers and reversals included, in pages.
  Future<List<Map<String, dynamic>>> _allEntriesInPeriod() async {
    final range = _effectiveRange;
    final start = DateFormat('yyyy-MM-dd').format(range.start);
    final end = DateFormat('yyyy-MM-dd').format(range.end);
    const pageSize = 500;
    final result = <Map<String, dynamic>>[];
    var offset = 0;
    while (true) {
      final rows = await _client
          .from('transactions')
          .select('id, transaction_type, amount_minor, currency_code, '
              'category_name, description, transaction_date, account_id, '
              'transfer_account_id, reversal_of_id')
          .eq('household_id', widget.householdId)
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

  Future<String?> _saveCsv() async {
    final rows = await _allEntriesInPeriod();
    final range = _effectiveRange;
    final table = <List<Object?>>[
      ['Date', 'Type', 'Status', 'Category', 'Description', 'From account',
        'To account', 'Amount', 'Currency'],
      for (final row in rows)
        [
          row['transaction_date'],
          row['transaction_type'],
          row['reversal_of_id'] != null
              ? 'Reversal'
              : _reversedIds.contains(row['id']?.toString())
                  ? 'Reversed'
                  : 'Active',
          row['category_name'],
          row['description'],
          _accountName(row['account_id']?.toString()),
          _accountName(row['transfer_account_id']?.toString()),
          (((row['amount_minor'] as num?)?.toInt() ?? 0) / 100)
              .toStringAsFixed(2),
          row['currency_code'],
        ],
    ];
    final ok = await saveExport(
      name: exportFileName('Cash flow', range.start, range.end),
      bytes: csvBytes(table),
      extension: 'csv',
      mime: 'text/csv',
    );
    return ok ? 'Saved ${rows.length} entries.' : null;
  }

  Future<String?> _savePdf() async {
    final range = _effectiveRange;
    final step = flowStepFor(range.start, range.end);
    final buckets = _buckets.where((b) => !b.future).toList();
    final bytes = await cashFlowPdf(
      workspace: widget.householdName,
      periodLabel: '${DateFormat('d MMM yyyy').format(range.start)} - '
          '${DateFormat('d MMM yyyy').format(range.end)}',
      incomeMinor: _incomeTotal,
      expensesMinor: _expenseTotal,
      bars: [
        for (final b in buckets)
          PdfBar(_bucketLabel(b, step), b.income, b.expenses),
      ],
      expenseCategories: [
        for (final c in _categoryTotals('expense')) (c.category, c.amount),
      ],
      incomeCategories: [
        for (final c in _categoryTotals('income')) (c.category, c.amount),
      ],
      entryCount: _currencyTransactions.length,
    );
    final ok = await saveExport(
      name: exportFileName('Cash flow', range.start, range.end),
      bytes: bytes,
      extension: 'pdf',
      mime: 'application/pdf',
    );
    return ok ? 'Report saved.' : null;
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
    final label = type == 'income' ? 'Where it came from' : 'Where it went';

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
        children: [
          ...(_showAllCategories.contains(type) ? items : items.take(6))
              .map((item) {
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
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            )),
                        Text('${percentage.toStringAsFixed(1)}%',
                            style: const TextStyle(
                              color: AppColors.inkSoft,
                              fontSize: 11,
                              fontFeatures: [FontFeature.tabularFigures()],
                            )),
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
        }),
          if (items.length > 6)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() {
                  if (!_showAllCategories.remove(type)) {
                    _showAllCategories.add(type);
                  }
                }),
                child: Text(_showAllCategories.contains(type)
                    ? 'Show fewer'
                    : 'All ${items.length} categories'),
              ),
            ),
        ],
      ),
    );
  }

  List<FlowBucket> get _buckets {
    final range = _effectiveRange;
    return flowBuckets(
      start: range.start,
      end: range.end,
      today: DateTime.now(),
      rows: [
        for (final row in _currencyTransactions)
          if (DateTime.tryParse(row['transaction_date']?.toString() ?? '')
              case final date?)
            (date, row['transaction_type'] == 'income', _convertedAmountOf(row)),
      ],
    );
  }

  String _bucketLabel(FlowBucket bucket, FlowStep step) => switch (step) {
        FlowStep.day => '${bucket.start.day}',
        FlowStep.week => DateFormat('d MMM').format(bucket.start),
        FlowStep.month => DateFormat('MMM').format(bucket.start),
      };

  String _bucketTitle(FlowBucket bucket, FlowStep step) => switch (step) {
        FlowStep.day => DateFormat('EEE, d MMM').format(bucket.start),
        FlowStep.week => '${DateFormat('d MMM').format(bucket.start)} – '
            '${DateFormat('d MMM').format(bucket.end)}',
        FlowStep.month => DateFormat('MMMM yyyy').format(bucket.start),
      };

  Widget _monthlySection() {
    final range = _effectiveRange;
    final step = flowStepFor(range.start, range.end);
    final buckets = _buckets;
    final maxValue = buckets.fold<int>(
      0,
      (largest, item) =>
          math.max(largest, math.max(item.income, item.expenses)),
    );
    final busiest = busiestBucket(buckets);
    final title = switch (step) {
      FlowStep.day => 'Day by day',
      FlowStep.week => 'Week by week',
      FlowStep.month => 'Month by month',
    };
    // Every bucket fits on a phone up to a year; longer custom periods scroll.
    final slot = step == FlowStep.month && buckets.length > 12 ? 44.0 : 0.0;

    return _sectionCard(
      title: title,
      icon: Icons.bar_chart_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 18,
            children: [
              _legendDot('Income', _incomeColor),
              _legendDot('Spent', _expenseColor),
            ],
          ),
          const SizedBox(height: 14),
          if (buckets.every((item) => item.income == 0 && item.expenses == 0))
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(child: Text('Nothing came in or went out in this period.')),
            )
          else ...[
            LayoutBuilder(builder: (context, constraints) {
              final width = slot == 0
                  ? constraints.maxWidth
                  : math.max(constraints.maxWidth, buckets.length * slot);
              final each = width / buckets.length;
              final barWidth =
                  math.max(1.5, math.min(16.0, (each - 3) / 2)).toDouble();
              final labelEvery = step == FlowStep.day
                  ? 7
                  : (buckets.length > 8 ? 2 : 1);
              final chart = SizedBox(
                width: width,
                height: 170,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < buckets.length; i++)
                      Expanded(
                        child: GestureDetector(
                         behavior: HitTestBehavior.opaque,
                         onTap: () => setState(() => _selectedBar = i),
                         child: Tooltip(
                          message: '${_bucketTitle(buckets[i], step)}\n'
                              'Income: ${_money(buckets[i].income)}\n'
                              'Spent: ${_money(buckets[i].expenses)}',
                          child: Column(
                            children: [
                              Expanded(
                                child: Container(
                                  alignment: Alignment.bottomCenter,
                                  decoration: BoxDecoration(
                                    color: _selectedBar == i
                                        ? AppColors.violet
                                            .withValues(alpha: 0.10)
                                        : buckets[i].future ||
                                                (buckets[i].income == 0 &&
                                                    buckets[i].expenses == 0)
                                            ? AppColors.outline
                                                .withValues(alpha: 0.35)
                                            : null,
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      _chartBar(
                                          maxValue == 0
                                              ? 0
                                              : buckets[i].income /
                                                  maxValue *
                                                  140,
                                          _incomeColor,
                                          barWidth),
                                      const SizedBox(width: 1),
                                      _chartBar(
                                          maxValue == 0
                                              ? 0
                                              : buckets[i].expenses /
                                                  maxValue *
                                                  140,
                                          _expenseColor,
                                          barWidth),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              SizedBox(
                                height: 14,
                                child: i % labelEvery == 0 ||
                                        i == buckets.length - 1
                                    ? OverflowBox(
                                        maxWidth: 60,
                                        child: Text(
                                            _bucketLabel(buckets[i], step),
                                            style: TextStyle(
                                                color: AppColors.inkSoft,
                                                fontSize: 10.5)),
                                      )
                                    : null,
                              ),
                            ],
                          ),
                         ),
                        ),
                      ),
                  ],
                ),
              );
              return slot == 0
                  ? chart
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal, child: chart);
            }),
            const SizedBox(height: 10),
            if (_selectedBar != null && _selectedBar! < buckets.length)
              Text(
                '${_bucketTitle(buckets[_selectedBar!], step)}: '
                'in ${_money(buckets[_selectedBar!].income)} · '
                'spent ${_money(buckets[_selectedBar!].expenses)}',
                style: const TextStyle(
                    fontWeight: FontWeight.w600, fontSize: 13),
              )
            else if (busiest != null)
              Text(
                'Most spent: ${_bucketTitle(busiest, step)}, '
                '${_money(busiest.expenses)}. Tap a bar for its figures.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
              ),
          ],
        ],
      ),
    );
  }

  Widget _chartBar(double height, Color color, [double width = 17]) {
    return Container(
      width: width,
      height: height == 0 ? 0.0 : math.max(3.0, height),
      decoration: BoxDecoration(
        color: color,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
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
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Expanded(
                    child: ScreenTitle(
                        title: 'Cash flow',
                        subtitle: 'Money in and out, and where it went.'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 40),
                      tapTargetSize: MaterialTapTargetSize.padded,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      textStyle: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 13.5),
                    ),
                    onPressed: _loading || _error != null || _exporting
                        ? null
                        : _showDownload,
                    icon: _exporting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.download_rounded, size: 18),
                    label: const Text('Download'),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              // The common periods are one tap; the rest are in a menu.
              Row(
                children: [
                  for (final (value, label) in const [
                    ('This month', 'This month'),
                    ('Last month', 'Last month'),
                    ('Last 3 months', '3 months'),
                    ('This year', 'This year'),
                  ]) ...[
                    if (value != 'This month') const SizedBox(width: 6),
                    Expanded(
                      child: _PeriodChip(
                        label: label,
                        selected: _period == value,
                        onTap: _loading ? null : () => _changePeriod(value),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _period == 'Last 12 months' || _period == 'Custom range'
                          ? '$_period · $rangeLabel'
                          : rangeLabel,
                      style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Other periods',
                    enabled: !_loading,
                    onSelected: _changePeriod,
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                          value: 'Last 12 months',
                          child: Text('Last 12 months')),
                      PopupMenuItem(
                          value: 'Custom range',
                          child: Text('Custom dates…')),
                    ],
                    child: const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.calendar_month_outlined,
                              size: 16, color: AppColors.violet),
                          SizedBox(width: 4),
                          Text('Other dates',
                              style: TextStyle(
                                  color: AppColors.violet,
                                  fontWeight: FontWeight.w600)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (_loading)
                const SkeletonPage(SkeletonLayout.report,
                    withTitle: false, scrollable: false)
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
                StatTiles([
                    StatTile(
                      label: 'Income',
                      value: _money(_incomeTotal),
                      icon: Icons.trending_up,
                      color: _incomeColor,
                    ),
                    StatTile(
                      label: 'Spent',
                      value: _money(_expenseTotal),
                      icon: Icons.trending_down,
                      color: _expenseColor,
                    ),
                    StatTile(
                      label: _net < 0 ? 'Short by' : 'Saved',
                      value: _money(_net.abs()),
                      icon: Icons.account_balance_wallet_outlined,
                      color: _net < 0 ? _expenseColor : _incomeColor,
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

/// One of the period buttons at the top of Reports.
class _PeriodChip extends StatelessWidget {
  const _PeriodChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.violet : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: selected
            ? BorderSide.none
            : const BorderSide(color: Color(0xFFD9D6F3)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: SizedBox(
          height: 40,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  label,
                  style: TextStyle(
                    color: selected ? Colors.white : AppColors.ink,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
