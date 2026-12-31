// What the phone's AI says about a bill is only used when the bill itself
// bears it out. The model does not run in tests: its answers are written here.

import 'package:family_finance/models/bill_ai.dart';
import 'package:family_finance/models/bill_parser.dart';
import 'package:flutter_test/flutter_test.dart';

final today = DateTime(2026, 12, 31);

ParsedBill rules(String text) => parseBillText(text, today: today);

ParsedBill withAnswer(String text, String answer) =>
    withAiReading(rules(text), answer, today: today);

// No "total" label, and the biggest amount is the cash handed over.
const teaShop = '''
~shv~
KRISHNA CORNER
Vadodara Road 390001
24/12/2026   10:15
Counter 2   Cashier 172564
Masala Tea   40.00
Samosa   60.00
100.00
Cash   500.00
Return   400.00
''';

const teaShopAnswer = '''
TOTAL: 100.00
SHOP: Krishna Corner
DATE: 24/12/2026
ITEM: Masala Tea | 40.00
ITEM: Samosa | 60.00
''';

void main() {
  test('the AI is only asked when the rules are not sure', () {
    expect(billNeedsAi(rules('Shop\nGrand Total 100.00')), isFalse);
    expect(billNeedsAi(rules(teaShop)), isTrue);
    expect(billNeedsAi(rules('Thank you, visit again')), isTrue);
  });

  test('corrects a guessed total', () {
    expect(rules(teaShop).totalMinor, 50000);
    final bill = withAnswer(teaShop, teaShopAnswer);
    expect(bill.totalMinor, 10000);
    expect(bill.totalByAi, isTrue);
    expect(bill.totalIsGuess, isFalse);
    // The guess is still there to switch to.
    expect(bill.candidatesMinor.first, 10000);
    expect(bill.candidatesMinor.contains(50000), isTrue);
    expect(bill.merchant, 'Krishna Corner');
    expect(bill.items.map((i) => i.amountMinor).toList(), [4000, 6000]);
  });

  test('an answer in bold or with a rupee sign is understood', () {
    expect(withAnswer(teaShop, '**TOTAL:** ₹ 100').totalMinor, 10000);
    expect(withAnswer(teaShop, '- Total: Rs. 100.00').totalMinor, 10000);
  });

  group('is not believed about', () {
    void unchanged(String text, String answer) {
      final before = rules(text);
      final after = withAnswer(text, answer);
      expect(after.totalMinor, before.totalMinor);
      expect(after.totalByAi, isFalse);
    }

    test('a total that is not printed on the bill', () {
      unchanged(teaShop, 'TOTAL: 145.00\nSHOP: Krishna Corner');
    });

    test('a cashier number, a PIN code, a year or a time', () {
      unchanged(teaShop, 'TOTAL: 172564');
      unchanged(teaShop, 'TOTAL: 390001');
      unchanged(teaShop, 'TOTAL: 2026');
      unchanged(teaShop, 'TOTAL: 10.15');
    });

    test('the toll on a bus ticket', () {
      unchanged('PASSENGER TICKET\nTOLL: 14.0\nPaid by you', 'TOTAL: 14.00');
    });

    test('a sum instead of an amount, or nothing', () {
      unchanged(teaShop, 'TOTAL: 2 x 50 = 100.00');
      unchanged(teaShop, 'TOTAL: NONE');
      unchanged(teaShop, 'I cannot read this bill.');
      unchanged(teaShop, '');
    });

    test('a shop or a date that is not printed', () {
      const text = 'xx\nTea   40.00\nCash   50.00';
      final bill =
          withAnswer(text, 'TOTAL: 40.00\nSHOP: Chai Point\nDATE: 01/12/2026');
      expect(bill.totalMinor, 4000);
      expect(bill.merchant == 'Chai Point', isFalse);
      expect(bill.date, isNull);
    });

    test('products that do not add up', () {
      const text = 'Shop\nThali   250.00\nCash   500.00';
      final bill = withAnswer(
          text, 'TOTAL: 250.00\nITEM: Thali | 250.00\nITEM: Lassi | 40.00');
      expect(bill.totalMinor, 25000);
      expect(bill.items.any((i) => i.description == 'Lassi'), isFalse);
    });
  });

  group('products that add up', () {
    List<BillItem> check(String text, List<int> amounts, int total) =>
        aiItemsThatAddUp([
          for (final amount in amounts)
            BillItem(description: 'Thing', amountMinor: amount),
        ], text: text, totalMinor: total);

    test('with rounding', () {
      expect(check('', [9960, 5000], 15000).length, 2);
      expect(check('', [9000, 5000], 15000), isEmpty);
    });

    test('with tax, delivery and a discount printed on the bill', () {
      const text = 'CGST 2.5% 12.50\nSGST 2.5% 12.50\n'
          'Delivery fee 30.00\nDiscount 50.00';
      expect(check(text, [50000], 50500).length, 1);
      expect(check(text, [50000], 58000), isEmpty);
      expect(check('Round off 0.40\nDiscount 90.00', [50000], 41040).length, 1);
    });
  });

  test('a long bill keeps its top and its end in the question', () {
    final prompt = billReadingPrompt(
        ['KRISHNA CORNER', for (var i = 0; i < 1000; i++) 'Tea 10.00', 'To pay 9,999.00']
            .join('\n'));
    expect(prompt, contains('KRISHNA CORNER'));
    expect(prompt, contains('9,999.00'));
    expect(prompt.length < 6500, isTrue);
  });
}
