// A Reliance Smart Bazaar bill photographed leaning a little. Each price had
// risen a whole line by the right edge, so the table of taxes at the bottom
// was read as a product for 439.45 and its value before tax, 810.17, as the
// total. What was paid is 853.17.

import 'package:family_finance/models/bill_parser.dart';
import 'package:family_finance/models/ocr_rows.dart';
import 'package:flutter_test/flutter_test.dart';

final today = DateTime(2026, 12, 31);

// The rows of the bill, as (left edge, text) for each piece.
const rows = <List<(double, String)>>[
  [(135, 'SMART BAZAAR')],
  [(120, 'Reliance Retail Limited')],
  [(110, 'Howrah Avani Riverside Mall')],
  [(112, 'HOWRAH.West Bengal - 711102')],
  [(70, 'Customer care: 18008910001 / 18001027382')],
  [(130, 'GSTIN- 19AABCR0000E1ZM')],
  [(36, 'You have saved Rs. 268.83')],
  [(170, 'TAX INVOICE')],
  [(26, 'Date:17/10/2023 12:53:41'), (310, 'Bill No:20')],
  [(26, 'Store:FRBS'), (117, 'Cashier :10000001'), (300, 'Pos No:R126')],
  [(26, 'HSN Code'), (98, 'Item Description'), (222, 'Net Price'), (296, 'Qty'), (347, 'Value')],
  [(28, '1) CGST @ 0.00% SGST @ 0.00%')],
  [(28, '07101000'), (241, '150.00'), (311, '1'), (343, '150.00')],
  [(28, 'BEST FARM FROZEN GREEN PEAS 1 kg')],
  [(28, '07129020'), (246, '94.05'), (312, '1'), (350, '94.05')],
  [(28, 'SNAPIN GARLIC POWDER 40 g BTL')],
  [(26, '2) CGST @ 2.50% SGST @ 2.50%')],
  [(26, '09109990'), (246, '66.30'), (313, '1'), (351, '66.30')],
  [(26, 'JK AMCHUR POWDER 100 g CBD')],
  [(26, '09101210'), (247, '66.30'), (314, '1'), (352, '66.30')],
  [(26, 'JK DRY GINGER POWDER 100g PP')],
  [(26, '09042211'), (240, '117.80'), (314, '1'), (346, '117.80')],
  [(26, 'EVEREST CHILLI KASMIRILAL POWDER100GMCBD')],
  [(26, '09083210'), (242, '189.05'), (313, '1'), (345, '189.05')],
  [(26, 'SNAPIN CARDAMOM POWDER 45 g BTL')],
  [(26, '3) CGST @ 6.00% SGST @ 6.00%')],
  [(26, '21031000'), (247, '30.00'), (315, '1'), (352, '30.00')],
  [(26, 'INCHI SOY SAUCE 210g BTL')],
  [(26, '21039020'), (247, '54.00'), (315, '1'), (352, '54.00')],
  [(26, 'CHINGS RED CHILLI SAUCE 200 g BTL')],
  [(26, '4) CGST @ 9.00% SGST @ 9.00%')],
  [(26, '22090010'), (248, '36.67'), (315, '1'), (352, '36.67')],
  [(26, 'AWSOYUM PLAIN VINEGAR 190 g BTL')],
  [(28, '39241090'), (250, '49.00'), (318, '1'), (354, '49.00')],
  [(28, 'EVEREST GREEN PLASTIC LEMON SQUEEZER')],
  [(30, 'Items:10'), (292, 'Qty:10'), (350, '853.17')],
  [(31, 'Total Amount Paid'), (351, '853.17')],
  [(31, 'PAYTM NEW x-0000-1000000000001'), (352, '853.17')],
  [(33, '(AMOUNT INCLUSIVE OF APPLICABLE TAXES)')],
  ...taxTable,
  [(36, 'ROne Card No.:700XXXX000 ROne Bal(Amount) :7.03')],
  [(28, 'Thank You for Shopping with us')],
];

const taxTable = <List<(double, String)>>[
  [(66, '-------GST Breakup Details-------Amount (INR)')],
  [(35, 'GST'), (88, 'Taxable'), (170, 'CGST'), (235, 'SGST'), (301, 'CESS'), (357, 'Total')],
  [(35, 'IND'), (92, 'Amount'), (350, 'Amount')],
  [(39, '1'), (96, '244.05'), (173, '0.00'), (237, '0.00'), (301, '0.00'), (353, '244.05')],
  [(38, '2'), (96, '418.53'), (168, '10.46'), (232, '10.46'), (301, '0.00'), (353, '439.45')],
  [(38, '3'), (102, '75.00'), (173, '4.50'), (237, '4.50'), (301, '0.00'), (359, '84.00')],
  [(38, '4'), (102, '72.59'), (173, '6.54'), (237, '6.54'), (301, '0.00'), (359, '85.67')],
  [(38, 'Total'), (96, '810.17'), (167, '21.50'), (231, '21.50'), (302, '0.00'), (354, '853.17')],
];

/// The pieces as the phone finds them on a photo leaning by [lean]: 18 from
/// one row to the next, and a box round each that grows with the lean.
List<OcrPiece> photo(double lean) {
  final pieces = <OcrPiece>[];
  for (var i = 0; i < rows.length; i++) {
    for (final (left, text) in rows[i]) {
      final width = text.length * 7.0;
      final height = 13 + width * lean.abs();
      final centre = 100 + i * 18 + (left + width / 2) * lean;
      pieces.add(OcrPiece(text, left, centre - height / 2, left + width,
          centre + height / 2,
          slope: lean));
    }
  }
  return pieces;
}

ParsedBill read(double lean) =>
    parseBillText(tidyRecognisedBill(rowsFromPieces(photo(lean))),
        today: today);

void main() {
  for (final lean in [0.0, -0.045, 0.045, -0.09, 0.09]) {
    test('reads the whole bill when it leans by $lean', () {
      final bill = read(lean);
      expect(bill.totalMinor, 85317);
      expect(bill.totalIsGuess, isFalse);
      expect(bill.items.map((i) => i.amountMinor).toList(),
          [15000, 9405, 6630, 6630, 11780, 18905, 3000, 5400, 3667, 4900]);
      expect(bill.items.first.description, 'BEST FARM FROZEN GREEN PEAS 1 kg');
      expect(bill.items.first.hsn, '07101000');
      expect(bill.items.last.description, 'EVEREST GREEN PLASTIC LEMON SQUEEZER');
      expect(bill.merchant, 'Smart Bazaar');
      expect(bill.categoryHint, 'Groceries');
      expect(bill.date, DateTime(2023, 10, 17));
    });
  }

  test('the lean is the same however the photo is turned', () {
    expect(textSlope(100, -5), -0.05);
    expect(textSlope(-100, 5), -0.05);
    expect(textSlope(5, 100), -0.05);
    expect(textSlope(-5, -100), -0.05);
    expect(textSlope(0, 0), 0);
  });

  group('the table of taxes', () {
    // The photo as it was read before: rows mixed, headings misread.
    const mixed = '''
SMART BAZAAR
Date:17/10/2023 12:53:41
PAYTM NEW x-0000-1000000000001
853.17
BST IND   Taxable   CaST   SEST   CESS   Total Amount
1   244.05   0.00   0.00   439.45
2   418.53   10.46   10.46   84.00
Total   810.17
21.50   21.50   0.00   853.17
''';

    test('gives no products, and its value before tax is not the total', () {
      final bill = parseBillText(mixed, today: today);
      expect(bill.totalMinor, 85317);
      expect(bill.items, isEmpty);
    });

    test('gives the total when its last row adds up', () {
      final bill = parseBillText(
          'Smart Bazaar\nGST Breakup Details\n'
          'Total   810.17   21.50   21.50   0.00   853.17',
          today: today);
      expect(bill.totalMinor, 85317);
      expect(bill.totalIsGuess, isFalse);
    });

    test('is not a fare breakup, nor the heading of an invoice', () {
      final ride = parseBillText(
          'City Cabs\nFare breakup\nRide 180.00\nToll 20.00\nTotal 200.00',
          today: today);
      expect(ride.totalMinor, 20000);
      final invoice = parseBillText(
          'My Shop\nItem Qty Taxable CGST SGST CESS Total\n'
          'Notebook   40.00\nPencil box   60.00\nTotal   100.00',
          today: today);
      expect(invoice.totalMinor, 10000);
      expect(invoice.items.length, 2);
    });
  });
}
