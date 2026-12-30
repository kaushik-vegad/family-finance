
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

/// Whole rupees unless there are paise: ₹8,000, ₹649.50.
String _moneyShort(int minor, String currency) {
  final value = minor / 100;
  try {
    return moneyFormat(currency, decimalDigits: minor % 100 == 0 ? 0 : 2)
        .format(value);
  } catch (_) {
    return _money(minor, currency);
  }
}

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
    final list = await _categoryService.quick(widget.householdId,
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
        dueDate: item.nextDueDate,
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
    bool? deleted;
    await _run(
      () async {
        deleted = await _service.delete(item.id);
      },
      failure: 'Could not delete',
    );
    if (!mounted || deleted == null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(deleted!
            ? 'Deleted.'
            : 'It has payments in its history, so it was stopped instead. '
                'Those entries stay.')));
  }

  // -- Build ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: _canEdit && !_loading && _error == null
          ? FloatingActionButton(
              onPressed: _busy ? null : _add,
              tooltip: 'Add recurring',
              shape: const CircleBorder(),
              child: const Icon(Icons.add, size: 28),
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
    final fortnight = today.add(const Duration(days: 14));
    final soon =
        upcoming.where((r) => !r.nextDueDate.isAfter(fortnight)).toList();
    final later =
        upcoming.where((r) => r.nextDueDate.isAfter(fortnight)).toList();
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
                const SizedBox(height: 12),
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
                        if (key != 'other' || (counts[key] ?? 0) > 0)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text(key == 'all'
                                  ? '$label ${_items.length}'
                                  : (counts[key] ?? 0) == 0
                                      ? label
                                      : '$label ${counts[key]}'),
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
              if (_items.isNotEmpty && shown.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text('Nothing under this one.',
                      style: TextStyle(color: AppColors.inkSoft)),
                ),
              if (due.isNotEmpty || soon.isNotEmpty || later.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: _group([
                    if (due.isNotEmpty) ('Due now', due, true),
                    if (soon.isNotEmpty) ('This week and next', soon, false),
                    if (later.isNotEmpty) ('Later', later, false),
                  ]),
                ),
              if (stopped.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: _group([('Stopped or finished', stopped, false)]),
                ),
              if (_items.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
                  child: Text(
                    'Auto posts on the day. Ask me waits for you to check '
                    'the amount first. Either is skipped if the account is '
                    'short, and you are told.',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                  ),
                ),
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
                child: Text(_moneyShort(minor, currency),
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 17,
                        color: color,
                        fontFeatures: const [FontFeature.tabularFigures()])),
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

  /// One white card with titled parts, rows split by thin lines.
  Widget _group(List<(String, List<RecurringTransaction>, bool)> parts) {
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (i, (title, items, due)) in parts.indexed) ...[
            Padding(
              padding: EdgeInsets.fromLTRB(0, i == 0 ? 10 : 14, 8, 2),
              child: Text(title,
                  style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                      color: due ? Colors.orange.shade900 : AppColors.ink)),
            ),
            for (final (j, item) in items.indexed) ...[
              if (j > 0)
                const Divider(height: 1, thickness: 1, color: Color(0xFFF0EFFA)),
              _tile(item, due: due),
            ],
          ],
        ],
      ),
    );
  }

  /// "Today", "Tomorrow", "5 Jan", or "5 Jan 2028" when not this year.
  String _when(DateTime date) {
    final days = date.difference(_today).inDays;
    if (days == 0) return 'Today';
    if (days == 1) return 'Tomorrow';
    if (days == -1) return 'Yesterday';
    return DateFormat(date.year == _today.year ? 'd MMM' : 'd MMM yyyy')
        .format(date);
  }

  /// Icon and colours for a row, by what kind of payment it is.
  (IconData, Color, Color) _look(RecurringTransaction item) {
    if (item.type == 'income') {
      return (Icons.south_west_rounded, const Color(0xFFDCFCE7),
          const Color(0xFF15803D));
    }
    final to = _accountTypes[item.transferAccountId];
    if (to == 'investment') {
      return (Icons.trending_up_rounded, const Color(0xFFDCFCE7),
          const Color(0xFF15803D));
    }
    if (to == 'loan' || to == 'credit_card') {
      return (Icons.request_quote_outlined, const Color(0xFFFCE7F3),
          const Color(0xFFBE185D));
    }
    if (item.type == 'transfer') {
      return (Icons.swap_horiz_rounded, const Color(0xFFE0F2FE),
          const Color(0xFF0369A1));
    }
    return switch (_kindOf(item)) {
      'emis' => (Icons.request_quote_outlined, const Color(0xFFFCE7F3),
          const Color(0xFFBE185D)),
      'subscriptions' => (Icons.play_circle_outline_rounded,
          const Color(0xFFF3EEFF), AppColors.violet),
      'bills' => (Icons.bolt_rounded, const Color(0xFFFEF3C7),
          const Color(0xFFB45309)),
      _ => (Icons.north_east_rounded, const Color(0xFFFCE7F3),
          const Color(0xFFBE185D)),
    };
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

  /// Edit, skip, stop or delete, from a tap on the row.
  Future<void> _actions(RecurringTransaction item) async {
    if (!_canEdit || _busy) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (sheetContext) {
        Widget option(String value, IconData icon, String label,
                {Color? color}) =>
            ListTile(
              leading: Icon(icon, color: color),
              title: Text(label,
                  style: TextStyle(
                      color: color, fontWeight: FontWeight.w600)),
              onTap: () => Navigator.of(sheetContext).pop(value),
            );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
              child: Text(
                  item.type == 'transfer' &&
                          (item.description ?? '').isEmpty
                      ? 'Transfer'
                      : _title(item),
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 17)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(item.scheduleLabel,
                  style: TextStyle(color: AppColors.inkSoft)),
            ),
            option('edit', Icons.edit_outlined, 'Edit'),
            if (item.isActive)
              option('skip', Icons.skip_next_outlined, 'Skip next one'),
            option('toggle',
                item.isActive ? Icons.pause_circle_outline : Icons.play_circle_outline,
                item.isActive ? 'Stop' : 'Resume'),
            option('delete', Icons.delete_outline, 'Delete',
                color: AppColors.negative),
            const SizedBox(height: 8),
          ],
        );
      },
    );
    switch (picked) {
      case 'edit':
        await _edit(item);
      case 'skip':
        await _skip(item);
      case 'toggle':
        await _toggleActive(item);
      case 'delete':
        await _delete(item);
    }
  }

  String _title(RecurringTransaction item) {
    final note = item.description?.trim() ?? '';
    if (item.type == 'transfer') {
      if (note.isNotEmpty) return note;
      final to = _accountNames[item.transferAccountId];
      return to == null ? 'Transfer' : 'To $to';
    }
    return note.isNotEmpty ? note : item.category;
  }

  Widget _tile(RecurringTransaction item, {bool due = false}) {
    final names = _accountNames;
    final account = names[item.accountId] ?? 'Account';
    final target =
        item.transferAccountId == null ? null : names[item.transferAccountId];
    final isIncome = item.type == 'income';
    final where = target != null
        ? '$account → $target'
        : (isIncome ? 'into $account' : account);
    final when = item.isFinished
        ? 'Finished${item.endDate == null ? '' : ' ${_date(item.endDate!)}'}'
        : !item.isActive
            ? item.scheduleLabel
            : _when(item.nextDueDate);
    final (icon, iconBackground, iconColor) = _look(item);
    final pill = item.isFinished
        ? _pill('Finished', const Color(0xFFF1F0F7), AppColors.inkSoft)
        : !item.isActive
            ? _pill('Paused', const Color(0xFFF1F0F7), AppColors.inkSoft)
            : item.autoPost
                ? _pill('Auto', const Color(0xFFDCFCE7), const Color(0xFF15803D))
                : _pill('Ask me', const Color(0xFFFEF3C7),
                    const Color(0xFFB45309));

    return InkWell(
      onTap: _canEdit ? () => _actions(item) : null,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 10, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: iconBackground,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(icon, color: iconColor, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_title(item),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w600, fontSize: 14.5)),
                      Text('$when · $where',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: AppColors.inkSoft, fontSize: 12.5)),
                      const SizedBox(height: 4),
                      pill,
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${isIncome ? '+' : ''}'
                  '${_moneyShort(item.amountMinor, item.currencyCode)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14.5,
                    color: isIncome ? AppColors.positive : AppColors.ink,
                  ),
                ),
              ],
            ),
            if (due && _canEdit)
              Padding(
                padding: const EdgeInsets.only(top: 8, left: 52),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton(
                      onPressed: _busy ? null : () => _confirm(item),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        tapTargetSize: MaterialTapTargetSize.padded,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: Text(item.autoPost ? 'Post now' : 'Enter amount'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => _skip(item),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        tapTargetSize: MaterialTapTargetSize.padded,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('Skip'),
                    ),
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
