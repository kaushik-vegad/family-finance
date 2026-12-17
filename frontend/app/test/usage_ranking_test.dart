import 'package:family_finance/models/usage_ranking.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> entry(
  String kind,
  String account,
  String category,
  String date, {
  bool reversal = false,
}) =>
    {
      'transaction_type': kind,
      'account_id': account,
      'category_name': category,
      'transaction_date': date,
      'reversal_of_id': reversal ? 'x' : null,
    };

void main() {
  final today = DateTime(2026, 12, 17);

  test('puts the most used account first, for that kind of entry', () {
    final usage = UsageRanking.fromRows([
      entry('expense', 'wallet', 'Groceries', '2026-12-01'),
      entry('expense', 'card', 'Fuel', '2026-12-02'),
      entry('expense', 'card', 'Fuel', '2026-12-03'),
      entry('income', 'bank', 'Salary', '2026-12-01'),
    ], today: today);

    expect(usage.rankAccounts('expense', ['bank', 'wallet', 'card']),
        ['card', 'wallet', 'bank']);
    expect(usage.topAccount('expense', ['bank', 'wallet', 'card']), 'card');
    // Income is learned separately: the salary account, not the card.
    expect(usage.topAccount('income', ['bank', 'wallet', 'card']), 'bank');
  });

  test('breaks a tie by what was used most recently', () {
    final usage = UsageRanking.fromRows([
      entry('expense', 'wallet', 'Groceries', '2026-12-01'),
      entry('expense', 'card', 'Fuel', '2026-12-10'),
    ], today: today);
    expect(usage.rankAccounts('expense', ['wallet', 'card']),
        ['card', 'wallet']);
  });

  test('keeps the order of what was never used', () {
    final usage = UsageRanking.fromRows([
      entry('expense', 'card', 'Fuel', '2026-12-10'),
    ], today: today);
    expect(usage.rankAccounts('expense', ['a', 'card', 'b', 'c']),
        ['card', 'a', 'b', 'c']);
  });

  test('chooses nothing when there is no history', () {
    expect(UsageRanking.empty.topAccount('expense', ['a', 'b']), isNull);
    expect(UsageRanking.empty.topCategory('expense', ['Groceries']), isNull);
    expect(UsageRanking.empty.rankAccounts('expense', ['a', 'b']), ['a', 'b']);
  });

  test('finds the most used category, whatever its capitals', () {
    final usage = UsageRanking.fromRows([
      entry('expense', 'card', 'groceries', '2026-12-01'),
      entry('expense', 'card', 'Groceries ', '2026-12-02'),
      entry('expense', 'card', 'Fuel', '2026-12-03'),
    ], today: today);
    expect(usage.topCategory('expense', ['Fuel', 'Groceries']), 'Groceries');
    expect(usage.categoryUses('expense', 'GROCERIES'), 2);
  });

  test('looks back 90 days and no further', () {
    final usage = UsageRanking.fromRows([
      entry('expense', 'old', 'Rent', '2026-08-01'),
      entry('expense', 'new', 'Fuel', '2026-12-01'),
    ], today: today);
    expect(usage.accountUses('expense', 'old'), 0);
    expect(usage.accountUses('expense', 'new'), 1);
  });

  test('ignores reversal entries', () {
    final usage = UsageRanking.fromRows([
      entry('expense', 'card', 'Fuel', '2026-12-01', reversal: true),
    ], today: today);
    expect(usage.isEmpty, isTrue);
  });

  test('survives being kept on the phone', () {
    final usage = UsageRanking.fromRows([
      entry('expense', 'card', 'Fuel', '2026-12-01'),
      entry('expense', 'card', 'Fuel', '2026-12-02'),
    ], today: today);
    final back = UsageRanking.fromJson(usage.toJson());
    expect(back.accountUses('expense', 'card'), 2);
    expect(back.topCategory('expense', ['Rent', 'Fuel']), 'Fuel');
  });
}
