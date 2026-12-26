import 'package:family_finance/models/card_emi.dart';
import 'package:family_finance/models/credit_card_statement.dart';
import 'package:flutter_test/flutter_test.dart';

const _table = '''
EMI details of ICICI LOMBARD
Total EMI: 12 months
(08 December 2026 - 08 November 2027)
Pending EMI(s): 11 months
Payment DATE


Transaction status

principal amount

interest amount

EMI AMOUNT

2027

08

Nov

Unbilled

₹1,288.83

₹19.35

₹1,308.18

08

Oct

Unbilled

₹1,269.78

₹38.38

₹1,308.16

08

Sep

Unbilled

₹1,251.02

₹57.14

₹1,308.16

08

Aug

Unbilled

₹1,232.53

₹75.63

₹1,308.16

08

Jul

Unbilled

₹1,214.31

₹93.85

₹1,308.16

08

Jun

Unbilled

₹1,196.37

₹111.79

₹1,308.16

08

May

Unbilled

₹1,178.69

₹129.47

₹1,308.16

08

Apr

Unbilled

₹1,161.27

₹146.89

₹1,308.16

08

Mar

Unbilled

₹1,144.11

₹164.05

₹1,308.16

08

Feb

Unbilled

₹1,127.20

₹180.96

₹1,308.16

08

Jan

Unbilled

₹1,110.54

₹197.62

₹1,308.16

2026

08

Dec

Paid

₹1,094.13

₹214.03

₹1,308.16

Select format

PDF
XLS
Download
Total principal amount

₹14,268.78
Total interest amount

₹1,429.16
Total payable amount

₹15,697.93
''';

CreditCardStatement _statement(StatementStatus status) => CreditCardStatement(
      id: 's',
      accountId: 'card',
      householdId: 'h',
      periodStart: DateTime(2026, 12, 16),
      periodEnd: DateTime(2027, 1, 15),
      statementDate: DateTime(2027, 1, 15),
      dueDate: DateTime(2027, 2, 4),
      totalMinor: 100000,
      minimumDueMinor: 5000,
      currencyCode: 'INR',
      paidMinor: 0,
      remainingMinor: 100000,
      minimumPaid: false,
      status: status,
    );

void main() {
  test('reads the bank\'s table to the paisa', () {
    final emi = parseBankEmis(_table).single;
    expect(emi.problem, isNull);
    expect(emi.name, 'ICICI LOMBARD');
    expect(emi.months.length, 12);
    expect(emi.billedCount, 1);
    expect(emi.principalMinor, 1426878);
    expect(emi.leftMinor, 1317465);
    expect(emi.annualRateBps, 1800);
    expect(emi.months.first.date, DateTime(2026, 12, 8));
    expect(emi.months.last.date, DateTime(2027, 11, 8));
    expect(emi.months.last.interestMinor, 1935);
    expect(emi.next!.date, DateTime(2027, 1, 8));
    expect(emiGstMinor(emi.next!.interestMinor, 1800), 3557);
  });

  test('two EMIs pasted together are read apart', () {
    final both = parseBankEmis(
        '$_table\n${_table.replaceFirst('ICICI LOMBARD', 'CAS*Champion Education')}');
    expect([for (final e in both) e.name],
        ['ICICI LOMBARD', 'Champion Education']);
    expect([for (final e in both) e.months.length], [12, 12]);
  });

  test('reads it however the phone pastes it', () {
    for (final text in [
      _table.replaceAll('\n', ' '),
      _table.replaceAll('\n\n', '\n'),
      _table.replaceAll('\n\n', ''),
      _table.replaceAll('\n', '\t'),
      _table.replaceAll('\n', '\r\n'),
    ]) {
      final emi = parseBankEmis(text).single;
      expect(emi.problem, isNull);
      expect(emi.name, 'ICICI LOMBARD');
      expect(emi.months.length, 12);
      expect(emi.leftMinor, 1317465);
    }
  });

  test('a rupee sign misread as a digit is noticed and dropped', () {
    final emi = parseBankEmis(_table
            .replaceFirst('₹38.38', '738.38')
            .replaceFirst('₹1,251.02', '71,251.02')
            // All three of a row.
            .replaceFirst('₹1,288.83', '71,288.83')
            .replaceFirst('₹19.35', '719.35')
            .replaceFirst('₹1,308.18', '71,308.18'))
        .single;
    expect(emi.problem, isNull);
    expect(emi.principalMinor, 1426878);
    // Not when it still does not add up.
    expect(
        parseBankEmis(_table.replaceFirst('₹38.38', '739.38')).single.problem,
        contains('does not add up'));
  });

  test('two overlapping photos of one table count each month once', () {
    final top = _table.substring(0, _table.indexOf('Apr'));
    final emi = parseBankEmis('$top\n${_table.substring(top.length - 60)}')
        .single;
    expect(emi.problem, isNull);
    expect(emi.months.length, 12);
  });

  test('works on one line a month, and without the rupee sign', () {
    final emi = parseBankEmis('09 Jan 2027 Paid 1,000 is not an amount\n'
            '09 Feb 2027 Unbilled 2,000.00 30.00 2,030.00\n'
            '09 Mar 2027 Unbilled Rs. 2,100 Rs. 15 Rs. 2,115')
        .single;
    expect(emi.months.map((m) => m.principalMinor), [200000, 210000]);
  });

  test('says when part of the table is missing', () {
    final part = _table.replaceFirst(
        RegExp(r'08\s+Oct\s+Unbilled\s+\S+\s+\S+\s+\S+'), '');
    expect(parseBankEmis(part).single.problem, contains('11 of 12'));
    expect(parseBankEmis('hello').single.problem, contains('No EMI months'));
  });

  test('says when a month does not add up', () {
    final wrong = _table.replaceFirst('₹38.38', '₹88.38');
    expect(parseBankEmis(wrong).single.problem, contains('does not add up'));
  });

  test('goes from upcoming to billed to bill paid', () {
    CardEmiMonth month({bool billed = false}) => CardEmiMonth(
          number: 2,
          date: DateTime(2027, 1, 8),
          principalMinor: 111054,
          interestMinor: 19762,
          gstMinor: 3557,
          beforeApp: false,
          isBilled: billed,
        );
    expect(month().statusOn(DateTime(2027, 1, 7, 23), const []),
        CardEmiStatus.upcoming);
    expect(month().statusOn(DateTime(2027, 1, 8, 9), const []),
        CardEmiStatus.toAdd);
    expect(
        month(billed: true).statusOn(DateTime(2027, 1, 20),
            [_statement(StatementStatus.partiallyPaid)]),
        CardEmiStatus.billed);
    expect(
        month(billed: true).statusOn(
            DateTime(2027, 2, 1), [_statement(StatementStatus.paid)]),
        CardEmiStatus.billPaid);
  });
}
