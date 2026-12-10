import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/loan.dart';

Loan make({
  String kind = 'bank_loan',
  int balance = -45500000,
  int principal = 60000000,
  int rateBps = 850,
  int? emi = 5200000,
  String? nextDue = '2026-12-05',
  String status = 'active',
  String? payFrom = 'bank',
  String id = 'loan1',
  String name = 'Home loan',
}) {
  return Loan.fromJson(
    {
      'id': id,
      'household_id': 'h',
      'name': name,
      'currency_code': 'INR',
      'current_balance_minor': balance,
    },
    {
      'household_id': 'h',
      'kind': kind,
      'principal_minor': principal,
      'annual_rate_bps': rateBps,
      'emi_minor': emi,
      'start_date': '2025-01-05',
      'next_due_date': nextDue,
      'pay_from_account_id': payFrom,
      'status': status,
    },
  );
}

void main() {
  group('parseRateBps', () {
    test('reads typical rates', () {
      expect(parseRateBps('10.5'), 1050);
      expect(parseRateBps('8.75%'), 875);
      expect(parseRateBps(' 9 '), 900);
      expect(parseRateBps('0'), 0);
      expect(parseRateBps('100'), 10000);
    });

    test('empty means no interest, nonsense is rejected', () {
      expect(parseRateBps(''), 0);
      expect(parseRateBps('abc'), isNull);
      expect(parseRateBps('8.755'), isNull);
      expect(parseRateBps('100.01'), isNull);
      expect(parseRateBps('-5'), isNull);
    });
  });

  group('Loan', () {
    test('a loan is owed money: negative balance is the outstanding amount',
        () {
      final loan = make();
      expect(loan.isLiability, isTrue);
      expect(loan.outstandingMinor, 45500000);
      expect(loan.repaidFraction, closeTo(0.2417, 0.001));
      expect(loan.rateLabel, '8.50%');
      expect(loan.hasInstalments, isTrue);
      expect(loan.isRepaid, isFalse);
    });

    test('money lent is owed to you: positive balance', () {
      final loan = make(kind: 'lent', balance: 1500000, principal: 2500000,
          rateBps: 0, emi: null, nextDue: null);
      expect(loan.isLiability, isFalse);
      expect(loan.outstandingMinor, 1500000);
      expect(loan.rateLabel, 'No interest');
      expect(loan.hasInstalments, isFalse);
    });

    test('a cleared loan has nothing outstanding', () {
      expect(make(balance: 0).isRepaid, isTrue);
      expect(make(balance: 0).repaidFraction, 1.0);
      // Paying too much cannot make it negative.
      expect(make(balance: 100).outstandingMinor, 0);
    });

    test('due labels', () {
      final loan = make();
      expect(loan.dueLabel(DateTime(2026, 12, 3)), 'Due in 2 days');
      expect(loan.dueLabel(DateTime(2026, 12, 4)), 'Due tomorrow');
      expect(loan.dueLabel(DateTime(2026, 12, 5)), 'Due today');
      expect(loan.dueLabel(DateTime(2026, 12, 8)), 'Overdue by 3 days');
      expect(make(status: 'closed').dueLabel(DateTime(2026, 12, 3)), isNull);
      expect(make(nextDue: null).dueLabel(DateTime(2026, 12, 3)), isNull);
    });

    test('the remaining schedule starts at the next due date', () {
      final schedule = make().remainingSchedule(DateTime(2026, 12, 1));
      expect(schedule.paysOff, isTrue);
      expect(schedule.rows.first.date, DateTime(2026, 12, 5));
      expect(schedule.rows.last.balanceMinor, 0);
    });

    test('no EMI means no schedule', () {
      final schedule =
          make(emi: null, nextDue: null).remainingSchedule(DateTime(2026, 12, 1));
      expect(schedule.rows, isEmpty);
    });
  });

  group('totals', () {
    test('adds up what you owe, what is owed to you and monthly EMIs', () {
      final totals = summariseLoans([
        make(),
        make(
            id: 'p',
            kind: 'borrowed',
            balance: -800000,
            principal: 800000,
            rateBps: 0,
            emi: null,
            nextDue: null),
        make(
            id: 'l',
            kind: 'lent',
            balance: 1500000,
            principal: 2500000,
            rateBps: 0,
            emi: null,
            nextDue: null),
        make(id: 'closed', status: 'closed', balance: -1000),
        make(id: 'done', balance: 0),
      ]);
      expect(totals.owedMinor, 45500000 + 800000);
      expect(totals.lentMinor, 1500000);
      expect(totals.monthlyEmiMinor, 5200000);
    });
  });

  group('forecast events', () {
    final today = DateTime(2026, 12, 10);

    test('EMIs paid from a spendable account become money out', () {
      final events = loanForecastEvents(
        [make()],
        today: today,
        endDate: DateTime(2027, 2, 20),
        spendableAccountIds: {'bank'},
      );
      // Dec 5 is overdue and counts today, then Jan 5 and Feb 5.
      expect(events.length, 3);
      expect(events[0].date, today);
      expect(events[1].date, DateTime(2027, 1, 5));
      expect(events[2].date, DateTime(2027, 2, 5));
      expect(events.every((e) => e.amountMinor == -5200000), isTrue);
      expect(events.first.label, 'Home loan EMI');
    });

    test('skips card EMIs, other payers, closed loans and covered loans', () {
      final loans = [
        make(payFrom: 'card'),
        make(id: 'x', payFrom: 'someone-else'),
        make(id: 'y', status: 'closed'),
        make(id: 'z'),
      ];
      final events = loanForecastEvents(
        loans,
        today: today,
        endDate: DateTime(2027, 2, 20),
        spendableAccountIds: {'bank'},
        skipAccountIds: {'z'},
      );
      expect(events, isEmpty);
    });

    test('money lent and loans without an EMI are not forecast', () {
      final events = loanForecastEvents(
        [
          make(kind: 'lent', balance: 1500000, emi: null, nextDue: null),
          make(id: 'noemi', emi: null, nextDue: null),
        ],
        today: today,
        endDate: DateTime(2027, 2, 20),
        spendableAccountIds: {'bank'},
      );
      expect(events, isEmpty);
    });
  });
}
