import 'package:family_finance/models/loan.dart';
import 'package:family_finance/models/loan_math.dart';
import 'package:family_finance/models/loan_rate_change.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final today = DateTime(2026, 12, 18);
  // ₹30 lakh left at 8.5% over 240 months.
  const outstanding = 300000000;
  final emi = emiMinor(
      principalMinor: outstanding, annualRateBps: 850, months: 240);
  Loan loan({int? tenure = 240, int? emiValue}) => Loan(
        accountId: 'loan',
        householdId: 'h',
        name: 'Home loan',
        currencyCode: 'INR',
        kind: LoanKind.bankLoan,
        principalMinor: outstanding,
        annualRateBps: 850,
        balanceMinor: -outstanding,
        startDate: DateTime(2026, 12, 1),
        isClosed: false,
        tenureMonths: tenure,
        emiMinor: emiValue ?? emi,
        nextDueDate: DateTime(2027, 1, 5),
      );

  test('a rate rise: keep the EMI and the loan runs longer', () {
    final preview = previewRateChange(loan(), 900, today)!;
    expect(preview.oldMonthsLeft, 240);
    expect(preview.keepEmi.possible, isTrue);
    expect(preview.keepEmi.emiMinor, emi);
    expect(preview.keepEmi.monthsLeft, greaterThan(240));
    expect(preview.tenureWhenKeepingEmi(loan()), preview.keepEmi.monthsLeft);
  });

  test('a rate rise: keep the tenure and the EMI goes up', () {
    final preview = previewRateChange(loan(), 900, today)!;
    expect(preview.keepTenure.possible, isTrue);
    expect(preview.keepTenure.emiMinor, greaterThan(emi));
    expect(preview.keepTenure.monthsLeft, 240);
  });

  test('a rate cut: shorter loan, or a smaller EMI', () {
    final preview = previewRateChange(loan(), 800, today)!;
    expect(preview.keepEmi.monthsLeft, lessThan(240));
    expect(preview.keepTenure.emiMinor, lessThan(emi));
    expect(preview.keepEmi.totalInterestMinor,
        lessThan(preview.oldInterestMinor));
  });

  test('keeping an EMI that no longer covers the interest is not offered', () {
    // EMI of ₹22,000 on ₹30 lakh: at 9% the interest alone is ₹22,500.
    final preview =
        previewRateChange(loan(emiValue: 2200000), 900, today)!;
    expect(preview.keepEmi.possible, isFalse);
    expect(preview.keepEmi.problem, contains('never end'));
  });

  test('keeping the EMI past 50 years is not offered', () {
    // Just above the interest at 9%: it would take centuries.
    final preview =
        previewRateChange(loan(emiValue: 2260000), 900, today)!;
    expect(preview.keepEmi.possible, isFalse);
    expect(preview.keepEmi.problem, contains('50 years'));
  });

  test('no EMI: nothing to preview', () {
    final noEmi = Loan(
      accountId: 'loan',
      householdId: 'h',
      name: 'Borrowed',
      currencyCode: 'INR',
      kind: LoanKind.borrowed,
      principalMinor: 100000,
      annualRateBps: 0,
      balanceMinor: -100000,
      startDate: DateTime(2026, 1, 1),
      isClosed: false,
    );
    expect(previewRateChange(noEmi, 900, today), isNull);
  });
}
