// Real invoices as the phone reads them out of the PDF (PDFium text), with
// the customer's name, address and phone taken out. Each layout once gave
// wrong lines: pack sizes read as prices, tax columns read as line totals,
// one-item bills with no lines, and a total without the handling fee.

import 'package:family_finance/models/bill_parser.dart';
import 'package:family_finance/models/bill_review.dart';
import 'package:flutter_test/flutter_test.dart';

ParsedBill read(String text) =>
    parseBillText(text, today: DateTime(2026, 12, 21));

int sum(ParsedBill bill) =>
    bill.items.fold<int>(0, (t, item) => t + item.amountMinor);

void main() {
  test('Zepto: the number, the name and the figures on separate lines', () {
    final bill = read('''
Seller Name: Drogheria Sellers Private Limited
GSTIN: 24AAJCD2242F1Z2
TAX INVOICE/BILL OF SUPPLY
Invoice No.: 260624D001562749
Date : 14-06-2026
SR
No
Item &
Description Unit
MRP/RSP
HSN Qty
Product
Rate
Disc. Taxable
Amt. CGST
Amt. Total
Amt.
1
Amul
Salted
Butter 1
pack (100
g)
60.00 04051000 1 57.14 18.76% 46.42 2.50% 2.50% 1.16 1.16
0.00%
+ 0.00
0.00 48.74
2
Amul
Cheese Spread
Yummy
Plain 1 pc
(200 g)
115.00 04063000 1 109.51 18.96% 88.75 2.50% 2.50% 2.22 2.22
0.00%
+ 0.00
0.00 93.19
3
Whisper Bindazzz Nights 16
XXL+
Sanitary
Pads 1 pack
(16 pcs)
370.00 96190010 1 369.99 47.32% 194.91 0.00% 0.00% 0.00 0.00
0.00%
+ 0.00
0.00 194.91
4
Amul
Processed
Cheese Block 1
pack (200
g)
129.00 04063000 1 122.85 18.48% 100.15 2.50% 2.50% 2.50 2.50
0.00%
+ 0.00
0.00 105.16
430.23 5.88 5.88 0.00 441.99
Item Total
Round off to
441.99
0.01
Invoice Value 442.00
accordance with Rule 31D of the CGST Rules, 2017
E-commerce Platform (FBO) Information - ZEPTO MARKETPLACE PRIVATE LIMITED
''');
    expect(bill.totalMinor, 44200);
    expect(bill.items.map((i) => i.amountMinor), [4874, 9319, 19491, 10516]);
    expect(bill.items[0].description, contains('Salted Butter'));
    expect(bill.items[1].description, contains('Cheese Spread'));
    expect(bill.items[2].description, contains('Whisper'));
    expect(bill.items[3].description, contains('Cheese Block'));
    expect(bill.merchant, 'Zepto');
  });

  test('Swiggy Instamart: totals without paise, and the handling fee', () {
    final bill = read('''
TAX INVOICE
Seller Name: Swiggy Retail Ltd
Seller GSTIN: 24AAYCS2027E1ZB
Invoice No: 261220IMSGJ29798 Place of Supply: Gujarat
Date of Invoice: 20-12-2026 Category: B2C
Sr
No
Description of Goods Quantity UQC
HSN
/SAC
Code
Taxable
Value
CGST% CGST SGST% SGST Cess% Cess
Total
Amount
(Rs.)
1.
4700BC Cheese &
Jalapeno Nachos, made in
Avocado Oil
1 NOS 21069099 33.33 32.38 0.95 2.5 0.02 2.5 0.02 0 0 0 1
2. Amul Probiotic Buttermilk 2 NOS 04039010 28.57 0 28.57 2.5 0.71 2.5 0.71 0 0 0 30
3. Amul Cheese Cubes 1 NOS 04063000 133.33 0 133.33 2.5 3.33 2.5 3.33 0 0 0 140
4.
Mango Premium Rajgira
Flour
1 NOS 11029090 103.81 11.43 92.38 2.5 2.31 2.5 2.31 0 0 0 97
Invoice Value 268
Handling Fee (Inclusive of GST) 11.99
279.99
ANNEXURE
Amount in words: Two Hundred Seventy Nine Rupees Ninety Nine Paise Only
''');
    expect(bill.totalMinor, 27999);
    expect(bill.items.map((i) => i.amountMinor), [100, 3000, 14000, 9700]);
    expect(bill.items[0].description, contains('Nachos'));
    expect(bill.items[1].description, 'Amul Probiotic Buttermilk');
    expect(bill.items[3].description, 'Mango Premium Rajgira Flour');
    expect(bill.merchant, 'Swiggy Instamart');
    expect(bill.categoryHint, 'Groceries');
  });

  test('Flipkart: one item is still a line', () {
    final bill = read('''
Order Date: 28-10-2026
Invoice Number # LIAAB5V270057817
Tax Invoice
Sold By: Shreyash Retail Private Limited ,
GSTIN - 24AAXCS0655F1Z4
Total items: 1
Product Title Qty Gross
Amount ₹
Discounts
/Coupons ₹
Taxable
Value ₹
SGST
/UTGST
₹
CGST
₹
Total ₹
Baby Diapers
FSN:
DPRF7THK72GGDXRU
HSN/SAC: 96190030
Pampers Premium Care
Pant Diapers - L
SGST/UTGST: 2.5 %
CGST: 2.5 %
1 872.00 -180.00 659.04 16.47 16.47 692.00
Handling Fee 1 30.00 -30.00 0.00 0.00 0.00 0.00
Total 1 902.00 -210.00 659.04 16.47 16.47 692.00
Grand Total ₹ 692.00
Returns Policy: At Flipkart we try to deliver perfectly each and every time.
''');
    expect(bill.totalMinor, 69200);
    expect(bill.items.length, 1);
    expect(bill.items.single.amountMinor, 69200);
    expect(bill.items.single.description, contains('Pampers Premium Care'));
    expect(bill.items.single.description, isNot(contains('FSN')));
    expect(bill.items.single.description, isNot(contains('DPRF')));
  });

  test('a shop bill the rules cannot read: right total, no made-up lines', () {
    final bill = read('''
Tax Invoice
SHREE RANCHHODRAY MASALA
MARKETING
GST No - 24AAJFS5410R1ZS
BILL NO : 2627/10/S-19619
BILL DATE : 21/12/2026 11:16:24 AM
ITEM_NAME HSN GST
%
RAT
E
AMOUN
T
Dhana Jeera
Powder 500 g
0909220
0
5 1 210 210.00
GRAND TOTALS 1 210.00
Total Qty : 1 Sub Total : 210.00
GRAND TOTAL - ₹ 210.00
Cash Amount: 0.00
Card Amount: 210.00
Customer Paid : 0
Balance Refund : 0
01. Only Packed Items will be exchanged with original
bill, within 7 days from bill date.
02. Item once sold will not be refunded.
''');
    expect(bill.totalMinor, 21000);
    expect(bill.items, isEmpty);
    expect(bill.merchant, 'Shree Ranchhodray Masala');
    expect(bill.categoryHint, 'Groceries');
  });

  test('pack sizes are never read as prices', () {
    // The old reading of the Zepto bill: ₹1, ₹16, ₹1 against a ₹442 bill.
    final bill = read('''
Invoice Value 442.00
Amul Salted Butter 1
Whisper Bindazzz Nights 16
Cheese Block 1
''');
    expect(bill.items, isEmpty);
  });

  group('lines read by the phone AI', () {
    test('are kept when they add up to the bill', () {
      final items = parseBillItemsAnswer('''
Here are the items:
1. Dhana Jeera Powder 500 g | 210.00
''', totalMinor: 21000);
      expect(items.single.description, 'Dhana Jeera Powder 500 g');
      expect(items.single.amountMinor, 21000);
    });

    test('leave out fees and totals', () {
      final items = parseBillItemsAnswer('''
Amul Butter | 48.74
Cheese Block | ₹105.16
Handling fee | 11.99
Total | 153.90
''', totalMinor: 15390);
      expect(items.map((i) => i.description), ['Amul Butter', 'Cheese Block']);
    });

    test('are thrown away when they do not fit the bill', () {
      expect(parseBillItemsAnswer('Butter | 1\nCheese | 1', totalMinor: 44200),
          isEmpty);
      expect(parseBillItemsAnswer('Gold chain | 90000', totalMinor: 44200),
          isEmpty);
    });

    test('the prompt carries the bill text and total', () {
      final prompt = billItemsPrompt('Dhana Jeera 210.00', totalMinor: 21000);
      expect(prompt, contains('name | amount'));
      expect(prompt, contains('210.00 rupees'));
      expect(prompt, contains('Dhana Jeera 210.00'));
    });
  });

  test('every line says where its category came from', () {
    expect(lineCategorySourceLabel(LineCategorySource.remembered), 'Remembered');
    expect(lineCategorySourceLabel(LineCategorySource.ai), 'Suggested by AI');
    expect(lineCategorySourceLabel(LineCategorySource.billReader),
        'From item name');
    expect(linesForAi([
      ReviewLine(
          description: 'Butter',
          amountMinor: 1,
          category: 'Groceries',
          source: LineCategorySource.billReader),
    ]), [0]);
  });
}
