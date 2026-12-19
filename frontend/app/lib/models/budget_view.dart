// The figures the Budget page shows, worked out from budgets and spending:
// which group a budget is in, whether it is on pace, what is free to spend,
// what a rebalance would move, and the amount to suggest for a new budget.
//
// Pure Dart so it can be unit tested.

enum BudgetGroup { fixed, flexible, occasional }

BudgetGroup budgetGroupOf(Object? value) => switch (value?.toString()) {
      'fixed' => BudgetGroup.fixed,
      'occasional' => BudgetGroup.occasional,
      _ => BudgetGroup.flexible,
    };

String budgetGroupLabel(BudgetGroup group) => switch (group) {
      BudgetGroup.fixed => 'Fixed',
      BudgetGroup.flexible => 'Flexible',
      BudgetGroup.occasional => 'Occasional',
    };

String budgetGroupNote(BudgetGroup group) => switch (group) {
      BudgetGroup.fixed => 'bills & EMIs',
      BudgetGroup.flexible => 'day-to-day',
      BudgetGroup.occasional => 'set aside monthly',
    };

/// How a budget is doing: over, heading over at this pace, or on track.
enum PaceState { onTrack, headingOver, over }

/// How far through [month] [today] is, from 0 to 1: the share of the budget
/// an even pace would have used by now. A past month is 1, a future one 0.
double monthProgress(DateTime month, DateTime today) {
  final start = DateTime(month.year, month.month);
  final next = DateTime(month.year, month.month + 1);
  final day = DateTime(today.year, today.month, today.day);
  if (!day.isAfter(start.subtract(const Duration(days: 1)))) return 0;
  if (!day.isBefore(next)) return 1;
  final days = next.difference(start).inDays;
  return day.day / days;
}

/// Over when more was spent than there was. Heading over when, a few days
/// in, spending is running more than 10% ahead of an even pace and would
/// pass the budget by the month's end.
PaceState paceState({
  required int spent,
  required int available,
  required DateTime month,
  required DateTime today,
}) {
  if (available <= 0) return spent > 0 ? PaceState.over : PaceState.onTrack;
  if (spent > available) return PaceState.over;
  final progress = monthProgress(month, today);
  if (progress <= 0 || progress >= 1) return PaceState.onTrack;
  // Too early in the month to judge a pace.
  if (today.day < 3) return PaceState.onTrack;
  final evenPace = available * progress;
  final projected = spent / progress;
  if (spent > evenPace * 1.1 && projected > available) {
    return PaceState.headingOver;
  }
  return PaceState.onTrack;
}

/// Days left in [month] from [today], today included; 0 for a past month.
int daysLeftIn(DateTime month, DateTime today) {
  final next = DateTime(month.year, month.month + 1);
  final start = DateTime(month.year, month.month);
  final day = DateTime(today.year, today.month, today.day);
  if (day.isBefore(start)) return next.difference(start).inDays;
  if (!day.isBefore(next)) return 0;
  return next.difference(day).inDays;
}

/// A move that rebalances budgets: [amount] from [from] to [to], without
/// changing the total budgeted.
class RebalanceMove {
  const RebalanceMove(this.from, this.to, this.amount);

  final String from;
  final String to;
  final int amount;
}

/// One budget for [suggestRebalance]: its category, what it has, what it
/// spent.
class BudgetLine {
  const BudgetLine(this.category, this.available, this.spent);

  final String category;
  final int available;
  final int spent;

  int get left => available - spent;
}

/// The most useful single move: cover the budget that is furthest over from
/// the one with the most left, as much as the over-spend or what is left,
/// whichever is smaller. Null when nothing is over or nothing has room.
RebalanceMove? suggestRebalance(List<BudgetLine> lines) {
  final over = lines.where((l) => l.left < 0).toList()
    ..sort((a, b) => a.left.compareTo(b.left));
  final spare = lines.where((l) => l.left > 0).toList()
    ..sort((a, b) => b.left.compareTo(a.left));
  if (over.isEmpty || spare.isEmpty) return null;
  final need = -over.first.left;
  final amount = need < spare.first.left ? need : spare.first.left;
  if (amount <= 0) return null;
  return RebalanceMove(spare.first.category, over.first.category, amount);
}

/// A tidy amount to suggest for a budget from what is usually spent: rounded
/// up to ₹50 under ₹1,000, to ₹100 under ₹10,000, else to ₹500. 0 stays 0.
int suggestedBudgetMinor(int usualMinor) {
  if (usualMinor <= 0) return 0;
  final step = usualMinor < 100000
      ? 5000
      : usualMinor < 1000000
          ? 10000
          : 50000;
  return ((usualMinor + step - 1) ~/ step) * step;
}

/// The group a category most likely belongs in, from its name: bills, EMIs,
/// rent and investments are fixed; insurance, fees and festivals occasional.
BudgetGroup guessBudgetGroup(String category) {
  final name = category.toLowerCase();
  const fixed = [
    'rent', 'emi', 'loan', 'interest', 'sip', 'mutual fund', 'electricity',
    'internet', 'broadband', 'mobile', 'phone', 'maid', 'salary', 'water',
    'gas', 'subscription',
  ];
  const occasional = [
    'insurance', 'premium', 'school', 'fees', 'tuition', 'diwali', 'festival',
    'gift', 'vacation', 'travel', 'holiday', 'annual', 'tax', 'repair',
  ];
  if (occasional.any(name.contains)) return BudgetGroup.occasional;
  if (fixed.any(name.contains)) return BudgetGroup.fixed;
  return BudgetGroup.flexible;
}

/// True when a category's name says the money only moved between your own
/// accounts (a cash withdrawal, a self transfer), which is not spending.
bool looksLikeTransfer(String category) {
  final name = category.toLowerCase();
  return name.contains('withdraw') ||
      name.contains('atm') ||
      name.contains('self transfer') ||
      name.contains('own account') ||
      name == 'transfer' ||
      name.contains('credit card bill') ||
      name.contains('card payment');
}

/// True for a catch-all category that says little about where money went.
bool isVagueCategory(String category) {
  final name = category.trim().toLowerCase();
  return name == 'miscellaneous' ||
      name == 'misc' ||
      name == 'other' ||
      name == 'others' ||
      name == 'uncategorised' ||
      name == 'uncategorized' ||
      name == 'general';
}

/// Running total of [amounts] by day of the month (index 0 = day 1), for the
/// pace line: [amounts] maps a day (1..31) to what was spent that day.
List<int> cumulativeByDay(Map<int, int> amounts, int daysInMonth, int upToDay) {
  final out = <int>[];
  var total = 0;
  for (var day = 1; day <= upToDay && day <= daysInMonth; day++) {
    total += amounts[day] ?? 0;
    out.add(total);
  }
  return out;
}
