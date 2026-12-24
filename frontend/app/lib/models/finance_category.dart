// A managed category (expense or income) for one workspace. Transactions,
// budgets and recurring schedules still store the category NAME as text, so a
// category is matched by its trimmed, lower-case name.

class FinanceCategory {
  const FinanceCategory({
    required this.id,
    required this.name,
    required this.kind,
    this.groupName,
    this.icon,
    this.sortOrder = 1000,
    this.isDefault = false,
    this.isActive = true,
  });

  final String id;
  final String name;

  /// 'expense' or 'income'.
  final String kind;
  final String? groupName;

  /// A Material icon key such as 'shopping_basket' (see category_icons.dart).
  final String? icon;
  final int sortOrder;
  final bool isDefault;
  final bool isActive;

  factory FinanceCategory.fromJson(Map<String, dynamic> json) {
    return FinanceCategory(
      id: json['id'].toString(),
      name: (json['name'] ?? '').toString(),
      kind: (json['kind'] ?? 'expense').toString(),
      groupName: json['group_name']?.toString(),
      icon: json['icon']?.toString(),
      sortOrder: (json['sort_order'] as num?)?.toInt() ?? 1000,
      isDefault: json['is_default'] == true,
      isActive: json['is_active'] != false,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'kind': kind,
        'group_name': groupName,
        'icon': icon,
        'sort_order': sortOrder,
        'is_default': isDefault,
        'is_active': isActive,
      };
}

String categoryKey(String name) => name.trim().toLowerCase();

/// Categories of one kind, in display order. Hidden ones are left out unless
/// [includeHidden] is true.
List<FinanceCategory> categoriesOfKind(
  List<FinanceCategory> all,
  String kind, {
  bool includeHidden = false,
}) {
  final result = all
      .where((c) => c.kind == kind && (includeHidden || c.isActive))
      .toList()
    ..sort((a, b) {
      final byOrder = a.sortOrder.compareTo(b.sortOrder);
      return byOrder != 0
          ? byOrder
          : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  return result;
}

/// Groups in display order (by the lowest sort order inside each group).
/// Categories without a group are placed under 'Other'.
List<MapEntry<String, List<FinanceCategory>>> groupCategories(
    List<FinanceCategory> sorted) {
  final groups = <String, List<FinanceCategory>>{};
  for (final category in sorted) {
    final group = (category.groupName ?? '').trim();
    groups.putIfAbsent(group.isEmpty ? 'Other' : group, () => []).add(category);
  }
  return groups.entries.toList();
}

/// Case-insensitive match on the name or the group name.
List<FinanceCategory> searchCategories(
    List<FinanceCategory> list, String query) {
  final q = categoryKey(query);
  if (q.isEmpty) return list;
  return list
      .where((c) =>
          categoryKey(c.name).contains(q) ||
          categoryKey(c.groupName ?? '').contains(q))
      .toList();
}

bool categoryNameExists(
  List<FinanceCategory> all,
  String name,
  String kind,
) {
  final key = categoryKey(name);
  return all.any((c) => c.kind == kind && categoryKey(c.name) == key);
}
