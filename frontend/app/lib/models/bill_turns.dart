// A second look at a bill photo that gave no total: the same photo, turned.
// The phone sometimes saves a photo sideways or upside down, and then the
// text reader finds little in it. Pure Dart, so it can be tested.

import 'bill_parser.dart';

/// [first] when it has a total. Otherwise the photo is read again on its
/// other sides, through [readTurned] (clockwise quarter turns), until one
/// gives a labelled total. Failing that, the first reading with any amount,
/// then the first with any text. Null when no side has text.
Future<ParsedBill?> readOtherWaysUp(
  ParsedBill? first,
  Future<String> Function(int quarterTurns) readTurned, {
  void Function(Object error)? onProblem,
}) async {
  if (first?.totalMinor != null) return first;
  ParsedBill? withAmount;
  ParsedBill? withText = first;
  // Sideways is far more common than upside down.
  for (final turn in const [1, 3, 2]) {
    final String text;
    try {
      text = await readTurned(turn);
    } catch (error) {
      onProblem?.call(error);
      continue;
    }
    if (text.trim().isEmpty) continue;
    final bill = parseBillText(text);
    if (bill.totalMinor != null) {
      if (!bill.totalIsGuess) return bill;
      withAmount ??= bill;
    }
    withText ??= bill;
  }
  return withAmount ?? withText;
}
