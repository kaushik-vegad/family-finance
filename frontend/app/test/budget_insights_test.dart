import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/budget_insights.dart';

void main() {
  group('budgetAlertLevel', () {
    test('thresholds at 80% and 100%', () {
      expect(budgetAlertLevel(spent: 7999, limit: 10000),
          BudgetAlertLevel.onTrack);
      expect(budgetAlertLevel(spent: 8000, limit: 10000), BudgetAlertLevel.near);
      expect(budgetAlertLevel(spent: 9999, limit: 10000), BudgetAlertLevel.near);
      expect(budgetAlertLevel(spent: 10000, limit: 10000),
          BudgetAlertLevel.over);
      expect(budgetAlertLevel(spent: 20000, limit: 10000),
          BudgetAlertLevel.over);
    });

    test('zero limit is never an alert', () {
      expect(budgetAlertLevel(spent: 500, limit: 0), BudgetAlertLevel.onTrack);
    });
  });

  group('budgetPace', () {
    test('null for other months', () {
      expect(
        budgetPace(
            month: DateTime(2026, 11),
            today: DateTime(2026, 12, 10),
            spent: 100,
            limit: 1000),
        isNull,
      );
    });

    test('daily allowance and days left', () {
      // December has 31 days; on the 10th, 22 days remain including today.
      final pace = budgetPace(
        month: DateTime(2026, 12),
        today: DateTime(2026, 12, 10),
        spent: 10000,
        limit: 32000,
      )!;
      expect(pace.daysLeft, 22);
      expect(pace.dailyAllowance, 1000); // 22000 / 22
    });

    test('flags projected overspend', () {
      final pace = budgetPace(
        month: DateTime(2026, 12),
        today: DateTime(2026, 12, 10),
        spent: 20000, // 2000/day -> 62000 by month end
        limit: 40000,
      )!;
      expect(pace.projected, 62000);
      expect(pace.willOverspend, isTrue);
    });

    test('no projection in the first days', () {
      final pace = budgetPace(
        month: DateTime(2026, 12),
        today: DateTime(2026, 12, 2),
        spent: 30000,
        limit: 40000,
      )!;
      expect(pace.hasProjection, isFalse);
      expect(pace.willOverspend, isFalse);
    });

    test('already over limit is not a projection warning, allowance is 0', () {
      final pace = budgetPace(
        month: DateTime(2026, 12),
        today: DateTime(2026, 12, 20),
        spent: 50000,
        limit: 40000,
      )!;
      expect(pace.willOverspend, isFalse);
      expect(pace.dailyAllowance, 0);
    });

    test('leap-year February length', () {
      final pace = budgetPace(
        month: DateTime(2028, 2),
        today: DateTime(2028, 2, 29),
        spent: 0,
        limit: 2900,
      )!;
      expect(pace.daysLeft, 1);
      expect(pace.dailyAllowance, 2900);
    });
  });

  group('averageMonthlySpend', () {
    test('averages over months that have data', () {
      final avg = averageMonthlySpend(const [
        BudgetSpendRow(
            category: 'Groceries', amountMinor: 3000, monthKey: '2026-09'),
        BudgetSpendRow(
            category: ' groceries ', amountMinor: 6000, monthKey: '2026-10'),
        BudgetSpendRow(category: 'Fuel', amountMinor: 1000, monthKey: '2026-10'),
      ]);
      expect(avg['groceries'], 4500);
      expect(avg['fuel'], 500);
    });

    test('empty input', () {
      expect(averageMonthlySpend(const []), isEmpty);
    });
  });

  group('rolloverCarry', () {
    final dec = DateTime(2026, 12);

    test('nothing without a previous budget', () {
      expect(rolloverCarry(month: dec, records: {}, spent: {}), 0);
    });

    test('unspent amount carries to the next month', () {
      expect(
        rolloverCarry(
          month: dec,
          records: {'2026-11': const BudgetMonthRecord(limit: 10000, rollover: true)},
          spent: {'2026-11': 7000},
        ),
        3000,
      );
    });

    test('overspend is deducted', () {
      expect(
        rolloverCarry(
          month: dec,
          records: {'2026-11': const BudgetMonthRecord(limit: 10000, rollover: true)},
          spent: {'2026-11': 12500},
        ),
        -2500,
      );
    });

    test('rollover off passes nothing on', () {
      expect(
        rolloverCarry(
          month: dec,
          records: {'2026-11': const BudgetMonthRecord(limit: 10000, rollover: false)},
          spent: {'2026-11': 1000},
        ),
        0,
      );
    });

    test('chains across months and crosses the year end', () {
      expect(
        rolloverCarry(
          month: DateTime(2027, 1),
          records: {
            '2026-11': const BudgetMonthRecord(limit: 10000, rollover: true),
            '2026-12': const BudgetMonthRecord(limit: 10000, rollover: true),
          },
          spent: {'2026-11': 9000, '2026-12': 4000},
        ),
        // Nov leaves 1000, Dec has 11000 available and spends 4000.
        7000,
      );
    });

    test('a gap month or a switched-off month resets the chain', () {
      expect(
        rolloverCarry(
          month: DateTime(2027, 1),
          records: {
            '2026-10': const BudgetMonthRecord(limit: 10000, rollover: true),
            // no budget in November
            '2026-12': const BudgetMonthRecord(limit: 10000, rollover: true),
          },
          spent: {'2026-10': 0, '2026-12': 6000},
        ),
        4000,
      );
    });

    test('budgetMonthKey pads', () {
      expect(budgetMonthKey(DateTime(2026, 3, 9)), '2026-03');
    });
  });
}
