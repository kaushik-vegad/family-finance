// Finds the transactions in the text of a bank or card statement: a PDF, or a
// photo or scan read by the phone. Pure Dart, so it can be tested.
//
// Text has no columns, so nothing says which number is the withdrawal and which
// the balance. The numbers themselves do: when the last one on each line is the
// one before it plus or minus the amount, it is the balance, and that also says
// whether the money went in or out. Lines that this proves are marked as
// checked; the rest are counted, so the person can be told to look at them.

import 'statement_import.dart';

class StatementText {
  const StatementText({
    required this.rows,
    required this.count,
    required this.unsureOn,
  });

  /// A table with a header row, for [detectStatementHeader].
  final List<List<String>> rows;

  /// Transactions found.
  final int count;

  /// The dates of lines where in or out is a guess.
  final List<DateTime> unsureOn;
  int get unsure => unsureOn.length;

  bool get found => count > 0;
}

final _money = RegExp(
    r'(?<![\d,.\w/-])((?:\+\s?|[-(])?(?:(?:rs\.?|inr|₹|`)\s?)?[-+]?'
    r'(?:\d{1,3}(?:,\d{2,3})+|\d+)\.\d{2}\)?'
    r'(?:\s?\(?(?:dr|cr)\b\.?\)?|\s?[dc](?=\s*$)|[-+](?=\s|$))?)(?![\d.,]*\d)',
    caseSensitive: false);

final _fullDate = RegExp(
    r'^(\d{1,2}[-/.]\d{1,2}[-/.](?:\d{4}|\d{2})|\d{4}-\d{2}-\d{2}|'
    r'\d{1,2}[\s\-/]?[a-z]{3,9}[\s\-/,]*(?:\d{4}|\d{2})|'
    r'[a-z]{3,9}\s\d{1,2},?\s\d{4})(?![\d])',
    caseSensitive: false);
final _lastDate = RegExp(r'\s\d{1,2}[-/.]\d{1,2}[-/.](?:\d{4}|\d{2})\s*$');
final _shortDate = RegExp(
    r'^(\d{1,2})[\s\-/](jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\b',
    caseSensitive: false);
final _serial = RegExp(r'^\d{1,4}[.)]?\s+(?=\d{1,2}[-/.\s]|\d{4}-)');

/// Page headers and footers, and lines about the statement itself.
final _noise = RegExp(
    r'\bpage\b|statement of|statement (?:date|period|from|summary)|'
    r'account (?:no|number|branch|type|status)|opening balance|closing balance|'
    r'brought forward|carried forward|b/f|c/f|grand total|\btotals?\s*:?\s*[\d₹]|'
    r'computer generated|does not require|registered office|customer (?:id|care)|'
    r'\bifsc\b|\bmicr\b|\bgstin?\b|nomination|www\.|\*{3}|'
    r'(?:withdrawals?|debits?|deposits?|credits?).*balance|'
    r'date.*(?:narration|particulars|description|details|remarks)|'
    r'minimum amount due|total amount due|credit limit|available (?:credit|limit)|'
    r'end of statement|legend',
    caseSensitive: false);

/// A dated line that is still not a transaction.
final _summary = RegExp(
    r'^(?:closing balance|grand total|totals?\s*:?\s*(?:[\d₹]|rs|inr)|'
    r'carried forward|c/f\b|'
    r'(?:to|-)\s+\d)',
    caseSensitive: false);

class _Entry {
  _Entry(this.date);
  final DateTime date;
  final words = <String>[];
  final amounts = <ParsedAmount>[];

  /// Figures printed with a plus: money in.
  final plus = <ParsedAmount>{};
  var lines = 0;
  var closed = false;
}

/// "12 Jul" gets the year in which it is on or before [last].
DateTime? _withYear(String text, DateTime last) {
  for (final year in [last.year, last.year - 1]) {
    final date = parseStatementDate('$text $year');
    if (date != null && !date.isAfter(last)) return date;
  }
  return null;
}

StatementText readStatementText(
  String text, {
  required DateTime today,
  bool isCreditCard = false,
}) {
  final lines = [
    for (final line in text.split(RegExp(r'[\r\n]+')))
      line.replaceAll(RegExp(r'\s+'), ' ').trim(),
  ]..removeWhere((l) => l.isEmpty);

  // Which way round the dates are, and the last day the statement is about.
  final starts = <String>[];
  for (final line in lines) {
    final m = _fullDate.firstMatch(line.replaceFirst(_serial, ''));
    if (m != null) starts.add(m[1]!);
  }
  final dayFirst = guessDayFirst(starts);
  var last = DateTime(1990);
  final anyDate = RegExp(
      r'\d{1,2}[-/.]\d{1,2}[-/.]\d{4}|\d{1,2}[\s-][A-Za-z]{3,9}[\s,-]+\d{4}|'
      r'[A-Za-z]{3,9} \d{1,2}, ?\d{4}');
  for (final line in lines) {
    for (final m in anyDate.allMatches(line)) {
      final date = parseStatementDate(m[0]!, dayFirst: dayFirst);
      if (date != null && !date.isAfter(today) && date.isAfter(last)) {
        last = date;
      }
    }
  }
  if (last.year == 1990) last = today;

  // An entry begins with a date and goes on until the next one.
  int? opening;
  final entries = <_Entry>[];
  _Entry? open;
  for (final raw in lines) {
    var line = raw;
    final numbered = line.replaceFirst(_serial, '');
    DateTime? date;
    var rest = line;
    final full = _fullDate.firstMatch(numbered);
    final short = full == null ? _shortDate.firstMatch(numbered) : null;
    if (full != null) {
      date = parseStatementDate(full[1]!, dayFirst: dayFirst);
      rest = numbered.substring(full.end).trim();
    } else if (short != null) {
      date = _withYear('${short[1]} ${short[2]}', last);
      rest = numbered.substring(short.end).trim();
    }

    if (RegExp(r'opening balance|brought forward|\bb/f\b', caseSensitive: false)
        .hasMatch(line)) {
      final amounts = _money.allMatches(line).toList();
      if (amounts.isNotEmpty) {
        opening ??= _signed(parseStatementAmount(amounts.last[0]!));
      }
      open = null;
      continue;
    }
    if (date != null && _money.hasMatch(rest)
        ? _summary.hasMatch(rest)
        : _noise.hasMatch(line)) {
      open = null;
      continue;
    }

    if (date != null) {
      // The value date, or the time, right after it.
      rest = rest.replaceFirst(
          RegExp(r'^[|,\s]*\d{1,2}:\d{2}(?::\d{2})?(?:\s?[ap]m)?\b',
              caseSensitive: false),
          '').trim();
      final second = _fullDate.firstMatch(rest);
      if (second != null &&
          parseStatementDate(second[1]!, dayFirst: dayFirst) != null) {
        rest = rest.substring(second.end).trim();
      }
      open = _Entry(date);
      entries.add(open);
    } else {
      if (open == null || open.closed || open.lines >= 6) continue;
      rest = line;
    }
    open.lines++;

    final found = _money.allMatches(rest).toList();
    final amounts = <ParsedAmount>[];
    for (final m in found) {
      final amount = parseStatementAmount(m[0]!);
      if (amount == null) continue;
      amounts.add(amount);
      if (m[0]!.trim().startsWith('+')) open.plus.add(amount);
    }
    final words = rest
        .replaceAll(_money, ' ')
        // The value date, printed after the narration.
        .replaceAll(_lastDate, '')
        .replaceAll(RegExp(r'\s[-|]\s|[|₹`]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (amounts.isNotEmpty) {
      // A second line of figures with words belongs to something else.
      if (open.amounts.isNotEmpty && date == null && words.length > 3) {
        if (open.amounts.where((a) => a.minor > 0).length >= 2) {
          open.closed = true;
          continue;
        }
      }
      open.amounts.addAll(amounts);
    }
    if (words.isNotEmpty) open.words.add(words);
  }
  entries.removeWhere((e) =>
      !e.amounts.any((a) => a.minor > 0) ||
      // "15 Dec 2026 5,000.00" at the top of a card statement: when to pay.
      (isCreditCard && _describe(e.words).isEmpty));
  if (entries.isEmpty) {
    return const StatementText(rows: [], count: 0, unsureOn: []);
  }

  // Is the last figure a running balance? And is the oldest entry first?
  int? balanceOf(_Entry e) =>
      e.amounts.length >= 2 ? _signed(e.amounts.last) : null;
  List<int> movesOf(_Entry e) => [
        for (final a in e.amounts.take(e.amounts.length - 1))
          if (a.minor > 0) a.minor,
      ];
  int fits(List<_Entry> order) {
    var n = 0;
    for (var i = 1; i < order.length; i++) {
      final a = balanceOf(order[i - 1]);
      final b = balanceOf(order[i]);
      if (a == null || b == null) continue;
      if (movesOf(order[i]).contains((b - a).abs())) n++;
    }
    return n;
  }

  final backwards = entries.reversed.toList();
  final forwardFits = fits(entries);
  final backwardFits = fits(backwards);
  final withTwo = entries.where((e) => e.amounts.length >= 2).length;
  final newestFirst = backwardFits > forwardFits;
  final best = newestFirst ? backwardFits : forwardFits;
  final hasBalance = entries.length == 1
      ? withTwo == 1 && !isCreditCard
      : best > 0 && best * 2 >= entries.length - 1 ||
          (!isCreditCard && withTwo * 10 >= entries.length * 9);

  final order = newestFirst ? backwards : entries;
  final unsure = <DateTime>[];
  final out = <List<String>>[];
  int? before = opening;
  for (final e in order) {
    final description = _describe(e.words);
    int amount;
    bool? moneyOut;
    final balance = hasBalance ? balanceOf(e) : null;
    if (balance != null) {
      final moves = movesOf(e);
      final change = before == null ? null : balance - before;
      if (change != null && change != 0 && moves.contains(change.abs())) {
        amount = change.abs();
        moneyOut = change < 0;
      } else {
        amount = moves.isEmpty ? 0 : moves.last;
        final printed = e.amounts
            .take(e.amounts.length - 1)
            .where((a) => a.minor == amount)
            .firstOrNull;
        moneyOut = _direction(printed, e.words, false);
        if (moneyOut == null) {
          // "0.00 500.00 9,500.00": which of the two columns is empty.
          final columns = e.amounts.take(e.amounts.length - 1).toList();
          if (columns.length == 2 && columns.any((a) => a.minor == 0)) {
            moneyOut = columns.first.minor > 0;
          }
        }
        if (moneyOut == null) unsure.add(e.date);
      }
      before = balance;
    } else {
      // Card lines: the last figure is rupees; an earlier one is the price in
      // another currency.
      final printed = e.amounts.lastWhere((a) => a.minor > 0);
      amount = printed.minor;
      moneyOut = e.plus.contains(printed)
          ? false
          : _direction(printed, e.words, isCreditCard);
      if (moneyOut == null) unsure.add(e.date);
    }
    if (amount <= 0) continue;
    final goesOut = moneyOut ?? true;
    out.add([
      _iso(e.date),
      description.isEmpty ? 'Statement entry' : description,
      goesOut ? _plain(amount) : '',
      goesOut ? '' : _plain(amount),
      balance == null ? '' : _plain(balance),
    ]);
  }
  return StatementText(
    rows: [
      ['Date', 'Description', 'Withdrawal', 'Deposit', 'Balance'],
      ...newestFirst ? out.reversed : out,
    ],
    count: out.length,
    unsureOn: unsure,
  );
}

int? _signed(ParsedAmount? amount) => amount == null
    ? null
    : amount.negative || amount.marker == 'dr'
        ? -amount.minor
        : amount.minor;

/// Money out, in, or null when nothing says so.
bool? _direction(ParsedAmount? amount, List<String> words, bool isCreditCard) {
  if (amount == null) return null;
  if (amount.marker != null) return amount.marker == 'dr';
  if (amount.negative) return !isCreditCard;
  final text = words.join(' ').toLowerCase();
  if (isCreditCard) {
    // A plain figure on a card is a purchase; payments are marked, or named.
    return !RegExp(r'payment received|payment\s*-?\s*thank|refund|cashback|'
            r'reversal|autopay|bbps payment')
        .hasMatch(text);
  }
  if (RegExp(r'(?:^|[\s/\-])cr(?:[\s/\-]|$)|\bsalary\b|\bdeposit\b|'
          r'\bcredited\b|interest (?:credit|paid|capitalised)|\brefund\b|'
          r'^by ')
      .hasMatch(text)) {
    return false;
  }
  if (RegExp(r'(?:^|[\s/\-])dr(?:[\s/\-]|$)|\bdebited\b|\batm\b|\bwithdrawal\b|'
          r'^to |\bpos\b|\bcharges?\b')
      .hasMatch(text)) {
    return true;
  }
  return null;
}

String _describe(List<String> words) {
  final text = words
      .join(' ')
      .replaceAll(RegExp(r'(?:^|\s)(?:dr|cr|c)\.?(?=\s*$)', caseSensitive: false), '')
      .trim();
  return text.length <= 200 ? text : text.substring(0, 200).trim();
}

String _iso(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String _plain(int minor) {
  final abs = minor.abs();
  return '${minor < 0 ? '-' : ''}${abs ~/ 100}.'
      '${(abs % 100).toString().padLeft(2, '0')}';
}
