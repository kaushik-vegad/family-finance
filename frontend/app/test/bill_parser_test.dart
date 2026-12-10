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
}
