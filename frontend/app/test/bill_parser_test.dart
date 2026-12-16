import 'package:family_finance/models/bill_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final today = DateTime(2026, 12, 10);

  ParsedBill read(String text) => parseBillText(text, today: today);

  group('supermarket bill (DMart)', () {
    const text = '''
Avenue Supermarts Ltd
DMart Whitefield
GSTIN: 29AABCA1234F1Z5
Tax Invoice
Bill No: 12345   Date: 07/12/2026
Rice 5kg           450.00
Milk               56.00
SUB TOTAL          506.00
CGST               12.65
SGST               12.65
Round Off          -0.30
Total Qty 2
Net Payable        531.00
''';

    test('finds the total, date, shop and category', () {
      final bill = read(text);
      expect(bill.totalMinor, 53100);
      expect(bill.totalIsGuess, isFalse);
      expect(bill.date, DateTime(2026, 12, 7));
      expect(bill.merchant, 'DMart');
      expect(bill.categoryHint, 'Groceries');
    });

    test('the total is listed first among the candidates', () {
      final bill = read(text);
      expect(bill.candidatesMinor.first, 53100);
      expect(bill.candidatesMinor, contains(50600));
    });
  });

  group('delivery apps', () {
    test('Swiggy: grand total, not the item total', () {
      final bill = read('''
Swiggy
Order ID: 123456789012
Ordered on 5 Dec 2026, 8:15 PM
Item Total ₹ 300.00
Delivery Fee ₹ 30.00
Taxes ₹ 15.00
Grand Total ₹ 345.00
''');
      expect(bill.totalMinor, 34500);
      expect(bill.date, DateTime(2026, 12, 5));
      expect(bill.merchant, 'Swiggy');
      expect(bill.categoryHint, 'Food Delivery');
    });

    test('Zepto: label and amount on separate lines', () {
      final bill = read('''
Zepto
Bill details
Item total
₹ 520
Handling fee
₹ 5
To Pay
₹ 525
''');
      expect(bill.totalMinor, 52500);
      expect(bill.merchant, 'Zepto');
      expect(bill.categoryHint, 'Groceries');
    });

    test('Instamart beats Swiggy', () {
      final bill = read('Swiggy Instamart\nGrand Total 100.00');
      expect(bill.merchant, 'Swiggy Instamart');
      expect(bill.categoryHint, 'Groceries');
    });
  });

  group('online shopping invoice (Amazon)', () {
    test('uses the TOTAL line and the invoice date', () {
      final bill = read('''
Amazon.in
Tax Invoice/Bill of Supply/Cash Memo
Order Date: 03.12.2026
Invoice Date: 03.12.2026
Sub Total ₹ 1,100.00
TOTAL: ₹ 1,299.00
Amount in Words: One Thousand Two Hundred
''');
      expect(bill.totalMinor, 129900);
      expect(bill.date, DateTime(2026, 12, 3));
      expect(bill.merchant, 'Amazon');
      expect(bill.categoryHint, 'Shopping');
    });
  });

  group('movie ticket', () {
    test('takes the booking date, not the show date', () {
      final bill = read('''
BookMyShow
Your tickets are confirmed
Movie: Some Film
Show date: 20 Dec 2026  7:30 PM
Booking date 10 Dec 2026
Amount Paid Rs. 640.00
''');
      expect(bill.totalMinor, 64000);
      expect(bill.date, DateTime(2026, 12, 10));
      expect(bill.merchant, 'BookMyShow');
      expect(bill.categoryHint, 'Entertainment');
    });
  });

  group('restaurant bill', () {
    test('plain Total after taxes; name from the first line', () {
      final bill = read('''
HOTEL SAGAR
Restaurant & Bar
Table No: 4   KOT: 112
Date: 08-12-2026
Paneer Tikka 1 220.00
Butter Naan 2 80.00
Sub Total 300.00
CGST 2.5% 7.50
SGST 2.5% 7.50
Total 315.00
''');
      expect(bill.totalMinor, 31500);
      expect(bill.date, DateTime(2026, 12, 8));
      expect(bill.merchant, 'Hotel Sagar');
      expect(bill.categoryHint, 'Food & Dining');
    });
  });

  group('gold bill', () {
    const text = '''
TANISHQ
Tanishq Jewellery Pvt Ltd
Invoice Date 01/12/2026
Gold Ornament 22K
Gross Wt 6.120 g
Net Wt 5.250 g
Gold Rate 7,200.00 per g
Making Charges 3,000.00
GST 3% 1,200.00
Net Amount 41,500.00
''';

    test('finds the net amount and keeps purity and weight as notes', () {
      final bill = read(text);
      expect(bill.totalMinor, 4150000);
      expect(bill.date, DateTime(2026, 12, 1));
      expect(bill.merchant, 'Tanishq');
      expect(bill.notes, ['22K', 'Gross wt 6.120 g', 'Net wt 5.250 g']);
    });

    test('the description carries the notes', () {
      expect(read(text).suggestedDescription,
          'Tanishq – 22K, Gross wt 6.120 g, Net wt 5.250 g');
    });
  });

  group('totals', () {
    test('a stronger label beats an earlier or bigger plain total', () {
      final bill = read('Total 999.00\nGrand Total 500.00');
      expect(bill.totalMinor, 50000);
    });

    test('the last of equal labels wins', () {
      final bill = read('Total 100.00\nTotal 250.00');
      expect(bill.totalMinor, 25000);
    });

    test('a tax rate is not an amount', () {
      final bill = read('Grand Total 1,180.00 (18%)');
      expect(bill.totalMinor, 118000);
    });

    test('rupee sign stuck to the number', () {
      expect(read('Grand Total ₹1,299').totalMinor, 129900);
      expect(read('Grand Total Rs.250.50').totalMinor, 25050);
    });

    test('Indian digit grouping', () {
      expect(read('Net Amount 12,34,567.00').totalMinor, 123456700);
    });

    test('without a total label the biggest amount with paise is a guess', () {
      final bill = read('Some Shop\nItem A 10.00\nItem B 250.50');
      expect(bill.totalMinor, 25050);
      expect(bill.totalIsGuess, isTrue);
      expect(bill.candidatesMinor, [25050, 1000]);
    });

    test('nothing to find gives no total', () {
      final bill = read('Thank you, visit again');
      expect(bill.totalMinor, isNull);
      expect(bill.candidatesMinor, isEmpty);
    });

    test('a weight with three decimals is not money', () {
      final bill = read('Net Wt 5.250 g\nTotal 100.00');
      expect(bill.totalMinor, 10000);
    });

    test('a zero amount due is ignored', () {
      final bill = read('Amount Due 0.00\nGrand Total 80.00');
      expect(bill.totalMinor, 8000);
    });
  });

  group('dates', () {
    test('month first is accepted when the day cannot be first', () {
      final bill = parseBillText('Date: 12/25/2026', today: DateTime(2026, 12, 30));
      expect(bill.date, DateTime(2026, 12, 25));
    });

    test('a date in the future is ignored', () {
      expect(read('Date: 15/03/2030').date, isNull);
    });

    test('a due date is not the bill date', () {
      expect(read('Due date: 05/12/2026').date, isNull);
    });

    test('ordinal day and month name', () {
      expect(read('Invoice date 12th Nov 2026').date, DateTime(2026, 11, 12));
    });

    test('a date alone on its line follows the label above', () {
      final bill = read('Valid till\n09/12/2026\nOrder date\n02/12/2026');
      expect(bill.date, DateTime(2026, 12, 2));
    });
  });

  group('invoice details', () {
    // A tax invoice as a PDF reader lays it out: the product name wraps over
    // several lines around its numbered row.
    const invoice = '''
Tax Invoice
Seller Name: Hridya 1 Trade Enterprise Private Limited
Shop no 4, Gotri Road, Vadodara, Gujarat 390023, India
GSTIN: 24AAHCH5982N1ZY
Invoice No. 2612240030383411
Order No. PMRLRVADH05336A
Invoice Date: 09-12-2026
SR Description MRP/RSP HSN Qty Taxable CGST SGST Amount
      Amul Gold
      Full Cream
      Fresh Milk
  1              37.00   04012000   3   111.00  0.00%  0.00%   111.00
       Pouch 500
          ml
       Maggi
     Masala-ae-
       Magic
  2     Sabzi    60.00   21039040   1    57.14  2.50%  2.50%    60.00
Item Total 344.00
Handling Fee 10.00
CGST 1.43
S/UT GST 1.43
Invoice Value 354.00
''';

    test('reads the shop, the invoice number and the GST', () {
      final bill = read(invoice);
      expect(bill.sellerName, 'Hridya 1 Trade Enterprise Private Limited');
      expect(bill.invoiceNumber, '2612240030383411');
      expect(bill.gstin, '24AAHCH5982N1ZY');
      expect(bill.date, DateTime(2026, 12, 9));
      // CGST plus state GST.
      expect(bill.taxMinor, 286);
    });

    test('reads the lines and what each one cost', () {
      final bill = read(invoice);
      expect(bill.items.length, 2);
      expect(bill.items.first.amountMinor, 11100);
      expect(bill.items.first.hsn, '04012000');
      expect(bill.items.first.description, contains('Amul Gold'));
      expect(bill.items[1].amountMinor, 6000);
      expect(bill.items[1].description, contains('Maggi'));
      // The shop's own address is never taken for a product.
      expect(bill.items.first.description, isNot(contains('Vadodara')));
    });

    test('reads a plain shop bill with one item to a line', () {
      final bill = read('''
Corner Store
Milk 1L            62.00
Brown bread        45.00
Bananas x6         38.50
Total             145.50
''');
      expect(bill.totalMinor, 14550);
      expect(bill.items.length, 3);
      expect(bill.items.map((item) => item.amountMinor),
          containsAll(<int>[6200, 4500, 3850]));
      expect(bill.items.last.quantity, 6);
    });

    test('leaves the lines empty when the bill has no table', () {
      final bill = read('Chai stall\nTotal 40.00');
      expect(bill.items, isEmpty);
      expect(bill.invoiceNumber, isNull);
    });
  });


  group('bills that must not be misread', () {
    // A supermarket till: the tax code first, then the name, then quantity,
    // rate and what the line came to. The "1)" and "2)" lines group the
    // items by tax rate and are not purchases.
    const dmart = '''
DMart
AVENUE SUPERMARTS LTD.
GSTIN : 24AACCA8432H1ZW
TAX INVOICE
Bill No : 391312003-003903  Bill Dt : 10/12/2026
HSN    Particulars        Qty/Kg  N/Rate   Value
  1) CGST @ 2.50%, SGST @ 2.50%
732393 SL SP PURI DABBA 7      2    99.00   198.00
732393 SL SINGLE LUNCH-ncs     1   129.00   129.00
732393 SL PURI DABBA NO 6      1    69.00    69.00
732393 SL LASER SMALL DABB     2    85.00   170.00
  2) CGST @ 9.00%, SGST @ 9.00%
330790 BABY FUN 80 W-80nos     1    99.50    99.50
Items: 5   Qty: 7      665.50
T:   623.36   21.07   21.07   ....   665.50
Card Payment : 665.50
''';

    test('reads a till receipt line by line', () {
      final bill = read(dmart);
      expect(bill.totalMinor, 66550);
      expect(bill.items.length, 5);
      expect(bill.items.first.description, contains('PURI DABBA'));
      expect(bill.items.first.amountMinor, 19800);
      expect(bill.items.last.amountMinor, 9950);
      // The lines come to the printed item total.
      expect(
          bill.items.fold<int>(0, (sum, item) => sum + item.amountMinor),
          66550);
    });

    test('reads the GST from the breakup, not from a rate', () {
      // 21.07 + 21.07, not the 2.50 of "CGST @ 2.50%".
      expect(read(dmart).taxMinor, 4214);
    });

    test('ignores postcodes and rule numbers in an address', () {
      final bill = read('''
Tax Invoice
Invoice Value 354.00
First Floor, 773, Sarjapur Main Road, Bangalore, Karnataka 560103, India
in accordance with Rule 31D of the CGST Rules 2017
''');
      // Nothing here was bought, and none of those numbers is money.
      expect(bill.items, isEmpty);
      expect(bill.taxMinor, isNull);
    });

    test('drops the lines when they come to far more than the bill', () {
      final bill = read('''
Total 100.00
1  Something  5,60,103.00
2  Another    3,91,101.00
''');
      expect(bill.items, isEmpty);
    });

    test('puts a line under a category of its own when the words say so', () {
      final bill = read('''
Total 500.00
1  Petrol fuel filling   300.00
2  Paracetamol tablets   200.00
''');
      expect(bill.items.length, 2);
      expect(bill.items.first.category, 'Fuel');
      expect(bill.items.last.category, 'Medicines');
    });
  });

}
