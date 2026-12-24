import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/finance_category.dart';
import '../services/category_service.dart';

/// Icon for a category's icon key. Unknown keys get a neutral label icon.
IconData categoryIcon(String? key) => _icons[key] ?? Icons.label_outline;

/// Icon for a category *name*, as entries store it: the category's own icon
/// when the categories have been loaded, else a guess from the words in the
/// name, else a neutral label.
IconData categoryIconForName(String? name) {
  final key = (name ?? '').trim().toLowerCase();
  if (key.isEmpty) return Icons.label_outline;
  final known = CategoryService.iconKeyByName[key];
  if (known != null && _icons.containsKey(known)) return _icons[known]!;
  for (final (words, icon) in _guesses) {
    for (final w in words) {
      if (key.contains(w)) return _icons[icon] ?? Icons.label_outline;
    }
  }
  return Icons.label_outline;
}

/// Words in a category name and the icon they suggest, first match wins.
const _guesses = <(List<String>, String)>[
  (['grocer', 'kirana', 'supermarket'], 'shopping_basket'),
  (['milk', 'dairy', 'curd', 'paneer'], 'local_drink'),
  (['vegetable', 'fruit', 'sabzi'], 'eco'),
  (['meat', 'fish', 'chicken', 'mutton', 'egg'], 'set_meal'),
  (['laundry', 'ironing', 'dry clean'], 'local_laundry_service'),
  (['supplies', 'toiletr', 'detergent', 'cleaning'], 'soap'),
  (['tuition', 'coaching'], 'cast_for_education'),
  (['household contribution', 'contribution'], 'handshake'),
  (['pension'], 'elderly'),
  (['reimburse'], 'receipt'),
  (['delivery', 'swiggy', 'zomato'], 'delivery_dining'),
  (['food', 'dining', 'restaurant'], 'restaurant'),
  (['coffee', 'cafe'], 'local_cafe'),
  (['salary', 'wage', 'bonus', 'freelance'], 'work'),
  (['rent'], 'home'),
  (['emi', 'loan'], 'request_quote'),
  (['fuel', 'petrol', 'diesel'], 'local_gas_station'),
  (['cab', 'taxi', 'uber'], 'local_taxi'),
  (['transport', 'bus', 'metro', 'train'], 'directions_bus'),
  (['travel', 'flight', 'holiday', 'trip'], 'flight'),
  (['medical', 'doctor', 'hospital', 'health'], 'medical_services'),
  (['medicine', 'pharma'], 'medication'),
  (['insurance'], 'shield'),
  (['electric', 'power'], 'bolt'),
  (['water'], 'water_drop'),
  (['gas', 'lpg', 'cylinder'], 'local_fire_department'),
  (['mobile', 'recharge', 'phone'], 'smartphone'),
  (['internet', 'broadband', 'wifi'], 'wifi'),
  (['subscription', 'netflix', 'ott'], 'subscriptions'),
  (['movie', 'entertainment'], 'movie'),
  (['school', 'education', 'fees'], 'school'),
  (['book'], 'menu_book'),
  (['cloth', 'apparel'], 'checkroom'),
  (['shopping'], 'shopping_bag'),
  (['gift'], 'card_giftcard'),
  (['donation', 'charity'], 'volunteer_activism'),
  (['temple', 'puja', 'pooja', 'religious'], 'temple_hindu'),
  (['cash withdrawal', 'atm'], 'atm'),
  (['interest', 'dividend'], 'savings'),
  (['refund', 'cashback'], 'undo'),
  (['tax'], 'gavel'),
  (['pet'], 'pets'),
  (['child', 'kid', 'baby'], 'child_care'),
  (['fitness', 'gym'], 'fitness_center'),
  (['repair', 'maintenance'], 'build'),
  (['miscellaneous', 'other'], 'more_horiz'),
];

const _icons = <String, IconData>{
  'shopping_basket': Icons.shopping_basket_outlined,
  'restaurant': Icons.restaurant_outlined,
  'delivery_dining': Icons.delivery_dining_outlined,
  'local_cafe': Icons.local_cafe_outlined,
  'eco': Icons.eco_outlined,
  'local_drink': Icons.local_drink_outlined,
  'set_meal': Icons.set_meal_outlined,
  'home': Icons.home_outlined,
  'account_balance': Icons.account_balance_outlined,
  'apartment': Icons.apartment_outlined,
  'build': Icons.build_outlined,
  'chair': Icons.chair_outlined,
  'cleaning_services': Icons.cleaning_services_outlined,
  'soap': Icons.soap_outlined,
  'local_laundry_service': Icons.local_laundry_service_outlined,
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
  'cast_for_education': Icons.cast_for_education_outlined,
  'handshake': Icons.handshake_outlined,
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
  'receipt': Icons.receipt_outlined,
  'elderly': Icons.elderly_outlined,
  'diversity_3': Icons.diversity_3_outlined,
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
          groupName: choice.group,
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
  const _PickerChoice(this.name, {this.isNew = false, this.group});
  final String name;
  final bool isNew;

  /// For a new one: the main category it goes under.
  final String? group;
}

class _CategoryPickerDialog extends StatefulWidget {
  const _CategoryPickerDialog({
    required this.categories,
    required this.selected,
    required this.canCreate,
    this.suggested = const [],
  });

  final List<FinanceCategory> categories;
  final String selected;
  final bool canCreate;

  /// Recent and most used names, shown first.
  final List<String> suggested;

  @override
  State<_CategoryPickerDialog> createState() => _CategoryPickerDialogState();
}

/// Two steps: the main categories, then the sub-categories of the one
/// tapped. Typing searches everything at once.
class _CategoryPickerDialogState extends State<_CategoryPickerDialog> {
  String _query = '';
  String? _group;

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
        child: Text(
          text.toUpperCase(),
          style: const TextStyle(
            color: AppColors.inkSoft,
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.6,
          ),
        ),
      );

  Widget _categoryTile(FinanceCategory category, String selectedKey) =>
      ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        leading: Icon(categoryIcon(category.icon),
            size: 20, color: AppColors.violet),
        title: Text(category.name),
        trailing: categoryKey(category.name) == selectedKey
            ? const Icon(Icons.check, size: 18, color: AppColors.violet)
            : null,
        onTap: () => Navigator.pop(context, _PickerChoice(category.name)),
      );

  @override
  Widget build(BuildContext context) {
    final selectedKey = categoryKey(widget.selected);
    final typed = _query.trim();
    final searching = typed.isNotEmpty;
    final groups = groupCategories(
        searching ? searchCategories(widget.categories, _query) : widget.categories);
    final canAdd = widget.canCreate &&
        typed.isNotEmpty &&
        typed.length <= 80 &&
        !widget.categories
            .any((c) => categoryKey(c.name) == categoryKey(typed));
    final byKey = {
      for (final c in widget.categories) categoryKey(c.name): c,
    };
    final suggested = [
      for (final name in widget.suggested)
        if (byKey[categoryKey(name)] != null) byKey[categoryKey(name)]!,
    ].take(6).toList();

    final children = <Widget>[];
    if (searching) {
      if (canAdd) {
        children.add(ListTile(
          leading: const Icon(Icons.add_circle_outline, color: AppColors.violet),
          title: Text('Add "$typed"${_group == null ? '' : ' under $_group'}'),
          onTap: () => Navigator.pop(
              context, _PickerChoice(typed, isNew: true, group: _group)),
        ));
      }
      if (groups.isEmpty && !canAdd) {
        children.add(const Padding(
          padding: EdgeInsets.all(20),
          child: Center(child: Text('No matching category.')),
        ));
      }
      for (final group in groups) {
        children.add(_label(group.key));
        for (final c in group.value) {
          children.add(_categoryTile(c, selectedKey));
        }
      }
    } else if (_group == null) {
      if (suggested.isNotEmpty) {
        children.add(_label('Recent and most used'));
        children.add(Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final c in suggested)
              ActionChip(
                avatar: Icon(categoryIcon(c.icon), size: 16),
                label: Text(c.name),
                onPressed: () => Navigator.pop(context, _PickerChoice(c.name)),
              ),
          ],
        ));
      }
      children.add(_label('Categories'));
      for (final group in groups) {
        final has = group.value
            .any((c) => categoryKey(c.name) == selectedKey);
        children.add(ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(categoryIcon(group.value.first.icon),
              color: AppColors.violet),
          title: Text(group.key,
              style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(
            group.value.take(3).map((c) => c.name).join(', ') +
                (group.value.length > 3 ? '…' : ''),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (has)
                const Icon(Icons.check, size: 18, color: AppColors.violet),
              Text('${group.value.length}',
                  style: const TextStyle(color: AppColors.inkSoft)),
              const Icon(Icons.chevron_right),
            ],
          ),
          onTap: () => setState(() => _group = group.key),
        ));
      }
    } else {
      final group = groups.where((g) => g.key == _group).firstOrNull;
      for (final c in group?.value ?? const <FinanceCategory>[]) {
        children.add(_categoryTile(c, selectedKey));
      }
      if (widget.canCreate) {
        children.add(ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: const Icon(Icons.add, color: AppColors.violet),
          title: Text('New in $_group',
              style: const TextStyle(color: AppColors.violet)),
          subtitle: const Text('Type its name in the search box above'),
        ));
      }
    }

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(8, 12, 16, 0),
      title: Row(
        children: [
          if (_group != null && !searching)
            IconButton(
              tooltip: 'All categories',
              onPressed: () => setState(() => _group = null),
              icon: const Icon(Icons.arrow_back),
            )
          else
            const SizedBox(width: 16),
          Expanded(child: Text(_group ?? 'Choose a category')),
        ],
      ),
      content: SizedBox(
        width: 420,
        height: 460,
        child: Column(
          children: [
            TextField(
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: _group == null
                    ? 'Search, or type a new category'
                    : 'Search, or a new one in $_group',
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
            const SizedBox(height: 4),
            Expanded(child: ListView(children: children)),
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
  const CategoryPick(this.name, {this.isNew = false, this.group});
  final String name;

  /// For a new one: the main category it goes under.
  final String? group;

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
  List<String> suggested = const [],
}) async {
  final choice = await showDialog<_PickerChoice>(
    context: context,
    builder: (_) => _CategoryPickerDialog(
      categories: categoriesOfKind(categories, kind),
      selected: selected,
      canCreate: canCreate,
      suggested: suggested,
    ),
  );
  if (choice == null) return null;
  return CategoryPick(choice.name, isNew: choice.isNew, group: choice.group);
}
