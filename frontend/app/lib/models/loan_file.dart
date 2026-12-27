// Reading a loan from a bank's file: a repayment schedule or a statement, as
// Excel, CSV or the text of a PDF.
//
// Every bank lays its table out differently, so columns are recognised by
// what the numbers do rather than by their headings: principal plus interest
// makes the EMI, and the balance goes down by the principal. Facts written
// above the table (rate, amount, account) are read by their labels.
//
// Nothing here is saved: it only fills in a form that a person checks.
//
// Pure Dart (no Flutter or Supabase imports) so it can be unit tested.

import 'card_emi.dart';
import 'credit_card_statement.dart' show parseMinorUnits;
import 'loan_math.dart';
import 'statement_import.dart' show parseStatementDate;

/// One instalment of a schedule.
class LoanFileMonth {
  const LoanFileMonth({
    required this.date,
    required this.principalMinor,
    required this.interestMinor,
    required this.paid,
    this.openingMinor,
  });

  final DateTime date;
  final int principalMinor;
  final int interestMinor;
  final bool paid;

  /// Owed before this instalment, when the table has a balance.
  final int? openingMinor;

  int get emiMinor => principalMinor + interestMinor;
}

/// What a file says about a loan. Anything not found is null.
class LoanFile {
  const LoanFile({
    this.months = const [],
    this.name,
    this.lender,
    this.amountMinor,
    this.outstandingMinor,
    this.rateBps,
    this.monthsLeft,
    this.emiMinor,
    this.startDate,
    this.nextDue,
    this.skippedRows = 0,
    this.guessedPaid = false,
    this.sanctionedMinor,
    this.disbursements = const [],
    this.rates = const [],
    this.dailyInterest = false,
    this.interestOnly = false,
    this.problem,
  });

  /// The schedule, oldest first; empty when the file has none.
  final List<LoanFileMonth> months;
  final String? name;
  final String? lender;

  /// The amount borrowed (or lent) at the start.
  final int? amountMinor;
  final int? outstandingMinor;
  final int? rateBps;
  final int? monthsLeft;
  final int? emiMinor;
  final DateTime? startDate;
  final DateTime? nextDue;

  /// Rows of the table that could not be read.
  final int skippedRows;

  /// The table does not say what is paid, so the dates decided.
  final bool guessedPaid;

  /// The amount approved; [amountMinor] is what has been paid out.
  final int? sanctionedMinor;

  /// Each payout by the bank, oldest first.
  final List<(DateTime, int)> disbursements;

  /// Each rate and the day it began, oldest first.
  final List<(DateTime, int)> rates;

  /// The table's interest is counted by the day.
  final bool dailyInterest;

  /// The next instalment is interest only (pre-EMI).
  final bool interestOnly;

  /// Why nothing could be used.
  final String? problem;

  int get paidCount => months.where((m) => m.paid).length;

  /// The schedule as a card EMI, to follow month by month. That needs every
  /// month, so one with rows missing is refused.
  BankEmi? toCardEmi() => months.isEmpty || skippedRows > 0
      ? null
      : BankEmi(name: name ?? '', months: [
          for (final m in months)
            BankEmiMonth(
              date: m.date,
              principalMinor: m.principalMinor,
              interestMinor: m.interestMinor,
              billed: m.paid,
            ),
        ]);
}

const _monthNames =
    'jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec|january|february|'
    'march|april|june|july|august|september|october|november|december';

final _dateIn = RegExp(
  r'\b(?:\d{4}[-/.]\d{1,2}[-/.]\d{1,2}'
  r'|\d{1,2}[-/.]\d{1,2}[-/.](?:\d{4}|\d{2})'
  '|\\d{1,2}[-/. ]{0,2}(?:$_monthNames)[-/., ]{0,3}(?:\\d{4}|\\d{2})'
  '|(?:$_monthNames)[-/. ]{1,2}\\d{1,2},? \\d{4})\\b',
  caseSensitive: false,
);

/// "Jan-2027": some schedules give only the month.
final _monthIn = RegExp('\\b($_monthNames)[-/ ,\']{1,2}(20\\d{2}|\\d{2})\\b',
    caseSensitive: false);

final _amountIn = RegExp(
  r'(?:₹|\brs\.?|\binr)\s*(\d[\d,]*(?:\.\d{1,2})?)(?![\d%])'
  r'|(?<![\d.,/-])(\d[\d,]*(?:\.\d{1,2})?)(?![\d%/-]|\.\d|\s*%)',
  caseSensitive: false,
);

DateTime? _dateOf(String text) {
  final full = _dateIn.firstMatch(text)?.group(0);
  if (full != null) return parseStatementDate(full);
  final short = _monthIn.firstMatch(text);
  if (short == null) return null;
  return parseStatementDate('01 ${short.group(1)} ${short.group(2)}');
}

/// A cell that is an amount and nothing else.
int? _cellAmount(String cell) {
  final text = cell
      .replaceAll(RegExp(r'₹|\brs\.?|\binr\b|\s', caseSensitive: false), '')
      .replaceFirst(RegExp(r'(?:dr|cr)\.?$', caseSensitive: false), '')
      .replaceAll(RegExp(r'^-$|^\(|\)$'), '');
  if (text.isEmpty) return null;
  // Excel can keep more decimals than a paisa.
  final long = RegExp(r'^([\d,]+)\.(\d{3,})$').firstMatch(text);
  if (long != null) {
    final whole = parseMinorUnits(long.group(1)!);
    if (whole == null) return null;
    return whole + (double.parse('0.${long.group(2)}') * 100).round();
  }
  return parseMinorUnits(text);
}

/// Whether a row says it is paid; null when it does not say.
bool? _paidIn(String text) {
  final t = text.toLowerCase();
  if (RegExp(r'\b(?:unpaid|un-?billed|pending|upcoming|future|not due|'
          r'not paid|to be paid|open)\b')
      .hasMatch(t)) {
    return false;
  }
  if (RegExp(r'\b(?:paid|billed|cleared|received|realised|realized|settled|'
          r'closed)\b')
      .hasMatch(t)) {
    return true;
  }
  return null;
}

class _Row {
  _Row(this.date, this.amounts, this.paid);
  final DateTime date;

  /// By column. In a PDF's text the "column" is the order in the row.
  final Map<int, int> amounts;
  final bool? paid;
}

class _Table {
  _Table(this.months, this.skipped, this.saysPaid,
      {this.disbursements = const [],
      this.rates = const [],
      this.daily = false});
  final List<(DateTime, int)> disbursements;
  final List<(DateTime, int)> rates;
  final bool daily;
  final List<LoanFileMonth> months;
  final int skipped;
  final bool saysPaid;
}

/// Reads a loan from spreadsheet rows.
LoanFile readLoanRows(List<List<String>> rows, {required DateTime today}) {
  final found = <_Row>[];
  for (final cells in rows) {
    DateTime? date;
    final amounts = <int, int>{};
    for (var i = 0; i < cells.length; i++) {
      final cell = cells[i].trim();
      if (cell.isEmpty) continue;
      final asDate = cell.length > 30 ? null : _dateOf(cell);
      if (asDate != null) {
        date ??= asDate;
        continue;
      }
      final amount = _cellAmount(cell);
      if (amount != null) amounts[i] = amount;
    }
    if (date != null && amounts.isNotEmpty) {
      found.add(_Row(date, amounts, _paidIn(cells.join(' | '))));
    }
  }
  final text = [
    for (final row in rows)
      row.where((c) => c.trim().isNotEmpty).join('  '),
  ].join('\n');
  return _build(_tableFrom(found, today), text, today);
}

/// Reads a loan from the text of a PDF, or from pasted text.
LoanFile readLoanText(String raw, {required DateTime today}) {
  final text = raw.replaceAll('\u00a0', ' ').replaceAll('\r', '\n');
  // Small whole numbers are serial numbers more often than amounts; only if
  // nothing is found without them are they let in.
  final table = _tableFrom(_textRows(text, strict: true), today) ??
      _tableFrom(_textRows(text, strict: false), today);
  return _build(table, text, today);
}

List<_Row> _textRows(String text, {required bool strict}) {
  final dates = _dateIn.allMatches(text).toList();
  final marks = dates.length >= 2 ? dates : _monthIn.allMatches(text).toList();
  final rows = <_Row>[];
  for (var i = 0; i < marks.length; i++) {
    final date = _dateOf(marks[i].group(0)!);
    if (date == null) continue;
    final end = i + 1 < marks.length ? marks[i + 1].start : text.length;
    final part = text.substring(marks[i].end, end);
    final amounts = <int, int>{};
    for (final match in _amountIn.allMatches(part)) {
      final signed = match.group(1);
      final plain = match.group(2);
      if (signed == null &&
          strict &&
          !plain!.contains('.') &&
          !plain.contains(',') &&
          plain.length < 5) {
        continue;
      }
      final amount = parseMinorUnits(signed ?? plain!);
      if (amount != null) amounts[amounts.length] = amount;
      if (amounts.length >= 10) break;
    }
    if (amounts.isEmpty) continue;
    rows.add(_Row(date, amounts,
        _paidIn(part.length > 160 ? part.substring(0, 160) : part)));
  }
  return rows;
}

/// Finds the EMI, principal, interest and balance columns by arithmetic.
_Table? _tableFrom(List<_Row> all, DateTime today) {
  // One row a date: a second one is a repeated heading or a total.
  final byDate = <DateTime, _Row>{};
  for (final row in all) {
    final old = byDate[row.date];
    // The instalment, rather than a rate change on the same day.
    int filled(_Row r) => r.amounts.values.where((a) => a > 0).length;
    if (old == null || filled(row) > filled(old)) {
      byDate[row.date] = row;
    }
  }
  final sorted = byDate.values.toList()
    ..sort((a, b) => a.date.compareTo(b.date));
  // Rows where nothing is due: a payout, a new rate, or a line that only looks
  // like a row. They would hide the pattern of the instalments.
  final most = sorted.fold<int>(
      0, (n, r) => r.amounts.length > n ? r.amounts.length : n);
  final rows = [
    for (final row in sorted)
      if (row.amounts.length * 2 > most &&
          row.amounts.values.where((a) => a > 0).length * 2 >
              row.amounts.values.length - 1)
        row,
  ];
  if (rows.length < 2) return null;

  final counts = <int, int>{};
  for (final row in rows) {
    for (final c in row.amounts.keys) {
      counts[c] = (counts[c] ?? 0) + 1;
    }
  }
  final columns = [
    for (final e in counts.entries)
      if (e.value * 2 >= rows.length) e.key,
  ]..sort();

  bool near(int a, int b, [int slack = 100]) => (a - b).abs() <= slack;
  int at(_Row row, int column) => row.amounts[column] ?? 0;

  (int, int, int)? best; // EMI, principal, interest
  int? balance;
  var balanceIsOpening = false;
  var bestScore = 0;
  for (final e in columns) {
    for (final p in columns) {
      for (final i in columns) {
        if (e == p || e == i || p == i) continue;
        var fits = 0;
        var steps = 0;
        var chained = 0;
        var falls = 0;
        for (var k = 0; k < rows.length; k++) {
          final row = rows[k];
          if (at(row, e) > 0 && near(at(row, e), at(row, p) + at(row, i))) {
            fits++;
          }
          if (k == 0) continue;
          steps++;
          // Opening = principal + closing adds up as well, but there each
          // closing balance is the next opening one.
          if (near(at(rows[k - 1], p), at(row, e)) ||
              near(at(rows[k - 1], i), at(row, e))) {
            chained++;
          }
          if (at(row, p) >= at(rows[k - 1], p)) falls++;
        }
        if (fits < 2 || fits * 10 < rows.length * 7) continue;
        // An EMI the same as last month's principal: only when interest is
        // nil, and then the amounts do not change either.
        final flat = rows.every((r) => near(at(r, i), 0));
        if (!flat && chained * 2 > steps) continue;
        final interestTotal = rows.fold<int>(0, (s, r) => s + at(r, i));
        if (interestTotal == 0 && !flat) continue;

        // The balance falls by the principal: that settles which is which.
        int? b;
        var opening = false;
        for (final c in columns) {
          if (c == e || c == p || c == i) continue;
          var closing = 0;
          var open = 0;
          for (var k = 1; k < rows.length; k++) {
            final drop = at(rows[k - 1], c) - at(rows[k], c);
            if (near(drop, at(rows[k], p))) closing++;
            if (near(drop, at(rows[k - 1], p))) open++;
          }
          if (closing * 10 >= steps * 7 && closing > 0) {
            b = c;
            opening = open > closing;
            // Equal principals fit both ways: the last balance decides.
            if (open == closing) opening = at(rows.last, c) > 0;
            if (!opening) break;
          } else if (open * 10 >= steps * 7 && open > 0) {
            b = c;
            opening = true;
          }
        }
        final score = fits * 10 + (b != null ? 1000 : 0) + falls;
        if (score > bestScore) {
          bestScore = score;
          best = (e, p, i);
          balance = b;
          balanceIsOpening = opening;
        }
      }
    }
  }
  if (best == null) return null;
  final (e, p, i) = best;

  final good = [
    for (final row in rows)
      if (at(row, e) > 0 && near(at(row, e), at(row, p) + at(row, i))) row,
  ];
  final saysPaid = good.any((r) => r.paid == true) &&
      good.any((r) => r.paid == false);
  final day = DateTime(today.year, today.month, today.day);
  final story = _storyOf(all, good, e, p, i, balance, balanceIsOpening);
  return _Table([

    for (final row in good)
      LoanFileMonth(
        date: row.date,
        principalMinor: at(row, p),
        interestMinor: at(row, i),
        paid: saysPaid ? row.paid ?? false : row.date.isBefore(day),
        openingMinor: balance == null || row.amounts[balance] == null
            ? null
            : at(row, balance) + (balanceIsOpening ? 0 : at(row, p)),
      ),
  ],
      rows.where((r) => at(r, e) > 0).length - good.length,
      saysPaid,
      disbursements: story.payouts,
      rates: story.rates,
      daily: story.daily);
}

/// What happened between the instalments: payouts, rate changes, and whether
/// interest is counted by the day.
({List<(DateTime, int)> payouts, List<(DateTime, int)> rates, bool daily})
    _storyOf(List<_Row> all, List<_Row> good, int e, int p, int i, int? balance,
        bool opening) {
  const nothing = (
    payouts: <(DateTime, int)>[],
    rates: <(DateTime, int)>[],
    daily: false,
  );
  if (balance == null || good.length < 2) return nothing;
  int at(_Row row, int column) => row.amounts[column] ?? 0;
  int before(_Row row) => at(row, balance) + (opening ? 0 : at(row, p));

  // The rate column: a small number that explains the interest.
  int? rateColumn;
  for (final c in good.first.amounts.keys) {
    if (c == e || c == p || c == i || c == balance) continue;
    var fits = 0;
    var tried = 0;
    for (final row in good) {
      final owed = before(row);
      if (owed <= 0 || at(row, i) <= 0) continue;
      tried++;
      final rate = at(row, i) * 120000 / owed;
      final said = at(row, c);
      if (said >= 100 && said <= 6000 && (rate - said).abs() <= said * 0.2) {
        fits++;
      }
    }
    if (tried > 0 && fits * 10 >= tried * 8) {
      rateColumn = c;
      break;
    }
  }

  final instalments = {for (final row in good) row};
  final columns = good.first.amounts.length;
  final ordered = [
    for (final row in all)
      if (instalments.contains(row) ||
          (row.amounts.length >= columns - 1 &&
              at(row, e) == 0 &&
              at(row, p) == 0 &&
              at(row, i) == 0))
        row,
  ]..sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      if (byDate != 0) return byDate;
      return (instalments.contains(a) ? 0 : 1) -
          (instalments.contains(b) ? 0 : 1);
    });

  // The balance once each row is done.
  int after(_Row row) =>
      instalments.contains(row) ? before(row) - at(row, p) : _largest(row);

  final payouts = <(DateTime, int)>[];
  final rates = <(DateTime, int)>[];
  final events = <LoanEvent>[];
  int? owed;
  for (final row in ordered) {
    final now = after(row);
    if (instalments.contains(row)) {
      // The table can begin in the middle, with no row for the payout.
      if (owed != null && before(row) > owed + 100) {
        payouts.add((row.date, before(row) - owed));
      }
    } else if (now > (owed ?? 0) + 100) {
      payouts.add((row.date, now - (owed ?? 0)));
      if (owed != null) events.add(LoanEvent.disbursed(row.date, now - owed));
    }
    owed = now;
    if (rateColumn != null) {
      final rate = at(row, rateColumn);
      if (rate > 0 && (rates.isEmpty || rates.last.$2 != rate)) {
        if (rates.isNotEmpty) {
          events.add(LoanEvent.rate(row.date, rates.last.$2, rate));
        }
        rates.add((row.date, rate));
      }
    }
  }

  var daily = 0;
  var monthly = 0;
  for (var k = 1; k < good.length; k++) {
    final row = good[k];
    final from = good[k - 1].date;
    final rate = rateColumn == null ? 0 : at(row, rateColumn);
    if (rate == 0 ||
        events.any((x) => x.date.isAfter(from) && !x.date.isAfter(row.date))) {
      continue;
    }
    final byDay = interestBetween(
        from: from, to: row.date, owedMinor: before(row), rateBps: rate);
    if ((byDay - at(row, i)).abs() <= 100) daily++;
    if ((monthlyInterestMinor(before(row), rate) - at(row, i)).abs() <= 100) {
      monthly++;
    }
  }
  return (
    payouts: payouts,
    rates: rates,
    daily: daily > monthly && daily * 2 > good.length,
  );
}

int _largest(_Row row) =>
    row.amounts.values.fold<int>(0, (most, a) => a > most ? a : most);

// ---------------------------------------------------------------------------
// Facts written around the table
// ---------------------------------------------------------------------------

/// The amount after one of [labels], on the same line or the next.
int? _amountAfter(String text, String labels) {
  final match = RegExp(
    '(?:$labels)[^\\d\\n%]{0,40}(?:\\n[^\\d\\n%]{0,20}){0,2}'
    r'(\d[\d,]*(?:\.\d{1,2})?)(?![\d%/-]|\.\d|\s*%|\s*(?:months?|years?|yrs?)\b)',
    caseSensitive: false,
  ).firstMatch(text);
  final value = match == null ? null : parseMinorUnits(match.group(1)!);
  return value == null || value < 10000 ? null : value;
}

DateTime? _dateAfter(String text, String labels) {
  final match = RegExp('(?:$labels)', caseSensitive: false).firstMatch(text);
  if (match == null) return null;
  final end = match.end + 45 < text.length ? match.end + 45 : text.length;
  return _dateOf(text.substring(match.end, end));
}

int? _rateIn(String text) {
  const label = r'(?:rate\s+of\s+interest|interest\s+rate|roi|'
      r'rate\s+of\s+int\.?|int(?:erest)?\s*\(?%\)?|annual\s+rate|'
      r'current\s+rate|applicable\s+rate)';
  final match = RegExp(
    '$label[^\\d\\n]{0,40}(?:\\n[^\\d\\n]{0,10})?(\\d{1,2}(?:\\.\\d{1,4})?)\\s*%?',
    caseSensitive: false,
  ).firstMatch(text);
  final value = match == null ? null : double.parse(match.group(1)!);
  return value == null || value <= 0 || value > 60 ? null : (value * 100).round();
}

int? _tenureIn(String text) {
  final match = RegExp(
    r'(?:tenure|tenor|loan\s+term|term|no\.?\s+of\s+(?:emis?|instal?lments?)|'
    r'number\s+of\s+(?:emis?|instal?lments?)|total\s+emis?)'
    r'[^\d\n]{0,30}(?:\n[^\d\n]{0,10})?(\d{1,3})\s*(years?|yrs?|months?|mths?)?',
    caseSensitive: false,
  ).firstMatch(text);
  if (match == null) return null;
  final n = int.parse(match.group(1)!);
  final years = (match.group(2) ?? '').toLowerCase().startsWith('y');
  final months = years ? n * 12 : n;
  return months < 1 || months > 600 ? null : months;
}

const _lenders = {
  'bajaj housing': 'Bajaj Housing Finance',
  'hdfc': 'HDFC Bank',
  'icici': 'ICICI Bank',
  'state bank of india|\\bsbi\\b': 'SBI',
  'axis bank|axis finance': 'Axis Bank',
  'kotak': 'Kotak Mahindra Bank',
  'bajaj': 'Bajaj Finance',
  'idfc': 'IDFC FIRST Bank',
  'indusind': 'IndusInd Bank',
  'yes bank': 'YES Bank',
  'punjab national|\\bpnb\\b': 'PNB',
  'bank of baroda': 'Bank of Baroda',
  'canara': 'Canara Bank',
  'union bank': 'Union Bank',
  'lic housing|lichfl': 'LIC Housing Finance',
  'tata capital': 'Tata Capital',
  'federal bank': 'Federal Bank',
  'rbl bank': 'RBL Bank',
  'cholamandalam': 'Cholamandalam',
  'mahindra (?:&|and) mahindra fin|mahindra finance': 'Mahindra Finance',
  'l&t finance': 'L&T Finance',
  'muthoot': 'Muthoot',
};

const _products = {
  r'home\s*loan|housing\s*loan': 'Home loan',
  r'(?:two|2)[\s-]*wheeler': 'Two-wheeler loan',
  r'(?:car|auto|vehicle)\s*loan': 'Car loan',
  r'education\s*loan': 'Education loan',
  r'gold\s*loan': 'Gold loan',
  r'loan\s+against\s+property': 'Loan against property',
  r'business\s*loan': 'Business loan',
  r'personal\s*loan': 'Personal loan',
  r'consumer\s*(?:durable)?\s*loan': 'Consumer loan',
};

String? _firstOf(Map<String, String> words, String text) {
  String? found;
  var at = text.length;
  words.forEach((pattern, name) {
    final match =
        RegExp(pattern, caseSensitive: false).firstMatch(text);
    if (match != null && match.start < at) {
      at = match.start;
      found = name;
    }
  });
  return found;
}

LoanFile _build(_Table? table, String text, DateTime today) {
  final months = table?.months ?? const <LoanFileMonth>[];
  final name = _firstOf(_products, text);
  final lender = _firstOf(_lenders, text);
  final saidRate = _rateIn(text);
  final saidAmount = _amountAfter(
      text,
      r'(?:current\s+)?loan\s+amount|amount\s+financed|amount\s+of\s+loan|'
      r'disburse(?:d|ment)\s+amount|'
      r'total\s+principal\s+amount|principal\s+amount|amount\s+lent|'
      r'amount\s+borrowed');
  final saidSanction = _amountAfter(
      text, r'sanction(?:ed)?\s+(?:loan\s+)?amount|approved\s+amount');
  final saidLeft = _amountAfter(
      text,
      r'(?:principal\s+outstanding|outstanding\s+principal|'
      r'outstanding\s+(?:loan\s+)?(?:balance|amount)|balance\s+outstanding|'
      r'current\s+outstanding|closing\s+(?:principal\s+)?balance)');
  final saidStart = _dateAfter(
      text,
      r'disburse?(?:al|ment)\s+date|date\s+of\s+disburse?(?:al|ment)|'
      r'loan\s+(?:start|account\s+opening)\s+date|sanction\s+date|'
      r'interest\s+start\s+date|emi\s+start\s+date|first\s+(?:emi|instal?lment)\s+date');

  if (months.isEmpty) {
    final saidEmi = _amountAfter(
        text,
        r'\bemi\s*(?:amount)?|instal?lment\s+amount|monthly\s+instal?lment');
    final tenure = _tenureIn(text);
    if (saidAmount == null && saidLeft == null && saidSanction == null) {
      return const LoanFile(
          problem: 'No loan was found in this file. A repayment schedule '
              '(dates with principal and interest) or a loan statement works '
              'best.');
    }
    return LoanFile(
      name: name,
      lender: lender,
      amountMinor: saidAmount ?? saidSanction,
      sanctionedMinor: saidSanction,
      outstandingMinor: saidLeft,
      rateBps: saidRate,
      // The whole term: how many are left is only known when none is paid.
      monthsLeft: saidLeft == null || saidLeft == saidAmount ? tenure : null,
      emiMinor: saidEmi,
      startDate: saidStart,
      nextDue: _dateAfter(text,
          r'next\s+(?:emi|due|instal?lment|payment)(?:\s+(?:due\s+)?date)?'),
    );
  }

  final unpaid = [for (final m in months) if (!m.paid) m];
  if (unpaid.isEmpty) {
    return LoanFile(
        months: months,
        problem: 'Every instalment in this file is already paid, so there is '
            'nothing left to add.');
  }

  // Months that are missing between two others, when it is a monthly loan.
  int apart(int k) =>
      (months[k].date.year - months[k - 1].date.year) * 12 +
      months[k].date.month -
      months[k - 1].date.month;
  final steps = [for (var k = 1; k < months.length; k++) apart(k)];
  final monthly = steps.where((s) => s == 1).length * 2 > steps.length;
  var gaps = 0;
  var gapsAhead = 0;
  if (monthly) {
    for (var k = 1; k < months.length; k++) {
      if (steps[k - 1] <= 1) continue;
      gaps += steps[k - 1] - 1;
      if (!months[k - 1].paid) gapsAhead += steps[k - 1] - 1;
    }
  }
  final skipped = gaps > table!.skipped ? gaps : table.skipped;

  // Owed before each instalment: the table's balance, or what is still to come.
  int owedBefore(int k) =>
      months[k].openingMinor ??
      months.skip(k).fold<int>(0, (s, m) => s + m.principalMinor);
  final emis = <int, int>{};
  for (final m in months) {
    // Interest-only months are not the EMI.
    if (m.principalMinor == 0 && months.any((x) => x.principalMinor > 0)) {
      continue;
    }
    emis[m.emiMinor] = (emis[m.emiMinor] ?? 0) + 1;
  }
  final emi =
      (emis.entries.toList()..sort((a, b) => b.value.compareTo(a.value)))
          .first
          .key;

  final day = DateTime(today.year, today.month, today.day);
  // The table's own rate now, which can be newer than the one at the top.
  final rates = [
    for (final r in table.rates)
      if (!r.$1.isAfter(day)) r,
  ];
  int? rate = rates.lastOrNull?.$2 ?? saidRate;
  if (rate == null) {
    final monthly = <double>[
      for (var k = 0; k < months.length - 1; k++)
        if (owedBefore(k) > 0) months[k].interestMinor * 120000 / owedBefore(k),
    ]..sort();
    if (monthly.isNotEmpty) {
      final middle = monthly[monthly.length ~/ 2].round();
      final five = (middle / 5).round() * 5;
      rate = (middle - five).abs() <= 2 ? five : middle;
    }
  }
  final firstOwed = owedBefore(0);
  final next = months.indexOf(unpaid.first);
  // Payouts still to come (a table can plan them) are not owed yet.
  final paid = [
    for (final d in table.disbursements)
      if (!d.$1.isAfter(day)) d,
  ];
  final paidOut = paid.fold<int>(0, (s, d) => s + d.$2);
  final toCome = table.disbursements
      .where((d) => d.$1.isAfter(day) && !d.$1.isAfter(unpaid.first.date))
      .fold<int>(0, (s, d) => s + d.$2);
  // Without a balance column, a missing row would make the sum too small.
  final sure = skipped == 0 || months[next].openingMinor != null;
  return LoanFile(
    months: months,
    name: name,
    lender: lender,
    amountMinor: paidOut > 0
        ? paidOut
        : saidAmount != null && saidAmount >= firstOwed
        ? saidAmount
        : sure
            ? firstOwed
            : null,
    outstandingMinor: sure ? owedBefore(next) - toCome : saidLeft,
    rateBps: rate == null ? null : rate.clamp(0, 10000),
    monthsLeft: unpaid.length + gapsAhead,
    emiMinor: emi,
    startDate: paid.isNotEmpty
        ? paid.first.$1
        : saidStart ?? months.first.date,
    nextDue: unpaid.first.date,
    skippedRows: skipped,
    guessedPaid: !table.saysPaid,
    sanctionedMinor: saidSanction,
    disbursements: paid,
    rates: rates,
    dailyInterest: table.daily,
    interestOnly: unpaid.first.principalMinor == 0 &&
        unpaid.first.interestMinor > 0,
  );
}
