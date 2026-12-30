import 'package:intl/intl.dart';
import '../services/perf_log.dart';
import '../models/money_format.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/transaction_queries.dart';
import '../widgets/skeleton.dart';

/// When work could become optional: the result first, then what it is
/// based on. Spending, invested money and monthly investing are filled from
/// the household's own data until changed; changes are saved to the plan.
/// All currency values are integer minor units. Nothing here changes
/// balances, goals or transactions.
class FirePlanningScreen extends StatefulWidget {
  const FirePlanningScreen({
    super.key,
    required this.householdId,
    required this.householdName,
    required this.accounts,
    required this.initialCurrency,
    required this.role,
    required this.workspaceType,
  });

  final String householdId;
  final String householdName;
  final List<Map<String, dynamic>> accounts;
  final String initialCurrency;
  final String role;
  final String workspaceType;

  @override
  State<FirePlanningScreen> createState() => _FirePlanningScreenState();
}

class _FirePlanningScreenState extends State<FirePlanningScreen> {
  static const _primaryColor = AppColors.violet;
  static const _mutedColor = Color(0xFF68758A);

  final SupabaseClient _client = Supabase.instance.client;
  final _monthlyExpensesController = TextEditingController();
  final _currentCorpusController = TextEditingController();
  final _monthlyInvestmentController = TextEditingController();
  final _annualReturnController = TextEditingController();
  final _inflationController = TextEditingController();
  final _withdrawalRateController = TextEditingController();
  final _annualInvestmentStepUpController = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _currency;
  late String _planScope;
  List<Map<String, dynamic>> _plans = [];
  Map<String, dynamic>? _currentPlan;

  /// Figures from the household's own data, used until a value is saved.
  int? _dataSpending;
  int _dataInvested = 0;
  int _dataInvesting = 0;

  /// Which of the three money rows show the data figure.
  final Set<String> _auto = {};

  int? _age;
  bool _showHow = false;

  bool get _canWrite =>
      widget.role == 'owner' ||
      widget.role == 'admin' ||
      widget.role == 'member';

  String get _selectedCurrency => _currency ?? widget.initialCurrency;

  @override
  void initState() {
    super.initState();
    _currency = widget.initialCurrency;
    _planScope = widget.workspaceType == 'personal' ? 'personal' : 'family';
    _applyPlan(null);
    _loadPlans();
    _loadData();
    _loadAge();
  }

  String get _ageKey => 'fire_age_${widget.householdId}';

  Future<void> _loadAge() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final age = prefs.getInt(_ageKey);
      if (mounted && age != null) setState(() => _age = age);
    } catch (failure) {
      noteProblem('fire planning: loadAge', failure);
    }
  }

  Future<void> _saveAge(int? age) async {
    setState(() => _age = age);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (age == null) {
        await prefs.remove(_ageKey);
      } else {
        await prefs.setInt(_ageKey, age);
      }
    } catch (failure) {
      noteProblem('fire planning: saveAge', failure);
    }
  }

  /// Spending a month (last six full months), invested now (investment
  /// accounts) and investing a month (active SIPs into them).
  Future<void> _loadData() async {
    final currency = _selectedCurrency;
    final investments = {
      for (final a in widget.accounts)
        if (a['account_type'] == 'investment' &&
            (a['currency_code'] ?? currency) == currency)
          a['id'].toString(): (a['current_balance_minor'] as num?)?.toInt() ?? 0,
    };
    _dataInvested = investments.values.fold(0, (t, v) => t + v);
    try {
      final sips = await _client
          .from('recurring_transactions')
          .select('amount_minor, frequency, interval_count, transfer_account_id')
          .eq('household_id', widget.householdId)
          .eq('is_active', true)
          .eq('transaction_type', 'transfer');
      var monthly = 0;
      for (final r in sips) {
        if (!investments.containsKey(r['transfer_account_id']?.toString())) {
          continue;
        }
        final amount = (r['amount_minor'] as num?)?.toInt() ?? 0;
        final every = ((r['interval_count'] as num?)?.toInt() ?? 1)
            .clamp(1, 100);
        monthly += switch (r['frequency']) {
          'weekly' => (amount * 52 / 12 / every).round(),
          'yearly' => (amount / 12 / every).round(),
          _ => (amount / every).round(),
        };
      }
      _dataInvesting = monthly;
    } catch (failure) {
      noteProblem('fire planning: loadData', failure);
      // Leave it at zero.
    }
    try {
      final now = DateTime.now();
      String day(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
      final client = _client;
      final start = day(DateTime(now.year, now.month - 6, 1));
      final end = day(DateTime(now.year, now.month, 1));
      final (rows, reversed) = await (
        fetchAllPages((first, last) async => List<Map<String, dynamic>>.from(
            await client
                .from('transactions')
                .select('id, amount_minor, reversal_of_id, transaction_date')
                .eq('household_id', widget.householdId)
                .eq('transaction_type', 'expense')
                .eq('currency_code', currency)
                .gte('transaction_date', start)
                .lt('transaction_date', end)
                .order('id')
                .range(first, last))),
        fetchReversedIds(client, widget.householdId),
      ).wait;
      var total = 0;
      final months = <int>{};
      for (final r in rows) {
        if (r['reversal_of_id'] != null) continue;
        if (reversed.contains(r['id']?.toString())) continue;
        total += (r['amount_minor'] as num?)?.toInt() ?? 0;
        final d = DateTime.tryParse(r['transaction_date'].toString());
        if (d != null) months.add(d.year * 12 + d.month);
      }
      _dataSpending = months.isEmpty ? null : total ~/ months.length;
    } catch (failure) {
      noteProblem('fire planning: loadData', failure);
      _dataSpending = null;
    }
    if (!mounted) return;
    setState(() => _fillFromData());
  }

  /// Puts the data figures into the rows the plan leaves empty.
  void _fillFromData() {
    void fill(String key, TextEditingController c, int? value) {
      final saved = _minorValue(c);
      if ((saved == 0 || _auto.contains(key)) && value != null && value > 0) {
        c.text = _minorToInput(value);
        _auto.add(key);
      }
    }

    fill('spending', _monthlyExpensesController, _dataSpending);
    fill('invested', _currentCorpusController, _dataInvested);
    fill('investing', _monthlyInvestmentController, _dataInvesting);
  }

  @override
  void didUpdateWidget(covariant FirePlanningScreen oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.initialCurrency != widget.initialCurrency) {
      final plan = _planForCurrency(_plans, widget.initialCurrency, _planScope);
      _currency = widget.initialCurrency;
      _currentPlan = plan;
      _applyPlan(plan);
    }
    if (oldWidget.workspaceType != widget.workspaceType ||
        oldWidget.householdId != widget.householdId) {
      _planScope = widget.workspaceType == 'personal' ? 'personal' : 'family';
      _loadPlans();
    }
  }

  @override
  void dispose() {
    _monthlyExpensesController.dispose();
    _currentCorpusController.dispose();
    _monthlyInvestmentController.dispose();
    _annualReturnController.dispose();
    _inflationController.dispose();
    _withdrawalRateController.dispose();
    _annualInvestmentStepUpController.dispose();
    super.dispose();
  }

  void _applyPlan(Map<String, dynamic>? plan) {
    _auto.clear();
    _monthlyExpensesController.text = _minorToInput(
      (plan?['monthly_expenses_minor'] as num?)?.toInt() ?? 0,
    );
    _currentCorpusController.text = _minorToInput(
      (plan?['current_corpus_minor'] as num?)?.toInt() ?? 0,
    );
    _monthlyInvestmentController.text = _minorToInput(
      (plan?['monthly_investment_minor'] as num?)?.toInt() ?? 0,
    );
    _annualReturnController.text =
        (plan?['expected_return_percent'] as num?)?.toString() ?? '8';
    _inflationController.text =
        (plan?['inflation_percent'] as num?)?.toString() ?? '6';
    _withdrawalRateController.text =
        (plan?['withdrawal_rate_percent'] as num?)?.toString() ?? '4';
    _annualInvestmentStepUpController.text =
        (plan?['annual_investment_step_up_percent'] as num?)?.toString() ?? '0';
    _fillFromData();
  }

  String _minorToInput(int minor) => (minor / 100).toStringAsFixed(2);

  int _minorValue(TextEditingController controller) {
    final value = double.tryParse(controller.text.trim().replaceAll(',', ''));
    if (value == null || !value.isFinite || value <= 0) return 0;
    return (value * 100).round();
  }

  double _percentValue(TextEditingController controller) {
    final value = double.tryParse(controller.text.trim());
    if (value == null || !value.isFinite) return 0;
    return value;
  }

  String _moneyFromMinor(num minor, {String? currency}) {
    final code = currency ?? _selectedCurrency;
    try {
      return moneyFormat(code, decimalDigits: 0).format(minor / 100);
    } catch (_) {
      return '$code ${(minor / 100).toStringAsFixed(2)}';
    }
  }

  Future<void> _loadPlans({bool showLoading = true}) async {
    if (!mounted) return;
    if (showLoading) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final rows = await _client
          .from('fire_plans')
          .select(
            'id, household_id, currency_code, monthly_expenses_minor, '
            'current_corpus_minor, monthly_investment_minor, '
            'expected_return_percent, inflation_percent, '
            'withdrawal_rate_percent, annual_investment_step_up_percent, '
            'created_by, created_at, updated_at, plan_scope, owner_user_id',
          )
          .eq('household_id', widget.householdId)
          .order('currency_code')
          .limit(100);

      final loaded = List<Map<String, dynamic>>.from(rows);
      final selectedPlan =
          _planForCurrency(loaded, _selectedCurrency, _planScope);
      if (!mounted) return;
      setState(() {
        _plans = loaded;
        _currentPlan = selectedPlan;
        _applyPlan(selectedPlan);
        _loading = false;
        _error = null;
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

  Map<String, dynamic>? _planForCurrency(
    List<Map<String, dynamic>> plans,
    String currency,
    String scope,
  ) {
    for (final plan in plans) {
      if (plan['currency_code']?.toString() == currency &&
          (plan['plan_scope']?.toString() ?? 'family') == scope) {
        return plan;
      }
    }
    return null;
  }

  void _selectPlanScope(String? value) {
    if (value == null || value == _planScope) return;
    final plan = _planForCurrency(_plans, _selectedCurrency, value);
    setState(() {
      _planScope = value;
      _currentPlan = plan;
      _applyPlan(plan);
    });
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _savePlan() async {
    if (!_canWrite) {
      _show('Viewers can view FIRE plans but cannot edit them.');
      return;
    }
    final monthlyExpenses = _minorValue(_monthlyExpensesController);
    final currentCorpus = _minorValue(_currentCorpusController);
    final monthlyInvestment = _minorValue(_monthlyInvestmentController);
    final annualReturn = _percentValue(_annualReturnController);
    final inflation = _percentValue(_inflationController);
    final withdrawalRate = _percentValue(_withdrawalRateController);
    final annualInvestmentStepUp =
        _percentValue(_annualInvestmentStepUpController);

    if (monthlyExpenses <= 0) {
      _show('Enter monthly household expenses greater than zero.');
      return;
    }
    if (annualReturn < 0 || annualReturn > 50) {
      _show('Expected annual return must be between 0% and 50%.');
      return;
    }
    if (inflation < 0 || inflation > 30) {
      _show('Inflation must be between 0% and 30%.');
      return;
    }
    if (withdrawalRate < 0.1 || withdrawalRate > 20) {
      _show('Withdrawal rate must be between 0.1% and 20%.');
      return;
    }
    if (annualInvestmentStepUp < 0 || annualInvestmentStepUp > 50) {
      _show('Annual investment step-up must be between 0% and 50%.');
      return;
    }

    setState(() => _saving = true);

    // Rows still showing the household's own figures are saved as empty,
    // so they keep following the data.
    final payload = <String, dynamic>{
      'monthly_expenses_minor':
          _auto.contains('spending') ? 0 : monthlyExpenses,
      'current_corpus_minor': _auto.contains('invested') ? 0 : currentCorpus,
      'monthly_investment_minor':
          _auto.contains('investing') ? 0 : monthlyInvestment,
      'expected_return_percent': annualReturn,
      'inflation_percent': inflation,
      'withdrawal_rate_percent': withdrawalRate,
      'annual_investment_step_up_percent': annualInvestmentStepUp,
    };

    try {
      if (_currentPlan == null) {
        await _client.from('fire_plans').insert({
          ...payload,
          'household_id': widget.householdId,
          'currency_code': _selectedCurrency,
          'created_by': _client.auth.currentUser!.id,
          'plan_scope': _planScope,
          'owner_user_id':
              _planScope == 'personal' ? _client.auth.currentUser!.id : null,
        });
      } else {
        await _client
            .from('fire_plans')
            .update({
              ...payload,
              'updated_at': DateTime.now().toUtc().toIso8601String(),
            })
            .eq('id', _currentPlan!['id'])
            .eq('household_id', widget.householdId);
      }

      _show('Saved.');
      await _loadPlans(showLoading: false);
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not save the FIRE plan: $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  _FireProjection? get _projection => _project();

  _FireProjection? _project({double extraMonthly = 0}) {
    final monthlyExpenses = _minorValue(_monthlyExpensesController).toDouble();
    final currentCorpus = _minorValue(_currentCorpusController).toDouble();
    final monthlyInvestment =
        _minorValue(_monthlyInvestmentController).toDouble() + extraMonthly;
    final annualReturn = _percentValue(_annualReturnController);
    final inflation = _percentValue(_inflationController);
    final withdrawalRate = _percentValue(_withdrawalRateController);
    final annualInvestmentStepUp =
        _percentValue(_annualInvestmentStepUpController);

    if (monthlyExpenses <= 0 ||
        withdrawalRate <= 0 ||
        annualReturn < 0 ||
        inflation < 0 ||
        annualInvestmentStepUp < 0 ||
        annualInvestmentStepUp > 50) {
      return null;
    }

    final targetToday = monthlyExpenses * 12 / (withdrawalRate / 100);
    final progress = (currentCorpus / targetToday).clamp(0.0, 1.0).toDouble();
    if (currentCorpus >= targetToday) {
      return _FireProjection(
        targetTodayMinor: targetToday,
        currentCorpusMinor: currentCorpus,
        progress: progress,
        monthsToFire: 0,
        targetAtFireMinor: targetToday,
      );
    }

    final monthlyReturn =
        math.pow(1 + annualReturn / 100, 1 / 12).toDouble() - 1;
    final monthlyInflation =
        math.pow(1 + inflation / 100, 1 / 12).toDouble() - 1;
    var projectedCorpus = currentCorpus;
    var projectedMonthlyInvestment = monthlyInvestment;
    int? monthsToFire;
    double? targetAtFire;

    // Bound projections to 100 years so invalid or unrealistic assumptions
    // cannot create an unbounded calculation.
    for (var month = 1; month <= 1200; month++) {
      if (month > 1 && (month - 1) % 12 == 0) {
        projectedMonthlyInvestment *= 1 + annualInvestmentStepUp / 100;
      }
      projectedCorpus =
          projectedCorpus * (1 + monthlyReturn) + projectedMonthlyInvestment;
      final futureTarget =
          targetToday * math.pow(1 + monthlyInflation, month).toDouble();
      if (projectedCorpus >= futureTarget) {
        monthsToFire = month;
        targetAtFire = futureTarget;
        break;
      }
    }

    return _FireProjection(
      targetTodayMinor: targetToday,
      currentCorpusMinor: currentCorpus,
      progress: progress,
      monthsToFire: monthsToFire,
      targetAtFireMinor: targetAtFire,
    );
  }

  /// "14 years", "14 years, 3 months".
  String _timeToFire(int? months) {
    if (months == null) return 'Not within 100 years';
    if (months == 0) return 'Now';
    final years = months ~/ 12;
    final rest = months % 12;
    if (years == 0) return '$rest ${rest == 1 ? 'month' : 'months'}';
    final y = '$years ${years == 1 ? 'year' : 'years'}';
    return rest == 0 ? y : '$y, $rest ${rest == 1 ? 'month' : 'months'}';
  }

  DateTime _monthsFromNow(int months) {
    final now = DateTime.now();
    return DateTime(now.year, now.month + months);
  }

  /// ₹3.4 Cr, ₹45.2 L, ₹95,000.
  String _short(num minor) {
    final rupees = minor.abs() / 100;
    final code = _selectedCurrency.toUpperCase();
    final symbol = currencySymbol(code);
    if (code == 'INR') {
      if (rupees >= 1e7) {
        final v = rupees / 1e7;
        return '$symbol${v.toStringAsFixed(v >= 10 ? 1 : 2).replaceAll(RegExp(r'\.?0+$'), '')} Cr';
      }
      if (rupees >= 1e5) {
        final v = rupees / 1e5;
        return '$symbol${v.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')} L';
      }
    }
    return _moneyFromMinor(minor);
  }

  /// Year-end invested money and what is needed, from now to a little past
  /// the free year (or 30 years when it is not reached).
  (List<double>, List<double>) _path() {
    final expenses = _minorValue(_monthlyExpensesController).toDouble();
    var corpus = _minorValue(_currentCorpusController).toDouble();
    var investing = _minorValue(_monthlyInvestmentController).toDouble();
    final returns = _percentValue(_annualReturnController);
    final inflation = _percentValue(_inflationController);
    final withdraw = _percentValue(_withdrawalRateController);
    final stepUp = _percentValue(_annualInvestmentStepUpController);
    if (expenses <= 0 || withdraw <= 0) return (const [], const []);
    final months = _projection?.monthsToFire;
    final years = months == null ? 30 : (months / 12).ceil() + 2;
    final monthlyReturn = math.pow(1 + returns / 100, 1 / 12).toDouble() - 1;
    var need = expenses * 12 / (withdraw / 100);
    final have = <double>[corpus];
    final needed = <double>[need];
    for (var y = 1; y <= years.clamp(3, 60); y++) {
      for (var m = 0; m < 12; m++) {
        corpus = corpus * (1 + monthlyReturn) + investing;
      }
      investing *= 1 + stepUp / 100;
      need *= 1 + inflation / 100;
      have.add(corpus);
      needed.add(need);
    }
    return (have, needed);
  }

  /// A row of "What it is based on".
  Widget _basisRow({
    required String label,
    required String hint,
    required String value,
    VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: _canWrite ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 14)),
                  if (hint.isNotEmpty)
                    Text(hint,
                        style: const TextStyle(
                            color: _mutedColor, fontSize: 12)),
                ],
              ),
            ),
            Text(value,
                style:
                    const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
            if (_canWrite && onTap != null)
              const Padding(
                padding: EdgeInsets.only(left: 4),
                child: Icon(Icons.chevron_right_rounded,
                    color: _mutedColor, size: 20),
              ),
          ],
        ),
      ),
    );
  }

  /// Change one value in a small sheet. Money rows can go back to the
  /// household's own figure.
  Future<void> _edit({
    required String title,
    required String note,
    required TextEditingController controller,
    bool percent = false,
    String? autoKey,
    int? dataValue,
  }) async {
    final field = TextEditingController(
        text: percent
            ? controller.text
            : (_minorValue(controller) == 0
                ? ''
                : (_minorValue(controller) / 100)
                    .toStringAsFixed(_minorValue(controller) % 100 == 0 ? 0 : 2)));
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 0, 20, MediaQuery.viewInsetsOf(sheetContext).bottom + 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title,
                style: const TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 18)),
            const SizedBox(height: 4),
            Text(note, style: const TextStyle(color: _mutedColor, fontSize: 13)),
            const SizedBox(height: 14),
            TextField(
              controller: field,
              autofocus: true,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,3}')),
              ],
              style:
                  const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              decoration: InputDecoration(
                prefixText: percent ? null : currencySymbol(_selectedCurrency),
                suffixText: percent ? '%' : null,
              ),
            ),
            if (autoKey != null && dataValue != null && dataValue > 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextButton.icon(
                  onPressed: () => Navigator.of(sheetContext).pop('auto'),
                  icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                  label: Text('Use my figure: ${_moneyFromMinor(dataValue)}'),
                ),
              ),
            const SizedBox(height: 12),
            SizedBox(
              height: 50,
              child: FilledButton(
                style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16))),
                onPressed: () =>
                    Navigator.of(sheetContext).pop(field.text.trim()),
                child: const Text('Save'),
              ),
            ),
          ],
        ),
      ),
    );
    field.dispose();
    if (result == null || !mounted) return;
    setState(() {
      if (result == 'auto' && autoKey != null) {
        controller.text = _minorToInput(dataValue ?? 0);
        _auto.add(autoKey);
      } else {
        controller.text = result.isEmpty ? '0' : result;
        if (autoKey != null) _auto.remove(autoKey);
      }
    });
    await _savePlan();
  }

  Future<void> _editAge() async {
    final field = TextEditingController(text: _age?.toString() ?? '');
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 0, 20, MediaQuery.viewInsetsOf(sheetContext).bottom + 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Your age',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
            const Text('Only to show how old you would be. Kept on this phone.',
                style: TextStyle(color: _mutedColor, fontSize: 13)),
            const SizedBox(height: 14),
            TextField(
              controller: field,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style:
                  const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              decoration: const InputDecoration(suffixText: 'years'),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (_age != null)
                  TextButton(
                    onPressed: () => Navigator.of(sheetContext).pop(''),
                    child: const Text('Remove'),
                  ),
                const Spacer(),
                FilledButton(
                  onPressed: () =>
                      Navigator.of(sheetContext).pop(field.text.trim()),
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    field.dispose();
    if (result == null) return;
    final age = int.tryParse(result);
    await _saveAge(age == null || age < 10 || age > 100 ? null : age);
  }

  Widget _resultCard(_FireProjection? projection) {
    if (projection == null) {
      return SoftCard(
        padding: const EdgeInsets.all(20),
        child: Text(
          _canWrite
              ? 'Set your spending a month below to see when work could '
                  'become optional.'
              : 'No FIRE plan yet.',
          style: const TextStyle(color: _mutedColor, fontSize: 13.5),
        ),
      );
    }
    final months = projection.monthsToFire;
    final when = months == null || months == 0 ? null : _monthsFromNow(months);
    final age = _age;
    final sub = months == 0
        ? 'What you have invested already covers it.'
        : when == null
            ? 'Not with these figures. Try investing more or spending less.'
            : 'Around ${DateFormat('MMM yyyy').format(when)}'
                '${age == null ? '' : ', at age ${age + (months! / 12).round()}'}';
    Widget box(String label, String value) => Expanded(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.8),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: const TextStyle(color: _mutedColor, fontSize: 12)),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(value,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 17,
                        fontFeatures: [FontFeature.tabularFigures()],
                      )),
                ),
              ],
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.outline.withValues(alpha: 0.9)),
        boxShadow: appCardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Financially free in',
              style: TextStyle(color: _mutedColor, fontSize: 13)),
          Text(_timeToFire(months),
              style: const TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w800,
                color: Color(0xFFC2410C),
                fontFeatures: [FontFeature.tabularFigures()],
              )),
          Text(sub, style: const TextStyle(fontSize: 13.5)),
          const SizedBox(height: 12),
          Row(
            children: [
              box('Needed in today’s money',
                  _short(projection.targetTodayMinor)),
              const SizedBox(width: 8),
              box(
                  'Needed then',
                  projection.targetAtFireMinor == null
                      ? '—'
                      : _short(projection.targetAtFireMinor!)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pathCard() {
    final (have, needed) = _path();
    if (have.length < 2) return const SizedBox.shrink();
    final first = DateTime.now().year;
    final last = first + have.length - 1;
    final mid = first + (have.length - 1) ~/ 2;
    const small = TextStyle(color: _mutedColor, fontSize: 12);
    Widget key(Color color, String label, {bool dashed = false}) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
                width: 14,
                height: 3,
                color: dashed ? color.withValues(alpha: 0.6) : color),
            const SizedBox(width: 5),
            Text(label, style: small),
          ],
        );
    return SoftCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('Your path',
                    style:
                        TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              ),
              key(_primaryColor, 'Invested'),
              const SizedBox(width: 10),
              key(const Color(0xFFC2410C), 'Needed', dashed: true),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 150,
            width: double.infinity,
            child: CustomPaint(
              painter: _PathPainter(have: have, needed: needed),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('$first', style: small),
              Text('$mid', style: small),
              Text('$last', style: small),
            ],
          ),
        ],
      ),
    );
  }

  Widget _basisCard() {
    String hint(String key, String data) =>
        _auto.contains(key) ? data : 'you set it';
    final stepUp = _percentValue(_annualInvestmentStepUpController);
    String pct(TextEditingController c) {
      final v = _percentValue(c);
      return '${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 1)}%';
    }

    const divider = Divider(height: 1, thickness: 1, color: Color(0xFFF0EFFA));
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 8, bottom: 2),
            child: Text('What it is based on',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          ),
          _basisRow(
            label: 'Spending a month',
            hint: hint('spending', 'from your last 6 months'),
            value: _moneyFromMinor(_minorValue(_monthlyExpensesController)),
            onTap: () => _edit(
              title: 'Spending a month',
              note: 'What the household spends in a month, in today’s money.',
              controller: _monthlyExpensesController,
              autoKey: 'spending',
              dataValue: _dataSpending,
            ),
          ),
          divider,
          _basisRow(
            label: 'Invested now',
            hint: hint('invested', 'from Investments'),
            value: _moneyFromMinor(_minorValue(_currentCorpusController)),
            onTap: () => _edit(
              title: 'Invested now',
              note: 'Money invested for the long run. Leave out your home '
                  'and emergency cash.',
              controller: _currentCorpusController,
              autoKey: 'invested',
              dataValue: _dataInvested,
            ),
          ),
          divider,
          _basisRow(
            label: 'Investing a month',
            hint: [
              hint('investing', 'your SIPs'),
              if (stepUp > 0) '+${pct(_annualInvestmentStepUpController)} a year',
            ].join(' · '),
            value: _moneyFromMinor(_minorValue(_monthlyInvestmentController)),
            onTap: () => _edit(
              title: 'Investing a month',
              note: 'What you put in every month.',
              controller: _monthlyInvestmentController,
              autoKey: 'investing',
              dataValue: _dataInvesting,
            ),
          ),
          divider,
          _basisRow(
            label: 'Raise it each year',
            hint: 'step-up',
            value: pct(_annualInvestmentStepUpController),
            onTap: () => _edit(
              title: 'Raise investing each year',
              note: 'How much more you invest each year, e.g. 10%.',
              controller: _annualInvestmentStepUpController,
              percent: true,
            ),
          ),
          divider,
          _basisRow(
            label: 'Return a year',
            hint: '',
            value: pct(_annualReturnController),
            onTap: () => _edit(
              title: 'Return a year',
              note: 'Before taxes and fees. 10–12% is common for equity '
                  'funds over long periods; it is not guaranteed.',
              controller: _annualReturnController,
              percent: true,
            ),
          ),
          divider,
          _basisRow(
            label: 'Inflation',
            hint: '',
            value: pct(_inflationController),
            onTap: () => _edit(
              title: 'Inflation',
              note: 'How fast prices rise each year.',
              controller: _inflationController,
              percent: true,
            ),
          ),
          divider,
          _basisRow(
            label: 'Withdraw a year',
            hint: '',
            value: pct(_withdrawalRateController),
            onTap: () => _edit(
              title: 'Withdraw a year',
              note: 'The share of your investments you would live on each '
                  'year. Lower is safer: 3–4% is usual.',
              controller: _withdrawalRateController,
              percent: true,
            ),
          ),
          divider,
          _basisRow(
            label: 'Your age',
            hint: 'optional · on this phone',
            value: _age == null ? 'Add' : '$_age',
            onTap: _editAge,
          ),
        ],
      ),
    );
  }

  /// "Investing ₹5,000 more a month brings it to 12 years (2038)."
  Widget _whatIf(_FireProjection? projection) {
    final months = projection?.monthsToFire;
    if (projection == null || months == null || months <= 12) {
      return const SizedBox.shrink();
    }
    const extra = 500000.0; // ₹5,000
    final better = _project(extraMonthly: extra)?.monthsToFire;
    if (better == null || better >= months) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F3FF),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text.rich(
        TextSpan(
          style: const TextStyle(fontSize: 13.5),
          children: [
            TextSpan(
                text: 'Investing ${_moneyFromMinor(extra)} more a month '
                    'brings it to '),
            TextSpan(
                text: _timeToFire(better),
                style: const TextStyle(fontWeight: FontWeight.w800)),
            TextSpan(text: ' (${_monthsFromNow(better).year}).'),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const SkeletonPage(SkeletonLayout.report);
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: Colors.red, size: 32),
              const SizedBox(height: 10),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _loadPlans,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    final projection = _projection;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: RefreshIndicator(
          onRefresh: () async {
            await _loadPlans(showLoading: false);
            await _loadData();
          },
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
            children: [
              const ScreenTitle(
                title: 'FIRE plan',
                subtitle: 'When could work become optional?',
              ),
              if (widget.workspaceType == 'family') ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    for (final (key, label) in const [
                      ('family', 'Family'),
                      ('personal', 'Personal'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(label),
                          selected: _planScope == key,
                          showCheckmark: false,
                          selectedColor: _primaryColor,
                          labelStyle: TextStyle(
                            color: _planScope == key
                                ? Colors.white
                                : AppColors.ink,
                            fontWeight: FontWeight.w600,
                          ),
                          onSelected: (_) => _selectPlanScope(key),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              _resultCard(projection),
              const SizedBox(height: 14),
              _pathCard(),
              const SizedBox(height: 14),
              _basisCard(),
              const SizedBox(height: 14),
              _whatIf(projection),
              if (_saving)
                const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() => _showHow = !_showHow),
                  child: Text(_showHow
                      ? 'Hide how this is worked out'
                      : 'How this is worked out'),
                ),
              ),
              if (_showHow)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    'Needed = a year of spending ÷ the withdraw rate, rising '
                    'with inflation. Your investments grow at the return '
                    'each year, with what you invest every month, raised by '
                    'the step-up once a year. Free is the first month they '
                    'reach what is needed then. A planning estimate only, '
                    'not advice or a guarantee: it leaves out taxes, fees, '
                    'ups and downs in the market and changes in spending.'
                    '${_canWrite ? '' : ' You can view this plan but not change it.'}',
                    style: const TextStyle(
                        color: _mutedColor, fontSize: 12, height: 1.4),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Invested money (filled line) against what is needed (dashed), by year.
class _PathPainter extends CustomPainter {
  _PathPainter({required this.have, required this.needed});

  final List<double> have;
  final List<double> needed;

  @override
  void paint(Canvas canvas, Size size) {
    if (have.length < 2) return;
    var top = 0.0;
    for (final v in [...have, ...needed]) {
      if (v > top) top = v;
    }
    if (top <= 0) return;
    final n = have.length - 1;
    Offset at(int i, double v) => Offset(
        size.width * i / n, size.height - (v / top) * (size.height - 6) - 2);

    final line = Path()..moveTo(at(0, have[0]).dx, at(0, have[0]).dy);
    for (var i = 1; i <= n; i++) {
      final p = at(i, have[i]);
      line.lineTo(p.dx, p.dy);
    }
    final fill = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              AppColors.violet.withValues(alpha: 0.22),
              AppColors.violet.withValues(alpha: 0.02),
            ],
          ).createShader(Offset.zero & size));
    canvas.drawPath(
        line,
        Paint()
          ..color = AppColors.violet
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..strokeJoin = StrokeJoin.round);

    final dash = Paint()
      ..color = const Color(0xFFC2410C)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    for (var i = 0; i < n; i++) {
      final a = at(i, needed[i]);
      final b = at(i + 1, needed[i + 1]);
      // Two short dashes per year.
      for (final (s, e) in const [(0.0, 0.35), (0.5, 0.85)]) {
        canvas.drawLine(Offset.lerp(a, b, s)!, Offset.lerp(a, b, e)!, dash);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PathPainter old) =>
      old.have != have || old.needed != needed;
}

class _FireProjection {
  const _FireProjection({
    required this.targetTodayMinor,
    required this.currentCorpusMinor,
    required this.progress,
    required this.monthsToFire,
    required this.targetAtFireMinor,
  });

  final double targetTodayMinor;
  final double currentCorpusMinor;
  final double progress;
  final int? monthsToFire;
  final double? targetAtFireMinor;
}
