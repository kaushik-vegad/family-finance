// Which accounts and categories a person uses most, so the add form can open
// with them already chosen and list them first.
//
// Learned from the person's own entries over the last 90 days, separately for
// expenses, income and transfers: the account someone pays groceries from is
// rarely the one their salary arrives in. Reversal entries are left out, since
// they repeat an entry rather than being one.

import 'finance_category.dart';

class UsageRanking {
  const UsageRanking._(this._accounts, this._categories);

  /// Nothing learned yet: every list keeps its own order, nothing is chosen.
  static const UsageRanking empty = UsageRanking._({}, {});

  /// How far back entries count.
  static const Duration window = Duration(days: 90);

  /// Learns from transaction rows, each with `transaction_type`,
  /// `account_id`, `category_name`, `transaction_date` and `reversal_of_id`.
  /// Rows older than [window] before [today] are ignored.
  factory UsageRanking.fromRows(
    Iterable<Map<String, dynamic>> rows, {
    DateTime? today,
  }) {
    final now = today ?? DateTime.now();
    final since = DateTime(now.year, now.month, now.day).subtract(window);
    final accounts = <String, Map<String, _Use>>{};
    final categories = <String, Map<String, _Use>>{};

    for (final row in rows) {
      if (row['reversal_of_id'] != null) continue;
      final kind = row['transaction_type']?.toString();
      if (kind == null) continue;
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
      if (date == null || date.isBefore(since)) continue;

      final accountId = row['account_id']?.toString();
      if (accountId != null && accountId.isNotEmpty) {
        (accounts[kind] ??= {}).update(accountId, (use) => use.add(date),
            ifAbsent: () => _Use(1, date));
      }
      final category = row['category_name']?.toString().trim() ?? '';
      if (kind != 'transfer' && category.isNotEmpty) {
        (categories[kind] ??= {}).update(
            categoryKey(category), (use) => use.add(date),
            ifAbsent: () => _Use(1, date));
      }
    }
    return UsageRanking._(accounts, categories);
  }

  final Map<String, Map<String, _Use>> _accounts;
  final Map<String, Map<String, _Use>> _categories;

  bool get isEmpty => _accounts.isEmpty && _categories.isEmpty;

  /// How many times this account was used for this kind of entry.
  int accountUses(String kind, String accountId) =>
      _accounts[kind]?[accountId]?.count ?? 0;

  /// How many times this category was used for this kind of entry.
  int categoryUses(String kind, String categoryName) =>
      _categories[kind]?[categoryKey(categoryName)]?.count ?? 0;

  /// [ids] from most used to least used for this kind of entry. Equal counts
  /// go to the one used most recently; never-used ones keep their order.
  List<String> rankAccounts(String kind, List<String> ids) =>
      _rank(_accounts[kind] ?? const {}, ids, (id) => id);

  /// The most used of [ids] for this kind of entry, or null if none of them
  /// has been used.
  String? topAccount(String kind, List<String> ids) {
    final ranked = rankAccounts(kind, ids);
    if (ranked.isEmpty || accountUses(kind, ranked.first) == 0) return null;
    return ranked.first;
  }

  /// [names] from most used to least used for this kind of entry.
  List<String> rankCategories(String kind, List<String> names) =>
      _rank(_categories[kind] ?? const {}, names, (name) => categoryKey(name));

  /// The most used of [names] for this kind of entry, or null if none of them
  /// has been used.
  String? topCategory(String kind, List<String> names) {
    final ranked =
        _rank(_categories[kind] ?? const {}, names, (name) => categoryKey(name));
    if (ranked.isEmpty || categoryUses(kind, ranked.first) == 0) return null;
    return ranked.first;
  }

  static List<String> _rank(
    Map<String, _Use> uses,
    List<String> items,
    String Function(String) keyOf,
  ) {
    final order = {for (var i = 0; i < items.length; i++) items[i]: i};
    return [...items]..sort((a, b) {
        final ua = uses[keyOf(a)];
        final ub = uses[keyOf(b)];
        final byCount = (ub?.count ?? 0).compareTo(ua?.count ?? 0);
        if (byCount != 0) return byCount;
        if (ua != null && ub != null) {
          final byRecent = ub.last.compareTo(ua.last);
          if (byRecent != 0) return byRecent;
        }
        return order[a]!.compareTo(order[b]!);
      });
  }

  /// For keeping on the phone between starts.
  Map<String, dynamic> toJson() => {
        'accounts': _encode(_accounts),
        'categories': _encode(_categories),
      };

  factory UsageRanking.fromJson(Map<String, dynamic> json) => UsageRanking._(
        _decode(json['accounts']),
        _decode(json['categories']),
      );

  static Map<String, dynamic> _encode(Map<String, Map<String, _Use>> map) => {
        for (final kind in map.entries)
          kind.key: {
            for (final use in kind.value.entries)
              use.key: [use.value.count, use.value.last.toIso8601String()],
          },
      };

  static Map<String, Map<String, _Use>> _decode(Object? raw) {
    final result = <String, Map<String, _Use>>{};
    if (raw is! Map) return result;
    for (final kind in raw.entries) {
      final uses = <String, _Use>{};
      if (kind.value is! Map) continue;
      for (final use in (kind.value as Map).entries) {
        final pair = use.value;
        if (pair is! List || pair.length != 2) continue;
        final count = (pair[0] as num?)?.toInt();
        final last = DateTime.tryParse(pair[1]?.toString() ?? '');
        if (count == null || last == null) continue;
        uses[use.key.toString()] = _Use(count, last);
      }
      result[kind.key.toString()] = uses;
    }
    return result;
  }
}

class _Use {
  const _Use(this.count, this.last);

  final int count;
  final DateTime last;

  _Use add(DateTime date) => _Use(count + 1, date.isAfter(last) ? date : last);
}
