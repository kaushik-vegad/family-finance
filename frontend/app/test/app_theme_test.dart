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
}
