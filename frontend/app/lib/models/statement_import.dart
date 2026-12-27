// Reads bank and credit-card statement CSVs of any layout.
//
// Everything here is pure Dart (no Flutter, no Supabase) so it can be unit
// tested. Money is integer minor units (paise).

import 'csv_parser.dart';

// ---------------------------------------------------------------------------
// Columns
// ---------------------------------------------------------------------------

/// Zero-based column indexes. Null means "not in this file".
class StatementColumns {
  const StatementColumns({
    this.date,
    this.description,
    this.debit,
    this.credit,
    this.amount,
    this.direction,
    this.balance,
    this.reference,
  });

  final int? date;
  final int? description;

  /// Separate money-out and money-in columns (HDFC, ICICI, SBI, Axis...).
  final int? debit;
  final int? credit;

  /// A single amount column (cards, Kotak...).
  final int? amount;

  /// A Dr/Cr (or Debit/Credit) marker for [amount].
  final int? direction;
  final int? balance;
  final int? reference;

  bool get hasAmount => debit != null || credit != null || amount != null;

  /// A copy with one column changed. [role] is one of 'date', 'description',
  /// 'debit', 'credit', 'amount', 'direction', 'balance', 'reference'.
  StatementColumns withRole(String role, int? index) {
    return StatementColumns(
      date: role == 'date' ? index : date,
      description: role == 'description' ? index : description,
      debit: role == 'debit' ? index : debit,
      credit: role == 'credit' ? index : credit,
      amount: role == 'amount' ? index : amount,
      direction: role == 'direction' ? index : direction,
      balance: role == 'balance' ? index : balance,
      reference: role == 'reference' ? index : reference,
    );
  }
}

enum _Role {
  date,
  valueDate,
  description,
  debit,
  credit,
  amount,
  debitCreditCombined,
  direction,
  balance,
  reference,
}

String _normaliseHeader(String header) => header
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
    .trim();

/// Returns the role of a header cell and a priority (lower is better).
(_Role, int)? _classifyHeader(String header) {
  final h = _normaliseHeader(header);
  if (h.isEmpty) return null;

  // Direction markers first: "Dr / Cr", "CR/DR", "BillingAmountSign".
  if (h == 'dr cr' || h == 'cr dr' || h == 'drcr' || h == 'crdr') {
    return (_Role.direction, 0);
  }
  if (h.contains('sign') || h == 'debit credit indicator') {
    return (_Role.direction, 1);
  }
  if (h == 'transaction type' || h == 'type' || h == 'txn type') {
    return (_Role.direction, 5);
  }

  // Kotak-style: one column called "Debit/Credit" holds the amount.
  if (h == 'debit credit') return (_Role.debitCreditCombined, 0);

  if (h.contains('balance') || h == 'bal' || h == 'closing bal') {
    return (_Role.balance, 0);
  }

  // "Dr Amount", "Amount (Cr)", "Cr. Amt": one side each.
  final words = h.split(' ').toSet();
  final amountWord = words.contains('amount') || words.contains('amt');
  final sided = amountWord && words.contains('dr') != words.contains('cr');

  if (h.contains('withdrawal') ||
      h.contains('withdrawl') ||
      (h.contains('debit') && !h.contains('credit')) ||
      (sided && words.contains('dr')) ||
      h == 'dr' ||
      h.contains('paid out') ||
      h.contains('money out')) {
    return (_Role.debit, 0);
  }
  if (h.contains('deposit') ||
      (h.contains('credit') && !h.contains('debit') && !h.contains('card')) ||
      (sided && words.contains('cr')) ||
      h == 'cr' ||
      h.contains('paid in') ||
      h.contains('money in')) {
    return (_Role.credit, 0);
  }

  if (h.contains('amount') || amountWord) {
    // "Amount (USD)" beside "Amount (INR)": the rupees are what was charged.
    if (h.contains('foreign') || h.contains('original') || h.contains('usd') ||
        h.contains('intl') || h.contains('currency')) {
      return (_Role.amount, 3);
    }
    // "Debit / Credit Amount" is one column holding either.
    return (_Role.amount, 0);
  }

  if (h.contains('date') || h == 'dt' || h.endsWith(' dt')) {
    if (h.contains('value')) return (_Role.valueDate, 0);
    if (h.contains('tran') || h.contains('txn') || h.contains('posting')) {
      return (_Role.date, 0);
    }
    return (_Role.date, 1);
  }

  if (h.contains('narration') ||
      h.contains('particulars') ||
      h.contains('remarks') ||
      h.contains('description') ||
      h.contains('details') ||
      h.contains('merchant') ||
      h == 'transaction') {
    return (_Role.description, 0);
  }

  if (h.contains('chq') ||
      h.contains('cheque') ||
      h.contains('ref') ||
      h.contains('utr')) {
    return (_Role.reference, 0);
  }
  return null;
}

/// Maps header cells to columns. When two cells compete for a role, the better
/// priority wins, then the left-most cell.
StatementColumns guessColumns(List<String> headers) {
  final best = <_Role, (int index, int priority)>{};
  for (var i = 0; i < headers.length; i++) {
    final classified = _classifyHeader(headers[i]);
    if (classified == null) continue;
    final (role, priority) = classified;
    final current = best[role];
    if (current == null || priority < current.$2) {
      best[role] = (i, priority);
    }
  }

  // A plain "Date" is a fallback for the transaction date; a value date is a
  // last resort.
  final date = best[_Role.date]?.$1 ?? best[_Role.valueDate]?.$1;

  // A column typed "Transaction Type" is only a Dr/Cr marker when there is a
  // single amount column and no separate debit/credit columns.
  var direction = best[_Role.direction];
  final hasSplit = best.containsKey(_Role.debit) || best.containsKey(_Role.credit);
  if (hasSplit && direction != null && direction.$2 >= 5) direction = null;

  // A "Debit/Credit" column is the amount itself (Kotak) unless there is a
  // separate "Amount" column, in which case it is the Dr/Cr marker.
  final combined = best[_Role.debitCreditCombined]?.$1;
  final plainAmount = best[_Role.amount]?.$1;
  final amount = plainAmount ?? combined;
  final directionColumn =
      direction?.$1 ?? (plainAmount != null ? combined : null);

  return StatementColumns(
    date: date,
    description: best[_Role.description]?.$1,
    debit: best[_Role.debit]?.$1,
    credit: best[_Role.credit]?.$1,
    amount: hasSplit ? null : amount,
    direction: hasSplit ? null : directionColumn,
    balance: best[_Role.balance]?.$1,
    reference: best[_Role.reference]?.$1,
  );
}

class StatementHeader {
  const StatementHeader({
    required this.rowIndex,
    required this.headers,
    required this.columns,
  });

  /// Index of the header row within the parsed rows.
  final int rowIndex;
  final List<String> headers;
  final StatementColumns columns;
}

/// Finds the header row. Bank exports often start with the account holder's
/// name, account number and a date range before the real header.
StatementHeader? detectStatementHeader(List<List<String>> rows) {
  StatementHeader? best;
  var bestScore = 0;
  final limit = rows.length < 200 ? rows.length : 200;
  for (var i = 0; i < limit; i++) {
    final columns = guessColumns(rows[i]);
    if (columns.date == null || !columns.hasAmount) continue;
    var score = 2;
    if (columns.description != null) score += 2;
    if (columns.debit != null && columns.credit != null) score += 1;
    if (columns.balance != null) score += 1;
    if (score > bestScore) {
      best = StatementHeader(rowIndex: i, headers: rows[i], columns: columns);
      bestScore = score;
    }
  }
  return best;
}

// ---------------------------------------------------------------------------
// Dates
// ---------------------------------------------------------------------------

const _months = {
  'jan': 1, 'january': 1, 'feb': 2, 'february': 2, 'mar': 3, 'march': 3,
  'apr': 4, 'april': 4, 'may': 5, 'jun': 6, 'june': 6, 'jul': 7, 'july': 7,
  'aug': 8, 'august': 8, 'sep': 9, 'sept': 9, 'september': 9, 'oct': 10,
  'october': 10, 'nov': 11, 'november': 11, 'dec': 12, 'december': 12,
};

DateTime? _validDate(int year, int month, int day) {
  if (year < 1990 || year > 2100) return null;
  final date = DateTime(year, month, day);
  if (date.year != year || date.month != month || date.day != day) return null;
  return date;
}

int _fullYear(int year) => year < 100 ? 2000 + year : year;

/// Parses the date formats Indian banks use: 01/12/2026, 01-12-26, 1 Dec 2026,
/// 01-Dec-26, 2026-12-01, with an optional time. Numeric dates are read day
/// first unless [dayFirst] is false.
DateTime? parseStatementDate(String text, {bool dayFirst = true}) {
  var value = text.trim();
  if (value.isEmpty) return null;

  // Drop a trailing time such as " 10:15:00" or "T10:15".
  value = value.replaceFirst(RegExp(r'[T\s]+\d{1,2}:\d{2}(:\d{2})?(\s*[APap][Mm])?$'), '');

  var m = RegExp(r'^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$').firstMatch(value);
  if (m != null) {
    return _validDate(
        int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }

  m = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})$').firstMatch(value);
  if (m != null) {
    final a = int.parse(m[1]!);
    final b = int.parse(m[2]!);
    final year = _fullYear(int.parse(m[3]!));
    return dayFirst ? _validDate(year, b, a) : _validDate(year, a, b);
  }

  m = RegExp(r'^(\d{1,2})[\s\-/.,]*([A-Za-z]{3,9})[\s\-/.,]*(\d{2,4})$')
      .firstMatch(value);
  if (m != null) {
    final month = _months[m[2]!.toLowerCase()];
    if (month == null) return null;
    return _validDate(_fullYear(int.parse(m[3]!)), month, int.parse(m[1]!));
  }

  m = RegExp(r'^([A-Za-z]{3,9})[\s\-/.]*(\d{1,2})[\s,\-/.]+(\d{2,4})$')
      .firstMatch(value);
  if (m != null) {
    final month = _months[m[1]!.toLowerCase()];
    if (month == null) return null;
    return _validDate(_fullYear(int.parse(m[3]!)), month, int.parse(m[2]!));
  }
  return null;
}

/// Decides between day-first and month-first from sample date cells. A first
/// part above 12 means day-first, a second part above 12 means month-first,
/// and an ambiguous file is read day-first (the Indian convention).
bool guessDayFirst(Iterable<String> samples) {
  var dayFirstVotes = 0;
  var monthFirstVotes = 0;
  for (final sample in samples) {
    final m = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})').firstMatch(sample.trim());
    if (m == null) continue;
    if (int.parse(m[1]!) > 12) dayFirstVotes++;
    if (int.parse(m[2]!) > 12) monthFirstVotes++;
  }
  return monthFirstVotes <= dayFirstVotes;
}

// ---------------------------------------------------------------------------
// Amounts
// ---------------------------------------------------------------------------

class ParsedAmount {
  const ParsedAmount({
    required this.minor,
    this.negative = false,
    this.marker,
  });

  /// Always zero or positive.
  final int minor;

  /// Written with a minus sign or in brackets.
  final bool negative;

  /// 'dr' or 'cr' when the cell carried one ("1,234.00 Cr").
  final String? marker;
}

/// Parses "1,23,456.78", "Rs. 500", "(250.00)", "-99.5", "1,200.00 Cr",
/// "Dr 40". Returns null when there is no number. Never uses floating point.
ParsedAmount? parseStatementAmount(String text) {
  // Signs and spaces some banks print around the figure: a rupee sign that
  // came out as a backtick, quotes from Excel, a long minus, "500/-".
  var value = text
      .replaceAll(RegExp('[\u2212\u2012\u2013\u2014]'), '-')
      .replaceAll(RegExp('[`\'"*=\u200b\u200e\u200f\ufeff]'), '')
      .replaceFirst(RegExp(r'/-\s*$'), '')
      // "500.00 (Dr)"
      .replaceFirstMapped(
          RegExp(r'[(\[]\s*(dr|cr|d|c)\.?\s*[)\]]\s*$', caseSensitive: false),
          (m) => ' ${m[1]!.toLowerCase().startsWith('d') ? 'dr' : 'cr'}')
      // "500.00 C"
      .replaceFirstMapped(RegExp(r'(?<=\d)\s*([dc])\s*$', caseSensitive: false),
          (m) => m[1]!.toLowerCase() == 'd' ? ' dr' : ' cr')
      .trim();
  if (value.isEmpty) return null;

  String? marker;
  final suffix = RegExp(r'\s*(?<![a-z])(dr|cr|debit|credit)\.?\s*$', caseSensitive: false)
      .firstMatch(value);
  final prefix = RegExp(r'^\s*(dr|cr|debit|credit)\.?\s+', caseSensitive: false)
      .firstMatch(value);
  if (suffix != null) {
    marker = suffix[1]!.toLowerCase().startsWith('d') ? 'dr' : 'cr';
    value = value.substring(0, suffix.start);
  } else if (prefix != null) {
    marker = prefix[1]!.toLowerCase().startsWith('d') ? 'dr' : 'cr';
    value = value.substring(prefix.end);
  }

  value = value
      .replaceAll(RegExp(r'(?<![a-z])(rs|inr)(?![a-z])\.?', caseSensitive: false), '')
      .replaceAll('₹', '')
      .replaceAll(',', '')
      .replaceAll(RegExp(r'\s'), '');

  var negative = false;
  if (value.startsWith('(') && value.endsWith(')')) {
    negative = true;
    value = value.substring(1, value.length - 1);
  }
  if (value.startsWith('-')) {
    negative = true;
    value = value.substring(1);
  } else if (value.endsWith('-')) {
    negative = true;
    value = value.substring(0, value.length - 1);
  }
  if (value.startsWith('+')) {
    value = value.substring(1);
  } else if (value.endsWith('+')) {
    value = value.substring(0, value.length - 1);
  }

  final m = RegExp(r'^(\d*)(?:\.(\d*))?$').firstMatch(value);
  if (m == null || (m[1]!.isEmpty && (m[2] ?? '').isEmpty)) return null;

  // More digits than any amount has: a card, account or reference number.
  if (m[1]!.length > 13) return null;
  final whole = m[1]!.isEmpty ? 0 : int.parse(m[1]!);
  var fraction = m[2] ?? '';
  var roundUp = false;
  if (fraction.length > 2) {
    roundUp = fraction.codeUnitAt(2) >= 53; // '5'
    fraction = fraction.substring(0, 2);
  }
  fraction = fraction.padRight(2, '0');
  var minor = whole * 100 + int.parse(fraction);
  if (roundUp) minor += 1;
  return ParsedAmount(minor: minor, negative: negative, marker: marker);
}

// ---------------------------------------------------------------------------
// Rows
// ---------------------------------------------------------------------------

/// How a single amount column signals money going out.
enum AmountConvention {
  /// Bank statements: a minus sign means money out.
  negativeIsMoneyOut,

  /// Credit-card statements: a plain positive amount is a purchase (money
  /// out); a "Cr" marker or a minus sign is a payment or refund.
  positiveIsMoneyOut,
}

class StatementMapping {
  const StatementMapping({
    required this.columns,
    this.dayFirst = true,
    this.convention = AmountConvention.negativeIsMoneyOut,
  });

  final StatementColumns columns;
  final bool dayFirst;
  final AmountConvention convention;
}

class ImportRow {
  const ImportRow({
    required this.lineNumber,
    required this.raw,
    this.date,
    this.description = '',
    this.amountMinor = 0,
    this.moneyOut = true,
    this.balanceMinor,
    this.reference = '',
    this.error,
  });

  /// 1-based line within the parsed file (blank lines are not counted).
  final int lineNumber;
  final List<String> raw;
  final DateTime? date;
  final String description;

  /// Always positive.
  final int amountMinor;

  /// True for a debit / withdrawal / purchase.
  final bool moneyOut;
  final int? balanceMinor;
  final String reference;
  final String? error;

  bool get isValid => error == null && date != null && amountMinor > 0;
}

String _cell(List<String> row, int? index) =>
    index != null && index >= 0 && index < row.length ? row[index].trim() : '';

/// Money in a cell nobody mapped: "1,250.00", not a cheque number.
final _moneyCell = RegExp(r'\d[\d,]*\.\d{1,2}(?!\d)|\d,\d{2,3}(?!\d)');

/// The amount of a dated row whose own columns are empty: some banks shift a
/// row sideways, or put the amount where the header says something else. Used
/// only when exactly one other cell can be it, or when the balance proves it.
(int, bool?)? _amountElsewhere(
    List<String> row, StatementColumns c, int? before, int? balance) {
  final change =
      before == null || balance == null ? null : balance - before;
  final found = <ParsedAmount>[];
  for (var i = 0; i < row.length; i++) {
    if (i == c.date || i == c.description || i == c.balance ||
        i == c.reference) {
      continue;
    }
    if (!_moneyCell.hasMatch(row[i])) continue;
    final amount = parseStatementAmount(row[i]);
    if (amount == null || amount.minor <= 0) continue;
    if (change != null && change != 0 && amount.minor == change.abs()) {
      return (amount.minor, change < 0);
    }
    found.add(amount);
  }
  if (found.length != 1) return null;
  final marker = found.first.marker ??
      row.map(_directionMarker).whereType<String>().firstOrNull;
  return (
    found.first.minor,
    marker == null ? (found.first.negative ? true : null) : marker == 'dr',
  );
}

bool _looksLikeNonTransaction(String description) => RegExp(
      r'^(opening|closing|brought forward|carried forward|total|grand total|statement summary|page \d)',
      caseSensitive: false,
    ).hasMatch(description.trim());

/// Reads the data rows after the header. Rows that are clearly not
/// transactions (blank, totals, footers) are dropped. Rows that look like
/// transactions but cannot be read are kept with an [ImportRow.error].
List<ImportRow> parseStatementRows(
  List<List<String>> rows,
  int headerRowIndex,
  StatementMapping mapping,
) {
  final c = mapping.columns;
  final result = <ImportRow>[];
  int? lastBalance;
  var spill = 0;
  var lastKept = -1;

  for (var i = headerRowIndex + 1; i < rows.length; i++) {
    final row = rows[i];
    final description = _cell(row, c.description);
    final dateText = _cell(row, c.date);
    final date = parseStatementDate(dateText, dayFirst: mapping.dayFirst);

    int? amountMinor;
    bool? moneyOut;
    String? error;

    final debit = c.debit == null ? null : parseStatementAmount(_cell(row, c.debit));
    final credit = c.credit == null ? null : parseStatementAmount(_cell(row, c.credit));

    if (c.debit != null || c.credit != null) {
      final debitMinor = debit?.minor ?? 0;
      final creditMinor = credit?.minor ?? 0;
      if (debitMinor > 0 && creditMinor > 0) {
        final net = creditMinor - debitMinor;
        if (net == 0) {
          error = 'Debit and credit are both filled in';
        } else {
          amountMinor = net.abs();
          moneyOut = net < 0;
        }
      } else if (debitMinor > 0) {
        amountMinor = debitMinor;
        moneyOut = true;
      } else if (creditMinor > 0) {
        amountMinor = creditMinor;
        moneyOut = false;
      }
    } else if (c.amount != null) {
      final parsed = parseStatementAmount(_cell(row, c.amount));
      if (parsed != null && parsed.minor > 0) {
        amountMinor = parsed.minor;
        final marker = parsed.marker ?? _directionMarker(_cell(row, c.direction));
        if (marker == 'dr') {
          moneyOut = true;
        } else if (marker == 'cr') {
          moneyOut = false;
        } else if (mapping.convention == AmountConvention.positiveIsMoneyOut) {
          moneyOut = !parsed.negative;
        } else {
          moneyOut = parsed.negative;
        }
      }
    }

    final balanceCell =
        c.balance == null ? null : parseStatementAmount(_cell(row, c.balance));
    final balanceNow = balanceCell == null
        ? null
        : (balanceCell.negative || balanceCell.marker == 'dr')
            ? -balanceCell.minor
            : balanceCell.minor;
    final before = lastBalance;
    if (balanceNow != null && date != null) lastBalance = balanceNow;
    if (amountMinor == null && error == null && date != null) {
      final elsewhere = _amountElsewhere(row, c, before, balanceNow);
      if (elsewhere != null && elsewhere.$2 != null) {
        (amountMinor, moneyOut) = elsewhere;
      }
    }

    final hasAmount = amountMinor != null && amountMinor > 0;

    // One entry printed over several rows: the rest of its narration, or the
    // amount on the row below the date.
    if (date == null &&
        dateText.isEmpty &&
        result.isNotEmpty &&
        lastKept == i - 1 &&
        spill < 4 &&
        !_looksLikeNonTransaction(description)) {
      final last = result.last;
      final wantsAmount = last.date != null && last.error == _noAmount;
      if ((!hasAmount && description.isNotEmpty && _onlyText(row, c)) ||
          (hasAmount && wantsAmount && error == null)) {
        spill++;
        lastKept = i;
        result[result.length - 1] = ImportRow(
          lineNumber: last.lineNumber,
          raw: last.raw,
          date: last.date,
          description: '${last.description} $description'.trim(),
          amountMinor: hasAmount ? amountMinor : last.amountMinor,
          moneyOut: hasAmount ? moneyOut ?? true : last.moneyOut,
          balanceMinor: last.balanceMinor ?? balanceCell?.minor,
          reference: last.reference,
          error: hasAmount ? null : last.error,
        );
        continue;
      }
    }

    // Not a transaction at all: no date, no amount (headers repeated on each
    // page, account details, "Statement Summary" blocks...).
    if (date == null && !hasAmount) continue;
    if (!hasAmount && _looksLikeNonTransaction(description)) continue;
    if (hasAmount && date == null && _looksLikeNonTransaction(description)) {
      continue;
    }

    if (error == null) {
      if (date == null) {
        error = 'Could not read the date "$dateText"';
      } else if (!hasAmount) {
        // A dated row with no money: opening balance, memo lines.
        if (_looksLikeNonTransaction(description) || description.isEmpty) continue;
        // The bank printed 0.00, or the balance did not move: nothing to add.
        final zero = debit?.minor == 0 ||
            credit?.minor == 0 ||
            (c.amount != null &&
                parseStatementAmount(_cell(row, c.amount))?.minor == 0);
        if (zero && (before == null || balanceNow == null || before == balanceNow)) {
          continue;
        }
        error = _noAmount;
      }
    }

    final balance = balanceCell?.minor;
    spill = 0;
    lastKept = i;

    result.add(ImportRow(
      lineNumber: i + 1,
      raw: row,
      date: date,
      description: description,
      amountMinor: amountMinor ?? 0,
      moneyOut: moneyOut ?? true,
      balanceMinor: balance,
      reference: _cell(row, c.reference),
      error: error,
    ));
  }
  return result;
}

const _noAmount = 'No amount found';

/// A row with nothing but words in it, so it belongs to the row above.
bool _onlyText(List<String> row, StatementColumns c) {
  var filled = 0;
  for (final cell in row) {
    if (cell.trim().isNotEmpty) filled++;
  }
  return filled == 1 &&
      !RegExp(r'page|statement|generated|registered|customer|branch|www\.|'
              r'computer|signature|\*{3}|-{4}|legend|note\b',
              caseSensitive: false)
          .hasMatch(_cell(row, c.description));
}

String? _directionMarker(String text) {
  final t = text.trim().toLowerCase();
  if (t.isEmpty) return null;
  if (t == 'dr' || t == 'd' || t.startsWith('debit') || t == 'db') return 'dr';
  if (t == 'cr' || t == 'c' || t.startsWith('credit')) return 'cr';
  return null;
}

/// Builds a first-guess mapping for a parsed file: the detected columns,
/// date order, and sign convention.
StatementMapping guessMapping(
  List<List<String>> rows,
  StatementHeader header, {
  bool isCreditCard = false,
}) {
  final dateColumn = header.columns.date;
  final samples = <String>[];
  if (dateColumn != null) {
    for (var i = header.rowIndex + 1; i < rows.length && samples.length < 50; i++) {
      if (dateColumn < rows[i].length) samples.add(rows[i][dateColumn]);
    }
  }
  return StatementMapping(
    columns: header.columns,
    dayFirst: guessDayFirst(samples),
    convention: isCreditCard
        ? AmountConvention.positiveIsMoneyOut
        : AmountConvention.negativeIsMoneyOut,
  );
}

// ---------------------------------------------------------------------------
// Duplicates
// ---------------------------------------------------------------------------

/// A transaction already in the app for the account being imported into.
class ExistingTransaction {
  const ExistingTransaction({
    required this.date,
    required this.amountMinor,
    required this.moneyOut,
  });

  final DateTime date;
  final int amountMinor;
  final bool moneyOut;
}

String _dupKey(DateTime date, int amountMinor, bool moneyOut) =>
    '${date.year}-${date.month}-${date.day}|$amountMinor|${moneyOut ? 'out' : 'in'}';

/// Returns, for each row (same order), whether it already exists.
///
/// Two genuinely identical purchases on one day are normal, so matching is by
/// count: if the app already holds 2 of a (date, amount, direction) and the
/// file has 3, the first 2 are duplicates and the 3rd is new.
List<bool> findDuplicates(
  List<ImportRow> rows,
  List<ExistingTransaction> existing,
) {
  final available = <String, int>{};
  for (final tx in existing) {
    final key = _dupKey(tx.date, tx.amountMinor, tx.moneyOut);
    available[key] = (available[key] ?? 0) + 1;
  }
  return [
    for (final row in rows)
      if (!row.isValid)
        false
      else
        () {
          final key = _dupKey(row.date!, row.amountMinor, row.moneyOut);
          final left = available[key] ?? 0;
          if (left > 0) {
            available[key] = left - 1;
            return true;
          }
          return false;
        }(),
  ];
}

// ---------------------------------------------------------------------------
// Category rules
// ---------------------------------------------------------------------------

class CategoryRule {
  const CategoryRule({
    required this.id,
    required this.pattern,
    required this.kind,
    required this.category,
  });

  final String id;

  /// Matched anywhere in the description, ignoring case.
  final String pattern;

  /// 'expense' or 'income'.
  final String kind;
  final String category;
}

/// A starter keyword (used only when none of the person's own rules match, and
/// only if that category exists in their list).
class CategoryHint {
  const CategoryHint(this.keyword, this.kind, this.category);
  final String keyword;
  final String kind;
  final String category;
}

const builtInCategoryHints = <CategoryHint>[
  CategoryHint('swiggy', 'expense', 'Food Delivery'),
  CategoryHint('zomato', 'expense', 'Food Delivery'),
  CategoryHint('bigbasket', 'expense', 'Groceries'),
  CategoryHint('blinkit', 'expense', 'Groceries'),
  CategoryHint('zepto', 'expense', 'Groceries'),
  CategoryHint('instamart', 'expense', 'Groceries'),
  CategoryHint('dmart', 'expense', 'Groceries'),
  CategoryHint('country delight', 'expense', 'Milk & Dairy'),
  CategoryHint('milkbasket', 'expense', 'Milk & Dairy'),
  CategoryHint('licious', 'expense', 'Meat, Fish & Eggs'),
  CategoryHint('freshtohome', 'expense', 'Meat, Fish & Eggs'),
  CategoryHint('uber', 'expense', 'Cab & Auto'),
  CategoryHint('ola', 'expense', 'Cab & Auto'),
  CategoryHint('rapido', 'expense', 'Cab & Auto'),
  CategoryHint('irctc', 'expense', 'Travel & Holidays'),
  CategoryHint('makemytrip', 'expense', 'Travel & Holidays'),
  CategoryHint('netflix', 'expense', 'Subscriptions & OTT'),
  CategoryHint('hotstar', 'expense', 'Subscriptions & OTT'),
  CategoryHint('spotify', 'expense', 'Subscriptions & OTT'),
  CategoryHint('youtube', 'expense', 'Subscriptions & OTT'),
  CategoryHint('amazon', 'expense', 'Shopping'),
  CategoryHint('flipkart', 'expense', 'Shopping'),
  CategoryHint('myntra', 'expense', 'Clothing'),
  CategoryHint('airtel', 'expense', 'Mobile & Recharge'),
  CategoryHint('jio', 'expense', 'Mobile & Recharge'),
  CategoryHint('vodafone', 'expense', 'Mobile & Recharge'),
  CategoryHint('electricity', 'expense', 'Electricity'),
  CategoryHint('bescom', 'expense', 'Electricity'),
  CategoryHint('petrol', 'expense', 'Fuel'),
  CategoryHint('hpcl', 'expense', 'Fuel'),
  CategoryHint('bpcl', 'expense', 'Fuel'),
  CategoryHint('indian oil', 'expense', 'Fuel'),
  CategoryHint('apollo', 'expense', 'Medical & Doctor'),
  CategoryHint('pharmeasy', 'expense', 'Medicines'),
  CategoryHint('netmeds', 'expense', 'Medicines'),
  CategoryHint('1mg', 'expense', 'Medicines'),
  CategoryHint('atm wdl', 'expense', 'Cash Withdrawal'),
  CategoryHint('cash wdl', 'expense', 'Cash Withdrawal'),
  CategoryHint('nwd', 'expense', 'Cash Withdrawal'),
  CategoryHint('salary', 'income', 'Salary'),
  CategoryHint('interest', 'income', 'Interest Income'),
  CategoryHint('int.pd', 'income', 'Interest Income'),
  CategoryHint('dividend', 'income', 'Dividends'),
  CategoryHint('cashback', 'income', 'Refunds & Cashback'),
  CategoryHint('refund', 'income', 'Refunds & Cashback'),
];

enum CategorySource { none, rule, builtIn, manual }

class CategoryChoice {
  const CategoryChoice(this.category, this.source, {this.ruleId});
  final String category;
  final CategorySource source;
  final String? ruleId;
}

/// Picks a category for a transaction description.
///
/// The person's own rules win (longest matching pattern first, so "amazon pay"
/// beats "amazon"), then the built-in hints. A built-in hint is used only when
/// its category exists in [knownCategories] (matched ignoring case); pass null
/// to skip that check.
CategoryChoice? chooseCategory({
  required String description,
  required bool moneyOut,
  required List<CategoryRule> rules,
  Set<String>? knownCategories,
}) {
  final kind = moneyOut ? 'expense' : 'income';
  final text = description.toLowerCase();

  CategoryRule? best;
  for (final rule in rules) {
    if (rule.kind != kind) continue;
    final pattern = rule.pattern.trim().toLowerCase();
    if (pattern.isEmpty || !text.contains(pattern)) continue;
    if (best == null || pattern.length > best.pattern.trim().length) best = rule;
  }
  if (best != null) {
    return CategoryChoice(best.category, CategorySource.rule, ruleId: best.id);
  }

  for (final hint in builtInCategoryHints) {
    if (hint.kind != kind) continue;
    if (!_containsWord(text, hint.keyword)) continue;
    if (knownCategories != null &&
        !knownCategories.contains(hint.category.toLowerCase())) {
      continue;
    }
    return CategoryChoice(hint.category, CategorySource.builtIn);
  }
  return null;
}

// "ola" must not match "cola", but "uber" should match "UBER INDIA".
bool _containsWord(String text, String keyword) {
  if (keyword.length > 4 || keyword.contains(' ') || keyword.contains('.')) {
    return text.contains(keyword);
  }
  return RegExp('(^|[^a-z0-9])${RegExp.escape(keyword)}([^a-z0-9]|\$)')
      .hasMatch(text);
}

const _patternStopWords = {
  'upi', 'neft', 'imps', 'rtgs', 'pos', 'atm', 'ecom', 'pur', 'purchase',
  'payment', 'payments', 'to', 'from', 'transfer', 'trf', 'by', 'the', 'and',
  'ltd', 'pvt', 'private', 'limited', 'india', 'bank', 'card', 'debit',
  'credit', 'ref', 'utr', 'cash', 'wdl', 'inr', 'vpa', 'okaxis', 'okicici',
  'okhdfcbank', 'oksbi', 'ybl', 'ibl', 'axl', 'icici', 'hdfc', 'axis', 'sbi',
  'kotak', 'pay', 'online', 'txn', 'mobile', 'net', 'netbanking', 'billpay',
  'billdesk', 'charges', 'chq', 'cheque', 'dr', 'cr', 'mb', 'ach', 'nach',
  'int', 'for', 'no', 'upiar', 'upiout', 'sent', 'received', 'paid',
};

/// Suggests a short match word for a new rule from a transaction description,
/// skipping payment-method words, bank names and reference numbers.
/// "UPI-SWIGGY-swiggy@icici-ICIC0000-4821-Payment" gives "swiggy".
String? suggestRulePattern(String description) {
  final tokens = description.toLowerCase().split(RegExp(r'[^a-z]+'));
  for (final token in tokens) {
    final isMask = token.split('').toSet().length == 1; // "xxxxxx" card masks
    if (token.length >= 3 && !isMask && !_patternStopWords.contains(token)) {
      return token;
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// Card payments
// ---------------------------------------------------------------------------

/// A credit on a card statement that is the bill being paid (rather than a
/// refund). Importing it as income would be wrong: the matching bank debit is
/// the other half of a transfer.
bool looksLikeCardBillPayment(String description) => RegExp(
      r'(payment\s+(received|recd)|thank\s*you|autopay|auto\s*debit|bbps|neft|imps|upi|net\s*banking|bill\s*payment|payment\s*-)',
      caseSensitive: false,
    ).hasMatch(description);

/// A bank debit that looks like paying a credit-card bill.
bool looksLikeCardBillDebit(String description) => RegExp(
      r'(credit\s*card|cc\s*payment|ccpayment|card\s*payment|cred\s*club|cred\.club|billdesk.*card|autopay.*card)',
      caseSensitive: false,
    ).hasMatch(description);

// ---------------------------------------------------------------------------
// Preview drafts
// ---------------------------------------------------------------------------

enum DraftStatus { ready, duplicate, error, cardPayment, sweep }

/// "SWEEP TO FD", "Rev Sweep From 0000…", "AUTO SWEEP", "FD SWEEP-IN": the
/// bank moving the person's own money to a linked deposit and back.
final _sweepWords = RegExp(
    r'\bsweep\b|sweep[- ]?(in|out)|\bswp\b|flexi ?deposit|auto ?fd|fd ?(break|closure|premat)',
    caseSensitive: false);

bool looksLikeSweep(String description) => _sweepWords.hasMatch(description);

/// One row in the preview, with the choices the person can change.
class ImportDraft {
  ImportDraft({
    required this.row,
    required this.status,
    required this.include,
    required this.type,
    required this.category,
    required this.source,
    this.ruleId,
    this.note,
  });

  final ImportRow row;
  DraftStatus status;
  bool include;

  /// 'expense' or 'income', or 'transfer' when [transferAccountId] is set.
  String type;

  /// For a row that is the person's own money moving (a sweep): the other
  /// account. Money out goes to it; money in comes from it.
  String? transferAccountId;
  String category;
  CategorySource source;
  String? ruleId;
  String? note;

  bool get needsCategory => category.trim().isEmpty;
}

/// [drafts] in the order to save them: oldest first and, within a day, money
/// in before money out, as many statements list the newest first. Saved the
/// other way, spending could be refused because the salary that paid for it
/// had not been saved yet.
List<ImportDraft> inSavingOrder(List<ImportDraft> drafts) {
  final indexed = [for (var i = 0; i < drafts.length; i++) (i, drafts[i])];
  indexed.sort((a, b) {
    final byDate = a.$2.row.date!.compareTo(b.$2.row.date!);
    if (byDate != 0) return byDate;
    if (a.$2.row.moneyOut != b.$2.row.moneyOut) {
      return a.$2.row.moneyOut ? 1 : -1;
    }
    return a.$1.compareTo(b.$1);
  });
  return [for (final (_, draft) in indexed) draft];
}

/// Builds the preview from parsed rows.
///
/// [isCreditCard] marks card-bill payments (credits that look like "payment
/// received") as skipped by default. Duplicates are also skipped by default.
List<ImportDraft> buildDrafts({
  required List<ImportRow> rows,
  required List<ExistingTransaction> existing,
  required List<CategoryRule> rules,
  required bool isCreditCard,
  Set<String>? knownCategories,
}) {
  final duplicates = findDuplicates(rows, existing);
  final drafts = <ImportDraft>[];

  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    final type = row.moneyOut ? 'expense' : 'income';

    if (!row.isValid) {
      drafts.add(ImportDraft(
        row: row,
        status: DraftStatus.error,
        include: false,
        type: type,
        category: '',
        source: CategorySource.none,
        note: row.error,
      ));
      continue;
    }

    final choice = chooseCategory(
      description: row.description,
      moneyOut: row.moneyOut,
      rules: rules,
      knownCategories: knownCategories,
    );

    var status = DraftStatus.ready;
    String? note;
    var include = true;

    if (duplicates[i]) {
      status = DraftStatus.duplicate;
      include = false;
      note = 'Already in your transactions';
    } else if (isCreditCard &&
        !row.moneyOut &&
        looksLikeCardBillPayment(row.description)) {
      status = DraftStatus.cardPayment;
      include = false;
      note = 'Looks like a bill payment. Record it as a transfer from your bank account instead.';
    } else if (!isCreditCard && looksLikeSweep(row.description)) {
      // Own money to a linked deposit and back: not income or spending.
      status = DraftStatus.sweep;
      include = false;
      note = row.moneyOut
          ? 'Sweep to a linked deposit: your own money moving, not spending.'
          : 'Sweep back from a linked deposit: your own money, not income.';
    } else if (!isCreditCard &&
        row.moneyOut &&
        looksLikeCardBillDebit(row.description)) {
      note = 'May be a credit-card bill payment. Consider recording it as a transfer.';
    }

    drafts.add(ImportDraft(
      row: row,
      status: status,
      include: include,
      type: type,
      category: choice?.category ?? '',
      source: choice?.source ?? CategorySource.none,
      ruleId: choice?.ruleId,
      note: note,
    ));
  }
  return drafts;
}

class ImportSummary {
  const ImportSummary({
    required this.count,
    required this.expenseMinor,
    required this.incomeMinor,
    required this.uncategorised,
    this.transfers = 0,
  });

  final int count;
  final int expenseMinor;
  final int incomeMinor;
  final int uncategorised;

  /// Rows imported as transfers (sweeps): neither money in nor out.
  final int transfers;
}

ImportSummary summariseDrafts(Iterable<ImportDraft> drafts) {
  var count = 0;
  var expense = 0;
  var income = 0;
  var uncategorised = 0;
  var transfers = 0;
  for (final draft in drafts) {
    if (!draft.include || !draft.row.isValid) continue;
    count++;
    if (draft.transferAccountId != null) {
      transfers++;
      continue;
    }
    if (draft.type == 'expense') {
      expense += draft.row.amountMinor;
    } else {
      income += draft.row.amountMinor;
    }
    if (draft.needsCategory) uncategorised++;
  }
  return ImportSummary(
    count: count,
    expenseMinor: expense,
    incomeMinor: income,
    uncategorised: uncategorised,
    transfers: transfers,
  );
}

/// Convenience: parse CSV text and detect its layout in one go.
({List<List<String>> rows, StatementHeader? header}) readStatementCsv(String text) {
  final rows = parseCsv(text);
  return (rows: rows, header: detectStatementHeader(rows));
}
