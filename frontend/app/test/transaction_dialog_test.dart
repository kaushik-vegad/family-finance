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

    // Already chosen: the wallet, Transport and Fuel.
    expect(find.text('Paytm Wallet · INR'), findsOneWidget);
    expect(find.text('Transport'), findsOneWidget);
    expect(find.text('Fuel'), findsOneWidget);

    await tester.enterText(
        find.widgetWithText(TextField, 'Amount (INR)'), '250');
    await tester.tap(find.text('Save transaction'));
    await tester.pumpAndSettle();

    expect(input, isNotNull);
    expect(input!.accountId, 'wallet');
    expect(input!.category, 'Fuel');
    expect(input!.amountMinor, 25000);
  });

  testWidgets('choosing a main category selects its most used sub-category',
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

    // Starts on Transport > Fuel; switch the main category to Food.
    await tester.tap(find.text('Transport'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Food').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Milk & Vegetables is used more than Groceries, so it is chosen.
    expect(find.text('Milk & Vegetables'), findsOneWidget);

    await tester.enterText(
        find.widgetWithText(TextField, 'Amount (INR)'), '40');
    await tester.tap(find.text('Save transaction'));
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
    expect(find.text('ICICI Bank · INR'), findsOneWidget);

    await tester.enterText(
        find.widgetWithText(TextField, 'Amount (INR)'), '10');
    await tester.tap(find.text('Save transaction'));
    await tester.pumpAndSettle();
    expect(find.text('Choose a category and a sub-category.'), findsOneWidget);
  });
}
