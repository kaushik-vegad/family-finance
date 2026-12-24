// The messages the phone shows in the morning about bills and EMIs.
//
// Pure Dart (no Flutter or Supabase imports) so the rules can be unit tested.
//
// One message a day at most, covering:
//   * what is due today and tomorrow,
//   * what was due yesterday and has not been recorded.
// They are worked out from what the app knew when it was last opened, so a
// missed payment is mentioned once, not every day.

import 'reminders.dart';

/// How many days ahead messages are prepared.
const alertDaysAhead = 35;

/// The hours to choose from.
const alertHours = <int>[7, 8, 9, 10, 12, 18, 20];

/// "9 am", "12 noon", "6 pm".
String alertHourLabel(int hour) => switch (hour) {
      0 => '12 midnight',
      12 => '12 noon',
      < 12 => '$hour am',
      _ => '${hour - 12} pm',
    };

class ReminderAlert {
  const ReminderAlert(
      {required this.at, required this.title, required this.body});

  final DateTime at;
  final String title;
  final String body;

  Map<String, Object> toJson() => {
        'at': at.millisecondsSinceEpoch,
        'title': title,
        'body': body,
      };
}

/// The messages from [now] on, each at [hour] o'clock. [money] writes an
/// amount in a currency.
List<ReminderAlert> buildAlerts({
  required List<Reminder> reminders,
  required DateTime now,
  required int hour,
  required String Function(int minor, String currency) money,
}) {
  // The same payment can come from two workspaces; it is mentioned once.
  final unique = {for (final r in reminders) r.key: r}.values.toList()
    ..sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      return byDate != 0 ? byDate : a.title.compareTo(b.title);
    });

  List<Reminder> dueOn(DateTime day) => [
        for (final r in unique)
          if (r.date.year == day.year &&
              r.date.month == day.month &&
              r.date.day == day.day)
            r,
      ];

  final alerts = <ReminderAlert>[];
  for (var i = 0; i <= alertDaysAhead; i++) {
    final at = DateTime(now.year, now.month, now.day + i, hour);
    if (!at.isAfter(now)) continue;
    final today = dueOn(at);
    final tomorrow = dueOn(DateTime(at.year, at.month, at.day + 1));
    final missed = [
      for (final r in dueOn(DateTime(at.year, at.month, at.day - 1)))
        // Those that post by themselves need nothing done.
        if (!r.autoPost) r,
    ];
    final count = today.length + tomorrow.length + missed.length;
    if (count == 0) continue;

    String amounts(List<Reminder> list) =>
        [for (final r in list) '${r.title} ${money(r.amountMinor, r.currencyCode)}']
            .join(', ');

    if (count == 1) {
      final r = [...missed, ...today, ...tomorrow].single;
      final when = missed.isNotEmpty
          ? 'was due yesterday'
          : today.isNotEmpty
              ? 'is due today'
              : 'is due tomorrow';
      alerts.add(ReminderAlert(
        at: at,
        title: '${r.title} $when',
        body: missed.isNotEmpty
            ? '${money(r.amountMinor, r.currencyCode)}. If it is paid, record '
                'it in the app.'
            : r.autoPost
                ? '${money(r.amountMinor, r.currencyCode)}. Recorded by '
                    'itself when you open the app.'
                : money(r.amountMinor, r.currencyCode),
      ));
      continue;
    }
    alerts.add(ReminderAlert(
      at: at,
      title: '$count payments to look at',
      body: [
        if (today.isNotEmpty) 'Today: ${amounts(today)}',
        if (tomorrow.isNotEmpty) 'Tomorrow: ${amounts(tomorrow)}',
        if (missed.isNotEmpty) 'Due yesterday: ${amounts(missed)}',
      ].join('\n'),
    ));
  }
  return alerts;
}
