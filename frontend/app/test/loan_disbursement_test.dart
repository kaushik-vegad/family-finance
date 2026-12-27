import 'package:family_finance/models/loan.dart';
import 'package:family_finance/models/loan_file.dart';
import 'package:family_finance/models/loan_math.dart';
import 'package:flutter_test/flutter_test.dart';

Loan _loan({
  int owed = 250000000,
  int rate = 850,
  bool interestOnly = true,
  int? emi,
  DateTime? next,
  List<LoanDisbursement> disbursements = const [],
  List<LoanEvent> rates = const [],
}) =>
    Loan(
      accountId: 'a',
      householdId: 'h',
      name: 'Home',
      currencyCode: 'INR',
      kind: LoanKind.bankLoan,
      principalMinor: owed,
      sanctionedMinor: 350000000,
      annualRateBps: rate,
      balanceMinor: -owed,
      emiMinor: emi,
      startDate: DateTime(2026, 1, 1),
      nextDueDate: next ?? DateTime(2026, 11, 2),
      payFromAccountId: 'bank',
      isClosed: false,
      dailyInterest: true,
      interestOnly: interestOnly,
      disbursements: disbursements,
      rateEvents: rates,
    );

void main() {
  test('35 lakh sanctioned, 25 lakh disbursed: interest only on the 25', () {
    // 25,00,000 x 8.5% x 31 / 365 = 18,047.95
    final loan = _loan();
    expect(loan.nextInterestMinor, 1804800);
    expect(loan.emiMinor, 1804800);
    expect(loan.leftToDrawMinor, 100000000);
  });

  test('money disbursed in the middle of a month counts from its day', () {
    // Due 2 Nov: 10 days on 20 lakh, then 21 days on 25 lakh.
    final loan = _loan(disbursements: [
      LoanDisbursement(id: '1', date: DateTime(2026, 1, 1), amountMinor: 200000000),
      LoanDisbursement(id: '2', date: DateTime(2026, 10, 12), amountMinor: 50000000),
    ]);
    // 4,657.53 + 12,226.03
    expect(loan.nextInterestMinor, 1688400);
    // Then all 35 lakh.
    expect(_loan(owed: 350000000).nextInterestMinor, 2526700);
  });

  test('a new rate counts from its day', () {
    // 14 days at 8.4%, 17 at 8.5%: 8,054.79 + 9,897.26
    final loan = _loan(rates: [LoanEvent.rate(DateTime(2026, 10, 16), 840, 850)]);
    expect(loan.nextInterestMinor, 1795200);
  });

  test('the first interest is only for the days since the loan began', () {
    final loan = Loan(
      accountId: 'a', householdId: 'h', name: 'H', currencyCode: 'INR',
      kind: LoanKind.bankLoan, principalMinor: 200000000, annualRateBps: 850,
      balanceMinor: -200000000, startDate: DateTime(2026, 10, 23),
      nextDueDate: DateTime(2026, 11, 2), isClosed: false,
      dailyInterest: true, interestOnly: true, //
    );
    expect(loan.nextInterestMinor, 465800); // 10 days
  });

  test('a leap year has 366 days', () {
    expect(
        interestBetween(
            from: DateTime(2028, 2, 2),
            to: DateTime(2028, 3, 2),
            owedMinor: 250000000,
            rateBps: 850,
            wholeRupees: true),
        1683700); // 29 days / 366
  });

  test('while only interest is paid there is no end date; a full EMI has one',
      () {
    expect(_loan().remainingSchedule(DateTime(2026, 10, 5)).paysOff, false);
    expect(_loan().hasInstalments, true);
    final full = _loan(interestOnly: false, emi: 2200000);
    final schedule = full.remainingSchedule(DateTime(2026, 10, 5));
    expect(schedule.paysOff, true);
    expect(schedule.rows.first.interestMinor, 1804800);
    expect(schedule.rows[1].interestMinor, isNot(1804800)); // 30 days
    expect(schedule.rows.last.balanceMinor, 0);
  });

  test('the forecast has the interest each month', () {
    final events = loanForecastEvents(
      [_loan()],
      today: DateTime(2026, 10, 27),
      endDate: DateTime(2027, 1, 10),
      spendableAccountIds: const {'bank'},
    );
    expect(events.length, 3);
    expect(events.every((e) => e.amountMinor == -1804800), true);
  });

  test('an ordinary loan counts by the month, as before', () {
    final loan = Loan(
      accountId: 'a', householdId: 'h', name: 'Car', currencyCode: 'INR',
      kind: LoanKind.bankLoan, principalMinor: 10000000, annualRateBps: 1200,
      balanceMinor: -10000000, emiMinor: 500000,
      startDate: DateTime(2026, 1, 1), nextDueDate: DateTime(2026, 11, 2),
      isClosed: false, //
    );
    expect(loan.nextInterestMinor, 100000);
    expect(loan.emiMinor, 500000);
  });

  group('a home loan schedule with events between the instalments', () {
    // Made up, in a common layout: disbursed 20 lakh and 5 lakh of 35,
    // interest only for 6 months, one new rate.
    final text = _schedule();
    final loan = readLoanText(text, today: DateTime(2026, 9, 10));

    test('what was sanctioned and what was disbursed', () {
      expect(loan.problem, null);
      expect(loan.sanctionedMinor, 350000000);
      expect(loan.amountMinor, 250000000);
      expect(loan.disbursements, [
        (DateTime(2026, 1, 10), 200000000),
        (DateTime(2026, 4, 20), 50000000),
      ]);
      expect(loan.startDate, DateTime(2026, 1, 10));
    });

    test('rates, days, and no rows called unreadable', () {
      expect(loan.rates,
          [(DateTime(2026, 1, 10), 870), (DateTime(2026, 6, 15), 850)]);
      expect(loan.rateBps, 850);
      expect(loan.dailyInterest, true);
      expect(loan.skippedRows, 0);
      expect(loan.interestOnly, false);
      expect(loan.emiMinor, 2400000);
    });

    test('while it was interest only', () {
      final then = readLoanText(text, today: DateTime(2026, 5, 10));
      expect(then.interestOnly, true);
      expect(then.outstandingMinor, 250000000);
      final early = readLoanText(text, today: DateTime(2026, 4, 10));
      expect(early.amountMinor, 200000000);
      expect(early.outstandingMinor, 200000000);
    });
  });
}

String _schedule() {
  String money(int minor) => (minor / 100).toStringAsFixed(2);
  String day(DateTime d) => '${d.day.toString().padLeft(2, '0')}/'
      '${d.month.toString().padLeft(2, '0')}/${d.year}';
  final out = StringBuffer()
    ..writeln('Repayment Schedule Product : Home Loan')
    ..writeln('Original Sanction Amount : 3,500,000.00 '
        'Current Loan Amount : 2,500,000.00')
    ..writeln('Num Date Opening Instalment Principal Interest Closing Rate');
  void event(DateTime d, int before, int after, int rate) => out.writeln(
      '${day(d)} ${money(before)} 0.00 0.00 0.00 ${money(after)} ${money(rate)}');

  event(DateTime(2026, 1, 10), 0, 200000000, 870);
  var owed = 200000000;
  var from = DateTime(2026, 1, 10);
  for (var n = 1; n <= 40; n++) {
    final due = DateTime(2026, 1 + n, 2);
    final events = [
      if (n == 4) LoanEvent.disbursed(DateTime(2026, 4, 20), 50000000),
      if (n == 6) LoanEvent.rate(DateTime(2026, 6, 15), 870, 850),
    ];
    if (n == 4) {
      event(DateTime(2026, 4, 20), owed, owed + 50000000, 870);
      owed += 50000000;
    }
    if (n == 6) event(DateTime(2026, 6, 15), owed, owed, 850);
    final rate = n >= 6 ? 850 : 870;
    final interest = interestBetween(
        from: from, to: due, owedMinor: owed, rateBps: rate,
        events: events, wholeRupees: true);
    final emi = n <= 6 ? interest : 2400000;
    out.writeln('$n ${day(due)} ${money(owed)} ${money(emi)} '
        '${money(emi - interest)} ${money(interest)} '
        '${money(owed - emi + interest)} ${money(rate)}');
    owed -= emi - interest;
    from = due;
  }
  return out.toString();
}
