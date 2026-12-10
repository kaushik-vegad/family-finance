import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/loan_math.dart';

void main() {
  group('interest and instalment', () {
    test('monthly interest on the reducing balance, rounded half up', () {
      expect(monthlyInterestMinor(10000000, 1200), 100000);
      expect(monthlyInterestMinor(50, 1200), 1);
      expect(monthlyInterestMinor(10000000, 0), 0);
      expect(monthlyInterestMinor(0, 1200), 0);
    });

    test('the standard EMI figure for 1 lakh at 12% over 12 months', () {
      final emi = emiMinor(
        principalMinor: 10000000,
        annualRateBps: 1200,
        months: 12,
      );
      // Banks quote 8,884.88.
      expect(emi, inInclusiveRange(888480, 888490));
    });

    test('an interest-free loan divides evenly, rounding up', () {
      expect(
          emiMinor(principalMinor: 1200000, annualRateBps: 0, months: 12),
          100000);
      expect(
          emiMinor(principalMinor: 1000000, annualRateBps: 0, months: 3),
          333334);
    });
  });

  group('schedule', () {
    final emi = emiMinor(
      principalMinor: 10000000,
      annualRateBps: 1200,
      months: 12,
    );
    final schedule = buildLoanSchedule(
      outstandingMinor: 10000000,
      annualRateBps: 1200,
      emiMinor: emi,
      firstDue: DateTime(2026, 12, 5),
    );

    test('clears the loan in the planned months', () {
      expect(schedule.paysOff, isTrue);
      expect(schedule.months, 12);
      expect(schedule.rows.last.balanceMinor, 0);
      expect(schedule.rows.first.date, DateTime(2026, 12, 5));
      expect(schedule.rows.last.date, DateTime(2027, 11, 5));
      expect(schedule.payoffDate, DateTime(2027, 11, 5));
    });

    test('the first row splits interest and principal', () {
      final first = schedule.rows.first;
      expect(first.interestMinor, 100000);
      expect(first.principalMinor, emi - 100000);
      expect(first.balanceMinor, 10000000 - (emi - 100000));
    });

    test('principal adds up to what was owed and totals agree', () {
      final principal =
          schedule.rows.fold<int>(0, (sum, row) => sum + row.principalMinor);
      expect(principal, 10000000);
      expect(schedule.totalPaidMinor,
          10000000 + schedule.totalInterestMinor);
      expect(schedule.totalInterestMinor, greaterThan(600000));
    });

    test('keeps the day of the month through short months', () {
      final s = buildLoanSchedule(
        outstandingMinor: 400000,
        annualRateBps: 0,
        emiMinor: 100000,
        firstDue: DateTime(2027, 1, 31),
      );
      expect(s.rows.map((r) => r.date).toList(), [
        DateTime(2027, 1, 31),
        DateTime(2027, 2, 28),
        DateTime(2027, 3, 31),
        DateTime(2027, 4, 30),
      ]);
    });

    test('the last payment is smaller when needed', () {
      final s = buildLoanSchedule(
        outstandingMinor: 250000,
        annualRateBps: 0,
        emiMinor: 100000,
        firstDue: DateTime(2026, 12, 1),
      );
      expect(s.rows.map((r) => r.paymentMinor).toList(),
          [100000, 100000, 50000]);
      expect(s.totalInterestMinor, 0);
    });

    test('an instalment that does not cover the interest never pays off', () {
      final s = buildLoanSchedule(
        outstandingMinor: 10000000,
        annualRateBps: 1200,
        emiMinor: 90000,
        firstDue: DateTime(2026, 12, 1),
      );
      expect(s.paysOff, isFalse);
      expect(s.rows, isEmpty);
    });

    test('nothing owed means nothing to schedule', () {
      final s = buildLoanSchedule(
        outstandingMinor: 0,
        annualRateBps: 1200,
        emiMinor: 100000,
        firstDue: DateTime(2026, 12, 1),
      );
      expect(s.rows, isEmpty);
      expect(s.paysOff, isTrue);
    });
  });

  group('part payment what-if', () {
    final emi = emiMinor(
      principalMinor: 10000000,
      annualRateBps: 1200,
      months: 12,
    );

    test('a lump sum shortens the loan and saves interest', () {
      final result = prepaymentWhatIf(
        outstandingMinor: 10000000,
        annualRateBps: 1200,
        emiMinor: emi,
        firstDue: DateTime(2026, 12, 5),
        lumpSumMinor: 5000000,
      );
      expect(result.before.months, 12);
      expect(result.after.paysOff, isTrue);
      expect(result.after.months, 6);
      expect(result.monthsSaved, 6);
      expect(result.interestSavedMinor, greaterThan(0));
      expect(result.interestSavedMinor,
          result.before.totalInterestMinor - result.after.totalInterestMinor);
    });

    test('paying more every month also shortens it', () {
      final result = prepaymentWhatIf(
        outstandingMinor: 10000000,
        annualRateBps: 1200,
        emiMinor: emi,
        firstDue: DateTime(2026, 12, 5),
        extraMonthlyMinor: 500000,
      );
      expect(result.monthsSaved, greaterThan(0));
      expect(result.interestSavedMinor, greaterThan(0));
    });

    test('doing nothing saves nothing', () {
      final result = prepaymentWhatIf(
        outstandingMinor: 10000000,
        annualRateBps: 1200,
        emiMinor: emi,
        firstDue: DateTime(2026, 12, 5),
      );
      expect(result.monthsSaved, 0);
      expect(result.interestSavedMinor, 0);
    });

    test('a lump sum that clears the loan leaves nothing to pay', () {
      final result = prepaymentWhatIf(
        outstandingMinor: 10000000,
        annualRateBps: 1200,
        emiMinor: emi,
        firstDue: DateTime(2026, 12, 5),
        lumpSumMinor: 20000000,
      );
      expect(result.after.rows, isEmpty);
      expect(result.after.paysOff, isTrue);
      expect(result.monthsSaved, 12);
    });
  });

  group('splitPayment', () {
    test('interest first, the rest is principal', () {
      final split = splitPayment(
        paymentMinor: 888488,
        outstandingMinor: 10000000,
        annualRateBps: 1200,
      );
      expect(split.interestMinor, 100000);
      expect(split.principalMinor, 788488);
    });

    test('a payment smaller than the interest is all interest', () {
      final split = splitPayment(
        paymentMinor: 50000,
        outstandingMinor: 10000000,
        annualRateBps: 1200,
      );
      expect(split.interestMinor, 50000);
      expect(split.principalMinor, 0);
    });

    test('principal never goes past what is owed', () {
      final split = splitPayment(
        paymentMinor: 300000,
        outstandingMinor: 100000,
        annualRateBps: 0,
      );
      expect(split.interestMinor, 0);
      expect(split.principalMinor, 100000);
    });
  });

  test('durationLabel', () {
    expect(durationLabel(27), '2 years 3 months');
    expect(durationLabel(12), '1 year');
    expect(durationLabel(1), '1 month');
    expect(durationLabel(0), '0 months');
  });
}
