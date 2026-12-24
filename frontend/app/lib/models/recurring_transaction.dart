// Recurring transactions: schedules that post a transaction on a regular basis.
//
// Pure Dart (no Flutter or Supabase imports) so the rules can be unit tested.

DateTime _dateOnly(DateTime value) =>
    DateTime(value.year, value.month, value.day);

DateTime _parseDate(Object? value) {
  final text = value?.toString() ?? '';
  return _dateOnly(
      DateTime.parse(text.length >= 10 ? text.substring(0, 10) : text));
}

/// "1st", "2nd", "3rd", "4th", "11th", "21st" ...
String ordinal(int day) {
  final mod100 = day % 100;
  if (mod100 >= 11 && mod100 <= 13) return '${day}th';
  switch (day % 10) {
    case 1:
      return '${day}st';
    case 2:
      return '${day}nd';
    case 3:
      return '${day}rd';
    default:
      return '${day}th';
  }
}

const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

/// "Every month on the 5th", "Every 2 weeks", "Every year on 5 March".
String scheduleDescription({
  required String frequency,
  required int intervalCount,
  required DateTime startDate,
  int? dueDay,
}) {
  final day = dueDay ?? startDate.day;
  final every = intervalCount <= 1 ? 'Every' : 'Every $intervalCount';
  if (frequency == 'weekly') {
    return intervalCount <= 1 ? 'Every week' : '$every weeks';
  }
  if (frequency == 'yearly') {
    final yearOn = '$day ${_monthNames[startDate.month - 1]}';
    return intervalCount <= 1
        ? 'Every year on $yearOn'
        : '$every years on $yearOn';
  }
  final monthOn = 'on the ${ordinal(day)}';
  return intervalCount <= 1 ? 'Every month $monthOn' : '$every months $monthOn';
}

class RecurringTransaction {
  const RecurringTransaction({
    required this.id,
    required this.householdId,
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
    required this.nextDueDate,
    required this.autoPost,
    required this.isActive,
    this.stepUpBps,
    this.stepUpMinor,
    this.stepUpFrom,
    this.anchorDay,
  });

  factory RecurringTransaction.fromJson(Map<String, dynamic> json) {
    final amount = json['amount_minor'];
    final interval = json['interval_count'];
    final end = json['end_date'];
    return RecurringTransaction(
      id: json['id'].toString(),
      householdId: json['household_id'].toString(),
      type: json['transaction_type']?.toString() ?? 'expense',
      accountId: json['account_id'].toString(),
      transferAccountId: json['transfer_account_id']?.toString(),
      amountMinor: amount is num ? amount.toInt() : 0,
      currencyCode: json['currency_code']?.toString() ?? '',
      category: json['category_name']?.toString() ?? '',
      description: json['description']?.toString(),
      frequency: json['frequency']?.toString() ?? 'monthly',
      intervalCount: interval is num ? interval.toInt() : 1,
      startDate: _parseDate(json['start_date']),
      endDate: end == null ? null : _parseDate(end),
      nextDueDate: _parseDate(json['next_due_date']),
      autoPost: json['auto_post'] != false,
      isActive: json['is_active'] != false,
      stepUpBps: (json['step_up_bps'] as num?)?.toInt(),
      anchorDay: (json['anchor_day'] as num?)?.toInt(),
      stepUpMinor: (json['step_up_minor'] as num?)?.toInt(),
      stepUpFrom: json['step_up_from'] == null
          ? null
          : _parseDate(json['step_up_from']),
    );
  }

  final String id;
  final String householdId;
  final String type; // income | expense | transfer
  final String accountId;
  final String? transferAccountId;
  final int amountMinor;
  final String currencyCode;
  final String category;
  final String? description;
  final String frequency; // weekly | monthly | yearly
  final int intervalCount;
  final DateTime startDate;
  final DateTime? endDate;
  final DateTime nextDueDate;
  final bool autoPost;
  final bool isActive;

  /// A SIP's yearly step-up: a percentage in basis points (1000 = 10%) or a
  /// fixed amount. Null when it does not step up.
  final int? stepUpBps;
  final int? stepUpMinor;

  /// When the amount last went up (or null: counted from [startDate]). The
  /// next step-up is a year after it.
  final DateTime? stepUpFrom;

  /// The day of the month it is meant for, when that is later than the day it
  /// started on: due on the 31st, started on 28 February.
  final int? anchorDay;

  /// The day of the month it falls on, shortened only for short months.
  int get dueDay => anchorDay ?? startDate.day;

  bool get isTransfer => type == 'transfer';

  /// A schedule that ran to its end date (as opposed to one the user stopped).
  bool get isFinished =>
      !isActive && endDate != null && nextDueDate.isAfter(endDate!);

  /// Due today or earlier and still running.
  bool isDue(DateTime today) =>
      isActive && !nextDueDate.isAfter(_dateOnly(today));

  /// Whole days from [today] to the next due date (negative when overdue).
  int daysUntilDue(DateTime today) =>
      nextDueDate.difference(_dateOnly(today)).inDays;

  String get scheduleLabel => scheduleDescription(
        frequency: frequency,
        intervalCount: intervalCount,
        startDate: startDate,
        dueDay: dueDay,
      );

  /// "Due today", "Due tomorrow", "Due in 5 days", "Overdue by 3 days".
  String dueLabel(DateTime today) {
    final days = daysUntilDue(today);
    if (days == 0) return 'Due today';
    if (days == 1) return 'Due tomorrow';
    if (days > 1) return 'Due in $days days';
    final late = -days;
    return late == 1 ? 'Overdue by 1 day' : 'Overdue by $late days';
  }
}

String frequencyLabel(String frequency) {
  switch (frequency) {
    case 'weekly':
      return 'Weekly';
    case 'yearly':
      return 'Yearly';
    default:
      return 'Monthly';
  }
}

/// When an entry made on [from] comes round again: a week, month or year on,
/// shortened to the end of a shorter month. The schedule itself keeps
/// [from]'s day (see [RecurringTransaction.dueDay]), so 31 January is
/// followed by 28 February and then by 31 March.
DateTime firstRepeatDate(DateTime from, String frequency) {
  if (frequency == 'weekly') {
    return DateTime(from.year, from.month, from.day + 7);
  }
  final months = frequency == 'yearly' ? 12 : 1;
  final last = DateTime(from.year, from.month + months + 1, 0);
  return from.day > last.day
      ? last
      : DateTime(from.year, from.month + months, from.day);
}
