import 'package:family_finance/models/budget_insights.dart';
import 'package:family_finance/models/debt_plan.dart';
import 'package:family_finance/models/money_rule.dart';
import 'package:flutter_test/flutter_test.dart';

final _dec = DateTime(2026, 12);
const _nov = '2026-11';
const _oct = '2026-10';

BudgetMonthRecord _on(int limit) =>
    BudgetMonthRecord(limit: limit, rollover: true);
BudgetMonthRecord _off(int limit) =>
    BudgetMonthRecord(limit: limit, rollover: false);

CarryOver _carry(
  Map<String, Map<String, BudgetMonthRecord>> records,
  Map<String, Map<String, int>> spent, [
  Map<String, int> left = const {},
]) =>
    realCarryOver(month: _dec, records: records, spent: spent, moneyLeft: left);

void main() {
  test('300 left, but spent on something else: only this month\'s 500', () {
    final records = {
      'groceries': {_nov: _on(500)},
    };
    final spent = {
      'groceries': {_nov: 200},
      'repairs': {_nov: 300},
    };
    // 500 came in and 500 went out.
    for (final left in [
      {_nov: 0},
      <String, int>{}, // no income recorded
    ]) {
      final c = _carry(records, spent, left);
      expect(c.carried['groceries'], null);
      expect(c.spentElsewhere['groceries'], 300);
    }
    // Only 100 of it went elsewhere.
    final part = _carry(records, {
      'groceries': {_nov: 200},
      'repairs': {_nov: 100},
    }, {_nov: 200});
    expect(part.carried['groceries'], 200);
    expect(part.spentElsewhere['groceries'], 100);
  });

  test('rent without a budget, paid from the salary, takes nothing off', () {
    final c = _carry({
      'groceries': {_nov: _on(500)},
    }, {
      'groceries': {_nov: 200},
      'rent': {_nov: 20000},
    }, {_nov: 9800});
    expect(c.carried['groceries'], 300);
    expect(c.spentElsewhere, isEmpty);
  });

  test('an overspend that carries is not taken off twice', () {
    final c = _carry({
      'groceries': {_nov: _on(500)},
      'shopping': {_nov: _on(500)},
    }, {
      'groceries': {_nov: 200},
      'shopping': {_nov: 800},
    }, {_nov: 0});
    expect(c.carried, {'groceries': 300, 'shopping': -300});
  });

  test('under one budget pays for over another', () {
    final c = _carry({
      'groceries': {_nov: _on(500)},
      'fuel': {_nov: _off(1000)},
    }, {
      'groceries': {_nov: 200},
      'fuel': {_nov: 700},
      'repairs': {_nov: 300},
    });
    expect(c.carried['groceries'], 300);
  });

  test('savings for a yearly bill last while the money does', () {
    final records = {
      'insurance': {_oct: _on(1000), _nov: _on(1000)},
    };
    expect(_carry(records, {}, {_oct: 5000, _nov: 5000}).carried['insurance'],
        2000);
    // November spent 500 of what October had kept.
    expect(_carry(records, {'trip': {_nov: 9000}}, {_oct: 5000, _nov: -500})
        .carried['insurance'], 500);
    // All gone.
    expect(_carry(records, {}, {_oct: 5000, _nov: -5000}).carried, isEmpty);
  });

  test('shared out fairly, to the last paisa', () {
    final c = _carry({
      'a': {_nov: _on(100)},
      'b': {_nov: _on(200)},
      'c': {_nov: _on(301)},
    }, {}, {_nov: 200});
    expect(c.carried.values.reduce((x, y) => x + y), 200);
    expect(c.carried.values.every((v) => v > 0), true);
    expect(c.spentElsewhere.values.reduce((x, y) => x + y), 401);
  });

  test('with enough money it is the same as before', () {
    final records = {
      'groceries': {_oct: _on(500), _nov: _on(600)},
    };
    final spent = {
      'groceries': {_oct: 700, _nov: 100},
    };
    expect(
        _carry(records, spent, {_oct: 99999, _nov: 99999})
            .carried['groceries'],
        rolloverCarry(
            month: _dec,
            records: records['groceries']!,
            spent: spent['groceries']!));
  });

  test('off, or no budget, carries nothing', () {
    expect(_carry({'a': {_nov: _off(500)}}, {}, {_nov: 500}).carried, isEmpty);
    expect(_carry({'a': {_oct: _on(500)}}, {}, {_oct: 500, _nov: 500}).carried,
        isEmpty);
  });

  test('money left counts EMIs and SIPs, not card bills', () {
    MoneyEntry e(String type, int amount, {String? from, String? to, int m = 11}) =>
        MoneyEntry(
            date: DateTime(2026, m, 3),
            type: type,
            amountMinor: amount,
            fromAccountId: from,
            toAccountId: to);
    expect(
        moneyLeftByMonth([
          e('income', 1000),
          e('expense', 300, from: 'card'),
          e('transfer', 300, from: 'bank', to: 'card'),
          e('transfer', 200, from: 'bank', to: 'loan'),
          e('transfer', 100, from: 'bank', to: 'fund'),
          e('transfer', 50, from: 'fund', to: 'bank'),
          e('transfer', 70, from: 'card', to: 'loan'),
          e('expense', 40, m: 10), // no income in October
        ], spendableIds: {'bank'}, putAwayIds: {'loan', 'fund'}),
        {_nov: 450});
  });

  test('budgets against the account', () {
    int short(int have, int cards) => budgetShortfall(
        leftInBudgets: [7000, 5000, -900],
        spendableMinor: have,
        cardOwedMinor: cards);
    expect(short(9000, 0), 3000);
    expect(short(12000, 0), 0);
    expect(short(20000, 10000), 2000);
    expect(short(1000, 5000), 12000);
  });

  test('what extra payments have done', () {
    // 25 lakh at 8.5%, EMI 25,000; 1 lakh extra a year ago.
    final e = effectOfExtras(
        owedMinor: 250000000,
        rateBps: 850,
        emiMinor: 2500000,
        extras: [(10000000, 12)])!;
    expect(e.monthsSooner > 5, true);
    // Saved at least a year's interest on it, and the EMIs not paid cover it.
    expect(e.interestSavedMinor > 850000, true);
    expect(
        effectOfExtras(
            owedMinor: 250000000, rateBps: 850, emiMinor: 1780000,
            extras: [(10000000, 0)]),
        null);
    expect(
        effectOfExtras(
            owedMinor: 100, rateBps: 0, emiMinor: 10, extras: const []),
        null);
  });

  test('how heavy the EMIs are', () {
    expect(emiLoad(30, 100), EmiLoad.fine);
    expect(emiLoad(31, 100), EmiLoad.high);
    expect(emiLoad(40, 100), EmiLoad.high);
    expect(emiLoad(41, 100), EmiLoad.tooHigh);
  });
}
