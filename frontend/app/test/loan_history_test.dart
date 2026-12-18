import 'package:family_finance/models/loan.dart';
import 'package:family_finance/models/loan_history.dart';
import 'package:flutter_test/flutter_test.dart';

Loan loanOf(LoanKind kind, {int? emi = 5000000, String name = 'Home loan'}) =>
    Loan(
      accountId: 'loan',
      householdId: 'h',
      name: name,
      currencyCode: 'INR',
      kind: kind,
      principalMinor: 100000000,
      annualRateBps: 850,
      balanceMinor: -90000000,
      startDate: DateTime(2025, 1, 5),
      isClosed: false,
      emiMinor: emi,
    );

var _n = 0;
Map<String, dynamic> tx(String type, String from, int amount, String date,
        {String? to, String? description, String? reversalOf, String? id}) =>
    {
      'id': id ?? 't${_n++}',
      'transaction_type': type,
      'account_id': from,
      'transfer_account_id': to,
      'amount_minor': amount,
      'transaction_date': date,
      'description': description,
      'reversal_of_id': reversalOf,
    };

void main() {
  test('an EMI is principal and interest put back together', () {
    final loan = loanOf(LoanKind.bankLoan);
    final history = loanHistory(loan, [
      tx('transfer', 'bank', 4300000, '2026-12-05', to: 'loan'),
      tx('expense', 'bank', 700000, '2026-12-05',
          description: 'Interest: Home loan'),
      tx('transfer', 'bank', 4320000, '2026-11-05', to: 'loan'),
      tx('expense', 'bank', 680000, '2026-11-05',
          description: 'Interest: Home loan'),
      tx('transfer', 'loan', 100000000, '2025-01-05', to: 'bank'),
    ]);
    expect(history, hasLength(3));
    final dec = history.first;
    expect(dec.date, DateTime(2026, 12, 5));
    expect(dec.kind, LoanMovementKind.paid);
    expect(dec.principalMinor, 4300000);
    expect(dec.interestMinor, 700000);
    expect(dec.totalMinor, 5000000);
    expect(dec.otherAccountId, 'bank');
    expect(dec.transactions, hasLength(2));
    expect(loanMovementLabel(dec.kind, loan), 'EMI paid');
    expect(history.last.kind, LoanMovementKind.received);
    expect(loanMovementLabel(history.last.kind, loan), 'Loan received');
  });

  test('money lent and repayments received', () {
    final loan = loanOf(LoanKind.lent, emi: null, name: 'Lent to Ravi');
    final history = loanHistory(loan, [
      tx('transfer', 'bank', 2500000, '2026-11-01', to: 'loan'),
      tx('transfer', 'loan', 500000, '2026-12-01', to: 'wallet'),
      tx('income', 'wallet', 20000, '2026-12-01',
          description: 'Interest: Lent to Ravi'),
    ]);
    expect(history, hasLength(2));
    expect(history.first.kind, LoanMovementKind.repaid);
    expect(history.first.totalMinor, 520000);
    expect(loanMovementLabel(history.first.kind, loan), 'Repayment received');
    expect(history.last.kind, LoanMovementKind.lent);
    expect(loanMovementLabel(history.last.kind, loan), 'Money lent');
  });

  test('reversed entries and their reversals are left out', () {
    final loan = loanOf(LoanKind.bankLoan);
    final history = loanHistory(loan, [
      tx('transfer', 'bank', 5000000, '2026-12-05', to: 'loan', id: 'wrong'),
      tx('transfer', 'loan', 5000000, '2026-12-06',
          to: 'bank', reversalOf: 'wrong'),
      tx('transfer', 'bank', 4300000, '2026-12-06', to: 'loan'),
    ]);
    expect(history, hasLength(1));
    expect(history.single.principalMinor, 4300000);
  });

  test('interest for another loan is not counted', () {
    final loan = loanOf(LoanKind.bankLoan);
    final history = loanHistory(loan, [
      tx('expense', 'bank', 700000, '2026-12-05',
          description: 'Interest: Car loan'),
    ]);
    expect(history, isEmpty);
  });
}
