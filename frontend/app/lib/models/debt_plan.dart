// Getting out of debt: which loan to pay extra on, and when all are gone.
//
// Every EMI goes on being paid. The extra goes to one loan at a time, and when
// a loan is finished its EMI is added to the extra for the next one. That is
// what makes the plan faster than paying the EMIs alone.
//
// Pure Dart, integer minor units, so it can be tested. Interest is counted by
// the month, which is within a few rupees of a lender's daily count.

import 'loan_math.dart' show monthlyInterestMinor;

enum DebtOrder {
  /// The dearest loan first: pays the least interest.
  highestInterest,

  /// The smallest balance first: the first loan is gone soonest.
  smallestLoan,
}

class Debt {
  const Debt({
    required this.id,
    required this.name,
    required this.balanceMinor,
    required this.rateBps,
    required this.emiMinor,
    this.startsIn = 0,
    this.takesExtra = true,
  });

  final String id;
  final String name;
  final int balanceMinor;
  final int rateBps;

  /// What is paid every month anyway; 0 when nothing is fixed.
  final int emiMinor;

  /// Months until its next payment, counted from the plan's first month.
  final int startsIn;

  /// False for a card EMI: it runs out by itself.
  final bool takesExtra;

  /// The EMI does not even pay the interest.
  bool get growing =>
      balanceMinor > 0 &&
      emiMinor <= monthlyInterestMinor(balanceMinor, rateBps) &&
      rateBps > 0;
}

class DebtPlan {
  const DebtPlan({
    required this.paidOffIn,
    required this.interestMinor,
    required this.order,
  });

  /// For each loan, the month it ends (0 is the plan's first month). A loan
  /// that never ends is left out.
  final Map<String, int> paidOffIn;
  final int interestMinor;

  /// The loans in the order they are finished; ones that never are come last.
  final List<Debt> order;

  bool get finishes => paidOffIn.length == order.length;

  /// The month the last loan ends.
  int? get lastMonth => !finishes || paidOffIn.isEmpty
      ? null
      : paidOffIn.values.reduce((a, b) => a > b ? a : b);

  int? get firstFinished => paidOffIn.isEmpty
      ? null
      : paidOffIn.values.reduce((a, b) => a < b ? a : b);
}

List<Debt> _sorted(Iterable<Debt> debts, DebtOrder order) =>
    debts.toList()
      ..sort((a, b) {
        final byRate = b.rateBps.compareTo(a.rateBps);
        final bySize = a.balanceMinor.compareTo(b.balanceMinor);
        final first = order == DebtOrder.highestInterest ? byRate : bySize;
        if (first != 0) return first;
        final second = order == DebtOrder.highestInterest ? bySize : byRate;
        return second != 0 ? second : a.id.compareTo(b.id);
      });

/// The loan to pay extra on now.
Debt? extraGoesTo(Iterable<Debt> debts, DebtOrder order) => _sorted(
        debts.where((d) => d.takesExtra && d.balanceMinor > 0), order)
    .firstOrNull;

/// Pays [debts] month by month. With [rollOver] off and no extra, this is what
/// happens when only the EMIs are paid.
DebtPlan planDebts(
  List<Debt> debts, {
  required DebtOrder order,
  int extraMinor = 0,
  bool rollOver = true,
  int maxMonths = 600,
}) {
  final all = [
    for (final d in debts)
      if (d.balanceMinor > 0) d,
  ];
  final targets = _sorted(all.where((d) => d.takesExtra), order);
  final left = {for (final d in all) d.id: d.balanceMinor};
  final ended = <String, int>{};
  var interest = 0;

  for (var month = 0; month < maxMonths && ended.length < all.length; month++) {
    var pool = extraMinor < 0 ? 0 : extraMinor;
    for (final d in all) {
      final owed = left[d.id]!;
      if (owed <= 0) {
        // Its EMI is free now.
        if (rollOver) pool += d.emiMinor;
        continue;
      }
      if (month < d.startsIn) continue;
      final cost = monthlyInterestMinor(owed, d.rateBps);
      interest += cost;
      final due = owed + cost;
      // Lenders add the last few rupees to the final EMI.
      final pays = due - d.emiMinor <= d.emiMinor ~/ 50 ? due : d.emiMinor;
      left[d.id] = due - pays;
      if (rollOver && pays < d.emiMinor) pool += d.emiMinor - pays;
    }
    for (final d in targets) {
      if (pool <= 0) break;
      final owed = left[d.id]!;
      if (owed <= 0) continue;
      final pays = owed < pool ? owed : pool;
      left[d.id] = owed - pays;
      pool -= pays;
    }
    for (final d in all) {
      if (left[d.id]! <= 0) ended.putIfAbsent(d.id, () => month);
    }
  }

  final places = {for (var i = 0; i < targets.length; i++) targets[i].id: i};
  return DebtPlan(
    paidOffIn: ended,
    interestMinor: interest,
    order: all
      ..sort((a, b) {
        final byEnd = (ended[a.id] ?? maxMonths)
            .compareTo(ended[b.id] ?? maxMonths);
        return byEnd != 0
            ? byEnd
            : (places[a.id] ?? 999).compareTo(places[b.id] ?? 999);
      }),
  );
}

/// What can go to loans without running short.
class SafeExtra {
  const SafeExtra({
    required this.targetMinor,
    required this.haveMinor,
    required this.surplusMinor,
    required this.monthlyMinor,
    required this.onceMinor,
  });

  /// The safety money wanted: so many months of needs.
  final int targetMinor;

  /// What is in bank, cash and wallets, less what the cards are owed.
  final int haveMinor;

  /// Left over in an average month. Negative when more is spent than earned.
  final int surplusMinor;

  /// Safe to pay on a loan every month.
  final int monthlyMinor;

  /// Safe to pay once, now: what is above the safety money.
  final int onceMinor;

  bool get safetyFull => haveMinor >= targetMinor;
  int get missingMinor => safetyFull ? 0 : targetMinor - haveMinor;
}

/// Until there is one month of needs in hand, everything left over goes to
/// safety money. After that half goes to it and half to the loans, and once it
/// is full, all of it. Rounded down to a hundred.
SafeExtra safeExtra({
  required int surplusMinor,
  required int needsMinor,
  required int spendableMinor,
  required int cardOwedMinor,
  required int safetyMonths,
}) {
  int hundreds(int minor) => minor <= 0 ? 0 : minor ~/ 10000 * 10000;
  final have = spendableMinor - cardOwedMinor;
  final target = needsMinor * safetyMonths;
  final full = have >= target;
  return SafeExtra(
    targetMinor: target,
    haveMinor: have < 0 ? 0 : have,
    surplusMinor: surplusMinor,
    monthlyMinor: full
        ? hundreds(surplusMinor)
        : have >= needsMinor
            ? hundreds(surplusMinor ~/ 2)
            : 0,
    onceMinor: full ? hundreds(have - target) : 0,
  );
}

/// What the extra payments made so far do for one loan.
class ExtraEffect {
  const ExtraEffect({required this.interestSavedMinor, required this.monthsSooner});

  final int interestSavedMinor;
  final int monthsSooner;
}

/// Compares the loan as it is with how it would be without its extra payments:
/// each one, with the interest it has already saved, still owed. [extras] are
/// (amount, months ago). Null when that cannot be worked out, as when the EMI
/// was lowered after an extra payment and would no longer clear the loan.
ExtraEffect? effectOfExtras({
  required int owedMinor,
  required int rateBps,
  required int emiMinor,
  required List<(int, int)> extras,
}) {
  if (extras.isEmpty || emiMinor <= 0 || owedMinor <= 0) return null;
  var paid = 0;
  var grown = 0;
  for (final (amount, ago) in extras) {
    var value = amount;
    for (var i = 0; i < ago && i < 600; i++) {
      value += monthlyInterestMinor(value, rateBps);
    }
    paid += amount;
    grown += value;
  }
  DebtPlan run(int owed) => planDebts([
        Debt(
            id: 'x',
            name: '',
            balanceMinor: owed,
            rateBps: rateBps,
            emiMinor: emiMinor),
      ], order: DebtOrder.highestInterest, rollOver: false);
  final now = run(owedMinor);
  final without = run(owedMinor + grown);
  if (!now.finishes || !without.finishes) return null;
  return ExtraEffect(
    interestSavedMinor:
        without.interestMinor - now.interestMinor + grown - paid,
    monthsSooner: without.lastMonth! - now.lastMonth!,
  );
}

enum EmiLoad { fine, high, tooHigh }

/// EMIs as a share of income: up to 30% is comfortable, above 40% leaves
/// little for anything going wrong. A guide, not a lender's rule.
EmiLoad emiLoad(int emiMinor, int incomeMinor) =>
    emiMinor * 10 > incomeMinor * 4
        ? EmiLoad.tooHigh
        : emiMinor * 10 > incomeMinor * 3
            ? EmiLoad.high
            : EmiLoad.fine;
