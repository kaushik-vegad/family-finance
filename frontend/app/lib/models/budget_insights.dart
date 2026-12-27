// Pure budget calculations, kept free of Flutter and Supabase so they can be
// unit tested. All money values are integer minor units.

import 'money_rule.dart' show MoneyEntry;

/// How a category is tracking against its monthly limit.
enum BudgetAlertLevel { onTrack, near, over }

/// 80% of the limit is "near", 100% or more is "over".
BudgetAlertLevel budgetAlertLevel({required int spent, required int limit}) {
  if (limit <= 0) return BudgetAlertLevel.onTrack;
  if (spent >= limit) return BudgetAlertLevel.over;
  // Integer maths: spent / limit >= 0.8  <=>  spent * 5 >= limit * 4.
  if (spent * 5 >= limit * 4) return BudgetAlertLevel.near;
  return BudgetAlertLevel.onTrack;
}

/// Spending pace for a month that is still in progress.
class BudgetPace {
  const BudgetPace({
    required this.daysLeft,
    required this.dailyAllowance,
    required this.projected,
    required this.willOverspend,
    required this.hasProjection,
  });

  /// Days remaining in the month, counting today.
  final int daysLeft;

  /// What can still be spent per day without breaking the limit (0 when the
  /// limit is already used up).
  final int dailyAllowance;

  /// Month-end spending if the current daily rate continues.
  final int projected;

  /// True when [projected] exceeds the limit but the limit is not yet reached.
  final bool willOverspend;

  /// False in the first days of the month, when a projection is too noisy.
  final bool hasProjection;
}

/// Returns null unless [month] is the month containing [today].
BudgetPace? budgetPace({
  required DateTime month,
  required DateTime today,
  required int spent,
  required int limit,
  int minDaysForProjection = 3,
}) {
  if (month.year != today.year || month.month != today.month) return null;
  if (limit <= 0) return null;

  final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
  final day = today.day;
  final daysLeft = daysInMonth - day + 1;
  final remaining = limit - spent;
  final allowance = remaining <= 0 ? 0 : (remaining / daysLeft).floor();

  final hasProjection = day >= minDaysForProjection;
  final projected = (spent * daysInMonth / day).round();
  final willOverspend = hasProjection && spent < limit && projected > limit;

  return BudgetPace(
    daysLeft: daysLeft,
    dailyAllowance: allowance,
    projected: projected,
    willOverspend: willOverspend,
    hasProjection: hasProjection,
  );
}

/// One expense row used for averages.
class BudgetSpendRow {
  const BudgetSpendRow({
    required this.category,
    required this.amountMinor,
    required this.monthKey,
  });

  final String category;
  final int amountMinor;

  /// e.g. "2026-11"
  final String monthKey;
}

/// Average monthly spend per normalised (trimmed, lower-case) category.
///
/// The divisor is the number of months in [rows] that contain any spending, so
/// a new user with one month of history is not averaged down by empty months.
Map<String, int> averageMonthlySpend(List<BudgetSpendRow> rows) {
  if (rows.isEmpty) return {};
  final months = rows.map((row) => row.monthKey).toSet().length;
  final divisor = months < 1 ? 1 : months;
  final totals = <String, int>{};
  for (final row in rows) {
    final key = row.category.trim().toLowerCase();
    totals[key] = (totals[key] ?? 0) + row.amountMinor;
  }
  return totals.map((key, total) => MapEntry(key, (total / divisor).round()));
}

/// "2026-12" for the month containing [date].
String budgetMonthKey(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}';

/// One category's budget in one month.
class BudgetMonthRecord {
  const BudgetMonthRecord({required this.limit, required this.rollover});

  final int limit;

  /// When true, what is left of this month (or the overspend) flows into the
  /// next month.
  final bool rollover;
}

/// The amount carried INTO [month] for one category.
///
/// Walks forward from up to [maxMonths] months back. A month with no budget, or
/// with rollover switched off, passes nothing on. Otherwise it passes on
/// `limit + carried_in - spent`, which is negative after an overspend.
/// [records] and [spent] are keyed by [budgetMonthKey].
int rolloverCarry({
  required DateTime month,
  required Map<String, BudgetMonthRecord> records,
  required Map<String, int> spent,
  int maxMonths = 12,
}) {
  var carry = 0;
  for (var back = maxMonths; back >= 1; back--) {
    final key = budgetMonthKey(DateTime(month.year, month.month - back));
    final record = records[key];
    if (record == null || !record.rollover) {
      carry = 0;
    } else {
      carry = record.limit + carry - (spent[key] ?? 0);
    }
  }
  return carry;
}

/// What every category starts a month with.
class CarryOver {
  const CarryOver({required this.carried, required this.spentElsewhere});

  /// Carried in, by category; negative after an overspend.
  final Map<String, int> carried;

  /// Left over last month but not carried, because that money went on other
  /// things.
  final Map<String, int> spentElsewhere;
}

/// Like [rolloverCarry], for all categories together, and never more than the
/// money that was really left.
///
/// A budget is only a plan: 300 left of groceries is no help when it went on
/// something else. So each month the left-overs together are held to what came
/// in less everything that went out ([moneyLeft], by month), plus what was
/// carried into it. A month without income has no such figure; then spending
/// over budget, or with no budget at all, is taken off instead. When it is not
/// enough for all, every category loses the same share.
///
/// [records] and [spent] are by category, then by [budgetMonthKey].
CarryOver realCarryOver({
  required DateTime month,
  required Map<String, Map<String, BudgetMonthRecord>> records,
  required Map<String, Map<String, int>> spent,
  required Map<String, int> moneyLeft,
  int maxMonths = 12,
}) {
  var carry = <String, int>{};
  var elsewhere = <String, int>{};
  for (var back = maxMonths; back >= 1; back--) {
    final key = budgetMonthKey(DateTime(month.year, month.month - back));
    final before = carry.values.fold<int>(0, (s, c) => s + c);
    final next = <String, int>{};
    var over = 0;
    for (final category in {...records.keys, ...spent.keys}) {
      final record = records[category]?[key];
      final used = spent[category]?[key] ?? 0;
      if (record != null && record.rollover) {
        next[category] = record.limit + (carry[category] ?? 0) - used;
      } else {
        // Under one budget can pay for over another.
        over += used - (record?.limit ?? 0);
      }
    }
    var left = 0;
    var short = 0;
    for (final c in next.values) {
      if (c > 0) left += c;
      if (c < 0) short -= c;
    }
    final cash = moneyLeft[key];
    // A category that is short already starts lower, so that much of the
    // left-overs is spoken for once, not twice.
    var most = cash != null
        ? before + cash + short
        : over > 0
            ? left - over
            : left;
    if (most < 0) most = 0;
    elsewhere = {};
    if (left > most) {
      var given = 0;
      final positive = [
        for (final e in next.entries)
          if (e.value > 0) e.key,
      ]..sort((a, b) => next[b]!.compareTo(next[a]!));
      for (final category in positive.reversed) {
        final was = next[category]!;
        // The largest takes what rounding leaves.
        final now =
            category == positive.first ? most - given : was * most ~/ left;
        given += now;
        next[category] = now;
        elsewhere[category] = was - now;
      }
    }
    carry = {
      for (final e in next.entries)
        if (e.value != 0) e.key: e.value,
    };
  }
  return CarryOver(carried: carry, spentElsewhere: elsewhere);
}

/// What came in less everything that went out, for each month that has income:
/// spending, and money moved from [spendableIds] (bank, cash, wallets) into
/// [putAwayIds] (investments, loans, money lent), less what came back.
Map<String, int> moneyLeftByMonth(
  Iterable<MoneyEntry> entries, {
  required Set<String> spendableIds,
  required Set<String> putAwayIds,
}) {
  final left = <String, int>{};
  final earned = <String>{};
  for (final e in entries) {
    final key = budgetMonthKey(e.date);
    var change = 0;
    if (e.type == 'income') {
      change = e.amountMinor;
      if (change > 0) earned.add(key);
    } else if (e.type == 'expense') {
      change = -e.amountMinor;
    } else if (spendableIds.contains(e.fromAccountId) &&
        putAwayIds.contains(e.toAccountId)) {
      change = -e.amountMinor;
    } else if (putAwayIds.contains(e.fromAccountId) &&
        spendableIds.contains(e.toAccountId)) {
      change = e.amountMinor;
    }
    left[key] = (left[key] ?? 0) + change;
  }
  return {for (final key in earned) key: left[key]!};
}

/// How much more the budgets still allow than there is money for; 0 when
/// there is enough.
int budgetShortfall({
  required Iterable<int> leftInBudgets,
  required int spendableMinor,
  required int cardOwedMinor,
}) {
  final planned = leftInBudgets.fold<int>(0, (s, l) => l > 0 ? s + l : s);
  final have = spendableMinor - cardOwedMinor;
  final short = planned - (have > 0 ? have : 0);
  return short > 0 ? short : 0;
}
