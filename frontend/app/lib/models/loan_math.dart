// Loan arithmetic: instalment, repayment schedule and part-payment what-ifs.
//
// Pure Dart (no Flutter or Supabase imports) so it can be unit tested.
// Amounts are integer minor units (paise/cents). Interest is charged monthly
// on the reducing balance, the way most Indian bank loans work:
//   monthly interest = outstanding x yearly rate / 12.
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
/// is smaller when needed.
LoanSchedule buildLoanSchedule({
  required int outstandingMinor,
  required int annualRateBps,
  required int emiMinor,
  required DateTime firstDue,
  int extraMonthlyMinor = 0,
  int maxMonths = 600,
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
  final anchor = firstDue.day;
  var totalInterest = 0;
  var totalPaid = 0;

  while (balance > 0 && rows.length < maxMonths) {
    final interest = monthlyInterestMinor(balance, annualRateBps);
    var pay = payment;
    if (pay >= balance + interest) pay = balance + interest;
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
}) {
  final before = buildLoanSchedule(
    outstandingMinor: outstandingMinor,
    annualRateBps: annualRateBps,
    emiMinor: emiMinor,
    firstDue: firstDue,
  );
  final lump = lumpSumMinor < 0 ? 0 : lumpSumMinor;
  final after = buildLoanSchedule(
    outstandingMinor: outstandingMinor - lump,
    annualRateBps: annualRateBps,
    emiMinor: emiMinor,
    firstDue: firstDue,
    extraMonthlyMinor: extraMonthlyMinor,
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
}) {
  final interest = monthlyInterestMinor(outstandingMinor, annualRateBps);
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
