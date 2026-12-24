import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/budget_insights.dart';
import '../models/budget_view.dart';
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

  static const _incomeColor = AppColors.positive;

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
  // Budget groups (Fixed, Flexible, Occasional) and targets: there once
  // migration 20261224000100 is applied. Until then every budget is flexible.
  bool _groupsAvailable = true;
  bool _rebalanceDismissed = false;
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
    // One currency per workspace: the one chosen when it was created.
    _currency = widget.initialCurrency;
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

  /// This month's budgets, and which optional columns the database has:
  /// rollover (migration 20261212000100) and groups with targets
  /// (20261224000100). Without them the page works with what is there.
  Future<(List<Map<String, dynamic>>, bool, bool)> _loadBudgetRows() async {
    const base = 'id, category_name, currency_code, limit_minor, '
        'month_start, plan_scope, owner_user_id';
    Future<List<Map<String, dynamic>>> load(String columns) async =>
        List<Map<String, dynamic>>.from(await _client
            .from('budgets')
            .select(columns)
            .eq('household_id', widget.householdId)
            .eq('month_start', _monthStart)
            .order('category_name'));
    try {
      return (
        await load('$base, rollover_enabled, budget_group, target_minor, '
            'target_date'),
        true,
        true,
      );
    } on PostgrestException catch (error) {
      if (!error.message.contains('budget_group') &&
          !error.message.contains('target_')) {
        if (!error.message.contains('rollover_enabled')) rethrow;
        return (await load(base), false, false);
      }
    }
    try {
      return (await load('$base, rollover_enabled'), true, false);
    } on PostgrestException catch (error) {
      if (!error.message.contains('rollover_enabled')) rethrow;
      return (await load(base), false, false);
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
                _fetchAll((from, to) async =>
                    List<Map<String, dynamic>>.from(await _client
                        .from('transactions')
                        .select(
                          'id, transaction_type, amount_minor, currency_code, '
                          'category_name, description, transaction_date, '
                          'reversal_of_id',
                        )
                        .eq('household_id', transactionWorkspaceId)
                        .eq('transaction_type', 'expense')
                        .gte('transaction_date', _monthStart)
                        .lte('transaction_date', _monthEnd)
                        .order('transaction_date', ascending: false)
                        .order('id')
                        .range(from, to))),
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

      final (budgetRows, rolloverAvailable, groupsAvailable) =
          results[0] as (List<Map<String, dynamic>>, bool, bool);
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
        _groupsAvailable = groupsAvailable;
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
        existing.count++;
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
      return moneyFormat(_currency, decimalDigits: minor % 100 == 0 ? 0 : 2)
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

  Future<void> _showBudgetDialog({
    Map<String, dynamic>? existing,
    String? forCategory,
    int? amountMinor,
    BudgetGroup? group,
  }) async {
    if (!_canEdit) return;
    final name = existing?['category_name']?.toString() ?? forCategory ?? '';
    final key = _normaliseCategory(name);
    final lastMonth = DateFormat('yyyy-MM')
        .format(DateTime(_month.year, _month.month - 1));
    var lastMonthSpent = 0;
    for (final row in _historyTransactions) {
      if (row['currency_code']?.toString() != _currency ||
          row['reversal_of_id'] != null ||
          _reversedTransactionIds.contains(row['id']?.toString())) {
        continue;
      }
      if ((row['transaction_date']?.toString() ?? '').startsWith(lastMonth) &&
          _normaliseCategory(row['category_name']?.toString() ?? '') == key) {
        lastMonthSpent += (row['amount_minor'] as num?)?.toInt() ?? 0;
      }
    }
    final existingLimit = (existing?['limit_minor'] as num?)?.toInt();

    final result = await showModalBottomSheet<_BudgetInput>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (_) => _BudgetDialog(
        initialCategory: name,
        initialAmountMinor: existingLimit ?? amountMinor,
        suggestedCategories: _suggestedCategories,
        rolloverAvailable: _rolloverAvailable,
        initialRollover: existing?['rollover_enabled'] == true,
        householdId: widget.householdId,
        categories: _categories,
        canChoosePlanScope:
            widget.workspaceType == 'family' && existing == null,
        initialPlanScope: existing?['plan_scope']?.toString() ?? _planScope,
        groupsAvailable: _groupsAvailable,
        initialGroup: existing != null
            ? _groupOf(existing)
            : group ?? (name.isEmpty ? BudgetGroup.flexible : guessBudgetGroup(name)),
        initialTargetMinor: (existing?['target_minor'] as num?)?.toInt(),
        initialTargetDate:
            DateTime.tryParse(existing?['target_date']?.toString() ?? ''),
        usualMinor: _averages[key] ?? 0,
        lastMonthMinor: lastMonthSpent,
        monthLabel: DateFormat('MMMM yyyy').format(_month),
        freeToSpend: _freeAvailable - _freeSpent,
        existingLimitMinor: existingLimit,
        existingGroup: existing == null ? null : _groupOf(existing),
        money: _money,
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
          ..._groupFields(result),
        }).eq('id', existingId);
      } else {
        await _client.from('budgets').insert({
          'household_id': widget.householdId,
          'category_name': category,
          'currency_code': _currency,
          'limit_minor': result.limitMinor,
          if (_rolloverAvailable) 'rollover_enabled': result.rollover,
          ..._groupFields(result),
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

  /// The group and target columns, once the database has them.
  Map<String, dynamic> _groupFields(_BudgetInput result) => _groupsAvailable
      ? {
          'budget_group': result.group.name,
          'target_minor':
              result.group == BudgetGroup.occasional ? result.targetMinor : null,
          'target_date': result.group == BudgetGroup.occasional &&
                  result.targetDate != null
              ? DateFormat('yyyy-MM-dd').format(result.targetDate!)
              : null,
        }
      : const {};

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
              'owner_user_id${_rolloverAvailable ? ', rollover_enabled' : ''}'
              '${_groupsAvailable ? ', budget_group, target_minor, target_date' : ''}')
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
          if (_groupsAvailable) ...{
            'budget_group': row['budget_group'] ?? 'flexible',
            'target_minor': row['target_minor'],
            'target_date': row['target_date'],
          },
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

  // ---------------------------------------------------------------------
  // The page's figures, by group
  // ---------------------------------------------------------------------

  BudgetGroup _groupOf(Map<String, dynamic> row) =>
      budgetGroupOf(row['budget_group']);

  List<Map<String, dynamic>> _budgetsIn(BudgetGroup group) =>
      [for (final row in _currencyBudgets) if (_groupOf(row) == group) row];

  /// The budgets "free to spend" is worked out from: the flexible ones, or
  /// every budget when none is flexible yet.
  List<Map<String, dynamic>> get _spendingBudgets {
    final flexible = _budgetsIn(BudgetGroup.flexible);
    return flexible.isNotEmpty ? flexible : _currencyBudgets;
  }

  int get _freeAvailable =>
      _spendingBudgets.fold<int>(0, (sum, row) => sum + _availableFor(row));

  int get _freeSpent => _spendingBudgets.fold<int>(
      0, (sum, row) => sum + _spentFor(row['category_name'].toString()));

  bool get _isCurrentMonth {
    final now = DateTime.now();
    return _month.year == now.year && _month.month == now.month;
  }

  Color _paceColor(PaceState state) => switch (state) {
        PaceState.over => AppColors.negative,
        PaceState.headingOver => _headingOverColor,
        PaceState.onTrack => _incomeColor,
      };

  static const _headingOverColor = Color(0xFFC2410C);

  /// The day picked on the pace line by touch, or null.
  int? _paceDay;

  void _pickPaceDay(double dx, double width, int daysInMonth, int known) {
    if (width <= 0 || known == 0) return;
    final day = (dx / width * daysInMonth).round().clamp(1, known);
    if (day != _paceDay) setState(() => _paceDay = day);
  }

  /// Spending in the flexible budgets, day by day, for the pace line.
  List<int> get _paceSeries {
    final keys = {
      for (final row in _spendingBudgets)
        _normaliseCategory(row['category_name'].toString()),
    };
    final byDay = <int, int>{};
    for (final row in _expenseTransactions) {
      if (row['currency_code']?.toString() != _currency ||
          row['reversal_of_id'] != null ||
          _reversedTransactionIds.contains(row['id']?.toString())) {
        continue;
      }
      final raw = row['category_name']?.toString().trim() ?? '';
      if (!keys.contains(
          _normaliseCategory(raw.isEmpty ? 'Uncategorised' : raw))) {
        continue;
      }
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
      if (date == null) continue;
      byDay[date.day] =
          (byDay[date.day] ?? 0) + ((row['amount_minor'] as num?)?.toInt() ?? 0);
    }
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final upTo = _isCurrentMonth
        ? DateTime.now().day
        : (monthProgress(_month, DateTime.now()) >= 1 ? daysInMonth : 0);
    return cumulativeByDay(byDay, daysInMonth, upTo);
  }

  // ---------------------------------------------------------------------
  // Headline: free to spend, with the pace line
  // ---------------------------------------------------------------------

  Widget _headlineCard() {
    final free = _freeAvailable - _freeSpent;
    final daysLeft = daysLeftIn(_month, DateTime.now());
    final state = paceState(
      spent: _freeSpent,
      available: _freeAvailable,
      month: _month,
      today: DateTime.now(),
    );
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final status = free < 0
        ? 'Over budget by ${_money(-free)}'
        : switch (state) {
            PaceState.headingOver => 'Spending faster than planned',
            PaceState.over => 'Over budget',
            PaceState.onTrack => 'On track',
          };
    final planned = _incomePlanned;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: AppGradients.primary,
        borderRadius: BorderRadius.circular(24),
      ),
      child: DefaultTextStyle.merge(
        style: const TextStyle(color: Colors.white),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              free < 0 ? 'Over budget this month' : 'Free to spend this month',
              style: TextStyle(
                  fontSize: 13, color: Colors.white.withValues(alpha: 0.9)),
            ),
            const SizedBox(height: 4),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: 10,
              children: [
                Text(
                  _money(free.abs()),
                  style: const TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5),
                ),
                if (_isCurrentMonth && daysLeft > 0 && free > 0)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      '$daysLeft ${daysLeft == 1 ? 'day' : 'days'} left · '
                      '${_money(free ~/ daysLeft)} a day',
                      style: TextStyle(
                          fontSize: 13,
                          color: Colors.white.withValues(alpha: 0.9)),
                    ),
                  ),
              ],
            ),
            if (_freeAvailable > 0) ...[
              const SizedBox(height: 10),
              Builder(builder: (context) {
                final series = _paceSeries;
                final picked = _paceDay == null || series.isEmpty
                    ? null
                    : _paceDay!.clamp(1, series.length);
                final even = picked == null
                    ? 0
                    : (_freeAvailable * picked / daysInMonth).round();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      height: 20,
                      child: picked == null
                          ? Text(
                              series.isEmpty
                                  ? ''
                                  : 'Touch the line to see a day',
                              style: TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.white.withValues(alpha: 0.75)),
                            )
                          : Text(
                              '${DateFormat('d MMM').format(DateTime(_month.year, _month.month, picked))}'
                              ' · spent ${_money(series[picked - 1])}'
                              ' · even pace ${_money(even)}',
                              style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700),
                            ),
                    ),
                    LayoutBuilder(builder: (context, box) {
                      void at(Offset p) => _pickPaceDay(
                          p.dx, box.maxWidth, daysInMonth, series.length);
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (d) => at(d.localPosition),
                        onHorizontalDragStart: (d) => at(d.localPosition),
                        onHorizontalDragUpdate: (d) => at(d.localPosition),
                        child: SizedBox(
                          height: 64,
                          width: double.infinity,
                          child: Semantics(
                            label: 'Spending so far against an even pace',
                            child: CustomPaint(
                              painter: _PacePainter(
                                series: series,
                                daysInMonth: daysInMonth,
                                limit: _freeAvailable,
                                picked: picked,
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                  ],
                );
              }),
              const SizedBox(height: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      state == PaceState.onTrack && free >= 0
                          ? Icons.check_circle_outline
                          : Icons.trending_up_rounded,
                      size: 16,
                      color: const Color(0xFFFDE68A),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                        child: Text(status,
                            style: const TextStyle(fontSize: 13))),
                  ],
                ),
              ),
            ],
            if (_incomeAvailable) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text.rich(
                      planned == null
                          ? const TextSpan(text: 'No income plan for this month')
                          : TextSpan(children: [
                              const TextSpan(text: 'Income in '),
                              TextSpan(
                                  text: _money(_incomeReceived),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700)),
                              TextSpan(
                                  text: ' of ${_money(planned)} expected'),
                            ]),
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  if (_canEdit)
                    TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: _editIncomePlan,
                      child: Text(planned == null ? 'Set plan' : 'Edit plan'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Groups and rows
  // ---------------------------------------------------------------------

  Widget _groupCard(BudgetGroup group) {
    final rows = _budgetsIn(group);
    if (rows.isEmpty) return const SizedBox.shrink();
    final available = rows.fold<int>(0, (sum, r) => sum + _availableFor(r));
    final spent = rows.fold<int>(
        0, (sum, r) => sum + _spentFor(r['category_name'].toString()));
    final monthly = rows.fold<int>(
        0, (sum, r) => sum + ((r['limit_minor'] as num?)?.toInt() ?? 0));

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: SoftCard(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Text(budgetGroupLabel(group),
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, fontSize: 16)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(budgetGroupNote(group),
                        style:
                            TextStyle(fontSize: 12, color: AppColors.inkSoft)),
                  ),
                  Text.rich(
                    group == BudgetGroup.occasional
                        ? TextSpan(children: [
                            TextSpan(
                                text: _money(monthly),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.ink)),
                            const TextSpan(text: ' a month'),
                          ])
                        : TextSpan(children: [
                            TextSpan(
                                text: _money(spent),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.ink)),
                            TextSpan(text: ' of ${_money(available)}'),
                          ]),
                    style: TextStyle(fontSize: 13, color: AppColors.inkSoft),
                  ),
                ],
              ),
            ),
            for (final row in rows) ...[
              const Divider(height: 1, color: Color(0xFFF0EFFA)),
              switch (group) {
                BudgetGroup.fixed => _fixedRow(row),
                BudgetGroup.flexible => _flexibleRow(row),
                BudgetGroup.occasional => _occasionalRow(row),
              },
            ],
            if (group == BudgetGroup.flexible && _isCurrentMonth)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'The small mark on each bar is where an even pace would be today.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.inkSoft),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _fixedRow(Map<String, dynamic> row) {
    final category = row['category_name'].toString();
    final available = _availableFor(row);
    final spent = _spentFor(category);
    final paid = available > 0 && spent >= available * 0.95;
    final over = spent > available;
    return InkWell(
      onTap: () => _showCategorySheet(row),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: paid ? const Color(0xFFECFDF3) : AppColors.background,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(
                paid ? Icons.check_rounded : Icons.event_outlined,
                size: 19,
                color: paid ? _incomeColor : AppColors.violet,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(
                    over
                        ? 'Paid ${_money(spent)} · ${_money(spent - available)} more than planned'
                        : paid
                            ? 'Paid ${_money(spent)}'
                            : spent > 0
                                ? 'Paid ${_money(spent)} · ${_money(available - spent)} to go'
                                : 'Not paid yet',
                    style: TextStyle(
                        fontSize: 12,
                        color: over ? AppColors.negative : AppColors.inkSoft),
                  ),
                ],
              ),
            ),
            Text(_money(available),
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: paid ? AppColors.ink : AppColors.inkSoft)),
          ],
        ),
      ),
    );
  }

  Widget _bar(double value, Color color, {double? marker}) {
    return SizedBox(
      height: 12,
      child: LayoutBuilder(
        builder: (context, box) => Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: 0,
              right: 0,
              top: 2,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: value.clamp(0.0, 1.0).toDouble(),
                  minHeight: 8,
                  color: color,
                  backgroundColor: const Color(0xFFF0EFFA),
                ),
              ),
            ),
            if (marker != null && marker > 0 && marker < 1)
              Positioned(
                left: box.maxWidth * marker - 1,
                top: 0,
                child: Container(width: 2, height: 12, color: AppColors.ink),
              ),
          ],
        ),
      ),
    );
  }

  Widget _flexibleRow(Map<String, dynamic> row) {
    final category = row['category_name'].toString();
    final available = _availableFor(row);
    final spent = _spentFor(category);
    final carry = _carryFor(category);
    final state = paceState(
        spent: spent, available: available, month: _month, today: DateTime.now());
    final color = _paceColor(state);
    final left = available - spent;
    final daysLeft = daysLeftIn(_month, DateTime.now());
    final String note;
    switch (state) {
      case PaceState.over:
        note = '${_money(-left)} over';
      case PaceState.headingOver:
        note = 'Heading over · ${_money(left)} left for $daysLeft '
            '${daysLeft == 1 ? 'day' : 'days'}';
      case PaceState.onTrack:
        note = carry > 0
            ? 'On track · incl. ${_money(carry)} carried over'
            : carry < 0
                ? 'On track · ${_money(-carry)} overspent last month taken off'
                : 'On track';
    }
    return InkWell(
      onTap: () => _showCategorySheet(row),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: _money(spent),
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: state == PaceState.over
                                ? AppColors.negative
                                : AppColors.ink)),
                    TextSpan(
                        text: ' of ${_money(available)}',
                        style: TextStyle(color: AppColors.inkSoft)),
                  ]),
                  style: const TextStyle(fontSize: 13),
                ),
              ],
            ),
            const SizedBox(height: 6),
            _bar(
              available <= 0 ? 1 : spent / available,
              color,
              marker: _isCurrentMonth
                  ? monthProgress(_month, DateTime.now())
                  : null,
            ),
            const SizedBox(height: 4),
            Text(note,
                style: TextStyle(
                    fontSize: 12, color: color, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }

  Widget _occasionalRow(Map<String, dynamic> row) {
    final category = row['category_name'].toString();
    final monthly = (row['limit_minor'] as num?)?.toInt() ?? 0;
    final saved = _availableFor(row) - _spentFor(category);
    final target = (row['target_minor'] as num?)?.toInt();
    final due = DateTime.tryParse(row['target_date']?.toString() ?? '');
    return InkWell(
      onTap: () => _showCategorySheet(row),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: _money(saved),
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: saved < 0
                                ? AppColors.negative
                                : AppColors.ink)),
                    TextSpan(
                        text: target == null
                            ? ' saved'
                            : ' of ${_money(target)}',
                        style: TextStyle(color: AppColors.inkSoft)),
                  ]),
                  style: const TextStyle(fontSize: 13),
                ),
              ],
            ),
            if (target != null) ...[
              const SizedBox(height: 6),
              _bar(saved / target, AppColors.violet),
            ],
            const SizedBox(height: 4),
            Text(
              [
                if (due != null) 'Due ${DateFormat('MMM yyyy').format(due)}',
                '${_money(monthly)} a month',
              ].join(' · '),
              style: TextStyle(fontSize: 12, color: AppColors.inkSoft),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Rebalance, unplanned income, not budgeted
  // ---------------------------------------------------------------------

  RebalanceMove? get _rebalance {
    if (!_canEdit || _rebalanceDismissed) return null;
    return suggestRebalance([
      for (final row in _budgetsIn(BudgetGroup.flexible))
        BudgetLine(row['category_name'].toString(), _availableFor(row),
            _spentFor(row['category_name'].toString())),
    ]);
  }

  Future<void> _applyRebalance(RebalanceMove move) async {
    Map<String, dynamic>? find(String category) => _currencyBudgets
        .where((r) =>
            _normaliseCategory(r['category_name'].toString()) ==
            _normaliseCategory(category))
        .firstOrNull;
    final from = find(move.from);
    final to = find(move.to);
    if (from == null || to == null) return;
    final fromLimit = (from['limit_minor'] as num).toInt();
    if (fromLimit - move.amount <= 0) {
      _showMessage('${move.from} has no budget of its own left to move.');
      return;
    }
    try {
      await _client
          .from('budgets')
          .update({'limit_minor': fromLimit - move.amount}).eq('id', from['id']);
      await _client.from('budgets').update({
        'limit_minor': (to['limit_minor'] as num).toInt() + move.amount,
      }).eq('id', to['id']);
      await _loadBudgetData();
      _showMessage('Moved ${_money(move.amount)} from ${move.from} to ${move.to}.');
    } catch (error) {
      _showMessage('Could not rebalance: $error');
      await _loadBudgetData();
    }
  }

  Widget _rebalanceCard(RebalanceMove move) {
    final total = _budgetsIn(BudgetGroup.flexible)
        .fold<int>(0, (sum, r) => sum + _availableFor(r));
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: SoftCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: const Icon(Icons.swap_horiz_rounded,
                      size: 20, color: AppColors.violet),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text('Rebalance budgets',
                      style: TextStyle(fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFF6F5FF),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(TextSpan(children: [
                    const TextSpan(text: 'Move '),
                    TextSpan(
                        text: _money(move.amount),
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    TextSpan(text: ' from ${move.from} to ${move.to}'),
                  ])),
                  const SizedBox(height: 2),
                  Text('Your total budget stays ${_money(total)}',
                      style:
                          TextStyle(fontSize: 12, color: AppColors.inkSoft)),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () =>
                        setState(() => _rebalanceDismissed = true),
                    child: const Text('Not now'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    onPressed: () => _applyRebalance(move),
                    child: const Text('Rebalance'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _unplannedNudge() {
    final planned = _incomePlanned;
    if (!_incomeAvailable || planned == null) return const SizedBox.shrink();
    final unplanned = planned - _totalLimits;
    if (unplanned <= 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF7ED),
          border: Border.all(color: const Color(0xFFFED7AA)),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline, size: 20, color: _headingOverColor),
            const SizedBox(width: 10),
            Expanded(
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(
                      text:
                          '${_money(unplanned)} of this month\'s expected income has no job yet. ',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const TextSpan(
                      text: 'Give it a budget, or send it to savings or a goal.'),
                ]),
                style: const TextStyle(fontSize: 13, color: Color(0xFF7C2D12)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _notBudgetedCard() {
    final items = _unbudgetedSpending;
    if (items.isEmpty) return const SizedBox.shrink();
    final total = items.fold<int>(0, (sum, item) => sum + item.amount);
    final averages = _averages;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: SoftCard(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('Not budgeted',
                        style: TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 16)),
                  ),
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(
                          text: _money(total),
                          style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              color: AppColors.ink)),
                      const TextSpan(text: ' this month'),
                    ]),
                    style: TextStyle(fontSize: 13, color: AppColors.inkSoft),
                  ),
                ],
              ),
            ),
            for (final item in items) ...[
              const Divider(height: 1, color: Color(0xFFF0EFFA)),
              _notBudgetedRow(item, total,
                  averages[_normaliseCategory(item.category)] ?? 0),
            ],
          ],
        ),
      ),
    );
  }

  Widget _notBudgetedRow(_CategorySpend item, int total, int usual) {
    final transfer = looksLikeTransfer(item.category);
    final vague = !transfer &&
        isVagueCategory(item.category) &&
        total > 0 &&
        item.amount * 3 > total;
    final suggestion = suggestedBudgetMinor(usual > 0 ? usual : item.amount);
    Widget? hint;
    if (transfer) {
      hint = Container(
        margin: const EdgeInsets.only(top: 3),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: const Color(0xFFE0F2FE),
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Text('Looks like a transfer, not spending',
            style: TextStyle(fontSize: 11.5, color: AppColors.skyText)),
      );
    } else if (vague) {
      hint = Text(
          'Large and vague: ${item.count} ${item.count == 1 ? 'entry' : 'entries'} to sort',
          style: const TextStyle(fontSize: 12, color: _headingOverColor));
    } else if (usual > 0) {
      hint = Text('Usually ${_money(usual)} a month',
          style: TextStyle(fontSize: 12, color: AppColors.inkSoft));
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.category,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                if (hint != null) hint,
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(_money(item.amount),
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              if (_canEdit && !transfer && suggestion > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      visualDensity: VisualDensity.compact,
                      textStyle: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                    onPressed: () => _showBudgetDialog(
                      forCategory: item.category,
                      amountMinor: suggestion,
                      group: guessBudgetGroup(item.category),
                    ),
                    child: Text('+ Budget ${_money(suggestion)}'),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Tapping a budget: its details and actions
  // ---------------------------------------------------------------------

  /// What [category] spent in each of the five months before this one, then
  /// this month: for the sheet's small chart.
  List<(String, int)> _sixMonths(String category) {
    final key = _normaliseCategory(category);
    final totals = <String, int>{};
    for (final row in _historyTransactions) {
      if (row['currency_code']?.toString() != _currency ||
          row['reversal_of_id'] != null ||
          _reversedTransactionIds.contains(row['id']?.toString())) {
        continue;
      }
      final raw = row['category_name']?.toString().trim() ?? '';
      if (_normaliseCategory(raw.isEmpty ? 'Uncategorised' : raw) != key) {
        continue;
      }
      final date = row['transaction_date']?.toString() ?? '';
      if (date.length < 7) continue;
      totals[date.substring(0, 7)] = (totals[date.substring(0, 7)] ?? 0) +
          ((row['amount_minor'] as num?)?.toInt() ?? 0);
    }
    return [
      for (var back = 5; back >= 1; back--)
        () {
          final month = DateTime(_month.year, _month.month - back);
          return (
            DateFormat('MMM').format(month),
            totals[DateFormat('yyyy-MM').format(month)] ?? 0,
          );
        }(),
      (DateFormat('MMM').format(_month), _spentFor(category)),
    ];
  }

  List<Map<String, dynamic>> _entriesFor(String category) {
    final key = _normaliseCategory(category);
    return [
      for (final row in _expenseTransactions)
        if (row['currency_code']?.toString() == _currency &&
            row['reversal_of_id'] == null &&
            !_reversedTransactionIds.contains(row['id']?.toString()) &&
            _normaliseCategory(
                    (row['category_name']?.toString().trim() ?? '').isEmpty
                        ? 'Uncategorised'
                        : row['category_name'].toString().trim()) ==
                key)
          row,
    ];
  }

  Future<void> _updateBudget(
      Map<String, dynamic> row, Map<String, dynamic> changes, String done) async {
    try {
      await _client.from('budgets').update(changes).eq('id', row['id']);
      await _loadBudgetData();
      _showMessage(done);
    } on PostgrestException catch (error) {
      _showMessage('Could not save: ${error.message}');
    }
  }

  Future<void> _showCategorySheet(Map<String, dynamic> row) async {
    final category = row['category_name'].toString();
    final group = _groupOf(row);
    final available = _availableFor(row);
    final limit = (row['limit_minor'] as num?)?.toInt() ?? 0;
    final spent = _spentFor(category);
    final usual = _averages[_normaliseCategory(category)] ?? 0;
    final state = paceState(
        spent: spent, available: available, month: _month, today: DateTime.now());
    final months = _sixMonths(category);
    final peak = months.fold<int>(available, (m, e) => e.$2 > m ? e.$2 : m);
    final entries = _entriesFor(category);
    final left = available - spent;
    final rollover = row['rollover_enabled'] == true;

    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(category,
                            style: const TextStyle(
                                fontSize: 20, fontWeight: FontWeight.w800)),
                        Text(
                            '${budgetGroupLabel(group)} · ${DateFormat('MMMM yyyy').format(_month)}',
                            style: TextStyle(
                                fontSize: 12.5, color: AppColors.inkSoft)),
                      ],
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: _paceColor(state).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      left < 0 ? '${_money(-left)} over' : '${_money(left)} left',
                      style: TextStyle(
                          color: _paceColor(state),
                          fontWeight: FontWeight.w700,
                          fontSize: 12),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  for (final (label, value, colour) in [
                    ('Spent', spent, left < 0 ? AppColors.negative : AppColors.ink),
                    ('Budget', limit, AppColors.ink),
                    ('Usually', usual, AppColors.ink),
                  ]) ...[
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF6F5FF),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label,
                                style: TextStyle(
                                    fontSize: 11.5, color: AppColors.inkSoft)),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(_money(value),
                                  style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      color: colour)),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (label != 'Usually') const SizedBox(width: 8),
                  ],
                ],
              ),
              const SizedBox(height: 14),
              Text('Last 6 months',
                  style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft)),
              const SizedBox(height: 6),
              SizedBox(
                height: 84,
                child: LayoutBuilder(
                  builder: (context, box) => Stack(
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          for (var i = 0; i < months.length; i++) ...[
                            if (i > 0) const SizedBox(width: 10),
                            Expanded(
                              child: Container(
                                height: peak <= 0
                                    ? 2
                                    : (box.maxHeight * months[i].$2 / peak)
                                        .clamp(2.0, box.maxHeight),
                                decoration: BoxDecoration(
                                  color: i == months.length - 1
                                      ? _paceColor(state)
                                      : const Color(0xFFC4B5FD),
                                  borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(6)),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (peak > 0 && available > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: box.maxHeight * available / peak,
                          child: Container(
                              height: 1.5,
                              color: AppColors.violet.withValues(alpha: 0.7)),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  for (var i = 0; i < months.length; i++) ...[
                    if (i > 0) const SizedBox(width: 10),
                    Expanded(
                      child: Text(months[i].$1,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 11,
                              color: AppColors.inkSoft,
                              fontWeight: i == months.length - 1
                                  ? FontWeight.w700
                                  : FontWeight.w400)),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Text('The line is this month\'s budget.',
                  style: TextStyle(fontSize: 11.5, color: AppColors.inkSoft)),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.list_alt_rounded,
                    color: AppColors.violet),
                title: Text(entries.isEmpty
                    ? 'No entries this month'
                    : 'See the ${entries.length} ${entries.length == 1 ? 'entry' : 'entries'}'),
                trailing: entries.isEmpty ? null : const Icon(Icons.chevron_right),
                onTap: entries.isEmpty
                    ? null
                    : () => Navigator.of(sheet).pop('entries'),
              ),
              if (_canEdit) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading:
                      const Icon(Icons.edit_outlined, color: AppColors.violet),
                  title: Text(usual > 0 && usual != limit
                      ? 'Change budget · usually ${_money(usual)}'
                      : 'Change budget'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(sheet).pop('edit'),
                ),
                if (_rolloverAvailable)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary:
                        const Icon(Icons.autorenew, color: AppColors.violet),
                    title: const Text('Carry left-over into next month'),
                    value: rollover,
                    onChanged: (_) => Navigator.of(sheet)
                        .pop(rollover ? 'rollover-off' : 'rollover-on'),
                  ),
                if (_groupsAvailable)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.grid_view_rounded,
                        color: AppColors.violet),
                    title: Text('Group: ${budgetGroupLabel(group)}'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(sheet).pop('group'),
                  ),
              ],
              if (_canDeleteBudget(row))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.delete_outline,
                      color: AppColors.negative),
                  title: const Text('Remove this budget',
                      style: TextStyle(color: AppColors.negative)),
                  onTap: () => Navigator.of(sheet).pop('delete'),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'entries':
        await _showEntries(category, entries);
      case 'edit':
        await _showBudgetDialog(existing: row);
      case 'rollover-on':
      case 'rollover-off':
        await _updateBudget(row, {'rollover_enabled': action == 'rollover-on'},
            action == 'rollover-on'
                ? 'What is left now carries into next month.'
                : 'Carry-over turned off.');
      case 'group':
        final picked = await showDialog<BudgetGroup>(
          context: context,
          builder: (dialog) => SimpleDialog(
            title: const Text('Move to group'),
            children: [
              for (final option in BudgetGroup.values)
                SimpleDialogOption(
                  onPressed: () => Navigator.of(dialog).pop(option),
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(budgetGroupLabel(option)),
                    subtitle: Text(budgetGroupNote(option)),
                    trailing: option == group
                        ? const Icon(Icons.check, color: AppColors.violet)
                        : null,
                  ),
                ),
            ],
          ),
        );
        if (picked != null && picked != group) {
          await _updateBudget(row, {
            'budget_group': picked.name,
            // Money set aside for an occasional cost builds up month to month.
            if (picked == BudgetGroup.occasional && _rolloverAvailable)
              'rollover_enabled': true,
          }, 'Moved to ${budgetGroupLabel(picked)}.');
        }
      case 'delete':
        await _deleteBudget(row);
    }
  }

  Future<void> _showEntries(
      String category, List<Map<String, dynamic>> entries) async {
    final sorted = [...entries]..sort((a, b) =>
        (b['transaction_date']?.toString() ?? '')
            .compareTo(a['transaction_date']?.toString() ?? ''));
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheet).height * 0.8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('$category · ${DateFormat('MMMM').format(_month)}',
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700)),
              ),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: sorted.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final row = sorted[i];
                    final date = DateTime.tryParse(
                        row['transaction_date']?.toString() ?? '');
                    final note = row['description']?.toString().trim() ?? '';
                    return ListTile(
                      dense: true,
                      title: Text(note.isEmpty ? category : note,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(date == null
                          ? ''
                          : DateFormat('d MMM yyyy').format(date)),
                      trailing: Text(
                          _money((row['amount_minor'] as num?)?.toInt() ?? 0),
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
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

  @override
  Widget build(BuildContext context) {
    final monthLabel = DateFormat('MMMM yyyy').format(_month);

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: _canEdit
          ? FloatingActionButton(
              onPressed: _loading ? null : () => _showBudgetDialog(),
              tooltip: 'Add budget',
              child: const Icon(Icons.add, size: 28),
            )
          : null,
      body: RefreshIndicator(
      onRefresh: _loadBudgetData,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1250),
          child: ListView(
            key: const PageStorageKey<String>('budget-page-list'),
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 96),
            children: [
              // The heading sits on its own line: beside the buttons it was
              // squeezed down to one word a line on a phone.
              const ScreenTitle(
                title: 'Budget',
                subtitle: 'What is free to spend, and how the month is going.',
              ),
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
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE1E6EF)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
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
                  ),
                  if (_canEdit)
                    PopupMenuButton<String>(
                      tooltip: 'More',
                      icon: const Icon(Icons.more_vert),
                      enabled: !_loading && !_copying,
                      onSelected: (value) {
                        if (value == 'copy') _copyLastMonth();
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: 'copy',
                          child: ListTile(
                            leading: const Icon(Icons.content_copy_outlined),
                            title: Text(_copying
                                ? 'Copying…'
                                : 'Copy last month\'s budgets'),
                            contentPadding: EdgeInsets.zero,
                          ),
                        ),
                      ],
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
                if (_currencyBudgets.isEmpty)
                  SoftCard(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 26),
                    child: Column(
                      children: [
                        Icon(Icons.savings_outlined,
                            size: 34, color: AppColors.inkSoft),
                        const SizedBox(height: 8),
                        const Text('No budgets for this month yet.',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 4),
                        Text(
                          'Add one with +, or from the suggestions under '
                          'Not budgeted.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              color: AppColors.inkSoft, fontSize: 12.5),
                        ),
                      ],
                    ),
                  )
                else ...[
                  _headlineCard(),
                  const SizedBox(height: 14),
                  _groupCard(BudgetGroup.fixed),
                  _groupCard(BudgetGroup.flexible),
                  _groupCard(BudgetGroup.occasional),
                ],
                const SizedBox(height: 14),
                if (_rebalance case final move?) _rebalanceCard(move),
                _unplannedNudge(),
                _notBudgetedCard(),
                Text(
                  'Spending counts expenses only. Transfers, card payments '
                  'and the principal part of EMIs move money between your '
                  'accounts, so they are not spending.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 11.5),
                ),
              ],
            ],
          ),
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
  int count = 1;
}

class _BudgetInput {
  const _BudgetInput({
    required this.category,
    required this.limitMinor,
    required this.planScope,
    this.rollover = false,
    this.group = BudgetGroup.flexible,
    this.targetMinor,
    this.targetDate,
  });

  final String category;
  final int limitMinor;
  final String planScope;
  final bool rollover;
  final BudgetGroup group;
  final int? targetMinor;
  final DateTime? targetDate;
}

/// Adding or changing a budget, as a sheet: the amount with suggestions
/// (usual, last month, 20% less), its group, carry-over, and for an
/// occasional cost the target and when it is due.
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
    required this.groupsAvailable,
    required this.initialGroup,
    required this.initialTargetMinor,
    required this.initialTargetDate,
    required this.usualMinor,
    required this.lastMonthMinor,
    required this.monthLabel,
    required this.freeToSpend,
    required this.existingLimitMinor,
    required this.existingGroup,
    required this.money,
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
  final bool groupsAvailable;
  final BudgetGroup initialGroup;
  final int? initialTargetMinor;
  final DateTime? initialTargetDate;
  final int usualMinor;
  final int lastMonthMinor;
  final String monthLabel;
  final int freeToSpend;
  final int? existingLimitMinor;
  final BudgetGroup? existingGroup;
  final String Function(int minor) money;

  @override
  State<_BudgetDialog> createState() => _BudgetDialogState();
}

class _BudgetDialogState extends State<_BudgetDialog> {
  late final TextEditingController _categoryController;
  late final TextEditingController _amountController;
  late final TextEditingController _targetController;
  String? _validationError;
  late String _planScope;
  late bool _rollover;
  late BudgetGroup _group;
  DateTime? _targetDate;

  @override
  void initState() {
    super.initState();
    _planScope = widget.initialPlanScope;
    _rollover = widget.initialRollover;
    _group = widget.initialGroup;
    _targetDate = widget.initialTargetDate;
    _categoryController = TextEditingController(text: widget.initialCategory);
    _amountController = TextEditingController(
      text: widget.initialAmountMinor == null
          ? ''
          : _plain(widget.initialAmountMinor!),
    );
    _targetController = TextEditingController(
      text: widget.initialTargetMinor == null
          ? ''
          : _plain(widget.initialTargetMinor!),
    );
  }

  static String _plain(int minor) => minor % 100 == 0
      ? (minor ~/ 100).toString()
      : (minor / 100).toStringAsFixed(2);

  @override
  void dispose() {
    _categoryController.dispose();
    _amountController.dispose();
    _targetController.dispose();
    super.dispose();
  }

  int? get _amountMinor {
    final value = double.tryParse(_amountController.text.trim().replaceAll(',', ''));
    if (value == null || !value.isFinite || value <= 0) return null;
    return (value * 100).round();
  }

  void _use(int minor) => setState(() {
        _amountController.text = _plain(minor);
        _validationError = null;
      });

  void _submit() {
    final category = _categoryController.text.trim();
    final minor = _amountMinor;
    int? target;
    if (category.isEmpty || category.length > 80) {
      setState(() =>
          _validationError = 'Enter a category name (up to 80 characters).');
      return;
    }
    if (minor == null || minor <= 0) {
      setState(
          () => _validationError = 'Enter a budget amount greater than zero.');
      return;
    }
    if (_group == BudgetGroup.occasional &&
        _targetController.text.trim().isNotEmpty) {
      final value =
          double.tryParse(_targetController.text.trim().replaceAll(',', ''));
      if (value == null || value <= 0) {
        setState(() => _validationError = 'The target must be an amount.');
        return;
      }
      target = (value * 100).round();
    }
    Navigator.pop(
      context,
      _BudgetInput(
        category: category,
        limitMinor: minor,
        planScope: _planScope,
        // What is set aside for an occasional cost builds up month to month.
        rollover: _group == BudgetGroup.occasional ? true : _rollover,
        group: _group,
        targetMinor: target,
        targetDate: _group == BudgetGroup.occasional ? _targetDate : null,
      ),
    );
  }

  Widget _chip(String label, int minor) {
    final selected = _amountMinor == minor;
    return ChoiceChip(
      label: Text('$label ${widget.money(minor)}'),
      selected: selected,
      showCheckmark: false,
      selectedColor: AppColors.violet,
      labelStyle: TextStyle(
        color: selected ? Colors.white : AppColors.ink,
        fontWeight: FontWeight.w600,
      ),
      onSelected: (_) => _use(minor),
    );
  }

  /// The category, as one tappable line that opens the usual picker.
  Widget _categoryPicker() {
    final name = _categoryController.text.trim();
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () async {
        final pick = await pickCategory(
          context,
          categories: widget.categories,
          kind: 'expense',
          selected: name,
          canCreate: true,
        );
        if (pick == null || !mounted) return;
        var chosen = pick.name;
        if (pick.isNew) {
          try {
            final created = await CategoryService().create(
              householdId: widget.householdId,
              name: pick.name,
              kind: 'expense',
              groupName: pick.group,
            );
            chosen = created.name;
          } catch (error) {
            if (mounted) {
              setState(() => _validationError = 'Could not add it: $error');
            }
            return;
          }
        }
        if (!mounted) return;
        setState(() {
          _categoryController.text = chosen;
          _validationError = null;
          if (widget.groupsAvailable) _group = guessBudgetGroup(chosen);
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          color: const Color(0xFFF8F7FD),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE9E6F7)),
        ),
        child: Row(
          children: [
            Icon(name.isEmpty ? Icons.sell_outlined : categoryIconForName(name),
                size: 20, color: AppColors.violet),
            const SizedBox(width: 10),
            Expanded(
              child: Text(name.isEmpty ? 'Choose a category' : name,
                  style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: name.isEmpty ? AppColors.inkSoft : AppColors.ink)),
            ),
            const Icon(Icons.chevron_right_rounded, color: AppColors.inkSoft),
          ],
        ),
      ),
    );
  }

  /// Fixed / Flexible / Occasional, each with a few words under it.
  Widget _groupTile(BudgetGroup group) {
    final on = _group == group;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => setState(() => _group = group),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: on ? const Color(0xFFF3EEFF) : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: on ? AppColors.violet : const Color(0xFFE9E6F7),
              width: on ? 1.5 : 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(budgetGroupLabel(group),
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: on ? AppColors.violet : AppColors.ink)),
            Text(
              switch (group) {
                BudgetGroup.fixed => 'bills, EMIs',
                BudgetGroup.flexible => 'day-to-day',
                BudgetGroup.occasional => 'yearly, festivals',
              },
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 11.5, color: AppColors.inkSoft),
            ),
          ],
        ),
      ),
    );
  }

  /// How "free to spend" changes once this is saved. Only flexible budgets
  /// count there.
  String? get _effect {
    final minor = _amountMinor;
    if (minor == null) return null;
    final before = widget.existingGroup == BudgetGroup.flexible
        ? widget.existingLimitMinor ?? 0
        : 0;
    final after = _group == BudgetGroup.flexible ? minor : 0;
    final change = after - before;
    if (change == 0) return null;
    return 'Free to spend this month becomes '
        '${widget.money(widget.freeToSpend + change)} '
        '(${change > 0 ? '+' : '−'}${widget.money(change.abs())}).';
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.existingLimitMinor != null;
    final name = _categoryController.text.trim();
    final cut = (widget.usualMinor * 0.8).round();
    final effect = _effect;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(editing ? 'Change budget' : 'Add a budget',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.inkSoft)),
              Text(
                editing
                    ? 'Budget for ${widget.initialCategory}'
                    : name.isEmpty
                        ? 'New budget'
                        : 'Budget for $name',
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
              Text('From ${widget.monthLabel}, every month',
                  style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft)),
              const SizedBox(height: 16),
              if (!editing && widget.initialCategory.isEmpty) ...[
                if (widget.categories.isNotEmpty)
                  _categoryPicker()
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
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _amountController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                style:
                    const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                decoration: const InputDecoration(
                  labelText: 'Amount a month',
                  prefixText: '₹ ',
                ),
                onChanged: (_) => setState(() => _validationError = null),
                onSubmitted: (_) => _submit(),
              ),
              if (widget.usualMinor > 0 || widget.lastMonthMinor > 0) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (widget.usualMinor > 0)
                      _chip('Usual', suggestedBudgetMinor(widget.usualMinor)),
                    if (widget.lastMonthMinor > 0)
                      _chip('Last month', widget.lastMonthMinor),
                    if (cut > 0) _chip('Cut 20%', suggestedBudgetMinor(cut)),
                  ],
                ),
                const SizedBox(height: 6),
                Text('"Usual" is your average over the last 3 months.',
                    style: TextStyle(fontSize: 11.5, color: AppColors.inkSoft)),
              ],
              if (widget.groupsAvailable) ...[
                const SizedBox(height: 16),
                Text('Group',
                    style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (final (i, group) in BudgetGroup.values.indexed) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(child: _groupTile(group)),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  switch (_group) {
                    BudgetGroup.fixed =>
                      'Bills and EMIs that are the same every month.',
                    BudgetGroup.flexible =>
                      'Day-to-day spending. Counts towards free to spend.',
                    BudgetGroup.occasional =>
                      'Set aside each month for a yearly or festival cost. What is saved builds up.',
                  },
                  style: TextStyle(fontSize: 11.5, color: AppColors.inkSoft),
                ),
              ],
              if (_group == BudgetGroup.occasional) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _targetController,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'Target (optional)',
                          prefixText: '₹ ',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final now = DateTime.now();
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: _targetDate ??
                              DateTime(now.year + 1, now.month, 1),
                          firstDate: DateTime(now.year, now.month, 1),
                          lastDate: DateTime(now.year + 10, 12, 31),
                        );
                        if (picked != null) setState(() => _targetDate = picked);
                      },
                      icon: const Icon(Icons.event_outlined, size: 18),
                      label: Text(_targetDate == null
                          ? 'Due date'
                          : DateFormat('MMM yyyy').format(_targetDate!)),
                    ),
                  ],
                ),
              ] else if (widget.rolloverAvailable) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8F7FD),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text("Carry what's left into next month",
                            style: TextStyle(
                                fontWeight: FontWeight.w600, fontSize: 13.5)),
                      ),
                      Switch(
                        value: _rollover,
                        onChanged: (value) =>
                            setState(() => _rollover = value),
                      ),
                    ],
                  ),
                ),
              ],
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
              if (effect != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFECFDF3),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(effect,
                      style: TextStyle(fontSize: 12.5, color: AppColors.ink)),
                ),
              ],
              if (_validationError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _validationError!,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.error, fontSize: 12.5),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 50,
                      child: TextButton(
                        onPressed: () => Navigator.pop(context),
                        style: TextButton.styleFrom(
                          backgroundColor: const Color(0xFFF3F1FB),
                          foregroundColor: AppColors.ink,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                        ),
                        child: const Text('Cancel'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: SizedBox(
                      height: 50,
                      child: FilledButton(
                        onPressed: _submit,
                        style: FilledButton.styleFrom(
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                        ),
                        child: Text(_amountMinor == null
                            ? 'Save budget'
                            : 'Save ${widget.money(_amountMinor!)} a month'),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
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
    final value = double.tryParse(_controller.text.trim().replaceAll(',', ''));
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

/// The headline's pace line: the dashed line is an even pace to the budget
/// by the month's end; the solid line is what has been spent so far.
class _PacePainter extends CustomPainter {
  _PacePainter({
    required this.series,
    required this.daysInMonth,
    required this.limit,
    this.picked,
  });

  final List<int> series;
  final int daysInMonth;
  final int limit;

  /// A day picked by touch (1-based), marked with a line and a dot.
  final int? picked;

  @override
  void paint(Canvas canvas, Size size) {
    final top = [limit, ...series].reduce((a, b) => a > b ? a : b);
    if (top <= 0) return;
    double x(int dayIndex) => size.width * dayIndex / daysInMonth;
    double y(int value) => size.height - 4 - (size.height - 8) * value / top;

    final dash = Paint()
      ..color = Colors.white.withValues(alpha: 0.55)
      ..strokeWidth = 2;
    final start = Offset(0, y(0));
    final end = Offset(size.width, y(limit));
    const segments = 36;
    for (var i = 0; i < segments; i += 2) {
      canvas.drawLine(Offset.lerp(start, end, i / segments)!,
          Offset.lerp(start, end, (i + 1) / segments)!, dash);
    }

    if (series.isEmpty) return;
    final line = Paint()
      ..color = Colors.white
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    final path = Path()..moveTo(0, y(0));
    for (var i = 0; i < series.length; i++) {
      path.lineTo(x(i + 1), y(series[i]));
    }
    canvas.drawPath(path, line);
    canvas.drawCircle(Offset(x(series.length), y(series.last)), 5,
        Paint()..color = const Color(0xFFFDE68A));

    final day = picked;
    if (day != null && day >= 1 && day <= series.length) {
      final px = x(day);
      canvas.drawLine(
          Offset(px, 0),
          Offset(px, size.height),
          Paint()
            ..color = Colors.white.withValues(alpha: 0.6)
            ..strokeWidth = 1.5);
      canvas.drawCircle(Offset(px, y(limit * day ~/ daysInMonth)), 4,
          Paint()..color = Colors.white.withValues(alpha: 0.8));
      canvas.drawCircle(
          Offset(px, y(series[day - 1])), 6, Paint()..color = Colors.white);
      canvas.drawCircle(Offset(px, y(series[day - 1])), 3.5,
          Paint()..color = AppColors.violet);
    }
  }

  @override
  bool shouldRepaint(_PacePainter old) =>
      old.series != series ||
      old.limit != limit ||
      old.daysInMonth != daysInMonth ||
      old.picked != picked;
}
