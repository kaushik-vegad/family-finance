// What a new interest rate does to a floating-rate loan.
//
// When the rate changes, a bank either keeps the EMI and changes how many
// months are left, or keeps the end date and changes the EMI. Both are
// worked out here so the person can choose.
//
// Pure Dart so it can be unit tested.

import 'cash_forecast.dart' show forecastDate;
import 'loan.dart';
import 'loan_math.dart';

/// The most months a loan's terms can hold (the database limit).
const maxLoanTenureMonths = 600;

class RateChangeOption {
  const RateChangeOption({
    required this.emiMinor,
    required this.monthsLeft,
    required this.payoffDate,
    required this.totalInterestMinor,
    required this.possible,
    this.problem,
  });

  final int emiMinor;
  final int monthsLeft;
  final DateTime? payoffDate;
  final int totalInterestMinor;

  /// False when this choice cannot work, with [problem] saying why.
  final bool possible;
  final String? problem;
}

class RateChangePreview {
  const RateChangePreview({
    required this.oldRateBps,
    required this.newRateBps,
    required this.oldEmiMinor,
    required this.oldMonthsLeft,
    required this.oldInterestMinor,
    required this.keepEmi,
    required this.keepTenure,
  });

  final int oldRateBps;
  final int newRateBps;
  final int oldEmiMinor;
  final int oldMonthsLeft;
  final int oldInterestMinor;

  /// Same EMI; the number of months left changes.
  final RateChangeOption keepEmi;

  /// Same end date; the EMI changes.
  final RateChangeOption keepTenure;

  /// What the loan's total tenure becomes when the EMI is kept: the months
  /// already paid plus the new months left.
  int tenureWhenKeepingEmi(Loan loan) {
    final total = loan.tenureMonths;
    if (total == null) return keepEmi.monthsLeft;
    final paid = (total - oldMonthsLeft).clamp(0, total);
    return paid + keepEmi.monthsLeft;
  }
}

/// The two ways [loan] can follow a new rate of [newRateBps], from the
/// balance outstanding now. Null when the loan has no EMI to change.
RateChangePreview? previewRateChange(
  Loan loan,
  int newRateBps,
  DateTime today,
) {
  if (!loan.hasInstalments ||
      loan.interestOnly ||
      loan.outstandingMinor <= 0) {
    return null;
  }
  final first = loan.nextDueDate ?? forecastDate(today);
  final current = loan.remainingSchedule(today);
  final oldMonths = current.paysOff ? current.months : 0;

  final sameEmi = buildLoanSchedule(
    outstandingMinor: loan.outstandingMinor,
    annualRateBps: newRateBps,
    emiMinor: loan.emiMinor!,
    firstDue: first,
    daily: loan.dailyInterest,
  );
  final keepEmi = sameEmi.paysOff
      ? RateChangeOption(
          emiMinor: loan.emiMinor!,
          monthsLeft: sameEmi.months,
          payoffDate: sameEmi.payoffDate,
          totalInterestMinor: sameEmi.totalInterestMinor,
          possible: true,
        )
      : RateChangeOption(
          emiMinor: 0,
          monthsLeft: 0,
          payoffDate: null,
          totalInterestMinor: 0,
          possible: false,
          problem: loan.emiMinor! <=
                  monthlyInterestMinor(loan.outstandingMinor, newRateBps)
              ? 'The current EMI would not cover the interest at this '
                  'rate, so the loan would never end.'
              : 'Keeping this EMI would stretch the loan past 50 years.',
        );

  RateChangeOption keepTenure;
  if (oldMonths <= 0) {
    keepTenure = const RateChangeOption(
      emiMinor: 0,
      monthsLeft: 0,
      payoffDate: null,
      totalInterestMinor: 0,
      possible: false,
      problem: 'There is no end date to keep yet.',
    );
  } else {
    final newEmi = emiMinor(
      principalMinor: loan.outstandingMinor,
      annualRateBps: newRateBps,
      months: oldMonths,
    );
    final schedule = buildLoanSchedule(
      outstandingMinor: loan.outstandingMinor,
      annualRateBps: newRateBps,
      emiMinor: newEmi,
      firstDue: first,
      daily: loan.dailyInterest,
    );
    keepTenure = RateChangeOption(
      emiMinor: newEmi,
      monthsLeft: schedule.months,
      payoffDate: schedule.payoffDate,
      totalInterestMinor: schedule.totalInterestMinor,
      possible: schedule.paysOff,
    );
  }

  final preview = RateChangePreview(
    oldRateBps: loan.annualRateBps,
    newRateBps: newRateBps,
    oldEmiMinor: loan.emiMinor!,
    oldMonthsLeft: oldMonths,
    oldInterestMinor: current.paysOff ? current.totalInterestMinor : 0,
    keepEmi: keepEmi,
    keepTenure: keepTenure,
  );
  if (keepEmi.possible &&
      preview.tenureWhenKeepingEmi(loan) > maxLoanTenureMonths) {
    return RateChangePreview(
      oldRateBps: preview.oldRateBps,
      newRateBps: preview.newRateBps,
      oldEmiMinor: preview.oldEmiMinor,
      oldMonthsLeft: preview.oldMonthsLeft,
      oldInterestMinor: preview.oldInterestMinor,
      keepEmi: const RateChangeOption(
        emiMinor: 0,
        monthsLeft: 0,
        payoffDate: null,
        totalInterestMinor: 0,
        possible: false,
        problem: 'Keeping this EMI would stretch the loan past 50 years.',
      ),
      keepTenure: keepTenure,
    );
  }
  return preview;
}

/// A rate change as it was recorded.
class LoanRateChangeRecord {
  const LoanRateChangeRecord({
    required this.effectiveDate,
    required this.oldRateBps,
    required this.newRateBps,
    required this.keptEmi,
    required this.oldEmiMinor,
    required this.newEmiMinor,
    required this.oldTenureMonths,
    required this.newTenureMonths,
  });

  factory LoanRateChangeRecord.fromJson(Map<String, dynamic> row) {
    int? asInt(Object? v) =>
        v == null ? null : (v is num ? v.toInt() : int.tryParse('$v'));
    final date = row['effective_date']?.toString() ?? '';
    return LoanRateChangeRecord(
      effectiveDate: DateTime.tryParse(
              date.length >= 10 ? date.substring(0, 10) : date) ??
          DateTime(1970),
      oldRateBps: asInt(row['old_rate_bps']) ?? 0,
      newRateBps: asInt(row['new_rate_bps']) ?? 0,
      keptEmi: row['kept'] == 'emi',
      oldEmiMinor: asInt(row['old_emi_minor']),
      newEmiMinor: asInt(row['new_emi_minor']),
      oldTenureMonths: asInt(row['old_tenure_months']),
      newTenureMonths: asInt(row['new_tenure_months']),
    );
  }

  final DateTime effectiveDate;
  final int oldRateBps;
  final int newRateBps;
  final bool keptEmi;
  final int? oldEmiMinor;
  final int? newEmiMinor;
  final int? oldTenureMonths;
  final int? newTenureMonths;
}

/// "8.50%" from basis points.
String rateBpsLabel(int bps) =>
    '${bps ~/ 100}.${(bps % 100).toString().padLeft(2, '0')}%';
