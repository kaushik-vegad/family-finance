import 'dart:math' as math;

import 'package:family_finance/models/card_emi.dart';
import 'package:family_finance/models/csv_parser.dart';
import 'package:family_finance/models/loan_file.dart';
import 'package:family_finance/models/ocr_rows.dart';
import 'package:flutter_test/flutter_test.dart';

/// A bank's schedule: 5,00,000 at 9.5% over 60 months from 5 Feb 2026.
class _Month {
  _Month(this.n, this.date, this.open, this.emi, this.p, this.i);
  final int n, open, emi, p, i;
  final DateTime date;
  int get close => open - p;
}

List<_Month> _schedule(
    {int amount = 50000000, double rate = 9.5, int months = 60}) {
  final r = rate / 1200;
  final emi = rate == 0
      ? (amount / months).ceil()
      : (amount * r * math.pow(1 + r, months) / (math.pow(1 + r, months) - 1))
          .round();
  final list = <_Month>[];
  var owed = amount;
  for (var k = 0; k < months; k++) {
    final interest = (owed * r).round();
    final last = k == months - 1;
    final principal = last ? owed : math.min(owed, emi - interest);
    list.add(_Month(k + 1, DateTime(2026, 2 + k, 5), owed,
        principal + interest, principal, interest));
    owed -= principal;
  }
  return list;
}

String _in(int minor) {
  final whole = (minor ~/ 100).toString();
  final head = whole.length > 3 ? whole.substring(0, whole.length - 3) : '';
  final tail = whole.length > 3 ? whole.substring(whole.length - 3) : whole;
  final groups = head.replaceAllMapped(
      RegExp(r'\B(?=(\d{2})+(?!\d))'), (m) => ',');
  return '${head.isEmpty ? '' : '$groups,'}$tail.'
      '${(minor % 100).toString().padLeft(2, '0')}';
}

String _d(DateTime d) => '${d.day.toString().padLeft(2, '0')}/'
    '${d.month.toString().padLeft(2, '0')}/${d.year}';
const _names = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

final _today = DateTime(2026, 12, 26);

void _isTheLoan(LoanFile file) {
  expect(file.problem, isNull);
  expect(file.months.length, 60);
  expect(file.paidCount, 11);
  expect(file.amountMinor, 50000000);
  final s = _schedule();
  expect(file.outstandingMinor, s[11].open);
  expect(file.rateBps, 950);
  expect(file.monthsLeft, 49);
  expect(file.emiMinor, s.first.emi);
  expect(file.nextDue, DateTime(2027, 1, 5));
}

void main() {
  test('a CSV with opening and closing balances', () {
    final csv = StringBuffer('HDFC Bank Ltd\nHome Loan repayment schedule\n'
        'Inst No,Due Date,Opening Principal,Instalment,Principal,Interest,'
        'Closing Principal\n');
    for (final m in _schedule()) {
      csv.writeln('${m.n},${_d(m.date)},"${_in(m.open)}","${_in(m.emi)}",'
          '"${_in(m.p)}","${_in(m.i)}","${_in(m.close)}"');
    }
    final file = readLoanRows(parseCsv(csv.toString()), today: _today);
    _isTheLoan(file);
    expect(file.name, 'Home loan');
    expect(file.lender, 'HDFC Bank');
    expect(file.guessedPaid, isTrue);
  });

  test('an Excel sheet with plain numbers, interest first and a status', () {
    final rows = [
      ['Date', 'Interest', 'Principal', 'EMI', 'Balance', 'Status'],
      for (final m in _schedule())
        [
          '${m.date.year}-${m.date.month.toString().padLeft(2, '0')}-05',
          '${m.i / 100}',
          '${m.p / 100}',
          '${m.emi / 100}',
          '${m.close / 100}',
          m.n <= 11 ? 'Paid' : 'Unpaid',
        ],
    ];
    final file = readLoanRows(rows, today: DateTime(2030));
    _isTheLoan(file);
    expect(file.guessedPaid, isFalse);
  });

  test('no balance column', () {
    final rows = [
      for (final m in _schedule())
        ['${m.n}', _d(m.date), _in(m.p), _in(m.i), _in(m.emi)],
    ];
    _isTheLoan(readLoanRows(rows, today: _today));
  });

  test('the text of a PDF, one line a month with serial numbers', () {
    final pdf = StringBuffer('BAJAJ FINANCE LIMITED\nRepayment Schedule\n'
        'Loan Amount : Rs. 5,00,000.00   Rate of Interest : 9.50 %\n'
        'Tenure : 60 Months\nDisbursal Date : 02/01/2026\n'
        'Sr Due Date EMI Interest Principal Balance\n');
    for (final m in _schedule()) {
      pdf.writeln('${m.n} ${_d(m.date)} ${_in(m.emi)} ${_in(m.i)} '
          '${_in(m.p)} ${_in(m.close)}');
      if (m.n % 25 == 0) {
        pdf.writeln('Page ${m.n ~/ 25} of 3\nBAJAJ FINANCE LIMITED\n'
            'Sr Due Date EMI Interest Principal Balance');
      }
    }
    final file = readLoanText(pdf.toString(), today: _today);
    _isTheLoan(file);
    expect(file.startDate, DateTime(2026, 1, 2));
    expect(file.lender, 'Bajaj Finance');
  });

  test('a PDF that gives each cell its own line, with month names', () {
    final pdf = StringBuffer();
    for (final m in _schedule()) {
      pdf.write('${m.n}\n05-${_names[m.date.month - 1]}-${m.date.year}\n'
          '${_in(m.open)}\n${_in(m.emi)}\n${_in(m.p)}\n${_in(m.i)}\n'
          '${_in(m.close)}\n');
    }
    _isTheLoan(readLoanText(pdf.toString(), today: _today));
  });

  test('a schedule that gives only the month', () {
    final rows = [
      for (final m in _schedule())
        [
          '${_names[m.date.month - 1]}-${m.date.year}',
          _in(m.emi), _in(m.p), _in(m.i), _in(m.close), //
        ],
    ];
    final file = readLoanRows(rows, today: _today);
    expect(file.months.length, 60);
    expect(file.nextDue, DateTime(2027, 1, 1));
  });

  test('a loan without interest', () {
    final rows = [
      for (final m in _schedule(amount: 1200000, rate: 0, months: 12))
        ['${m.n}', _d(m.date), _in(m.emi), _in(m.p), '0.00', _in(m.close)],
    ];
    final file = readLoanRows(rows, today: _today);
    expect(file.rateBps, 0);
    expect(file.emiMinor, 100000);
    expect(file.outstandingMinor, 100000);
  });

  test('a statement with facts and no schedule', () {
    final file = readLoanText(
        'ICICI Bank\nPersonal Loan Account Statement\n'
        'Sanctioned Amount\nRs. 3,00,000.00\nInterest Rate 11.25% p.a.\n'
        'Principal Outstanding: 1,84,220.50\nEMI Amount: 9,857.00\n'
        'Next Due Date: 10-Jan-2027\nTenure 36 months\n',
        today: _today);
    expect(file.problem, isNull);
    expect(file.name, 'Personal loan');
    expect(file.lender, 'ICICI Bank');
    expect(file.amountMinor, 30000000);
    expect(file.outstandingMinor, 18422050);
    expect(file.rateBps, 1125);
    expect(file.emiMinor, 985700);
    expect(file.nextDue, DateTime(2027, 1, 10));
    expect(file.monthsLeft, isNull);
  });

  test('an ordinary bank statement is not taken for a loan', () {
    final rows = [
      ['Date', 'Narration', 'Withdrawal', 'Deposit', 'Balance'],
      ['01/12/2026', 'UPI SWIGGY', '450.00', '', '12,550.00'],
      ['02/12/2026', 'SALARY', '', '85,000.00', '97,550.00'],
      ['03/12/2026', 'ATM', '5,000.00', '', '92,550.00'],
      ['05/12/2026', 'UPI DMART', '2,310.00', '', '90,240.00'],
    ];
    expect(readLoanRows(rows, today: _today).problem, isNotNull);
    expect(readLoanText('hello', today: _today).problem, isNotNull);
  });

  test('one unreadable row is counted, not guessed', () {
    final rows = [
      for (final m in _schedule())
        [
          '${m.n}', _d(m.date), _in(m.emi), //
          m.n == 30 ? '1.00' : _in(m.p), _in(m.i), _in(m.close),
        ],
    ];
    final file = readLoanRows(rows, today: _today);
    expect(file.months.length, 59);
    expect(file.skippedRows, 1);
    expect(file.monthsLeft, 49);
    expect(file.toCardEmi(), isNull);
  });

  test('without a balance column, a missing row leaves the amount open', () {
    final rows = [
      for (final m in _schedule())
        if (m.n != 30) [_d(m.date), _in(m.emi), _in(m.p), _in(m.i)],
    ];
    final file = readLoanRows(rows, today: _today);
    expect(file.skippedRows, 1);
    expect(file.outstandingMinor, isNull);
    expect(file.monthsLeft, 49);
    expect(file.rateBps, isNotNull);
  });

  test('a photographed schedule with typical misreadings', () {
    final photo = StringBuffer('Repayment Schedule\n');
    for (final m in _schedule()) {
      var line = '${m.n}   ${_d(m.date)}   ${_in(m.emi)}   ${_in(m.p)}   '
          '${_in(m.i)}   ${_in(m.close)}';
      if (m.n % 7 == 1) line = line.replaceFirst(RegExp(r'\.(?=\d\d   )'), '. ');
      if (m.n % 9 == 2) line = line.replaceFirst(',', '.');
      photo.writeln(line);
    }
    _isTheLoan(readLoanText(tidyRecognisedAmounts(photo.toString()),
        today: _today));
  });

  test('a fully paid schedule says so', () {
    final rows = [
      for (final m in _schedule())
        [_d(m.date), _in(m.emi), _in(m.p), _in(m.i), _in(m.close)],
    ];
    expect(readLoanRows(rows, today: DateTime(2040)).problem,
        contains('already paid'));
  });

  test('a schedule can become a card EMI', () {
    final rows = [
      for (final m in _schedule(amount: 1426878, rate: 18, months: 12))
        [_d(m.date), m.n == 1 ? 'Paid' : 'Unbilled', _in(m.p), _in(m.i), _in(m.emi)],
    ];
    final emi = readLoanRows(rows, today: _today).toCardEmi()!;
    expect(emi.billedCount, 1);
    expect(emi.annualRateBps, 1800);
  });

  test('a copied table that lost its spaces is still read', () {
    final glued = parseBankEmis('EMI details of Phone\nTotal EMI: 3 months\n'
            '202709MarUnbilled₹1,030.00₹10.00₹1,040.00'
            '09FebUnbilled₹1,020.00₹20.00₹1,040.00'
            '09JanPaid₹1,010.00₹30.00₹1,040.00')
        .single;
    expect(glued.problem, isNull);
    expect(glued.months.length, 3);
    expect(glued.billedCount, 1);
  });
}
