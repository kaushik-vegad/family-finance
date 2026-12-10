import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Household FIRE calculator and saved planning assumptions.
/// All currency values are stored in integer minor units. This screen does not
/// read or modify account balances, savings goals, or transactions.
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
  static const _primaryColor = Color(0xFF246BFD);
  static const _successColor = Color(0xFF159C67);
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

  bool get _canWrite =>
      widget.role == 'owner' ||
      widget.role == 'admin' ||
      widget.role == 'member';

  String get _selectedCurrency => _currency ?? widget.initialCurrency;

  List<String> get _availableCurrencies {
    final values = <String>{
      ...widget.accounts
          .map((row) => row['currency_code']?.toString() ?? '')
          .where((value) => value.isNotEmpty),
      ..._plans
          .map((row) => row['currency_code']?.toString() ?? '')
          .where((value) => value.isNotEmpty),
      widget.initialCurrency,
      _selectedCurrency,
    };
    final result = values.toList()..sort();
    return result;
  }

  @override
  void initState() {
    super.initState();
    _currency = widget.initialCurrency;
    _planScope = widget.workspaceType == 'personal' ? 'personal' : 'family';
    _applyPlan(null);
    _loadPlans();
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
      return NumberFormat.currency(name: code, decimalDigits: 2)
          .format(minor / 100);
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

  void _selectCurrency(String? value) {
    if (value == null || value == _selectedCurrency) return;
    final plan = _planForCurrency(_plans, value, _planScope);
    setState(() {
      _currency = value;
      _currentPlan = plan;
      _applyPlan(plan);
    });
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

    final payload = <String, dynamic>{
      'monthly_expenses_minor': monthlyExpenses,
      'current_corpus_minor': currentCorpus,
      'monthly_investment_minor': monthlyInvestment,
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

      _show('FIRE plan saved for $_selectedCurrency.');
      await _loadPlans(showLoading: false);
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not save the FIRE plan: $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  _FireProjection? get _projection {
    final monthlyExpenses = _minorValue(_monthlyExpensesController).toDouble();
    final currentCorpus = _minorValue(_currentCorpusController).toDouble();
    final monthlyInvestment =
        _minorValue(_monthlyInvestmentController).toDouble();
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

  String _timeToFire(int? months) {
    if (months == null) return 'More than 100 years';
    if (months == 0) return 'Target reached today';
    final years = months ~/ 12;
    final remainingMonths = months % 12;
    if (years == 0) return '$remainingMonths months';
    if (remainingMonths == 0) return '$years years';
    return '$years years, $remainingMonths months';
  }

  Widget _metricCard({
    required String label,
    required String value,
    required IconData icon,
    required Color color,
    String? caption,
  }) {
    return Container(
      constraints: const BoxConstraints(minWidth: 205, maxWidth: 310),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE9EDF4)),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color, size: 21),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: const TextStyle(color: _mutedColor, fontSize: 12)),
                const SizedBox(height: 4),
                Text(value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w800)),
                if (caption != null) ...[
                  const SizedBox(height: 3),
                  Text(caption,
                      style: const TextStyle(color: _mutedColor, fontSize: 10)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _inputField({
    required String label,
    required String helper,
    required TextEditingController controller,
    bool percentage = false,
    bool readOnly = false,
  }) {
    return TextField(
      controller: controller,
      readOnly: readOnly,
      keyboardType: TextInputType.numberWithOptions(decimal: true),
      inputFormatters: percentage
          ? [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,3}'))]
          : [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}'))],
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        suffixText: percentage ? '%' : _selectedCurrency,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      ),
    );
  }

  Widget _assumptionField({
    required String label,
    required String helper,
    required TextEditingController controller,
    required bool readOnly,
  }) {
    return _inputField(
      label: label,
      helper: helper,
      controller: controller,
      percentage: true,
      readOnly: readOnly,
    );
  }

  Widget _buildInputs(bool wide) {
    final readOnly = !_canWrite;
    final fieldWidth = wide ? 390.0 : double.infinity;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE9EDF4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Your FIRE assumptions',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          const SizedBox(height: 5),
          const Text(
            'Enter your household spending and the investments dedicated to long-term financial independence.',
            style: TextStyle(color: _mutedColor, fontSize: 12),
          ),
          const SizedBox(height: 18),
          Wrap(
            spacing: 16,
            runSpacing: 8,
            children: [
              SizedBox(
                width: fieldWidth,
                child: _inputField(
                  label: 'Monthly household expenses',
                  helper: 'Average monthly spending in today’s money',
                  controller: _monthlyExpensesController,
                  readOnly: readOnly,
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: _inputField(
                  label: 'Current invested corpus',
                  helper:
                      'Investments only; exclude your home and emergency cash',
                  controller: _currentCorpusController,
                  readOnly: readOnly,
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: _inputField(
                  label: 'Monthly investment',
                  helper: 'Amount you plan to invest every month',
                  controller: _monthlyInvestmentController,
                  readOnly: readOnly,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const Divider(height: 1),
          const SizedBox(height: 14),
          const Text('Planning assumptions',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
          const SizedBox(height: 14),
          Wrap(
            spacing: 16,
            runSpacing: 8,
            children: [
              SizedBox(
                width: fieldWidth,
                child: _assumptionField(
                  label: 'Expected annual investment return',
                  helper:
                      'Nominal annual return assumption, before taxes and fees',
                  controller: _annualReturnController,
                  readOnly: readOnly,
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: _assumptionField(
                  label: 'Expected annual inflation',
                  helper: 'Used to increase your future spending target',
                  controller: _inflationController,
                  readOnly: readOnly,
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: _assumptionField(
                  label: 'Annual withdrawal rate',
                  helper: 'Share of the corpus planned for yearly withdrawals',
                  controller: _withdrawalRateController,
                  readOnly: readOnly,
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: _assumptionField(
                  label: 'Annual investment step-up',
                  helper: 'Yearly increase to your monthly investment',
                  controller: _annualInvestmentStepUpController,
                  readOnly: readOnly,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (!_canWrite)
            const Text(
              'You have view-only access to this household FIRE plan.',
              style: TextStyle(color: _mutedColor, fontSize: 12),
            )
          else
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _saving ? null : _savePlan,
                icon: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined, size: 18),
                label: Text(_saving ? 'Saving...' : 'Save FIRE plan'),
                style: FilledButton.styleFrom(
                  backgroundColor: _primaryColor,
                  foregroundColor: Colors.white,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildProjection(_FireProjection? projection) {
    if (projection == null) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFE9EDF4)),
        ),
        child: const Text(
          'Enter monthly household expenses and a valid withdrawal rate to calculate your FIRE target.',
          style: TextStyle(color: _mutedColor, fontSize: 13),
        ),
      );
    }

    final percentFunded = projection.progress * 100;
    final timeToFire = _timeToFire(projection.monthsToFire);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE9EDF4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Your FIRE projection',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          const SizedBox(height: 14),
          Wrap(
            spacing: 14,
            runSpacing: 14,
            children: [
              _metricCard(
                label: 'FIRE target today',
                value: _moneyFromMinor(projection.targetTodayMinor),
                icon: Icons.flag_outlined,
                color: _primaryColor,
                caption: 'Based on current monthly expenses',
              ),
              _metricCard(
                label: 'Current invested corpus',
                value: _moneyFromMinor(projection.currentCorpusMinor),
                icon: Icons.account_balance_wallet_outlined,
                color: _successColor,
                caption:
                    '${percentFunded.toStringAsFixed(1)}% of today’s target',
              ),
              _metricCard(
                label: 'Estimated time to FIRE',
                value: timeToFire,
                icon: Icons.event_available_outlined,
                color: const Color(0xFFE6A126),
                caption: 'At the assumptions entered above',
              ),
              _metricCard(
                label: 'Target at estimated FIRE date',
                value: projection.targetAtFireMinor == null
                    ? 'Not reached in projection'
                    : _moneyFromMinor(projection.targetAtFireMinor!),
                icon: Icons.trending_up_rounded,
                color: const Color(0xFF7956C8),
                caption: 'Inflation-adjusted future target',
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Current FIRE progress',
                  style: TextStyle(fontSize: 12, color: _mutedColor)),
              Text('${percentFunded.toStringAsFixed(1)}%',
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: LinearProgressIndicator(
              value: projection.progress,
              minHeight: 10,
              backgroundColor: const Color(0xFFEDF0F5),
              valueColor: const AlwaysStoppedAnimation<Color>(_successColor),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            projection.monthsToFire == null
                ? 'With these assumptions, the target is not reached within the 100-year projection window. Review your investment amount or assumptions.'
                : projection.monthsToFire == 0
                    ? 'Your current invested corpus meets or exceeds the FIRE target calculated from today’s expenses.'
                    : 'This is an estimate, not a guaranteed date. Actual investment returns, taxes, fees and spending can differ from the assumptions.',
            style: const TextStyle(color: _mutedColor, fontSize: 12),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFF5F7FB),
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline,
                            color: Colors.red, size: 32),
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
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth > 850;
                    return Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1180),
                        child: RefreshIndicator(
                          onRefresh: _loadPlans,
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(20, 22, 20, 44),
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text('FIRE Planning',
                                            style: TextStyle(
                                                fontSize: 25,
                                                fontWeight: FontWeight.w800)),
                                        SizedBox(height: 5),
                                        Text(
                                          'Estimate the corpus and time needed for financial independence.',
                                          style: TextStyle(
                                              color: _mutedColor, fontSize: 13),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  SizedBox(
                                    width: 125,
                                    child: DropdownButtonFormField<String>(
                                      value: _selectedCurrency,
                                      isExpanded: true,
                                      decoration: const InputDecoration(
                                        labelText: 'Currency',
                                        border: OutlineInputBorder(),
                                        contentPadding: EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 10),
                                      ),
                                      items: _availableCurrencies
                                          .map((code) => DropdownMenuItem(
                                                value: code,
                                                child: Text(code),
                                              ))
                                          .toList(),
                                      onChanged: _selectCurrency,
                                    ),
                                  ),
                                  if (widget.workspaceType == 'family') ...[
                                    const SizedBox(width: 8),
                                    SizedBox(
                                      width: 125,
                                      child: DropdownButtonFormField<String>(
                                        value: _planScope,
                                        isExpanded: true,
                                        decoration: const InputDecoration(
                                          labelText: 'Plan scope',
                                          contentPadding: EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 10),
                                        ),
                                        items: const [
                                          DropdownMenuItem(
                                              value: 'family',
                                              child: Text('Family')),
                                          DropdownMenuItem(
                                              value: 'personal',
                                              child: Text('Personal')),
                                        ],
                                        onChanged: _selectPlanScope,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(width: 8),
                                  IconButton(
                                    tooltip: 'Refresh',
                                    onPressed: _loadPlans,
                                    icon: const Icon(Icons.refresh),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 20),
                              _buildProjection(_projection),
                              const SizedBox(height: 16),
                              _buildInputs(wide),
                              const SizedBox(height: 16),
                              Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFF8E8),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                      color: const Color(0xFFF4E4B9)),
                                ),
                                child: const Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(Icons.info_outline,
                                        color: Color(0xFF9A6A12), size: 19),
                                    SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        'Planning estimate only. All assumptions are editable examples, not recommendations or guarantees. This simplified model excludes taxes, fees, market volatility and changes in household spending. Monthly contributions increase yearly by the selected step-up percentage.',
                                        style: TextStyle(
                                            color: Color(0xFF76551B),
                                            fontSize: 11,
                                            height: 1.4),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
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
