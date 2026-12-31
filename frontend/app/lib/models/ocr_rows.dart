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
  const OcrPiece(this.text, this.left, this.top, this.right, this.bottom,
      {this.turn = 0, this.slope = 0});

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;

  /// Which way the text runs on the photo, in clockwise quarter turns from
  /// upright. See [quarterTurn].
  final int turn;

  /// How far the text drops for each step to the right once the photo is
  /// upright; negative when it climbs. See [textSlope].
  final double slope;

  double get centreY => (top + bottom) / 2;
  double get height => bottom - top;
}

/// How far text is turned on a photo when reading along it moves [dx] to the
/// right and [dy] down: 0 upright, 1 on its right side, 2 upside down, 3 on
/// its left side.
int quarterTurn(num dx, num dy) => dx.abs() >= dy.abs()
    ? (dx >= 0 ? 0 : 2)
    : (dy > 0 ? 1 : 3);

/// How much text leans, when reading along it moves [dx] to the right and [dy]
/// down on the photo, whichever way up the photo is.
double textSlope(num dx, num dy) {
  if (dx == 0 && dy == 0) return 0;
  return dx.abs() >= dy.abs() ? dy / dx : -dx / dy;
}

/// The pieces as they would sit had the bill been held straight. A bill is
/// often photographed leaning a little, and across a till roll two or three
/// degrees is a whole line: each price then sits level with the name above its
/// own. Long pieces show the lean best, so they count for more.
List<OcrPiece> levelPieces(List<OcrPiece> pieces) {
  final leaning = pieces.where((p) => p.right > p.left).toList()
    ..sort((a, b) => a.slope.compareTo(b.slope));
  final total = leaning.fold<double>(0, (t, p) => t + (p.right - p.left));
  var slope = 0.0;
  var passed = 0.0;
  for (final piece in leaning) {
    passed += piece.right - piece.left;
    if (passed >= total / 2) {
      slope = piece.slope;
      break;
    }
  }
  if (slope == 0) return pieces;
  return [
    for (final p in pieces) _levelled(p, slope),
  ];
}

OcrPiece _levelled(OcrPiece p, double slope) {
  final centre = p.centreY - slope * (p.left + p.right) / 2;
  // The box round a leaning line is taller than its letters.
  final height =
      math.max(p.height - slope.abs() * (p.right - p.left), p.height * 0.3);
  return OcrPiece(
      p.text, p.left, centre - height / 2, p.right, centre + height / 2);
}

/// The pieces as they would sit had the photo been taken upright. The phone
/// sometimes saves a photo sideways when it is held flat over a bill; the
/// words are still read, but every row then runs down the photo. The way most
/// of the text runs decides. An upright photo is returned as it is.
List<OcrPiece> uprightPieces(List<OcrPiece> pieces) {
  final votes = [0, 0, 0, 0];
  for (final piece in pieces) {
    votes[piece.turn % 4] += piece.text.trim().length;
  }
  var turn = 0;
  for (var i = 1; i < 4; i++) {
    if (votes[i] > votes[turn]) turn = i;
  }
  if (turn == 0) return pieces;
  return [
    for (final p in pieces)
      switch (turn) {
        1 => OcrPiece(p.text, p.top, -p.right, p.bottom, -p.left,
            slope: p.slope),
        2 => OcrPiece(p.text, -p.right, -p.bottom, -p.left, -p.top,
            slope: p.slope),
        _ => OcrPiece(p.text, -p.bottom, p.left, -p.top, p.right,
            slope: p.slope),
      },
  ];
}

/// The pieces joined into lines of text, top to bottom, each line read left
/// to right. Pieces in the same row are separated by a wide gap, which is how
/// the bill reader tells columns apart.
String rowsFromPieces(List<OcrPiece> pieces) {
  final usable = levelPieces(uprightPieces(pieces))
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

/// The same for a photographed bill, but more careful. A bill also has PIN
/// codes ("400001,27-Maharashtra"), numbered lines ("1. 24 Mantra Atta") and
/// pack sizes, so only what can hardly be anything but an amount is changed:
/// "288. 00" and "1,244 .00" have the gap closed.
String tidyRecognisedBill(String text) => text
    .replaceAllMapped(RegExp(r'(?<=\d)[Oo](?=[\d.,])|(?<=[\d.,])[Oo](?=\d)'),
        (_) => '0')
    .replaceAllMapped(
        RegExp(r'(?<![\d.,/-])(\d[\d,]*)(?: \. ?|\. )(\d{2})(?![\w.,/-])(?! ?[A-Za-z%])'),
        (m) => '${m[1]}.${m[2]}')
    .replaceAllMapped(
        RegExp(r'(?<![\d.,])(\d{1,3}(?:,\d{2,3})*,\d{3}),(\d{2})(?![\w,./-])'),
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
