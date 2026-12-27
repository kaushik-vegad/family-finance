// Paying extra on a loan: what happens if the EMI stays the same (the loan
// ends sooner) or if it ends on the same date (the EMI drops).
//
// Pure Dart so it can be unit tested.

import 'cash_forecast.dart' show forecastDate;
import 'loan.dart';
import 'loan_math.dart';

class PrepaymentOption {
  const PrepaymentOption({
    required this.emiMinor,
    required this.monthsLeft,
    required this.payoffDate,
    required this.totalInterestMinor,
  });

  final int emiMinor;
  final int monthsLeft;
  final DateTime? payoffDate;
  final int totalInterestMinor;
}

class PrepaymentPreview {
  const PrepaymentPreview({
    required this.now,
    required this.sameEmi,
    required this.lowerEmi,
  });

  /// The loan as it is.
  final PrepaymentOption now;

  /// Same EMI, ends sooner.
  final PrepaymentOption sameEmi;

  /// Ends on the same date, lower EMI.
  final PrepaymentOption lowerEmi;

  int get interestSavedSameEmi =>
      now.totalInterestMinor - sameEmi.totalInterestMinor;
  int get interestSavedLowerEmi =>
      now.totalInterestMinor - lowerEmi.totalInterestMinor;
}

/// What paying [extraMinor] now does to [loan]. Null when the loan has no
/// EMI schedule, or the extra would clear it (that is a pay-off).
PrepaymentPreview? previewPrepayment(
    Loan loan, int extraMinor, DateTime today) {
  if (!loan.hasInstalments || loan.interestOnly || extraMinor <= 0) return null;
  final left = loan.outstandingMinor - extraMinor;
  if (left <= 0) return null;
  final current = loan.remainingSchedule(today);
  if (!current.paysOff || current.months <= 0) return null;
  final first = loan.nextDueDate ?? forecastDate(today);

  final same = buildLoanSchedule(
    outstandingMinor: left,
    annualRateBps: loan.annualRateBps,
    emiMinor: loan.emiMinor!,
    firstDue: first,
    daily: loan.dailyInterest,
  );
  var lowerEmi = emiMinor(
    principalMinor: left,
    annualRateBps: loan.annualRateBps,
    months: current.months,
  );
  var lower = buildLoanSchedule(
    outstandingMinor: left,
    annualRateBps: loan.annualRateBps,
    emiMinor: lowerEmi,
    firstDue: first,
    daily: loan.dailyInterest,
  );
  // Rounding can leave a few paise for one more month: round the EMI up a
  // rupee at a time until it ends on the same date.
  for (var i = 0; i < 50 && lower.months > current.months; i++) {
    lowerEmi += 100;
    lower = buildLoanSchedule(
      outstandingMinor: left,
      annualRateBps: loan.annualRateBps,
      emiMinor: lowerEmi,
      firstDue: first,
      daily: loan.dailyInterest,
    );
  }
  return PrepaymentPreview(
    now: PrepaymentOption(
      emiMinor: loan.emiMinor!,
      monthsLeft: current.months,
      payoffDate: current.payoffDate,
      totalInterestMinor: current.totalInterestMinor,
    ),
    sameEmi: PrepaymentOption(
      emiMinor: loan.emiMinor!,
      monthsLeft: same.months,
      payoffDate: same.payoffDate,
      totalInterestMinor: same.totalInterestMinor,
    ),
    lowerEmi: PrepaymentOption(
      emiMinor: lowerEmi,
      monthsLeft: lower.months,
      payoffDate: lower.payoffDate,
      totalInterestMinor: lower.totalInterestMinor,
    ),
  );
}
