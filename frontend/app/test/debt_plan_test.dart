import 'package:family_finance/models/debt_plan.dart';
import 'package:family_finance/models/loan_math.dart';
import 'package:family_finance/models/money_rule.dart';
import 'package:flutter_test/flutter_test.dart';

Debt _d(String id, int rupees, int rate, int emi,
        {int startsIn = 0, bool takesExtra = true}) =>
    Debt(
        id: id,
        name: id,
        balanceMinor: rupees * 100,
        rateBps: rate,
        emiMinor: emi * 100,
        startsIn: startsIn,
        takesExtra: takesExtra);

final _four = [
  _d('card', 60000, 4200, 3000),
  _d('phone', 25000, 0, 2500),
  _d('personal', 200000, 1400, 6900),
  _d('car', 300000, 950, 6300),
];

void main() {
  test('one loan ends when its own schedule does', () {
    final plan = planDebts([_d('home', 2500000, 850, 25000)],
        order: DebtOrder.highestInterest);
    final schedule = buildLoanSchedule(
        outstandingMinor: 250000000,
        annualRateBps: 850,
        emiMinor: 2500000,
        firstDue: DateTime(2027, 1, 5));
    expect(plan.lastMonth! + 1, schedule.months);
    expect(plan.interestMinor, schedule.totalInterestMinor);
  });

  test('highest interest first costs least; smallest first ends one sooner', () {
    final high = planDebts(_four,
        order: DebtOrder.highestInterest, extraMinor: 500000);
    final small =
        planDebts(_four, order: DebtOrder.smallestLoan, extraMinor: 500000);
    expect(extraGoesTo(_four, DebtOrder.highestInterest)!.id, 'card');
    expect(extraGoesTo(_four, DebtOrder.smallestLoan)!.id, 'phone');
    expect(high.interestMinor < small.interestMinor, true);
    expect(small.firstFinished! < high.firstFinished!, true);
    expect(small.firstFinished, 3); // month 4
    expect(high.lastMonth, 28); // 29 months
  });

  test('a finished EMI moves to the next loan', () {
    final alone =
        planDebts(_four, order: DebtOrder.highestInterest, rollOver: false);
    final rolled = planDebts(_four, order: DebtOrder.highestInterest);
    expect(rolled.lastMonth! < alone.lastMonth!, true);
    expect(rolled.interestMinor < alone.interestMinor, true);
  });

  test('no loan is overpaid: what is paid is what was owed', () {
    var paid = 0;
    final plan = planDebts(_four,
        order: DebtOrder.smallestLoan, extraMinor: 700000);
    // Total money out: every month's EMIs plus extra, but for the last month.
    paid = (1870000 + 700000) * plan.lastMonth!;
    final owed = 58500000 + plan.interestMinor;
    expect(paid <= owed, true);
    expect(paid + 1870000 + 700000 >= owed, true);
  });

  test('a loan that never ends is said to, not dated', () {
    final stuck = _d('friend', 50000, 0, 0);
    final growing = _d('bad', 100000, 2400, 1500);
    expect(growing.growing, true);
    expect(stuck.growing, false);
    final plan = planDebts([stuck, growing], order: DebtOrder.smallestLoan);
    expect(plan.finishes, false);
    expect(plan.lastMonth, null);
    // Extra clears both.
    expect(
        planDebts([stuck, growing],
                order: DebtOrder.smallestLoan, extraMinor: 500000)
            .finishes,
        true);
  });

  test('a card EMI runs out by itself and starts when it is due', () {
    final plan = planDebts([
      _d('emi', 12000, 0, 1000, startsIn: 1, takesExtra: false),
      _d('car', 300000, 950, 6300),
    ], order: DebtOrder.smallestLoan, extraMinor: 500000);
    expect(plan.paidOffIn['emi'], 12);
    expect(planDebts(const [], order: DebtOrder.smallestLoan).lastMonth, null);
  });

  test('safety money comes before loans', () {
    SafeExtra safe(int have, {int cards = 0, int surplus = 1234500}) => safeExtra(
        surplusMinor: surplus,
        needsMinor: 3000000,
        spendableMinor: have,
        cardOwedMinor: cards,
        safetyMonths: 3);
    expect(safe(1000000).monthlyMinor, 0);
    expect(safe(4000000).monthlyMinor, 610000); // half
    expect(safe(4000000).missingMinor, 5000000);
    expect(safe(9500000).monthlyMinor, 1230000); // all
    expect(safe(9500000).onceMinor, 500000);
    expect(safe(9500000, cards: 7000000).monthlyMinor, 0);
    expect(safe(9500000, surplus: -5).monthlyMinor, 0);
    expect(safe(0, cards: 100).haveMinor, 0);
  });

  group('a flat rate', () {
    test('5 lakh at 10% flat for 36 months is 17.9% really', () {
      final emi =
          flatEmiMinor(principalMinor: 50000000, flatRateBps: 1000, months: 36);
      expect(emi, 1805600); // 18,055.56
      final rate =
          trueRateBps(principalMinor: 50000000, paymentMinor: emi, months: 36)!;
      expect(rate >= 1790 && rate <= 1794, true);
      final schedule = buildLoanSchedule(
          outstandingMinor: 50000000,
          annualRateBps: rate,
          emiMinor: emi,
          firstDue: DateTime(2027, 1, 5));
      expect(schedule.months, 36);
      final left = owedAfterMinor(
          principalMinor: 50000000,
          annualRateBps: rate,
          paymentMinor: emi,
          paid: 12);
      expect(left, schedule.rows[11].balanceMinor);
    });

    test('ends on time for many loans', () {
      for (final months in [6, 12, 24, 48, 60, 84]) {
        for (final flat in [300, 700, 1100, 1800]) {
          for (final amount in [2500000, 33333300, 150000000]) {
            final emi = flatEmiMinor(
                principalMinor: amount, flatRateBps: flat, months: months);
            final rate = trueRateBps(
                principalMinor: amount, paymentMinor: emi, months: months)!;
            expect(rate > flat, true);
            expect(
                buildLoanSchedule(
                        outstandingMinor: amount,
                        annualRateBps: rate,
                        emiMinor: emi,
                        firstDue: DateTime(2027, 1, 5))
                    .months,
                months);
          }
        }
      }
    });

    test('nothing to find', () {
      expect(
          trueRateBps(principalMinor: 1000, paymentMinor: 10, months: 10), null);
      expect(
          trueRateBps(principalMinor: 1000, paymentMinor: 100, months: 10), 0);
    });
  });

  group('50-30-20', () {
    MoneyEntry e(String type, int rupees,
            {String c = '', String d = '', String? from = 'bank', String? to}) =>
        MoneyEntry(
            date: DateTime(2026, 11, 5),
            type: type,
            amountMinor: rupees * 100,
            category: c,
            description: d,
            fromAccountId: from,
            toAccountId: to);
    const groups = {
      'rent': 'Home', 'shopping': 'Shopping', 'loan interest': 'Loans & EMIs', //
      'house help bonus': 'Home',
    };
    final month = [
      e('income', 100000, c: 'Salary'),
      e('expense', 20000, c: 'Rent'),
      e('expense', 10000, c: 'Groceries'),
      e('expense', 15000, c: 'Loan Interest'),
      e('transfer', 10000, to: 'home', d: 'Payment: Home'),
      e('transfer', 2000, to: 'home', d: 'Extra payment: Home'),
      e('expense', 25000, c: 'Shopping'),
      e('expense', 10000, c: 'Food Delivery'),
      e('expense', 1000, c: 'Something new'),
      e('transfer', 5000, to: 'fund'),
      e('transfer', 1000, from: 'fund', to: 'bank'),
      e('transfer', 9000, to: 'card', d: 'Card bill'),
      e('transfer', 3000, from: 'card', to: 'phone-emi', d: 'EMI 2 of 6'),
      e('transfer', 700000, from: 'home', d: 'Loan received: Home', to: 'bank'),
    ];
    final split = splitMoney(month,
        loanIds: {'home', 'phone-emi'},
        investmentIds: {'fund'},
        convertedIds: {'phone-emi'},
        groups: groups);

    test('every rupee has one place', () {
      expect(split.incomeMinor, 10000000);
      expect(split.needsMinor, 5500000);
      expect(split.wantsMinor, 3500000);
      expect(split.unsortedMinor, 100000);
      expect(split.keptMinor, 900000);
      expect(split.needsMinor + split.wantsMinor + split.unsortedMinor +
          split.keptMinor, split.incomeMinor);
      expect(split.emiMinor, 2500000);
      expect(split.investedMinor, 400000);
      expect(split.extraLoanMinor, 200000);
      expect(split.leftMinor, 300000);
    });

    test('what to improve', () {
      expect(split.needsPercent, 55);
      expect(split.needsOverMinor, 500000);
      expect(split.wantsOverMinor, 500000);
      expect(split.keptShortMinor, 1100000);
      expect(split.biggest(MoneyBucket.wants).first.$1, 'Shopping');
    });

    test('a category can be moved', () {
      final moved = splitMoney(month,
          loanIds: {'home', 'phone-emi'},
          investmentIds: {'fund'},
          convertedIds: {'phone-emi'},
          groups: groups,
          chosen: {
            'something new': MoneyBucket.wants,
            'rent': MoneyBucket.kept,
          });
      expect(moved.unsortedMinor, 0);
      expect(moved.wantsMinor, 3600000);
      expect(moved.investedMinor, 2400000);
      expect(moved.leftMinor, split.leftMinor);
    });

    test('no income is not a division by zero', () {
      final none = splitMoney([e('expense', 10, c: 'Rent')],
          loanIds: {}, investmentIds: {}, groups: groups);
      expect(none.needsPercent, 0);
      expect(none.keptShortMinor, 0);
      expect(none.keptMinor, -1000);
    });

    test('groups place categories people made themselves', () {
      expect(bucketOf('House help bonus', group: 'Home'), MoneyBucket.needs);
      expect(bucketOf('Toys', group: 'Shopping'), MoneyBucket.wants);
      expect(bucketOf('Toys'), MoneyBucket.unsorted);
      expect(bucketOf('Miscellaneous', group: 'Other'), MoneyBucket.unsorted);
    });
  });
}
