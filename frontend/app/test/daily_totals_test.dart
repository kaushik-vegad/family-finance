import 'package:family_finance/models/daily_totals.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> row(String id, String date, int amount,
        {String type = 'expense',
        String currency = 'INR',
        String? reversalOf}) =>
    {
      'id': id,
      'transaction_type': type,
      'currency_code': currency,
      'transaction_date': date,
      'amount_minor': amount,
      'reversal_of_id': reversalOf,
    };

void main() {
  final december = DateTime(2026, 12, 10);

  test('has one slot per day of the month', () {
    final totals = dailyTotalsMinor(
        rows: [], month: december, type: 'expense', currency: 'INR');
    expect(totals.length, 31);
    expect(totals.every((v) => v == 0), isTrue);
    expect(
        dailyTotalsMinor(
                rows: [],
                month: DateTime(2028, 2, 1),
                type: 'expense',
                currency: 'INR')
            .length,
        29);
  });

  test('adds up expenses by day', () {
    final totals = dailyTotalsMinor(
      rows: [
        row('a', '2026-12-08', 324000),
        row('b', '2026-12-08', 1000),
        row('c', '2026-12-01', 500),
      ],
      month: december,
      type: 'expense',
      currency: 'INR',
    );
    expect(totals[7], 325000);
    expect(totals[0], 500);
  });

  test('skips other types, currencies, months, reversals and reversed rows',
      () {
    final totals = dailyTotalsMinor(
      rows: [
        row('a', '2026-12-05', 100, type: 'income'),
        row('b', '2026-12-05', 100, currency: 'USD'),
        row('c', '2026-11-30', 100),
        row('d', '2026-12-05', 100, reversalOf: 'x'),
        row('e', '2026-12-05', 100),
        row('f', '2026-12-05', 700),
      ],
      month: december,
      type: 'expense',
      currency: 'INR',
      reversedIds: {'e'},
    );
    expect(totals[4], 700);
    expect(totals.fold<int>(0, (a, b) => a + b), 700);
  });
}
