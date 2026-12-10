// Picks the category to suggest for a scanned bill. Pure Dart so it can be
// unit tested.

import 'bill_parser.dart';
import 'finance_category.dart';
import 'statement_import.dart';

/// The person's own rules win (the same ones Import statements uses), then the
/// built-in shop hints, then the bill reader's own guess. A suggestion is only
/// used when that category exists in the person's list ([categories]). Returns
/// an empty string when nothing fits, which means "choose one".
String suggestBillCategory(
  ParsedBill bill, {
  required List<CategoryRule> rules,
  required List<FinanceCategory> categories,
}) {
  final known = categories.isEmpty
      ? null
      : {for (final c in categories) c.name.trim().toLowerCase()};

  // The shop name first, then the whole text of the bill.
  for (final description in [bill.merchant ?? '', bill.text]) {
    if (description.trim().isEmpty) continue;
    final choice = chooseCategory(
      description: description,
      moneyOut: true,
      rules: rules,
      knownCategories: known,
    );
    if (choice != null) return choice.category;
  }

  final hint = bill.categoryHint;
  if (hint != null && (known == null || known.contains(hint.toLowerCase()))) {
    return hint;
  }
  return '';
}
