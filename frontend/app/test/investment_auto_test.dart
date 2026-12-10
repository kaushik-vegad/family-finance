import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/investment.dart';
import 'package:family_finance/models/investment_auto.dart';

AutoHolding holding({
  int opening = 10000000,
  DateTime? openedOn,
  List<HoldingTransfer> transfers = const [],
  int rateBps = 1000,
  String? compounding = 'yearly',
  DateTime? maturity,
}) =>
    AutoHolding(
      accountId: 'a',
      openingMinor: opening,
      openingDate: openedOn ?? DateTime(2025, 1, 1),
      transfers: transfers,
      rateBps: rateBps,
      compounding: compounding,
      maturityDate: maturity,
    );

void main() {
  test('simple interest for one year', () {
    final h = holding(compounding: 'simple');
    expect(accruedValueMinor(h, DateTime(2026, 1, 1)), 11000000);
  });

  test('yearly compounding for one year', () {
    expect(accruedValueMinor(holding(), DateTime(2026, 1, 1)), 11000000);
  });

  test('quarterly compounding at 8% for one year', () {
    final h = holding(rateBps: 800, compounding: 'quarterly');
    expect(accruedValueMinor(h, DateTime(2026, 1, 1)), 10824322);
  });

  test('no growth on the day it goes in or before it', () {
    final h = holding();
    expect(accruedValueMinor(h, DateTime(2025, 1, 1)), 10000000);
    expect(accruedValueMinor(h, DateTime(2024, 6, 1)), 0);
  });

  test('stops growing at maturity', () {
    final h = holding(maturity: DateTime(2026, 1, 1));
    expect(accruedValueMinor(h, DateTime(2027, 6, 1)), 11000000);
  });

  test('money taken out reduces the value', () {
    final h = holding(
        transfers: [HoldingTransfer(DateTime(2026, 1, 1), -5000000)]);
    expect(accruedValueMinor(h, DateTime(2026, 1, 1)), 6000000);
  });

  test('a later transfer is left out of an earlier date', () {
    final h = holding(
        transfers: [HoldingTransfer(DateTime(2026, 6, 1), 2000000)]);
    expect(accruedValueMinor(h, DateTime(2026, 1, 1)), 11000000);
    expect(accruedValueMinor(h, DateTime(2026, 6, 1)), greaterThan(13000000));
  });

  test('an opening amount without a date does not grow', () {
    final h = AutoHolding(
      accountId: 'a',
      openingMinor: 500000,
      openingDate: null,
      transfers: const [],
      rateBps: 1000,
      compounding: 'yearly',
      maturityDate: null,
    );
    expect(accruedValueMinor(h, DateTime(2030, 1, 1)), 500000);
  });

  test('month-end values end with today', () {
    final h = holding(opening: 100000, openedOn: DateTime(2026, 1, 15));
    final values = accruedValuations(h, DateTime(2026, 3, 10));
    expect([for (final v in values) v.date], [
      DateTime(2026, 1, 31),
      DateTime(2026, 2, 28),
      DateTime(2026, 3, 10),
    ]);
    expect(values.first.valueMinor, greaterThan(100000));
    expect(values.last.valueMinor, greaterThan(values.first.valueMinor));
  });

  test('mutual fund value is units times NAV', () {
    expect(mutualFundValueMinor(100, 99.765), 997650);
    expect(mutualFundValueMinor(null, 10), isNull);
    expect(mutualFundValueMinor(10, 0), isNull);
  });

  test('NAV date and number parsing', () {
    expect(parseNavDate('09-12-2026'), DateTime(2026, 12, 9));
    expect(parseNavDate('31-02-2026'), isNull);
    expect(parseNavDate('nope'), isNull);
    expect(parseNumber('99.76500'), 99.765);
    expect(parseNumber('x'), isNull);
  });
}
