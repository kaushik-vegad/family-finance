import 'package:family_finance/widgets/stat_tiles.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> pumpAt(WidgetTester tester, double width, Widget child) async {
    tester.view.physicalSize = Size(width, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Padding(padding: const EdgeInsets.all(16), child: child),
      ),
    ));
  }

  const tiles = [
    StatTile(
      label: 'Budgeted',
      value: '₹12,34,56,789',
      icon: Icons.savings_outlined,
      color: Colors.indigo,
    ),
    StatTile(
      label: 'Spent this month on everything',
      value: '₹9,87,654',
      icon: Icons.trending_down,
      color: Colors.red,
      note: 'Includes card spends and cash',
    ),
    StatTile(
      label: 'Remaining',
      value: '₹1',
      icon: Icons.check_circle_outline,
      color: Colors.green,
    ),
  ];

  testWidgets('three tiles share one line on a small phone, same height',
      (tester) async {
    await pumpAt(tester, 360, const StatTiles(tiles));
    expect(tester.takeException(), isNull);

    final boxes = [
      for (final label in ['Budgeted', 'Spent this month on everything', 'Remaining'])
        tester.getRect(find
            .ancestor(of: find.text(label), matching: find.byType(Expanded))
            .first),
    ];
    expect(boxes.map((r) => r.top).toSet(), hasLength(1));
    expect(boxes.map((r) => r.height).toSet(), hasLength(1));
  });

  testWidgets('more tiles than fit wrap onto another line', (tester) async {
    await pumpAt(
        tester,
        360,
        const StatTiles([
          ...tiles,
          StatTile(
            label: 'Fourth',
            value: '₹4',
            icon: Icons.add,
            color: Colors.blue,
          ),
        ]));
    expect(tester.takeException(), isNull);
    final first = tester.getTopLeft(find.text('Budgeted'));
    final fourth = tester.getTopLeft(find.text('Fourth'));
    expect(fourth.dy, greaterThan(first.dy));
  });

  testWidgets('a tappable tile calls back', (tester) async {
    var taps = 0;
    await pumpAt(
        tester,
        360,
        StatTiles([
          StatTile(
            label: 'You own',
            value: '₹10',
            icon: Icons.savings_outlined,
            color: Colors.green,
            onTap: () => taps++,
          ),
        ]));
    await tester.tap(find.text('You own'));
    expect(taps, 1);
  });
}
