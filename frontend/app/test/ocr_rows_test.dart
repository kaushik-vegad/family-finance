import 'package:family_finance/models/bill_parser.dart';
import 'package:family_finance/models/ocr_rows.dart';
import 'package:flutter_test/flutter_test.dart';

/// A line of text at a given spot, the way the phone's reader reports it.
OcrPiece at(String text, double x, double y, {double width = 60}) =>
    OcrPiece(text, x, y, x + width, y + 20);

void main() {
  test('amounts that text recognition gets slightly wrong', () {
    expect(tidyRecognisedAmounts('1.308.16'), '1,308.16');
    expect(tidyRecognisedAmounts('1,308,16'), '1,308.16');
    expect(tidyRecognisedAmounts('1,308. 16'), '1,308.16');
    expect(tidyRecognisedAmounts('1,3O8.l6'), '1,308.16');
    // Right already: left alone.
    for (final fine in [
      '1,308.16', '4,08,404.90', '5,00,000', '05/01/2026', '05.01.2026', //
      '05-Jan-2026', '18.00%', 'Loan of 12 months',
    ]) {
      expect(tidyRecognisedAmounts(fine), fine);
    }
  });

  group('rebuilding rows from a photo', () {
    test('puts a product and its price back on one line', () {
      // Handed over a column at a time, as the reader does: the names first,
      // then the prices.
      final text = rowsFromPieces([
        at('Milk 1L', 0, 0),
        at('Brown bread', 0, 30),
        at('62.00', 300, 0),
        at('45.00', 300, 30),
      ]);
      expect(text, 'Milk 1L   62.00\nBrown bread   45.00');
    });

    test('keeps a row together when the photo is slightly tilted', () {
      final text = rowsFromPieces([
        at('Milk 1L', 0, 0),
        // A few pixels lower at the right-hand end of the same printed line.
        at('62.00', 300, 6),
        at('Brown bread', 0, 30),
        at('45.00', 300, 36),
      ]);
      expect(text.split('\n'), ['Milk 1L   62.00', 'Brown bread   45.00']);
    });

    test('ignores empty pieces', () {
      expect(rowsFromPieces([at('  ', 0, 0)]), '');
      expect(rowsFromPieces(const []), '');
    });
  });

  group('the DMart receipt, read from a photo', () {
    // Every printed row of the receipt, with the column each piece sits in.
    // y is the row, x the column.
    const rows = <List<(String, double)>>[
      [('AVENUE SUPERMARTS LTD.', 50)],
      [('GSTIN : 24AACCA8432H1ZW', 50)],
      [('TAX INVOICE', 100)],
      [('Bill No : 391312003-003903', 0), ('Bill Dt : 10/12/2026(12:00PM)', 260)],
      [('HSN', 0), ('Particulars', 60), ('Qty/Kg', 260), ('N/Rate', 330), ('Value', 420)],
      [('1) CGST @ 2.50%, SGST @ 2.50%', 30)],
      [('732393 SL SP PURI DABBA 7', 0), ('2', 270), ('99.00', 330), ('198.00', 420)],
      [('732393 SL SINGLE LUNCH-ncs', 0), ('1', 270), ('129.00', 330), ('129.00', 420)],
      [('732393 SL PURI DABBA NO 6', 0), ('1', 270), ('69.00', 330), ('69.00', 420)],
      [('732393 SL LASER SMALL DABB', 0), ('2', 270), ('85.00', 330), ('170.00', 420)],
      [('2) CGST @ 9.00%, SGST @ 9.00%', 30)],
      [('330790 BABY FUN 80 W-80nos', 0), ('1', 270), ('99.50', 330), ('99.50', 420)],
      [('Items: 5', 0), ('Qty:', 160), ('7', 260), ('665.50', 420)],
      [('GST IND', 0), ('Taxable Amount', 60), ('CGST', 170), ('SGST', 240), ('CESS', 310), ('Total Amount', 400)],
      [('1', 10), ('539.04', 70), ('13.48', 170), ('13.48', 240), ('....', 310), ('566.00', 410)],
      [('2', 10), ('84.32', 70), ('7.59', 170), ('7.59', 240), ('....', 310), ('99.50', 410)],
      [('T:', 0), ('623.36', 70), ('21.07', 170), ('21.07', 240), ('....', 310), ('665.50', 410)],
      [('Amount Received From Customer', 60)],
      [('Card Payment :', 120), ('665.50 /-', 330)],
      [('Saved Rs. 498.50/- On MRP', 60)],
    ];

    // The phone's reader hands these over a column at a time: everything at
    // the left edge first, then the next column across, and so on.
    List<OcrPiece> asTheReaderGivesThem() {
      final pieces = <(double, OcrPiece)>[];
      for (var r = 0; r < rows.length; r++) {
        for (final (text, x) in rows[r]) {
          pieces.add((x, at(text, x, r * 30.0)));
        }
      }
      pieces.sort((a, b) => a.$1.compareTo(b.$1));
      return [for (final (_, piece) in pieces) piece];
    }

    ParsedBill read() => parseBillText(
          rowsFromPieces(asTheReaderGivesThem()),
          today: DateTime(2026, 12, 16),
        );

    // The same receipt on a photo the phone saved turned clockwise.
    OcrPiece turned(OcrPiece p, int turn) => switch (turn) {
          1 => OcrPiece(p.text, 900 - p.bottom, p.left, 900 - p.top, p.right,
              turn: 1),
          2 => OcrPiece(p.text, 600 - p.right, 900 - p.bottom, 600 - p.left,
              900 - p.top, turn: 2),
          _ => OcrPiece(p.text, p.top, 600 - p.right, p.bottom, 600 - p.left,
              turn: 3),
        };

    for (final turn in [1, 2, 3]) {
      test('reads the same when the photo is turned $turn times', () {
        final upright = asTheReaderGivesThem();
        expect(rowsFromPieces([for (final p in upright) turned(p, turn)]),
            rowsFromPieces(upright));
      });
    }

    test('a few turned words do not turn an upright bill', () {
      final upright = asTheReaderGivesThem();
      expect(uprightPieces([...upright, const OcrPiece('MRP', 0, 0, 9, 40, turn: 1)]).first,
          same(upright.first));
    });

    test('which way the text runs', () {
      expect(quarterTurn(100, 8), 0);
      expect(quarterTurn(-6, 90), 1);
      expect(quarterTurn(-100, 5), 2);
      expect(quarterTurn(4, -90), 3);
    });

    test('finds what was paid, not a sub-total from the tax table', () {
      expect(read().totalMinor, 66550);
    });

    test('reads all five lines with their prices', () {
      final bill = read();
      expect(bill.items.map((item) => item.amountMinor).toList(),
          [19800, 12900, 6900, 17000, 9950]);
      expect(bill.items.first.description, 'SL SP PURI DABBA');
      expect(bill.items.first.hsn, '732393');
    });

    test('takes the GST from the totals row of the breakup', () {
      expect(read().taxMinor, 4214);
    });

    test('puts the containers under Shopping', () {
      expect(read().items.first.category, 'Shopping');
    });
  });
}
