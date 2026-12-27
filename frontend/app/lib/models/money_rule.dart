// The 50-30-20 rule: of the money that comes in, about half for needs, up to
// 30% for wants, and at least 20% kept: saved, invested or paid extra on loans.
//
// Pure Dart, integer minor units, so it can be tested.

import 'finance_category.dart' show categoryKey;

enum MoneyBucket { needs, wants, kept, unsorted }

const needsShare = 50;
const wantsShare = 30;
const keptShare = 20;

const _needs = {
  'groceries', 'milk & dairy', 'milk & vegetables', 'fruits & vegetables',
  'meat, fish & eggs', 'drinking water', 'domestic help', 'kids & baby',
  'parents & family support', 'household contribution', 'medicines',
  'medical & doctor', 'loan interest', 'loan charges', 'loan adjustment',
  'written off',
};
const _wants = {
  'tea, coffee & snacks', 'food & dining', 'food delivery',
  'furniture & appliances', 'dth & cable', 'pets', 'fitness & gym',
};
const _unsorted = {'cash withdrawal', 'miscellaneous', 'other', 'others'};

const _groups = {
  'home': MoneyBucket.needs,
  'bills & utilities': MoneyBucket.needs,
  'education': MoneyBucket.needs,
  'family': MoneyBucket.needs,
  'health': MoneyBucket.needs,
  'transport': MoneyBucket.needs,
  'loans & emis': MoneyBucket.needs,
  'insurance': MoneyBucket.needs,
  'taxes & fees': MoneyBucket.needs,
  'food': MoneyBucket.needs,
  'shopping': MoneyBucket.wants,
  'fun & travel': MoneyBucket.wants,
  'lifestyle': MoneyBucket.wants,
  'personal & giving': MoneyBucket.wants,
};

/// Where a category's spending belongs: what the person chose, else a usual
/// place, else [MoneyBucket.unsorted].
MoneyBucket bucketOf(
  String category, {
  String? group,
  Map<String, MoneyBucket> chosen = const {},
}) {
  final key = categoryKey(category);
  final own = chosen[key];
  if (own != null) return own;
  if (_needs.contains(key)) return MoneyBucket.needs;
  if (_wants.contains(key)) return MoneyBucket.wants;
  if (_unsorted.contains(key)) return MoneyBucket.unsorted;
  return _groups[categoryKey(group ?? '')] ?? MoneyBucket.unsorted;
}

class MoneyEntry {
  const MoneyEntry({
    required this.date,
    required this.type,
    required this.amountMinor,
    this.category = '',
    this.description = '',
    this.fromAccountId,
    this.toAccountId,
  });

  final DateTime date;

  /// 'income', 'expense' or 'transfer'.
  final String type;
  final int amountMinor;
  final String category;
  final String description;
  final String? fromAccountId;
  final String? toAccountId;
}

/// Loan payments made besides the EMI. The app writes these words itself.
final _extraPayment =
    RegExp(r'^(extra payment|loan paid off|paid off)\b', caseSensitive: false);

class MoneySplit {
  const MoneySplit({
    required this.incomeMinor,
    required this.needsMinor,
    required this.wantsMinor,
    required this.unsortedMinor,
    required this.emiMinor,
    required this.investedMinor,
    required this.extraLoanMinor,
    required this.categories,
  });

  final int incomeMinor;
  final int needsMinor;
  final int wantsMinor;
  final int unsortedMinor;

  /// Loan EMIs, interest and principal: part of the needs.
  final int emiMinor;

  /// Of what was kept: moved into investments, and paid extra on loans.
  final int investedMinor;
  final int extraLoanMinor;

  /// Spending by category, largest first.
  final List<(String, MoneyBucket, int)> categories;

  int get spentMinor => needsMinor + wantsMinor + unsortedMinor;

  /// Everything that was not spent. Negative when more went out than came in.
  int get keptMinor => incomeMinor - spentMinor;

  /// Kept, and still in the bank.
  int get leftMinor => keptMinor - investedMinor - extraLoanMinor;

  int _share(int minor) =>
      incomeMinor <= 0 ? 0 : (minor * 100 / incomeMinor).round();
  int get needsPercent => _share(needsMinor);
  int get wantsPercent => _share(wantsMinor);
  int get unsortedPercent => _share(unsortedMinor);
  int get keptPercent => _share(keptMinor);
  int get emiPercent => _share(emiMinor);

  /// How far over the rule each part is, in money; zero when within it.
  int get needsOverMinor => _over(needsMinor, needsShare);
  int get wantsOverMinor => _over(wantsMinor, wantsShare);
  int get keptShortMinor {
    final short = incomeMinor * keptShare ~/ 100 - keptMinor;
    return incomeMinor <= 0 || short < 0 ? 0 : short;
  }

  int _over(int minor, int share) {
    final over = minor - incomeMinor * share ~/ 100;
    return incomeMinor <= 0 || over < 0 ? 0 : over;
  }

  List<(String, MoneyBucket, int)> biggest(MoneyBucket bucket, [int n = 3]) => [
        for (final c in categories)
          if (c.$2 == bucket) c,
      ].take(n).toList();
}

/// Splits [entries], all from one month (or several, to be divided later).
///
/// [loanIds] are loans owed and [investmentIds] investment accounts.
/// [convertedIds] are card EMIs made from a purchase that is already counted
/// as spending, so paying them back is not counted again.
MoneySplit splitMoney(
  Iterable<MoneyEntry> entries, {
  required Set<String> loanIds,
  required Set<String> investmentIds,
  Set<String> convertedIds = const {},
  Map<String, String> groups = const {},
  Map<String, MoneyBucket> chosen = const {},
}) {
  var income = 0;
  var emi = 0;
  var principal = 0;
  var invested = 0;
  var extra = 0;
  final by = <String, int>{};
  final names = <String, String>{};

  for (final e in entries) {
    if (e.type == 'income') {
      income += e.amountMinor;
    } else if (e.type == 'expense') {
      final name = e.category.trim().isEmpty ? 'Uncategorised' : e.category.trim();
      final key = categoryKey(name);
      names.putIfAbsent(key, () => name);
      by[key] = (by[key] ?? 0) + e.amountMinor;
      if (key == 'loan interest' || categoryKey(groups[key] ?? '') == 'loans & emis') {
        emi += e.amountMinor;
      }
    } else if (loanIds.contains(e.toAccountId)) {
      if (convertedIds.contains(e.toAccountId)) continue;
      if (_extraPayment.hasMatch(e.description.trim())) {
        extra += e.amountMinor;
      } else {
        principal += e.amountMinor;
        emi += e.amountMinor;
      }
    } else if (investmentIds.contains(e.toAccountId) &&
        !investmentIds.contains(e.fromAccountId)) {
      invested += e.amountMinor;
    } else if (investmentIds.contains(e.fromAccountId) &&
        !investmentIds.contains(e.toAccountId)) {
      invested -= e.amountMinor;
    }
  }

  final categories = <(String, MoneyBucket, int)>[
    if (principal > 0) (loanPrincipalLabel, MoneyBucket.needs, principal),
    for (final x in by.entries)
      (
        names[x.key]!,
        bucketOf(x.key, group: groups[x.key], chosen: chosen),
        x.value,
      ),
  ]..sort((a, b) => b.$3.compareTo(a.$3));
  int total(MoneyBucket b) =>
      categories.fold(0, (s, c) => c.$2 == b ? s + c.$3 : s);

  // A category can be put under "kept", for savings entered as spending.
  return MoneySplit(
    incomeMinor: income,
    needsMinor: total(MoneyBucket.needs),
    wantsMinor: total(MoneyBucket.wants),
    unsortedMinor: total(MoneyBucket.unsorted),
    emiMinor: emi,
    investedMinor: invested + total(MoneyBucket.kept),
    extraLoanMinor: extra,
    categories: categories,
  );
}

const loanPrincipalLabel = 'Loan EMIs (principal)';
