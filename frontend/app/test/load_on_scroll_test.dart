import 'package:family_finance/widgets/load_on_scroll.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<List<bool>> pump(WidgetTester tester, int rows) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final calls = <bool>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LoadOnScroll(
          ahead: 300,
          onNearEnd: calls.add,
          child: ListView(
            children: [
              for (var i = 0; i < rows; i++)
                SizedBox(height: 50, child: Text('Row $i')),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    return calls;
  }

  testWidgets('asks for more while scrolling towards the end', (tester) async {
    final calls = await pump(tester, 100);
    expect(calls, isEmpty, reason: 'far from the end at the top');
    // 100 rows x 50 = 5000; scroll to 4500 - 600 - 300 = within reach.
    await tester.drag(find.byType(ListView), const Offset(0, -4300));
    await tester.pumpAndSettle();
    expect(calls, isNotEmpty);
    expect(calls, contains(true), reason: 'it was scrolling');
  });

  testWidgets('does not ask while far from the end', (tester) async {
    final calls = await pump(tester, 100);
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
  });

  testWidgets('asks for more when the list is too short to scroll',
      (tester) async {
    final calls = await pump(tester, 3);
    expect(calls, contains(false), reason: 'nothing to scroll: fill it');
  });
}
