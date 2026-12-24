// Reviewing a scanned bill before it is saved: which lines to keep, the
// category of each, and how to record them (one entry, one per category or
// one per line).
//
// Categories are suggested in order: what the person chose for the same item
// on an earlier bill, then their import rules and the built-in hints, then the
// bill reader's own guess for the line, then the bill as a whole.
//
// Pure Dart so it can be unit tested.

import 'bill_parser.dart' show BillItem, billItemsFit;
import 'statement_import.dart';

/// How the kept lines are recorded.
enum BillSaveMode {
  /// One entry for everything kept, under its biggest category.
  one,

  /// One entry for each category: the usual choice.
  byCategory,

  /// One entry for each line.
  eachLine,
}

/// Where a line's suggested category came from.
enum LineCategorySource { remembered, rule, billReader, bill, none, chosen, ai }

const _unitWords = {
  'kg', 'kgs', 'gm', 'gms', 'g', 'gram', 'grams', 'ml', 'ltr', 'lt', 'l',
  'litre', 'liter', 'pc', 'pcs', 'pkt', 'pack', 'nos', 'no', 'x', 'ea',
  'mrp', 'rs', 'inr', 'qty',
};

/// The words that name an item, for matching it with earlier bills: lower
/// case, letters only, without sizes, units and counts, first four words.
/// "AMUL TAAZA MILK 500ML x4" and "Amul Taaza Milk 1 L" both give
/// "amul taaza milk".
String billItemKey(String description) {
  final words = description
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z\s]'), ' ')
      .split(RegExp(r'\s+'))
      .where((w) => w.length >= 2 && !_unitWords.contains(w))
      .take(4)
      .toList();
  return words.join(' ');
}

/// What was chosen for each item on earlier bills: newest first in [rows]
/// (each with 'description' and 'category_name'), so the latest choice wins.
Map<String, String> buildItemMemory(Iterable<Map<String, dynamic>> rows) {
  final memory = <String, String>{};
  for (final row in rows) {
    final category = row['category_name']?.toString().trim() ?? '';
    final key = billItemKey(row['description']?.toString() ?? '');
    if (category.isEmpty || key.isEmpty) continue;
    memory.putIfAbsent(key, () => category);
    // The first two words alone also remember it, for a differently
    // printed name of the same thing ("amul taaza" for "amul taaza toned").
    final short = key.split(' ').take(2).join(' ');
    if (short.contains(' ')) memory.putIfAbsent('~$short', () => category);
  }
  return memory;
}

/// The category to suggest for one line, and where it came from.
(String, LineCategorySource) suggestLineCategory({
  required String description,
  required Map<String, String> memory,
  required List<CategoryRule> rules,
  required Set<String>? knownCategories,
  String? billReaderGuess,
  String billCategory = '',
}) {
  bool known(String name) =>
      knownCategories == null ||
      knownCategories.contains(name.trim().toLowerCase());

  final key = billItemKey(description);
  if (key.isNotEmpty) {
    final exact = memory[key];
    if (exact != null) return (exact, LineCategorySource.remembered);
    final short = key.split(' ').take(2).join(' ');
    final near = short.contains(' ') ? memory['~$short'] : null;
    if (near != null) return (near, LineCategorySource.remembered);
  }

  final choice = chooseCategory(
    description: description,
    moneyOut: true,
    rules: rules,
    knownCategories: knownCategories,
  );
  if (choice != null) return (choice.category, LineCategorySource.rule);

  final guess = billReaderGuess?.trim() ?? '';
  if (guess.isNotEmpty && known(guess)) {
    return (guess, LineCategorySource.billReader);
  }
  if (billCategory.trim().isNotEmpty) {
    return (billCategory.trim(), LineCategorySource.bill);
  }
  return ('', LineCategorySource.none);
}

/// Shares [extra] (delivery and rounding when positive, a discount when
/// negative) across [amounts] in proportion, so the results add up to
/// exactly sum(amounts) + extra. The paise left over go to the biggest lines.
List<int> shareAcross(List<int> amounts, int extra) {
  final total = amounts.fold<int>(0, (s, a) => s + a);
  if (amounts.isEmpty || extra == 0 || total <= 0) return [...amounts];
  final shares = [for (final a in amounts) (a * extra) ~/ total];
  var left = extra - shares.fold<int>(0, (s, a) => s + a);
  final order = List<int>.generate(amounts.length, (i) => i)
    ..sort((a, b) => amounts[b].compareTo(amounts[a]));
  final step = left > 0 ? 1 : -1;
  var i = 0;
  while (left != 0) {
    shares[order[i % order.length]] += step;
    left -= step;
    i++;
  }
  return [for (var j = 0; j < amounts.length; j++) amounts[j] + shares[j]];
}

/// What each category comes to when an entry of [totalMinor] is split by its
/// bill's [lines] (category, amount). The amounts always add up to
/// [totalMinor] and are all above zero. Empty when the lines are all under
/// one category, so there is nothing to split.
///
/// When the lines come to less than the total, the rest (delivery, handling)
/// goes to [fallback]. When they come to more, the bill had a discount, and
/// it is shared across the categories in proportion.
Map<String, int> splitAmounts(
  List<(String, int)> lines, {
  required int totalMinor,
  required String fallback,
}) {
  final groups = <String, int>{};
  for (final (category, amount) in lines) {
    if (amount <= 0) continue;
    groups[category] = (groups[category] ?? 0) + amount;
  }
  if (groups.length < 2 || totalMinor <= 0) return const {};
  final covered = groups.values.fold<int>(0, (sum, value) => sum + value);
  final extra = totalMinor - covered;
  if (extra > 0) {
    groups[fallback] = (groups[fallback] ?? 0) + extra;
    return groups;
  }
  final names = groups.keys.toList();
  final amounts = shareAcross(groups.values.toList(), extra);
  return {
    for (var i = 0; i < names.length; i++)
      if (amounts[i] > 0) names[i]: amounts[i],
  };
}

/// One line as the person left it in the review.
class ReviewLine {
  ReviewLine({
    required this.description,
    required this.amountMinor,
    required this.category,
    required this.source,
    this.selected = true,
  });

  final String description;
  final int amountMinor;
  String category;
  LineCategorySource source;
  bool selected;
}

/// An entry to write: its category, amount, description, and the lines
/// (indexes into the review's list) it covers.
class PlannedEntry {
  PlannedEntry(this.category, this.amountMinor, this.description, this.lines);

  final String category;
  int amountMinor;
  final String description;
  final List<int> lines;
}

/// The entries that saving [lines] in [mode] writes. Only ticked lines count.
/// What the lines do not account for on the bill ([billTotalMinor] minus the
/// sum of every line) is shared across the ticked lines, so keeping every
/// line records exactly the bill's total. A line with no category goes under
/// [fallbackCategory].
List<PlannedEntry> planBillEntries({
  required List<ReviewLine> lines,
  required int? billTotalMinor,
  required BillSaveMode mode,
  required String shopName,
  String fallbackCategory = 'Uncategorised',
}) {
  final picked = [
    for (var i = 0; i < lines.length; i++)
      if (lines[i].selected && lines[i].amountMinor > 0) i,
  ];
  if (picked.isEmpty) return const [];

  final allLines = lines.fold<int>(0, (s, l) => s + l.amountMinor);
  final extra = billTotalMinor == null ? 0 : billTotalMinor - allLines;
  // The extra belongs to the bill as a whole; ticked lines carry their share.
  final pickedTotal =
      picked.fold<int>(0, (s, i) => s + lines[i].amountMinor);
  final pickedExtra = allLines <= 0
      ? 0
      : ((extra * pickedTotal) / allLines).round();
  final amounts = shareAcross(
      [for (final i in picked) lines[i].amountMinor], pickedExtra);

  String categoryOf(int i) => lines[i].category.trim().isEmpty
      ? fallbackCategory
      : lines[i].category.trim();
  final label = shopName.trim().isEmpty ? 'Bill' : shopName.trim();

  switch (mode) {
    case BillSaveMode.eachLine:
      return [
        for (var k = 0; k < picked.length; k++)
          PlannedEntry(categoryOf(picked[k]), amounts[k],
              '$label · ${lines[picked[k]].description}', [picked[k]]),
      ];
    case BillSaveMode.byCategory:
      final byCategory = <String, PlannedEntry>{};
      for (var k = 0; k < picked.length; k++) {
        final category = categoryOf(picked[k]);
        final entry = byCategory.putIfAbsent(
            category, () => PlannedEntry(category, 0, '$label · $category', []));
        entry.amountMinor += amounts[k];
        entry.lines.add(picked[k]);
      }
      return byCategory.values.toList()
        ..sort((a, b) => b.amountMinor.compareTo(a.amountMinor));
    case BillSaveMode.one:
      final totals = <String, int>{};
      for (var k = 0; k < picked.length; k++) {
        totals[categoryOf(picked[k])] =
            (totals[categoryOf(picked[k])] ?? 0) + amounts[k];
      }
      final main = totals.entries
          .reduce((a, b) => b.value > a.value ? b : a)
          .key;
      return [
        PlannedEntry(main, amounts.fold<int>(0, (s, a) => s + a), label,
            [...picked]),
      ];
  }
}

/// Lines worth asking the on-device model about: every line whose category
/// is only a guess (from its words, the bill as a whole, or nothing). What
/// the person chose before, their own rules and what they picked just now
/// are never second-guessed. Indexes into [lines], at most [max].
List<int> linesForAi(List<ReviewLine> lines, {int max = 40}) => [
      for (var i = 0; i < lines.length; i++)
        if (lines[i].source == LineCategorySource.none ||
            lines[i].source == LineCategorySource.bill ||
            lines[i].source == LineCategorySource.billReader)
          i,
    ].take(max).toList();

/// Where a line's category came from, in words for the review, or null.
String? lineCategorySourceLabel(LineCategorySource source) => switch (source) {
      LineCategorySource.remembered => 'Remembered',
      LineCategorySource.ai => 'Suggested by AI',
      LineCategorySource.rule => 'Your rule',
      LineCategorySource.billReader => 'From item name',
      LineCategorySource.bill => "Bill's category",
      LineCategorySource.none || LineCategorySource.chosen => null,
    };

/// The question for the on-device model when the bill's lines could not be
/// read by the app's own rules: list what was bought and what each cost.
/// The text is cut to what the model can take in.
String billItemsPrompt(String billText, {int? totalMinor}) {
  var text = billText.replaceAll('\r', '').trim();
  if (text.length > 6000) text = text.substring(0, 6000);
  final buffer = StringBuffer()
    ..writeln('Below is the text of an Indian shop bill or invoice.')
    ..writeln('List every product that was bought, one per line, in the form '
        '"name | amount", where amount is what that line cost in rupees '
        'after discount and tax (the line total). Leave out taxes, delivery, '
        'handling and other fees, totals, addresses and anything that is not '
        'a product. Answer with the lines only.');
  if (totalMinor != null) {
    buffer.writeln(
        'The bill total is ${(totalMinor / 100).toStringAsFixed(2)} rupees.');
  }
  buffer
    ..writeln('Bill:')
    ..writeln(text);
  return buffer.toString();
}

/// Reads the model's list of products. Returns nothing unless the lines fit
/// the bill (see [billItemsFit]): a wrong guess must never become lines.
List<BillItem> parseBillItemsAnswer(String answer, {int? totalMinor}) {
  final items = <BillItem>[];
  final pattern = RegExp(
      r'^\W*(?:\d+[.)]\s*)?(.+?)\s*[|:\-–]\s*(?:rs\.?|inr|₹)?\s*([\d,]+(?:\.\d{1,2})?)\s*(?:rs\.?|inr|rupees)?\W*$',
      caseSensitive: false);
  for (final raw in answer.split('\n')) {
    final match = pattern.firstMatch(raw.trim());
    if (match == null) continue;
    final name = match.group(1)!.replaceAll(RegExp(r'[*_`"]'), '').trim();
    final value = double.tryParse(match.group(2)!.replaceAll(',', ''));
    if (name.length < 2 || value == null || value <= 0) continue;
    if (RegExp(r'\b(total|tax|gst|fee|delivery|discount|round)\b',
            caseSensitive: false)
        .hasMatch(name)) {
      continue;
    }
    items.add(BillItem(description: name, amountMinor: (value * 100).round()));
  }
  return billItemsFit(items, totalMinor) ? items : const [];
}

/// The question for the on-device model: number each line, give the
/// categories, ask for one "number: category" per line.
String billCategoryPrompt({
  required List<ReviewLine> lines,
  required List<int> ask,
  required List<String> categories,
  String shop = '',
}) {
  final buffer = StringBuffer()
    ..writeln('You sort items from an Indian shop bill into spending '
        'categories.')
    ..writeln('Categories (use these names exactly):')
    ..writeln(categories.join(', '));
  if (shop.trim().isNotEmpty) buffer.writeln('Shop: ${shop.trim()}');
  buffer
    ..writeln('Items:')
    ..writeAll([
      for (final i in ask) '${i + 1}: ${lines[i].description}\n',
    ])
    ..writeln('Answer with one line per item, in the form "number: category", '
        'and nothing else. If unsure, use the closest category.');
  return buffer.toString();
}

/// Reads the model's answer: line index → category, keeping only lines that
/// were asked about and categories that exist (matched ignoring case).
Map<int, String> parseBillCategoryAnswer(
  String answer, {
  required List<int> asked,
  required List<String> categories,
}) {
  final byKey = {for (final c in categories) c.trim().toLowerCase(): c};
  final wanted = asked.toSet();
  final result = <int, String>{};
  final pattern = RegExp(r'^\W*(\d+)\s*[:.)\-–]\s*(.+?)\W*$');
  for (final raw in answer.split('\n')) {
    final match = pattern.firstMatch(raw.trim());
    if (match == null) continue;
    final index = int.parse(match.group(1)!) - 1;
    final name = byKey[match.group(2)!.trim().toLowerCase()];
    if (name != null && wanted.contains(index)) {
      result.putIfAbsent(index, () => name);
    }
  }
  return result;
}
