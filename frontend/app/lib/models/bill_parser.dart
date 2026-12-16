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
  });

  final String description;
  final int amountMinor;
  final num? quantity;
  final int? unitPriceMinor;
  final int? taxMinor;

  /// The tax code printed on Indian invoices. Kept because it identifies the
  /// kind of goods better than the shop's own wording.
  final String? hsn;

  Map<String, dynamic> toJson() => {
        'description': description,
        'amount_minor': amountMinor,
        if (quantity != null) 'quantity': quantity,
        if (unitPriceMinor != null) 'unit_price_minor': unitPriceMinor,
        if (taxMinor != null) 'tax_minor': taxMinor,
        if (hsn != null) 'hsn': hsn,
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
  final brand = _findBrand(whole);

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
    taxMinor: _findTax(lines, lower),
    items: findBillItems(lines),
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

final _subtotalWords = RegExp(r'sub\s*-?\s*total|taxable');
final _savingWords = RegExp(r'saving|saved|you\s+save');
final _strongTotalWords = RegExp(
    r'grand\s*total|net\s*payable|amount\s*payable|total\s*payable|payable\s*amount|amount\s*to\s*pay|\bto\s*pay\b|\bamount\s*due\b|\bbalance\s*due\b');
final _mediumTotalWords = RegExp(
    r'invoice\s*(total|value)|order\s*total|total\s*amount|net\s*amount|net\s*total|bill\s*amount|bill\s*total|total\s*bill|amount\s*paid|total\s*paid|paid\s*amount|total\s*value|total\s*due');
final _plainTotalWord = RegExp(r'\btotal\b');
final _notTheTotal = RegExp(
    r'total\s*(items?|qty|quantity|units?|savings?|saved|discount|tax(es)?|gst|cgst|sgst|igst|cess|points?|weight|mrp)|item\s*total|items\s*total|tax\s*total');
final _notAValueLine = RegExp(r'qty|pcs|\bnos\b|item|unit');
final _idLine = RegExp(
    r'gstin|\bgst\s*no|\bcin\b|fssai|\btel\b|phone|\bmob|invoice\s*no|bill\s*no|order\s*(id|no)|\bhsn\b|barcode|\bpin\b|\bref\b');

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
    found.add(_Candidate(score, i, values.last.minor));
  }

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
    return _TotalResult(
        found.first.minor, candidates.take(6).toList(), false);
  }

  final candidates = <int>[];
  _addBiggest(candidates, lines, lower);
  if (candidates.isEmpty) return const _TotalResult(null, [], false);
  return _TotalResult(candidates.first, candidates.take(6).toList(), true);
}

/// Adds the biggest amounts that have paise (such as 250.50), from lines that
/// are not phone numbers, tax numbers or bill numbers, largest first.
void _addBiggest(List<int> candidates, List<String> lines, List<String> lower) {
  final all = <int>{};
  for (var i = 0; i < lines.length; i++) {
    if (_idLine.hasMatch(lower[i])) continue;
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
  _Brand('reliance smart', 'Reliance Smart', 'Groceries'),
  _Brand('amazon', 'Amazon', 'Shopping'),
  _Brand('flipkart', 'Flipkart', 'Shopping'),
  _Brand('myntra', 'Myntra', 'Clothing'),
  _Brand('ajio', 'Ajio', 'Clothing'),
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

final _restaurantWords = RegExp(
    r'\b(restaurant|cafe|biryani|dhaba|pizza|burger|bakery|eatery|dine[\s-]?in|kot|food\s*court)\b|table\s*(no|#)');
final _pharmacyWords = RegExp(r'\b(pharmacy|chemist|medical\s*store|drug)\b');
final _fuelWords = RegExp(r'\b(petrol|diesel|fuel)\b');
final _jewelleryWords = RegExp(r'jewel|hallmark|\bgold\b');
final _cinemaWords = RegExp(r'cinema|multiplex|\bmovie\b|\bfilm\b|\bseats?\b');
final _groceryWords =
    RegExp(r'supermarket|\bmart\b|grocer|provision|kirana|vegetable');

String? _categoryFromWords(String lowerText) {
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

final _taxLabel = RegExp(
    r'total\s*(?:gst|tax)|(?:gst|tax)\s*(?:total|amount|amt)|\bcgst\b.*\bsgst\b');

/// The tax printed on the bill. Prefers a labelled total; otherwise adds the
/// CGST and SGST lines together, which is how Indian bills usually show it.
int? _findTax(List<String> lines, List<String> lower) {
  for (var i = 0; i < lines.length; i++) {
    if (!_taxLabel.hasMatch(lower[i])) continue;
    final amounts = _amountsIn(lines[i]);
    if (amounts.isNotEmpty) return amounts.last.minor;
  }
  var cgst = 0;
  var sgst = 0;
  for (var i = 0; i < lines.length; i++) {
    final amounts = _amountsIn(lines[i]);
    if (amounts.isEmpty) continue;
    if (RegExp(r'\bcgst\b').hasMatch(lower[i]) && cgst == 0) {
      cgst = amounts.last.minor;
    }
    if (RegExp(r'\bs/?ut\s*gst\b|\bsgst\b').hasMatch(lower[i]) &&
        sgst == 0) {
      sgst = amounts.last.minor;
    }
  }
  final sum = cgst + sgst;
  return sum > 0 ? sum : null;
}

// A numbered row of an invoice table: "3   48.00  07061000  1  48.00 ... 47.00"
final _numberedRow = RegExp(r'^\s*(\d{1,3})[.)]?\s+(.*\d.*)$');
final _hsnPattern = RegExp(r'\b(\d{6,8})\b');
final _skipItemWords = RegExp(
    r'total|invoice|gstin|fssai|hsn|qty|amount|subtotal|discount|delivery|handling|round|payable|tax\s*invoice|place\s*of|date|order\s*no|bill\s*to|ship\s*to|page|signature|terms|declaration|thank',
    caseSensitive: false);

/// What was bought, read from an invoice table.
///
/// Two layouts are handled. A numbered table, where each row starts with a
/// serial number and the description may wrap onto the lines above it (the
/// usual shape of an Indian tax invoice). Failing that, plain lines of the
/// form "description .... amount", as a simple shop bill prints them.
List<BillItem> findBillItems(List<String> lines) {
  final numbered = _numberedItems(lines);
  if (numbered.length >= 2) return numbered;
  final plain = _plainItems(lines);
  return plain.length >= 2 ? plain : const [];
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
    final rowAmounts = match == null ? const <_Amount>[] : _amountsIn(match.group(2)!);

    if (match == null || serial != expected || rowAmounts.isEmpty) {
      final words = _wordsOnly(line);
      if (words.length >= 2 && !_tableHeaderWords.hasMatch(words)) {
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

    items.add(BillItem(
      description: description,
      // The last amount on an invoice row is what that line cost.
      amountMinor: rowAmounts.last.minor,
      hsn: _hsnPattern.firstMatch(rest)?.group(1),
    ));
    expected++;
  }
  return items;
}

/// The words of a line, with the numbers, percentages and rules stripped out.
String _wordsOnly(String line) => line
    .replaceAll(RegExp(r'[\d.,%+|₹]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

final _tableHeaderWords = RegExp(
    r'^(no|sr|description|mrp|rsp|rate|amt|amount|gst|cgst|sgst|cess|total|qty|hsn|disc|taxable|unit|item|product|s/ut|seller|shop|invoice|order|bill|ship|place|date|page)\b',
    caseSensitive: false);

// "Milk 1L            62.00", "Bananas x6   38.50": a name, then what it cost.
// Sizes and pack counts sit inside the name, so digits are allowed there and
// any number left dangling at the end of it is trimmed off afterwards.
final _trailingAmount = RegExp(
    r'^(.*[A-Za-z]{3}.*?)\s+(?:x\s*(\d+)\s+)?([\d,]+(?:\.\d{1,2})?)\s*$');
final _danglingNumber = RegExp(r'[\s,]*[\d.,]+$');

List<BillItem> _plainItems(List<String> lines) {
  final items = <BillItem>[];
  for (final line in lines) {
    if (_skipItemWords.hasMatch(line)) continue;
    final match = _trailingAmount.firstMatch(line.trim());
    if (match == null) continue;
    final description = match
        .group(1)!
        .replaceAll(_danglingNumber, '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (description.length < 3) continue;
    final amounts = _amountsIn(match.group(3)!);
    if (amounts.isEmpty) continue;
    items.add(BillItem(
      description: description,
      amountMinor: amounts.first.minor,
      quantity: match.group(2) == null ? null : num.tryParse(match.group(2)!),
    ));
  }
  return items;
}
