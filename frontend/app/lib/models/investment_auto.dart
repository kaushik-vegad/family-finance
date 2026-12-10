// Holdings that work out their own value.
//
// Pure Dart (no Flutter or Supabase imports) so it can be unit tested.
// Amounts are integer minor units (paise/cents).
//
// Two kinds:
//  * Interest-bearing (FD, RD, PPF, bonds ...): what was put in grows at a
//    yearly rate, simple or compounded, until the maturity date.
//  * Mutual funds: units held times the latest NAV.

import 'dart:math' as math;

import 'cash_forecast.dart' show daysBetween, forecastDate;
import 'investment.dart';

const compoundingOptions = <String>[
  'simple',
  'monthly',
  'quarterly',
  'half_yearly',
  'yearly',
];

String compoundingLabel(String? value) {
  switch (value) {
    case 'simple':
      return 'Simple interest';
    case 'monthly':
      return 'Compounded monthly';
    case 'quarterly':
      return 'Compounded quarterly';
    case 'half_yearly':
      return 'Compounded half-yearly';
    case 'yearly':
      return 'Compounded yearly';
    default:
      return 'Compounded quarterly';
  }
}

/// Compounding periods in a year; 0 means simple interest.
int periodsPerYear(String? compounding) {
  switch (compounding) {
    case 'simple':
      return 0;
    case 'monthly':
      return 12;
    case 'half_yearly':
      return 2;
    case 'yearly':
      return 1;
    default:
      return 4;
  }
}

/// Asset types where an interest rate makes sense.
bool isInterestType(String? assetType) =>
    assetType == 'fixed_deposit' ||
    assetType == 'recurring_deposit' ||
    assetType == 'ppf_epf_nps' ||
    assetType == 'bonds';

/// What is growing at a rate: the amount at the start plus every transfer.
class AutoHolding {
  const AutoHolding({
    required this.accountId,
    required this.openingMinor,
    required this.openingDate,
    required this.transfers,
    required this.rateBps,
    required this.compounding,
    required this.maturityDate,
  });

  final String accountId;
  final int openingMinor;

  /// When the opening amount first went in; null means it does not grow.
  final DateTime? openingDate;

  /// Money in (positive) and out (negative), as for any holding.
  final List<HoldingTransfer> transfers;

  /// Yearly rate in basis points: 7.10% is 710.
  final int rateBps;
  final String? compounding;

  /// Interest stops growing on this date.
  final DateTime? maturityDate;
}

double _growth(double years, int rateBps, String? compounding) {
  if (years <= 0) return 1;
  final rate = rateBps / 10000.0;
  final periods = periodsPerYear(compounding);
  if (periods == 0) return 1 + rate * years;
  return math.pow(1 + rate / periods, periods * years).toDouble();
}

/// The value on [asOf]: every amount put in grows from its own date, every
/// amount taken out stops growing on its date. Never below zero.
int accruedValueMinor(AutoHolding holding, DateTime asOf) {
  final day = forecastDate(asOf);
  final maturity = holding.maturityDate == null
      ? null
      : forecastDate(holding.maturityDate!);
  final end = maturity != null && maturity.isBefore(day) ? maturity : day;

  double total = 0;

  void add(int amountMinor, DateTime from) {
    final start = forecastDate(from);
    final years = end.isAfter(start) ? daysBetween(start, end) / 365.0 : 0.0;
    total += amountMinor * _growth(years, holding.rateBps, holding.compounding);
  }

  if (holding.openingMinor != 0) {
    final opened = holding.openingDate;
    if (opened == null) {
      total += holding.openingMinor;
    } else if (!forecastDate(opened).isAfter(day)) {
      add(holding.openingMinor, opened);
    }
  }
  for (final transfer in holding.transfers) {
    if (forecastDate(transfer.date).isAfter(day)) continue;
    add(transfer.amountMinor, transfer.date);
  }

  final rounded = total.round();
  return rounded < 0 ? 0 : rounded;
}

/// The date this holding first had money in it, if known.
DateTime? firstMoneyDate(AutoHolding holding) {
  DateTime? first;
  if (holding.openingMinor != 0 && holding.openingDate != null) {
    first = forecastDate(holding.openingDate!);
  }
  for (final transfer in holding.transfers) {
    final d = forecastDate(transfer.date);
    if (first == null || d.isBefore(first)) first = d;
  }
  return first;
}

/// Values at each month-end from the first money in until today, plus today,
/// so history (net worth over time) can use them like typed-in values.
List<Valuation> accruedValuations(AutoHolding holding, DateTime today) {
  final end = forecastDate(today);
  final first = firstMoneyDate(holding);
  if (first == null) {
    return [
      Valuation(
        accountId: holding.accountId,
        date: end,
        valueMinor: accruedValueMinor(holding, end),
      ),
    ];
  }
  final result = <Valuation>[];
  var year = first.year;
  var month = first.month;
  var guard = 0;
  while (guard < 600) {
    guard++;
    final monthEnd = DateTime(year, month + 1, 0);
    if (!monthEnd.isBefore(end)) break;
    if (!monthEnd.isBefore(first)) {
      result.add(Valuation(
        accountId: holding.accountId,
        date: monthEnd,
        valueMinor: accruedValueMinor(holding, monthEnd),
      ));
    }
    month++;
    if (month > 12) {
      month = 1;
      year++;
    }
  }
  result.add(Valuation(
    accountId: holding.accountId,
    date: end,
    valueMinor: accruedValueMinor(holding, end),
  ));
  return result;
}

/// Units times NAV, in minor units. Null when either is missing or invalid.
int? mutualFundValueMinor(double? units, double? nav) {
  if (units == null || nav == null) return null;
  if (units < 0 || nav <= 0 || units.isNaN || nav.isNaN) return null;
  return (units * nav * 100).round();
}

/// The first number in text like "99.76500"; null when it is not a number.
double? parseNumber(Object? raw) {
  if (raw == null) return null;
  return double.tryParse(raw.toString().replaceAll(',', '').trim());
}

/// A date like "09-12-2026" (day-month-year), as AMFI NAVs are dated.
DateTime? parseNavDate(String? text) {
  if (text == null) return null;
  final parts = text.trim().split('-');
  if (parts.length != 3) return null;
  final day = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final year = int.tryParse(parts[2]);
  if (day == null || month == null || year == null) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31 || year < 1990) {
    return null;
  }
  final date = DateTime(year, month, day);
  return date.month == month ? date : null;
}
