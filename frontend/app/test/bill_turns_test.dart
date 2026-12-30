import 'dart:ui' as ui;

import 'package:family_finance/models/bill_parser.dart';
import 'package:family_finance/models/bill_turns.dart';
import 'package:family_finance/services/turn_image.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const good = 'SAMPLE STORE\nShirt   799.00\nGrand Total   799.00';
  const unlabelled = 'SAMPLE STORE\nShirt   799.00';
  const garbled = 'SAMPLE\nSTORE';

  test('a bill with a total is not read again', () async {
    final first = parseBillText(good);
    final bill = await readOtherWaysUp(
        first, (_) async => fail('should not look again'));
    expect(bill, same(first));
  });

  test('without a total, the turned photo is tried', () async {
    final tried = <int>[];
    final bill = await readOtherWaysUp(parseBillText(garbled), (turn) async {
      tried.add(turn);
      return turn == 3 ? good : garbled;
    });
    expect(bill!.totalMinor, 79900);
    expect(tried, [1, 3]);
  });

  test('a labelled total wins over the biggest amount', () async {
    final bill = await readOtherWaysUp(
        null, (turn) async => turn == 2 ? good : unlabelled);
    expect(bill!.totalMinor, 79900);
    expect(bill.totalIsGuess, isFalse);
  });

  test('no total anywhere keeps the first reading', () async {
    final first = parseBillText(garbled);
    final bill = await readOtherWaysUp(first, (_) async => '');
    expect(bill, same(first));
  });

  test('no text anywhere is null, and a failed turn is passed over', () async {
    final problems = <Object>[];
    final bill = await readOtherWaysUp(
      null,
      (turn) async => turn == 1 ? throw StateError('no memory') : '',
      onProblem: problems.add,
    );
    expect(bill, isNull);
    expect(problems, hasLength(1));
  });

  test('turning a picture clockwise puts its left side on top', () async {
    // 40 wide and 20 high: red on the left, blue on the right.
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..drawRect(const ui.Rect.fromLTWH(0, 0, 20, 20),
          ui.Paint()..color = const ui.Color(0xFFFF0000))
      ..drawRect(const ui.Rect.fromLTWH(20, 0, 20, 20),
          ui.Paint()..color = const ui.Color(0xFF0000FF));
    final image = await recorder.endRecording().toImage(40, 20);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);

    final turned = await turnedPng(png!.buffer.asUint8List(), 1);
    final codec = await ui.instantiateImageCodec(turned);
    final result = (await codec.getNextFrame()).image;
    expect((result.width, result.height), (20, 40));
    final pixels = (await result.toByteData())!;
    int red(int x, int y) => pixels.getUint8((y * 20 + x) * 4);
    int blue(int x, int y) => pixels.getUint8((y * 20 + x) * 4 + 2);
    expect(red(10, 5), greaterThan(200));
    expect(blue(10, 35), greaterThan(200));
  });
}
