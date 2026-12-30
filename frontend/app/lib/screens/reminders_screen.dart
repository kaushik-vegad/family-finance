import '../services/perf_log.dart';
import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/cash_forecast.dart' show forecastDate;
import '../models/recurring_transaction.dart';
import '../models/reminders.dart';
import '../services/recurring_transaction_service.dart';
import '../services/reminder_alert_service.dart';
import '../services/reminder_service.dart';
import '../services/transaction_queries.dart';
import '../widgets/reminder_alert_card.dart';
import '../widgets/skeleton.dart';

/// Bills, EMIs and recurring payments that need you, with the thing to do
/// on each; then what happened lately.
class RemindersScreen extends StatefulWidget {
  const RemindersScreen({
    super.key,
    required this.householdId,
    required this.accounts,
    this.onPayCard,
    this.onOpenLoans,
    this.onOpenRecurring,
  });

  final String householdId;
  final List<Map<String, dynamic>> accounts;

  /// Pay a card bill: a transfer into [cardId] for [amountMinor].
  final Future<void> Function(String cardId, int amountMinor)? onPayCard;

  /// Open Loans, to record an EMI.
  final VoidCallback? onOpenLoans;

  /// Open Recurring, to post or skip a payment.
  final VoidCallback? onOpenRecurring;

  @override
  State<RemindersScreen> createState() => _RemindersScreenState();
}

/// Something that happened in the last two weeks.
class _Event {
  const _Event({
    required this.when,
    required this.title,
    required this.detail,
    required this.icon,
    required this.background,
    required this.color,
  });

  final DateTime when;
  final String title;
  final String detail;
  final IconData icon;
  final Color background;
  final Color color;
}

class _RemindersScreenState extends State<RemindersScreen> {
  final ReminderService _service = ReminderService();

  static const _laterKey = 'notifications_later';

  /// Reminders within this many days are listed; the first week "needs you".
  static const _windowDays = 30;
  static const _needsYouDays = 7;

  bool _loading = true;
  bool _busy = false;
  String? _error;
  ReminderData? _data;
  List<_Event> _events = const [];

  /// Reminder keys hidden with "Later", and the day they come back.
  Map<String, String> _later = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant RemindersScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.householdId != widget.householdId) _load();
  }

  DateTime get _today => forecastDate(DateTime.now());

  String _day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  Future<void> _load() async {
    setState(() {
      _loading = _data == null;
      _error = null;
    });
    try {
      final data = await _service.load(widget.householdId, widget.accounts);
      final later = await _loadLater();
      if (!mounted) return;
      setState(() {
        _data = data;
        _later = later;
        _loading = false;
      });
      _loadEvents(data.recurring);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load notifications: $error';
        _loading = false;
      });
    }
  }

  /// "Later" choices still in force (they last until tomorrow).
  Future<Map<String, String>> _loadLater() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final today = _day(_today);
      final kept = <String, String>{};
      for (final entry in prefs.getStringList(_laterKey) ?? const <String>[]) {
        final at = entry.lastIndexOf('|');
        if (at <= 0) continue;
        final until = entry.substring(at + 1);
        if (until.compareTo(today) > 0) kept[entry.substring(0, at)] = until;
      }
      return kept;
    } catch (failure) {
      noteProblem('reminders: loadLater', failure);
      return const {};
    }
  }

  Future<void> _hideUntilTomorrow(Reminder r) async {
    final tomorrow = _day(_today.add(const Duration(days: 1)));
    final next = {..._later, r.key: tomorrow};
    setState(() => _later = next);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_laterKey,
          [for (final e in next.entries) '${e.key}|${e.value}']);
    } catch (failure) {
      noteProblem('reminders: hideUntilTomorrow', failure);
      // Only hidden for now if it cannot be remembered.
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('${r.title}: hidden until tomorrow.'),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () async {
          final back = {..._later}..remove(r.key);
          setState(() => _later = back);
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setStringList(_laterKey,
                [for (final e in back.entries) '${e.key}|${e.value}']);
          } catch (failure) {
            noteProblem('reminders: hideUntilTomorrow', failure);
          }
        },
      ),
    ));
  }

  /// Recurring payments posted or skipped, and entries other people added,
  /// in the last two weeks. Only a hint: the page works without it.
  Future<void> _loadEvents(List<RecurringTransaction> recurring) async {
    final client = Supabase.instance.client;
    final since = _today.subtract(const Duration(days: 14));
    final byId = {for (final r in recurring) r.id: r};
    final names = _accountNames;
    final types = _accountTypes;
    final events = <_Event>[];
    try {
      final runs = await client
          .from('recurring_transaction_runs')
          .select('recurring_id, occurrence_date, status, created_at')
          .eq('household_id', widget.householdId)
          .gte('occurrence_date', _day(since))
          .order('occurrence_date', ascending: false)
          .limit(30);
      for (final run in runs) {
        final item = byId[run['recurring_id']?.toString()];
        if (item == null) continue;
        final date = DateTime.tryParse(run['occurrence_date'].toString());
        if (date == null) continue;
        final posted = run['status'] == 'posted';
        final to = item.transferAccountId == null
            ? null
            : names[item.transferAccountId];
        final from = names[item.accountId] ?? 'Account';
        final isSip = types[item.transferAccountId] == 'investment';
        final title = isSip && (item.description ?? '').trim().isEmpty
            ? 'SIP'
            : _titleOf(item);
        events.add(_Event(
          when: date,
          title: '$title ${posted ? 'posted' : 'skipped'}',
          detail: posted
              ? '${_money(item.amountMinor, item.currencyCode)} '
                  '${item.type == 'income' ? 'into $from' : to == null ? 'from $from' : '$from → $to'}'
              : 'Not paid on ${DateFormat('d MMM').format(date)}. '
                  'The next one is ${DateFormat('d MMM').format(item.nextDueDate)}.',
          icon: posted ? Icons.check_rounded : Icons.block_rounded,
          background:
              posted ? const Color(0xFFDCFCE7) : const Color(0xFFFEF3C7),
          color: posted ? const Color(0xFF15803D) : const Color(0xFFB45309),
        ));
      }
    } catch (failure) {
      noteProblem('reminders: loadEvents', failure);
      // Leave this part out.
    }
    try {
      final me = client.auth.currentUser?.id;
      if (me != null) {
        final rows = await client
            .from('transactions')
            .select('created_by, transaction_date')
            .eq('household_id', widget.householdId)
            .neq('created_by', me)
            .gte('transaction_date', _day(since))
            .order('transaction_date', ascending: false)
            .limit(200);
        final counts = <String, int>{};
        final latest = <String, DateTime>{};
        for (final row in rows) {
          final who = row['created_by']?.toString();
          if (who == null) continue;
          counts[who] = (counts[who] ?? 0) + 1;
          final date = DateTime.tryParse(row['transaction_date'].toString());
          if (date != null &&
              (latest[who] == null || date.isAfter(latest[who]!))) {
            latest[who] = date;
          }
        }
        if (counts.isNotEmpty) {
          final display = await fetchMemberNames(client, widget.householdId);
          for (final who in counts.keys) {
            final name = display[who] ?? '';
            final n = counts[who]!;
            events.add(_Event(
              when: latest[who] ?? _today,
              title: '${name.isEmpty ? 'Someone' : name} added '
                  '$n ${n == 1 ? 'entry' : 'entries'}',
              detail: 'In the last two weeks',
              icon: Icons.group_outlined,
              background: const Color(0xFFE0F2FE),
              color: const Color(0xFF0369A1),
            ));
          }
        }
      }
    } catch (failure) {
      noteProblem('reminders: loadEvents', failure);
      // Leave this part out.
    }
    events.sort((a, b) => b.when.compareTo(a.when));
    if (mounted) setState(() => _events = events);
  }

  Map<String, String> get _accountNames => {
        for (final a in widget.accounts)
          a['id'].toString(): a['name']?.toString() ?? '',
      };

  Map<String, String> get _accountTypes => {
        for (final a in widget.accounts)
          a['id'].toString(): a['account_type']?.toString() ?? '',
      };

  int? _balanceOf(String? accountId) {
    if (accountId == null) return null;
    for (final a in widget.accounts) {
      if (a['id']?.toString() == accountId) {
        final v = a['current_balance_minor'];
        return v is num ? v.toInt() : int.tryParse('$v');
      }
    }
    return null;
  }

  String _titleOf(RecurringTransaction item) {
    final note = item.description?.trim() ?? '';
    if (note.isNotEmpty) return note;
    if (item.category.trim().isNotEmpty) return item.category.trim();
    return item.type == 'transfer' ? 'Transfer' : 'Payment';
  }

  /// Whole rupees unless there are paise.
  String _money(int minor, String currency) {
    final value = minor.abs() / 100;
    try {
      return moneyFormat(currency, decimalDigits: minor % 100 == 0 ? 0 : 2)
          .format(value);
    } catch (_) {
      return '$currency ${value.toStringAsFixed(2)}';
    }
  }

  /// "today", "tomorrow", "in 4 days", "2 days ago".
  String _whenWords(int days) {
    if (days == 0) return 'today';
    if (days == 1) return 'tomorrow';
    if (days == -1) return 'yesterday';
    if (days < 0) return '${-days} days ago';
    return 'in $days days';
  }

  String _shortDate(DateTime date) {
    final days = date.difference(_today).inDays;
    if (days == 0) return 'Today';
    if (days == -1) return 'Yesterday';
    if (days == 1) return 'Tomorrow';
    return DateFormat('d MMM').format(date);
  }

  RecurringTransaction? _recurringOf(Reminder r) {
    final id = r.recurringId;
    if (id == null) return null;
    for (final item in _data?.recurring ?? const <RecurringTransaction>[]) {
      if (item.id == id) return item;
    }
    return null;
  }

  (IconData, Color, Color) _look(Reminder r) {
    switch (r.kind) {
      case ReminderKind.loanEmi:
        return (Icons.request_quote_outlined, const Color(0xFFFCE7F3),
            const Color(0xFFBE185D));
      case ReminderKind.cardBill:
        return (Icons.credit_card_rounded, const Color(0xFFFEF3C7),
            const Color(0xFFB45309));
      case ReminderKind.recurring:
        if (r.isOverdue && !r.autoPost) {
          return (Icons.warning_amber_rounded, const Color(0xFFFEF3C7),
              const Color(0xFFB45309));
        }
        final to = r.accountIds.length > 1 ? r.accountIds[1] : null;
        final type = _accountTypes[to];
        if (type == 'loan' || type == 'credit_card') {
          return (Icons.request_quote_outlined, const Color(0xFFFCE7F3),
              const Color(0xFFBE185D));
        }
        if (type == 'investment') {
          return (Icons.trending_up_rounded, const Color(0xFFDCFCE7),
              const Color(0xFF15803D));
        }
        return (Icons.event_repeat_rounded, const Color(0xFFF3EEFF),
            AppColors.violet);
    }
  }

  /// "Cred loan EMI tomorrow", "Amazon Pay bill due in 4 days",
  /// "Electricity not posted".
  String _headline(Reminder r) {
    final when = _whenWords(r.daysUntil);
    switch (r.kind) {
      case ReminderKind.cardBill:
        return r.isOverdue ? '${r.title} overdue' : '${r.title} due $when';
      case ReminderKind.loanEmi:
        return r.isOverdue ? '${r.title} overdue' : '${r.title} $when';
      case ReminderKind.recurring:
        if (r.daysUntil < 0) return '${r.title} not posted';
        return '${r.title} $when';
    }
  }

  String _line(Reminder r) {
    final amount = _money(r.amountMinor, r.currencyCode);
    if (r.kind == ReminderKind.cardBill) {
      return '$amount · pay by ${DateFormat('d MMM').format(r.date)}';
    }
    final item = _recurringOf(r);
    if (r.kind == ReminderKind.recurring &&
        r.isOverdue &&
        item != null &&
        !item.autoPost) {
      return '$amount planned. It waits for you to check the amount.';
    }
    final from = r.fromAccountId;
    final name = from == null ? null : _accountNames[from];
    if (name == null || name.isEmpty) {
      return r.kind == ReminderKind.recurring && r.autoPost
          ? '$amount · posts by itself'
          : amount;
    }
    final balance = _balanceOf(from);
    final there =
        balance == null ? '' : ' (${_money(balance, r.currencyCode)} there)';
    final short = balance != null && balance < r.amountMinor
        ? ' · not enough there'
        : '';
    return '$amount from $name$there$short';
  }

  Future<void> _skip(Reminder r) async {
    final id = r.recurringId;
    if (id == null || _busy) return;
    setState(() => _busy = true);
    try {
      await RecurringTransactionService().skip(id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${r.title}: skipped this time.')));
      await _load();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(RecurringTransactionService.describeError(error))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The buttons for one reminder.
  List<Widget> _actions(Reminder r) {
    Widget primary(String label, VoidCallback? onTap) => FilledButton(
          onPressed: _busy ? null : onTap,
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 40),
            tapTargetSize: MaterialTapTargetSize.padded,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            textStyle:
                const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12)),
          ),
          child: Text(label),
        );
    Widget secondary(String label, VoidCallback? onTap) => OutlinedButton(
          onPressed: _busy ? null : onTap,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 40),
            tapTargetSize: MaterialTapTargetSize.padded,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            foregroundColor: AppColors.ink,
            textStyle:
                const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            side: const BorderSide(color: Color(0xFFD9D6F3)),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12)),
          ),
          child: Text(label),
        );
    final later = secondary('Later', () => _hideUntilTomorrow(r));

    switch (r.kind) {
      case ReminderKind.cardBill:
        final pay = widget.onPayCard;
        return [
          if (pay != null && r.accountIds.isNotEmpty)
            primary('Pay bill', () async {
              await pay(r.accountIds.first, r.amountMinor);
              if (mounted) await _load();
            }),
          later,
        ];
      case ReminderKind.loanEmi:
        return [
          if (widget.onOpenLoans != null)
            primary('Record now', widget.onOpenLoans),
          later,
        ];
      case ReminderKind.recurring:
        final due = r.daysUntil <= 0;
        if (r.autoPost) {
          return [
            if (due && widget.onOpenRecurring != null)
              primary('Post now', widget.onOpenRecurring),
            later,
          ];
        }
        return [
          if (widget.onOpenRecurring != null)
            primary(due ? 'Enter amount' : 'Open', widget.onOpenRecurring),
          if (due && r.recurringId != null)
            secondary('Skip', () => _skip(r))
          else
            later,
        ];
    }
  }

  Widget _iconBox(IconData icon, Color background, Color color) => Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, color: color, size: 20),
      );

  Widget _row({
    required Widget icon,
    required String title,
    required String side,
    required String detail,
    Color? sideColor,
    List<Widget> actions = const [],
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          icon,
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(title,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 14)),
                    ),
                    const SizedBox(width: 8),
                    Text(side,
                        style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: sideColor == null
                                ? FontWeight.w400
                                : FontWeight.w700,
                            color: sideColor ?? AppColors.inkSoft)),
                  ],
                ),
                const SizedBox(height: 2),
                Text(detail,
                    style:
                        TextStyle(fontSize: 12.5, color: AppColors.inkSoft)),
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 8, children: actions),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(String title, List<Widget> rows, {Widget? trailing}) {
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 2),
            child: Row(
              children: [
                Expanded(
                  child: Text(title,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 15)),
                ),
                if (trailing != null) trailing,
              ],
            ),
          ),
          for (final (i, row) in rows.indexed) ...[
            if (i > 0)
              const Divider(
                  height: 1, thickness: 1, color: Color(0xFFF0EFFA)),
            row,
          ],
        ],
      ),
    );
  }

  Widget _reminderRow(Reminder r, {bool withActions = true}) {
    final (icon, background, color) = _look(r);
    return _row(
      icon: _iconBox(icon, background, color),
      title: _headline(r),
      side: r.isOverdue
          ? 'Overdue'
          : DateFormat('d MMM').format(r.date),
      sideColor: r.isOverdue ? AppColors.negative : null,
      detail: _line(r),
      actions: withActions ? _actions(r) : const [],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(backgroundColor: Colors.transparent, body: _body());
  }

  Widget _body() {
    if (_loading) return const SkeletonPage(SkeletonLayout.list);
    final data = _data;
    if (_error != null || data == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 40),
              const SizedBox(height: 12),
              Text(_error ?? 'Nothing to show.', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('Try again')),
            ],
          ),
        ),
      );
    }

    final all = buildReminders(
      today: _today,
      windowDays: _windowDays,
      statements: data.statements,
      loans: data.loans,
      recurring: data.recurring,
      accountNames: data.accountNames,
    );
    final hidden = all.where((r) => _later.containsKey(r.key)).toList();
    final shown = all.where((r) => !_later.containsKey(r.key)).toList();
    final needsYou =
        shown.where((r) => r.daysUntil <= _needsYouDays).toList();
    final comingUp = shown.where((r) => r.daysUntil > _needsYouDays).toList();

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
            children: [
              const ScreenTitle(
                title: 'Notifications',
                subtitle: 'Bills, EMIs and things that need you.',
              ),
              const SizedBox(height: 14),
              if (ReminderAlertService.instance.supported) ...[
                const ReminderAlertCard(),
                const SizedBox(height: 14),
              ],
              if (needsYou.isEmpty)
                SoftCard(
                  padding: const EdgeInsets.all(20),
                  child: Row(
                    children: [
                      _iconBox(Icons.check_rounded, const Color(0xFFDCFCE7),
                          const Color(0xFF15803D)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Nothing needs you',
                                style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15)),
                            Text(
                                hidden.isEmpty
                                    ? 'Nothing is due this week.'
                                    : '${hidden.length} put off until '
                                        'tomorrow.',
                                style: TextStyle(
                                    color: AppColors.inkSoft, fontSize: 12.5)),
                          ],
                        ),
                      ),
                    ],
                  ),
                )
              else
                _section(
                  'Needs you',
                  [for (final r in needsYou) _reminderRow(r)],
                  trailing: hidden.isEmpty
                      ? null
                      : Text('${hidden.length} later',
                          style: TextStyle(
                              color: AppColors.inkSoft, fontSize: 12)),
                ),
              if (comingUp.isNotEmpty) ...[
                const SizedBox(height: 14),
                _section('Coming up', [
                  for (final r in comingUp) _reminderRow(r, withActions: false)
                ]),
              ],
              if (_events.isNotEmpty) ...[
                const SizedBox(height: 14),
                _section('Earlier', [
                  for (final e in _events.take(12))
                    _row(
                      icon: _iconBox(e.icon, e.background, e.color),
                      title: e.title,
                      side: _shortDate(e.when),
                      detail: e.detail,
                    ),
                ]),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
