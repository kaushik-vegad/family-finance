// Reads the text of a shop bill, restaurant bill, online order invoice, movie
// ticket or jeweller's bill and picks out the total, the date and the shop.
//
// Pure Dart (no Flutter, no Supabase) so it can be unit tested. The text comes
// from the phone's text recognition or from a PDF, so it can be messy. Every
// result is only a suggestion: the person checks it before anything is saved.
//
// Money is integer minor units (paise).

import 'statement_import.dart' show parseStatementDate;

/// One line of a bill: what was bought, how many, and what it cost.
class BillItem {
  const BillItem({
    required this.description,
    required this.amountMinor,
    this.quantity,
    this.unitPriceMinor,
    this.taxMinor,
    this.hsn,
    this.category,
  });

  final String description;
  final int amountMinor;
  final num? quantity;
  final int? unitPriceMinor;
  final int? taxMinor;

  /// The tax code printed on Indian invoices. Kept because it identifies the
  /// kind of goods better than the shop's own wording.
  final String? hsn;

  /// Worked out from this line's own words, so one bill can be split between
  /// categories without typing each one in.
  final String? category;

  Map<String, dynamic> toJson() => {
        'description': description,
        'amount_minor': amountMinor,
        if (quantity != null) 'quantity': quantity,
        if (unitPriceMinor != null) 'unit_price_minor': unitPriceMinor,
        if (taxMinor != null) 'tax_minor': taxMinor,
        if (hsn != null) 'hsn': hsn,
        if (category != null) 'category': category,
      };
}

class ParsedBill {
  const ParsedBill({
    required this.text,
    this.totalMinor,
    this.candidatesMinor = const [],
    this.date,
    this.merchant,
    this.categoryHint,
    this.notes = const [],
    this.totalIsGuess = false,
    this.totalByAi = false,
    this.invoiceNumber,
    this.sellerName,
    this.gstin,
    this.taxMinor,
    this.items = const [],
  });

  /// The text the bill was read from.
  final String text;

  /// The amount to pay, or null when no amount could be found.
  final int? totalMinor;

  /// Other amounts that could be the total, best first. Starts with
  /// [totalMinor] when there is one. At most six.
  final List<int> candidatesMinor;
  final DateTime? date;

  /// A known shop or app name, or else the first line of the bill.
  final String? merchant;

  /// A category name that suits the bill. The caller must check that the
  /// category exists in the person's own list.
  final String? categoryHint;

  /// Extra facts worth keeping, such as gold purity and weight.
  final List<String> notes;

  /// True when the bill had no "total" label and the biggest amount with
  /// paise was taken instead.
  final bool totalIsGuess;

  /// True when the phone's AI picked the total out of the amounts printed on
  /// the bill, because the rules here could not be sure of it.
  final bool totalByAi;

  /// The invoice or bill number printed on it. Two bills with the same number
  /// from the same shop are the same bill.
  final String? invoiceNumber;

  /// The shop's registered name, where the bill gives one separately from the
  /// brand (an online order is usually billed by a local partner).
  final String? sellerName;

  /// The shop's GST registration number.
  final String? gstin;

  /// Total tax on the bill, when it is printed.
  final int? taxMinor;

  /// What was bought, when the bill lists it in a readable way.
  final List<BillItem> items;

  /// The same bill with the lines read another way (by the phone's AI).
  ParsedBill withItems(List<BillItem> newItems) => ParsedBill(
        text: text,
        totalMinor: totalMinor,
        candidatesMinor: candidatesMinor,
        date: date,
        merchant: merchant,
        categoryHint: categoryHint,
        notes: notes,
        totalIsGuess: totalIsGuess,
        totalByAi: totalByAi,
        invoiceNumber: invoiceNumber,
        sellerName: sellerName,
        gstin: gstin,
        taxMinor: taxMinor,
        items: newItems,
      );

  /// Text for the transaction description.
  String get suggestedDescription {
    final name = (merchant == null || merchant!.trim().isEmpty)
        ? 'Bill'
        : merchant!.trim();
    if (notes.isEmpty) return name;
    return '$name – ${notes.join(', ')}';
  }
}

/// Reads [text] (one bill) and returns what it found. [today] is only for
/// tests; dates after tomorrow are ignored, because a bill cannot be dated in
/// the future.
ParsedBill parseBillText(String text, {DateTime? today}) {
  final now = today ?? DateTime.now();
  final lines = text
      .split(RegExp(r'\r?\n'))
      .map((line) =>
          line.replaceAll(RegExp('[​-‍﻿]'), '').trim())
      .where((line) => line.isNotEmpty)
      .toList();
  final lower = lines.map((line) => line.toLowerCase()).toList();
  final whole = lower.join('\n');

  final amounts = _findTotal(lines, lower);
  final brand = _findBrand(_joinInitials(whole));

  return ParsedBill(
    text: text,
    totalMinor: amounts.total,
    candidatesMinor: amounts.candidates,
    totalIsGuess: amounts.isGuess,
    date: _findDate(lines, lower, now),
    merchant: brand?.name ?? _firstLineName(lines),
    categoryHint: brand?.category ?? _categoryFromWords(whole),
    notes: _findNotes(whole),
    invoiceNumber: _findLabelled(lines, _invoiceNumberLabel),
    sellerName: _findLabelled(lines, _sellerLabel),
    gstin: _findGstin(lines),
    taxMinor: _findTax(lines, lower, totalMinor: amounts.total),
    items: findBillItems(lines,
        totalMinor: amounts.total, totalIsGuess: amounts.isGuess),
  );
}

// ---------------------------------------------------------------------------
// Amounts
// ---------------------------------------------------------------------------

// A number such as 1,234.50 or 12,34,567 or 450. Not part of a longer number
// and not the fraction of a number with three decimals (a weight like 5.250).
final _moneyPattern = RegExp(
    r'(?<!\d\.|[\d,])(\d{1,3}(?:,\d{2,3})+|\d+)(?:\.(\d{1,2}))?(?!\.?\d)');

class _Amount {
  const _Amount(this.minor, this.hasPaise);
  final int minor;
  final bool hasPaise;
}

List<_Amount> _amountsIn(String line) {
  final result = <_Amount>[];
  for (final match in _moneyPattern.allMatches(line)) {
    // "18%" is a tax rate, not money.
    if (line.substring(match.end).trimLeft().startsWith('%')) continue;
    final whole = int.tryParse(match.group(1)!.replaceAll(',', ''));
    if (whole == null || whole > 99999999) continue;
    final paise = match.group(2);
    final fraction = int.parse((paise ?? '').padRight(2, '0'));
    result.add(_Amount(whole * 100 + fraction, paise != null));
  }
  return result;
}

// "GST included in total 2.43" and "Total excluding GST 41.42" name the total
// but are not it.
final _subtotalWords = RegExp(
    r'sub\s*-?\s*total|taxable|total\s*includ(es|ed)\b|includ(ed|ing)\s*in\s*(the\s*)?total|\btotal\b.*\b(excl|excluding|excluded|exclusive|before\s*(tax|gst))\b');
final _savingWords = RegExp(r'saving|saved|you\s+save');
final _strongTotalWords = RegExp(
    r'(card|cash|upi|wallet|net\s*banking)\s*payment|payment\s*by\s*(card|cash|upi)|amount\s*received|grand\s*total|net\s*payable|am(oun)?t\s*payable|total\s*payable|payable\s*amount|amount\s*to\s*pay|\bto\s*pay\b|\bamount\s*due\b|\bbalance\s*due\b');
// The left edge of a till roll is often cut off in print, so "TOTAL AMOUNT"
// can also come out as "OTAL AMOUNT" or "TAL AMOUNT".
final _mediumTotalWords = RegExp(
    r'invoice\s*(total|value|amount)|\bo?tal\s*(invoice\s*|bill\s*)?amount|order\s*total|total\s*am(oun)?t\b|nett?\s*am(oun)?t\b|nett?\s*total|bill\s*amount|bill\s*total|total\s*bill|am(oun)?t\s*paid|total\s*paid|paid\s*amount|total\s*value|total\s*due');
final _plainTotalWord = RegExp(r'\b(t?o)?tal\b');
final _notTheTotal = RegExp(
    r'tal\s*(items?|qty|quantity|units?|savings?|saved|discount|tax(es)?|gst|cgst|sgst|igst|cess|points?|weight|mrp)|item\s*total|items\s*total|tax\s*total');
final _tableHeading = RegExp(
    r'^(?!.*\bincl).*(\b(code|qty|quantity|price|rate|hsn|disc|[csi]?gst|cess)\b|%)');
final _totalPriceLabel =
    RegExp(r'^\W*(grand\s*|order\s*)?total\s*price\W*$');
final _notAValueLine = RegExp(r'qty|pcs|\bnos\b|item|unit');
final _idLine = RegExp(
    r'gstin|\bgst\s*no|\bcin\b|fssai|\btel\b|phone|\bmob|invoice\s*no|bill\s*no|order\s*(id|no)|\bhsn\b|barcode|\bpin\b|\bref\b');

/// An address: its PIN code and state code ("Mumbai - 400001,27-Maharashtra")
/// look just like an amount with paise.
final _addressLine = RegExp(
    r'\b[1-9]\d{5}\s?[.,]\s?\d{1,2}\s?-|\b(road|street|nagar|regd|registered|gujarat|maharashtra|rajasthan|karnataka|kerala|telangana|andhra|tamil\s*nadu|delhi|haryana|punjab|uttar\s*pradesh|madhya\s*pradesh|himachal|uttarakhand|bihar|jharkhand|chhattisgarh|odisha|west\s*bengal|assam)\b');

/// The version of the till's software: "V2.3".
final _versionNumber = RegExp(r'\bv(er(sion)?)?[\s.:]*\d+\.\d');

final _ticketWords = RegExp(
    r'passenger|\bbus\s*(ticket|fare|stand|station|depot)|\bfare\b|\bdepot\b');

/// On a ticket the toll is a part of the fare, and a distance is not money.
final _ticketDetail =
    RegExp(r'\btoll\b|\bkms?\b|distan|\bdriver\b|\bconductor\b');

/// The heading of the table of taxes a supermarket prints under the bill.
/// "GST IND" is often misread as "BST IND" or "6ST IND".
final _taxTable = RegExp(
    r'\b(\w[s8]t|tax)\s*break\s*-?\s*up|\b\wst\s*ind\b|\b(gst|tax|hsn)\s*summary|^(?!.*(item|description|product|particular|qty|quantity|hsn)).*taxable.*\b\w{1,2}st\b.*\bcess\b');

/// "Tax Detail" on a line of its own, sometimes with a stray figure from the
/// row above. It only counts when the columns of a tax table follow, because
/// some shops print their GST number under the same words at the top.
final _taxHeading = RegExp(r'^\W*(gst|tax)\s*details?[\W\d]*$');
final _taxColumns = RegExp(r'taxable|\b[csi]gst\b|\bgst\s*tax\b');
final _itemColumns =
    RegExp(r'item|description|product|particular|\bqty\b|quantity');

/// The line where the table of taxes starts, or the number of lines when there
/// is none. Its rows look like products and its first "total" is the value
/// before tax, so neither may be read as if it stood on the bill itself.
int _taxTableStart(List<String> lower) {
  for (var i = 0; i < lower.length; i++) {
    if (_taxTable.hasMatch(lower[i])) return i;
    if (!_taxHeading.hasMatch(lower[i])) continue;
    final below = lower.skip(i + 1).take(4).toList();
    if (below.any(_taxColumns.hasMatch) && !below.any(_itemColumns.hasMatch)) {
      return i;
    }
  }
  return lower.length;
}

/// "Total 810.17 21.50 21.50 0.00 853.17": value, taxes, and what they come
/// to. Only then is the last amount of such a row certain to be the total.
bool _addsUpToLast(List<_Amount> values) {
  if (values.length < 3) return false;
  final parts = values.take(values.length - 1);
  final sum = parts.fold<int>(0, (t, v) => t + v.minor);
  return (sum - values.last.minor).abs() <= 2;
}

class _Candidate {
  const _Candidate(this.score, this.line, this.minor);
  final int score;
  final int line;
  final int minor;
}

class _TotalResult {
  const _TotalResult(this.total, this.candidates, this.isGuess);
  final int? total;
  final List<int> candidates;
  final bool isGuess;
}

_TotalResult _findTotal(List<String> lines, List<String> lower) {
  final found = <_Candidate>[];
  final taxTable = _taxTableStart(lower);
  final withPaise = lines
          .where((line) => _amountsIn(line).any((amount) => amount.hasPaise))
          .length >=
      4;

  for (var i = 0; i < lines.length; i++) {
    final text = lower[i];
    if (_subtotalWords.hasMatch(text) || _savingWords.hasMatch(text)) continue;

    int score;
    if (_strongTotalWords.hasMatch(text)) {
      score = 100;
    } else if (_mediumTotalWords.hasMatch(text)) {
      score = 90;
    } else if (_plainTotalWord.hasMatch(text) && !_notTheTotal.hasMatch(text)) {
      score = 60;
    } else {
      continue;
    }

    var values = _amountsIn(lines[i]);
    if (values.isEmpty) {
      // "Code % Net Amt GST Total" is the heading of a table, not a label.
      // "Total price" alone on its line is a label all the same.
      if (_tableHeading.hasMatch(text) && !_totalPriceLabel.hasMatch(text)) {
        continue;
      }
      // The label and its amount can be on separate lines.
      for (var j = i + 1; j < lines.length && j <= i + 2; j++) {
        final next = _amountsIn(lines[j]);
        if (next.isEmpty) continue;
        final letters = lines[j].replaceAll(RegExp(r'[^A-Za-z]'), '').length;
        if (letters <= 3 && !_notAValueLine.hasMatch(lower[j])) {
          values = [next.first];
        }
        break;
      }
    }
    if (values.isEmpty || values.last.minor <= 0) continue;
    if (score == 60 && i >= taxTable) {
      if (!_addsUpToLast(values)) continue;
      score = 55;
    } else if (i >= taxTable && _addsUpToLast(values)) {
      // "GRAND TOTALS 6.73 6.73 13.45": what the taxes come to, which must
      // not beat the grand total of the bill above it.
      score = 55;
    }
    // "Total items 6" misread: on a bill printed with paise, a total without
    // them is only used when there is nothing better. "Grand total 500" and
    // the other clear labels keep their place: they are often rounded.
    if (withPaise && score <= 60 && !values.last.hasPaise) score -= 50;
    found.add(_Candidate(score, i, values.last.minor));
  }

  // "Total 45.28 2.72" beside "Total 48.00": a value and its tax, which are
  // the parts of a total and not the total.
  final totals = {for (final item in found) item.minor};
  found.removeWhere((item) {
    final values = _amountsIn(lines[item.line]);
    return values.length == 2 &&
        values.every((value) => value.minor > 0) &&
        totals.contains(values.first.minor + values.last.minor);
  });

  if (found.isNotEmpty) {
    // Highest label wins; among equal labels the last one on the bill.
    found.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0 ? byScore : b.line.compareTo(a.line);
    });
    final candidates = <int>[];
    for (final item in found) {
      if (!candidates.contains(item.minor)) candidates.add(item.minor);
    }
    _addBiggest(candidates, lines, lower);
    final chosen = found.first;
    final better = _totalAfterFees(lines, lower, chosen) ??
        _totalBeforeChange(lines, lower, chosen.minor) ??
        _totalAfterRounding(lines, lower, chosen);
    if (better != null) {
      candidates
        ..remove(better)
        ..insert(0, better);
      return _TotalResult(better, candidates.take(6).toList(), false);
    }
    return _TotalResult(
        found.first.minor, candidates.take(6).toList(), false);
  }

  final candidates = <int>[];
  _addBiggest(candidates, lines, lower);
  final fares = _totalOfFares(lines);
  if (fares != null) {
    // A little more than the fares is the fares and a booking charge. On a
    // ticket, far more is a misread; on any other bill it is the real total.
    final biggest = candidates.isEmpty ? 0 : candidates.first;
    final trusted = biggest <= fares ||
        (lower.any(_ticketWords.hasMatch) && biggest > fares * 1.5);
    if (trusted) {
      candidates
        ..remove(fares)
        ..insert(0, fares);
      return _TotalResult(fares, candidates.take(6).toList(), false);
    }
  }
  if (candidates.isEmpty) return const _TotalResult(null, [], false);
  final spent = _totalBeforeChange(lines, lower, candidates.first);
  if (spent != null) {
    candidates
      ..remove(spent)
      ..insert(0, spent);
    return _TotalResult(spent, candidates.take(6).toList(), false);
  }
  return _TotalResult(candidates.first, candidates.take(6).toList(), true);
}

final _fareLine = RegExp(
    r'(?<![\d.,])(\d{1,2})\s*[x×*]\s*(\d[\d,]*(?:\s?\.\s?\d{1,2})?)\s*=\s*(\S.*)$',
    caseSensitive: false);
final _lastAmount = RegExp(r'(\d[\d,]*(?:\s?\.\s?\d{1,2})?)\s*$');

/// "FULL : 2 x 144.0 = 288.00": what such lines come to together, counting
/// only those whose own sum is right, or null when there are none. The rupee
/// sign is often misread as a digit stuck to the amount ("7288.00"), and that
/// is allowed for.
int? _totalOfFares(List<String> lines) {
  int? read(String raw) {
    final amounts = _amountsIn(raw.replaceAll(' ', ''));
    return amounts.isEmpty ? null : amounts.first.minor;
  }

  int? total;
  for (final line in lines) {
    final match = _fareLine.firstMatch(line);
    if (match == null) continue;
    final last = _lastAmount.firstMatch(match.group(3)!);
    final rate = read(match.group(2)!);
    final printed = last == null ? null : read(last.group(1)!);
    if (rate == null || rate <= 0 || printed == null) continue;
    final product = int.parse(match.group(1)!) * rate;
    if (printed != product && printed.toString().substring(1) != '$product') {
      continue;
    }
    total = (total ?? 0) + product;
  }
  return total;
}

final _changeWords =
    RegExp(r'\bchange\b|\b(cash|amount|amt)\s*return(ed)?\b|\breturn(ed)?\s*(cash|amount|amt)\b');

/// "Cash 100.00 / Change 20.50": when [chosen] is the money handed over, what
/// was spent is that less the change. Returns it only when it is printed too,
/// and never when [chosen] and the change make up a printed amount, because
/// then [chosen] is what was spent already.
int? _totalBeforeChange(List<String> lines, List<String> lower, int chosen) {
  final printed = <int>{};
  // The cash handed over is often printed without paise: "Cash 200".
  final whole = <int>{};
  final change = <int>{};
  for (var i = 0; i < lines.length; i++) {
    final every = _amountsIn(lines[i]);
    if (!_changeWords.hasMatch(lower[i])) {
      whole.addAll([for (final amount in every) amount.minor]);
    }
    final amounts = every.where((a) => a.hasPaise).toList();
    if (amounts.isEmpty) continue;
    if (_changeWords.hasMatch(lower[i])) {
      change.add(amounts.last.minor);
    } else {
      printed.addAll([for (final amount in amounts) amount.minor]);
    }
  }
  for (final back in change) {
    if (back <= 0 || back >= chosen) continue;
    if (whole.contains(chosen + back)) return null;
    if (printed.contains(chosen - back)) return chosen - back;
  }
  return null;
}

final _smallAmount = RegExp(r'(?<!\d)\d?\.\d{2}(?!\d)');

/// "Total 87.08 / Round off 0.02 / Net 87.10": the rounded amount, when it is
/// printed below [chosen] and differs from it by exactly the rounding.
int? _totalAfterRounding(
    List<String> lines, List<String> lower, _Candidate chosen) {
  final rounding = <int>{};
  // Rounding printed above the total is in it already.
  for (var i = chosen.line + 1; i < lines.length; i++) {
    if (!lower[i].contains('round')) continue;
    final match = _smallAmount.firstMatch(lines[i]);
    final value = match == null ? null : double.tryParse('0${match.group(0)!}');
    if (value != null) rounding.add((value * 100).round());
  }
  for (final by in rounding) {
    if (by <= 0 || by > 100) continue;
    for (var i = chosen.line + 1; i < lines.length; i++) {
      if (_changeWords.hasMatch(lower[i])) continue;
      for (final amount in _amountsIn(lines[i])) {
        if ((amount.minor - chosen.minor).abs() == by) return amount.minor;
      }
    }
  }
  return null;
}

final _feeWords = RegExp(
    r'handling|delivery|platform|packing|packaging|convenience|small\s*cart|surge|service\s*(fee|charge)|\btip\b');

/// "Invoice Value 268 / Handling Fee 11.99 / 279.99": a fee printed after
/// the labelled total, then the amount actually paid with no label. Returns
/// that amount when it is exactly the total plus the fees.
int? _totalAfterFees(
    List<String> lines, List<String> lower, _Candidate chosen) {
  var fees = 0;
  for (var j = chosen.line + 1;
      j < lines.length && j <= chosen.line + 5;
      j++) {
    final amounts = _amountsIn(lines[j]);
    if (amounts.isEmpty) continue;
    if (_feeWords.hasMatch(lower[j])) {
      fees += amounts.last.minor;
      continue;
    }
    final letters = lines[j].replaceAll(RegExp(r'[^A-Za-z]'), '').length;
    if (fees > 0 &&
        letters <= 3 &&
        amounts.length == 1 &&
        amounts.first.minor == chosen.minor + fees) {
      return amounts.first.minor;
    }
  }
  return null;
}

/// Whether the numbers on a line are not money: a phone, tax or bill number,
/// an address, a version, or the toll and distance on a ticket.
bool _hasNoAmount(String lowerLine, {required bool onTicket}) =>
    _idLine.hasMatch(lowerLine) ||
    _addressLine.hasMatch(lowerLine) ||
    _versionNumber.hasMatch(lowerLine) ||
    _changeWords.hasMatch(lowerLine) ||
    (onTicket && _ticketDetail.hasMatch(lowerLine));

// Dates, times, and long numbers without commas or paise, which are codes.
final _otherNumbers = RegExp(
    r'\b\d{1,4}[-/.]\d{1,2}[-/.]\d{2,4}\b|\b\d{1,2}:\d{2}(:\d{2})?\b|(?<![\d,.])\d{5,}(?![\d,.])');

/// Every amount printed on the bill, in paise, for checking what the phone's
/// AI read.
Set<int> amountsOnBill(String text) {
  final lines = text.split('\n');
  final onTicket =
      lines.any((line) => _ticketWords.hasMatch(line.toLowerCase()));
  final found = <int>{};
  for (final line in lines) {
    final lower = line.toLowerCase();
    if (_hasNoAmount(lower, onTicket: onTicket)) continue;
    if (lower.contains('cashier')) continue;
    for (final value in _amountsIn(line.replaceAll(_otherNumbers, ' '))) {
      if (value.minor > 0) found.add(value.minor);
    }
  }
  return found;
}

/// The last amount on [line] that is printed with paise, or null.
int? lastAmountWithPaise(String line) {
  final amounts = _amountsIn(line).where((a) => a.hasPaise).toList();
  return amounts.isEmpty ? null : amounts.last.minor;
}

/// The date in [text], read the way a bill's date is.
DateTime? billDate(String text, {DateTime? today}) {
  final lines = text.split('\n');
  return _findDate(lines, [for (final line in lines) line.toLowerCase()],
      today ?? DateTime.now());
}

/// Whether [text] names a shop this reader knows.
bool isKnownShop(String text) =>
    _findBrand(_joinInitials(text.toLowerCase())) != null;

/// Adds the biggest amounts that have paise (such as 250.50), from lines that
/// are not phone numbers, tax numbers, bill numbers or addresses, largest
/// first.
void _addBiggest(List<int> candidates, List<String> lines, List<String> lower) {
  final all = <int>{};
  final onTicket = lower.any(_ticketWords.hasMatch);
  for (var i = 0; i < lines.length; i++) {
    if (_hasNoAmount(lower[i], onTicket: onTicket)) continue;
    for (final value in _amountsIn(lines[i])) {
      if (value.hasPaise && value.minor > 0) all.add(value.minor);
    }
  }
  final sorted = all.toList()..sort((a, b) => b.compareTo(a));
  for (final minor in sorted.take(5)) {
    if (!candidates.contains(minor)) candidates.add(minor);
  }
}

// ---------------------------------------------------------------------------
// Dates
// ---------------------------------------------------------------------------

final _datePatterns = <RegExp>[
  RegExp(r'\b\d{4}[-/.]\d{1,2}[-/.]\d{1,2}\b'),
  RegExp(r'\b\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4}\b'),
  RegExp(
      r'\b\d{1,2}(?:st|nd|rd|th)?[\s\-/.,]*(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*[\s\-/.,]*\d{2,4}\b',
      caseSensitive: false),
  RegExp(
      r'\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*[\s\-/.]*\d{1,2}(?:st|nd|rd|th)?[\s,\-/.]+\d{2,4}\b',
      caseSensitive: false),
];

final _dateGoodWords = RegExp(
    r'date|dated|invoice|bill|order|booked|booking|transaction|txn|paid|purchase|issued');
final _dateStrongWords = RegExp(
    r'invoice\s*date|bill\s*date|order\s*date|booking\s*date|transaction\s*date|date\s*of\s*(issue|purchase|invoice)|ordered\s*on|booked\s*on|placed\s*on|paid\s*on');
final _dateBadWords = RegExp(
    r'\bdue\b|expir|valid|mfg|manufactur|\bexp\b|best\s*before|use\s*by|\bshow|check[\s-]?(in|out)|departure|journey|arriv');

class _DateCandidate {
  const _DateCandidate(this.date, this.score, this.line);
  final DateTime date;
  final int score;
  final int line;
}

int _dateWordScore(String lowerLine) {
  var score = 0;
  if (_dateGoodWords.hasMatch(lowerLine)) score += 2;
  if (_dateStrongWords.hasMatch(lowerLine)) score += 2;
  if (_dateBadWords.hasMatch(lowerLine)) score -= 5;
  return score;
}

DateTime? _readDate(String raw) {
  final cleaned = raw.replaceAllMapped(
      RegExp(r'(\d)(st|nd|rd|th)\b', caseSensitive: false),
      (match) => match.group(1)!);
  return parseStatementDate(cleaned) ??
      parseStatementDate(cleaned, dayFirst: false);
}

DateTime? _findDate(List<String> lines, List<String> lower, DateTime now) {
  final latest =
      DateTime(now.year, now.month, now.day).add(const Duration(days: 1));
  _DateCandidate? best;

  for (var i = 0; i < lines.length; i++) {
    for (final pattern in _datePatterns) {
      for (final match in pattern.allMatches(lines[i])) {
        final date = _readDate(match.group(0)!);
        if (date == null || date.year < 2000 || date.isAfter(latest)) continue;

        var score = _dateWordScore(lower[i]);
        // A date alone on its line takes its meaning from the line above.
        final rest = lines[i].replaceFirst(match.group(0)!, '');
        final letters = rest.replaceAll(RegExp(r'[^A-Za-z]'), '').length;
        if (i > 0 && letters < 3) score += _dateWordScore(lower[i - 1]);

        if (best == null ||
            score > best.score ||
            (score == best.score && i < best.line)) {
          best = _DateCandidate(date, score, i);
        }
      }
    }
  }
  if (best == null || best.score < 0) return null;
  return best.date;
}

// ---------------------------------------------------------------------------
// Shop and category
// ---------------------------------------------------------------------------

class _Brand {
  const _Brand(this.keyword, this.name, this.category, [this.priority = 1]);
  final String keyword;
  final String name;
  final String category;

  /// A more specific name wins over a general one ("instamart" over "swiggy").
  final int priority;
}

const _brands = <_Brand>[
  _Brand('instamart', 'Swiggy Instamart', 'Groceries', 2),
  // Swiggy's grocery orders are billed by Swiggy Retail; food orders by
  // the restaurant.
  _Brand('swiggy retail', 'Swiggy Instamart', 'Groceries', 2),
  _Brand('swiggy', 'Swiggy', 'Food Delivery'),
  _Brand('zomato', 'Zomato', 'Food Delivery'),
  _Brand('blinkit', 'Blinkit', 'Groceries'),
  _Brand('zepto', 'Zepto', 'Groceries'),
  _Brand('bigbasket', 'BigBasket', 'Groceries'),
  _Brand('jiomart', 'JioMart', 'Groceries'),
  _Brand('avenue supermarts', 'DMart', 'Groceries'),
  _Brand('dmart', 'DMart', 'Groceries'),
  _Brand('d mart', 'DMart', 'Groceries'),
  _Brand('d-mart', 'DMart', 'Groceries'),
  _Brand('reliance fresh', 'Reliance Fresh', 'Groceries'),
  _Brand('smart bazaar', 'Smart Bazaar', 'Groceries'),
  _Brand('reliance smart', 'Reliance Smart', 'Groceries'),
  _Brand('amazon', 'Amazon', 'Shopping'),
  _Brand('flipkart', 'Flipkart', 'Shopping'),
  _Brand('myntra', 'Myntra', 'Clothing'),
  _Brand('ajio', 'Ajio', 'Clothing'),
  _Brand('zudio', 'Zudio', 'Clothing'),
  _Brand('gsrtc', 'GSRTC', 'Public Transport'),
  _Brand('msrtc', 'MSRTC', 'Public Transport'),
  _Brand('ksrtc', 'KSRTC', 'Public Transport'),
  _Brand('meesho', 'Meesho', 'Shopping'),
  _Brand('nykaa', 'Nykaa', 'Shopping'),
  _Brand('bookmyshow', 'BookMyShow', 'Entertainment'),
  _Brand('pvr', 'PVR', 'Entertainment'),
  _Brand('inox', 'INOX', 'Entertainment'),
  _Brand('cinepolis', 'Cinepolis', 'Entertainment'),
  _Brand('uber', 'Uber', 'Cab & Auto'),
  _Brand('rapido', 'Rapido', 'Cab & Auto'),
  _Brand('irctc', 'IRCTC', 'Travel & Holidays'),
  _Brand('redbus', 'redBus', 'Travel & Holidays'),
  _Brand('makemytrip', 'MakeMyTrip', 'Travel & Holidays'),
  _Brand('apollo pharmacy', 'Apollo Pharmacy', 'Medicines'),
  _Brand('medplus', 'MedPlus', 'Medicines'),
  _Brand('pharmeasy', 'PharmEasy', 'Medicines'),
  _Brand('netmeds', 'Netmeds', 'Medicines'),
  _Brand('1mg', 'Tata 1mg', 'Medicines'),
  _Brand('tanishq', 'Tanishq', 'Shopping'),
  _Brand('kalyan jewellers', 'Kalyan Jewellers', 'Shopping'),
  _Brand('malabar gold', 'Malabar Gold', 'Shopping'),
  _Brand('joyalukkas', 'Joyalukkas', 'Shopping'),
  _Brand('senco', 'Senco Gold', 'Shopping'),
  _Brand('caratlane', 'CaratLane', 'Shopping'),
  _Brand('hpcl', 'HPCL', 'Fuel'),
  _Brand('bpcl', 'BPCL', 'Fuel'),
  _Brand('indian oil', 'Indian Oil', 'Fuel'),
  _Brand('iocl', 'Indian Oil', 'Fuel'),
];

/// Position of [keyword] in [text], or -1. Short words must stand alone, so
/// "pvr" is not found inside another word.
int _indexOfKeyword(String text, String keyword) {
  if (keyword.length > 4 || keyword.contains(' ') || keyword.contains('-')) {
    return text.indexOf(keyword);
  }
  final match = RegExp('(^|[^a-z0-9])${RegExp.escape(keyword)}([^a-z0-9]|\$)')
      .firstMatch(text);
  if (match == null) return -1;
  return match.start + (match.group(1)!.length);
}

/// "g. s. r. t. c." as "gsrtc.", so that a name printed as initials is found.
String _joinInitials(String lowerText) => lowerText.replaceAll(
    RegExp(r'(?<=\b[a-z])\. ?(?=[a-z]\b)'), '');

_Brand? _findBrand(String lowerText) {
  _Brand? best;
  var bestIndex = 0;
  for (final brand in _brands) {
    final index = _indexOfKeyword(lowerText, brand.keyword);
    if (index < 0) continue;
    if (best == null ||
        brand.priority > best.priority ||
        (brand.priority == best.priority && index < bestIndex)) {
      best = brand;
      bestIndex = index;
    }
  }
  return best;
}

final _skipForName = RegExp(
    r'invoice|\btax\b|gstin|\bgst\b|\bcin\b|receipt|\bbill\b|order|\btel\b|phone|\bph[:.]|\bmob|www\.|http|@|fssai|\bdate\b|customer|cashier|\btable\b|token|^\d');

String? _firstLineName(List<String> lines) {
  final limit = lines.length < 8 ? lines.length : 8;
  for (var i = 0; i < limit; i++) {
    final line = lines[i];
    if (_skipForName.hasMatch(line.toLowerCase())) continue;
    final letters = line.replaceAll(RegExp(r'[^A-Za-z]'), '').length;
    final digits = line.replaceAll(RegExp(r'[^0-9]'), '').length;
    if (letters < 3 || digits * 10 > line.length * 4) continue;
    return _tidyName(line);
  }
  return null;
}

String _tidyName(String raw) {
  var name = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (name.length > 60) name = name.substring(0, 60).trim();
  if (name == name.toUpperCase()) {
    name = name
        .split(' ')
        .map((word) => word.isEmpty
            ? word
            : word[0] + word.substring(1).toLowerCase())
        .join(' ');
  }
  return name;
}

final _busWords =
    RegExp(r'passenger\s*ticket|\bbus\s*(ticket|fare|depot)|metro\s*rail');
final _restaurantWords = RegExp(
    r'\b(restaurant|cafe|biryani|dhaba|pizza|burger|bakery|eatery|dine[\s-]?in|kot|food\s*court)\b|table\s*(no|#)');
final _pharmacyWords = RegExp(r'\b(pharmacy|chemist|medical\s*store|drug)\b');
final _fuelWords = RegExp(r'\b(petrol|diesel|fuel)\b');
final _jewelleryWords = RegExp(r'jewel|hallmark|\bgold\b');
final _cinemaWords = RegExp(r'cinema|multiplex|\bmovie\b|\bfilm\b|\bseats?\b');
final _groceryWords = RegExp(
    r'supermarket|\bmart\b|grocer|provision|kirana|vegetable|masala|spices');

String? _categoryFromWords(String lowerText) {
  if (_busWords.hasMatch(lowerText)) return 'Public Transport';
  if (_restaurantWords.hasMatch(lowerText)) return 'Food & Dining';
  if (_pharmacyWords.hasMatch(lowerText)) return 'Medicines';
  if (_fuelWords.hasMatch(lowerText)) return 'Fuel';
  if (_jewelleryWords.hasMatch(lowerText)) return 'Shopping';
  if (_cinemaWords.hasMatch(lowerText)) return 'Entertainment';
  if (_groceryWords.hasMatch(lowerText)) return 'Groceries';
  return null;
}

// ---------------------------------------------------------------------------
// Notes (gold purity and weight)
// ---------------------------------------------------------------------------

final _purity = RegExp(r'\b(24|22|18|14)\s*k(?:t|arat)?\b|\b916\b',
    caseSensitive: false);
final _weight = RegExp(
    r'(gross|net|nett|gold|silver|stone|diamond)\s*(?:wt|weight)?\.?[^0-9\n]{0,12}(\d+(?:\.\d{1,3})?)\s*(?:g|gm|gms|gram|grams)\b',
    caseSensitive: false);

List<String> _findNotes(String lowerText) {
  if (!RegExp(r'gold|jewel|silver|hallmark').hasMatch(lowerText)) {
    return const [];
  }
  final notes = <String>[];
  final purity = _purity.firstMatch(lowerText);
  if (purity != null) {
    final text = purity.group(0)!.replaceAll(RegExp(r'\s+'), '');
    notes.add(text == '916' ? '916 (22K)' : text.toUpperCase());
  }
  for (final match in _weight.allMatches(lowerText)) {
    final label = match.group(1)!;
    final note =
        '${label[0].toUpperCase()}${label.substring(1)} wt ${match.group(2)} g';
    if (!notes.contains(note)) notes.add(note);
    if (notes.length >= 3) break;
  }
  return notes;
}


// ---------------------------------------------------------------------------
// Invoice details: who issued it, its number, the tax, and what was bought
// ---------------------------------------------------------------------------

final _invoiceNumberLabel =
    RegExp(r'(?:invoice|bill|receipt)\s*(?:no|number|#)\s*[:.#-]?\s*([A-Za-z0-9/-]{4,})', caseSensitive: false);
final _sellerLabel = RegExp(
    r'(?:seller|sold\s*by|merchant|vendor|billed\s*by)\s*(?:name)?\s*[:-]\s*(.{3,80})',
    caseSensitive: false);
final _gstinPattern =
    RegExp(r'\b(\d{2}[A-Z]{5}\d{4}[A-Z][A-Z0-9][A-Z0-9][A-Z0-9])\b');

String? _findLabelled(List<String> lines, RegExp pattern) {
  for (final line in lines) {
    final match = pattern.firstMatch(line);
    if (match != null) {
      final value = match.group(1)?.trim();
      if (value != null && value.isNotEmpty) return value;
    }
  }
  return null;
}

String? _findGstin(List<String> lines) {
  for (final line in lines) {
    final match = _gstinPattern.firstMatch(line.toUpperCase());
    if (match != null) return match.group(1);
  }
  return null;
}

final _taxTotalLabel = RegExp(
    r'total\s*(?:gst|tax)|(?:gst|tax)\s*(?:total|amount|amt)');

/// The tax printed on the bill, when it can be read with confidence.
///
/// Taken from a labelled total, else the totals row of a GST breakup table
/// ("T: 623.36  21.07  21.07 ... 665.50"), else the CGST and SGST lines added
/// together. Rates ("2.50%") and rule numbers are not tax, so only money
/// printed with paise counts, and anything near the size of the bill itself
/// is rejected as a misread.
int? _findTax(List<String> lines, List<String> lower, {int? totalMinor}) {
  bool plausible(int? tax) {
    if (tax == null || tax <= 0) return false;
    if (totalMinor != null && totalMinor > 0 && tax > totalMinor * 0.3) {
      return false;
    }
    return true;
  }

  List<_Amount> withPaise(String line) =>
      _amountsIn(line).where((a) => a.hasPaise).toList();

  for (var i = 0; i < lines.length; i++) {
    if (!_taxTotalLabel.hasMatch(lower[i])) continue;
    final amounts = withPaise(lines[i]);
    if (amounts.isNotEmpty && plausible(amounts.last.minor)) {
      return amounts.last.minor;
    }
  }

  // The totals row of a GST breakup: taxable, CGST, SGST, then the total.
  for (var i = 0; i < lines.length; i++) {
    if (!RegExp(r'^\s*t\s*[:.]').hasMatch(lower[i])) continue;
    final amounts = withPaise(lines[i]);
    if (amounts.length < 4) continue;
    final tax = amounts[1].minor + amounts[2].minor;
    if (plausible(tax)) return tax;
  }

  var cgst = 0;
  var sgst = 0;
  for (var i = 0; i < lines.length; i++) {
    final amounts = withPaise(lines[i]);
    if (amounts.isEmpty) continue;
    if (RegExp(r'\bcgst\b').hasMatch(lower[i]) && cgst == 0) {
      cgst = amounts.last.minor;
    }
    if (RegExp(r'\bs/?ut\s*gst\b|\bsgst\b').hasMatch(lower[i]) && sgst == 0) {
      sgst = amounts.last.minor;
    }
  }
  final sum = cgst + sgst;
  return plausible(sum) ? sum : null;
}

// A numbered row of an invoice table: "3   48.00  07061000  1  48.00 ... 47.00"
final _numberedRow = RegExp(r'^\s*(\d{1,3})[.)]?\s+(.*\d.*)$');
final _hsnPattern = RegExp(r'\b(\d{6,8})\b');
final _skipItemWords = RegExp(
    r'total|cashier|walk-?in|(c?redit|debit)\s*card|\*{3}|\b[csi]?gst\b|\btable\s*no|\bstate\s*(name|code)|invoice|gstin|fssai|hsn|qty|amount|subtotal|discount|delivery|handling|round|payable|tax\s*invoice|place\s*of|date|order\s*no|bill\s*to|ship\s*to|page|signature|terms|declaration|thank'
    // "GRAND / TOTALS" printed over two lines leaves "GRAND 6.73 6.73 13.45".
    r'|^\W*grand[\W\d]*$|(?<!\b(pre|post)[- ]?)\bpaid\b|\brefund'
    // Loyalty points. A ball point pen is still a pen.
    r'|\b(balance|opening|closing|available|reward|loyalty|bonus)\s*points?\b'
    r'|\bpoints?\s*(earned|re+de+med|balance|available|summary)\b',
    caseSensitive: false);

/// What was bought, read from a bill.
///
/// Four layouts are handled, in order: a row of figures with the name on the
/// line below it (Zudio and other clothes shops), a line that starts with its tax code
/// (how a supermarket till prints it), a numbered invoice table where the
/// product name wraps around its row, and plain "name .... amount" lines.
///
/// Nothing here is trusted blindly. A bill is full of numbers that are not
/// money — postcodes, phone numbers, tax codes, rule numbers — so a line only
/// counts when the amount is printed with paise, and the lines are thrown
/// away altogether when they come to more than the bill itself.
///
/// When [totalMinor] is only a guess, the lines must nearly come to it. If they
/// do not, one of the two is wrong, and neither can say which.
List<BillItem> findBillItems(List<String> lines,
    {int? totalMinor, bool totalIsGuess = false}) {
  final whole = lines;
  // Nothing in the table of taxes was bought.
  final end = _taxTableStart([for (final line in lines) line.toLowerCase()]);
  if (end < lines.length) lines = lines.sublist(0, end);

  // In a photo some rows can be missed. The ones that were read must not stand
  // for the whole bill, and no other reader understands this layout.
  final nameBelow = _nameBelowItems(lines);
  if (nameBelow.length >= 2 &&
      totalMinor != null &&
      nameBelow.fold<int>(0, (t, item) => t + item.amountMinor) <
          totalMinor * 0.8) {
    return const [];
  }

  for (final read in [
    nameBelow,
    _hsnPrefixedItems(lines),
    _invoiceBlockItems(lines),
    _numberedItems(lines),
    _plainItems(lines, totalMinor: totalIsGuess ? null : totalMinor),
  ]) {
    final checked = _sensible(read, totalMinor);
    if (totalIsGuess && totalMinor != null) {
      final sum = checked.fold<int>(0, (t, item) => t + item.amountMinor);
      if (sum < totalMinor * 0.8) continue;
    }
    // A bill of one item is fine when that item matches the bill; without a
    // total to check against, one line proves nothing.
    if (checked.length >= (totalMinor == null ? 2 : 1)) {
      return totalIsGuess ? checked : _onlyLineRight(checked, whole, totalMinor);
    }
  }
  return const [];
}

/// Whether [items] can be the lines of a bill for [totalMinor]: none costs
/// more than the bill, and together they come to about the bill (delivery,
/// handling and rounding can add a little; they can never be most of it).
bool billItemsFit(List<BillItem> items, int? totalMinor) {
  if (items.isEmpty) return false;
  if (totalMinor == null || totalMinor <= 0) return items.length >= 2;
  if (items.any((i) => i.amountMinor <= 0 || i.amountMinor > totalMinor)) {
    return false;
  }
  final sum = items.fold<int>(0, (t, i) => t + i.amountMinor);
  return sum <= totalMinor * 1.2 && sum >= totalMinor * 0.4;
}

/// Throws out lines that cannot be right. Without this a misread address or
/// rule number turns into a lakh-rupee purchase.
List<BillItem> _sensible(List<BillItem> items, int? totalMinor) {
  if (items.isEmpty) return items;
  if (totalMinor == null || totalMinor <= 0) return items;

  // No single line can cost more than the whole bill.
  final kept = items.where((item) => item.amountMinor <= totalMinor).toList();
  if (kept.isEmpty) return const [];

  // Together they should come to about the bill, or less: a bill often also
  // carries delivery or handling that no line accounts for. Much more than
  // the bill means the wrong numbers were read.
  final sum = kept.fold<int>(0, (total, item) => total + item.amountMinor);
  if (sum > totalMinor * 1.2) return const [];
  // Far less than the bill means sizes or counts were read as prices
  // ("Butter 1 pack" as ₹1). Better no lines than wrong ones.
  if (sum < totalMinor * 0.4) return const [];
  return kept;
}

// The category for one line of a bill. The shop-level words say what kind of
// shop it is; these say what the thing itself is, which is what a line needs.
final _itemGrocery = RegExp(
    r'\b(milk|bread|butter|cheese|paneer|curd|dahi|egg|rice|atta|flour|dal|pulse|sugar|salt|masala|spice|tea|coffee|biscuit|snack|chips|namkeen|noodle|maggi|pasta|oil|ghee|vegetable|sabzi|fruit|potato|tomato|onion|carrot|peas|matar|gajar|banana|apple|lemon|chilli|chilly|chili|ginger|garlic|juice|water)\b',
    caseSensitive: false);
final _itemMedicine = RegExp(
    r'\b(tablet|tablets|capsule|syrup|medicine|paracetamol|dolo|crocin|ointment|antiseptic|bandage|sanitiz|mask)\b',
    caseSensitive: false);
final _itemHousehold = RegExp(
    r'\b(dabba|container|bottle|tiffin|lunch\s*box|soap|shampoo|detergent|surf|cleaner|brush|broom|tissue|napkin|plastic|steel|bucket|mug|plate)\b',
    caseSensitive: false);

/// What one line of a bill is, read from its own words. Null when its words
/// say nothing useful, which leaves the line under the whole bill's category.
String? billItemCategory(String description) => _itemCategory(description);

String? _itemCategory(String description) {
  final lower = description.toLowerCase();
  if (_itemMedicine.hasMatch(lower)) return 'Medicines';
  if (_fuelWords.hasMatch(lower)) return 'Fuel';
  if (_itemGrocery.hasMatch(lower)) return 'Groceries';
  if (_itemHousehold.hasMatch(lower)) return 'Shopping';
  return _categoryFromWords(lower);
}

final _codeRow = RegExp(r'^\W*\d{5,14}\s+(\S.*)$');

/// Two lines to an item: the shop's own code and the figures, then the name
/// with its tax code and its value before tax.
///
///     83840004   149.00   1 PC   0.00   149.00
///     JR BOYS TOPS CORE / 61091000 / 141.90
///
/// What was paid is the last figure of the first line, not the 141.90. A
/// supermarket prints the tax code first instead of a code of its own:
///
///     07101000   150.00   1   150.00
///     BEST FARM FROZEN GREEN PEAS 1 kg
List<BillItem> _nameBelowItems(List<String> lines) {
  final items = <BillItem>[];
  for (var i = 0; i + 1 < lines.length; i++) {
    final row = _codeRow.firstMatch(lines[i]);
    if (row == null) continue;
    // Among figures "49,00" can only be 49.00.
    final figures = row.group(1)!.replaceAllMapped(
        RegExp(r'(?<![\d,.])(\d{1,3}),(\d{2})(?![\d,.])'),
        (m) => '${m[1]}.${m[2]}');
    // Only a unit such as "PC" may stand among the figures.
    if (figures.replaceAll(RegExp(r'[^A-Za-z]'), '').length > 4) continue;
    final amounts = _amountsIn(figures).where((a) => a.hasPaise).toList();
    if (amounts.length < 2 || amounts.last.minor <= 0) continue;

    final below = lines[i + 1];
    if (_codeRow.hasMatch(below)) continue;
    final name = below
        .split('/')
        .first
        // What is left of a word cut off at the edge: "i JR BOYS TOPS".
        .replaceFirst(RegExp(r'^[^A-Za-z0-9]*([a-z]\s+)?'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (name.replaceAll(RegExp(r'[^A-Za-z]'), '').length < 3 ||
        _skipItemWords.hasMatch(name) ||
        _notAProduct.hasMatch(name)) {
      continue;
    }
    items.add(BillItem(
      description: name,
      amountMinor: amounts.last.minor,
      hsn: _hsnPattern.firstMatch(below)?.group(1) ??
          RegExp(r'^\W*(\d{8})\s').firstMatch(lines[i])?.group(1),
      category: _itemCategory(name),
    ));
  }
  return items;
}

/// "732393 SL SP PURI DABBA 7   2   99.00   198.00" — the tax code first,
/// then the name, then quantity, rate and what it came to.
List<BillItem> _hsnPrefixedItems(List<String> lines) {
  final items = <BillItem>[];
  for (final line in lines) {
    final match = RegExp(r'^\s*(\d{6,8})\s+(.+)$').firstMatch(line);
    if (match == null) continue;
    final rest = match.group(2)!;
    final amounts = _amountsIn(rest).where((a) => a.hasPaise).toList();
    if (amounts.isEmpty) continue;
    final description = _wordsOnly(rest);
    if (description.length < 3 || _notAProduct.hasMatch(description)) continue;
    items.add(BillItem(
      description: description,
      amountMinor: amounts.last.minor,
      hsn: match.group(1),
      category: _itemCategory(description),
    ));
  }
  return items;
}

List<BillItem> _numberedItems(List<String> lines) {
  // An invoice table wraps a product name over several lines around its row,
  // so a row's name is built from the few lines just above it plus any words
  // on the row itself. Anything before the table header is the shop's own
  // address and must not be taken for a product.
  var start = 0;
  for (var i = 0; i < lines.length; i++) {
    final lower = lines[i].toLowerCase();
    if (lower.contains('hsn') &&
        (lower.contains('qty') ||
            lower.contains('quantity') ||
            lower.contains('description'))) {
      start = i + 1;
    }
  }

  final items = <BillItem>[];
  final above = <String>[];
  var expected = 1;

  for (var i = start; i < lines.length; i++) {
    final line = lines[i];
    final match = _numberedRow.firstMatch(line);
    final serial = match == null ? null : int.tryParse(match.group(1)!);
    // Only money printed with paise counts: a postcode or a rule number is
    // not what a line cost.
    final rowAmounts = match == null
        ? const <_Amount>[]
        : _amountsIn(match.group(2)!).where((a) => a.hasPaise).toList();

    if (match == null ||
        serial != expected ||
        rowAmounts.isEmpty ||
        _taxGroupLine.hasMatch(line)) {
      final words = _wordsOnly(line);
      if (words.length >= 2 &&
          !words.startsWith('/') &&
          !_tableHeaderWords.hasMatch(words) &&
          !_codeLine.hasMatch(line.trim())) {
        above.add(words);
        if (above.length > 4) above.removeAt(0);
      }
      continue;
    }

    // A fragment that starts in lower case, or closes a bracket, is the tail
    // of the item above, not the start of this one.
    while (above.isNotEmpty &&
        (above.first.startsWith(RegExp('[a-z]')) || above.first.endsWith(')'))) {
      above.removeAt(0);
    }

    final rest = match.group(2)!;
    final inline = _wordsOnly(rest);
    final description = [
      ...above,
      if (inline.length >= 2) inline,
    ].join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    above.clear();
    if (description.isEmpty) continue;

    // An address or a clause of the terms is not a thing that was bought.
    if (_notAProduct.hasMatch(description)) continue;

    items.add(BillItem(
      description: description,
      // The last amount on an invoice row is what that line cost.
      amountMinor: rowAmounts.last.minor,
      hsn: _hsnPattern.firstMatch(rest)?.group(1),
      category: _itemCategory(description),
    ));
    expected++;
  }
  return items;
}

/// Product codes and the like: "FSN: DPRF7THK72GGDXRU", "ASIN B0C1234XYZ", or
/// a line that is only such a code. Never part of a product's name.
final _codeLine = RegExp(
    r'^(fsn|asin|sku|imei|serial|batch|ean|upc)\b|^[A-Z0-9]*\d[A-Z0-9]*[A-Z][A-Z0-9]{6,}$|^[A-Z0-9]*[A-Z][A-Z0-9]*\d[A-Z0-9]{6,}$',
    caseSensitive: false);

final _numberToken = RegExp(r'(?<![A-Za-z\d])-?\d[\d,]*(?:\.\d+)?%?(?![A-Za-z\d])');
final _serialOnly = RegExp(r'^(\d{1,3})[.)]?$');
final _serialWithName = RegExp(r'^(\d{1,3})[.)]?\s+([A-Za-z].*)$');

/// A line of invoice figures: at least three numbers and hardly any words
/// ("60.00 04051000 1 57.14 18.76% 46.42 …", "1 NOS 21069099 33.33 …").
bool _isFiguresLine(String line) =>
    _numberToken.allMatches(line).length >= 3 &&
    line.replaceAll(RegExp(r'[^A-Za-z]'), '').length <= 5;

/// The tail of a row's figures that wrapped: "0.00%", "+ 0.00", "0.00 48.74".
bool _isFiguresTail(String line) {
  final count = _numberToken.allMatches(line).length;
  return count >= 1 &&
      count <= 2 &&
      line.replaceAll(RegExp(r'[^A-Za-z]'), '').isEmpty;
}

/// The last money figure among [lines] (not a rate), in paise.
int? _lastFigure(Iterable<String> lines) {
  int? last;
  for (final line in lines) {
    for (final m in _numberToken.allMatches(line)) {
      final token = m.group(0)!;
      if (token.endsWith('%') || token.startsWith('-')) continue;
      final value = double.tryParse(token.replaceAll(',', ''));
      if (value == null) continue;
      last = (value * 100).round();
    }
  }
  return last;
}

/// Invoices whose rows are numbered 1, 2, 3 where the number stands on its
/// own line (Zepto: "1", then the name over several lines, then the figures)
/// or starts the row before the name (Swiggy: "2. Amul Buttermilk 2 NOS …
/// 30"). The last figure of a row is what that line cost, printed with or
/// without paise. Any row this does not understand gives up the whole read,
/// so another reader can try.
List<BillItem> _invoiceBlockItems(List<String> lines) {
  final items = <BillItem>[];
  var expected = 1;
  var i = 0;
  while (i < lines.length) {
    final line = lines[i].trim();
    final alone = _serialOnly.firstMatch(line);
    final named = _serialWithName.firstMatch(line);
    final serial = int.tryParse((alone ?? named)?.group(1) ?? '');
    // "1) CGST @ 2.50%" groups lines by tax rate; nothing was bought on it.
    if (serial != expected || _taxGroupLine.hasMatch(line)) {
      i++;
      continue;
    }

    final name = <String>[];
    final figures = <String>[];
    var j = i + 1;
    if (named != null) {
      // Name first, then the figures on the same line.
      final rest = named.group(2)!;
      final cut = RegExp(r'\s(?=-?\d[\d,]*(?:\.\d+)?%?(?:\s|$))').firstMatch(rest);
      if (cut == null) {
        name.add(rest);
      } else {
        name.add(rest.substring(0, cut.start));
        final tail = rest.substring(cut.start);
        if (_isFiguresLine(tail)) figures.add(tail);
      }
    }
    // A name that wraps onto the next lines, until the figures.
    while (figures.isEmpty && j < lines.length && j <= i + 8) {
      final next = lines[j].trim();
      if (_isFiguresLine(next)) {
        figures.add(next);
        j++;
        break;
      }
      if (_serialOnly.hasMatch(next) || _serialWithName.hasMatch(next)) break;
      if (!_codeLine.hasMatch(next)) name.add(next);
      j++;
    }
    if (figures.isEmpty) return const [];
    while (j < lines.length && _isFiguresTail(lines[j].trim())) {
      if (_serialOnly.firstMatch(lines[j].trim())?.group(1) ==
          '${expected + 1}') {
        break;
      }
      figures.add(lines[j].trim());
      j++;
    }

    final description =
        name.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    final amount = _lastFigure(figures);
    if (description.length < 3 ||
        amount == null ||
        _notAProduct.hasMatch(description)) {
      return const [];
    }
    items.add(BillItem(
      description: description,
      amountMinor: amount,
      hsn: _hsnPattern.firstMatch(figures.first)?.group(1),
      category: _itemCategory(description),
    ));
    expected++;
    i = j;
  }
  return items;
}

/// The words of a line, with the numbers, percentages and rules stripped out.
String _wordsOnly(String line) => line
    .replaceAll(RegExp(r'[\d.,%+|₹]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// "1) CGST @ 2.50%, SGST @ 2.50%" groups the lines below it by tax rate; it
/// looks like a numbered row, but nothing was bought on it.
final _taxGroupLine =
    RegExp(r'c?gst\s*@|@\s*\d+(\.\d+)?\s*%', caseSensitive: false);

/// Addresses, rules and other prose a reader can mistake for a product.
final _notAProduct = RegExp(
    r'\b(road|street|floor|nagar|india|rule|terms|signature|declaration|customer\s*care|phone|email|registered|office)\b',
    caseSensitive: false);

final _tableHeaderWords = RegExp(
    r'^(no|sr|description|mrp|rsp|rate|amt|amount|gst|cgst|sgst|cess|total|qty|hsn|disc|discounts?|coupons?|gross|value|gstin|pan|cin|fssai|sold|tax|taxable|unit|item|product|s/ut|seller|shop|invoice|order|bill|ship|place|date|page)\b',
    caseSensitive: false);

// "Milk 1L            62.00", "Bananas x6   38.50": a name, then what it cost.
// Sizes and pack counts sit inside the name, so digits are allowed there and
// any number left dangling at the end of it is trimmed off afterwards.
final _trailingAmount = RegExp(
    r'^(.*[A-Za-z]{3}.*?)\s+(?:x\s*(\d+)\s+)?([\d,]+(?:\.\d{1,2})?)\s*$');
final _danglingNumber = RegExp(r'[\s,]*[\d.,]+$');

// "Chilly Powder   1   283   283": the name, how many, the price of one, and
// what the line came to. Loose goods have a weight for a count: "0.500".
final _countRateAmount = RegExp(
    r'^(.*[A-Za-z]{3}.*?)\s+(\d{1,2}|\d{1,2}\.\d{3})\s+([\d,]+(?:\.\d{1,2})?)\s+([\d,]+(?:\.\d{1,2})?)$');

List<BillItem> _plainItems(List<String> lines, {int? totalMinor}) {
  final items = <BillItem>[];
  // The same line at its count times its price, where the amount printed
  // beside them was read as something else.
  final byCount = <int, BillItem>{};
  for (final line in lines) {
    if (_skipItemWords.hasMatch(line)) continue;
    final match = _trailingAmount.firstMatch(line.trim());
    if (match == null) continue;
    final description =
        _plainName(match.group(1)!.replaceAll(_danglingNumber, ''));
    if (description.length < 3) continue;
    final amounts = _amountsIn(match.group(3)!);
    if (amounts.isEmpty || amounts.first.minor <= 0) continue;
    // "CASHIER: 172564": a long number without commas or paise is a code.
    if (RegExp(r'^\d{5,}$').hasMatch(match.group(3)!)) continue;
    // "FULL : 2 x 144.0 =": a fare, which is the whole ticket.
    if (description.contains('=')) continue;
    if (_notAProduct.hasMatch(description)) continue;

    final counted = _countedItem(line.trim());
    if (counted != null &&
        (counted.amountMinor - amounts.first.minor).abs() <= 50) {
      items.add(_withAmount(counted, amounts.first.minor));
      continue;
    }
    if (counted != null) byCount[items.length] = counted;
    items.add(BillItem(
      description: description,
      amountMinor: amounts.first.minor,
      quantity: match.group(2) == null ? null : num.tryParse(match.group(2)!),
      category: _itemCategory(description),
    ));
  }
  return _amountsByCount(items, byCount, totalMinor);
}

String _plainName(String raw) => raw
    // A tax code cut off at the edge: ")0902 TATA TEAGOLD".
    .replaceFirst(RegExp(r'^\W*\d{4,8}\s+(?=[A-Za-z])'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// The item on a line that prints a count and the price of one, at what those
/// two come to, or null when the line has no such columns.
BillItem? _countedItem(String line) {
  final columns = _countRateAmount.firstMatch(line);
  if (columns == null) return null;
  final name = _plainName(columns.group(1)!);
  final count = num.parse(columns.group(2)!);
  final rates = _amountsIn(columns.group(3)!);
  if (name.length < 3 || count <= 0 || rates.isEmpty) return null;
  // A price below the count is more likely the two columns swapped.
  final rate = rates.first.minor;
  if (rate < count * 100) return null;
  return BillItem(
    description: name,
    amountMinor: (count * rate).round(),
    quantity: count,
    unitPriceMinor: rate,
    category: _itemCategory(name),
  );
}

/// [items] with misread amounts put right from [byCount]. A discount also
/// makes a line cost less than its count times its price, so this is only
/// done when the lines do not come to the bill as read, and do once corrected.
List<BillItem> _amountsByCount(
    List<BillItem> items, Map<int, BillItem> byCount, int? totalMinor) {
  if (totalMinor == null || byCount.isEmpty) return items;
  bool fits(List<BillItem> lines) {
    final sum = lines.fold<int>(0, (t, item) => t + item.amountMinor);
    return (sum - totalMinor).abs() <= 100;
  }

  if (fits(items)) return items;
  // One wrong line first, then all of them.
  for (final wrong in [
    for (final i in byCount.keys) [i],
    byCount.keys.toList(),
  ]) {
    final corrected = [
      for (var i = 0; i < items.length; i++)
        wrong.contains(i) ? byCount[i]! : items[i],
    ];
    if (fits(corrected)) return corrected;
  }
  return items;
}

BillItem _withAmount(BillItem item, int amountMinor) => BillItem(
      description: item.description,
      amountMinor: amountMinor,
      quantity: item.quantity,
      unitPriceMinor: item.unitPriceMinor,
      hsn: item.hsn,
      category: item.category,
    );

/// Digits that are easily taken for each other on a thermal print.
const _lookalikes = {'08', '38', '68', '89', '06', '56', '17'};

/// A bill of one line costs what that line costs. When the two differ by one
/// digit that looks like the other (203 for 283), and nothing printed on the
/// bill accounts for the difference, the line was misread.
List<BillItem> _onlyLineRight(
    List<BillItem> items, List<String> lines, int? totalMinor) {
  if (items.length != 1 || totalMinor == null) return items;
  final read = '${items.single.amountMinor}';
  final total = '$totalMinor';
  if (read.length != total.length) return items;
  final differ = [
    for (var i = 0; i < read.length; i++)
      if (read[i] != total[i]) i,
  ];
  if (differ.length != 1) return items;
  final pair = [read[differ.single], total[differ.single]]..sort();
  if (!_lookalikes.contains(pair.join())) return items;
  final difference = (totalMinor - items.single.amountMinor).abs();
  if (amountsOnBill(lines.join('\n')).contains(difference)) return items;
  final item = items.single;
  return [
    BillItem(
      description: item.description,
      amountMinor: totalMinor,
      quantity: item.quantity,
      hsn: item.hsn,
      category: item.category,
    ),
  ];
}
