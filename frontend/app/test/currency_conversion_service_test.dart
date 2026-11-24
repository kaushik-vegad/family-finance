import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/services/currency_conversion_service.dart';

void main() {
  group('Currency conversion tests', () {
    test('Converts USD to INR using the correct rate direction', () {
      final book = FxRateBook(
        baseCurrency: 'INR',
        maxRateAgeDays: 14,
        ratesByQuote: {
          'USD': [
            FxRate(
              rateDate: '2026-11-23',
              rate: 0.010785,
              provider: 'Frankfurter',
            ),
          ],
        },
      );

      final result = book.convertToBase(
        amountMinor: 10000, // USD 100.00
        sourceCurrency: 'USD',
        asOfDate: DateTime(2026, 11, 23),
      );

      expect(result, isNotNull);
      expect(result!.convertedAmountMinor, 927214);
      expect(result.baseCurrency, 'INR');
      expect(result.rateDate, '2026-11-23');
    });

    test('Same-currency conversion preserves the original amount', () {
      final book = FxRateBook(
        baseCurrency: 'INR',
        maxRateAgeDays: 14,
        ratesByQuote: const {},
      );

      final result = book.convertToBase(
        amountMinor: 500000,
        sourceCurrency: 'INR',
        asOfDate: DateTime(2026, 11, 23),
      );

      expect(result, isNotNull);
      expect(result!.convertedAmountMinor, 500000);
      expect(result.rate, 1);
      expect(result.provider, 'Same currency');
    });

    test('Uses the historical rate available on transaction date', () {
      final book = FxRateBook(
        baseCurrency: 'INR',
        maxRateAgeDays: 14,
        ratesByQuote: {
          'USD': [
            FxRate(
              rateDate: '2026-11-20',
              rate: 0.010,
              provider: 'Frankfurter',
            ),
            FxRate(
              rateDate: '2026-11-23',
              rate: 0.012,
              provider: 'Frankfurter',
            ),
          ],
        },
      );

      final result = book.convertToBase(
        amountMinor: 10000,
        sourceCurrency: 'USD',
        asOfDate: DateTime(2026, 11, 21),
      );

      expect(result, isNotNull);
      expect(result!.rate, 0.010);
      expect(result.rateDate, '2026-11-20');
      expect(result.convertedAmountMinor, 1000000);
    });

    test('Returns null when no rate exists', () {
      final book = FxRateBook(
        baseCurrency: 'INR',
        maxRateAgeDays: 14,
        ratesByQuote: const {},
      );

      final result = book.convertToBase(
        amountMinor: 10000,
        sourceCurrency: 'USD',
        asOfDate: DateTime(2026, 11, 23),
      );

      expect(result, isNull);
    });

    test('Returns null when the available rate is too old', () {
      final book = FxRateBook(
        baseCurrency: 'INR',
        maxRateAgeDays: 14,
        ratesByQuote: {
          'USD': [
            FxRate(
              rateDate: '2026-11-01',
              rate: 0.010785,
              provider: 'Frankfurter',
            ),
          ],
        },
      );

      final result = book.convertToBase(
        amountMinor: 10000,
        sourceCurrency: 'USD',
        asOfDate: DateTime(2026, 11, 23),
      );

      expect(result, isNull);
    });

    test('Does not use a future rate for an earlier transaction', () {
      final book = FxRateBook(
        baseCurrency: 'INR',
        maxRateAgeDays: 14,
        ratesByQuote: {
          'USD': [
            FxRate(
              rateDate: '2026-11-23',
              rate: 0.010785,
              provider: 'Frankfurter',
            ),
          ],
        },
      );

      final result = book.convertToBase(
        amountMinor: 10000,
        sourceCurrency: 'USD',
        asOfDate: DateTime(2026, 11, 22),
      );

      expect(result, isNull);
    });

    test('Rounds converted minor units correctly', () {
      final book = FxRateBook(
        baseCurrency: 'INR',
        maxRateAgeDays: 14,
        ratesByQuote: {
          'USD': [
            FxRate(
              rateDate: '2026-11-23',
              rate: 0.3,
              provider: 'Frankfurter',
            ),
          ],
        },
      );

      final result = book.convertToBase(
        amountMinor: 1,
        sourceCurrency: 'USD',
        asOfDate: DateTime(2026, 11, 23),
      );

      expect(result, isNotNull);
      expect(result!.convertedAmountMinor, 3);
    });
  });
}
