import 'package:family_finance/models/loan.dart';
import 'package:family_finance/models/loan_math.dart';
import 'package:family_finance/models/loan_prepayment.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final today = DateTime(2026, 12, 18);
  const outstanding = 300000000; // ₹30 lakh
  final emi =
      emiMinor(principalMinor: outstanding, annualRateBps: 850, months: 240);
  final loan = Loan(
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
    tenureMonths: 240,
    emiMinor: emi,
    nextDueDate: DateTime(2027, 1, 5),
  );

  test('paying extra: same EMI ends sooner, lower EMI ends on time', () {
    final preview = previewPrepayment(loan, 20000000, today)!; // ₹2 lakh
    expect(preview.now.monthsLeft, 240);
    expect(preview.sameEmi.emiMinor, emi);
    expect(preview.sameEmi.monthsLeft, lessThan(240));
    expect(preview.lowerEmi.emiMinor, lessThan(emi));
    expect(preview.lowerEmi.monthsLeft, 240);
    expect(preview.interestSavedSameEmi,
        greaterThan(preview.interestSavedLowerEmi));
    expect(preview.interestSavedLowerEmi, greaterThan(0));
  });

  test('nothing to preview for zero, or for clearing the loan', () {
    expect(previewPrepayment(loan, 0, today), isNull);
    expect(previewPrepayment(loan, outstanding, today), isNull);
  });
}
