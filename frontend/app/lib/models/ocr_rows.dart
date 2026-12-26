// Puts the text of a photographed bill back into the rows it was printed in.
//
// The text reader on the phone returns what it finds in blocks, and on a bill
// a block is usually a column: every product name, then every quantity, then
// every price. Read that way, no price sits beside its product. This rebuilds
// the rows from where each piece of text sits on the photo. Pure Dart, so it
// can be tested without a camera.

import 'dart:math' as math;

/// A piece of text found in a photo, and the box it occupies.
class OcrPiece {
  const OcrPiece(this.text, this.left, this.top, this.right, this.bottom);

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;

  double get centreY => (top + bottom) / 2;
  double get height => bottom - top;
}

/// The pieces joined into lines of text, top to bottom, each line read left
/// to right. Pieces in the same row are separated by a wide gap, which is how
/// the bill reader tells columns apart.
String rowsFromPieces(List<OcrPiece> pieces) {
  final usable = pieces
      .where((piece) => piece.text.trim().isNotEmpty && piece.height > 0)
      .toList()
    ..sort((a, b) => a.centreY.compareTo(b.centreY));
  if (usable.isEmpty) return '';

  final rows = <_Row>[];
  for (final piece in usable) {
    // The pieces arrive top to bottom, so only the last few rows can be the
    // one this piece belongs to. A photo taken at a slight angle tilts a
    // row, which is why it is not simply the very last one.
    _Row? best;
    var bestGap = double.infinity;
    for (var i = rows.length - 1; i >= 0 && i >= rows.length - 3; i--) {
      final row = rows[i];
      final gap = (piece.centreY - row.centreY).abs();
      // Within half a line's height counts as the same printed line.
      final limit = 0.5 * math.max(piece.height, row.height);
      if (gap <= limit && gap < bestGap) {
        best = row;
        bestGap = gap;
      }
    }
    if (best == null) {
      rows.add(_Row(piece));
    } else {
      best.add(piece);
    }
  }

  return rows.map((row) => row.text).join('\n');
}

/// Puts right what text recognition commonly gets wrong in amounts, so that
/// "1.308.16", "1,308,16" and "1,3O8. 16" all read as 1,308.16. Whether the
/// amounts are really right is checked afterwards by adding them up.
String tidyRecognisedAmounts(String text) => text
    .replaceAllMapped(RegExp(r'(?<=\d)[Oo](?=[\d.,])|(?<=[\d.,])[Oo](?=\d)'),
        (_) => '0')
    .replaceAllMapped(RegExp(r'(?<=[\d.,])[lI|](?=[\d.,])'), (_) => '1')
    .replaceAllMapped(RegExp(r'(\d) ?([.,]) ?(\d{2})(?![\d/.-])'),
        (m) => '${m[1]}${m[2]}${m[3]}')
    .replaceAllMapped(
        RegExp(r'(?<![\d.,])(\d{1,3})\.(\d{3})\.(\d{2})(?![\d.,])'),
        (m) => '${m[1]},${m[2]}.${m[3]}')
    .replaceAllMapped(
        RegExp(r'(?<![\d.,])(\d{1,3}(?:,\d{2,3})*),(\d{2})(?![\d,.])'),
        (m) => '${m[1]}.${m[2]}');

class _Row {
  _Row(OcrPiece first)
      : pieces = [first],
        centreY = first.centreY,
        height = first.height;

  final List<OcrPiece> pieces;
  double centreY;
  double height;

  void add(OcrPiece piece) {
    pieces.add(piece);
    // A running average, so one tall or tilted piece does not drag the row.
    centreY += (piece.centreY - centreY) / pieces.length;
    height = math.max(height, piece.height);
  }

  String get text {
    pieces.sort((a, b) => a.left.compareTo(b.left));
    return pieces.map((piece) => piece.text.trim()).join('   ');
  }
}
