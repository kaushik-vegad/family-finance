import 'package:family_finance/models/loan_math.dart';
import 'package:family_finance/models/money_rule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
