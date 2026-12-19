import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../widgets/skeleton.dart';

/// Household savings goals with milestone checkpoints and contribution history.
/// Contributions are stored separately from account transactions and do not
/// change account balances. All monetary values use integer minor units.
class GoalsScreen extends StatefulWidget {
  const GoalsScreen({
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
  State<GoalsScreen> createState() => _GoalsScreenState();
}

class _GoalsScreenState extends State<GoalsScreen> {
  static const _primaryColor = AppColors.violet;
  static const _successColor = AppColors.positive;
  static const _mutedColor = Color(0xFF68758A);

  final SupabaseClient _client = Supabase.instance.client;
  bool _loading = true;
  String? _error;
  String? _currency;
  late String _planScope;
  List<Map<String, dynamic>> _goals = [];
  List<Map<String, dynamic>> _milestones = [];
  List<Map<String, dynamic>> _contributions = [];

  bool get _canWrite =>
      widget.role == 'owner' ||
      widget.role == 'admin' ||
      widget.role == 'member';

  bool get _canManage => widget.role == 'owner' || widget.role == 'admin';

  bool _canDeleteGoal(Map<String, dynamic> goal) {
    final personalOwner = goal['plan_scope'] == 'personal' &&
        goal['owner_user_id']?.toString() == _client.auth.currentUser?.id;
    return personalOwner || _canManage;
  }

  bool _canDeleteMilestone(Map<String, dynamic> milestone) {
    final goalId = milestone['goal_id']?.toString();
    final parent = _goals.where((goal) => goal['id']?.toString() == goalId);
    return parent.isNotEmpty && _canDeleteGoal(parent.first);
  }

  @override
  void initState() {
    super.initState();
    _currency = widget.initialCurrency;
    _planScope = widget.workspaceType == 'personal' ? 'personal' : 'family';
    _loadData();
  }

  @override
  void didUpdateWidget(covariant GoalsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.initialCurrency != widget.initialCurrency) {
      _currency = widget.initialCurrency;
    }
    if (oldWidget.workspaceType != widget.workspaceType ||
        oldWidget.householdId != widget.householdId) {
      _planScope = widget.workspaceType == 'personal' ? 'personal' : 'family';
      _loadData();
    }
  }

  String get _selectedCurrency => _currency ?? widget.initialCurrency;

  List<Map<String, dynamic>> get _currencyGoals => _goals
      .where((goal) =>
          goal['currency_code'] == _selectedCurrency &&
          (goal['plan_scope']?.toString() ?? 'family') == _planScope)
      .toList()
    ..sort((a, b) {
      final aDate = a['target_date']?.toString() ?? '9999-12-31';
      final bDate = b['target_date']?.toString() ?? '9999-12-31';
      final dateCompare = aDate.compareTo(bDate);
      if (dateCompare != 0) return dateCompare;
      return (a['name']?.toString() ?? '')
          .toLowerCase()
          .compareTo((b['name']?.toString() ?? '').toLowerCase());
    });

  List<Map<String, dynamic>> _milestonesFor(String goalId) =>
      _milestones.where((row) => row['goal_id']?.toString() == goalId).toList()
        ..sort((a, b) {
          final order = ((a['sort_order'] as num?)?.toInt() ?? 0)
              .compareTo((b['sort_order'] as num?)?.toInt() ?? 0);
          if (order != 0) return order;
          return (a['created_at']?.toString() ?? '')
              .compareTo(b['created_at']?.toString() ?? '');
        });

  List<Map<String, dynamic>> _contributionsFor(String goalId) => _contributions
      .where((row) => row['goal_id']?.toString() == goalId)
      .toList()
    ..sort((a, b) {
      final dateCompare = (b['contribution_date']?.toString() ?? '')
          .compareTo(a['contribution_date']?.toString() ?? '');
      if (dateCompare != 0) return dateCompare;
      return (b['created_at']?.toString() ?? '')
          .compareTo(a['created_at']?.toString() ?? '');
    });

  int _targetOf(Map<String, dynamic> goal) =>
      (goal['target_amount_minor'] as num?)?.toInt() ?? 0;

  int _savedOf(Map<String, dynamic> goal) =>
      (goal['current_amount_minor'] as num?)?.toInt() ?? 0;

  int get _totalTarget => _currencyGoals.fold<int>(
        0,
        (total, goal) => total + _targetOf(goal),
      );

  int get _totalSaved => _currencyGoals.fold<int>(
        0,
        (total, goal) => total + _savedOf(goal),
      );

  int get _totalRemaining => _currencyGoals.fold<int>(
        0,
        (total, goal) {
          final difference = _targetOf(goal) - _savedOf(goal);
          return total + (difference > 0 ? difference : 0);
        },
      );

  int get _activeGoalCount =>
      _currencyGoals.where((goal) => _displayStatus(goal) == 'Active').length;

  String _displayStatus(Map<String, dynamic> goal) {
    final stored = goal['status']?.toString() ?? 'active';
    if (stored == 'paused') return 'Paused';
    if (_savedOf(goal) >= _targetOf(goal)) return 'Completed';
    return 'Active';
  }

  double _progressOf(Map<String, dynamic> goal) {
    final target = _targetOf(goal);
    if (target <= 0) return 0;
    return (_savedOf(goal) / target).clamp(0.0, 1.0).toDouble();
  }

  String _money(int minor, {String? currency}) {
    final code = currency ?? _selectedCurrency;
    final value = minor / 100;
    try {
      return moneyFormat(code, decimalDigits: 2).format(value);
    } catch (_) {
      return '$code ${value.toStringAsFixed(2)}';
    }
  }

  String _dateLabel(Object? raw) {
    if (raw == null) return 'No target date';
    final date = DateTime.tryParse(raw.toString());
    if (date == null) return 'No target date';
    return DateFormat('d MMM yyyy').format(date);
  }

  Future<void> _loadData() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final goalRows = await _client
          .from('savings_goals')
          .select(
            'id, household_id, name, description, target_amount_minor, '
            'current_amount_minor, currency_code, target_date, status, '
            'created_by, created_at, updated_at, plan_scope, owner_user_id',
          )
          .eq('household_id', widget.householdId)
          .order('created_at', ascending: false)
          .limit(500);

      final milestoneRows = await _client
          .from('goal_milestones')
          .select(
            'id, goal_id, household_id, title, target_amount_minor, '
            'target_date, sort_order, created_by, created_at',
          )
          .eq('household_id', widget.householdId)
          .order('sort_order')
          .limit(1000);

      Future<List<Map<String, dynamic>>> contributionsWith(String extra) async =>
          List<Map<String, dynamic>>.from(await _client
              .from('goal_contributions')
              .select(
                'id, goal_id, household_id, amount_minor, contribution_date, '
                'note, created_by, created_at$extra',
              )
              .eq('household_id', widget.householdId)
              .order('contribution_date', ascending: false)
              .order('created_at', ascending: false)
              .limit(1000));
      List<Map<String, dynamic>> contributionRows;
      try {
        contributionRows = await contributionsWith(', account_id, method');
      } on PostgrestException {
        // Before the database update: no accounts on contributions.
        contributionRows = await contributionsWith('');
      }

      if (!mounted) return;
      final loadedGoals = List<Map<String, dynamic>>.from(goalRows);
      setState(() {
        _goals = loadedGoals;
        _milestones = List<Map<String, dynamic>>.from(milestoneRows);
        _contributions = List<Map<String, dynamic>>.from(contributionRows);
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

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openGoalDialog({Map<String, dynamic>? existing}) async {
    if (!_canWrite) {
      _show('Viewers cannot create or edit savings goals.');
      return;
    }
    // One currency per workspace (an older goal keeps its own).
    final currencies = <String>{_selectedCurrency};
    if (existing != null) {
      currencies
          .add(existing['currency_code']?.toString() ?? _selectedCurrency);
    }
    final result = await showDialog<_GoalInput>(
      context: context,
      builder: (_) => _GoalDialog(
        currencies: currencies.toList()..sort(),
        initialCurrency:
            existing?['currency_code']?.toString() ?? _selectedCurrency,
        existing: existing,
        canChoosePlanScope:
            widget.workspaceType == 'family' && existing == null,
        initialPlanScope: existing?['plan_scope']?.toString() ?? _planScope,
      ),
    );
    if (result == null) return;

    try {
      if (existing == null) {
        await _client.from('savings_goals').insert({
          'household_id': widget.householdId,
          'name': result.name,
          'description': result.description.isEmpty ? null : result.description,
          'target_amount_minor': result.targetAmountMinor,
          'currency_code': result.currency,
          'target_date': result.targetDate == null
              ? null
              : DateFormat('yyyy-MM-dd').format(result.targetDate!),
          'status': 'active',
          'created_by': _client.auth.currentUser!.id,
          'plan_scope': result.planScope,
          'owner_user_id': result.planScope == 'personal'
              ? _client.auth.currentUser!.id
              : null,
        });
        if (widget.workspaceType == 'family') {
          setState(() => _planScope = result.planScope);
        }
        _show('Savings goal created.');
      } else {
        final currentAmount = _savedOf(existing);
        final previousStatus = existing['status']?.toString() ?? 'active';
        final newStatus = previousStatus == 'paused'
            ? 'paused'
            : currentAmount >= result.targetAmountMinor
                ? 'completed'
                : 'active';
        await _client
            .from('savings_goals')
            .update({
              'name': result.name,
              'description':
                  result.description.isEmpty ? null : result.description,
              'target_amount_minor': result.targetAmountMinor,
              'target_date': result.targetDate == null
                  ? null
                  : DateFormat('yyyy-MM-dd').format(result.targetDate!),
              'status': newStatus,
              'updated_at': DateTime.now().toUtc().toIso8601String(),
            })
            .eq('id', existing['id'])
            .eq('household_id', widget.householdId);
        _show('Savings goal updated.');
      }
      await _loadData();
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not save the goal: $error');
    }
  }

  Future<void> _addContribution(Map<String, dynamic> goal) async {
    if (!_canWrite) {
      _show('Viewers cannot add contributions.');
      return;
    }
    if (goal['status'] == 'paused') {
      _show('Resume this goal before adding a contribution.');
      return;
    }
    final result = await showDialog<_ContributionInput>(
      context: context,
      builder: (_) => _ContributionDialog(
        currency: _selectedCurrency,
        goalName: goal['name']?.toString() ?? 'Goal',
        accounts: widget.accounts,
      ),
    );
    if (result == null) return;

    try {
      final day = DateFormat('yyyy-MM-dd').format(result.contributionDate);
      String? transferId;
      if (result.method == 'moved' || result.method == 'invested') {
        // A real transfer, so the account balances follow the money.
        final saved = await _client
            .from('transactions')
            .insert({
              'household_id': widget.householdId,
              'transaction_type': 'transfer',
              'account_id': result.fromAccountId,
              'transfer_account_id': result.toAccountId,
              'amount_minor': result.amountMinor,
              'currency_code': _selectedCurrency,
              'category_name': 'Transfer',
              'description': 'Goal: ${goal['name'] ?? ''}',
              'transaction_date': day,
              'created_by': _client.auth.currentUser!.id,
            })
            .select('id')
            .single();
        transferId = saved['id']?.toString();
      }
      final id = await _client.rpc('add_goal_contribution', params: {
        'p_goal_id': goal['id'],
        'p_amount_minor': result.amountMinor,
        'p_contribution_date': day,
        'p_note': result.note.isEmpty ? null : result.note,
      });
      var linked = true;
      if (result.method != null && id != null) {
        try {
          await _client.rpc('link_goal_contribution', params: {
            'p_contribution_id': id.toString(),
            'p_account_id': result.method == 'set_aside'
                ? result.fromAccountId
                : result.toAccountId,
            'p_method': result.method,
            'p_transaction_id': transferId,
          });
        } on PostgrestException {
          linked = false;
        }
      }
      _show(linked
          ? result.method == 'set_aside'
              ? 'Set aside. It is no longer counted as money to spend.'
              : 'Added to the goal.'
          : 'Added to the goal. Run the latest database update to keep '
              'which account it is in.');
      await _loadData();
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not record contribution: $error');
    }
  }

  Future<void> _addMilestone(Map<String, dynamic> goal) async {
    if (!_canWrite) {
      _show('Viewers cannot add milestones.');
      return;
    }
    final result = await showDialog<_MilestoneInput>(
      context: context,
      builder: (_) => _MilestoneDialog(
        currency: goal['currency_code']?.toString() ?? _selectedCurrency,
        goalTargetMinor: _targetOf(goal),
      ),
    );
    if (result == null) return;

    try {
      final existing = _milestonesFor(goal['id'].toString());
      await _client.from('goal_milestones').insert({
        'goal_id': goal['id'],
        'household_id': widget.householdId,
        'title': result.title,
        'target_amount_minor': result.targetAmountMinor,
        'target_date': result.targetDate == null
            ? null
            : DateFormat('yyyy-MM-dd').format(result.targetDate!),
        'sort_order': existing.length,
        'created_by': _client.auth.currentUser!.id,
      });
      _show('Milestone added.');
      await _loadData();
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not add milestone: $error');
    }
  }

  Future<void> _deleteGoal(Map<String, dynamic> goal) async {
    if (!_canDeleteGoal(goal)) {
      _show('You do not have permission to delete this goal.');
      return;
    }
    final goalName = goal['name']?.toString() ?? 'this goal';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete savings goal?'),
        content: Text(
          'Delete "$goalName" and its milestones and contribution history? This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await _client
          .from('savings_goals')
          .delete()
          .eq('id', goal['id'])
          .eq('household_id', widget.householdId);
      _show('Savings goal deleted.');
      await _loadData();
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not delete goal: $error');
    }
  }

  Future<void> _deleteMilestone(Map<String, dynamic> milestone) async {
    if (!_canDeleteMilestone(milestone)) {
      _show('You do not have permission to delete this milestone.');
      return;
    }
    try {
      await _client
          .from('goal_milestones')
          .delete()
          .eq('id', milestone['id'])
          .eq('household_id', widget.householdId);
      await _loadData();
      _show('Milestone deleted.');
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not delete milestone: $error');
    }
  }

  Future<void> _togglePause(Map<String, dynamic> goal) async {
    if (!_canWrite) return;
    final isPaused = goal['status'] == 'paused';
    final newStatus = isPaused
        ? (_savedOf(goal) >= _targetOf(goal) ? 'completed' : 'active')
        : 'paused';
    try {
      await _client
          .from('savings_goals')
          .update({
            'status': newStatus,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', goal['id'])
          .eq('household_id', widget.householdId);
      await _loadData();
      _show(isPaused ? 'Goal resumed.' : 'Goal paused.');
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not update goal: $error');
    }
  }

  Widget _statusPill(String status) {
    final color = switch (status) {
      'Completed' => _successColor,
      'Paused' => _mutedColor,
      _ => _primaryColor,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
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
    );
  }

  /// Where a goal's money is: each account with how much and how it was
  /// kept, e.g. "HDFC ₹40,000 (set aside) · Cash ₹10,000".
  String _keptIn(List<Map<String, dynamic>> contributions, String currency) {
    final byAccount = <String, int>{};
    final methodOf = <String, String>{};
    var unlinked = 0;
    for (final c in contributions) {
      final amount = (c['amount_minor'] as num?)?.toInt() ?? 0;
      final id = c['account_id']?.toString();
      if (id == null) {
        unlinked += amount;
        continue;
      }
      byAccount[id] = (byAccount[id] ?? 0) + amount;
      methodOf[id] = c['method']?.toString() ?? '';
    }
    if (byAccount.isEmpty) return '';
    String name(String id) =>
        widget.accounts
            .where((a) => a['id']?.toString() == id)
            .firstOrNull?['name']
            ?.toString() ??
        'an account';
    final parts = [
      for (final e in byAccount.entries)
        '${name(e.key)} ${_moneyIn(e.value, currency)}'
            '${methodOf[e.key] == 'set_aside' ? ' (set aside)' : methodOf[e.key] == 'invested' ? ' (invested)' : ''}',
      if (unlinked > 0) '${_moneyIn(unlinked, currency)} not tied to an account',
    ];
    return parts.join(' · ');
  }

  String _moneyIn(int minor, String currency) {
    try {
      return moneyFormat(currency, decimalDigits: 0).format(minor / 100);
    } catch (_) {
      return '$currency ${(minor / 100).toStringAsFixed(0)}';
    }
  }

  Widget _goalCard(Map<String, dynamic> goal) {
    final goalId = goal['id']?.toString() ?? '';
    final currency = goal['currency_code']?.toString() ?? _selectedCurrency;
    final target = _targetOf(goal);
    final saved = _savedOf(goal);
    final remaining = target > saved ? target - saved : 0;
    final aboveTarget = saved > target;
    final goalReached = saved >= target;
    final status = _displayStatus(goal);
    final progress = _progressOf(goal);
    final percent = target <= 0 ? 0.0 : (saved / target) * 100;
    final milestones = _milestonesFor(goalId);
    final contributions = _contributionsFor(goalId);
    final targetDate = goal['target_date'];
    final isPaused = goal['status'] == 'paused';

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: SoftCard(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  margin: const EdgeInsets.only(right: 12),
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: Icon(
                    goalReached ? Icons.emoji_events_outlined : Icons.flag_outlined,
                    color: goalReached ? _successColor : AppColors.violet,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        goal['name']?.toString() ?? 'Savings goal',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if ((goal['description']?.toString() ?? '')
                          .isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          goal['description'].toString(),
                          style: const TextStyle(
                              color: AppColors.inkSoft, fontSize: 13),
                        ),
                      ],
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          const Icon(Icons.event_outlined,
                              size: 14, color: AppColors.inkSoft),
                          const SizedBox(width: 5),
                          Text(
                            'Target date: ${_dateLabel(targetDate)}',
                            style: const TextStyle(
                              color: AppColors.inkSoft,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _statusPill(status),
              ],
            ),
            const SizedBox(height: 18),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Wrap(
                spacing: 36,
                runSpacing: 12,
                children: [
                  _goalStat('Saved', _money(saved, currency: currency),
                      _successColor),
                  _goalStat('Target', _money(target, currency: currency),
                      AppColors.ink),
                  _goalStat(
                    aboveTarget
                        ? 'Above target'
                        : goalReached
                            ? 'Remaining'
                            : 'Still needed',
                    _money(
                      aboveTarget ? saved - target : remaining,
                      currency: currency,
                    ),
                    goalReached ? _successColor : AppColors.violet,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 10,
                color: status == 'Completed' ? _successColor : AppColors.violetSoft,
                backgroundColor: AppColors.outline,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${percent.toStringAsFixed(1)}% funded',
              style: const TextStyle(
                  color: AppColors.inkSoft,
                  fontSize: 12,
                  fontWeight: FontWeight.w600),
            ),
            if (_keptIn(contributions, currency).isNotEmpty) ...[
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.account_balance_wallet_outlined,
                      size: 16, color: AppColors.violet),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Kept in ${_keptIn(contributions, currency)}',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (_canWrite && !isPaused)
                  OutlinedButton.icon(
                    onPressed: () => _addContribution(goal),
                    icon: const Icon(Icons.add, size: 17),
                    label: const Text('Add money'),
                  ),
                if (_canWrite)
                  OutlinedButton.icon(
                    onPressed: () => _addMilestone(goal),
                    icon: const Icon(Icons.flag_outlined, size: 17),
                    label: const Text('Add milestone'),
                  ),
                if (_canWrite)
                  IconButton(
                    tooltip: 'Edit goal',
                    onPressed: () => _openGoalDialog(existing: goal),
                    icon: const Icon(Icons.edit_outlined),
                  ),
                if (_canWrite && status != 'Completed')
                  IconButton(
                    tooltip: isPaused ? 'Resume goal' : 'Pause goal',
                    onPressed: () => _togglePause(goal),
                    icon: Icon(
                      isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    ),
                  ),
                if (_canDeleteGoal(goal))
                  IconButton(
                    tooltip: 'Delete goal',
                    onPressed: () => _deleteGoal(goal),
                    icon: const Icon(Icons.delete_outline, color: Colors.red),
                  ),
              ],
            ),
            const Divider(height: 28, color: AppColors.outline),
            Row(
              children: [
                const Icon(Icons.flag_outlined, size: 18, color: AppColors.violet),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Milestones (${milestones.length})',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            if (milestones.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 9),
                child: Text(
                  'No milestones yet. Add checkpoints to break this goal into steps.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
              )
            else
              ...milestones.map((milestone) => _milestoneTile(
                    milestone,
                    saved: saved,
                    currency: currency,
                  )),
            if (contributions.isNotEmpty) ...[
              const Divider(height: 24),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 6),
                title: Text(
                  'Contribution history (${contributions.length})',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                children: contributions.take(10).map((row) {
                  final note = row['note']?.toString() ?? '';
                  final noteSuffix = note.isEmpty ? '' : ' · $note';
                  final dateLabel = _dateLabel(row['contribution_date']);
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const CircleAvatar(
                      radius: 15,
                      backgroundColor: Color(0xFFE7F5EE),
                      child: Icon(Icons.south_west,
                          size: 15, color: _successColor),
                    ),
                    title: Text(
                      _money((row['amount_minor'] as num?)?.toInt() ?? 0,
                          currency: currency),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      '$dateLabel$noteSuffix',
                    ),
                  );
                }).toList(),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _goalStat(String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(color: AppColors.inkSoft, fontSize: 12)),
        const SizedBox(height: 3),
        Text(value,
            style: TextStyle(
                fontWeight: FontWeight.w700, fontSize: 16, color: color)),
      ],
    );
  }

  Widget _milestoneTile(
    Map<String, dynamic> milestone, {
    required int saved,
    required String currency,
  }) {
    final target = (milestone['target_amount_minor'] as num?)?.toInt() ?? 0;
    final reached = saved >= target;
    final milestoneDate = milestone['target_date'];
    final milestoneDateSuffix =
        milestoneDate == null ? '' : ' · ${_dateLabel(milestoneDate)}';
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: reached
            ? _successColor.withValues(alpha: 0.07)
            : AppColors.background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(
            reached ? Icons.check_circle : Icons.radio_button_unchecked,
            size: 18,
            color: reached ? _successColor : _mutedColor,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  milestone['title']?.toString() ?? 'Milestone',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  '${_money(target, currency: currency)}$milestoneDateSuffix',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: (reached ? _successColor : _mutedColor)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(
              reached ? 'Reached' : 'Pending',
              style: TextStyle(
                color: reached ? _successColor : _mutedColor,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (_canDeleteMilestone(milestone))
            IconButton(
              tooltip: 'Delete milestone',
              visualDensity: VisualDensity.compact,
              onPressed: () => _deleteMilestone(milestone),
              icon: const Icon(Icons.close, size: 17),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final goals = _currencyGoals;

    if (_loading && _goals.isEmpty && _error == null) {
      return const SkeletonPage(SkeletonLayout.cards);
    }

    if (_error != null && _goals.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 42),
              const SizedBox(height: 12),
              const Text('Could not load savings goals'),
              const SizedBox(height: 8),
              SelectableText(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _loadData,
                icon: const Icon(Icons.refresh),
                label: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadData,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1220),
          child: ListView(
            key: const PageStorageKey<String>('goals-page-list'),
            padding: const EdgeInsets.fromLTRB(22, 24, 22, 48),
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const ScreenTitle(
                            title: 'Goals',
                            subtitle: 'Save towards what matters.'),
                      ],
                    ),
                  ),
                  if (_canWrite)
                    FilledButton.icon(
                      onPressed: () => _openGoalDialog(),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add goal'),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (widget.workspaceType == 'family')
                    SegmentedButton<String>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: 'personal', label: Text('Personal')),
                        ButtonSegment(value: 'family', label: Text('Family')),
                      ],
                      selected: {_planScope},
                      onSelectionChanged: (v) =>
                          setState(() => _planScope = v.first),
                    ),
                  Text(
                    '${goals.length} ${goals.length == 1 ? 'goal' : 'goals'} · $_activeGoalCount active',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: AppGradients.heroSoft,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Row(
                  children: [
                    for (final (label, minor, color) in [
                      ('Saved', _totalSaved, _successColor),
                      ('Target', _totalTarget, AppColors.ink),
                      ('Still needed', _totalRemaining, AppColors.ink),
                    ])
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label,
                                style: const TextStyle(
                                    color: AppColors.inkSoft, fontSize: 12.5)),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(_money(minor),
                                  style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 17,
                                      color: color)),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Your savings goals',
                      style: Theme.of(context)
                          .textTheme
                          .titleLarge
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  Text(
                    '${goals.length} ${goals.length == 1 ? 'goal' : 'goals'}',
                    style: TextStyle(color: AppColors.inkSoft),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (_error != null) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        const Icon(Icons.warning_amber_rounded,
                            color: Colors.orange),
                        const SizedBox(width: 8),
                        Expanded(child: Text(_error!)),
                        TextButton(
                            onPressed: _loadData, child: const Text('Retry')),
                      ],
                    ),
                  ),
                ),
              ],
              if (goals.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 34),
                    child: Column(
                      children: [
                        const Icon(Icons.savings_outlined,
                            size: 42, color: Colors.grey),
                        const SizedBox(height: 12),
                        const Text(
                          'No savings goals for this currency yet.',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          _canWrite
                              ? 'Create a goal to start tracking your progress.'
                              : 'A household member can create a savings goal.',
                          style: TextStyle(color: AppColors.inkSoft),
                          textAlign: TextAlign.center,
                        ),
                        if (_canWrite) ...[
                          const SizedBox(height: 14),
                          OutlinedButton.icon(
                            onPressed: () => _openGoalDialog(),
                            icon: const Icon(Icons.add),
                            label: const Text('Create first goal'),
                          ),
                        ],
                      ],
                    ),
                  ),
                )
              else
                ...goals.map(_goalCard),
              const SizedBox(height: 10),
              Text(
                'Reporting note: goal contributions are recorded in the goal history and do not change account balances or create income/expense transactions. Each currency is tracked separately. Viewers can read goals; owners, admins and members can create and update them.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GoalInput {
  const _GoalInput({
    required this.name,
    required this.description,
    required this.targetAmountMinor,
    required this.currency,
    required this.targetDate,
    required this.planScope,
  });

  final String name;
  final String description;
  final int targetAmountMinor;
  final String currency;
  final DateTime? targetDate;
  final String planScope;
}

class _GoalDialog extends StatefulWidget {
  const _GoalDialog({
    required this.currencies,
    required this.initialCurrency,
    this.existing,
    required this.canChoosePlanScope,
    required this.initialPlanScope,
  });

  final List<String> currencies;
  final String initialCurrency;
  final Map<String, dynamic>? existing;
  final bool canChoosePlanScope;
  final String initialPlanScope;

  @override
  State<_GoalDialog> createState() => _GoalDialogState();
}

class _GoalDialogState extends State<_GoalDialog> {
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final TextEditingController _target;
  late String _currency;
  late String _planScope;
  DateTime? _targetDate;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final goal = widget.existing;
    _name = TextEditingController(text: goal?['name']?.toString() ?? '');
    _description =
        TextEditingController(text: goal?['description']?.toString() ?? '');
    final existingTarget = (goal?['target_amount_minor'] as num?)?.toInt();
    _target = TextEditingController(
      text: existingTarget == null
          ? ''
          : (existingTarget / 100).toStringAsFixed(2),
    );
    _currency = widget.currencies.contains(widget.initialCurrency)
        ? widget.initialCurrency
        : widget.currencies.first;
    _planScope = widget.initialPlanScope;
    _targetDate = DateTime.tryParse(goal?['target_date']?.toString() ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _target.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final today = DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: _targetDate ?? today,
      firstDate: DateTime(today.year - 1),
      lastDate: DateTime(today.year + 30),
    );
    if (selected != null) setState(() => _targetDate = selected);
  }

  void _save() {
    final name = _name.text.trim();
    final parsed = double.tryParse(_target.text.trim());
    if (name.length < 2 || name.length > 100) {
      setState(
          () => _validationError = 'Enter a goal name (2–100 characters).');
      return;
    }
    if (parsed == null ||
        !parsed.isFinite ||
        parsed <= 0 ||
        (parsed * 100).round() <= 0) {
      setState(
          () => _validationError = 'Enter a target amount greater than zero.');
      return;
    }
    if (_description.text.trim().length > 500) {
      setState(
          () => _validationError = 'Description cannot exceed 500 characters.');
      return;
    }
    Navigator.pop(
      context,
      _GoalInput(
        name: name,
        description: _description.text.trim(),
        targetAmountMinor: (parsed * 100).round(),
        currency: _currency,
        targetDate: _targetDate,
        planScope: _planScope,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null
          ? 'Create savings goal'
          : 'Edit savings goal'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                maxLength: 100,
                decoration: const InputDecoration(
                  labelText: 'Goal name',
                  hintText: 'e.g. Emergency fund, New car, House deposit',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _description,
                maxLines: 2,
                maxLength: 500,
                decoration: const InputDecoration(
                  labelText: 'Description (optional)',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _target,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Target amount',
                  hintText: 'e.g. 100000',
                ),
              ),
              if (widget.currencies.length > 1) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _currency,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Currency'),
                items: widget.currencies
                    .map((value) => DropdownMenuItem(
                          value: value,
                          child: Text(value),
                        ))
                    .toList(),
                onChanged: widget.existing == null
                    ? (value) => setState(() => _currency = value ?? _currency)
                    : null,
              ),
              ],
              if (widget.canChoosePlanScope) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _planScope,
                  decoration:
                      const InputDecoration(labelText: 'Who owns this goal?'),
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
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _pickDate,
                icon: const Icon(Icons.calendar_month_outlined),
                label: Text(_targetDate == null
                    ? 'Set target date (optional)'
                    : DateFormat('d MMM yyyy').format(_targetDate!)),
              ),
              if (_targetDate != null)
                TextButton(
                  onPressed: () => setState(() => _targetDate = null),
                  child: const Text('Clear target date'),
                ),
              if (_validationError != null) ...[
                const SizedBox(height: 8),
                Text(_validationError!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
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
          onPressed: _save,
          child: Text(widget.existing == null ? 'Create goal' : 'Save changes'),
        ),
      ],
    );
  }
}

class _ContributionInput {
  const _ContributionInput({
    required this.amountMinor,
    required this.contributionDate,
    required this.note,
    this.fromAccountId,
    this.method,
    this.toAccountId,
  });

  /// Where the money comes from (bank, cash or wallet); null for an entry
  /// not tied to an account, as before.
  final String? fromAccountId;

  /// 'set_aside', 'moved' or 'invested'.
  final String? method;

  /// For moved or invested: where it goes.
  final String? toAccountId;

  final int amountMinor;
  final DateTime contributionDate;
  final String note;
}

class _ContributionDialog extends StatefulWidget {
  const _ContributionDialog({
    required this.currency,
    required this.goalName,
    required this.accounts,
  });

  final String currency;
  final String goalName;
  final List<Map<String, dynamic>> accounts;

  @override
  State<_ContributionDialog> createState() => _ContributionDialogState();
}

class _ContributionDialogState extends State<_ContributionDialog> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  DateTime _date = DateTime.now();
  String? _validationError;
  String? _from;
  String _method = 'set_aside';
  String? _to;

  static const _cashTypes = {'bank', 'cash', 'wallet'};

  List<Map<String, dynamic>> get _sources => [
        for (final a in widget.accounts)
          if (_cashTypes.contains(a['account_type']?.toString()) &&
              a['currency_code'] == widget.currency)
            a,
      ];

  List<Map<String, dynamic>> get _targets => [
        for (final a in widget.accounts)
          if (a['id']?.toString() != _from &&
              a['currency_code'] == widget.currency &&
              (_method == 'invested'
                  ? a['account_type'] == 'investment'
                  : _cashTypes.contains(a['account_type']?.toString())))
            a,
      ];

  @override
  void initState() {
    super.initState();
    _from = _sources.isEmpty ? null : _sources.first['id'].toString();
    _syncTo();
  }

  void _syncTo() {
    final ids = [for (final a in _targets) a['id'].toString()];
    if (!ids.contains(_to)) _to = ids.isEmpty ? null : ids.first;
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (selected != null) setState(() => _date = selected);
  }

  void _save() {
    final parsed = double.tryParse(_amount.text.trim());
    if (parsed == null ||
        !parsed.isFinite ||
        parsed <= 0 ||
        (parsed * 100).round() <= 0) {
      setState(() => _validationError = 'Enter an amount greater than zero.');
      return;
    }
    if (_note.text.trim().length > 500) {
      setState(() => _validationError = 'Note cannot exceed 500 characters.');
      return;
    }
    final amount = (parsed * 100).round();
    if (_from != null) {
      final from =
          _sources.where((a) => a['id'].toString() == _from).firstOrNull;
      final balance = (from?['current_balance_minor'] as num?)?.toInt();
      if (balance != null && amount > balance) {
        setState(() => _validationError =
            'Not enough in ${from!['name']}: it has '
            '${(balance / 100).toStringAsFixed(2)}.');
        return;
      }
      if (_method != 'set_aside' && _to == null) {
        setState(() => _validationError = _method == 'invested'
            ? 'Add an investment first, or keep it in an account.'
            : 'Choose the account to move it to.');
        return;
      }
    }
    Navigator.pop(
      context,
      _ContributionInput(
        amountMinor: amount,
        contributionDate: _date,
        note: _note.text.trim(),
        fromAccountId: _from,
        method: _from == null ? null : _method,
        toAccountId: _from == null || _method == 'set_aside' ? null : _to,
      ),
    );
  }

  Widget _choice(String value, String title, String detail) {
    final selected = _method == value;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? const Color(0xFFF7F3FF) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
              color: selected ? AppColors.violet : AppColors.outline,
              width: selected ? 2 : 1),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => setState(() {
            _method = value;
            _syncTo();
            _validationError = null;
          }),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 20,
                    color: AppColors.violet),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                      Text(detail,
                          style: const TextStyle(
                              color: AppColors.inkSoft, fontSize: 12.5)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _nameOf(String? id) =>
      widget.accounts
          .where((a) => a['id']?.toString() == id)
          .firstOrNull?['name']
          ?.toString() ??
      'the account';

  @override
  Widget build(BuildContext context) {
    final sources = _sources;
    final targets = _targets;
    return AlertDialog(
      title: Text('Add money · ${widget.goalName}'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _amount,
                autofocus: true,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Amount (${widget.currency})',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String?>(
                initialValue: _from,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'From'),
                items: [
                  for (final a in sources)
                    DropdownMenuItem(
                      value: a['id'].toString(),
                      child: Text(a['name']?.toString() ?? 'Account',
                          overflow: TextOverflow.ellipsis),
                    ),
                  const DropdownMenuItem(
                    value: null,
                    child: Text('Not from an account (just record it)'),
                  ),
                ],
                onChanged: (v) => setState(() {
                  _from = v;
                  _syncTo();
                  _validationError = null;
                }),
              ),
              if (_from != null) ...[
                const SizedBox(height: 14),
                const Text('Keep it',
                    style: TextStyle(
                        fontWeight: FontWeight.w700, color: AppColors.inkSoft)),
                const SizedBox(height: 8),
                _choice('set_aside', 'Set aside in ${_nameOf(_from)}',
                    'Stays in the account, no transfer. No longer counted as '
                        'money to spend.'),
                _choice('moved', 'Move to another account',
                    'Recorded as a transfer, e.g. to a savings account or cash.'),
                _choice('invested', 'Put into an investment',
                    'A transfer into a fund or FD. The goal counts its value.'),
                if (_method != 'set_aside')
                  targets.isEmpty
                      ? Text(
                          _method == 'invested'
                              ? 'No investment yet. Add one under Investments.'
                              : 'No other account in this currency.',
                          style: const TextStyle(
                              color: AppColors.negative, fontSize: 13))
                      : DropdownButtonFormField<String>(
                          key: ValueKey('to-$_method-$_from'),
                          initialValue: _to,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'To'),
                          items: [
                            for (final a in targets)
                              DropdownMenuItem(
                                value: a['id'].toString(),
                                child: Text(a['name']?.toString() ?? 'Account',
                                    overflow: TextOverflow.ellipsis),
                              ),
                          ],
                          onChanged: (v) => setState(() => _to = v),
                        ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _note,
                maxLength: 500,
                decoration:
                    const InputDecoration(labelText: 'Note (optional)'),
              ),
              OutlinedButton.icon(
                onPressed: _pickDate,
                icon: const Icon(Icons.calendar_today_outlined),
                label: Text(DateFormat('d MMM yyyy').format(_date)),
              ),
              if (_validationError != null) ...[
                const SizedBox(height: 8),
                Text(_validationError!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Add money')),
      ],
    );
  }
}

class _MilestoneInput {
  const _MilestoneInput({
    required this.title,
    required this.targetAmountMinor,
    required this.targetDate,
  });

  final String title;
  final int targetAmountMinor;
  final DateTime? targetDate;
}

class _MilestoneDialog extends StatefulWidget {
  const _MilestoneDialog({
    required this.currency,
    required this.goalTargetMinor,
  });

  final String currency;
  final int goalTargetMinor;

  @override
  State<_MilestoneDialog> createState() => _MilestoneDialogState();
}

class _MilestoneDialogState extends State<_MilestoneDialog> {
  final _title = TextEditingController();
  final _amount = TextEditingController();
  DateTime? _targetDate;
  String? _validationError;

  @override
  void dispose() {
    _title.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final today = DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: _targetDate ?? today,
      firstDate: DateTime(today.year - 1),
      lastDate: DateTime(today.year + 30),
    );
    if (selected != null) setState(() => _targetDate = selected);
  }

  void _save() {
    final title = _title.text.trim();
    final parsed = double.tryParse(_amount.text.trim());
    if (title.length < 2 || title.length > 100) {
      setState(() =>
          _validationError = 'Enter a milestone name (2–100 characters).');
      return;
    }
    if (parsed == null ||
        !parsed.isFinite ||
        parsed <= 0 ||
        (parsed * 100).round() <= 0) {
      setState(() =>
          _validationError = 'Enter a milestone amount greater than zero.');
      return;
    }
    final minor = (parsed * 100).round();
    if (minor > widget.goalTargetMinor) {
      setState(() =>
          _validationError = 'Milestone amount cannot exceed the goal target.');
      return;
    }
    Navigator.pop(
      context,
      _MilestoneInput(
        title: title,
        targetAmountMinor: minor,
        targetDate: _targetDate,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add milestone'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _title,
              maxLength: 100,
              decoration: const InputDecoration(
                labelText: 'Milestone name',
                hintText: 'e.g. First 25% saved',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amount,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Checkpoint amount (${widget.currency})',
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _pickDate,
              icon: const Icon(Icons.calendar_month_outlined),
              label: Text(_targetDate == null
                  ? 'Target date (optional)'
                  : DateFormat('d MMM yyyy').format(_targetDate!)),
            ),
            if (_targetDate != null)
              TextButton(
                onPressed: () => setState(() => _targetDate = null),
                child: const Text('Clear date'),
              ),
            if (_validationError != null) ...[
              const SizedBox(height: 8),
              Text(_validationError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Add milestone')),
      ],
    );
  }
}
