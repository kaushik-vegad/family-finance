// Ways of printing a total that were read wrongly on public sets of scanned
// receipts. The bills here are written for the test, not copied from them.

import 'package:family_finance/models/bill_parser.dart';
import 'package:flutter_test/flutter_test.dart';

ParsedBill read(String text) =>
    parseBillText(text, today: DateTime(2026, 12, 31));

void expectTotal(String text, int minor) {
  final bill = read(text);
  expect(bill.totalMinor, minor);
  expect(bill.totalIsGuess, isFalse);
}

const items = 'Corner Shop\nTea   20.00\nCake   30.00\nJuice   48.00\n';

void main() {
  test('the tax inside a total is not the total', () {
    expectTotal(
        '${items}Total incl. GST   98.00\nCash   100.00\nChange   2.00\n'
        'GST @5% included in total   4.67',
        9800);
    expectTotal('${items}Total rounded   98.00\nTotal includes 5% GST   4.67', 9800);
  });

  test('a total without tax is not the total', () {
    expectTotal('${items}Total   98.00\nTotal (excluding GST)   93.33', 9800);
    expectTotal('${items}Total   98.00\nTotal exclusive of tax   93.33', 9800);
  });

  test('the rounded amount is what was paid', () {
    expectTotal('${items}Total   97.60\nRound off   0.40\nNet   98.00', 9800);
    expectTotal('${items}Total amount   98.02\nRounding   -.02\nCash   98.00', 9800);
  });

  test('rounding above the total is in it already', () {
    expectTotal(
        '${items}Round off   0.40\nGrand total   98.00\nGST Summary\n'
        'Sales   93.00   4.60   97.60',
        9800);
  });

  test('the money handed over is not the total', () {
    expectTotal(
        '${items}Amt payable   98.00\nPaid amount   100.00\nChange   2.00', 9800);
    // With no label but the subtotal, the change still shows what was spent.
    expectTotal('${items}Subtotal   98.00\nCash   100.00\nChange   2.00', 9800);
  });

  test('a total is not lowered by change that belongs to the cash', () {
    // 98.00 less 48.00 is 50.00, which is printed too, but 98.00 and 48.00
    // make the 146.00 that was handed over.
    expectTotal(
        'Shop\nBook   50.00\nPen   48.00\nTotal   98.00\nCash   146.00\n'
        'Change   48.00',
        9800);
  });

  test('a count of items does not beat an amount', () {
    expectTotal('${items}Total   98.00\nTotal ltem(s)   3', 9800);
    // A shop that prints no paise is still read.
    expect(read('Tea Stall\nTea 20\nTotal 20').totalMinor, 2000);
  });

  test('a clear label wins even when its amount is rounded to rupees', () {
    expectTotal(
        'Hotel Sample\nPaneer Tikka   280.00\nButter Naan   196.19\n'
        'Total   476.19\nCGST 2.5%   11.90\nSGST 2.5%   11.90\n'
        'Grand Total   500',
        50000);
    expectTotal(
        'Sample Pharmacy\nTablet A   45.60\nSyrup B   112.35\n'
        'Total   157.95\nDiscount   7.95\nNet Payable   Rs. 150',
        15000);
  });

  test('cash printed without paise is still the cash', () {
    // 150.00 less 50.00 is 100.00, which is printed, but it is the book.
    expectTotal(
        'Shop\nBook   100.00\nPen   50.00\nTotal   150.00\nCash   200\n'
        'Change   50.00',
        15000);
  });

  test('"Total price" can stand on the line above its amount', () {
    expectTotal('${items}Total Price\n98.00\nReward value   150.00', 9800);
  });

  test('a value and its tax are parts of the total', () {
    expectTotal('${items}Total   98.00\nCode   Amount   GST\nTotal   93.33   4.67', 9800);
  });

  test('the heading of a tax table is not a label', () {
    expectTotal(
        '${items}Total   98.00\nCode % Net Amt GST Total\nS   93.33   4.67   98.00',
        9800);
  });

  test('a tax code cut off at the edge is not part of the name', () {
    final bill = read('DMART\n)0902 TEA GOLD-500g   1   169.00   169.00\n'
        ')3401 SOAP 3X1-450g   3   10.00   30.00\nTotal :   4   199.00');
    expect(bill.totalMinor, 19900);
    expect(bill.items.map((i) => i.amountMinor).toList(), [16900, 3000]);
    expect(bill.items.first.description, 'TEA GOLD-500g');
    expect(bill.items.first.quantity, 1);
  });
}
