import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/investment.dart';

Valuation value(int minor, DateTime date, {String id = 'a'}) =>
    Valuation(accountId: id, date: date, valueMinor: minor);

void main() {
  group('xirr', () {
    test('one year, one lump sum', () {
      final rate = xirr([
        InvestmentFlow(DateTime(2025, 1, 1), -100000),
        InvestmentFlow(DateTime(2026, 1, 1), 121000),
      ]);
      expect(rate, closeTo(0.21, 1e-6));
    });

    test('several contributions', () {
      final rate = xirr([
        InvestmentFlow(DateTime(2026, 1, 1), -100000),
        InvestmentFlow(DateTime(2026, 7, 1), -100000),
        InvestmentFlow(DateTime(2027, 1, 1), 230000),
      ]);
      expect(rate, closeTo(0.20256, 1e-4));
    });

    test('a loss is a negative rate', () {
      final rate = xirr([
        InvestmentFlow(DateTime(2026, 1, 1), -100000),
        InvestmentFlow(DateTime(2026, 12, 31), 80000),
      ]);
      expect(rate, closeTo(-0.2005, 1e-3));
    });

    test('cannot be worked out without both money in and money out', () {
      expect(
          xirr([
            InvestmentFlow(DateTime(2025, 1, 1), -100000),
            InvestmentFlow(DateTime(2026, 1, 1), -50000),
          ]),
          isNull);
      expect(xirr([InvestmentFlow(DateTime(2025, 1, 1), -100000)]), isNull);
      expect(xirr(const []), isNull);
    });

    test('too short a period says very little, so it is left out', () {
      expect(
          xirr([
            InvestmentFlow(DateTime(2026, 12, 1), -100000),
            InvestmentFlow(DateTime(2026, 12, 20), 101000),
          ]),
          isNull);
    });
  });

  group('computeHoldingStats', () {
    test('a lump sum with a current value', () {
      final stats = computeHoldingStats(
        openingMinor: 10000000,
        openingDate: DateTime(2025, 1, 1),
        transfers: const [],
        valuation: value(12100000, DateTime(2026, 1, 1)),
      );
      expect(stats.investedMinor, 10000000);
      expect(stats.withdrawnMinor, 0);
      expect(stats.valueMinor, 12100000);
      expect(stats.gainMinor, 2100000);
      expect(stats.returnFraction, closeTo(0.21, 1e-9));
      expect(stats.xirr, closeTo(0.21, 1e-6));
      expect(stats.currentMinor, 12100000);
      expect(stats.newerFlowsCount, 0);
    });

    test('a SIP: monthly transfers in', () {
      final stats = computeHoldingStats(
        openingMinor: 0,
        openingDate: null,
        transfers: [
          HoldingTransfer(DateTime(2026, 1, 1), 100000),
          HoldingTransfer(DateTime(2026, 7, 1), 100000),
        ],
        valuation: value(230000, DateTime(2027, 1, 1)),
      );
      expect(stats.investedMinor, 200000);
      expect(stats.gainMinor, 30000);
      expect(stats.returnFraction, closeTo(0.15, 1e-9));
      expect(stats.xirr, closeTo(0.20256, 1e-4));
    });

    test('money taken out counts as returned', () {
      final stats = computeHoldingStats(
        openingMinor: 1000000,
        openingDate: DateTime(2025, 1, 1),
        transfers: [HoldingTransfer(DateTime(2025, 7, 1), -300000)],
        valuation: value(800000, DateTime(2026, 1, 1)),
      );
      expect(stats.investedMinor, 1000000);
      expect(stats.withdrawnMinor, 300000);
      expect(stats.netInvestedMinor, 700000);
      expect(stats.gainMinor, 100000);
      expect(stats.returnFraction, closeTo(0.10, 1e-9));
      expect(stats.xirr, isNotNull);
      expect(stats.xirr! > 0, isTrue);
    });

    test('without a value there is no gain, and cost is shown', () {
      final stats = computeHoldingStats(
        openingMinor: 500000,
        openingDate: DateTime(2025, 1, 1),
        transfers: [HoldingTransfer(DateTime(2025, 6, 1), 100000)],
        valuation: null,
      );
      expect(stats.hasValue, isFalse);
      expect(stats.gainMinor, isNull);
      expect(stats.returnFraction, isNull);
      expect(stats.xirr, isNull);
      expect(stats.currentMinor, 600000);
    });

    test('money moved after the latest value is kept out and reported', () {
      final stats = computeHoldingStats(
        openingMinor: 1000000,
        openingDate: DateTime(2025, 1, 1),
        transfers: [
          HoldingTransfer(DateTime(2026, 2, 1), 500000),
          HoldingTransfer(DateTime(2026, 3, 1), -100000),
        ],
        valuation: value(1100000, DateTime(2025, 12, 31)),
      );
      expect(stats.investedMinor, 1000000);
      expect(stats.gainMinor, 100000);
      expect(stats.newerFlowsCount, 2);
      expect(stats.newerNetMinor, 400000);
    });

    test('a value with nothing put in claims no gain', () {
      final stats = computeHoldingStats(
        openingMinor: 0,
        openingDate: null,
        transfers: const [],
        valuation: value(700000, DateTime(2026, 1, 1)),
      );
      expect(stats.hasValue, isTrue);
      expect(stats.currentMinor, 700000);
      expect(stats.gainMinor, isNull);
      expect(stats.returnFraction, isNull);
      expect(stats.xirr, isNull);
    });

    test('a value of nothing is a total loss, not missing', () {
      final stats = computeHoldingStats(
        openingMinor: 100000,
        openingDate: DateTime(2025, 1, 1),
        transfers: const [],
        valuation: value(0, DateTime(2026, 1, 1)),
      );
      expect(stats.hasValue, isTrue);
      expect(stats.gainMinor, -100000);
      expect(stats.returnFraction, -1.0);
    });

    test('with no opening date the earliest transfer is used', () {
      final stats = computeHoldingStats(
        openingMinor: 100000,
        openingDate: null,
        transfers: [HoldingTransfer(DateTime(2025, 3, 1), 50000)],
        valuation: value(180000, DateTime(2026, 3, 1)),
      );
      expect(stats.investedMinor, 150000);
      expect(stats.flows.first.date, DateTime(2025, 3, 1));
    });
  });

  group('combineStats', () {
    test('adds holdings up and treats unvalued ones at cost', () {
      final a = computeHoldingStats(
        openingMinor: 100000,
        openingDate: DateTime(2025, 1, 1),
        transfers: const [],
        valuation: value(121000, DateTime(2026, 1, 1)),
      );
      final b = computeHoldingStats(
        openingMinor: 100000,
        openingDate: DateTime(2025, 1, 1),
        transfers: const [],
        valuation: value(121000, DateTime(2026, 1, 1), id: 'b'),
      );
      final c = computeHoldingStats(
        openingMinor: 50000,
        openingDate: DateTime(2025, 1, 1),
        transfers: const [],
        valuation: null,
      );
      final all = combineStats([a, b, c]);
      expect(all.currentMinor, 121000 + 121000 + 50000);
      expect(all.netInvestedMinor, 250000);
      expect(all.gainMinor, 42000);
      expect(all.returnFraction, closeTo(0.21, 1e-9));
      expect(all.xirr, closeTo(0.21, 1e-6));
      expect(all.unvaluedCount, 1);
    });

    test('nothing at all', () {
      final all = combineStats(const []);
      expect(all.currentMinor, 0);
      expect(all.returnFraction, isNull);
      expect(all.xirr, isNull);
    });
  });

  group('helpers', () {
    test('percentLabel', () {
      expect(percentLabel(0.124), '+12.4%');
      expect(percentLabel(-0.03), '-3.0%');
      expect(percentLabel(0), '0.0%');
      expect(percentLabel(0.00001), '0.0%');
    });

    test('latestValuations keeps the newest per account', () {
      final latest = latestValuations([
        value(100, DateTime(2026, 1, 1)),
        value(300, DateTime(2026, 3, 1)),
        value(200, DateTime(2026, 2, 1)),
        value(50, DateTime(2026, 1, 5), id: 'b'),
      ]);
      expect(latest['a']!.valueMinor, 300);
      expect(latest['b']!.valueMinor, 50);
    });

    test('asset type labels', () {
      expect(assetTypeLabel('mutual_funds'), 'Mutual funds');
      expect(assetTypeLabel('ppf_epf_nps'), 'PPF / EPF / NPS');
      expect(assetTypeLabel(null), 'Other');
      expect(assetTypeLabel('weird'), 'Other');
      for (final type in assetTypes) {
        expect(assetTypeLabel(type), isNotEmpty);
      }
    });
  });
}
