import 'package:family_finance/widgets/skeleton.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  // A small phone, where layouts are most likely to overflow.
  Future<void> onPhone(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
    // A few frames of the pulse, not pumpAndSettle: it never settles.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  for (final layout in SkeletonLayout.values) {
    testWidgets('the ${layout.name} outline fills a phone screen cleanly',
        (tester) async {
      await onPhone(tester, SkeletonPage(layout));
      expect(tester.takeException(), isNull);
      expect(find.byType(SkeletonBox), findsWidgets);
    });

    testWidgets('the ${layout.name} outline sits inside a page that scrolls',
        (tester) async {
      await onPhone(
        tester,
        ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('Heading already on screen'),
            SkeletonPage(layout, withTitle: false, scrollable: false),
          ],
        ),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('is announced as loading', (tester) async {
    await onPhone(tester, const SkeletonPage(SkeletonLayout.list));
    expect(find.bySemanticsLabel('Loading'), findsOneWidget);
  });

  testWidgets('stays still when animations are turned down', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: Scaffold(body: SkeletonPage(SkeletonLayout.cards)),
      ),
    ));
    // Nothing is left animating, so the test can settle.
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
