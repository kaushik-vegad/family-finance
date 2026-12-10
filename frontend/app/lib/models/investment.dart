// Investments: returns, XIRR and allocation.
//
// Pure Dart (no Flutter or Supabase imports) so it can be unit tested.
// Amounts are integer minor units (paise/cents).
//
// Each holding is an account. Money you put in is a transfer into it and
// money you take out is a transfer out. What it is worth comes from values
// typed in by hand (a valuation); the latest one is the current value.

import 'dart:math' as math;

import 'cash_forecast.dart' show daysBetween, forecastDate;

const assetTypes = <String>[
  'stocks',
  'mutual_funds',
  'fixed_deposit',
  'recurring_deposit',
  'ppf_epf_nps',
  'gold',
  'bonds',
  'real_estate',
  'crypto',
  'other',
];

String assetTypeLabel(String? type) {
  switch (type) {
    case 'stocks':
      return 'Stocks';
    case 'mutual_funds':
      return 'Mutual funds';
    case 'fixed_deposit':
      return 'Fixed deposits';
    case 'recurring_deposit':
      return 'Recurring deposits';
    case 'ppf_epf_nps':
      return 'PPF / EPF / NPS';
    case 'gold':
      return 'Gold';
    case 'bonds':
      return 'Bonds';
    case 'real_estate':
      return 'Real estate';
    case 'crypto':
      return 'Crypto';
    default:
      return 'Other';
  }
}

/// One dated movement of money, from your point of view: negative is money
/// you put in, positive is money that came back to you (or the current value).
class InvestmentFlow {
  const InvestmentFlow(this.date, this.amountMinor);

  final DateTime date;
  final int amountMinor;
}

/// A value typed in for a holding on a date.
class Valuation {
  const Valuation({
    required this.accountId,
    required this.date,
    required this.valueMinor,
  });

  final String accountId;
  final DateTime date;
  final int valueMinor;
}

/// The yearly return that makes the flows break even (XIRR), as a fraction:
/// 0.12 is 12% a year. Returns null when it cannot be worked out: there must
/// be money in and money out (or a value), and at least 30 days between the
/// first and last date, since a few days annualised says very little.
double? xirr(List<InvestmentFlow> flows) {
  if (flows.length < 2) return null;
  var hasIn = false;
  var hasOut = false;
  var first = flows.first.date;
  var last = flows.first.date;
  for (final flow in flows) {
    if (flow.amountMinor < 0) hasIn = true;
    if (flow.amountMinor > 0) hasOut = true;
    if (flow.date.isBefore(first)) first = flow.date;
    if (flow.date.isAfter(last)) last = flow.date;
  }
  if (!hasIn || !hasOut) return null;
  if (daysBetween(first, last) < 30) return null;

  final years = [
    for (final flow in flows) daysBetween(first, flow.date) / 365.0,
  ];
  double value(double rate) {
    var total = 0.0;
    for (var i = 0; i < flows.length; i++) {
      total += flows[i].amountMinor / _pow(1 + rate, years[i]);
    }
    return total;
  }

  var low = -0.99;
  var high = 10.0;
  var fLow = value(low);
  final fHigh = value(high);
  if (fLow.isNaN || fHigh.isNaN || (fLow > 0) == (fHigh > 0)) return null;

  for (var i = 0; i < 200; i++) {
    final mid = (low + high) / 2;
    final fMid = value(mid);
    if ((fMid > 0) == (fLow > 0)) {
      low = mid;
      fLow = fMid;
    } else {
      high = mid;
    }
  }
  return (low + high) / 2;
}

double _pow(double base, double exponent) => math.pow(base, exponent).toDouble();

class HoldingStats {
  const HoldingStats({
    required this.investedMinor,
    required this.withdrawnMinor,
    required this.valueMinor,
    required this.valueDate,
    required this.gainMinor,
    required this.returnFraction,
    required this.xirr,
    required this.flows,
    required this.newerFlowsCount,
    required this.newerNetMinor,
  });

  /// Everything put in, up to the date of the latest value.
  final int investedMinor;

  /// Everything taken out, up to the date of the latest value.
  final int withdrawnMinor;

  /// The latest typed-in value, or null when there is none.
  final int? valueMinor;
  final DateTime? valueDate;

  /// Value plus what was taken out, minus what was put in. Null without a
  /// value.
  final int? gainMinor;

  /// Gain as a fraction of what was put in (0.21 is 21%).
  final double? returnFraction;

  /// Yearly return as a fraction, or null.
  final double? xirr;

  /// The dated flows behind [xirr], including the value as the last one.
  final List<InvestmentFlow> flows;

  /// Money moved after the date of the latest value: the value is older than
  /// these, so it is probably time to update it.
  final int newerFlowsCount;

  /// Net money put in (positive) or taken out (negative) after that date.
  final int newerNetMinor;

  int get netInvestedMinor => investedMinor - withdrawnMinor;

  /// What to show as worth now: the value, or what is net invested when there
  /// is no value yet.
  int get currentMinor => valueMinor ?? netInvestedMinor;

  bool get hasValue => valueMinor != null;
}

/// A transfer into (positive) or out of (negative) a holding.
class HoldingTransfer {
  const HoldingTransfer(this.date, this.amountMinor);

  final DateTime date;
  final int amountMinor;
}

/// Returns for one holding.
///
/// [openingMinor] is the money already in when the account was created, put in
/// on [openingDate]. Money moved after the latest value is left out of the
/// figures (the value does not include it) and reported separately.
HoldingStats computeHoldingStats({
  required int openingMinor,
  required DateTime? openingDate,
  required List<HoldingTransfer> transfers,
  required Valuation? valuation,
}) {
  final valueDate = valuation == null ? null : forecastDate(valuation.date);

  var invested = 0;
  var withdrawn = 0;
  var newerCount = 0;
  var newerNet = 0;
  final flows = <InvestmentFlow>[];

  DateTime? earliest;
  for (final transfer in transfers) {
    final d = forecastDate(transfer.date);
    if (earliest == null || d.isBefore(earliest)) earliest = d;
  }

  if (openingMinor > 0) {
    final date = forecastDate(
      openingDate ?? earliest ?? valueDate ?? DateTime.now(),
    );
    if (valueDate != null && date.isAfter(valueDate)) {
      newerCount++;
      newerNet += openingMinor;
    } else {
      invested += openingMinor;
      flows.add(InvestmentFlow(date, -openingMinor));
    }
  }

  for (final transfer in transfers) {
    final date = forecastDate(transfer.date);
    if (valueDate != null && date.isAfter(valueDate)) {
      newerCount++;
      newerNet += transfer.amountMinor;
      continue;
    }
    if (transfer.amountMinor > 0) {
      invested += transfer.amountMinor;
      flows.add(InvestmentFlow(date, -transfer.amountMinor));
    } else if (transfer.amountMinor < 0) {
      withdrawn += -transfer.amountMinor;
      flows.add(InvestmentFlow(date, -transfer.amountMinor));
    }
  }

  int? gain;
  double? fraction;
  double? rate;
  if (valuation != null && valueDate != null) {
    // With nothing recorded as put in, the whole value would look like profit,
    // so no gain is claimed until there is a cost to compare with.
    if (invested > 0 || withdrawn > 0) {
      gain = valuation.valueMinor + withdrawn - invested;
      if (invested > 0) fraction = gain / invested;
      flows.add(InvestmentFlow(valueDate, valuation.valueMinor));
      rate = xirr(flows);
    }
  }

  return HoldingStats(
    investedMinor: invested,
    withdrawnMinor: withdrawn,
    valueMinor: valuation?.valueMinor,
    valueDate: valueDate,
    gainMinor: gain,
    returnFraction: fraction,
    xirr: rate,
    flows: flows,
    newerFlowsCount: newerCount,
    newerNetMinor: newerNet,
  );
}

class PortfolioStats {
  const PortfolioStats({
    required this.currentMinor,
    required this.netInvestedMinor,
    required this.gainMinor,
    required this.returnFraction,
    required this.xirr,
    required this.unvaluedCount,
  });

  /// Worth now: values where there are some, otherwise what is net invested.
  final int currentMinor;
  final int netInvestedMinor;

  /// Gain over the holdings that have a value.
  final int gainMinor;
  final double? returnFraction;
  final double? xirr;

  /// Holdings with no value typed in, counted at what is net invested.
  final int unvaluedCount;
}

/// Totals across holdings. Returns and XIRR cover the holdings that have a
/// value; the others only add what is net invested to the current total.
PortfolioStats combineStats(List<HoldingStats> stats) {
  var current = 0;
  var net = 0;
  var gain = 0;
  var investedValued = 0;
  var unvalued = 0;
  final flows = <InvestmentFlow>[];
  for (final s in stats) {
    current += s.currentMinor;
    net += s.netInvestedMinor;
    if (s.hasValue) {
      gain += s.gainMinor ?? 0;
      investedValued += s.investedMinor;
      flows.addAll(s.flows);
    } else {
      unvalued++;
    }
  }
  return PortfolioStats(
    currentMinor: current,
    netInvestedMinor: net,
    gainMinor: gain,
    returnFraction: investedValued > 0 ? gain / investedValued : null,
    xirr: xirr(flows),
    unvaluedCount: unvalued,
  );
}

/// "+12.4%", "-3.0%", "0.0%".
String percentLabel(double fraction, {int decimals = 1}) {
  final value = fraction * 100;
  final text = value.abs().toStringAsFixed(decimals);
  if (value > 0 && double.parse(text) > 0) return '+$text%';
  if (value < 0 && double.parse(text) > 0) return '-$text%';
  return '$text%';
}

/// Latest value per account.
Map<String, Valuation> latestValuations(Iterable<Valuation> valuations) {
  final latest = <String, Valuation>{};
  for (final v in valuations) {
    final current = latest[v.accountId];
    if (current == null || v.date.isAfter(current.date)) {
      latest[v.accountId] = v;
    }
  }
  return latest;
}
