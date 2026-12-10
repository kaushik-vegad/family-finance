import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/finance_category.dart';
import '../services/category_service.dart';

/// Icon for a category's icon key. Unknown keys get a neutral label icon.
IconData categoryIcon(String? key) => _icons[key] ?? Icons.label_outline;

const _icons = <String, IconData>{
  'shopping_basket': Icons.shopping_basket_outlined,
  'restaurant': Icons.restaurant_outlined,
  'delivery_dining': Icons.delivery_dining_outlined,
  'local_cafe': Icons.local_cafe_outlined,
  'eco': Icons.eco_outlined,
  'home': Icons.home_outlined,
  'account_balance': Icons.account_balance_outlined,
  'apartment': Icons.apartment_outlined,
  'build': Icons.build_outlined,
  'chair': Icons.chair_outlined,
  'cleaning_services': Icons.cleaning_services_outlined,
  'bolt': Icons.bolt_outlined,
  'water_drop': Icons.water_drop_outlined,
  'local_fire_department': Icons.local_fire_department_outlined,
  'smartphone': Icons.smartphone_outlined,
  'wifi': Icons.wifi,
  'tv': Icons.tv_outlined,
  'local_gas_station': Icons.local_gas_station_outlined,
  'directions_bus': Icons.directions_bus_outlined,
  'local_taxi': Icons.local_taxi_outlined,
  'car_repair': Icons.car_repair_outlined,
  'directions_car': Icons.directions_car_outlined,
  'toll': Icons.toll_outlined,
  'medical_services': Icons.medical_services_outlined,
  'medication': Icons.medication_outlined,
  'health_and_safety': Icons.health_and_safety_outlined,
  'fitness_center': Icons.fitness_center_outlined,
  'school': Icons.school_outlined,
  'menu_book': Icons.menu_book_outlined,
  'child_care': Icons.child_care_outlined,
  'pets': Icons.pets_outlined,
  'family_restroom': Icons.family_restroom_outlined,
  'shopping_bag': Icons.shopping_bag_outlined,
  'checkroom': Icons.checkroom_outlined,
  'devices': Icons.devices_outlined,
  'spa': Icons.spa_outlined,
  'movie': Icons.movie_outlined,
  'subscriptions': Icons.subscriptions_outlined,
  'palette': Icons.palette_outlined,
  'flight': Icons.flight_outlined,
  'card_giftcard': Icons.card_giftcard_outlined,
  'volunteer_activism': Icons.volunteer_activism_outlined,
  'temple_hindu': Icons.temple_hindu_outlined,
  'payments': Icons.payments_outlined,
  'credit_card': Icons.credit_card_outlined,
  'shield': Icons.shield_outlined,
  'security': Icons.security_outlined,
  'receipt_long': Icons.receipt_long_outlined,
  'gavel': Icons.gavel_outlined,
  'account_balance_wallet': Icons.account_balance_wallet_outlined,
  'atm': Icons.atm_outlined,
  'more_horiz': Icons.more_horiz,
  'work': Icons.work_outline,
  'star': Icons.star_outline,
  'storefront': Icons.storefront_outlined,
  'laptop': Icons.laptop_outlined,
  'savings': Icons.savings_outlined,
  'pie_chart': Icons.pie_chart_outline,
  'trending_up': Icons.trending_up,
  'house': Icons.house_outlined,
  'undo': Icons.undo,
  'redeem': Icons.redeem_outlined,
  'request_quote': Icons.request_quote_outlined,
  'add_circle_outline': Icons.add_circle_outline,
};

/// A category input. Tapping it opens a searchable, grouped picker that also
/// lets the person add a new category. When the workspace has no categories
/// yet (for example the database migration is not applied), it is a plain
/// text field so nothing stops working.
class CategoryField extends StatefulWidget {
  const CategoryField({
    super.key,
    required this.controller,
    required this.householdId,
    required this.categories,
    required this.kind,
    this.canCreate = true,
    this.label = 'Category',
    this.hint,
    this.onCreated,
    this.onChanged,
  });

  final TextEditingController controller;
  final String householdId;
  final List<FinanceCategory> categories;

  /// 'expense' or 'income'.
  final String kind;
  final bool canCreate;
  final String label;
  final String? hint;
  final ValueChanged<FinanceCategory>? onCreated;
  final VoidCallback? onChanged;

  @override
  State<CategoryField> createState() => _CategoryFieldState();
}

class _CategoryFieldState extends State<CategoryField> {
  late List<FinanceCategory> _categories = List.of(widget.categories);

  @override
  void didUpdateWidget(covariant CategoryField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.categories != widget.categories) {
      _categories = List.of(widget.categories);
    }
  }

  Future<void> _open() async {
    final choice = await showDialog<_PickerChoice>(
      context: context,
      builder: (_) => _CategoryPickerDialog(
        categories: categoriesOfKind(_categories, widget.kind),
        selected: widget.controller.text,
        canCreate: widget.canCreate,
      ),
    );
    if (choice == null || !mounted) return;

    if (choice.isNew) {
      try {
        final created = await CategoryService().create(
          householdId: widget.householdId,
          name: choice.name,
          kind: widget.kind,
        );
        if (!mounted) return;
        setState(() {
          _categories = [
            ..._categories.where((c) => c.id != created.id),
            created,
          ];
        });
        widget.onCreated?.call(created);
        widget.controller.text = created.name;
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                'Could not add category: ${CategoryService().describeError(error)}')));
        return;
      }
    } else {
      widget.controller.text = choice.name;
    }
    widget.onChanged?.call();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (_categories.isEmpty) {
      return TextField(
        controller: widget.controller,
        onChanged: (_) => widget.onChanged?.call(),
        decoration: InputDecoration(
          labelText: widget.label,
          hintText: widget.hint ?? 'e.g. Groceries, Salary, Rent',
        ),
      );
    }

    return TextField(
      controller: widget.controller,
      readOnly: true,
      onTap: _open,
      decoration: InputDecoration(
        labelText: widget.label,
        hintText: 'Choose a category',
        suffixIcon: const Icon(Icons.arrow_drop_down),
      ),
    );
  }
}

class _PickerChoice {
  const _PickerChoice(this.name, {this.isNew = false});
  final String name;
  final bool isNew;
}

class _CategoryPickerDialog extends StatefulWidget {
  const _CategoryPickerDialog({
    required this.categories,
    required this.selected,
    required this.canCreate,
  });

  final List<FinanceCategory> categories;
  final String selected;
  final bool canCreate;

  @override
  State<_CategoryPickerDialog> createState() => _CategoryPickerDialogState();
}

class _CategoryPickerDialogState extends State<_CategoryPickerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final matches = searchCategories(widget.categories, _query);
    final groups = groupCategories(matches);
    final typed = _query.trim();
    final canAdd = widget.canCreate &&
        typed.isNotEmpty &&
        typed.length <= 80 &&
        !widget.categories.any((c) => categoryKey(c.name) == categoryKey(typed));
    final selectedKey = categoryKey(widget.selected);

    return AlertDialog(
      title: const Text('Choose a category'),
      content: SizedBox(
        width: 420,
        height: 440,
        child: Column(
          children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search or type a new category',
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView(
                children: [
                  if (canAdd)
                    ListTile(
                      leading: const Icon(Icons.add_circle_outline),
                      title: Text('Add "$typed" as a new category'),
                      onTap: () =>
                          Navigator.pop(context, _PickerChoice(typed, isNew: true)),
                    ),
                  if (matches.isEmpty && !canAdd)
                    const Padding(
                      padding: EdgeInsets.all(20),
                      child: Center(child: Text('No matching category.')),
                    ),
                  for (final group in groups) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: Text(
                        group.key.toUpperCase(),
                        style: TextStyle(
                          color: AppColors.inkSoft,
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                    for (final category in group.value)
                      ListTile(
                        dense: true,
                        leading: Icon(categoryIcon(category.icon), size: 20),
                        title: Text(category.name),
                        trailing: categoryKey(category.name) == selectedKey
                            ? const Icon(Icons.check, size: 18)
                            : null,
                        onTap: () =>
                            Navigator.pop(context, _PickerChoice(category.name)),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

/// The result of [pickCategory].
class CategoryPick {
  const CategoryPick(this.name, {this.isNew = false});
  final String name;

  /// True when the person typed a name that is not in the list yet.
  final bool isNew;
}

/// Opens the searchable category picker and returns the choice, or null when
/// it is cancelled. Creating the category is left to the caller.
Future<CategoryPick?> pickCategory(
  BuildContext context, {
  required List<FinanceCategory> categories,
  required String kind,
  String selected = '',
  bool canCreate = true,
}) async {
  final choice = await showDialog<_PickerChoice>(
    context: context,
    builder: (_) => _CategoryPickerDialog(
      categories: categoriesOfKind(categories, kind),
      selected: selected,
      canCreate: canCreate,
    ),
  );
  if (choice == null) return null;
  return CategoryPick(choice.name, isNew: choice.isNew);
}
