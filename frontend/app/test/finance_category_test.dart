import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/finance_category.dart';

FinanceCategory c(String name, String kind,
        {String? group, int order = 1000, bool active = true}) =>
    FinanceCategory(
      id: name,
      name: name,
      kind: kind,
      groupName: group,
      sortOrder: order,
      isActive: active,
    );

void main() {
  final all = [
    c('Rent', 'expense', group: 'Home', order: 20),
    c('Groceries', 'expense', group: 'Food', order: 10),
    c('Pizza', 'expense', group: 'Food', order: 11),
    c('Old', 'expense', group: 'Food', order: 12, active: false),
    c('Salary', 'income', group: 'Work', order: 200),
    c('Misc', 'expense', order: 500),
  ];

  test('filters by kind and hides inactive', () {
    final expenses = categoriesOfKind(all, 'expense');
    expect(expenses.map((e) => e.name),
        ['Groceries', 'Pizza', 'Rent', 'Misc']);
    expect(categoriesOfKind(all, 'income').single.name, 'Salary');
    expect(categoriesOfKind(all, 'expense', includeHidden: true).length, 5);
  });

  test('groups keep display order and use Other for no group', () {
    final groups = groupCategories(categoriesOfKind(all, 'expense'));
    expect(groups.map((g) => g.key), ['Food', 'Home', 'Other']);
    expect(groups.first.value.map((e) => e.name), ['Groceries', 'Pizza']);
  });

  test('search matches name and group, ignoring case', () {
    final list = categoriesOfKind(all, 'expense');
    expect(searchCategories(list, 'PIZ').single.name, 'Pizza');
    expect(searchCategories(list, 'food').length, 2);
    expect(searchCategories(list, '  ').length, list.length);
  });

  test('name matching ignores case and spaces, and respects kind', () {
    expect(categoryNameExists(all, ' groceries ', 'expense'), isTrue);
    expect(categoryNameExists(all, 'Groceries', 'income'), isFalse);
    expect(categoryNameExists(all, 'Old', 'expense'), isTrue);
  });

  test('fromJson tolerates missing fields', () {
    final cat = FinanceCategory.fromJson({'id': 'x', 'name': 'A'});
    expect(cat.kind, 'expense');
    expect(cat.isActive, isTrue);
    expect(cat.sortOrder, 1000);
  });
}
