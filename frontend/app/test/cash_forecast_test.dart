import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/cash_forecast.dart';
import 'package:family_finance/models/credit_card_statement.dart';
import 'package:family_finance/models/recurring_transaction.dart';

RecurringTransaction recurring({
  String id = 'r1',
  String type = 'expense',
  String accountId = 'bank',
  String? transferAccountId,
  int amountMinor = 100000,
  String category = '',
  String? description,
  String frequency = 'monthly',
  int intervalCount = 1,
  required DateTime startDate,
  DateTime? endDate,
  required DateTime nextDueDate,
  bool isActive = true,
}) {
  return RecurringTransaction(
    id: id,
    householdId: 'h',
    type: type,
    accountId: accountId,
    transferAccountId: transferAccountId,
    amountMinor: amountMinor,
    currencyCode: 'INR',
    category: category,
    description: description,
    frequency: frequency,
    intervalCount: intervalCount,
    startDate: startDate,
    endDate: endDate,
    nextDueDate: nextDueDate,
    autoPost: true,
    isActive: isActive,
  );
}

CreditCardStatement statement({
  String accountId = 'card',
  required DateTime dueDate,
  int remainingMinor = 500000,
  StatementStatus status = StatementStatus.unpaid,
}) {
  return CreditCardStatement(
    id: 's',
    accountId: accountId,
    householdId: 'h',
    periodStart: DateTime(2026, 11, 1),
    periodEnd: DateTime(2026, 11, 30),
    statementDate: DateTime(2026, 12, 1),
    dueDate: dueDate,
    totalMinor: remainingMinor,
    minimumDueMinor: 0,
    currencyCode: 'INR',
    paidMinor: 0,
    remainingMinor: remainingMinor,
    minimumPaid: false,
    status: status,
  );
}

void main() {
  final today = DateTime(2026, 12, 10);
  const spendable = {'bank', 'cash'};

  group('nextOccurrence', () {
    test('monthly keeps the anchor day and shortens for short months', () {
      final feb = nextOccurrence(DateTime(2027, 1, 31), 'monthly', 1, 31);
      expect(feb, DateTime(2027, 2, 28));
      final mar = nextOccurrence(feb, 'monthly', 1, 31);
      expect(mar, DateTime(2027, 3, 31));
    });

    test('monthly crosses the year and honours the interval', () {
      expect(nextOccurrence(DateTime(2026, 11, 5), 'monthly', 3, 5),
          DateTime(2027, 2, 5));
      expect(nextOccurrence(DateTime(2026, 12, 15), 'monthly', 1, 15),
          DateTime(2027, 1, 15));
    });

    test('weekly and yearly', () {
      expect(nextOccurrence(DateTime(2026, 12, 28), 'weekly', 2, 28),
          DateTime(2027, 1, 11));
      expect(nextOccurrence(DateTime(2028, 2, 29), 'yearly', 1, 29),
          DateTime(2029, 2, 28));
    });
  });

  group('recurringForecastEvents', () {
    test('counts income and expenses on spendable accounts only', () {
      final events = recurringForecastEvents(
        [
          recurring(
            id: 'salary',
            type: 'income',
            amountMinor: 5000000,
            description: 'Salary',
            startDate: DateTime(2026, 11, 30),
            nextDueDate: DateTime(2026, 12, 30),
          ),
          recurring(
            id: 'rent',
            amountMinor: 1500000,
            category: 'Rent',
            startDate: DateTime(2026, 12, 5),
            nextDueDate: DateTime(2027, 1, 5),
          ),
          recurring(
            id: 'netflix',
            accountId: 'card',
            amountMinor: 64900,
            startDate: DateTime(2026, 12, 12),
            nextDueDate: DateTime(2026, 12, 12),
          ),
        ],
        today: today,
        endDate: DateTime(2027, 1, 10),
        spendableAccountIds: spendable,
      );
      events.sort((a, b) => a.date.compareTo(b.date));
      expect(events.length, 2);
      expect(events[0].date, DateTime(2026, 12, 30));
      expect(events[0].amountMinor, 5000000);
      expect(events[0].label, 'Salary');
      expect(events[1].date, DateTime(2027, 1, 5));
      expect(events[1].amountMinor, -1500000);
      expect(events[1].label, 'Rent');
    });

    test('repeats inside the horizon', () {
      final events = recurringForecastEvents(
        [
          recurring(
            frequency: 'weekly',
            amountMinor: 10000,
            startDate: DateTime(2026, 12, 11),
            nextDueDate: DateTime(2026, 12, 11),
          ),
        ],
        today: today,
        endDate: DateTime(2027, 1, 1),
        spendableAccountIds: spendable,
      );
      // Dec 11, 18, 25 and Jan 1.
      expect(events.length, 4);
      expect(events.last.date, DateTime(2027, 1, 1));
    });

    test('stops at the end date and ignores stopped schedules', () {
      final events = recurringForecastEvents(
        [
          recurring(
            id: 'a',
            startDate: DateTime(2026, 11, 15),
            nextDueDate: DateTime(2026, 12, 15),
            endDate: DateTime(2026, 12, 31),
          ),
          recurring(
            id: 'b',
            startDate: DateTime(2026, 11, 15),
            nextDueDate: DateTime(2026, 12, 15),
            isActive: false,
          ),
        ],
        today: today,
        endDate: DateTime(2027, 3, 1),
        spendableAccountIds: spendable,
      );
      expect(events.length, 1);
      expect(events.single.date, DateTime(2026, 12, 15));
    });

    test('an overdue schedule counts once, today', () {
      final events = recurringForecastEvents(
        [
          recurring(
            startDate: DateTime(2026, 10, 8),
            nextDueDate: DateTime(2026, 12, 8),
          ),
        ],
        today: today,
        endDate: DateTime(2027, 1, 20),
        spendableAccountIds: spendable,
      );
      expect(events.length, 2);
      expect(events[0].date, today);
      expect(events[1].date, DateTime(2027, 1, 8));
    });

    test('transfers: to a card is money out, between own accounts is neutral',
        () {
      final events = recurringForecastEvents(
        [
          recurring(
            id: 'pay-card',
            type: 'transfer',
            transferAccountId: 'card',
            amountMinor: 200000,
            startDate: DateTime(2026, 12, 20),
            nextDueDate: DateTime(2026, 12, 20),
          ),
          recurring(
            id: 'move',
            type: 'transfer',
            transferAccountId: 'cash',
            amountMinor: 300000,
            startDate: DateTime(2026, 12, 21),
            nextDueDate: DateTime(2026, 12, 21),
          ),
          recurring(
            id: 'invest',
            type: 'transfer',
            transferAccountId: 'broker',
            amountMinor: 400000,
            startDate: DateTime(2026, 12, 22),
            nextDueDate: DateTime(2026, 12, 22),
          ),
          recurring(
            id: 'in',
            type: 'transfer',
            accountId: 'broker',
            transferAccountId: 'bank',
            amountMinor: 500000,
            startDate: DateTime(2026, 12, 23),
            nextDueDate: DateTime(2026, 12, 23),
          ),
        ],
        today: today,
        endDate: DateTime(2026, 12, 31),
        spendableAccountIds: spendable,
      );
      events.sort((a, b) => a.date.compareTo(b.date));
      expect(events.map((e) => e.amountMinor).toList(),
          [-200000, -400000, 500000]);
    });
  });

  group('cardBillEvents', () {
    test('unpaid bills fall on the due date, overdue ones today', () {
      final events = cardBillEvents(
        [
          statement(dueDate: DateTime(2026, 12, 25)),
          statement(
            dueDate: DateTime(2026, 12, 5),
            remainingMinor: 120000,
            status: StatementStatus.overdue,
          ),
          statement(dueDate: DateTime(2026, 12, 20), remainingMinor: 0),
          statement(
            dueDate: DateTime(2026, 12, 22),
            status: StatementStatus.paid,
          ),
          statement(dueDate: DateTime(2027, 3, 1)),
        ],
        today: today,
        endDate: DateTime(2027, 1, 31),
        accountNames: const {'card': 'HDFC card'},
      );
      events.sort((a, b) => a.date.compareTo(b.date));
      expect(events.length, 2);
      expect(events[0].date, today);
      expect(events[0].amountMinor, -120000);
      expect(events[1].date, DateTime(2026, 12, 25));
      expect(events[1].amountMinor, -500000);
      expect(events[1].label, 'HDFC card bill');
    });

    test('a card with its own recurring payment is skipped', () {
      final events = cardBillEvents(
        [statement(dueDate: DateTime(2026, 12, 25))],
        today: today,
        endDate: DateTime(2027, 1, 31),
        skipAccountIds: {'card'},
      );
      expect(events, isEmpty);
    });
  });

  group('buildCashForecast and safe to spend', () {
    final events = [
      ForecastEvent(
          date: DateTime(2026, 12, 12),
          amountMinor: -600000,
          label: 'Rent',
          kind: 'expense'),
      ForecastEvent(
          date: DateTime(2026, 12, 15),
          amountMinor: -700000,
          label: 'Card',
          kind: 'card'),
      ForecastEvent(
          date: DateTime(2026, 12, 20),
          amountMinor: 500000,
          label: 'Salary',
          kind: 'income'),
      // Outside the horizon.
      ForecastEvent(
          date: DateTime(2027, 3, 1),
          amountMinor: -999999,
          label: 'Later',
          kind: 'expense'),
    ];

    final forecast = buildCashForecast(
      today: today,
      horizonDays: 30,
      openingMinor: 1000000,
      events: events,
    );

    test('projects the balance day by day', () {
      expect(forecast.days.length, 31);
      expect(forecast.days.first.date, today);
      expect(forecast.days.first.balanceMinor, 1000000);
      expect(forecast.days[2].balanceMinor, 400000); // Dec 12
      expect(forecast.days[5].balanceMinor, -300000); // Dec 15
      expect(forecast.days[10].balanceMinor, 200000); // Dec 20
      expect(forecast.endMinor, 200000);
      expect(forecast.events.length, 3);
      expect(forecast.lowestMinor, -300000);
      expect(forecast.lowestDate, DateTime(2026, 12, 15));
      expect(forecast.firstNegativeDate, DateTime(2026, 12, 15));
    });

    test('safe to spend is the lowest balance up to the date', () {
      final safe = computeSafeToSpend(forecast, DateTime(2026, 12, 14));
      expect(safe.amountMinor, 400000);
      expect(safe.dayCount, 5);
      expect(safe.perDayMinor, 80000);
      expect(safe.committedMinor, 600000);
      expect(safe.incomeMinor, 0);
      expect(safe.isShortfall, isFalse);
    });

    test('a bill later in the period reduces what is safe now', () {
      final safe = computeSafeToSpend(forecast, DateTime(2026, 12, 31));
      expect(safe.amountMinor, -300000);
      expect(safe.isShortfall, isTrue);
      expect(safe.perDayMinor, 0);
      expect(safe.committedMinor, 1300000);
      expect(safe.incomeMinor, 500000);
    });

    test('the date is limited to the forecast', () {
      final safe = computeSafeToSpend(forecast, DateTime(2030, 1, 1));
      expect(safe.dayCount, 31);
      final before = computeSafeToSpend(forecast, DateTime(2026, 12, 1));
      expect(before.dayCount, 1);
      expect(before.amountMinor, 1000000);
    });

    test('no events keeps the opening balance', () {
      final flat = buildCashForecast(
        today: today,
        horizonDays: 7,
        openingMinor: 250000,
        events: const [],
      );
      expect(flat.lowestMinor, 250000);
      expect(flat.firstNegativeDate, isNull);
      expect(computeSafeToSpend(flat, DateTime(2026, 12, 31)).amountMinor,
          250000);
    });

    test('events on today change today', () {
      final f = buildCashForecast(
        today: today,
        horizonDays: 3,
        openingMinor: 100000,
        events: [
          ForecastEvent(
              date: today,
              amountMinor: -30000,
              label: 'Due now',
              kind: 'expense'),
        ],
      );
      expect(f.days.first.balanceMinor, 70000);
    });
  });

  group('helpers', () {
    test('next income date', () {
      final dates = nextIncomeDate([
        ForecastEvent(
            date: today, amountMinor: 1, label: 'x', kind: 'income'),
        ForecastEvent(
            date: DateTime(2026, 12, 30),
            amountMinor: 100,
            label: 'y',
            kind: 'income'),
        ForecastEvent(
            date: DateTime(2026, 12, 20),
            amountMinor: 100,
            label: 'z',
            kind: 'transfer'),
        ForecastEvent(
            date: DateTime(2026, 12, 18),
            amountMinor: 100,
            label: 'w',
            kind: 'income'),
      ], today);
      expect(dates, DateTime(2026, 12, 18));
      expect(nextIncomeDate(const [], today), isNull);
    });

    test('end of month and day counting', () {
      expect(endOfMonth(DateTime(2026, 12, 10)), DateTime(2026, 12, 31));
      expect(endOfMonth(DateTime(2028, 2, 3)), DateTime(2028, 2, 29));
      expect(daysBetween(DateTime(2026, 12, 10), DateTime(2027, 1, 1)), 22);
    });
  });
}
