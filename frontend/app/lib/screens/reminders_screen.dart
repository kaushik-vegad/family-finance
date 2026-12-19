import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/cash_forecast.dart' show forecastDate;
import '../models/reminders.dart';
import '../services/reminder_service.dart';
import '../widgets/skeleton.dart';

const _badColor = AppColors.negative;
const _warnColor = Color(0xFFB7791F);

/// What is due soon: card bills, EMIs and recurring payments.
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

class _RemindersScreenState extends State<RemindersScreen> {
  final ReminderService _service = ReminderService();

  bool _loading = true;
  String? _error;
  ReminderData? _data;
  int _window = 14;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _data == null;
      _error = null;
    });
    try {
      final data = await _service.load(widget.householdId, widget.accounts);
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load reminders: $error';
        _loading = false;
      });
    }
  }

  String _money(int minor, String currency) {
    final value = minor.abs() / 100;
    try {
      return moneyFormat(currency, decimalDigits: 2)
          .format(value);
    } catch (_) {
      return '$currency ${value.toStringAsFixed(2)}';
    }
  }

  String _when(Reminder r) {
    if (r.daysUntil < 0) {
      final days = -r.daysUntil;
      return 'Overdue by $days ${days == 1 ? 'day' : 'days'}';
    }
    if (r.daysUntil == 0) return 'Due today';
    if (r.daysUntil == 1) return 'Due tomorrow';
    return 'Due in ${r.daysUntil} days';
  }

  IconData _icon(ReminderKind kind) {
    switch (kind) {
      case ReminderKind.cardBill:
        return Icons.credit_card;
      case ReminderKind.loanEmi:
        return Icons.account_balance_outlined;
      case ReminderKind.recurring:
        return Icons.event_repeat;
    }
  }

  Color _toneOf(Reminder r) => r.isOverdue
      ? _badColor
      : r.isUrgent
          ? _warnColor
          : AppColors.skyText;

  Widget _overview(List<Reminder> reminders) {
    final overdue = reminders.where((r) => r.isOverdue).length;
    final urgent =
        reminders.where((r) => !r.isOverdue && r.isUrgent).length;
    final later = reminders.length - overdue - urgent;

    Widget tile(String label, int count, Color color) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$count',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: count == 0 ? AppColors.inkSoft : color)),
              const SizedBox(height: 2),
              Text(label,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 12)),
            ],
          ),
        );

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(22),
        boxShadow: appCardShadow,
      ),
      child: Row(
        children: [
          tile('Overdue', overdue, _badColor),
          tile('Due soon', urgent, _warnColor),
          tile('Later', later, AppColors.skyText),
        ],
      ),
    );
  }

  /// The one thing to do about a reminder, as a button.
  Widget? _action(Reminder r) {
    String? label;
    VoidCallback? onTap;
    switch (r.kind) {
      case ReminderKind.cardBill:
        final pay = widget.onPayCard;
        if (pay != null && r.accountIds.isNotEmpty) {
          label = 'Pay bill';
          onTap = () async {
            await pay(r.accountIds.first, r.amountMinor);
            if (mounted) await _load();
          };
        }
      case ReminderKind.loanEmi:
        if (widget.onOpenLoans != null) {
          label = 'Record EMI';
          onTap = widget.onOpenLoans;
        }
      case ReminderKind.recurring:
        if (widget.onOpenRecurring != null) {
          label = (r.detail ?? '').contains('need to post')
              ? 'Enter amount'
              : 'Open';
          onTap = widget.onOpenRecurring;
        }
    }
    if (label == null || onTap == null) return null;
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(top: 10, left: 58),
        child: FilledButton.tonal(
          onPressed: onTap,
          style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact),
          child: Text(label),
        ),
      ),
    );
  }

  Widget _reminderCard(Reminder r, DateFormat dateFormat) {
    final tone = _toneOf(r);
    final action = _action(r);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SoftCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: tone.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(15),
              ),
              child: Icon(_icon(r.kind), color: tone, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(r.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 15)),
                  const SizedBox(height: 3),
                  Text(
                    [
                      dateFormat.format(r.date),
                      if (r.detail != null) r.detail!,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  _money(r.amountMinor, r.currencyCode),
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 15),
                ),
                const SizedBox(height: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                  decoration: BoxDecoration(
                    color: tone.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    _when(r),
                    style: TextStyle(
                        color: tone,
                        fontSize: 11,
                        fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ],
            ),
            if (action != null) action,
          ],
        ),
      ),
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

    final reminders = buildReminders(
      today: forecastDate(DateTime.now()),
      windowDays: _window,
      statements: data.statements,
      loans: data.loans,
      recurring: data.recurring,
      accountNames: data.accountNames,
    );
    final dateFormat = DateFormat('EEE, d MMM');

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
            children: [
              ScreenTitle(
                title: 'Notifications',
                subtitle: 'Credit-card bills, loan EMIs and recurring payments that are '
                'overdue or coming up. A card or loan that already has a '
                'recurring payment is shown once, as that payment.',
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final option in const [
                    (7, 'Next 7 days'),
                    (14, 'Next 14 days'),
                    (30, 'Next 30 days'),
                  ])
                    ChoiceChip(
                      label: Text(option.$2),
                      selected: _window == option.$1,
                      onSelected: (_) => setState(() => _window = option.$1),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              if (reminders.isEmpty)
                SoftCard(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    children: [
                      Container(
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          color: AppColors.positive.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: const Icon(Icons.check_circle_outline,
                            color: AppColors.positive),
                      ),
                      const SizedBox(height: 12),
                      const Text('Nothing is due',
                          style: TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 16)),
                      const SizedBox(height: 4),
                      const Text('You are all caught up.',
                          style: TextStyle(color: AppColors.inkSoft)),
                    ],
                  ),
                )
              else ...[
                _overview(reminders),
                const SizedBox(height: 16),
                for (final r in reminders) _reminderCard(r, dateFormat),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
