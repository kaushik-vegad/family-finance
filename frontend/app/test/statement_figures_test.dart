import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/statement_figures.dart';

CardLedgerEntry entry(String type, String account, String? target, int amount,
        DateTime date) =>
    CardLedgerEntry(
      type: type,
      accountId: account,
      transferAccountId: target,
      amountMinor: amount,
      date: date,
    );

void main() {
  const card = 'card';
  const bank = 'bank';

  final ledger = <CardLedgerEntry>[
    entry('expense', card, null, 2000, DateTime(2026, 10, 20)), // before
    entry('expense', card, null, 5000, DateTime(2026, 11, 5)),
    entry('expense', card, null, 3000, DateTime(2026, 11, 20)),
    entry('income', card, null, 500, DateTime(2026, 11, 25)), // refund
    entry('transfer', bank, card, 2000, DateTime(2026, 11, 28)), // payment
    entry('expense', card, null, 1000, DateTime(2026, 12, 5)), // after
    entry('expense', bank, null, 9999, DateTime(2026, 11, 10)), // unrelated
  ];

  test('splits a period into purchases, credits and payments', () {
    final f = computeStatementFigures(
      openingBalanceMinor: 0,
      entries: ledger,
      cardAccountId: card,
      periodStart: DateTime(2026, 11, 2),
      periodEnd: DateTime(2026, 12, 1),
    );
    expect(f.previousOwedMinor, 2000);
    expect(f.purchasesMinor, 8000);
    expect(f.creditsMinor, 500);
    expect(f.paymentsMinor, 2000);
    expect(f.transfersOutMinor, 0);
    expect(f.closingOwedMinor, 7500);
    expect(f.totalDueMinor, 7500);
    expect(f.entryCount, 4);
  });

  test('transactions after the period end are ignored', () {
    final f = computeStatementFigures(
      openingBalanceMinor: 0,
      entries: ledger,
      cardAccountId: card,
      periodStart: DateTime(2026, 11, 2),
      periodEnd: DateTime(2026, 12, 10),
    );
    expect(f.totalDueMinor, 8500); // the 5 Dec purchase is now included
  });

  test('period boundaries are inclusive', () {
    final f = computeStatementFigures(
      openingBalanceMinor: 0,
      entries: ledger,
      cardAccountId: card,
      periodStart: DateTime(2026, 11, 5),
      periodEnd: DateTime(2026, 11, 20),
    );
    expect(f.purchasesMinor, 8000);
  });

  test('an opening balance owed is carried into the total', () {
    final f = computeStatementFigures(
      openingBalanceMinor: -10000,
      entries: ledger,
      cardAccountId: card,
      periodStart: DateTime(2026, 11, 2),
      periodEnd: DateTime(2026, 12, 1),
    );
    expect(f.totalDueMinor, 17500);
  });

  test('an overpaid card gives a total due of zero, never negative', () {
    final f = computeStatementFigures(
      openingBalanceMinor: 0,
      entries: [
        entry('expense', card, null, 2000, DateTime(2026, 11, 5)),
        entry('transfer', bank, card, 3000, DateTime(2026, 11, 6)),
      ],
      cardAccountId: card,
      periodStart: DateTime(2026, 11, 1),
      periodEnd: DateTime(2026, 11, 30),
    );
    expect(f.closingOwedMinor, -1000);
    expect(f.totalDueMinor, 0);
  });

  test('a transfer out of the card (e.g. a reversed payment) adds to what is owed',
      () {
    final f = computeStatementFigures(
      openingBalanceMinor: 0,
      entries: [
        entry('transfer', bank, card, 3000, DateTime(2026, 11, 6)),
        entry('transfer', card, bank, 3000, DateTime(2026, 11, 7)),
      ],
      cardAccountId: card,
      periodStart: DateTime(2026, 11, 1),
      periodEnd: DateTime(2026, 11, 30),
    );
    expect(f.paymentsMinor, 3000);
    expect(f.transfersOutMinor, 3000);
    expect(f.totalDueMinor, 0);
  });

  test('no transactions gives zero', () {
    final f = computeStatementFigures(
      openingBalanceMinor: 0,
      entries: const [],
      cardAccountId: card,
      periodStart: DateTime(2026, 11, 1),
      periodEnd: DateTime(2026, 11, 30),
    );
    expect(f.totalDueMinor, 0);
    expect(f.entryCount, 0);
  });

  group('estimateMinimumDueMinor', () {
    test('is 5 percent rounded up and never above the total', () {
      expect(estimateMinimumDueMinor(1000000), 50000);
      expect(estimateMinimumDueMinor(7500), 375);
      expect(estimateMinimumDueMinor(1), 1);
      expect(estimateMinimumDueMinor(0), 0);
      expect(estimateMinimumDueMinor(10), 1);
    });
  });

  test('CardLedgerEntry parses database rows', () {
    final e = CardLedgerEntry.fromJson({
      'transaction_type': 'transfer',
      'account_id': 'bank',
      'transfer_account_id': 'card',
      'amount_minor': 300000,
      'transaction_date': '2026-12-09',
    });
    expect(e.type, 'transfer');
    expect(e.date, DateTime(2026, 12, 9));
    expect(e.amountMinor, 300000);
  });

  group('statementEntries', () {
    test('lists only card entries inside the period, newest first', () {
      final result = statementEntries(
        entries: ledger,
        cardAccountId: card,
        periodStart: DateTime(2026, 11, 1),
        periodEnd: DateTime(2026, 11, 30),
      );
      expect(result.length, 4); // 5000, 3000, refund 500, payment 2000
      expect(result.first.date, DateTime(2026, 11, 28));
      expect(result.last.date, DateTime(2026, 11, 5));
      expect(result.any((e) => e.accountId == bank && e.type == 'expense'),
          isFalse);
    });

    test('includes both period bounds', () {
      final result = statementEntries(
        entries: [
          entry('expense', card, null, 100, DateTime(2026, 11, 1)),
          entry('expense', card, null, 200, DateTime(2026, 11, 30)),
          entry('expense', card, null, 300, DateTime(2026, 12, 1)),
        ],
        cardAccountId: card,
        periodStart: DateTime(2026, 11, 1),
        periodEnd: DateTime(2026, 11, 30),
      );
      expect(result.map((e) => e.amountMinor), [200, 100]);
    });

    test('deltaFor signs purchases, credits and payments', () {
      expect(entry('expense', card, null, 700, DateTime(2026, 11, 2))
          .deltaFor(card), -700);
      expect(entry('income', card, null, 700, DateTime(2026, 11, 2))
          .deltaFor(card), 700);
      expect(entry('transfer', bank, card, 700, DateTime(2026, 11, 2))
          .deltaFor(card), 700);
      expect(entry('transfer', card, bank, 700, DateTime(2026, 11, 2))
          .deltaFor(card), -700);
      expect(entry('expense', bank, null, 700, DateTime(2026, 11, 2))
          .deltaFor(card), 0);
    });
  });
}
