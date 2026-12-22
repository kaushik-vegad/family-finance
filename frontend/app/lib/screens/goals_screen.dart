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

  /// Whether goals can have an investment linked (the column exists).
  bool _canLinkInvestment = false;

  /// Bumped after each load, so an open goal sheet shows fresh figures.
  final ValueNotifier<int> _changes = ValueNotifier<int>(0);

  @override
  void dispose() {
    _changes.dispose();
    super.dispose();
  }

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

  /// Saved so far. With an investment linked, its value now counts, in
  /// place of what was put into it through this goal.
  int _savedOf(Map<String, dynamic> goal) {
    final base = (goal['current_amount_minor'] as num?)?.toInt() ?? 0;
    final linked = goal['investment_account_id']?.toString();
    if (linked == null) return base;
    final account = _accountById(linked);
    if (account == null) return base;
    final goalId = goal['id']?.toString();
    var putIn = 0;
    for (final c in _contributions) {
      if (c['goal_id']?.toString() == goalId &&
          c['account_id']?.toString() == linked) {
        putIn += (c['amount_minor'] as num?)?.toInt() ?? 0;
      }
    }
    final worth = (account['current_balance_minor'] as num?)?.toInt() ?? 0;
    return base - putIn + worth;
  }

  Map<String, dynamic>? _accountById(String? id) {
    if (id == null) return null;
    for (final a in widget.accounts) {
      if (a['id']?.toString() == id) return a;
    }
    return null;
  }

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

  double _progressOf(Map<String, dynamic> goal) {
    final target = _targetOf(goal);
    if (target <= 0) return 0;
    return (_savedOf(goal) / target).clamp(0.0, 1.0).toDouble();
  }

  String _money(int minor, {String? currency}) {
    final code = currency ?? _selectedCurrency;
    final value = minor / 100;
    try {
      return moneyFormat(code, decimalDigits: minor % 100 == 0 ? 0 : 2)
          .format(value);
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
      Future<List<Map<String, dynamic>>> goalsWith(String extra) async =>
          List<Map<String, dynamic>>.from(await _client
              .from('savings_goals')
              .select(
                'id, household_id, name, description, target_amount_minor, '
                'current_amount_minor, currency_code, target_date, status, '
                'created_by, created_at, updated_at, plan_scope, '
                'owner_user_id$extra',
              )
              .eq('household_id', widget.householdId)
              .order('created_at', ascending: false)
              .limit(500));
      List<Map<String, dynamic>> goalRows;
      var canLink = true;
      try {
        goalRows = await goalsWith(', investment_account_id');
      } on PostgrestException {
        // Before the database update: no investment on goals.
        goalRows = await goalsWith('');
        canLink = false;
      }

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
        _canLinkInvestment = canLink;
        _loading = false;
      });
      _changes.value++;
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
    final currency = goal['currency_code']?.toString() ?? _selectedCurrency;
    final target = _targetOf(goal);
    final date = goal['target_date'] == null
        ? ''
        : ' · by ${_monthYear(goal['target_date'])}';
    final kept = _keptParts(goal, currency);
    final result = await showModalBottomSheet<_ContributionInput>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (_) => _ContributionDialog(
        currency: currency,
        goalName: goal['name']?.toString() ?? 'Goal',
        accounts: widget.accounts,
        summary: '${_money(_savedOf(goal), currency: currency)} of '
            '${_money(target, currency: currency)}$date',
        keptIn: kept,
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

  /// "Mar 2027".
  String _monthYear(Object? raw) {
    final date = DateTime.tryParse(raw?.toString() ?? '');
    return date == null ? '' : DateFormat('MMM yyyy').format(date);
  }

  /// Where a goal's money is, as pieces for one line: "Cash ₹20,000",
  /// "ICICI ₹30,000", or one account it is set aside in.
  List<(String, int, String)> _keptParts(
      Map<String, dynamic> goal, String currency) {
    final byAccount = <String, int>{};
    final methodOf = <String, String>{};
    for (final c in _contributionsFor(goal['id']?.toString() ?? '')) {
      final id = c['account_id']?.toString();
      if (id == null) continue;
      byAccount[id] =
          (byAccount[id] ?? 0) + ((c['amount_minor'] as num?)?.toInt() ?? 0);
      methodOf[id] = c['method']?.toString() ?? '';
    }
    return [
      for (final e in byAccount.entries)
        (
          _accountById(e.key)?['name']?.toString() ?? 'An account',
          e.value,
          methodOf[e.key] ?? ''
        ),
    ];
  }

  /// On track, behind, done or paused: saved so far against where it
  /// should be by now, from the day the goal began to its target date.
  (String, Color, Color) _pace(Map<String, dynamic> goal) {
    const green = (Color(0xFFDCFCE7), Color(0xFF15803D));
    const amber = (Color(0xFFFEF3C7), Color(0xFFB45309));
    if (goal['status'] == 'paused') {
      return ('Paused', const Color(0xFFF1F0F7), AppColors.inkSoft);
    }
    final target = _targetOf(goal);
    final saved = _savedOf(goal);
    if (target > 0 && saved >= target) return ('Done', green.$1, green.$2);
    final end = DateTime.tryParse(goal['target_date']?.toString() ?? '');
    if (end == null) {
      return ('Active', const Color(0xFFF3EEFF), AppColors.violet);
    }
    final start = DateTime.tryParse(goal['created_at']?.toString() ?? '') ??
        DateTime.now();
    final now = DateTime.now();
    final total = end.difference(start).inDays;
    if (total <= 0 || !now.isBefore(end)) {
      return ('Behind', amber.$1, amber.$2);
    }
    final expected = target * now.difference(start).inDays / total;
    return saved >= expected * 0.9
        ? ('On track', green.$1, green.$2)
        : ('Behind', amber.$1, amber.$2);
  }

  /// What is still needed each month to reach the target on time.
  int? _perMonth(Map<String, dynamic> goal) {
    final end = DateTime.tryParse(goal['target_date']?.toString() ?? '');
    final left = _targetOf(goal) - _savedOf(goal);
    if (end == null || left <= 0) return null;
    final now = DateTime.now();
    var months = (end.year - now.year) * 12 + end.month - now.month;
    if (months < 1) months = 1;
    return (left / months).ceil();
  }

  /// The line under a goal's name.
  String _goalLine(Map<String, dynamic> goal, String currency) {
    final parts = <String>[];
    final linked = _accountById(goal['investment_account_id']?.toString());
    final kept = _keptParts(goal, currency);
    if (linked != null) {
      parts.add('SIP into ${linked['name']} · worth now');
    } else if (kept.length == 1 && kept.first.$3 == 'set_aside') {
      parts.add('Set aside in ${kept.first.$1}');
    } else if (kept.isNotEmpty) {
      parts.add([
        for (final k in kept.take(2)) '${k.$1} ${_money(k.$2, currency: currency)}'
      ].join(' + '));
    }
    final (pace, _, _) = _pace(goal);
    final need = _perMonth(goal);
    if (pace == 'Behind' && need != null) {
      parts.add('needs ${_money(need, currency: currency)} a month');
    } else if (goal['target_date'] != null && pace != 'Done') {
      parts.add('by ${_monthYear(goal['target_date'])}');
    }
    if (parts.isEmpty) {
      final note = goal['description']?.toString().trim() ?? '';
      if (note.isNotEmpty) parts.add(note);
    }
    return parts.join(' · ');
  }

  Widget _pill(String text, Color background, Color foreground) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(text,
            style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: foreground)),
      );

  Widget _goalCard(Map<String, dynamic> goal) {
    final currency = goal['currency_code']?.toString() ?? _selectedCurrency;
    final target = _targetOf(goal);
    final saved = _savedOf(goal);
    final percent = target <= 0 ? 0 : (saved * 100 / target).floor();
    final (pace, paceBackground, paceColor) = _pace(goal);
    final isPaused = goal['status'] == 'paused';
    final line = _goalLine(goal, currency);
    Widget small(String label, VoidCallback onTap, {bool primary = false}) =>
        primary
            ? FilledButton(
                onPressed: onTap,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  textStyle: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 13),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                child: Text(label),
              )
            : OutlinedButton(
                onPressed: onTap,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  foregroundColor: AppColors.ink,
                  side: const BorderSide(color: Color(0xFFD9D6F3)),
                  textStyle: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 13),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                child: Text(label),
              );

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          boxShadow: appCardShadow,
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _openGoal(goal),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(goal['name']?.toString() ?? 'Savings goal',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15)),
                            if (line.isNotEmpty)
                              Text(line,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: AppColors.inkSoft,
                                      fontSize: 12.5)),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      _pill(pace, paceBackground, paceColor),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(_money(saved, currency: currency),
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 17)),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text('of ${_money(target, currency: currency)}',
                            style: const TextStyle(
                                color: AppColors.inkSoft, fontSize: 12.5)),
                      ),
                      Text('$percent%',
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 13)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: _progressOf(goal),
                      minHeight: 8,
                      color: pace == 'Behind'
                          ? const Color(0xFFD97706)
                          : pace == 'Done' || pace == 'On track'
                              ? AppColors.positive
                              : AppColors.violet,
                      backgroundColor: const Color(0xFFF0EFFA),
                    ),
                  ),
                  if (_canWrite) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (!isPaused)
                          small('Add money', () => _addContribution(goal),
                              primary: true),
                        if (_canLinkInvestment)
                          small(
                              goal['investment_account_id'] == null
                                  ? 'Link SIP'
                                  : 'Change SIP',
                              () => _linkInvestment(goal)),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Pick an investment whose value counts towards the goal, or none.
  Future<void> _linkInvestment(Map<String, dynamic> goal) async {
    final currency = goal['currency_code']?.toString() ?? _selectedCurrency;
    final investments = [
      for (final a in widget.accounts)
        if (a['account_type'] == 'investment' &&
            (a['currency_code'] ?? currency) == currency)
          a,
    ];
    final current = goal['investment_account_id']?.toString();
    final picked = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text('Link an investment · ${goal['name'] ?? 'Goal'}',
                style: const TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 18)),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              'Its value now counts towards this goal, as it grows. Money '
              'you add to it through the goal is not counted twice.',
              style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
            ),
          ),
          if (investments.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: Text('No investment yet. Add one under Investments, '
                  'with its SIP, then link it here.'),
            ),
          for (final a in investments)
            ListTile(
              leading: Icon(
                a['id'].toString() == current
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                color: a['id'].toString() == current
                    ? AppColors.violet
                    : AppColors.inkSoft,
              ),
              title: Text(a['name']?.toString() ?? 'Investment',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('Worth ${_money(
                  (a['current_balance_minor'] as num?)?.toInt() ?? 0,
                  currency: currency)} now'),
              onTap: () => Navigator.of(sheetContext).pop(a['id'].toString()),
            ),
          if (current != null)
            ListTile(
              leading: const Icon(Icons.link_off_rounded,
                  color: AppColors.negative),
              title: const Text('Unlink',
                  style: TextStyle(
                      color: AppColors.negative,
                      fontWeight: FontWeight.w600)),
              onTap: () => Navigator.of(sheetContext).pop(''),
            ),
          const SizedBox(height: 12),
        ],
      ),
    );
    if (picked == null || picked == (current ?? '')) return;
    try {
      await _client.rpc('set_goal_investment', params: {
        'p_goal_id': goal['id'],
        'p_account_id': picked.isEmpty ? null : picked,
      });
      _show(picked.isEmpty
          ? 'Unlinked.'
          : 'Linked. Its value now counts towards the goal.');
      await _loadData();
    } on PostgrestException catch (error) {
      final missing = error.code == 'PGRST202' ||
          error.message.contains('set_goal_investment');
      _show(missing
          ? 'Linking an investment needs the latest database update '
              '(link goal investment).'
          : error.message);
    } catch (error) {
      _show('Could not link: $error');
    }
  }

  /// The goal's own page: figures, where the money is, milestones,
  /// history, and edit, pause or delete.
  Future<void> _openGoal(Map<String, dynamic> start) async {
    final goalId = start['id']?.toString() ?? '';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.background,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (sheetContext) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        maxChildSize: 0.95,
        minChildSize: 0.4,
        builder: (context, controller) => ValueListenableBuilder<int>(
          valueListenable: _changes,
          builder: (context, _, __) {
            final goal = _goals
                    .where((g) => g['id']?.toString() == goalId)
                    .firstOrNull ??
                start;
            return _goalDetails(goal, controller, sheetContext);
          },
        ),
      ),
    );
  }

  Widget _goalDetails(Map<String, dynamic> goal, ScrollController controller,
      BuildContext sheetContext) {
    final goalId = goal['id']?.toString() ?? '';
    final currency = goal['currency_code']?.toString() ?? _selectedCurrency;
    final target = _targetOf(goal);
    final saved = _savedOf(goal);
    final remaining = target > saved ? target - saved : 0;
    final milestones = _milestonesFor(goalId);
    final contributions = _contributionsFor(goalId);
    final isPaused = goal['status'] == 'paused';
    final (pace, paceBackground, paceColor) = _pace(goal);
    final need = _perMonth(goal);
    final kept = _keptIn(contributions, currency);
    final linked = _accountById(goal['investment_account_id']?.toString());

    void close(VoidCallback then) {
      Navigator.of(sheetContext).pop();
      then();
    }

    Widget fact(String label, String value, {Color? color}) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 12)),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value,
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: color ?? AppColors.ink)),
              ),
            ],
          ),
        );

    return ListView(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(goal['name']?.toString() ?? 'Savings goal',
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 22)),
            ),
            _pill(pace, paceBackground, paceColor),
          ],
        ),
        if ((goal['description']?.toString() ?? '').trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(goal['description'].toString(),
                style: const TextStyle(color: AppColors.inkSoft)),
          ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            gradient: AppGradients.heroSoft,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  fact('Saved', _money(saved, currency: currency),
                      color: _successColor),
                  fact('Target', _money(target, currency: currency)),
                  fact(
                      saved > target ? 'Above target' : 'Still needed',
                      _money(saved > target ? saved - target : remaining,
                          currency: currency)),
                ],
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: _progressOf(goal),
                  minHeight: 8,
                  color: AppColors.positive,
                  backgroundColor: Colors.white,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                [
                  if (goal['target_date'] != null)
                    'By ${_dateLabel(goal['target_date'])}',
                  if (need != null)
                    '${_money(need, currency: currency)} a month to get there',
                ].join(' · '),
                style: const TextStyle(fontSize: 12.5),
              ),
            ],
          ),
        ),
        if (linked != null || kept.isNotEmpty) ...[
          const SizedBox(height: 12),
          SoftCard(
            padding: const EdgeInsets.all(14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.account_balance_wallet_outlined,
                    size: 18, color: AppColors.violet),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    [
                      if (linked != null)
                        'Counts ${linked['name']}, worth '
                            '${_money((linked['current_balance_minor'] as num?)?.toInt() ?? 0, currency: currency)} now',
                      if (kept.isNotEmpty) 'Kept in $kept',
                    ].join('\n'),
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (_canWrite) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!isPaused)
                FilledButton.icon(
                  onPressed: () => close(() => _addContribution(goal)),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add money'),
                ),
              if (_canLinkInvestment)
                OutlinedButton.icon(
                  onPressed: () => close(() => _linkInvestment(goal)),
                  icon: const Icon(Icons.link_rounded, size: 18),
                  label: Text(linked == null ? 'Link SIP' : 'Change SIP'),
                ),
              OutlinedButton.icon(
                onPressed: () => close(() => _addMilestone(goal)),
                icon: const Icon(Icons.flag_outlined, size: 18),
                label: const Text('Add milestone'),
              ),
              OutlinedButton.icon(
                onPressed: () =>
                    close(() => _openGoalDialog(existing: goal)),
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('Edit'),
              ),
              if (pace != 'Done')
                OutlinedButton.icon(
                  onPressed: () => close(() => _togglePause(goal)),
                  icon: Icon(
                      isPaused
                          ? Icons.play_arrow_rounded
                          : Icons.pause_rounded,
                      size: 18),
                  label: Text(isPaused ? 'Resume' : 'Pause'),
                ),
              if (_canDeleteGoal(goal))
                OutlinedButton.icon(
                  onPressed: () => close(() => _deleteGoal(goal)),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.negative),
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: const Text('Delete'),
                ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        SoftCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Milestones (${milestones.length})',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              if (milestones.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    'No milestones yet. Add checkpoints to break this goal '
                    'into steps.',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                  ),
                )
              else
                for (final m in milestones)
                  _milestoneTile(m, saved: saved, currency: currency),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SoftCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('History (${contributions.length})',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              if (contributions.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text('Nothing added yet.',
                      style:
                          TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
                ),
              for (final row in contributions.take(30))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const CircleAvatar(
                    radius: 15,
                    backgroundColor: Color(0xFFE7F5EE),
                    child:
                        Icon(Icons.south_west, size: 15, color: _successColor),
                  ),
                  title: Text(
                    _money((row['amount_minor'] as num?)?.toInt() ?? 0,
                        currency: currency),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text([
                    _dateLabel(row['contribution_date']),
                    if (_accountById(row['account_id']?.toString()) != null)
                      _accountById(row['account_id']?.toString())!['name']
                          .toString(),
                    if ((row['note']?.toString() ?? '').isNotEmpty)
                      row['note'].toString(),
                  ].join(' · ')),
                ),
            ],
          ),
        ),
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

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: _canWrite
          ? FloatingActionButton(
              onPressed: () => _openGoalDialog(),
              tooltip: 'Add goal',
              shape: const CircleBorder(),
              child: const Icon(Icons.add, size: 28),
            )
          : null,
      body: RefreshIndicator(
      onRefresh: _loadData,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1220),
          child: ListView(
            key: const PageStorageKey<String>('goals-page-list'),
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            children: [
              const ScreenTitle(
                  title: 'Goals', subtitle: 'Save towards what matters.'),
              const SizedBox(height: 14),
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
              const SizedBox(height: 12),
              if (widget.workspaceType == 'family')
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      for (final (key, label) in const [
                        ('personal', 'Personal'),
                        ('family', 'Family'),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(label),
                            selected: _planScope == key,
                            showCheckmark: false,
                            selectedColor: AppColors.violet,
                            labelStyle: TextStyle(
                              color: _planScope == key
                                  ? Colors.white
                                  : AppColors.ink,
                              fontWeight: FontWeight.w600,
                            ),
                            onSelected: (_) =>
                                setState(() => _planScope = key),
                          ),
                        ),
                    ],
                  ),
                ),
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
                SoftCard(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 18),
                    child: Column(
                      children: [
                        const Icon(Icons.savings_outlined,
                            size: 42, color: Colors.grey),
                        const SizedBox(height: 12),
                        const Text(
                          'No goals yet',
                          style: TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 16),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          _canWrite
                              ? 'An emergency fund, a trip, a car. Keep the '
                                  'money in any account, or link a SIP.'
                              : 'A household member can create a savings goal.',
                          style: TextStyle(color: AppColors.inkSoft),
                          textAlign: TextAlign.center,
                        ),
                        if (_canWrite) ...[
                          const SizedBox(height: 14),
                          OutlinedButton.icon(
                            onPressed: () => _openGoalDialog(),
                            icon: const Icon(Icons.add),
                            label: const Text('Add a goal'),
                          ),
                        ],
                      ],
                    ),
                  ),
                )
              else
                ...goals.map(_goalCard),
              if (goals.isNotEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                    'Tap a goal for milestones, history, edit or pause.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                  ),
                ),
            ],
          ),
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
    this.summary = '',
    this.keptIn = const [],
  });

  final String currency;
  final String goalName;
  final List<Map<String, dynamic>> accounts;

  /// "₹50,000 of ₹1,50,000 · by Oct 2027".
  final String summary;

  /// Where the goal's money already is: account name, amount, method.
  final List<(String, int, String)> keptIn;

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
            'Not enough in ${from!['name']}: it has ${_fmt(balance)}.');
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

  String _fmt(int minor) {
    try {
      return moneyFormat(widget.currency,
              decimalDigits: minor % 100 == 0 ? 0 : 2)
          .format(minor / 100);
    } catch (_) {
      return '${widget.currency} ${(minor / 100).toStringAsFixed(2)}';
    }
  }

  int? get _typed {
    final v = double.tryParse(_amount.text.trim().replaceAll(',', ''));
    if (v == null || !v.isFinite || v <= 0) return null;
    return (v * 100).round();
  }

  @override
  Widget build(BuildContext context) {
    final sources = _sources;
    final targets = _targets;
    final from = _sources.where((a) => a['id'].toString() == _from).firstOrNull;
    final available = (from?['current_balance_minor'] as num?)?.toInt();
    final typed = _typed;
    return Padding(
      padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Add money · ${widget.goalName}',
                style: const TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 18)),
            if (widget.summary.isNotEmpty)
              Text(widget.summary,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 13)),
            const SizedBox(height: 14),
            TextField(
              controller: _amount,
              autofocus: true,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() => _validationError = null),
              style:
                  const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              decoration: InputDecoration(
                labelText: 'Amount',
                prefixText: currencySymbol(widget.currency),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              initialValue: _from,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'From',
                helperText: available == null
                    ? null
                    : '${_fmt(available)} available',
              ),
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
              _choice('set_aside', 'Keep it',
                  'Set aside in ${_nameOf(_from)}. Stays in the account, no '
                      'transfer. No longer counted as spendable.'),
              _choice('moved', 'Move to another account',
                  'Recorded as a transfer, e.g. to a savings account or '
                      'Cash.'),
              _choice('invested', 'Put into an investment',
                  'A transfer into a fund or FD. The goal counts its value '
                      'now.'),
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
            if (widget.keptIn.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF7F3FF),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  '${widget.goalName} is kept in: '
                  '${[for (final k in widget.keptIn) '${k.$1} ${_fmt(k.$2)}'].join(' · ')}'
                  '. Any mix is fine: cash, bank, wallet, or a SIP.',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _note,
                    maxLength: 500,
                    decoration: const InputDecoration(
                        labelText: 'Note (optional)', counterText: ''),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _pickDate,
                  icon: const Icon(Icons.calendar_today_outlined, size: 16),
                  label: Text(DateFormat('d MMM').format(_date)),
                ),
              ],
            ),
            if (_validationError != null) ...[
              const SizedBox(height: 8),
              Text(_validationError!,
                  style:
                      TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 16),
            SizedBox(
              height: 50,
              child: FilledButton(
                onPressed: _save,
                style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16))),
                child: Text(typed == null ? 'Add money' : 'Add ${_fmt(typed)}'),
              ),
            ),
          ],
        ),
      ),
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
