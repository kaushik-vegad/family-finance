// Reading a bill with the phone's own AI (Gemini Nano), for when the rules in
// bill_parser.dart are not sure of the total.
//
// The model can make things up, so nothing it says is taken on trust: a total
// must be an amount that is printed on the bill, the shop and the date must be
// words that are printed on it, and the products must add up to the total.
//
// Pure Dart so it can be unit tested without the model.

import 'bill_parser.dart';
import 'bill_review.dart' show parseBillItemsAnswer;

/// Whether the rules found no total, or only guessed at one.
bool billNeedsAi(ParsedBill bill) =>
    bill.totalMinor == null || bill.totalIsGuess;

/// The question for the on-device model. The shop is at the top of a bill and
/// the total near the end, so a long bill loses its middle.
String billReadingPrompt(String billText) {
  var text = billText.replaceAll('\r', '').trim();
  if (text.length > 5000) {
    text = '${text.substring(0, 2000)}\n...\n'
        '${text.substring(text.length - 3000)}';
  }
  return '''
Below is the text of an Indian bill, receipt or ticket, read from a photo. Letters at the edges can be missing.
Answer in exactly this form and nothing else:
TOTAL: the final amount paid
SHOP: the name of the shop or company, exactly as printed
DATE: the date of the bill, exactly as printed
ITEM: product name | what that line cost

Write one ITEM line for each product bought, and none for a ticket.
The total is the last amount to pay, after tax and discount. On a ticket it is the fare for everyone.
Never use a cashier, invoice, phone, vehicle or tax number, a PIN code, a distance, a time or a toll as the total.
Write NONE for anything that is not printed. Do not guess.
Bill:
$text
''';
}

final _answerLine = RegExp(
    r'^[^A-Za-z]*(total|shop|date|item)[*\s]*:[*\s]*(.*?)[*\s]*$',
    caseSensitive: false);
final _amountInAnswer = RegExp(r'\d[\d,]*(?:\.\d{1,2})?');

String _squeezed(String text) =>
    text.toLowerCase().replaceAll(RegExp(r'\s+'), '');

/// [bill] with what the model read in [answer], as far as the bill itself
/// bears it out. [bill] is returned as it is when the total does not.
ParsedBill withAiReading(ParsedBill bill, String answer, {DateTime? today}) {
  String? total;
  String? shop;
  String? date;
  final products = <String>[];
  for (final raw in answer.split('\n')) {
    final match = _answerLine.firstMatch(raw.trim());
    if (match == null) continue;
    final value = match.group(2)!;
    if (value.isEmpty || value.toLowerCase() == 'none') continue;
    switch (match.group(1)!.toLowerCase()) {
      case 'total':
        total ??= value;
        break;
      case 'shop':
        shop ??= value;
        break;
      case 'date':
        date ??= value;
        break;
      case 'item':
        products.add(value);
        break;
    }
  }

  // "2 x 144 = 288" could mean any of the three, so only one number will do.
  final numbers = total == null
      ? const <RegExpMatch>[]
      : _amountInAnswer.allMatches(total).toList();
  final value = numbers.length != 1
      ? null
      : double.tryParse(numbers.single.group(0)!.replaceAll(',', ''));
  if (value == null) return bill;
  final totalMinor = (value * 100).round();
  if (totalMinor <= 0 || !amountsOnBill(bill.text).contains(totalMinor)) {
    return bill;
  }

  final printed = _squeezed(bill.text);
  final printedShop = shop != null &&
          shop.length >= 3 &&
          shop.length <= 60 &&
          printed.contains(_squeezed(shop))
      ? shop
      : null;
  final printedDate = date != null && printed.contains(_squeezed(date))
      ? billDate('Date: $date', today: today)
      : null;

  final items = aiItemsThatAddUp(
      parseBillItemsAnswer(products.join('\n'), totalMinor: totalMinor),
      text: bill.text,
      totalMinor: totalMinor);

  return ParsedBill(
    text: bill.text,
    totalMinor: totalMinor,
    candidatesMinor: [
      totalMinor,
      for (final minor in bill.candidatesMinor)
        if (minor != totalMinor) minor,
    ].take(6).toList(),
    totalByAi: true,
    date: bill.date ?? printedDate,
    merchant: isKnownShop(bill.text)
        ? bill.merchant
        : printedShop ?? bill.merchant,
    categoryHint: bill.categoryHint,
    notes: bill.notes,
    invoiceNumber: bill.invoiceNumber,
    sellerName: bill.sellerName,
    gstin: bill.gstin,
    taxMinor: bill.taxMinor,
    // The rules may have the lines right now that the total is known.
    items: items.isNotEmpty
        ? [
            for (final item in items)
              BillItem(
                description: item.description,
                amountMinor: item.amountMinor,
                category: billItemCategory(item.description),
              ),
          ]
        : findBillItems(bill.text.split('\n'), totalMinor: totalMinor),
  );
}

final _extraWords = RegExp(
    r'gst|\btax|\bvat\b|\bcess\b|\bfee|charge|delivery|handling|packing|packaging|round|\btip\b|discount|coupon|saving|\boff\b');
final _takenOffWords = RegExp(r'discount|coupon|saving|\boff\b');

/// [items] when they come to [totalMinor], give or take a rupee of rounding,
/// or when the difference is the tax, fees and discounts printed on the bill.
/// Otherwise nothing: the model left something out or made something up.
List<BillItem> aiItemsThatAddUp(List<BillItem> items,
    {required String text, required int? totalMinor}) {
  if (items.isEmpty || totalMinor == null) return const [];
  final sum = items.fold<int>(0, (t, item) => t + item.amountMinor);

  // Every sum that can be made with the printed extras: fees and tax added,
  // discounts taken off, rounding either way. Prices can include any of them.
  var reachable = <int>{sum};
  var used = 0;
  for (final line in text.split('\n')) {
    if (used >= 7) break;
    final lower = line.toLowerCase();
    if (!_extraWords.hasMatch(lower)) continue;
    final extra = lastAmountWithPaise(line);
    if (extra == null || extra <= 0) continue;
    used++;
    final rounding = lower.contains('round');
    final takenOff = _takenOffWords.hasMatch(lower);
    reachable = {
      ...reachable,
      if (rounding || !takenOff)
        for (final value in reachable) value + extra,
      if (rounding || takenOff)
        for (final value in reachable) value - extra,
    };
  }
  return reachable.any((value) => (value - totalMinor).abs() <= 100)
      ? items
      : const [];
}
