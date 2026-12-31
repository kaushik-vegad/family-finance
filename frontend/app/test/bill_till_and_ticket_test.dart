// Two bills that were once read badly, and others printed like them.
//
// - A Zudio till roll whose left edge was cut off: "TOTAL AMOUNT" came out as
//   "OTAL AMOUNT", so the Mumbai PIN code (400001,27) became the total and the
//   cashier's number became a purchase.
// - A GSRTC bus ticket with no "total" label: the toll became the total.

import 'package:family_finance/models/bill_parser.dart';
import 'package:family_finance/models/ocr_rows.dart';
import 'package:flutter_test/flutter_test.dart';

ParsedBill read(String text) =>
    parseBillText(tidyRecognisedBill(text), today: DateTime(2026, 12, 31));

int sum(ParsedBill bill) =>
    bill.items.fold<int>(0, (t, item) => t + item.amountMinor);

const zudioTop = '''
ZUDIO
Trent Ltd.
Store Address
Zudio - Ellora Business Center, Vadodara
Ellora Business Center, Ellora Park
Subhanpra Road
Pin:390023, 24-GUJARAT, Ph No:1-53352354
Registered Office
Regd Office Bombay House
24 Homi Mody Street,
Mumbai - 400001.27-Maharashtra
CIN: L24240MH1952PLC008951
GSTIN NO :24AAACL1838J1ZM
Tax Invoice/Bill of Supply
OICE NO. :   Z000 100000001   30/12/2026   12:52
UNTER: 3   CASHIER:   172564
ST ID :   WALK-IN
ME :   WALK-IN
Price   Qty/Unit   Disc.Amt   NetAmt
ription / HSN-SAC / Taxable Value
GST@2.50%   SGST@2.50%
''';

const zudioRows = '''
83840004   149.00   1 PC   0.00   149.00
JR BOYS TOPS CORE /61091000/   141.90
71584003   149.00   1 PC   0.00   149.00
JR BOYS TOPS SHIRTS BASI/ 62052090 /   141.90
73957003   149.00   1 PC   0.00   149.00
JR BOYS TOPS CORE/81091000/   141.90
75298005   499.00   1 PC   0.00   499.00
TERN URBAN BOTTOM PANTS / 62046990 /475.24
77406003   149.00   1 PC   0.00   149.00
i JR BOYS TOPS CORE /61091000 /   141.90
63479006   149.00   1 PC   0.00   149.00
TERN DENIM T-SHIRT TABLE/61099090 /   141.90
''';

const zudioEnd = '''
tal Invoice Amount   1,244.00
Tender Detail
REDIT CARD   ************1234   INR   1,244.00
OTAL AMOUNT   1,244.00
OF ITEMS :   6
AL QTY :   6.000
ll Offers are subject to applicable T&C.
''';

// The dots of a ticket printer sit wide apart, so amounts can come with a
// space in them.
const busTicket = '''
WlidomaB
G. S. R. T. C.
HALOL DEPOT
No:00000001   29/11/26   17:20:08
EXPRESS   HLL000001   10001
** PASSENGER TICKET **
RANIP BUS P -- BARODA
TOT. DISTANCE: 124. 0 KMs
TOLL: 14.0   INS: 0.0   HR: 0.0
FULL : 2 x   144. 0 = ₹   288. 00
₹ 288. 00
GJ-00-XX-0000 001   DRIVER:   10000
S/N:SAMPLE0000000001   V2.3
NOT TRANSFERABLE
HAPPY JOURNEY
''';

void main() {
  group('Zudio till roll with its left edge cut off', () {
    test('finds what was paid, not the PIN code of the head office', () {
      final bill = read('$zudioTop$zudioRows$zudioEnd');
      expect(bill.totalMinor, 124400);
      expect(bill.totalIsGuess, isFalse);
      expect(bill.candidatesMinor.contains(40000127), isFalse);
      expect(bill.date, DateTime(2026, 12, 30));
      expect(bill.merchant, 'Zudio');
      expect(bill.categoryHint, 'Clothing');
    });

    test('reads each item at the price paid, not its value before tax', () {
      final bill = read('$zudioTop$zudioRows$zudioEnd');
      expect(bill.items.map((i) => i.amountMinor).toList(),
          [14900, 14900, 14900, 49900, 14900, 14900]);
      expect(sum(bill), bill.totalMinor);
      expect(bill.items[3].description, 'TERN URBAN BOTTOM PANTS');
      expect(bill.items[4].description, 'JR BOYS TOPS CORE');
      expect(bill.items.first.hsn, '61091000');
    });

    test('the cashier and the card are never purchases', () {
      // The rows above the names were not read, only the names.
      final names = zudioRows
          .split('\n')
          .where((line) => line.contains('/'))
          .join('\n');
      final bill = read('$zudioTop$names\n$zudioEnd');
      expect(bill.totalMinor, 124400);
      for (final item in bill.items) {
        expect(item.description.contains('CASHIER'), isFalse);
        expect(item.description.contains('CARD'), isFalse);
      }
    });

    test('with no total read at all, an address is still not money', () {
      final bill = read(zudioTop);
      expect(bill.totalMinor, isNull);
      expect(bill.items, isEmpty);
    });
  });

  group('bus ticket', () {
    test('finds the fare, not the toll or the version number', () {
      final bill = read(busTicket);
      expect(bill.totalMinor, 28800);
      expect(bill.candidatesMinor.contains(1400), isFalse);
      expect(bill.candidatesMinor.contains(230), isFalse);
      expect(bill.date, DateTime(2026, 11, 29));
      expect(bill.merchant, 'GSRTC');
      expect(bill.categoryHint, 'Public Transport');
      expect(bill.items, isEmpty);
    });

    test('adds up full and half fares', () {
      final bill = read('''
CITY BUS DEPOT
PASSENGER TICKET
FULL : 2 x 144.0 = 288.00
HALF : 1 x 72.0 = 72.00
''');
      expect(bill.totalMinor, 36000);
    });

    test('a rupee sign misread as a digit does not change the fare', () {
      final bill = read('PASSENGER TICKET\nFULL : 2 x 144.0 = 7288.00');
      expect(bill.totalMinor, 28800);
    });

    test('asks for the amount when only the toll could be read', () {
      final bill = read('HALOL DEPOT\nPASSENGER TICKET\nTOLL: 14.0\nV2.3');
      expect(bill.totalMinor, isNull);
    });
  });

  group('bills printed in other ways', () {
    test('a toll plaza receipt is still a bill', () {
      expect(read('TOLL PLAZA VADODARA\nToll Fee 85.00').totalMinor, 8500);
    });

    test('a birthday card can be bought', () {
      final bill = read('Gift Shop\nBirthday card 50.00\nPen 20.00\nTotal 70.00');
      expect(bill.items.length, 2);
    });

    test('tax and the table number are not dishes', () {
      final bill = read('''
HOTEL KALYAN
Table No 5
Paneer Tikka   1   280.00
Butter Naan   4   320.00
CGST 2.5%   15.00
SGST 2.5%   15.00
Grand Total   630.00
''');
      expect(bill.totalMinor, 63000);
      expect(bill.items.map((i) => i.amountMinor).toList(), [28000, 32000]);
    });

    test('a few rows out of many do not stand for the whole bill', () {
      final bill = read('''
Fashion Hub
8901234567   400.00   1 PC   0.00   400.00
MENS SHIRT / 62052000 / 380.95
8901234777   199.00   1 PC   0.00   199.00
SOCKS PACK / 61159500 / 189.52
Total   1,500.00
''');
      expect(bill.totalMinor, 150000);
      expect(bill.items, isEmpty);
    });

    test('lines that do not come to a guessed total are not used', () {
      final bill = read('Some Shop\nItem one 10.00\nItem two 15.00\n900.00');
      expect(bill.totalIsGuess, isTrue);
      expect(bill.items, isEmpty);
    });
  });

  test('gaps the photo reader leaves inside an amount are closed', () {
    expect(tidyRecognisedBill('₹ 288. 00'), '₹ 288.00');
    expect(tidyRecognisedBill('1,244 .00'), '1,244.00');
    expect(tidyRecognisedBill('1,308,16'), '1,308.16');
    // Right already, or not an amount: left alone.
    for (final fine in [
      '1. 24 Mantra Atta', '2. 50 g pack', '400001,27-Maharashtra', //
      '29/11/26', '05. 12. 2026', '1,00,000', 'Qty 10,20', '5.250 g',
    ]) {
      expect(tidyRecognisedBill(fine), fine);
    }
  });
}
