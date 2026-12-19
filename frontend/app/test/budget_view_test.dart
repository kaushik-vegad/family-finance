import 'package:family_finance/models/budget_view.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final dec = DateTime(2026, 12);

  test('groups read from the database, flexible by default', () {
    expect(budgetGroupOf('fixed'), BudgetGroup.fixed);
    expect(budgetGroupOf('occasional'), BudgetGroup.occasional);
    expect(budgetGroupOf(null), BudgetGroup.flexible);
    expect(budgetGroupOf('weird'), BudgetGroup.flexible);
  });

  test('month progress and days left', () {
    expect(monthProgress(dec, DateTime(2026, 12, 31)), 1.0);
    expect(monthProgress(dec, DateTime(2027, 1, 5)), 1.0);
    expect(monthProgress(dec, DateTime(2026, 11, 30)), 0.0);
    expect(monthProgress(dec, DateTime(2026, 12, 19)), closeTo(19 / 31, 1e-9));
    expect(daysLeftIn(dec, DateTime(2026, 12, 19)), 13);
    expect(daysLeftIn(dec, DateTime(2027, 1, 2)), 0);
  });

  group('paceState', () {
    PaceState at(int spent, int available, int day) => paceState(
        spent: spent,
        available: available,
        month: dec,
        today: DateTime(2026, 12, day));

    test('over when more was spent than there was', () {
      expect(at(225050, 100000, 19), PaceState.over);
    });
    test('heading over when well ahead of an even pace', () {
      // 19 of 31 days: even pace is 61%; 90% used is heading over.
      expect(at(360550, 400000, 19), PaceState.headingOver);
    });
    test('on track when at or under an even pace', () {
      expect(at(20000, 500000, 19), PaceState.onTrack);
      expect(at(240000, 400000, 19), PaceState.onTrack);
    });
    test('too early in the month to judge', () {
      expect(at(90000, 100000, 2), PaceState.onTrack);
    });
  });

  test('rebalance covers the biggest over-spend from the most left', () {
    final move = suggestRebalance(const [
      BudgetLine('Groceries', 100000, 225050),
      BudgetLine('Shopping', 500000, 26700),
      BudgetLine('Food', 100000, 0),
    ])!;
    expect(move.from, 'Shopping');
    expect(move.to, 'Groceries');
    expect(move.amount, 125050);
  });

  test('rebalance moves only what is spare', () {
    final move = suggestRebalance(const [
      BudgetLine('Groceries', 100000, 300000),
      BudgetLine('Food', 100000, 50000),
    ])!;
    expect(move.amount, 50000);
  });

  test('no rebalance when nothing is over or nothing is spare', () {
    expect(suggestRebalance(const [BudgetLine('A', 100, 50)]), isNull);
    expect(suggestRebalance(const [BudgetLine('A', 100, 150)]), isNull);
  });

  test('suggested amounts are tidy', () {
    expect(suggestedBudgetMinor(64500), 65000); // 645 -> 650
    expect(suggestedBudgetMinor(118000), 120000); // 1,180 -> 1,200
    expect(suggestedBudgetMinor(1234500), 1250000); // 12,345 -> 12,500
    expect(suggestedBudgetMinor(0), 0);
  });

  test('a likely group from the name', () {
    expect(guessBudgetGroup('Rent'), BudgetGroup.fixed);
    expect(guessBudgetGroup('Personal Loan EMI'), BudgetGroup.fixed);
    expect(guessBudgetGroup('Health insurance'), BudgetGroup.occasional);
    expect(guessBudgetGroup('Diwali & gifts'), BudgetGroup.occasional);
    expect(guessBudgetGroup('Groceries'), BudgetGroup.flexible);
  });

  test('transfers and vague categories are spotted', () {
    expect(looksLikeTransfer('Cash Withdrawal'), isTrue);
    expect(looksLikeTransfer('Groceries'), isFalse);
    expect(isVagueCategory('Miscellaneous'), isTrue);
    expect(isVagueCategory('Milk & Vegetables'), isFalse);
  });

  test('running total by day', () {
    expect(cumulativeByDay({1: 100, 3: 50}, 31, 4), [100, 100, 150, 150]);
  });
}
