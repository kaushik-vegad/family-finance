// Loan arithmetic: instalment, repayment schedule and part-payment what-ifs.
//
// Pure Dart (no Flutter or Supabase imports) so it can be unit tested.
// Amounts are integer minor units (paise/cents). Interest is charged monthly
// on the reducing balance, the way most Indian bank loans work:
//   monthly interest = outstanding x yearly rate / 12.
// Home loans usually count interest by the day instead, on what has been
// disbursed so far: owed x yearly rate x days / 365 (366 when the instalment is
// due in a leap year). See [interestBetween].
// Rates are in basis points (10.5% = 1050). A bank's own figures can differ
// by a few rupees because of day counts and rounding, so the schedule is a
// close guide, not a replacement for the lender's statement.

import 'dart:math' as math;

import 'cash_forecast.dart' show nextOccurrence;

/// Interest for one month on [outstandingMinor], rounded half up.
int monthlyInterestMinor(int outstandingMinor, int annualRateBps) {
  if (outstandingMinor <= 0 || annualRateBps <= 0) return 0;
  return (outstandingMinor * annualRateBps * 2 + 120000) ~/ 240000;
}

/// The equal monthly instalment that clears [principalMinor] in [months].
int emiMinor({
  required int principalMinor,
  required int annualRateBps,
  required int months,
}) {
  if (principalMinor <= 0 || months <= 0) return 0;
  if (annualRateBps <= 0) return (principalMinor + months - 1) ~/ months;
  final rate = annualRateBps / 120000.0;
  final growth = math.pow(1 + rate, months).toDouble();
  final value = principalMinor * rate * growth / (growth - 1);
  return value.round();
}

/// Something that changed what interest is charged on: money the bank paid out,
/// or a new rate. It counts from its own day.
class LoanEvent {
  const LoanEvent.disbursed(this.date, this.addedMinor)
      : oldRateBps = null,
        newRateBps = null;
  const LoanEvent.rate(this.date, this.oldRateBps, this.newRateBps)
      : addedMinor = 0;

  final DateTime date;
  final int addedMinor;
  final int? oldRateBps;
  final int? newRateBps;
}

int daysInYear(int year) =>
    DateTime.utc(year + 1).difference(DateTime.utc(year)).inDays;

int _days(DateTime from, DateTime to) =>
    DateTime.utc(to.year, to.month, to.day)
        .difference(DateTime.utc(from.year, from.month, from.day))
        .inDays;

/// The same day a month earlier, or that month's last day.
DateTime monthBefore(DateTime date, [int? anchorDay]) {
  final last = DateTime(date.year, date.month, 0).day;
  final day = anchorDay ?? date.day;
  return DateTime(date.year, date.month - 1, day < last ? day : last);
}

/// Interest by the day from [from] to [to], the way home loans are charged.
///
/// [owedMinor] and [rateBps] are as they are now; [events] say how they came
/// to be, so days before a payout count the smaller amount and days before a
/// rate change the old rate. Rounded to a whole rupee with [wholeRupees], as
/// most lenders do.
int interestBetween({
  required DateTime from,
  required DateTime to,
  required int owedMinor,
  required int rateBps,
  List<LoanEvent> events = const [],
  bool wholeRupees = false,
}) {
  final later = [
    for (final e in events)
      if (_days(from, e.date) > 0) e,
  ]..sort((a, b) => a.date.compareTo(b.date));
  var owed = owedMinor - later.fold<int>(0, (s, e) => s + e.addedMinor);
  var rate = later
          .where((e) => e.oldRateBps != null)
          .firstOrNull
          ?.oldRateBps ??
      rateBps;
  var day = from;
  var sum = 0;
  void upTo(DateTime end) {
    final days = _days(day, end);
    if (days > 0 && owed > 0) sum += owed * rate * days;
    day = end;
  }

  for (final e in later) {
    if (_days(e.date, to) <= 0) break;
    upTo(e.date);
    owed += e.addedMinor;
    rate = e.newRateBps ?? rate;
  }
  upTo(to);
  final parts = 10000 * daysInYear(to.year);
  if (!wholeRupees) return (sum * 2 + parts) ~/ (parts * 2);
  return (sum * 2 + parts * 100) ~/ (parts * 200) * 100;
}

class ScheduleRow {
  const ScheduleRow({
    required this.number,
    required this.date,
    required this.paymentMinor,
    required this.interestMinor,
    required this.principalMinor,
    required this.balanceMinor,
  });

  final int number;
  final DateTime date;
  final int paymentMinor;
  final int interestMinor;
  final int principalMinor;

  /// Still owed after this payment.
  final int balanceMinor;
}

class LoanSchedule {
  const LoanSchedule({
    required this.rows,
    required this.totalInterestMinor,
    required this.totalPaidMinor,
    required this.paysOff,
  });

  final List<ScheduleRow> rows;
  final int totalInterestMinor;
  final int totalPaidMinor;

  /// False when the instalment does not even cover the interest, so the loan
  /// never reduces, or when it would take longer than the limit.
  final bool paysOff;

  int get months => rows.length;
  DateTime? get payoffDate => paysOff && rows.isNotEmpty ? rows.last.date : null;
}

/// The remaining schedule: payments of [emiMinor] (plus [extraMonthlyMinor])
/// starting on [firstDue], until the balance reaches zero. The last payment
/// is smaller when needed. With [daily], interest is counted by the day;
/// [firstInterestMinor] is the first month's, when payouts or a new rate fall
/// inside it.
LoanSchedule buildLoanSchedule({
  required int outstandingMinor,
  required int annualRateBps,
  required int emiMinor,
  required DateTime firstDue,
  int extraMonthlyMinor = 0,
  int maxMonths = 600,
  bool daily = false,
  int? firstInterestMinor,
}) {
  const empty = LoanSchedule(
    rows: [],
    totalInterestMinor: 0,
    totalPaidMinor: 0,
    paysOff: true,
  );
  if (outstandingMinor <= 0) return empty;

  final payment = emiMinor + (extraMonthlyMinor < 0 ? 0 : extraMonthlyMinor);
  if (payment <= 0 ||
      payment <= monthlyInterestMinor(outstandingMinor, annualRateBps)) {
    return const LoanSchedule(
      rows: [],
      totalInterestMinor: 0,
      totalPaidMinor: 0,
      paysOff: false,
    );
  }

  final rows = <ScheduleRow>[];
  var balance = outstandingMinor;
  var date = DateTime(firstDue.year, firstDue.month, firstDue.day);
  var before = monthBefore(date);
  final anchor = firstDue.day;
  var totalInterest = 0;
  var totalPaid = 0;

  while (balance > 0 && rows.length < maxMonths) {
    final interest = rows.isEmpty && firstInterestMinor != null
        ? firstInterestMinor
        : daily
            ? interestBetween(
                from: before,
                to: date,
                owedMinor: balance,
                rateBps: annualRateBps,
                wholeRupees: emiMinor % 100 == 0,
              )
            : monthlyInterestMinor(balance, annualRateBps);
    var pay = payment;
    if (pay >= balance + interest) pay = balance + interest;
    // The lender adds the last few rupees to the final instalment instead of
    // billing one more.
    if (daily && balance + interest - pay <= emiMinor ~/ 50) {
      pay = balance + interest;
    }
    final principal = pay - interest;
    balance -= principal;
    totalInterest += interest;
    totalPaid += pay;
    rows.add(ScheduleRow(
      number: rows.length + 1,
      date: date,
      paymentMinor: pay,
      interestMinor: interest,
      principalMinor: principal,
      balanceMinor: balance,
    ));
    before = date;
    date = nextOccurrence(date, 'monthly', 1, anchor);
  }

  return LoanSchedule(
    rows: rows,
    totalInterestMinor: totalInterest,
    totalPaidMinor: totalPaid,
    paysOff: balance <= 0,
  );
}

class PrepaymentResult {
  const PrepaymentResult({
    required this.before,
    required this.after,
    required this.interestSavedMinor,
    required this.monthsSaved,
  });

  final LoanSchedule before;
  final LoanSchedule after;
  final int interestSavedMinor;
  final int monthsSaved;
}

/// What a lump sum paid now, and/or a larger monthly payment, would change.
/// The instalment stays the same, so the loan ends sooner.
PrepaymentResult prepaymentWhatIf({
  required int outstandingMinor,
  required int annualRateBps,
  required int emiMinor,
  required DateTime firstDue,
  int lumpSumMinor = 0,
  int extraMonthlyMinor = 0,
  bool daily = false,
}) {
  final before = buildLoanSchedule(
    outstandingMinor: outstandingMinor,
    annualRateBps: annualRateBps,
    emiMinor: emiMinor,
    firstDue: firstDue,
    daily: daily,
  );
  final lump = lumpSumMinor < 0 ? 0 : lumpSumMinor;
  final after = buildLoanSchedule(
    outstandingMinor: outstandingMinor - lump,
    annualRateBps: annualRateBps,
    emiMinor: emiMinor,
    firstDue: firstDue,
    extraMonthlyMinor: extraMonthlyMinor,
    daily: daily,
  );
  final saved = before.paysOff && after.paysOff
      ? before.totalInterestMinor - after.totalInterestMinor
      : 0;
  final months = before.paysOff && after.paysOff
      ? before.months - after.months
      : 0;
  return PrepaymentResult(
    before: before,
    after: after,
    interestSavedMinor: saved,
    monthsSaved: months,
  );
}

/// Splits a payment into interest and principal for the current balance, the
/// way the next schedule row would. The principal never exceeds what is owed.
({int interestMinor, int principalMinor}) splitPayment({
  required int paymentMinor,
  required int outstandingMinor,
  required int annualRateBps,
  int? monthInterestMinor,
}) {
  final interest = monthInterestMinor ??
      monthlyInterestMinor(outstandingMinor, annualRateBps);
  final interestPart = paymentMinor < interest ? paymentMinor : interest;
  var principal = paymentMinor - interestPart;
  if (principal > outstandingMinor) principal = outstandingMinor;
  return (interestMinor: interestPart, principalMinor: principal);
}

/// "2 years 3 months", "11 months", "1 month".
String durationLabel(int months) {
  if (months <= 0) return '0 months';
  final years = months ~/ 12;
  final rest = months % 12;
  final parts = <String>[
    if (years > 0) years == 1 ? '1 year' : '$years years',
    if (rest > 0) rest == 1 ? '1 month' : '$rest months',
  ];
  return parts.join(' ');
}

/// The EMI of a flat-rate loan: interest on the whole amount until the end.
/// Rounded up to a rupee, as lenders do.
int flatEmiMinor({
  required int principalMinor,
  required int flatRateBps,
  required int months,
}) {
  if (months <= 0) return 0;
  final parts = 120000 * months;
  final total =
      principalMinor * 120000 + principalMinor * flatRateBps * months;
  // Up to the next rupee, unless it is only a paisa over by rounding.
  final paise = (total + parts - 1) ~/ parts;
  return (paise + 99) ~/ 100 * 100;
}

/// The true yearly rate, on what is still owed, at which [months] payments of
/// [paymentMinor] clear [principalMinor]. Rounded down to a hundredth of a
/// percent, so the loan never runs on by a few rupees. Null when the payments
/// do not even cover the amount.
int? trueRateBps({
  required int principalMinor,
  required int paymentMinor,
  required int months,
}) {
  if (principalMinor <= 0 || months <= 0) return null;
  final total = paymentMinor * months;
  if (total < principalMinor) return null;
  if (total == principalMinor) return 0;
  double worth(int bps) {
    final r = bps / 120000;
    var value = 0.0;
    for (var n = 0; n < months; n++) {
      value = (value + paymentMinor) / (1 + r);
    }
    return value;
  }

  var low = 0;
  var high = 10000;
  if (worth(high) > principalMinor) return null;
  while (high - low > 1) {
    final middle = (low + high) ~/ 2;
    if (worth(middle) >= principalMinor) {
      low = middle;
    } else {
      high = middle;
    }
  }
  return low;
}

/// What is still owed after [paid] payments.
int owedAfterMinor({
  required int principalMinor,
  required int annualRateBps,
  required int paymentMinor,
  required int paid,
}) {
  var owed = principalMinor;
  for (var i = 0; i < paid && owed > 0; i++) {
    owed += monthlyInterestMinor(owed, annualRateBps) - paymentMinor;
  }
  return owed < 0 ? 0 : owed;
}

enum EmiLoad { fine, high, tooHigh }

/// EMIs as a share of income: up to 30% is comfortable, above 40% leaves
/// little for anything going wrong. A guide, not a lender's rule.
EmiLoad emiLoad(int emiMinor, int incomeMinor) =>
    emiMinor * 10 > incomeMinor * 4
        ? EmiLoad.tooHigh
        : emiMinor * 10 > incomeMinor * 3
            ? EmiLoad.high
            : EmiLoad.fine;
