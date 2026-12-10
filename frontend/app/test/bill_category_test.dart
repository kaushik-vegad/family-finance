import 'package:family_finance/models/bill_category.dart';
import 'package:family_finance/models/bill_parser.dart';
import 'package:family_finance/models/finance_category.dart';
import 'package:family_finance/models/statement_import.dart';
import 'package:flutter_test/flutter_test.dart';

FinanceCategory category(String name) =>
    FinanceCategory(id: name, name: name, kind: 'expense');

void main() {
  final bill = parseBillText('DMart\nGrand Total 100.00',
      today: DateTime(2026, 12, 10));
  final categories = [category('Groceries'), category('Shopping')];

  test('a shop hint is used when the category exists', () {
    expect(
        suggestBillCategory(bill, rules: const [], categories: categories),
        'Groceries');
  });

  test('the person\'s own rule wins over the built-in hint', () {
    const rule = CategoryRule(
        id: '1', pattern: 'dmart', kind: 'expense', category: 'Shopping');
    expect(
        suggestBillCategory(bill, rules: const [rule], categories: categories),
        'Shopping');
  });

  test('a category the person does not have is not suggested', () {
    expect(
        suggestBillCategory(bill,
            rules: const [], categories: [category('Shopping')]),
        '');
  });

  test('with no category list, the hint is used as text', () {
    expect(suggestBillCategory(bill, rules: const [], categories: const []),
        'Groceries');
  });

  test('an unknown shop gives no suggestion', () {
    final unknown = parseBillText('Corner Store\nTotal 50.00',
        today: DateTime(2026, 12, 10));
    expect(
        suggestBillCategory(unknown, rules: const [], categories: categories),
        '');
  });
}
