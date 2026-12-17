import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/budget_insights.dart';
import '../models/finance_category.dart';
import '../services/category_service.dart';
import '../widgets/category_field.dart';
import '../widgets/skeleton.dart';
import '../services/perf_log.dart';

/// Monthly category budgets for one household.
///
/// Actual spending is calculated from expense transactions visible to the
/// signed-in user's household role. Transfers, reversal entries, and original
/// transactions that have been reversed are excluded.
class BudgetScreen extends StatefulWidget {
  const BudgetScreen({
    super.key,
    required this.householdId,
    required this.householdName,
    required this.accounts,
    required this.initialCurrency,
    required this.role,
    required this.workspaceType,
    required this.personalWorkspaceId,
  });

  final String householdId;
  final String householdName;
  final List<Map<String, dynamic>> accounts;
  final String initialCurrency;
  final String role;
  final String workspaceType;
  final String personalWorkspaceId;

  @override
  State<BudgetScreen> createState() => _BudgetScreenState();
}

class _BudgetScreenState extends State<BudgetScreen> {
  final SupabaseClient _client = Supabase.instance.client;

  static const _primaryColor = AppColors.violet;
  static const _incomeColor = AppColors.positive;
  static const _warningColor = Color(0xFFE0A12B);
  static const _expenseColor = AppColors.pinkText;

  late DateTime _month;
  late String _currency;
  late String _planScope;
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _budgets = [];
  List<Map<String, dynamic>> _expenseTransactions = [];
  Set<String> _reversedTransactionIds = <String>{};
  List<Map<String, dynamic>> _historyTransactions = [];
  List<FinanceCategory> _categories = [];
  bool _copying = false;
  bool _rolloverAvailable = true;
  List<Map<String, dynamic>> _historyBudgets = [];
  bool _incomeAvailable = false;
  String? _incomePlanId;
  int? _incomePlanned;
  int _incomeReceived = 0;
  int _loadVersion = 0;
  String? _carryKey;
  Map<String, int> _carryMemo = {};

  bool get _canEdit => widget.role != 'viewer';
  bool get _canDeleteFamilyPlans =>
      widget.role == 'owner' || widget.role == 'admin';

  bool _canDeleteBudget(Map<String, dynamic> row) {
    final personalOwner = row['plan_scope'] == 'personal' &&
        row['owner_user_id']?.toString() == _client.auth.currentUser?.id;
    return personalOwner || _canDeleteFamilyPlans;
  }

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month);
    _planScope = widget.workspaceType == 'personal' ? 'personal' : 'family';
    final currencies = _availableCurrencies;
    _currency = currencies.contains(widget.initialCurrency)
        ? widget.initialCurrency
        : currencies.first;
    _loadBudgetData();
    _loadCategories();
  }

  Future<void> _loadCategories() async {
    final list = await CategoryService()
        .loadOrSeed(widget.householdId, canWrite: _canEdit);
    if (mounted) setState(() => _categories = list);
  }

  @override
  void didUpdateWidget(covariant BudgetScreen oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.initialCurrency != widget.initialCurrency) {
      _currency = widget.initialCurrency;
    }
    if (oldWidget.workspaceType != widget.workspaceType ||
        oldWidget.householdId != widget.householdId ||
        oldWidget.personalWorkspaceId != widget.personalWorkspaceId) {
      _planScope = widget.workspaceType == 'personal' ? 'personal' : 'family';
      _loadBudgetData();
      _loadCategories();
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

  String get _monthStart => DateFormat('yyyy-MM-dd').format(_month);

  /// What the figures on screen are for. A reload for the same month, plan
  /// and workspace keeps them on screen; another month or plan shows the
  /// outline, since the old figures would be wrong for it.
  String get _viewKey => '$_monthStart|$_planScope|${widget.householdId}|'
      '${widget.personalWorkspaceId}';

  /// The [_viewKey] of the figures now on screen, or null before any.
  String? _shownFor;

  String get _monthEnd => DateFormat('yyyy-MM-dd').format(
        DateTime(_month.year, _month.month + 1, 0),
      );

  String _normaliseCategory(String value) => value.trim().toLowerCase();

  /// Reads every page of a query (PostgREST returns at most 1000 rows).
  Future<List<Map<String, dynamic>>> _fetchAll(
    Future<List<Map<String, dynamic>>> Function(int from, int to) page,
  ) async {
    final all = <Map<String, dynamic>>[];
    var from = 0;
    while (true) {
      final rows = await page(from, from + 999);
      all.addAll(rows);
      if (rows.length < 1000) break;
      from += 1000;
    }
    return all;
  }

  /// This month's budgets, and whether the rollover columns exist yet. Until
  /// the rollover migration is applied the screen works without rollover and
  /// income plans.
  Future<(List<Map<String, dynamic>>, bool)> _loadBudgetRows() async {
    try {
      return (
        List<Map<String, dynamic>>.from(await _client
            .from('budgets')
            .select('id, category_name, currency_code, limit_minor, '
                'month_start, plan_scope, owner_user_id, rollover_enabled')
            .eq('household_id', widget.householdId)
            .eq('month_start', _monthStart)
            .order('category_name')),
        true,
      );
    } on PostgrestException catch (error) {
      if (!error.message.contains('rollover_enabled')) rethrow;
      return (
        List<Map<String, dynamic>>.from(await _client
            .from('budgets')
            .select('id, category_name, currency_code, limit_minor, '
                'month_start, plan_scope, owner_user_id')
            .eq('household_id', widget.householdId)
            .eq('month_start', _monthStart)
            .order('category_name')),
        false,
      );
    }
  }

  /// The answer, or null if the request failed: for the parts of the screen
  /// that are shown only when their tables exist.
  static Future<T?> _orNull<T>(Future<T> Function() load) async {
    try {
      return await load();
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadBudgetData() async {
    if (!mounted) return;
    final viewKey = _viewKey;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      // Personal budgets use the user's private Personal Workspace activity,
      // even when the plan itself was created from a Family Workspace.
      // Family budgets use the selected Family Workspace's transactions.
      final transactionWorkspaceId = _planScope == 'personal'
          ? widget.personalWorkspaceId
          : widget.householdId;

      // The twelve months before the selected one: averages use the last
      // three, rollover uses all of them.
      final historyStart = DateFormat('yyyy-MM-dd')
          .format(DateTime(_month.year, _month.month - 12));
      final historyEnd =
          DateFormat('yyyy-MM-dd').format(DateTime(_month.year, _month.month, 0));

      final incomeHousehold = _planScope == 'personal'
          ? widget.personalWorkspaceId
          : widget.householdId;
      var planQuery = _client
          .from('income_plans')
          .select('id, planned_minor')
          .eq('household_id', incomeHousehold)
          .eq('month_start', _monthStart)
          .eq('currency_code', _currency)
          .eq('plan_scope', _planScope);
      final userId = _client.auth.currentUser?.id;
      if (_planScope == 'personal' && userId != null) {
        planQuery = planQuery.eq('owner_user_id', userId);
      }

      // None of these needs another's answer, so all seven go out together.
      // One after another they cost seven round trips, several seconds on a
      // phone. The optional ones (rollover history, income) answer null when
      // their tables are not there yet, and the screen does without them.
      final results = await timed(
          'budget: all queries',
          () => Future.wait<Object?>([
                _loadBudgetRows(),
                _client
                    .from('transactions')
                    .select(
                      'id, transaction_type, amount_minor, currency_code, '
                      'category_name, transaction_date, reversal_of_id',
                    )
                    .eq('household_id', transactionWorkspaceId)
                    .eq('transaction_type', 'expense')
                    .gte('transaction_date', _monthStart)
                    .lte('transaction_date', _monthEnd)
                    .order('transaction_date', ascending: false),
                // All reversal links, so an original expense is excluded even
                // when its reversal was recorded in a different month.
                _fetchAll((from, to) async =>
                    List<Map<String, dynamic>>.from(await _client
                        .from('transactions')
                        .select('id, reversal_of_id')
                        .eq('household_id', transactionWorkspaceId)
                        .not('reversal_of_id', 'is', null)
                        .order('id')
                        .range(from, to))),
                _fetchAll((from, to) async =>
                    List<Map<String, dynamic>>.from(await _client
                        .from('transactions')
                        .select(
                          'id, amount_minor, currency_code, category_name, '
                          'transaction_date, reversal_of_id',
                        )
                        .eq('household_id', transactionWorkspaceId)
                        .eq('transaction_type', 'expense')
                        .gte('transaction_date', historyStart)
                        .lte('transaction_date', historyEnd)
                        .order('transaction_date')
                        .order('id')
                        .range(from, to))),
                _orNull(() => _fetchAll((from, to) async =>
                    List<Map<String, dynamic>>.from(await _client
                        .from('budgets')
                        .select('category_name, currency_code, limit_minor, '
                            'month_start, plan_scope, rollover_enabled')
                        .eq('household_id', widget.householdId)
                        .gte('month_start', historyStart)
                        .lt('month_start', _monthStart)
                        .order('month_start')
                        .order('id')
                        .range(from, to)))),
                _orNull(() async =>
                    List<Map<String, dynamic>>.from(await planQuery.limit(1))),
                _orNull(() => _fetchAll((from, to) async =>
                    List<Map<String, dynamic>>.from(await _client
                        .from('transactions')
                        .select('id, amount_minor, currency_code, reversal_of_id')
                        .eq('household_id', transactionWorkspaceId)
                        .eq('transaction_type', 'income')
                        .gte('transaction_date', _monthStart)
                        .lte('transaction_date', _monthEnd)
                        .order('id')
                        .range(from, to)))),
              ]));

      final (budgetRows, rolloverAvailable) =
          results[0] as (List<Map<String, dynamic>>, bool);
      final expenseRows = results[1] as List<dynamic>;
      final reversalRows = results[2] as List<Map<String, dynamic>>;
      final historyRows = results[3] as List<Map<String, dynamic>>;
      final historyBudgetRows = results[4] as List<Map<String, dynamic>>?;
      final planRows = results[5] as List<Map<String, dynamic>>?;
      final incomeRows = results[6] as List<Map<String, dynamic>>?;

      final reversedIds = reversalRows
          .map((row) => row['reversal_of_id']?.toString())
          .whereType<String>()
          .toSet();

      final historyBudgets = rolloverAvailable
          ? (historyBudgetRows ?? <Map<String, dynamic>>[])
          : <Map<String, dynamic>>[];

      // Income plan for the month, and income actually received. Shown only
      // where the income tables are there.
      final incomeAvailable =
          rolloverAvailable && planRows != null && incomeRows != null;
      String? incomePlanId;
      int? incomePlanned;
      var incomeReceived = 0;
      // Spelled out again so the analyser knows both lists are there.
      if (rolloverAvailable && planRows != null && incomeRows != null) {
        if (planRows.isNotEmpty) {
          incomePlanId = planRows.first['id']?.toString();
          incomePlanned = (planRows.first['planned_minor'] as num?)?.toInt();
        }
        for (final row in incomeRows) {
          if (row['currency_code']?.toString() != _currency ||
              row['reversal_of_id'] != null ||
              reversedIds.contains(row['id']?.toString())) {
            continue;
          }
          incomeReceived += (row['amount_minor'] as num?)?.toInt() ?? 0;
        }
      }

      if (!mounted) return;
      setState(() {
        _budgets = budgetRows;
        _expenseTransactions = List<Map<String, dynamic>>.from(expenseRows);
        _historyTransactions = historyRows;
        _historyBudgets = historyBudgets;
        _reversedTransactionIds = reversedIds;
        _rolloverAvailable = rolloverAvailable;
        _incomeAvailable = incomeAvailable;
        _incomePlanId = incomePlanId;
        _incomePlanned = incomePlanned;
        _incomeReceived = incomeReceived;
        _loadVersion++;
        _loading = false;
        _shownFor = viewKey;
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

  List<Map<String, dynamic>> get _currencyBudgets => _budgets
      .where((row) =>
          row['currency_code']?.toString() == _currency &&
          (row['plan_scope']?.toString() ?? 'family') == _planScope)
      .toList();

  Map<String, _CategorySpend> get _spendingByCategory {
    final totals = <String, _CategorySpend>{};

    for (final row in _expenseTransactions) {
      if (row['currency_code']?.toString() != _currency ||
          row['reversal_of_id'] != null ||
          _reversedTransactionIds.contains(row['id']?.toString())) {
        continue;
      }

      final rawCategory = row['category_name']?.toString().trim() ?? '';
      final category = rawCategory.isEmpty ? 'Uncategorised' : rawCategory;
      final key = _normaliseCategory(category);
      final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;
      final existing = totals[key];

      if (existing == null) {
        totals[key] = _CategorySpend(category: category, amount: amount);
      } else {
        existing.amount += amount;
      }
    }

    return totals;
  }

  /// Average monthly spend per category over the previous three months.
  Map<String, int> get _averages {
    final rows = <BudgetSpendRow>[];
    final threeMonthsAgo = DateFormat('yyyy-MM-dd')
        .format(DateTime(_month.year, _month.month - 3));
    for (final row in _historyTransactions) {
      if (row['currency_code']?.toString() != _currency ||
          row['reversal_of_id'] != null ||
          _reversedTransactionIds.contains(row['id']?.toString())) {
        continue;
      }
      final date = row['transaction_date']?.toString() ?? '';
      if (date.length < 7 || date.compareTo(threeMonthsAgo) < 0) continue;
      final raw = row['category_name']?.toString().trim() ?? '';
      rows.add(BudgetSpendRow(
        category: raw.isEmpty ? 'Uncategorised' : raw,
        amountMinor: (row['amount_minor'] as num?)?.toInt() ?? 0,
        monthKey: date.substring(0, 7),
      ));
    }
    return averageMonthlySpend(rows);
  }

  /// What was carried INTO this month, per normalised category.
  Map<String, int> get _carryByCategory {
    if (!_rolloverAvailable) return const {};
    final key = '$_loadVersion|$_currency|$_planScope|$_monthStart';
    if (_carryKey == key) return _carryMemo;

    final spent = <String, Map<String, int>>{};
    for (final row in _historyTransactions) {
      if (row['currency_code']?.toString() != _currency ||
          row['reversal_of_id'] != null ||
          _reversedTransactionIds.contains(row['id']?.toString())) {
        continue;
      }
      final date = row['transaction_date']?.toString() ?? '';
      if (date.length < 7) continue;
      final raw = row['category_name']?.toString().trim() ?? '';
      final category = _normaliseCategory(raw.isEmpty ? 'Uncategorised' : raw);
      final months = spent.putIfAbsent(category, () => {});
      final month = date.substring(0, 7);
      months[month] =
          (months[month] ?? 0) + ((row['amount_minor'] as num?)?.toInt() ?? 0);
    }

    final records = <String, Map<String, BudgetMonthRecord>>{};
    for (final row in _historyBudgets) {
      if (row['currency_code']?.toString() != _currency ||
          (row['plan_scope']?.toString() ?? 'family') != _planScope) {
        continue;
      }
      final date = row['month_start']?.toString() ?? '';
      if (date.length < 7) continue;
      final category = _normaliseCategory(row['category_name'].toString());
      records.putIfAbsent(category, () => {})[date.substring(0, 7)] =
          BudgetMonthRecord(
        limit: (row['limit_minor'] as num?)?.toInt() ?? 0,
        rollover: row['rollover_enabled'] == true,
      );
    }

    final result = <String, int>{};
    for (final entry in records.entries) {
      final carry = rolloverCarry(
        month: _month,
        records: entry.value,
        spent: spent[entry.key] ?? const {},
      );
      if (carry != 0) result[entry.key] = carry;
    }
    _carryKey = key;
    _carryMemo = result;
    return result;
  }

  int _carryFor(String category) =>
      _carryByCategory[_normaliseCategory(category)] ?? 0;

  int _availableFor(Map<String, dynamic> row) =>
      ((row['limit_minor'] as num?)?.toInt() ?? 0) +
      _carryFor(row['category_name']?.toString() ?? '');

  /// New money allocated this month (limits only, without carry-over).
  int get _totalLimits => _currencyBudgets.fold<int>(
        0,
        (sum, row) => sum + ((row['limit_minor'] as num?)?.toInt() ?? 0),
      );

  /// Limits plus whatever was carried in.
  int get _totalBudgeted => _currencyBudgets.fold<int>(
        0,
        (sum, row) => sum + _availableFor(row),
      );

  int get _totalSpent => _spendingByCategory.values.fold<int>(
        0,
        (sum, item) => sum + item.amount,
      );

  int get _budgetedSpend => _currencyBudgets.fold<int>(
        0,
        (sum, row) => sum + _spentFor(row['category_name']?.toString() ?? ''),
      );

  // Spending in categories without a configured limit is shown separately and
  // does not reduce the remaining amount across the categories that are budgeted.
  int get _remaining => _totalBudgeted - _budgetedSpend;

  int _spentFor(String category) =>
      _spendingByCategory[_normaliseCategory(category)]?.amount ?? 0;

  List<_CategorySpend> get _unbudgetedSpending {
    final budgetedCategories = _currencyBudgets
        .map((row) => _normaliseCategory(row['category_name'].toString()))
        .toSet();
    final result = _spendingByCategory.entries
        .where((entry) => !budgetedCategories.contains(entry.key))
        .map((entry) => entry.value)
        .toList()
      ..sort((a, b) => b.amount.compareTo(a.amount));
    return result;
  }

  List<String> get _suggestedCategories {
    final values = _spendingByCategory.values
        .map((item) => item.category)
        .toSet()
        .toList()
      ..sort();
    return values;
  }

  String _money(int minor) {
    final value = minor / 100;
    try {
      return moneyFormat(_currency, decimalDigits: 2)
          .format(value);
    } catch (_) {
      return '$_currency ${value.toStringAsFixed(2)}';
    }
  }

  Future<void> _changeMonth(int difference) async {
    setState(() {
      _month = DateTime(_month.year, _month.month + difference);
    });
    await _loadBudgetData();
  }

  Future<void> _changeCurrency(String? value) async {
    if (value == null || value == _currency) return;
    setState(() => _currency = value);
  }

  Future<void> _showBudgetDialog({Map<String, dynamic>? existing}) async {
    if (!_canEdit) return;

    final result = await showDialog<_BudgetInput>(
      context: context,
      builder: (_) => _BudgetDialog(
        initialCategory: existing?['category_name']?.toString() ?? '',
        initialAmountMinor: (existing?['limit_minor'] as num?)?.toInt(),
        suggestedCategories: _suggestedCategories,
        rolloverAvailable: _rolloverAvailable,
        initialRollover: existing?['rollover_enabled'] == true,
        householdId: widget.householdId,
        categories: _categories,
        canChoosePlanScope:
            widget.workspaceType == 'family' && existing == null,
        initialPlanScope: existing?['plan_scope']?.toString() ?? _planScope,
      ),
    );

    if (result == null || !mounted) return;

    final category = result.category.trim();
    final categoryKey = _normaliseCategory(category);
    final existingId = existing?['id']?.toString();
    final duplicate = _currencyBudgets.any((row) {
      return row['id']?.toString() != existingId &&
          _normaliseCategory(row['category_name']?.toString() ?? '') ==
              categoryKey;
    });

    if (duplicate) {
      _showMessage('A budget already exists for this category and month.');
      return;
    }

    try {
      if (existingId != null) {
        await _client.from('budgets').update({
          'category_name': category,
          'limit_minor': result.limitMinor,
          if (_rolloverAvailable) 'rollover_enabled': result.rollover,
        }).eq('id', existingId);
      } else {
        await _client.from('budgets').insert({
          'household_id': widget.householdId,
          'category_name': category,
          'currency_code': _currency,
          'limit_minor': result.limitMinor,
          if (_rolloverAvailable) 'rollover_enabled': result.rollover,
          'month_start': _monthStart,
          'created_by': _client.auth.currentUser!.id,
          'plan_scope': result.planScope,
          'owner_user_id': result.planScope == 'personal'
              ? _client.auth.currentUser!.id
              : null,
        });
        if (widget.workspaceType == 'family') {
          setState(() => _planScope = result.planScope);
        }
      }
      await _loadBudgetData();
      _showMessage(existingId == null ? 'Budget created.' : 'Budget updated.');
    } on PostgrestException catch (error) {
      if (error.code == '23505') {
        _showMessage('A budget for this category already exists this month.');
      } else {
        _showMessage('Could not save budget: ${error.message}');
      }
    } catch (error) {
      _showMessage('Could not save budget: $error');
    }
  }

  /// Copies last month's budgets (same plan scope and currency) into the
  /// selected month. Categories that already have a budget are left alone.
  Future<void> _copyLastMonth() async {
    if (!_canEdit || _copying) return;
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return;

    setState(() => _copying = true);
    try {
      final previous = DateFormat('yyyy-MM-dd')
          .format(DateTime(_month.year, _month.month - 1));
      final rows = await _client
          .from('budgets')
          .select('category_name, currency_code, limit_minor, plan_scope, '
              'owner_user_id${_rolloverAvailable ? ', rollover_enabled' : ''}')
          .eq('household_id', widget.householdId)
          .eq('month_start', previous);

      final existing = _currencyBudgets
          .map((row) => _normaliseCategory(row['category_name'].toString()))
          .toSet();

      final toInsert = <Map<String, dynamic>>[];
      for (final row in rows) {
        final scope = row['plan_scope']?.toString() ?? 'family';
        if (row['currency_code']?.toString() != _currency ||
            scope != _planScope) {
          continue;
        }
        // Only copy personal plans that belong to the signed-in user.
        if (scope == 'personal' && row['owner_user_id']?.toString() != userId) {
          continue;
        }
        final category = row['category_name'].toString();
        if (existing.contains(_normaliseCategory(category))) continue;
        toInsert.add({
          'household_id': widget.householdId,
          'category_name': category,
          'currency_code': _currency,
          'limit_minor': row['limit_minor'],
          if (_rolloverAvailable)
            'rollover_enabled': row['rollover_enabled'] == true,
          'month_start': _monthStart,
          'created_by': userId,
          'plan_scope': scope,
          'owner_user_id': scope == 'personal' ? userId : null,
        });
      }

      if (toInsert.isEmpty) {
        _showMessage(rows.isEmpty
            ? 'Last month has no budgets to copy.'
            : 'Nothing new to copy. All of last month\'s categories already have budgets.');
      } else {
        await _client.from('budgets').insert(toInsert);
        await _loadBudgetData();
        _showMessage(
            'Copied ${toInsert.length} ${toInsert.length == 1 ? 'budget' : 'budgets'} from last month.');
      }
    } on PostgrestException catch (error) {
      _showMessage('Could not copy budgets: ${error.message}');
    } catch (error) {
      _showMessage('Could not copy budgets: $error');
    } finally {
      if (mounted) setState(() => _copying = false);
    }
  }

  Future<void> _deleteBudget(Map<String, dynamic> row) async {
    if (!_canDeleteBudget(row)) return;
    final category = row['category_name']?.toString() ?? 'this budget';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete budget?'),
        content: Text(
            'Delete the $category budget for ${DateFormat('MMMM yyyy').format(_month)}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    try {
      await _client.from('budgets').delete().eq('id', row['id']);
      await _loadBudgetData();
      _showMessage('Budget deleted.');
    } on PostgrestException catch (error) {
      _showMessage('Could not delete budget: ${error.message}');
    } catch (error) {
      _showMessage('Could not delete budget: $error');
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _summaryCard({
    required String label,
    required String value,
    required IconData icon,
    required Color color,
    String? footnote,
  }) {
    return SoftCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, color: color, size: 15),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 11.5)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w800, color: color),
            ),
          ),
          if (footnote != null) ...[
            const SizedBox(height: 3),
            Text(footnote,
                maxLines: 2,
                style: const TextStyle(
                    color: AppColors.inkSoft, fontSize: 11)),
          ],
        ],
      ),
    );
  }

  Widget _summaryRow(List<Widget> cards) {
    return LayoutBuilder(builder: (context, c) {
      const gap = 10.0;
      final cols = c.maxWidth >= 720
          ? cards.length
          : (cards.length >= 3 ? 3 : cards.length);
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
    required Widget child,
    IconData? icon,
    Widget? trailing,
  }) {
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
                        fontSize: 16, fontWeight: FontWeight.w700)),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  Widget _budgetCard(Map<String, dynamic> row) {
    final category = row['category_name']?.toString() ?? 'Category';
    final limit = (row['limit_minor'] as num?)?.toInt() ?? 0;
    final carry = _carryFor(category);
    final available = limit + carry;
    final spent = _spentFor(category);
    final ratio = available <= 0 ? 1.0 : spent / available;
    final percentage = ratio * 100;
    final level = available <= 0
        ? BudgetAlertLevel.over
        : budgetAlertLevel(spent: spent, limit: available);
    final isOver = level == BudgetAlertLevel.over;
    final isNear = level == BudgetAlertLevel.near;
    final pace = budgetPace(
      month: _month,
      today: DateTime.now(),
      spent: spent,
      limit: available,
    );
    final average = _averages[_normaliseCategory(category)];
    final color = isOver
        ? _expenseColor
        : isNear
            ? _warningColor
            : _incomeColor;
    final status = isOver
        ? 'Over budget'
        : isNear
            ? 'Near limit'
            : 'On track';
    final remaining = available - spent;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.outline),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w800)),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.11),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    status,
                    style: TextStyle(
                      color: color,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (_canEdit) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: 'Edit budget',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _showBudgetDialog(existing: row),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                  ),
                ],
                if (_canDeleteBudget(row))
                  IconButton(
                    tooltip: 'Delete budget',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _deleteBudget(row),
                    icon: const Icon(Icons.delete_outline, size: 18),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Wrap(
              spacing: 28,
              runSpacing: 10,
              children: [
                _amountLabel('Spent', _money(spent)),
                _amountLabel('Budget', _money(limit)),
                if (carry != 0)
                  _amountLabel(
                    carry > 0 ? 'Carried over' : 'Overspent last month',
                    _money(carry.abs()),
                    valueColor: carry > 0 ? _incomeColor : _expenseColor,
                  ),
                _amountLabel(
                  remaining >= 0 ? 'Remaining' : 'Over by',
                  _money(remaining.abs()),
                  valueColor: remaining < 0 ? _expenseColor : _incomeColor,
                ),
              ],
              ),
            ),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: LinearProgressIndicator(
                value: ratio.clamp(0.0, 1.0).toDouble(),
                minHeight: 10,
                color: color,
                backgroundColor: AppColors.outline,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              available <= 0
                  ? 'No budget left after last month\'s overspend'
                  : '${percentage.toStringAsFixed(1)}% used',
              style: const TextStyle(
                  color: AppColors.inkSoft,
                  fontSize: 12,
                  fontWeight: FontWeight.w600),
            ),
            if (pace != null && !isOver) ...[
              const SizedBox(height: 6),
              Text(
                '${pace.daysLeft} ${pace.daysLeft == 1 ? 'day' : 'days'} left · '
                'you can spend ${_money(pace.dailyAllowance)} a day',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
              ),
              if (pace.willOverspend)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'At this pace you will spend about ${_money(pace.projected)} '
                    'this month, ${_money(pace.projected - available)} over the limit.',
                    style: TextStyle(
                        color: _warningColor,
                        fontSize: 11,
                        fontWeight: FontWeight.w700),
                  ),
                ),
            ],
            if (row['rollover_enabled'] == true) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  Icon(Icons.autorenew, size: 13, color: AppColors.inkSoft),
                  const SizedBox(width: 4),
                  Text(
                    'What is left (or overspent) carries into next month',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
                  ),
                ],
              ),
            ],
            if (average != null && average > 0) ...[
              const SizedBox(height: 4),
              Text(
                'Last 3 months average: ${_money(average)}'
                '${limit < average ? ' (your limit is lower)' : ''}',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _amountLabel(String label, String value, {Color? valueColor}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(color: AppColors.inkSoft, fontSize: 11)),
        const SizedBox(height: 3),
        Text(value,
            style: TextStyle(
                color: valueColor, fontWeight: FontWeight.w700, fontSize: 13)),
      ],
    );
  }

  Widget _unbudgetedSection() {
    final items = _unbudgetedSpending;
    if (items.isEmpty) return const SizedBox.shrink();

    return _sectionCard(
      title: 'Spending without a budget',
      icon: Icons.info_outline_rounded,
      child: Column(
        children: items.map((item) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(item.category,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
                Text(_money(item.amount),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Future<void> _editIncomePlan() async {
    if (!_canEdit) return;
    final amount = await showDialog<int>(
      context: context,
      builder: (_) => _IncomePlanDialog(
        initialMinor: _incomePlanned,
        monthLabel: DateFormat('MMMM yyyy').format(_month),
        currency: _currency,
      ),
    );
    if (amount == null || !mounted) return;
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return;

    try {
      final planId = _incomePlanId;
      if (planId != null) {
        await _client
            .from('income_plans')
            .update({'planned_minor': amount}).eq('id', planId);
      } else {
        await _client.from('income_plans').insert({
          // Personal plans always live in the owner's Personal Workspace.
          'household_id': _planScope == 'personal'
              ? widget.personalWorkspaceId
              : widget.householdId,
          'month_start': _monthStart,
          'currency_code': _currency,
          'planned_minor': amount,
          'plan_scope': _planScope,
          'owner_user_id': _planScope == 'personal' ? userId : null,
          'created_by': userId,
        });
      }
      await _loadBudgetData();
      _showMessage('Income plan saved.');
    } on PostgrestException catch (error) {
      _showMessage('Could not save income plan: ${error.message}');
    } catch (error) {
      _showMessage('Could not save income plan: $error');
    }
  }

  Widget _incomePlanCard() {
    final planned = _incomePlanned;
    final allocated = _totalLimits;
    final unplanned = (planned ?? 0) - allocated;

    return _sectionCard(
      title: 'Income plan',
      icon: Icons.account_balance_wallet_outlined,
      trailing: _canEdit
          ? TextButton.icon(
              onPressed: _editIncomePlan,
              icon: Icon(planned == null ? Icons.add : Icons.edit_outlined,
                  size: 16),
              label: Text(planned == null ? 'Set expected income' : 'Edit'),
            )
          : null,
      child: planned == null
          ? Text(
              'Enter the income you expect this month to see how much of it is still unplanned.',
              style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
            )
          : Wrap(
              spacing: 28,
              runSpacing: 10,
              children: [
                _amountLabel('Expected income', _money(planned)),
                _amountLabel('Budgeted', _money(allocated)),
                _amountLabel(
                  unplanned >= 0 ? 'Still unplanned' : 'Over-planned by',
                  _money(unplanned.abs()),
                  valueColor: unplanned >= 0 ? _incomeColor : _expenseColor,
                ),
                _amountLabel('Received so far', _money(_incomeReceived)),
              ],
            ),
    );
  }

  Widget _alertSummary() {
    final over = <String>[];
    final near = <String>[];
    final pacing = <String>[];
    final today = DateTime.now();

    for (final row in _currencyBudgets) {
      final category = row['category_name'].toString();
      final limit = _availableFor(row);
      final spent = _spentFor(category);
      final level = limit <= 0
          ? BudgetAlertLevel.over
          : budgetAlertLevel(spent: spent, limit: limit);
      switch (level) {
        case BudgetAlertLevel.over:
          over.add(category);
        case BudgetAlertLevel.near:
          near.add(category);
        case BudgetAlertLevel.onTrack:
          final pace = budgetPace(
              month: _month, today: today, spent: spent, limit: limit);
          if (pace != null && pace.willOverspend) pacing.add(category);
      }
    }

    if (over.isEmpty && near.isEmpty && pacing.isEmpty) {
      return const SizedBox.shrink();
    }

    final color = over.isNotEmpty ? _expenseColor : _warningColor;
    final lines = <String>[
      if (over.isNotEmpty) 'Over budget: ${over.join(', ')}',
      if (near.isNotEmpty) 'Above 80% of the limit: ${near.join(', ')}',
      if (pacing.isNotEmpty) 'On pace to go over: ${pacing.join(', ')}',
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.notifications_active_outlined, color: color),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: lines
                      .map((line) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 1),
                            child: Text(
                              line,
                              style: TextStyle(
                                  color: color, fontWeight: FontWeight.w700),
                            ),
                          ))
                      .toList(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final monthLabel = DateFormat('MMMM yyyy').format(_month);

    return RefreshIndicator(
      onRefresh: _loadBudgetData,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1250),
          child: ListView(
            key: const PageStorageKey<String>('budget-page-list'),
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 40),
            children: [
              // The heading sits on its own line: beside the buttons it was
              // squeezed down to one word a line on a phone.
              const ScreenTitle(
                title: 'Monthly Budget',
                subtitle: 'Category limits, and how the month is going.',
              ),
              if (_canEdit) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed:
                            _loading ? null : () => _showBudgetDialog(),
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('Add budget'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed:
                            _loading || _copying ? null : _copyLastMonth,
                        icon: const Icon(Icons.content_copy_outlined,
                            size: 18),
                        label: Text(
                          _copying ? 'Copying…' : 'Copy last month',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (widget.workspaceType == 'family') ...[
                const SizedBox(height: 14),
                SizedBox(
                  width: 220,
                  child: DropdownButtonFormField<String>(
                    initialValue: _planScope,
                    decoration: const InputDecoration(labelText: 'Plan scope'),
                    items: const [
                      DropdownMenuItem(
                          value: 'family', child: Text('Family budget')),
                      DropdownMenuItem(
                          value: 'personal', child: Text('Personal budget')),
                    ],
                    onChanged: (value) async {
                      if (value == null || value == _planScope) return;
                      setState(() => _planScope = value);
                      await _loadBudgetData();
                    },
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE1E6EF)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Previous month',
                          visualDensity: VisualDensity.compact,
                          onPressed: _loading ? null : () => _changeMonth(-1),
                          icon: const Icon(Icons.chevron_left),
                        ),
                        Text(monthLabel,
                            style: const TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 13)),
                        IconButton(
                          tooltip: 'Next month',
                          visualDensity: VisualDensity.compact,
                          onPressed: _loading ? null : () => _changeMonth(1),
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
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
                ],
              ),
              const SizedBox(height: 18),
              // The outline only when there is nothing right for this month
              // on screen. After a change on this page (a budget saved,
              // copied or deleted, the income plan edited) the cards stay
              // put under a thin line while the new figures load.
              if (_loading && _shownFor != _viewKey)
                const SkeletonPage(SkeletonLayout.cards,
                    withTitle: false, scrollable: false)
              else if (_error != null && !_loading)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      children: [
                        const Icon(Icons.cloud_off_outlined, size: 36),
                        const SizedBox(height: 8),
                        const Text('Could not load budget data'),
                        const SizedBox(height: 6),
                        SelectableText(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: _loadBudgetData,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Try again'),
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                // Newer figures on their way for what is already shown. The
                // line has a slot of its own, so the cards never move when it
                // comes and goes.
                SizedBox(
                  height: 3,
                  child: _loading
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(99),
                          child: const LinearProgressIndicator(minHeight: 3),
                        )
                      : null,
                ),
                const SizedBox(height: 10),
                _summaryRow([
                    _summaryCard(
                      label: 'Total budgeted',
                      value: _money(_totalBudgeted),
                      icon: Icons.account_balance_wallet_outlined,
                      color: _primaryColor,
                    ),
                    _summaryCard(
                      label: 'Total spent',
                      value: _money(_totalSpent),
                      icon: Icons.trending_down,
                      color: _expenseColor,
                    ),
                    _summaryCard(
                      label: _remaining >= 0 ? 'Remaining' : 'Over budget',
                      value: _money(_remaining.abs()),
                      icon: _remaining >= 0
                          ? Icons.savings_outlined
                          : Icons.warning_amber_rounded,
                      color: _remaining >= 0 ? _incomeColor : _expenseColor,
                      footnote: _remaining >= 0
                          ? 'Across all categories'
                          : 'Spent above total limits',
                    ),
                ]),
                const SizedBox(height: 14),
                _alertSummary(),
                if (_incomeAvailable) ...[
                  _incomePlanCard(),
                  const SizedBox(height: 14),
                ],
                _sectionCard(
                  title: 'Category budgets',
                  icon: Icons.pie_chart_outline_rounded,
                  trailing: Text(
                    '${_currencyBudgets.length} ${_currencyBudgets.length == 1 ? 'category' : 'categories'}',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                  ),
                  child: _currencyBudgets.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 22),
                          child: Center(
                            child: Column(
                              children: [
                                Icon(Icons.savings_outlined,
                                    size: 34, color: AppColors.inkSoft),
                                const SizedBox(height: 8),
                                const Text('No budgets for this month yet.'),
                                if (_canEdit) ...[
                                  const SizedBox(height: 10),
                                  OutlinedButton.icon(
                                    onPressed: () => _showBudgetDialog(),
                                    icon: const Icon(Icons.add, size: 18),
                                    label: const Text('Create first budget'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        )
                      : Column(
                          children: _currencyBudgets.map(_budgetCard).toList(),
                        ),
                ),
                const SizedBox(height: 14),
                _unbudgetedSection(),
                const SizedBox(height: 12),
                Text(
                  'Reporting note: actual spending uses expense transactions visible to your household role. Transfers, reversal entries and the original transactions they reverse are excluded. Amounts are not converted between currencies.',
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

class _CategorySpend {
  _CategorySpend({required this.category, required this.amount});

  final String category;
  int amount;
}

class _BudgetInput {
  const _BudgetInput(
      {required this.category,
      required this.limitMinor,
      required this.planScope,
      this.rollover = false});

  final String category;
  final int limitMinor;
  final String planScope;
  final bool rollover;
}

class _BudgetDialog extends StatefulWidget {
  const _BudgetDialog({
    required this.initialCategory,
    required this.initialAmountMinor,
    required this.suggestedCategories,
    required this.rolloverAvailable,
    required this.initialRollover,
    required this.householdId,
    required this.categories,
    required this.canChoosePlanScope,
    required this.initialPlanScope,
  });

  final String initialCategory;
  final int? initialAmountMinor;
  final List<String> suggestedCategories;
  final bool rolloverAvailable;
  final bool initialRollover;
  final String householdId;
  final List<FinanceCategory> categories;
  final bool canChoosePlanScope;
  final String initialPlanScope;

  @override
  State<_BudgetDialog> createState() => _BudgetDialogState();
}

class _BudgetDialogState extends State<_BudgetDialog> {
  late final TextEditingController _categoryController;
  late final TextEditingController _amountController;
  String? _validationError;
  late String _planScope;
  late bool _rollover;

  @override
  void initState() {
    super.initState();
    _planScope = widget.initialPlanScope;
    _rollover = widget.initialRollover;
    _categoryController = TextEditingController(text: widget.initialCategory);
    _amountController = TextEditingController(
      text: widget.initialAmountMinor == null
          ? ''
          : (widget.initialAmountMinor! / 100).toStringAsFixed(2),
    );
  }

  @override
  void dispose() {
    _categoryController.dispose();
    _amountController.dispose();
    super.dispose();
  }

  void _selectSuggestedCategory(String value) {
    setState(() {
      _categoryController.text = value;
      _validationError = null;
    });
  }

  void _submit() {
    final category = _categoryController.text.trim();
    final amount = double.tryParse(_amountController.text.trim());

    if (category.isEmpty || category.length > 80) {
      setState(() =>
          _validationError = 'Enter a category name (up to 80 characters).');
      return;
    }
    if (amount == null || !amount.isFinite || amount <= 0) {
      setState(
          () => _validationError = 'Enter a budget amount greater than zero.');
      return;
    }
    final minor = (amount * 100).round();
    if (minor <= 0) {
      setState(() => _validationError = 'The amount is too small.');
      return;
    }

    Navigator.pop(
      context,
      _BudgetInput(
          category: category,
          limitMinor: minor,
          planScope: _planScope,
          rollover: _rollover),
    );
  }

  @override
  Widget build(BuildContext context) {
    final suggestions = widget.suggestedCategories
        .where((value) =>
            value.toLowerCase() !=
            _categoryController.text.trim().toLowerCase())
        .take(8)
        .toList();

    return AlertDialog(
      title: Text(
          widget.initialCategory.isEmpty ? 'Create budget' : 'Edit budget'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.categories.isNotEmpty)
                CategoryField(
                  controller: _categoryController,
                  householdId: widget.householdId,
                  categories: widget.categories,
                  kind: 'expense',
                  onChanged: () => setState(() => _validationError = null),
                )
              else
                TextField(
                  controller: _categoryController,
                  maxLength: 80,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Category',
                    hintText: 'e.g. Groceries, Rent, Transport',
                  ),
                  onChanged: (_) => setState(() => _validationError = null),
                ),
              if (widget.categories.isEmpty && suggestions.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text('Use an existing expense category',
                    style:
                        TextStyle(color: AppColors.inkSoft, fontSize: 11)),
                const SizedBox(height: 7),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: suggestions
                      .map((value) => ActionChip(
                            label: Text(value),
                            onPressed: () => _selectSuggestedCategory(value),
                          ))
                      .toList(),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _amountController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Monthly limit',
                  hintText: 'e.g. 10000',
                ),
                onChanged: (_) => setState(() => _validationError = null),
                onSubmitted: (_) => _submit(),
              ),
              if (widget.rolloverAvailable)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Carry over to next month'),
                  subtitle: const Text(
                      'What is left, or the overspend, is added to next month\'s budget.'),
                  value: _rollover,
                  onChanged: (value) => setState(() => _rollover = value),
                ),
              if (widget.canChoosePlanScope) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _planScope,
                  decoration:
                      const InputDecoration(labelText: 'Who owns this budget?'),
                  items: const [
                    DropdownMenuItem(
                        value: 'family',
                        child:
                            Text('Family – stays with the Family Workspace')),
                    DropdownMenuItem(
                        value: 'personal',
                        child: Text('Personal – moves with me if I leave')),
                  ],
                  onChanged: (value) =>
                      setState(() => _planScope = value ?? _planScope),
                ),
              ],
              if (_validationError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _validationError!,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.error, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Save budget'),
        ),
      ],
    );
  }
}

class _IncomePlanDialog extends StatefulWidget {
  const _IncomePlanDialog({
    required this.initialMinor,
    required this.monthLabel,
    required this.currency,
  });

  final int? initialMinor;
  final String monthLabel;
  final String currency;

  @override
  State<_IncomePlanDialog> createState() => _IncomePlanDialogState();
}

class _IncomePlanDialogState extends State<_IncomePlanDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialMinor == null
        ? ''
        : (widget.initialMinor! / 100).toStringAsFixed(2),
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = double.tryParse(_controller.text.trim());
    if (value == null || !value.isFinite || value < 0) {
      setState(() => _error = 'Enter an amount of zero or more.');
      return;
    }
    Navigator.pop(context, (value * 100).round());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Expected income, ${widget.monthLabel}'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Expected income (${widget.currency})',
                hintText: 'e.g. 85000',
              ),
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              DialogErrorText(_error!),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Save')),
      ],
    );
  }
}
