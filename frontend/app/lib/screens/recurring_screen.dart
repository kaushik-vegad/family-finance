import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/credit_card_statement.dart'
    show minorToInputText, parseMinorUnits;
import '../models/finance_category.dart';
import '../models/recurring_transaction.dart';
import '../services/category_service.dart';
import '../widgets/category_field.dart';
import '../services/recurring_transaction_service.dart';
import '../widgets/skeleton.dart';

String _money(int minor, String currency) {
  final value = minor / 100;
  try {
    return moneyFormat(currency, decimalDigits: 2)
        .format(value);
  } catch (_) {
    return '$currency ${value.toStringAsFixed(2)}';
  }
}

String _date(DateTime value) => DateFormat('d MMM yyyy').format(value);

/// Recurring transactions for one workspace: rent, EMIs, SIPs, subscriptions,
/// salary and bills. Automatic items are posted when the app is opened; items
/// set to "ask me" wait here for a tap.
class RecurringScreen extends StatefulWidget {
  const RecurringScreen({
    super.key,
    required this.householdId,
    required this.accounts,
    required this.role,
    required this.onChanged,
  });

  final String householdId;
  final List<Map<String, dynamic>> accounts;
  final String role;

  /// Called after something was posted, so balances elsewhere can refresh.
  final Future<void> Function() onChanged;

  @override
  State<RecurringScreen> createState() => _RecurringScreenState();
}

class _RecurringScreenState extends State<RecurringScreen> {
  final RecurringTransactionService _service = RecurringTransactionService();

  final CategoryService _categoryService = CategoryService();
  List<FinanceCategory> _categories = [];
  List<RecurringTransaction> _items = [];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  bool get _canEdit => widget.role != 'viewer';

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  Map<String, String> get _accountTypes => {
        for (final account in widget.accounts)
          account['id'].toString(): account['account_type']?.toString() ?? '',
      };

  Map<String, String> get _accountNames => {
        for (final account in widget.accounts)
          account['id'].toString(): account['name']?.toString() ?? 'Account',
      };

  @override
  void initState() {
    super.initState();
    _load();
    _loadCategories();
  }

  Future<void> _loadCategories() async {
    final list = await _categoryService.loadOrSeed(widget.householdId,
        canWrite: _canEdit);
    if (mounted) setState(() => _categories = list);
  }

  @override
  void didUpdateWidget(covariant RecurringScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.householdId != widget.householdId) {
      _load();
      _loadCategories();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = _items.isEmpty;
      _error = null;
    });
    try {
      final items = await _service.load(widget.householdId);
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = RecurringTransactionService.describeError(error);
        _loading = false;
      });
    }
  }

  void _message(String text) {
    if (!mounted) return;
    if (text.startsWith('Could not')) {
      showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Something went wrong'),
          content: SelectableText(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(
    Future<void> Function() action, {
    required String failure,
    String? success,
    bool postedSomething = false,
  }) async {
    setState(() => _busy = true);
    try {
      await action();
      if (success != null) _message(success);
      await _load();
      if (postedSomething) await widget.onChanged();
    } catch (error) {
      _message('$failure: ${RecurringTransactionService.describeError(error)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // -- Actions --------------------------------------------------------------

  Future<void> _add() async {
    final result = await showDialog<RecurringFormResult>(
      context: context,
      builder: (_) => RecurringFormDialog(
        accounts: widget.accounts,
        householdId: widget.householdId,
        categories: _categories,
        canCreate: _canEdit,
      ),
    );
    if (result == null) return;
    await _run(
      () => _service.create(
        householdId: widget.householdId,
        type: result.type,
        accountId: result.accountId,
        transferAccountId: result.transferAccountId,
        amountMinor: result.amountMinor,
        currencyCode: result.currencyCode,
        category: result.category,
        description: result.description,
        frequency: result.frequency,
        intervalCount: result.intervalCount,
        startDate: result.startDate,
        endDate: result.endDate,
        autoPost: result.autoPost,
      ),
      failure: 'Could not save the recurring transaction',
      success: 'Recurring transaction saved.',
    );
    // If it was due straight away, post it now instead of at the next open.
    if (result.autoPost && !result.startDate.isAfter(_today)) {
      final posted = await _service.postDue(widget.householdId);
      if (posted > 0) {
        _message('Posted $posted transaction${posted == 1 ? '' : 's'}.');
        await _load();
        await widget.onChanged();
      }
    }
  }

  Future<void> _edit(RecurringTransaction item) async {
    final result = await showDialog<RecurringFormResult>(
      context: context,
      builder: (_) => RecurringFormDialog(
        accounts: widget.accounts,
        householdId: widget.householdId,
        categories: _categories,
        canCreate: _canEdit,
        existing: item,
      ),
    );
    if (result == null) return;
    await _run(
      () => _service.update(
        id: item.id,
        amountMinor: result.amountMinor,
        category: result.category,
        description: result.description,
        frequency: result.frequency,
        intervalCount: result.intervalCount,
        endDate: result.endDate,
        autoPost: result.autoPost,
      ),
      failure: 'Could not update the recurring transaction',
      success: 'Recurring transaction updated.',
    );
  }

  Future<void> _confirm(RecurringTransaction item) async {
    final controller =
        TextEditingController(text: minorToInputText(item.amountMinor));
    String? error;
    final amount = await showDialog<int>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Post ${item.category}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Due ${_date(item.nextDueDate)}. Change the amount if this '
                'one is different.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Amount (${item.currencyCode})',
                  errorText: error,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final parsed = parseMinorUnits(controller.text.trim());
                if (parsed == null || parsed <= 0) {
                  setDialogState(
                      () => error = 'Enter an amount greater than zero.');
                  return;
                }
                Navigator.of(dialogContext).pop(parsed);
              },
              child: const Text('Post transaction'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (amount == null) return;
    await _run(
      () => _service.confirm(
        item.id,
        amountMinor: amount == item.amountMinor ? null : amount,
      ),
      failure: 'Could not post the transaction',
      success: 'Transaction posted.',
      postedSomething: true,
    );
  }

  Future<void> _skip(RecurringTransaction item) async {
    await _run(
      () => _service.skip(item.id),
      failure: 'Could not skip this occurrence',
      success: '${_date(item.nextDueDate)} skipped.',
    );
  }

  Future<void> _toggleActive(RecurringTransaction item) async {
    await _run(
      () => _service.setActive(item.id, !item.isActive),
      failure: 'Could not change the recurring transaction',
      success: item.isActive ? 'Stopped.' : 'Resumed.',
    );
  }

  Future<void> _delete(RecurringTransaction item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete this schedule?'),
        content: const Text(
          'Only possible if nothing has been posted or skipped from it yet. '
          'Otherwise, stop it instead. Transactions already posted stay.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(
      () => _service.delete(item.id),
      failure: 'Could not delete',
      success: 'Deleted.',
    );
  }

  // -- Build ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: _canEdit && !_loading && _error == null
          ? FloatingActionButton.extended(
              onPressed: _busy ? null : _add,
              icon: const Icon(Icons.add),
              label: const Text('Add recurring'),
            )
          : null,
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) return const SkeletonPage(SkeletonLayout.cards);
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 40),
              const SizedBox(height: 12),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('Try again')),
            ],
          ),
        ),
      );
    }

    final today = _today;
    final shown = _items.where((r) => _kindOf(r) == _filter || _filter == 'all');
    final due = shown.where((r) => r.isDue(today)).toList();
    final upcoming = shown
        .where((r) => r.isActive && !r.isDue(today))
        .toList()
      ..sort((a, b) => a.nextDueDate.compareTo(b.nextDueDate));
    final stopped = shown.where((r) => !r.isActive).toList();
    final counts = <String, int>{};
    for (final r in _items) {
      counts[_kindOf(r)] = (counts[_kindOf(r)] ?? 0) + 1;
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            children: [
              const ScreenTitle(
                title: 'Recurring',
                subtitle: 'Rent, EMIs, SIPs, bills and salary.',
              ),
              const SizedBox(height: 14),
              if (_items.isNotEmpty) ...[
                _summary(),
                const SizedBox(height: 8),
                Text(
                  'Auto items post on the day. Ask me ones wait for you to '
                  'check the amount. Either is skipped if the account is '
                  'short, and you are told.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final (key, label) in const [
                        ('all', 'All'),
                        ('bills', 'Bills'),
                        ('emis', 'EMIs & SIPs'),
                        ('income', 'Income'),
                        ('subscriptions', 'Subscriptions'),
                        ('other', 'Other'),
                      ])
                        if (key == 'all' || (counts[key] ?? 0) > 0)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text(
                                  '$label ${key == 'all' ? _items.length : counts[key]}'),
                              selected: _filter == key,
                              showCheckmark: false,
                              selectedColor: AppColors.violet,
                              labelStyle: TextStyle(
                                color: _filter == key
                                    ? Colors.white
                                    : AppColors.ink,
                                fontWeight: FontWeight.w600,
                                fontSize: 12.5,
                              ),
                              onSelected: (_) =>
                                  setState(() => _filter = key),
                            ),
                          ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
              ],
              if (_items.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      _canEdit
                          ? 'Nothing here yet. Tap "Add recurring" to set up '
                              'your first one.'
                          : 'Nothing here yet.',
                      style: TextStyle(color: AppColors.ink),
                    ),
                  ),
                ),
              if (due.isNotEmpty) ...[
                _sectionTitle('Due now', due.length),
                for (final item in due) _tile(item, due: true),
              ],
              if (upcoming.isNotEmpty) ...[
                _sectionTitle('Upcoming', upcoming.length),
                for (final item in upcoming) _tile(item),
              ],
              if (stopped.isNotEmpty) ...[
                _sectionTitle('Stopped or finished', stopped.length),
                for (final item in stopped) _tile(item),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _filter = 'all';

  static const _subscriptionWords = [
    'netflix', 'prime', 'hotstar', 'spotify', 'youtube', 'subscription',
    'zee5', 'sonyliv', 'icloud', 'google one', 'apple', 'jiocinema',
  ];
  static const _billWords = [
    'electric', 'power', 'water', 'gas', 'mobile', 'phone', 'internet',
    'broadband', 'wifi', 'dth', 'rent', 'maintenance', 'bill', 'insurance',
  ];

  /// Which chip a schedule belongs under.
  String _kindOf(RecurringTransaction r) {
    if (r.type == 'income') return 'income';
    final text = '${r.category} ${r.description ?? ''}'.toLowerCase();
    if (r.type == 'transfer') {
      final to = _accountTypes[r.transferAccountId];
      if (to == 'loan' || to == 'investment' || to == 'credit_card' ||
          text.contains('sip') || text.contains('emi')) {
        return 'emis';
      }
    }
    if (text.contains('emi') || text.contains('loan')) return 'emis';
    if (_subscriptionWords.any(text.contains)) return 'subscriptions';
    if (_billWords.any(text.contains)) return 'bills';
    return 'other';
  }

  /// Roughly what one schedule adds up to in a month.
  int _monthly(RecurringTransaction item) {
    final every = item.intervalCount <= 0 ? 1 : item.intervalCount;
    return switch (item.frequency) {
      'weekly' => (item.amountMinor * 52 / 12 / every).round(),
      'yearly' => (item.amountMinor / 12 / every).round(),
      _ => (item.amountMinor / every).round(),
    };
  }

  /// Goes out a month, comes in a month, and due in the next seven days.
  Widget _summary() {
    final active = _items.where((r) => r.isActive).toList();
    final currency =
        active.isEmpty ? 'INR' : active.first.currencyCode;
    var out = 0, comesIn = 0, week = 0;
    final weekEnd = _today.add(const Duration(days: 7));
    for (final r in active) {
      if (r.currencyCode != currency) continue;
      if (r.type == 'income') {
        comesIn += _monthly(r);
      } else {
        out += _monthly(r);
        if (!r.nextDueDate.isAfter(weekEnd)) week += r.amountMinor;
      }
    }
    Widget figure(String label, int minor, Color color) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(_money(minor, currency),
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 17,
                        color: color)),
              ),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Row(
        children: [
          figure('Goes out a month', out, AppColors.pinkText),
          figure('Comes in', comesIn, AppColors.positive),
          figure('Next 7 days', week, AppColors.ink),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text, [int? count]) => Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 12, left: 4),
        child: Row(
          children: [
            Text(text,
                style: const TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 18)),
            if (count != null) ...[
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: AppColors.outline),
                ),
                child: Text('$count',
                    style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.inkSoft)),
              ),
            ],
          ],
        ),
      );

  Widget _tile(RecurringTransaction item, {bool due = false}) {
    final names = _accountNames;
    final account = names[item.accountId] ?? 'Account';
    final target =
        item.transferAccountId == null ? null : names[item.transferAccountId];
    final isIncome = item.type == 'income';
    final color = item.type == 'transfer'
        ? AppColors.skyText
        : (isIncome ? AppColors.positive : AppColors.pinkText);
    final icon = item.type == 'transfer'
        ? Icons.swap_horiz_rounded
        : (isIncome ? Icons.south_west_rounded : Icons.north_east_rounded);
    final where =
        target == null ? account : '$account → $target';
    final status = item.isFinished
        ? 'Finished ${item.endDate == null ? '' : _date(item.endDate!)}'
        : (!item.isActive ? 'Stopped' : item.dueLabel(_today));

    final statusColor = due && item.isActive
        ? Colors.orange.shade900
        : (item.isActive ? AppColors.skyText : AppColors.inkSoft);

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: SoftCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: Icon(icon, color: color, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.type == 'transfer' ? 'Transfer' : item.category,
                        style: const TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 16),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${item.scheduleLabel} · $where · '
                        '${!item.isActive ? 'Paused' : item.autoPost ? 'Auto' : 'Ask me'}',
                        style: TextStyle(
                            color: AppColors.inkSoft, fontSize: 12),
                      ),
                      if (item.description != null &&
                          item.description!.isNotEmpty)
                        Text(item.description!,
                            style: TextStyle(
                                color: AppColors.inkSoft, fontSize: 12)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      _money(item.amountMinor, item.currencyCode),
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                          color: color),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 3),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        status,
                        style: TextStyle(
                          color: statusColor,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                if (_canEdit)
                  PopupMenuButton<String>(
                    enabled: !_busy,
                    onSelected: (value) {
                      switch (value) {
                        case 'edit':
                          _edit(item);
                        case 'skip':
                          _skip(item);
                        case 'toggle':
                          _toggleActive(item);
                        case 'delete':
                          _delete(item);
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: 'edit', child: Text('Edit')),
                      if (item.isActive)
                        const PopupMenuItem(
                            value: 'skip', child: Text('Skip next one')),
                      PopupMenuItem(
                          value: 'toggle',
                          child: Text(item.isActive ? 'Stop' : 'Resume')),
                      const PopupMenuItem(
                          value: 'delete', child: Text('Delete')),
                    ],
                  ),
              ],
            ),
            if (due && _canEdit)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy ? null : () => _confirm(item),
                      icon: const Icon(Icons.check, size: 18),
                      label: Text(item.autoPost ? 'Post now' : 'Confirm'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _skip(item),
                      child: const Text('Skip'),
                    ),
                    if (item.autoPost)
                      Text('Posts by itself next time you open the app.',
                          style: TextStyle(
                              color: AppColors.inkSoft, fontSize: 11)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Add / edit dialog
// ---------------------------------------------------------------------------

class RecurringFormResult {
  const RecurringFormResult({
    required this.type,
    required this.accountId,
    required this.transferAccountId,
    required this.amountMinor,
    required this.currencyCode,
    required this.category,
    required this.description,
    required this.frequency,
    required this.intervalCount,
    required this.startDate,
    required this.endDate,
    required this.autoPost,
  });

  final String type;
  final String accountId;
  final String? transferAccountId;
  final int amountMinor;
  final String currencyCode;
  final String category;
  final String? description;
  final String frequency;
  final int intervalCount;
  final DateTime startDate;
  final DateTime? endDate;
  final bool autoPost;
}

class RecurringFormDialog extends StatefulWidget {
  const RecurringFormDialog({
    super.key,
    required this.accounts,
    required this.householdId,
    this.categories = const [],
    this.canCreate = true,
    this.existing,
  });

  final List<Map<String, dynamic>> accounts;
  final String householdId;
  final List<FinanceCategory> categories;
  final bool canCreate;

  /// When set, the dialog edits this schedule. Its accounts, type and start
  /// date are fixed.
  final RecurringTransaction? existing;

  @override
  State<RecurringFormDialog> createState() => _RecurringFormDialogState();
}

class _RecurringFormDialogState extends State<RecurringFormDialog> {
  final _amount = TextEditingController();
  final _category = TextEditingController();
  final _description = TextEditingController();
  final _interval = TextEditingController(text: '1');

  String _type = 'expense';
  String? _accountId;
  String? _targetId;
  String _frequency = 'monthly';
  late DateTime _start;
  DateTime? _end;
  bool _autoPost = true;
  String? _error;

  bool get _editing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _start = DateTime(now.year, now.month, now.day);
    final existing = widget.existing;
    if (existing != null) {
      _type = existing.type;
      _accountId = existing.accountId;
      _targetId = existing.transferAccountId;
      _frequency = existing.frequency;
      _start = existing.startDate;
      _end = existing.endDate;
      _autoPost = existing.autoPost;
      _amount.text = minorToInputText(existing.amountMinor);
      _category.text = existing.category;
      _description.text = existing.description ?? '';
      _interval.text = '${existing.intervalCount}';
    } else if (widget.accounts.isNotEmpty) {
      _accountId = widget.accounts.first['id'].toString();
      _syncTarget();
    }
  }

  @override
  void dispose() {
    _amount.dispose();
    _category.dispose();
    _description.dispose();
    _interval.dispose();
    super.dispose();
  }

  Map<String, dynamic>? get _source {
    for (final account in widget.accounts) {
      if (account['id'].toString() == _accountId) return account;
    }
    return null;
  }

  List<Map<String, dynamic>> get _targets {
    final source = _source;
    if (source == null) return const [];
    return widget.accounts.where((account) {
      return account['id'].toString() != _accountId &&
          account['currency_code'] == source['currency_code'] &&
          account['visibility'] == source['visibility'] &&
          (account['visibility'] == 'shared' ||
              account['owner_user_id'] == source['owner_user_id']);
    }).toList();
  }

  void _syncTarget() {
    final targets = _targets;
    if (!targets.any((a) => a['id'].toString() == _targetId)) {
      _targetId = targets.isEmpty ? null : targets.first['id'].toString();
    }
  }

  String _accountName(String? id) {
    for (final account in widget.accounts) {
      if (account['id'].toString() == id) {
        return account['name']?.toString() ?? 'Account';
      }
    }
    return 'Account';
  }

  Future<void> _pickStart() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: _start,
      firstDate: today.subtract(const Duration(days: 365)),
      lastDate: today.add(const Duration(days: 365 * 2)),
    );
    if (picked != null) setState(() => _start = picked);
  }

  Future<void> _pickEnd() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _end ?? _start,
      firstDate: _start,
      lastDate: _start.add(const Duration(days: 365 * 30)),
    );
    if (picked != null) setState(() => _end = picked);
  }

  void _save() {
    final amount = parseMinorUnits(_amount.text.trim());
    final transfer = _type == 'transfer';
    final interval = int.tryParse(_interval.text.trim());
    String? problem;
    if (_source == null) {
      problem = 'Choose an account.';
    } else if (amount == null || amount <= 0) {
      problem = 'Enter an amount greater than zero, for example 1200 or 1200.50.';
    } else if (transfer && _targetId == null) {
      problem = 'Choose the account to transfer to.';
    } else if (!transfer && _category.text.trim().isEmpty) {
      problem = 'Enter a category, for example Rent.';
    } else if (interval == null || interval < 1 || interval > 52) {
      problem = '"Every" must be a number from 1 to 52.';
    } else if (_end != null && _end!.isBefore(_start)) {
      problem = 'The end date must be on or after the start date.';
    }
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    final source = _source;
    if (source == null || amount == null || interval == null) return;
    Navigator.of(context).pop(RecurringFormResult(
      type: _type,
      accountId: _accountId!,
      transferAccountId: transfer ? _targetId : null,
      amountMinor: amount,
      currencyCode: source['currency_code'].toString(),
      category: transfer ? 'Transfer' : _category.text.trim(),
      description: _description.text.trim(),
      frequency: _frequency,
      intervalCount: interval,
      startDate: _start,
      endDate: _end,
      autoPost: _autoPost,
    ));
  }

  Widget _dropdown<T>({
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?>? onChanged,
  }) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          isExpanded: true,
          value: value,
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final transfer = _type == 'transfer';
    final source = _source;
    return AlertDialog(
      title: Text(_editing ? 'Edit recurring' : 'Add recurring'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_editing) ...[
                Text(
                  '${_type == 'transfer' ? 'Transfer' : (_type == 'income' ? 'Income' : 'Expense')}'
                  ' · ${_accountName(_accountId)}'
                  '${transfer ? ' → ${_accountName(_targetId)}' : ''}'
                  ' · starts ${_date(_start)}',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
              ] else ...[
                _dropdown<String>(
                  label: 'Type',
                  value: _type,
                  items: const [
                    DropdownMenuItem(value: 'expense', child: Text('Expense')),
                    DropdownMenuItem(value: 'income', child: Text('Income')),
                    DropdownMenuItem(
                        value: 'transfer', child: Text('Transfer')),
                  ],
                  onChanged: (value) => setState(() {
                    _type = value ?? 'expense';
                    _syncTarget();
                  }),
                ),
                const SizedBox(height: 12),
                _dropdown<String?>(
                  label: transfer ? 'From account' : 'Account',
                  value: _accountId,
                  items: [
                    for (final account in widget.accounts)
                      DropdownMenuItem(
                        value: account['id'].toString(),
                        child: Text(account['name']?.toString() ?? 'Account'),
                      ),
                  ],
                  onChanged: (value) => setState(() {
                    _accountId = value;
                    _syncTarget();
                  }),
                ),
                if (transfer) ...[
                  const SizedBox(height: 12),
                  _dropdown<String?>(
                    label: 'To account',
                    value: _targetId,
                    items: [
                      for (final account in _targets)
                        DropdownMenuItem(
                          value: account['id'].toString(),
                          child:
                              Text(account['name']?.toString() ?? 'Account'),
                        ),
                    ],
                    onChanged: (value) => setState(() => _targetId = value),
                  ),
                ],
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _amount,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Amount (${source?['currency_code'] ?? ''})',
                ),
              ),
              if (!transfer) ...[
                const SizedBox(height: 12),
                CategoryField(
                  controller: _category,
                  householdId: widget.householdId,
                  categories: widget.categories,
                  kind: _type == 'income' ? 'income' : 'expense',
                  canCreate: widget.canCreate,
                  hint: 'e.g. Rent, Salary, Netflix, SIP',
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _description,
                decoration:
                    const InputDecoration(labelText: 'Note (optional)'),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: _dropdown<String>(
                      label: 'Repeats',
                      value: _frequency,
                      items: const [
                        DropdownMenuItem(
                            value: 'weekly', child: Text('Weekly')),
                        DropdownMenuItem(
                            value: 'monthly', child: Text('Monthly')),
                        DropdownMenuItem(
                            value: 'yearly', child: Text('Yearly')),
                      ],
                      onChanged: (value) =>
                          setState(() => _frequency = value ?? 'monthly'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _interval,
                      keyboardType: TextInputType.number,
                      onTap: () => _interval.selection = TextSelection(
                          baseOffset: 0, extentOffset: _interval.text.length),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: 'Every'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (!_editing)
                InkWell(
                  onTap: _pickStart,
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'First date',
                      suffixIcon:
                          Icon(Icons.calendar_today_outlined, size: 18),
                    ),
                    child: Text(_date(_start)),
                  ),
                ),
              if (!_editing) const SizedBox(height: 12),
              InkWell(
                onTap: _pickEnd,
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: 'End date (optional)',
                    suffixIcon: _end == null
                        ? const Icon(Icons.calendar_today_outlined, size: 18)
                        : IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () => setState(() => _end = null),
                          ),
                  ),
                  child: Text(_end == null ? 'No end date' : _date(_end!)),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '${scheduleDescription(frequency: _frequency, intervalCount: int.tryParse(_interval.text.trim()) ?? 1, startDate: _start)}'
                '${_editing ? '' : ', starting ${_date(_start)}'}',
                style: TextStyle(
                    color: AppColors.ink,
                    fontSize: 12,
                    fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Post automatically'),
                subtitle: Text(
                  _autoPost
                      ? 'Added by itself when due.'
                      : 'Waits for you to confirm each time (good for bills '
                          'that change).',
                  style: const TextStyle(fontSize: 12),
                ),
                value: _autoPost,
                onChanged: (value) => setState(() => _autoPost = value),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                DialogErrorText(_error!),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _save,
          child: Text(_editing ? 'Save changes' : 'Save'),
        ),
      ],
    );
  }
}
