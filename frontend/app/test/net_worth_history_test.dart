import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/investment.dart';
import 'package:family_finance/models/net_worth_history.dart';

HistoryAccount account(String id, String type, int opening, DateTime created) =>
    HistoryAccount(
        id: id, type: type, openingMinor: opening, createdAt: created);

void main() {
  final created = DateTime(2026, 1, 15);
  final dates = [DateTime(2026, 1, 31), DateTime(2026, 2, 28), DateTime(2026, 3, 31)];

  final accounts = [
    account('bank', 'bank', 100000, created),
    account('card', 'credit_card', 0, created),
    account('fund', 'investment', 50000, created),
  ];

  final events = [
    ...balanceEventsFor(
        type: 'income',
        accountId: 'bank',
        transferAccountId: null,
        amountMinor: 50000,
        date: DateTime(2026, 2, 10)),
    ...balanceEventsFor(
        type: 'expense',
        accountId: 'bank',
        transferAccountId: null,
        amountMinor: 20000,
        date: DateTime(2026, 3, 5)),
    ...balanceEventsFor(
        type: 'transfer',
        accountId: 'bank',
        transferAccountId: 'fund',
        amountMinor: 10000,
        date: DateTime(2026, 3, 20)),
    ...balanceEventsFor(
        type: 'expense',
        accountId: 'card',
        transferAccountId: null,
        amountMinor: 30000,
        date: DateTime(2026, 3, 25)),
  ];

  final valuations = [
    Valuation(accountId: 'fund', date: DateTime(2026, 3, 10), valueMinor: 80000),
  ];

  group('balanceEventsFor', () {
    test('income adds, expense subtracts', () {
      final inc = balanceEventsFor(
          type: 'income',
          accountId: 'a',
          transferAccountId: null,
          amountMinor: 500,
          date: DateTime(2026, 1, 1, 15, 30));
      expect(inc.single.deltaMinor, 500);
      expect(inc.single.date, DateTime(2026, 1, 1));
      final exp = balanceEventsFor(
          type: 'expense',
          accountId: 'a',
          transferAccountId: null,
          amountMinor: 500,
          date: DateTime(2026, 1, 1));
      expect(exp.single.deltaMinor, -500);
    });

    test('a transfer moves money from one account to another', () {
      final events = balanceEventsFor(
          type: 'transfer',
          accountId: 'a',
          transferAccountId: 'b',
          amountMinor: 700,
          date: DateTime(2026, 1, 1));
      expect(events.length, 2);
      expect(events[0].accountId, 'a');
      expect(events[0].deltaMinor, -700);
      expect(events[1].accountId, 'b');
      expect(events[1].deltaMinor, 700);
    });

    test('unknown types change nothing', () {
      expect(
          balanceEventsFor(
              type: 'mystery',
              accountId: 'a',
              transferAccountId: null,
              amountMinor: 1,
              date: DateTime(2026, 1, 1)),
          isEmpty);
    });
  });

  group('historyDates', () {
    test('previous month ends and today, oldest first', () {
      expect(historyDates(DateTime(2026, 3, 18), 3), [
        DateTime(2026, 1, 31),
        DateTime(2026, 2, 28),
        DateTime(2026, 3, 18),
      ]);
    });

    test('crosses the year and handles a single month', () {
      expect(historyDates(DateTime(2026, 2, 10), 3), [
        DateTime(2025, 12, 31),
        DateTime(2026, 1, 31),
        DateTime(2026, 2, 10),
      ]);
      expect(historyDates(DateTime(2026, 2, 10), 1), [DateTime(2026, 2, 10)]);
      expect(historyDates(DateTime(2026, 2, 10), 0), [DateTime(2026, 2, 10)]);
    });
  });

  group('computeNetWorthSeries', () {
    final series = computeNetWorthSeries(
      accounts: accounts,
      events: events,
      valuations: valuations,
      dates: dates,
    );

    test('opening balances count from the month they were created', () {
      expect(series[0].assetsMinor, 150000);
      expect(series[0].liabilitiesMinor, 0);
      expect(series[0].netMinor, 150000);
    });

    test('income raises net worth', () {
      expect(series[1].netMinor, 200000);
    });

    test('a card balance is a liability and a value replaces cost', () {
      // Bank 120000, fund valued at 80000, card owes 30000.
      expect(series[2].assetsMinor, 200000);
      expect(series[2].liabilitiesMinor, 30000);
      expect(series[2].netMinor, 170000);
    });

    test('a transfer between own accounts does not change net worth', () {
      final onlyTransfer = computeNetWorthSeries(
        accounts: [
          account('a', 'bank', 100000, created),
          account('b', 'bank', 0, created),
        ],
        events: balanceEventsFor(
            type: 'transfer',
            accountId: 'a',
            transferAccountId: 'b',
            amountMinor: 40000,
            date: DateTime(2026, 2, 5)),
        valuations: const [],
        dates: [DateTime(2026, 1, 31), DateTime(2026, 2, 28)],
      );
      expect(onlyTransfer[0].netMinor, 100000);
      expect(onlyTransfer[1].netMinor, 100000);
      expect(onlyTransfer[1].assetsMinor, 100000);
    });

    test('an account created later is not counted before then', () {
      final later = computeNetWorthSeries(
        accounts: [
          ...accounts,
          account('new', 'bank', 10000, DateTime(2026, 3, 1)),
        ],
        events: events,
        valuations: valuations,
        dates: dates,
      );
      expect(later[0].netMinor, 150000);
      expect(later[1].netMinor, 200000);
      expect(later[2].netMinor, 180000);
    });

    test('a back-dated transaction starts the account earlier', () {
      final backdated = computeNetWorthSeries(
        accounts: [account('late', 'bank', 10000, DateTime(2026, 3, 1))],
        events: balanceEventsFor(
            type: 'income',
            accountId: 'late',
            transferAccountId: null,
            amountMinor: 5000,
            date: DateTime(2026, 1, 5)),
        valuations: const [],
        dates: dates,
      );
      expect(backdated[0].netMinor, 15000);
      expect(backdated[2].netMinor, 15000);
    });

    test('a reversal cancels the original', () {
      final reversed = computeNetWorthSeries(
        accounts: [account('a', 'bank', 100000, created)],
        events: [
          ...balanceEventsFor(
              type: 'expense',
              accountId: 'a',
              transferAccountId: null,
              amountMinor: 30000,
              date: DateTime(2026, 2, 5)),
          ...balanceEventsFor(
              type: 'income',
              accountId: 'a',
              transferAccountId: null,
              amountMinor: 30000,
              date: DateTime(2026, 2, 6)),
        ],
        valuations: const [],
        dates: [DateTime(2026, 2, 5), DateTime(2026, 2, 28)],
      );
      expect(reversed[0].netMinor, 70000);
      expect(reversed[1].netMinor, 100000);
    });

    test('a zero balance counts as nothing', () {
      final zero = computeNetWorthSeries(
        accounts: [account('a', 'bank', 0, created)],
        events: const [],
        valuations: const [],
        dates: [DateTime(2026, 2, 28)],
      );
      expect(zero.single.assetsMinor, 0);
      expect(zero.single.liabilitiesMinor, 0);
    });
  });

  group('summariseNetWorth', () {
    final points = computeNetWorthSeries(
      accounts: accounts,
      events: events,
      valuations: valuations,
      dates: dates,
    );

    test('current, change and extremes', () {
      final summary = summariseNetWorth(points)!;
      expect(summary.currentMinor, 170000);
      expect(summary.changeSinceLastMonthMinor, -30000);
      expect(summary.changeOverPeriodMinor, 20000);
      expect(summary.changeOverPeriodFraction, closeTo(20000 / 150000, 1e-9));
      expect(summary.highest.netMinor, 200000);
      expect(summary.lowest.netMinor, 150000);
    });

    test('one point has no change, none has no summary', () {
      final one = summariseNetWorth([points.first])!;
      expect(one.changeSinceLastMonthMinor, isNull);
      expect(one.changeOverPeriodMinor, isNull);
      expect(summariseNetWorth(const []), isNull);
    });
  });

  group('accountValuesOn', () {
    test('lists each account, adding up to the series figures', () {
      final date = DateTime(2026, 3, 31);
      final values = accountValuesOn(
        accounts: accounts,
        events: events,
        valuations: valuations,
        date: date,
      );
      final point = computeNetWorthSeries(
        accounts: accounts,
        events: events,
        valuations: valuations,
        dates: [date],
      ).single;
      final own = values.where((v) => v.$2 > 0).fold<int>(0, (s, v) => s + v.$2);
      final owe = values.where((v) => v.$2 < 0).fold<int>(0, (s, v) => s - v.$2);
      expect(own, point.assetsMinor);
      expect(owe, point.liabilitiesMinor);
    });

    test('leaves out accounts not yet opened', () {
      final values = accountValuesOn(
        accounts: [account('late', 'bank', 5000, DateTime(2026, 6, 1))],
        events: const [],
        valuations: const [],
        date: DateTime(2026, 3, 31),
      );
      expect(values, isEmpty);
    });
  });
}
