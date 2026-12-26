// Credit card EMIs: the bank's month-by-month table, and where each month is.
//
// Banks show an EMI as a table: a date, whether it is billed, the principal,
// the interest and the EMI. Pasted as text, it is read here to the paisa, so
// the app adds exactly what the bank adds to the card.
//
// Pure Dart (no Flutter or Supabase imports) so it can be unit tested.

import 'credit_card_statement.dart';

int _int(Object? value) =>
    value is num ? value.toInt() : int.tryParse('${value ?? ''}') ?? 0;

/// One month as the bank's table shows it.
class BankEmiMonth {
  const BankEmiMonth({
    required this.date,
    required this.principalMinor,
    required this.interestMinor,
    required this.billed,
  });

  final DateTime date;
  final int principalMinor;
  final int interestMinor;

  /// "Paid" in the bank's table: already put on the card.
  final bool billed;

  Map<String, Object> toJson() => {
        'date': toDbDate(date),
        'principal': principalMinor,
        'interest': interestMinor,
        'billed': billed,
      };
}

/// An EMI read from pasted text. With a [problem] it cannot be used.
class BankEmi {
  const BankEmi({required this.name, required this.months, this.problem});

  final String name;

  /// Oldest first.
  final List<BankEmiMonth> months;
  final String? problem;

  int get principalMinor =>
      months.fold(0, (sum, m) => sum + m.principalMinor);

  int get leftMinor =>
      months.fold(0, (sum, m) => sum + (m.billed ? 0 : m.principalMinor));

  int get billedCount => months.where((m) => m.billed).length;

  BankEmiMonth? get next => months.where((m) => !m.billed).firstOrNull;

  /// The yearly rate in basis points: the first month's interest is charged
  /// on the whole amount.
  int get annualRateBps => principalMinor <= 0 || months.isEmpty
      ? 0
      : (months.first.interestMinor * 120000 / principalMinor)
          .round()
          .clamp(0, 10000);
}

const _monthNumbers = {
  'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6, //
  'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
};

final _token = RegExp(
  r'(?:₹|\brs\.?|\binr)\s*([\d,]+(?:\.\d{1,2})?)' // 1: an amount
  r'|(\d[\d,]*\.\d{2})\b' // 2: an amount without the sign
  r'|\b(unbilled|billed|paid|pending|upcoming)\b' // 3
  r'|\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b' // 4
  r'|\b(20\d{2})\b' // 5: a year
  r'|\b(\d{1,2})\b', // 6: a day
  caseSensitive: false,
);

final _title = RegExp(r'EMI details of\s+([^\r\n]+)', caseSensitive: false);

/// Reads every EMI in [text], as copied from the bank's website.
List<BankEmi> parseBankEmis(String text) {
  final titles = _title.allMatches(text).toList();
  if (titles.isEmpty) return [_parseOne('', text)];
  return [
    for (var i = 0; i < titles.length; i++)
      _parseOne(
        titles[i].group(1)!,
        text.substring(titles[i].end,
            i + 1 < titles.length ? titles[i + 1].start : text.length),
      ),
  ];
}

BankEmi _parseOne(String title, String text) {
  final name = title.trim().replaceFirst(RegExp(r'^[A-Z]{2,5}\*'), '').trim();
  final months = <BankEmiMonth>[];
  String? problem;

  int? year, day, month;
  bool? billed;
  final amounts = <int>[];
  for (final match in _token.allMatches(text)) {
    final money = match.group(1) ?? match.group(2);
    if (money != null) {
      if (billed == null) continue; // The totals below the table.
      amounts.add(parseMinorUnits(money) ?? 0);
      if (amounts.length < 3) continue;
      if (year != null && day != null && month != null) {
        final date = DateTime(year, month, day);
        if ((amounts[0] + amounts[1] - amounts[2]).abs() > 1) {
          problem ??= 'The month of ${toDbDate(date)} does not add up. '
              'Copy the table again.';
        }
        months.add(BankEmiMonth(
          date: date,
          principalMinor: amounts[0],
          interestMinor: amounts[1],
          billed: billed,
        ));
      }
      day = month = null;
      billed = null;
      amounts.clear();
    } else if (match.group(3) != null) {
      if (day == null || month == null) continue; // A heading.
      final word = match.group(3)!.toLowerCase();
      billed = word == 'paid' || word == 'billed';
      amounts.clear();
    } else if (match.group(4) != null) {
      month = _monthNumbers[match.group(4)!.toLowerCase()];
    } else if (match.group(5) != null) {
      year = int.parse(match.group(5)!);
    } else {
      day = int.parse(match.group(6)!);
    }
  }
  months.sort((a, b) => a.date.compareTo(b.date));

  final said = RegExp(r'Total EMI\s*:?\s*(\d+)', caseSensitive: false)
      .firstMatch(text)
      ?.group(1);
  final total = RegExp(
          r'Total principal amount\s*(?:₹|rs\.?|inr)?\s*([\d,]+(?:\.\d{1,2})?)',
          caseSensitive: false)
      .firstMatch(text)
      ?.group(1);
  final sum = months.fold<int>(0, (s, m) => s + m.principalMinor);
  if (months.isEmpty) {
    problem = 'No EMI months were found. Copy the whole table from the '
        'bank\'s page, with the dates and all three amounts.';
  } else if ({for (final m in months) m.date}.length != months.length) {
    problem = 'The same month is there twice. Copy the table again.';
  } else if (said != null && int.parse(said) != months.length) {
    problem = 'Only ${months.length} of $said months were found. Copy the '
        'whole table.';
  } else if (total != null && ((parseMinorUnits(total) ?? sum) - sum).abs() > 100) {
    problem = 'The months do not add up to the bank\'s total. Copy the whole '
        'table.';
  } else if (months.every((m) => m.billed)) {
    problem = 'Every month of this EMI is already billed, so there is nothing '
        'left to add.';
  }
  return BankEmi(name: name, months: months, problem: problem);
}

/// GST on [interestMinor] at [bps] (1800 is 18%), to the nearest paisa.
int emiGstMinor(int interestMinor, int bps) =>
    (interestMinor * bps + 5000) ~/ 10000;

enum CardEmiStatus {
  /// Its date has not come.
  upcoming,

  /// Its date has come and it is not on the card in the app yet.
  toAdd,

  /// On the card; the card's bill is not (fully) paid.
  billed,

  /// On the card, and the statement it is in is paid.
  billPaid,
}

/// A month of an EMI in the app.
class CardEmiMonth {
  const CardEmiMonth({
    required this.number,
    required this.date,
    required this.principalMinor,
    required this.interestMinor,
    required this.gstMinor,
    required this.beforeApp,
    required this.isBilled,
  });

  factory CardEmiMonth.fromJson(Map<String, dynamic> row) => CardEmiMonth(
        number: _int(row['number']),
        date: DateTime.parse(row['due_date'].toString().substring(0, 10)),
        principalMinor: _int(row['principal_minor']),
        interestMinor: _int(row['interest_minor']),
        gstMinor: _int(row['gst_minor']),
        beforeApp: row['before_app'] == true,
        isBilled: row['before_app'] == true || row['billed_at'] != null,
      );

  final int number;
  final DateTime date;
  final int principalMinor;
  final int interestMinor;
  final int gstMinor;

  /// Billed before the EMI was added here: there are no entries for it.
  final bool beforeApp;
  final bool isBilled;

  int get totalMinor => principalMinor + interestMinor + gstMinor;

  CardEmiStatus statusOn(
      DateTime today, List<CreditCardStatement> statements) {
    if (!isBilled) {
      return date.isAfter(DateTime(today.year, today.month, today.day))
          ? CardEmiStatus.upcoming
          : CardEmiStatus.toAdd;
    }
    final paid = statements.any((s) =>
        !date.isBefore(s.periodStart) &&
        !date.isAfter(s.periodEnd) &&
        s.status == StatementStatus.paid);
    return paid ? CardEmiStatus.billPaid : CardEmiStatus.billed;
  }
}

String cardEmiStatusLabel(CardEmiStatus status) => switch (status) {
      CardEmiStatus.upcoming => 'Upcoming',
      CardEmiStatus.toAdd => 'To add',
      CardEmiStatus.billed => 'Billed on card',
      CardEmiStatus.billPaid => 'Card bill paid',
    };
