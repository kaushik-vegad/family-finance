// Safe-to-spend and cash-flow forecast.
//
// Pure Dart (no Flutter or Supabase imports) so the rules can be unit tested.
// Amounts are integer minor units (paise/cents), like the rest of the app.
//
// What the forecast counts, on the money you can spend now (bank, cash and
// wallet accounts):
//   * recurring income, expenses and transfers that come due,
//   * unpaid credit-card statements on their due dates.
// It does not guess ordinary day-to-day spending, and spending on a card is
// only counted once it is on a statement.

import 'credit_card_statement.dart';
import 'recurring_transaction.dart';

DateTime forecastDate(DateTime value) =>
    DateTime(value.year, value.month, value.day);

/// Whole days from [from] to [to], safe across daylight-saving changes.
int daysBetween(DateTime from, DateTime to) => DateTime.utc(to.year, to.month, to.day)
    .difference(DateTime.utc(from.year, from.month, from.day))
    .inDays;

int _daysInMonth(int year, int month) => DateTime(year, month + 1, 0).day;

/// The occurrence after [current]. Monthly and yearly schedules keep their
/// original day of the month, shortened for short months (31st becomes 30th
/// or 28th), the same way the database does it.
DateTime nextOccurrence(
  DateTime current,
  String frequency,
  int intervalCount,
  int anchorDay,
) {
  final step = intervalCount < 1 ? 1 : intervalCount;
  if (frequency == 'weekly') {
    return DateTime(current.year, current.month, current.day + 7 * step);
  }
  final months = frequency == 'yearly' ? 12 * step : step;
  final total = current.year * 12 + (current.month - 1) + months;
  final year = total ~/ 12;
  final month = total % 12 + 1;
  final last = _daysInMonth(year, month);
  return DateTime(year, month, anchorDay < last ? anchorDay : last);
}

/// One expected movement of spendable money.
class ForecastEvent {
  const ForecastEvent({
    required this.date,
    required this.amountMinor,
    required this.label,
    required this.kind,
    this.fromAccountId,
    this.toAccountId,
  });

  final DateTime date;

  /// The account the money leaves, and where it goes, when known.
  final String? fromAccountId;
  final String? toAccountId;

  /// Positive = money in, negative = money out.
  final int amountMinor;
  final String label;

  /// 'income', 'expense', 'transfer' or 'card'.
  final String kind;

  bool get isInflow => amountMinor > 0;
}

String _recurringLabel(RecurringTransaction item) {
  final description = item.description?.trim() ?? '';
  if (description.isNotEmpty) return description;
  if (item.category.trim().isNotEmpty) return item.category.trim();
  switch (item.type) {
    case 'income':
      return 'Income';
    case 'transfer':
      return 'Transfer';
    default:
      return 'Expense';
  }
}

/// Expected movements of spendable money from recurring schedules, from
/// [today] to [endDate] inclusive. [spendableAccountIds] are the accounts
/// whose money counts as spendable. Something overdue is counted once, today.
List<ForecastEvent> recurringForecastEvents(
  List<RecurringTransaction> items, {
  required DateTime today,
  required DateTime endDate,
  required Set<String> spendableAccountIds,
}) {
  final start = forecastDate(today);
  final end = forecastDate(endDate);
  final events = <ForecastEvent>[];

  for (final item in items) {
    if (!item.isActive || item.amountMinor <= 0) continue;

    var delta = 0;
    switch (item.type) {
      case 'income':
        if (spendableAccountIds.contains(item.accountId)) {
          delta = item.amountMinor;
        }
      case 'transfer':
        if (spendableAccountIds.contains(item.accountId)) {
          delta -= item.amountMinor;
        }
        final target = item.transferAccountId;
        if (target != null && spendableAccountIds.contains(target)) {
          delta += item.amountMinor;
        }
      default:
        if (spendableAccountIds.contains(item.accountId)) {
          delta = -item.amountMinor;
        }
    }
    if (delta == 0) continue;

    final label = _recurringLabel(item);
    var due = forecastDate(item.nextDueDate);
    var first = true;
    for (var guard = 0; guard < 400; guard++) {
      if (due.isAfter(end)) break;
      final last = item.endDate;
      if (last != null && due.isAfter(forecastDate(last))) break;

      if (due.isBefore(start)) {
        // Overdue: only the first missed occurrence is waiting to be posted.
        if (first) {
          events.add(ForecastEvent(
            date: start,
            amountMinor: delta,
            label: label,
            kind: item.type,
            fromAccountId: item.accountId,
            toAccountId: item.transferAccountId,
          ));
        }
      } else {
        events.add(ForecastEvent(
          date: due,
          amountMinor: delta,
          label: label,
          kind: item.type,
          fromAccountId: item.accountId,
          toAccountId: item.transferAccountId,
        ));
      }
      first = false;
      due = nextOccurrence(
        due,
        item.frequency,
        item.intervalCount,
        item.startDate.day,
      );
    }
  }
  return events;
}

/// Unpaid credit-card statements as money going out on their due dates.
/// A card is skipped when it is in [skipAccountIds] (it already has a
/// recurring payment, so counting the statement too would count it twice).
List<ForecastEvent> cardBillEvents(
  List<CreditCardStatement> statements, {
  required DateTime today,
  required DateTime endDate,
  Set<String> skipAccountIds = const {},
  Map<String, String> accountNames = const {},
}) {
  final start = forecastDate(today);
  final end = forecastDate(endDate);
  final events = <ForecastEvent>[];
  for (final statement in statements) {
    if (statement.status == StatementStatus.paid) continue;
    if (statement.remainingMinor <= 0) continue;
    if (skipAccountIds.contains(statement.accountId)) continue;
    final due = forecastDate(statement.dueDate);
    final date = due.isBefore(start) ? start : due;
    if (date.isAfter(end)) continue;
    final name = accountNames[statement.accountId];
    events.add(ForecastEvent(
      date: date,
      amountMinor: -statement.remainingMinor,
      label: name == null || name.isEmpty ? 'Card bill' : '$name bill',
      kind: 'card',
      toAccountId: statement.accountId,
    ));
  }
  return events;
}

class ForecastDay {
  const ForecastDay({
    required this.date,
    required this.balanceMinor,
    required this.changeMinor,
  });

  final DateTime date;

  /// Spendable money at the end of this day.
  final int balanceMinor;

  /// Net of the events on this day.
  final int changeMinor;
}

class CashForecast {
  const CashForecast({
    required this.openingMinor,
    required this.days,
    required this.events,
    required this.lowestMinor,
    required this.lowestDate,
    required this.firstNegativeDate,
  });

  final int openingMinor;

  /// One entry per day, today first.
  final List<ForecastDay> days;

  /// Events inside the horizon, oldest first.
  final List<ForecastEvent> events;
  final int lowestMinor;
  final DateTime lowestDate;
  final DateTime? firstNegativeDate;

  int get endMinor => days.isEmpty ? openingMinor : days.last.balanceMinor;
}

CashForecast buildCashForecast({
  required DateTime today,
  required int horizonDays,
  required int openingMinor,
  required List<ForecastEvent> events,
}) {
  final start = forecastDate(today);
  final length = horizonDays < 1 ? 1 : horizonDays;
  final changes = List<int>.filled(length + 1, 0);
  final inside = <ForecastEvent>[];

  for (final event in events) {
    final index = daysBetween(start, event.date);
    if (index < 0 || index > length) continue;
    changes[index] += event.amountMinor;
    inside.add(event);
  }
  inside.sort((a, b) {
    final byDate = a.date.compareTo(b.date);
    if (byDate != 0) return byDate;
    return a.amountMinor.compareTo(b.amountMinor);
  });

  final days = <ForecastDay>[];
  var balance = openingMinor;
  var lowest = openingMinor;
  var lowestDate = start;
  DateTime? firstNegative;
  for (var i = 0; i <= length; i++) {
    balance += changes[i];
    final date = DateTime(start.year, start.month, start.day + i);
    days.add(ForecastDay(
      date: date,
      balanceMinor: balance,
      changeMinor: changes[i],
    ));
    if (i == 0 || balance < lowest) {
      lowest = balance;
      lowestDate = date;
    }
    if (balance < 0 && firstNegative == null) firstNegative = date;
  }

  return CashForecast(
    openingMinor: openingMinor,
    days: days,
    events: inside,
    lowestMinor: lowest,
    lowestDate: lowestDate,
    firstNegativeDate: firstNegative,
  );
}

class SafeToSpend {
  const SafeToSpend({
    required this.amountMinor,
    required this.untilDate,
    required this.dayCount,
    required this.perDayMinor,
    required this.committedMinor,
    required this.incomeMinor,
  });

  /// What can be spent now without the balance going below zero on any day up
  /// to [untilDate]. Negative means a shortfall.
  final int amountMinor;
  final DateTime untilDate;

  /// Days from today to [untilDate], both included.
  final int dayCount;
  final int perDayMinor;

  /// Bills and other money out between today and [untilDate].
  final int committedMinor;

  /// Money expected in between today and [untilDate].
  final int incomeMinor;

  bool get isShortfall => amountMinor < 0;
}

/// Safe to spend until [untilDate]: the lowest projected balance on any day
/// from today to then. Income that arrives later does not help earlier days.
SafeToSpend computeSafeToSpend(CashForecast forecast, DateTime untilDate) {
  final start = forecast.days.first.date;
  var last = daysBetween(start, untilDate);
  if (last < 0) last = 0;
  if (last > forecast.days.length - 1) last = forecast.days.length - 1;

  var lowest = forecast.days.first.balanceMinor;
  for (var i = 0; i <= last; i++) {
    if (forecast.days[i].balanceMinor < lowest) {
      lowest = forecast.days[i].balanceMinor;
    }
  }

  var committed = 0;
  var income = 0;
  for (final event in forecast.events) {
    if (daysBetween(start, event.date) > last) continue;
    if (event.amountMinor < 0) {
      committed += -event.amountMinor;
    } else {
      income += event.amountMinor;
    }
  }

  final count = last + 1;
  return SafeToSpend(
    amountMinor: lowest,
    untilDate: forecast.days[last].date,
    dayCount: count,
    perDayMinor: lowest > 0 ? lowest ~/ count : 0,
    committedMinor: committed,
    incomeMinor: income,
  );
}

/// The date of the next money-in after today, if there is one.
DateTime? nextIncomeDate(List<ForecastEvent> events, DateTime today) {
  final start = forecastDate(today);
  DateTime? best;
  for (final event in events) {
    if (!event.isInflow || event.kind != 'income') continue;
    if (!event.date.isAfter(start)) continue;
    if (best == null || event.date.isBefore(best)) best = event.date;
  }
  return best;
}

/// Last day of the month that [today] is in.
DateTime endOfMonth(DateTime today) =>
    DateTime(today.year, today.month + 1, 0);
