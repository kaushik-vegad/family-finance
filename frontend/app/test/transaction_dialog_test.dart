import 'package:family_finance/models/finance_category.dart';
import 'package:family_finance/models/usage_ranking.dart';
import 'package:family_finance/widgets/transaction_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const accounts = [
  {
    'id': 'bank',
    'name': 'ICICI Bank',
    'currency_code': 'INR',
    'visibility': 'personal',
    'owner_user_id': 'me',
  },
  {
    'id': 'wallet',
    'name': 'Paytm Wallet',
    'currency_code': 'INR',
    'visibility': 'personal',
    'owner_user_id': 'me',
  },
];

FinanceCategory category(String name, String group, int order,
        {String kind = 'expense'}) =>
    FinanceCategory(
        id: name, name: name, kind: kind, groupName: group, sortOrder: order);

final categories = [
  category('Groceries', 'Food', 1),
  category('Milk & Vegetables', 'Food', 2),
  category('Fuel', 'Transport', 3),
  category('Cab & Auto', 'Transport', 4),
  category('Salary', 'Work', 5, kind: 'income'),
];

Map<String, dynamic> used(String kind, String account, String category) => {
      'transaction_type': kind,
      'account_id': account,
      'category_name': category,
      'transaction_date': DateTime.now().toIso8601String().substring(0, 10),
      'reversal_of_id': null,
    };

void main() {
  testWidgets('opens with the most used account and category chosen',
      (tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final usage = UsageRanking.fromRows([
      used('expense', 'wallet', 'Fuel'),
      used('expense', 'wallet', 'Fuel'),
      used('expense', 'bank', 'Groceries'),
    ]);
    TransactionInput? input;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              input = await showDialog<Object>(
                context: context,
                builder: (_) => TransactionDialog(
                  accounts: accounts,
                  householdId: 'home',
                  categories: categories,
                  usage: usage,
                ),
              ) as TransactionInput?;
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Already chosen: the wallet and Fuel.
    expect(find.text('Paytm Wallet'), findsOneWidget);
    expect(find.text('Fuel'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '250');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(input, isNotNull);
    expect(input!.accountId, 'wallet');
    expect(input!.category, 'Fuel');
    expect(input!.amountMinor, 25000);
  });

  testWidgets('categories are offered most used first, and a tap chooses one',
      (tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final usage = UsageRanking.fromRows([
      used('expense', 'bank', 'Fuel'),
      used('expense', 'bank', 'Fuel'),
      used('expense', 'bank', 'Milk & Vegetables'),
    ]);
    TransactionInput? input;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              input = await showDialog<Object>(
                context: context,
                builder: (_) => TransactionDialog(
                  accounts: accounts,
                  householdId: 'home',
                  categories: categories,
                  usage: usage,
                ),
              ) as TransactionInput?;
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // Fuel (used most) comes before Milk & Vegetables, then the rest.
    final fuel = tester.getTopLeft(find.text('Fuel'));
    final milk = tester.getTopLeft(find.text('Milk & Vegetables'));
    expect(fuel.dx < milk.dx || fuel.dy < milk.dy, isTrue);

    await tester.tap(find.text('Milk & Vegetables'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byType(TextField).first, '40');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(input?.category, 'Milk & Vegetables');
  });

  testWidgets('with no history, chooses no category and asks for one',
      (tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showDialog<Object>(
              context: context,
              builder: (_) => TransactionDialog(
                accounts: accounts,
                householdId: 'home',
                categories: categories,
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // The first account, as before.
    expect(find.text('ICICI Bank'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '10');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Choose a category.'), findsOneWidget);
  });
}
