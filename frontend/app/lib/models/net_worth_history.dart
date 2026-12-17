// Net worth over time, worked out from the records you already have.
//
// Pure Dart (no Flutter or Supabase imports) so it can be unit tested.
// Amounts are integer minor units (paise/cents).
//
// An account's balance on a date is its opening balance plus every
// transaction up to that date, exactly as the app's own balance is worked out
// (income adds, expense subtracts, a transfer moves money between accounts,
// and a reversal is just another transaction that cancels the first). An
// investment with a typed-in value counts at that value. Accounts count as an
// asset when their balance is positive and as a liability when it is negative.
//
// An account only counts from the day it started to be tracked: the day it was
// created, or its earliest transaction if that is older.

import 'investment.dart';

DateTime _day(DateTime value) => DateTime(value.year, value.month, value.day);

class HistoryAccount {
  const HistoryAccount({
    required this.id,
    required this.type,
    required this.openingMinor,
    required this.createdAt,
    this.name = '',
  });

  final String id;
  final String name;
  final String type;
  final int openingMinor;
  final DateTime createdAt;
}

/// A change to one account's balance on one day.
class BalanceEvent {
  const BalanceEvent(this.accountId, this.date, this.deltaMinor);

  final String accountId;
  final DateTime date;
  final int deltaMinor;
}

/// The balance changes a transaction causes (one for income and expense, two
/// for a transfer).
List<BalanceEvent> balanceEventsFor({
  required String type,
  required String accountId,
  required String? transferAccountId,
  required int amountMinor,
  required DateTime date,
}) {
  final day = _day(date);
  switch (type) {
    case 'income':
      return [BalanceEvent(accountId, day, amountMinor)];
    case 'expense':
      return [BalanceEvent(accountId, day, -amountMinor)];
    case 'transfer':
      return [
        BalanceEvent(accountId, day, -amountMinor),
        if (transferAccountId != null)
          BalanceEvent(transferAccountId, day, amountMinor),
      ];
    default:
      return const [];
  }
}

class NetWorthPoint {
  const NetWorthPoint({
    required this.date,
    required this.assetsMinor,
    required this.liabilitiesMinor,
  });

  final DateTime date;

  /// Sum of positive balances.
  final int assetsMinor;

  /// Sum of negative balances, as a positive number.
  final int liabilitiesMinor;

  int get netMinor => assetsMinor - liabilitiesMinor;
}

/// The dates to measure on: the end of each of the previous months, and today
/// for the current one, oldest first. [months] counts the current month.
List<DateTime> historyDates(DateTime today, int months) {
  final now = _day(today);
  final count = months < 1 ? 1 : months;
  return [
    for (var back = count - 1; back >= 1; back--)
      DateTime(now.year, now.month - back + 1, 0),
    now,
  ];
}

/// Net worth on each of [dates] (oldest first) for the given accounts, which
/// should all be in one currency.
List<NetWorthPoint> computeNetWorthSeries({
  required List<HistoryAccount> accounts,
  required List<BalanceEvent> events,
  required List<Valuation> valuations,
  required List<DateTime> dates,
}) {
  final eventsByAccount = <String, List<BalanceEvent>>{};
  for (final event in events) {
    (eventsByAccount[event.accountId] ??= []).add(event);
  }
  final valuationsByAccount = <String, List<Valuation>>{};
  for (final valuation in valuations) {
    (valuationsByAccount[valuation.accountId] ??= []).add(valuation);
  }

  final assets = List<int>.filled(dates.length, 0);
  final liabilities = List<int>.filled(dates.length, 0);

  for (final account in accounts) {
    final list = [...?eventsByAccount[account.id]]
      ..sort((a, b) => a.date.compareTo(b.date));
    final values = [...?valuationsByAccount[account.id]]
      ..sort((a, b) => a.date.compareTo(b.date));

    var start = _day(account.createdAt);
    if (list.isNotEmpty && list.first.date.isBefore(start)) {
      start = list.first.date;
    }

    var balance = account.openingMinor;
    var next = 0;
    var valueIndex = 0;
    int? latestValue;

    for (var i = 0; i < dates.length; i++) {
      final date = _day(dates[i]);
      while (next < list.length && !list[next].date.isAfter(date)) {
        balance += list[next].deltaMinor;
        next++;
      }
      while (valueIndex < values.length &&
          !_day(values[valueIndex].date).isAfter(date)) {
        latestValue = values[valueIndex].valueMinor;
        valueIndex++;
      }
      if (date.isBefore(start)) continue;

      final shown = account.type == 'investment' && latestValue != null
          ? latestValue
          : balance;
      if (shown > 0) {
        assets[i] += shown;
      } else if (shown < 0) {
        liabilities[i] += -shown;
      }
    }
  }

  return [
    for (var i = 0; i < dates.length; i++)
      NetWorthPoint(
        date: _day(dates[i]),
        assetsMinor: assets[i],
        liabilitiesMinor: liabilities[i],
      ),
  ];
}

/// What each account counts for on [date], worked out the same way as
/// [computeNetWorthSeries]: positive values are things you own, negative
/// values are things you owe. Accounts that did not exist yet, or are at
/// zero, are left out. Owned values are listed largest first, then owed.
List<(HistoryAccount, int)> accountValuesOn({
  required List<HistoryAccount> accounts,
  required List<BalanceEvent> events,
  required List<Valuation> valuations,
  required DateTime date,
}) {
  final result = <(HistoryAccount, int)>[];
  for (final account in accounts) {
    final point = computeNetWorthSeries(
      accounts: [account],
      events: [
        for (final e in events)
          if (e.accountId == account.id) e,
      ],
      valuations: [
        for (final v in valuations)
          if (v.accountId == account.id) v,
      ],
      dates: [date],
    ).single;
    final value = point.netMinor;
    if (value != 0) result.add((account, value));
  }
  result.sort((a, b) => b.$2.abs().compareTo(a.$2.abs()));
  return result;
}

/// How net worth moved between the first and last point of a series.
class NetWorthSummary {
  const NetWorthSummary({
    required this.currentMinor,
    required this.changeSinceLastMonthMinor,
    required this.changeOverPeriodMinor,
    required this.changeOverPeriodFraction,
    required this.highest,
    required this.lowest,
  });

  final int currentMinor;
  final int? changeSinceLastMonthMinor;
  final int? changeOverPeriodMinor;

  /// Over the period, as a fraction of where it started; null when it started
  /// at zero or below.
  final double? changeOverPeriodFraction;
  final NetWorthPoint highest;
  final NetWorthPoint lowest;
}

NetWorthSummary? summariseNetWorth(List<NetWorthPoint> points) {
  if (points.isEmpty) return null;
  var highest = points.first;
  var lowest = points.first;
  for (final point in points) {
    if (point.netMinor > highest.netMinor) highest = point;
    if (point.netMinor < lowest.netMinor) lowest = point;
  }
  final last = points.last;
  final first = points.first;
  return NetWorthSummary(
    currentMinor: last.netMinor,
    changeSinceLastMonthMinor: points.length >= 2
        ? last.netMinor - points[points.length - 2].netMinor
        : null,
    changeOverPeriodMinor:
        points.length >= 2 ? last.netMinor - first.netMinor : null,
    changeOverPeriodFraction: points.length >= 2 && first.netMinor > 0
        ? (last.netMinor - first.netMinor) / first.netMinor
        : null,
    highest: highest,
    lowest: lowest,
  );
}
