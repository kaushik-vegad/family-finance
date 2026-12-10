import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/cash_forecast.dart' show forecastDate;
import '../models/reminders.dart';
import '../services/reminder_service.dart';

const _badColor = AppColors.negative;
const _warnColor = Color(0xFFB7791F);

/// What is due soon: card bills, EMIs and recurring payments.
class RemindersScreen extends StatefulWidget {
  const RemindersScreen({
    super.key,
    required this.householdId,
    required this.accounts,
  });

  final String householdId;
  final List<Map<String, dynamic>> accounts;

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

  @override
  Widget build(BuildContext context) {
    return Scaffold(backgroundColor: Colors.transparent, body: _body());
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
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
              Text(
                'Credit-card bills, loan EMIs and recurring payments that are '
                'overdue or coming up. A card or loan that already has a '
                'recurring payment is shown once, as that payment.',
                style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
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
              const SizedBox(height: 12),
              if (reminders.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: Text('Nothing is due. You are all caught up.'),
                  ),
                )
              else
                for (final r in reminders)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Card(
                      child: ListTile(
                        leading: Icon(
                          _icon(r.kind),
                          color: r.isOverdue
                              ? _badColor
                              : r.isUrgent
                                  ? _warnColor
                                  : null,
                        ),
                        title: Text(r.title,
                            style:
                                const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text([
                          _when(r),
                          dateFormat.format(r.date),
                          if (r.detail != null) r.detail!,
                        ].join(' · ')),
                        trailing: Text(
                          _money(r.amountMinor, r.currencyCode),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}
