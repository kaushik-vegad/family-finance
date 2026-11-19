import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/app.dart';

void main() {
  testWidgets(
    'Family Finance displays setup screen when Supabase is not configured',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const FamilyFinanceApp(supabaseConfigured: false),
      );

      expect(find.text('Family Finance'), findsOneWidget);

      expect(
        find.text(
          'Connect this application to your Supabase project to continue.',
        ),
        findsOneWidget,
      );
    },
  );
}
