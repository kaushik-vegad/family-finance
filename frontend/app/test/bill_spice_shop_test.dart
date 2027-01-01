// A spice shop's bill for one packet of chilli powder, 283.00. The amount was
// read as 203, and the totals of the tax table ("GRAND 6.73 6.73 13.45") and
// the loyalty points were taken for two more things that were bought.

import 'package:family_finance/models/bill_parser.dart';
import 'package:flutter_test/flutter_test.dart';

ParsedBill read(String text) =>
    parseBillText(text, today: DateTime(2027, 1, 1));

List<int> amounts(ParsedBill bill) =>
    bill.items.map((i) => i.amountMinor).toList();

String spiceBill({
  String row = 'Chilly Powder   1   283   203',
  String taxHeading = 'Tax Detail',
  String taxTotals = 'GRAND   6.73   6.73   13.45\nTOTALS',
}) =>
    """
Tax Invoice
SAMPLE SPICE MARKETING
1, SAMPLE PARK SOC
SAMPLE MAIN ROAD
GST No - 24AAAAA0000A1ZS
Invoice Details
BILL NO : 2627/10/B-10001
BILL DATE : 01/01/2027 06:19:59 PM
ITEM_NAME   Qty   RATE   AMT
$row
Hot Red 500 g
GRAND TOTALS   1   283
Total Qty : 1   Sub Total : 282.50
Total Wt : 0.50   Disc : .00
GRAND TOTAL -   283.00
Tender Details   Amount   Card Type
Cash Amount:   0.00
Card Amount:   283.00   UPI-
Customer Paid :   0
Balance Refund :   0
$taxHeading
GST TAX %   Taxable   CGST Tax   SGST   Total
Amount   Tax   Tax
5%   269.05   6.73   6.73   13.45
$taxTotals
As on Point Summary
Balance Point   13   3
Point Earned :   3
Point Reedemed :   0
Total Available Points :   16
Thanks Visit Again.
""";

void main() {
  void expectOnePacket(ParsedBill bill) {
    expect(bill.totalMinor, 28300);
    expect(bill.totalIsGuess, isFalse);
    expect(bill.date, DateTime(2027, 1, 1));
    expect(amounts(bill), [28300]);
    expect(bill.items.single.description, 'Chilly Powder');
    expect(bill.items.single.category, 'Groceries');
  }

  group('one packet of chilli powder', () {
    test('is the only thing bought, at its count times its price', () {
      final bill = read(spiceBill());
      expectOnePacket(bill);
      expect(bill.items.single.quantity, 1);
      expect(bill.items.single.unitPriceMinor, 28300);
    });

    test('is right when every figure was read well', () {
      expectOnePacket(read(spiceBill(row: 'Chilly Powder   1   283   283')));
    });

    test('is right when its price was misread the same way', () {
      expectOnePacket(read(spiceBill(row: 'Chilly Powder   1   203   203')));
      expectOnePacket(read(spiceBill(row: 'Chilly Powder   203')));
    });

    test('is right when the heading of the tax table was not read', () {
      expectOnePacket(read(spiceBill(taxHeading: 'Tx Detl')));
    });

    test('the sum of the taxes is not the total', () {
      expectOnePacket(
          read(spiceBill(taxTotals: 'GRAND TOTALS   6.73   6.73   13.45')));
    });
  });

  group('the count times the price', () {
    test('puts one misread line of several right', () {
      final bill = read('Spice Shop\nTurmeric   2   80   160\n'
          'Cumin   1   283   203\nGRAND TOTAL   443.00');
      expect(amounts(bill), [16000, 28300]);
    });

    test('leaves a discounted line at what was paid', () {
      final bill = read('Spice Shop\nTurmeric   2   80.00   150.00\n'
          'Cumin   1   90.00   90.00\nGRAND TOTAL   240.00');
      expect(amounts(bill), [15000, 9000]);
    });

    test('works for goods sold by weight', () {
      final bill = read('Spice Shop\nCumin   0.250   400.00   100.00\n'
          'GRAND TOTAL   100.00');
      expect(amounts(bill), [10000]);
      expect(bill.items.single.quantity, 0.25);
    });
  });

  test('a fee that is printed explains a line below the total', () {
    final bill = read('Corner Shop\nNotebook   203.00\n'
        'Delivery   80.00\nGrand Total   283.00');
    expect(amounts(bill), [20300]);
  });

  test('a pen and a grand name are still things that were bought', () {
    final bill = read('Corner Shop\nBall point pen   10.00\n'
        'Grand diary   90.00\nTotal   100.00');
    expect(amounts(bill), [1000, 9000]);
  });

  test('a pre-paid recharge is bought, what the customer paid is not', () {
    final bill = read('Mobile Shop\nPre-paid recharge   299.00\n'
        'Screen guard   101.00\nTotal   400.00\nCustomer Paid   100.00');
    expect(amounts(bill), [29900, 10100]);
  });

  test('"Tax details" above the items does not hide them', () {
    final bill = read('Corner Shop\nTax Details\nGST No 24AAAAA0000A1ZS\n'
        'Item   Qty   Taxable   Total\nNotebook   40.00\n'
        'Pencil box   60.00\nTotal   100.00');
    expect(bill.totalMinor, 10000);
    expect(amounts(bill), [4000, 6000]);
  });
}
