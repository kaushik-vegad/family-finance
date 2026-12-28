import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:family_finance/theme/app_theme.dart';

void main() {
  test('theme builds with the new colours', () {
    final theme = buildAppTheme();
    expect(theme.useMaterial3, isTrue);
    expect(theme.colorScheme.primary, AppColors.violet);
    expect(theme.scaffoldBackgroundColor, AppColors.background);
  });

  testWidgets('theme widgets render', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: GradientBackdrop(
          child: Column(children: [
            const SoftCard(child: CardTitle('Net worth')),
            GradientButton(label: 'Add transaction', onPressed: () {}),
          ]),
        ),
      ),
    ));
    expect(find.text('NET WORTH'), findsOneWidget);
    expect(find.text('Add transaction'), findsOneWidget);
  });

  testWidgets('a tap on a coloured box and inside a card is answered',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: Column(children: [
          Tappable(
            onTap: () => taps++,
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(20),
              child: const Text('Budget'),
            ),
          ),
          SoftCard(
            child: InkWell(
              onTap: () => taps += 10,
              child: const Text('Expense'),
            ),
          ),
        ]),
      ),
    ));
    await tester.tapAt(tester.getCenter(find.text('Budget')));
    await tester.tapAt(tester.getCenter(find.text('Expense')));
    await tester.pumpAndSettle();
    expect(taps, 11);
  });
}
