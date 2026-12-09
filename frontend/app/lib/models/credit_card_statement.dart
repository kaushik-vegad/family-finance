/// Data models and pure helpers for credit-card statement tracking.
///
/// Amounts are integer minor units (paise/cents), matching the rest of the app.
/// Status, paid and remaining figures come from the
/// `credit_card_statement_summary` database view, which already excludes
/// reversed transfers; nothing here recomputes them.
library;

enum StatementStatus { unpaid, partiallyPaid, paid, overdue }

StatementStatus statementStatusFromString(String? value) {
  switch (value) {
    case 'paid':
      return StatementStatus.paid;
    case 'overdue':
      return StatementStatus.overdue;
    case 'partially_paid':
      return StatementStatus.partiallyPaid;
    default:
      return StatementStatus.unpaid;
  }
}

String statementStatusLabel(StatementStatus status) {
  switch (status) {
    case StatementStatus.paid:
      return 'Paid';
    case StatementStatus.overdue:
      return 'Overdue';
    case StatementStatus.partiallyPaid:
      return 'Partially paid';
    case StatementStatus.unpaid:
      return 'Unpaid';
  }
}

int _asInt(Object? value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

DateTime _asDate(Object? value) {
  final text = value?.toString() ?? '';
  // Dates arrive as yyyy-MM-dd; keep only the date part.
  return DateTime.parse(text.length >= 10 ? text.substring(0, 10) : text);
}

DateTime? _asOptionalDate(Object? value) {
  if (value == null) return null;
  final text = value.toString();
  if (text.isEmpty) return null;
  return _asDate(text);
}

/// Formats a date as yyyy-MM-dd for the database.
String toDbDate(DateTime date) {
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '${date.year.toString().padLeft(4, '0')}-$month-$day';
}

class CreditCardStatement {
  const CreditCardStatement({
    required this.id,
    required this.accountId,
    required this.householdId,
    required this.periodStart,
    required this.periodEnd,
    required this.statementDate,
    required this.dueDate,
    required this.totalMinor,
    required this.minimumDueMinor,
    required this.currencyCode,
    required this.paidMinor,
    required this.remainingMinor,
    required this.minimumPaid,
    required this.status,
    this.lastPaymentDate,
    this.notes,
  });

  factory CreditCardStatement.fromJson(Map<String, dynamic> json) {
    return CreditCardStatement(
      id: json['id'].toString(),
      accountId: json['account_id'].toString(),
      householdId: json['household_id'].toString(),
      periodStart: _asDate(json['statement_period_start']),
      periodEnd: _asDate(json['statement_period_end']),
      statementDate: _asDate(json['statement_date']),
      dueDate: _asDate(json['payment_due_date']),
      totalMinor: _asInt(json['total_amount_minor']),
      minimumDueMinor: _asInt(json['minimum_due_minor']),
      currencyCode: json['currency_code']?.toString() ?? '',
      paidMinor: _asInt(json['paid_minor']),
      remainingMinor: _asInt(json['remaining_minor']),
      minimumPaid: json['minimum_paid'] == true,
      status: statementStatusFromString(json['status']?.toString()),
      lastPaymentDate: _asOptionalDate(json['last_payment_date']),
      notes: json['notes']?.toString(),
    );
  }

  final String id;
  final String accountId;
  final String householdId;
  final DateTime periodStart;
  final DateTime periodEnd;
  final DateTime statementDate;
  final DateTime dueDate;
  final int totalMinor;
  final int minimumDueMinor;
  final String currencyCode;
  final int paidMinor;
  final int remainingMinor;
  final bool minimumPaid;
  final StatementStatus status;
  final DateTime? lastPaymentDate;
  final String? notes;

  /// Share of the statement paid, 0.0 to 1.0 (display only).
  double get paidFraction {
    if (totalMinor <= 0) return 1.0;
    final fraction = paidMinor / totalMinor;
    if (fraction < 0) return 0.0;
    if (fraction > 1) return 1.0;
    return fraction;
  }
}

/// A payment allocation on one statement.
class StatementPayment {
  const StatementPayment({
    required this.id,
    required this.transactionId,
    required this.allocatedMinor,
    required this.createdAt,
    this.transactionDate,
    this.sourceAccountId,
    this.description,
    this.reversed = false,
  });

  final String id;
  final String transactionId;
  final int allocatedMinor;
  final DateTime createdAt;
  final DateTime? transactionDate;
  final String? sourceAccountId;
  final String? description;

  /// True when the underlying transfer was reversed. Reversed payments are
  /// kept for history but no longer count towards the statement.
  final bool reversed;
}

/// A transfer into a card that is not (fully) linked to statements yet.
class UnallocatedPayment {
  const UnallocatedPayment({
    required this.transactionId,
    required this.sourceAccountId,
    required this.amountMinor,
    required this.unallocatedMinor,
    required this.transactionDate,
    this.description,
  });

  factory UnallocatedPayment.fromJson(Map<String, dynamic> json) {
    return UnallocatedPayment(
      transactionId: json['transaction_id'].toString(),
      sourceAccountId: json['source_account_id'].toString(),
      amountMinor: _asInt(json['amount_minor']),
      unallocatedMinor: _asInt(json['unallocated_minor']),
      transactionDate: _asDate(json['transaction_date']),
      description: json['description']?.toString(),
    );
  }

  final String transactionId;
  final String sourceAccountId;
  final int amountMinor;
  final int unallocatedMinor;
  final DateTime transactionDate;
  final String? description;
}

/// Parses a typed money amount ("1,234.5") into minor units (123450) without
/// floating-point rounding. Returns null for anything that is not a plain
/// non-negative amount with at most two decimal places.
int? parseMinorUnits(String input) {
  final text = input.trim().replaceAll(',', '');
  final match = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(text);
  if (match == null) return null;
  final whole = int.tryParse(match.group(1)!);
  if (whole == null) return null;
  final fraction = (match.group(2) ?? '').padRight(2, '0');
  return whole * 100 + int.parse(fraction);
}

/// Formats minor units as a plain editable amount ("1234.50").
String minorToInputText(int minor) {
  final whole = minor ~/ 100;
  final fraction = (minor % 100).toString().padLeft(2, '0');
  return '$whole.$fraction';
}

class SuggestedStatementDates {
  const SuggestedStatementDates({
    required this.periodStart,
    required this.periodEnd,
    required this.statementDate,
    required this.dueDate,
  });

  final DateTime periodStart;
  final DateTime periodEnd;
  final DateTime statementDate;
  final DateTime dueDate;
}

DateTime _clampedDay(int year, int month, int day) {
  // DateTime normalises out-of-range months, so month 0 means December of the
  // previous year and month 13 means January of the next.
  final lastDay = DateTime(year, month + 1, 0).day;
  return DateTime(year, month, day > lastDay ? lastDay : day);
}

/// Suggests dates for the next statement from the card's configured closing
/// and due days: the most recent closing day on or before [today], the period
/// starting the day after the previous closing, and the next due day after the
/// statement date. Users can always change these.
SuggestedStatementDates suggestStatementDates(
  DateTime today,
  int closingDay,
  int dueDay,
) {
  var end = _clampedDay(today.year, today.month, closingDay);
  if (end.isAfter(today)) {
    end = _clampedDay(today.year, today.month - 1, closingDay);
  }
  final previousEnd = _clampedDay(end.year, end.month - 1, closingDay);
  final start =
      DateTime(previousEnd.year, previousEnd.month, previousEnd.day + 1);
  var due = _clampedDay(end.year, end.month, dueDay);
  if (!due.isAfter(end)) {
    due = _clampedDay(end.year, end.month + 1, dueDay);
  }
  return SuggestedStatementDates(
    periodStart: start,
    periodEnd: end,
    statementDate: end,
    dueDate: due,
  );
}

// ---------------------------------------------------------------------------
// Statement periods for the statements page
// ---------------------------------------------------------------------------

const _monthNames = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// A named date range (both ends inclusive).
class StatementPeriod {
  const StatementPeriod({
    required this.label,
    required this.start,
    required this.end,
  });

  final String label;
  final DateTime start;
  final DateTime end;
}

/// Monthly periods, newest first: index 0 is the current one, 1 the previous
/// one, and so on. With a [closingDay] a period runs from the day after one
/// closing to the next closing (the card's billing cycle); without one it is
/// the calendar month. [today] should be a date without a time.
List<StatementPeriod> buildMonthlyPeriods(
  DateTime today,
  int? closingDay, {
  int count = 24,
}) {
  final result = <StatementPeriod>[];
  if (closingDay == null) {
    for (var i = 0; i < count; i++) {
      final first = DateTime(today.year, today.month - i, 1);
      final end = DateTime(first.year, first.month + 1, 0);
      result.add(StatementPeriod(
        label: '${_monthNames[end.month - 1]} ${end.year}',
        start: first,
        end: end,
      ));
    }
    return result;
  }

  var end = _clampedDay(today.year, today.month, closingDay);
  if (today.isAfter(end)) {
    end = _clampedDay(today.year, today.month + 1, closingDay);
  }
  for (var i = 0; i < count; i++) {
    final previousEnd = _clampedDay(end.year, end.month - 1, closingDay);
    final start =
        DateTime(previousEnd.year, previousEnd.month, previousEnd.day + 1);
    result.add(StatementPeriod(
      label: '${_monthNames[end.month - 1]} ${end.year}',
      start: start,
      end: end,
    ));
    end = previousEnd;
  }
  return result;
}

/// Annual periods, newest first: Indian financial years (1 Apr – 31 Mar)
/// followed by calendar years.
List<StatementPeriod> buildAnnualPeriods(DateTime today, {int count = 4}) {
  final result = <StatementPeriod>[];
  final fyStartYear = today.month >= 4 ? today.year : today.year - 1;
  for (var i = 0; i < count; i++) {
    final y = fyStartYear - i;
    final endShort = ((y + 1) % 100).toString().padLeft(2, '0');
    result.add(StatementPeriod(
      label: 'Financial year $y-$endShort',
      start: DateTime(y, 4, 1),
      end: DateTime(y + 1, 3, 31),
    ));
  }
  for (var i = 0; i < count; i++) {
    final y = today.year - i;
    result.add(StatementPeriod(
      label: 'Calendar year $y',
      start: DateTime(y, 1, 1),
      end: DateTime(y, 12, 31),
    ));
  }
  return result;
}
