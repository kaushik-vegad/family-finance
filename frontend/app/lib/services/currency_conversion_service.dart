import 'package:supabase_flutter/supabase_flutter.dart';

/// A rate stored as units of foreign currency per one unit of household
/// base currency. For example, INR -> USD = 0.010785.
class FxRate {
  const FxRate({
    required this.rateDate,
    required this.rate,
    required this.provider,
  });

  final String rateDate;
  final double rate;
  final String provider;
}

/// Result of converting an original amount into household base currency.
class FxConversionResult {
  const FxConversionResult({
    required this.originalAmountMinor,
    required this.originalCurrency,
    required this.convertedAmountMinor,
    required this.baseCurrency,
    required this.rate,
    required this.rateDate,
    required this.provider,
  });

  final int originalAmountMinor;
  final String originalCurrency;
  final int convertedAmountMinor;
  final String baseCurrency;

  /// Foreign currency units per one base currency unit.
  final double rate;

  /// Actual observation date used for conversion.
  final String rateDate;

  final String provider;
}

/// Loads cached rates and converts amounts into one household base currency.
///
/// Original account and transaction amounts are never modified.
class CurrencyConversionService {
  CurrencyConversionService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  static const int _pageSize = 1000;
  static final RegExp _currencyPattern = RegExp(r'^[A-Z]{3}$');

  String _dateOnly(DateTime value) {
    final date = DateTime.utc(value.year, value.month, value.day);
    return date.toIso8601String().substring(0, 10);
  }

  /// Loads rates needed for a reporting period.
  ///
  /// Rates are fetched from the database, not directly from the provider.
  /// The extra lookback allows the last available business-day rate to be
  /// used for weekends and holidays.
  Future<FxRateBook> loadRateBook({
    required String baseCurrency,
    required Iterable<String> sourceCurrencies,
    required DateTime fromDate,
    required DateTime toDate,
    int maxRateAgeDays = 14,
  }) async {
    final base = baseCurrency.trim().toUpperCase();

    if (!_currencyPattern.hasMatch(base)) {
      throw ArgumentError('Invalid household base currency.');
    }

    if (maxRateAgeDays < 0) {
      throw ArgumentError('Rate age cannot be negative.');
    }

    final from = DateTime.utc(fromDate.year, fromDate.month, fromDate.day);
    final to = DateTime.utc(toDate.year, toDate.month, toDate.day);

    if (from.isAfter(to)) {
      throw ArgumentError('Start date must not be after end date.');
    }

    final quotes = sourceCurrencies
        .map((value) => value.trim().toUpperCase())
        .where((value) => _currencyPattern.hasMatch(value))
        .toSet()
      ..remove(base);

    if (quotes.isEmpty) {
      return FxRateBook(
        baseCurrency: base,
        ratesByQuote: const {},
        maxRateAgeDays: maxRateAgeDays,
      );
    }

    final queryFrom = from.subtract(Duration(days: maxRateAgeDays));
    final rowsByQuote = <String, List<FxRate>>{};

    for (final quote in quotes) {
      rowsByQuote[quote] = [];
    }

    var offset = 0;

    while (true) {
      final response = await _client
          .from('fx_rates')
          .select(
            'rate_date, base_currency, quote_currency, rate, provider',
          )
          .eq('base_currency', base)
          .inFilter('quote_currency', quotes.toList())
          .gte('rate_date', _dateOnly(queryFrom))
          .lte('rate_date', _dateOnly(to))
          .order('rate_date', ascending: true)
          .range(offset, offset + _pageSize - 1);

      final page = List<Map<String, dynamic>>.from(response);

      for (final row in page) {
        final quote = row['quote_currency']?.toString().toUpperCase();
        final rateDate = row['rate_date']?.toString();
        final rawRate = row['rate'];

        final rateValue = rawRate is num
            ? rawRate.toDouble()
            : double.tryParse(rawRate?.toString() ?? '');

        if (quote == null ||
            !rowsByQuote.containsKey(quote) ||
            rateDate == null ||
            DateTime.tryParse(rateDate) == null ||
            rateValue == null ||
            !rateValue.isFinite ||
            rateValue <= 0) {
          continue;
        }

        rowsByQuote[quote]!.add(
          FxRate(
            rateDate: rateDate,
            rate: rateValue,
            provider: row['provider']?.toString() ?? 'Unknown',
          ),
        );
      }

      if (page.length < _pageSize) break;
      offset += _pageSize;
    }

    for (final rates in rowsByQuote.values) {
      rates.sort((a, b) => a.rateDate.compareTo(b.rateDate));
    }

    return FxRateBook(
      baseCurrency: base,
      ratesByQuote: rowsByQuote,
      maxRateAgeDays: maxRateAgeDays,
    );
  }
}

/// A loaded set of rates for one household reporting period.
class FxRateBook {
  const FxRateBook({
    required this.baseCurrency,
    required this.ratesByQuote,
    required this.maxRateAgeDays,
  });

  final String baseCurrency;
  final Map<String, List<FxRate>> ratesByQuote;
  final int maxRateAgeDays;

  /// Returns null when a suitable rate is unavailable or too old.
  ///
  /// Since the stored rate means "quote units per one base unit",
  /// converting quote currency to base currency requires division.
  FxConversionResult? convertToBase({
    required int amountMinor,
    required String sourceCurrency,
    required DateTime asOfDate,
  }) {
    final source = sourceCurrency.trim().toUpperCase();
    final date = DateTime.utc(asOfDate.year, asOfDate.month, asOfDate.day);
    final dateKey = date.toIso8601String().substring(0, 10);

    if (!RegExp(r'^[A-Z]{3}$').hasMatch(source)) {
      throw ArgumentError('Invalid source currency.');
    }

    // No exchange rate is required when currencies are identical.
    if (source == baseCurrency) {
      return FxConversionResult(
        originalAmountMinor: amountMinor,
        originalCurrency: source,
        convertedAmountMinor: amountMinor,
        baseCurrency: baseCurrency,
        rate: 1,
        rateDate: dateKey,
        provider: 'Same currency',
      );
    }

    final rates = ratesByQuote[source];
    if (rates == null || rates.isEmpty) return null;

    FxRate? selectedRate;

    // Select the latest observation on or before the transaction date.
    for (final candidate in rates.reversed) {
      if (candidate.rateDate.compareTo(dateKey) <= 0) {
        selectedRate = candidate;
        break;
      }
    }

    if (selectedRate == null) return null;

    final observationDate = DateTime.parse(selectedRate.rateDate);
    final ageDays = date
        .difference(
          DateTime.utc(
            observationDate.year,
            observationDate.month,
            observationDate.day,
          ),
        )
        .inDays;

    if (ageDays < 0 || ageDays > maxRateAgeDays) return null;

    final convertedMinor = (amountMinor / selectedRate.rate).round();

    return FxConversionResult(
      originalAmountMinor: amountMinor,
      originalCurrency: source,
      convertedAmountMinor: convertedMinor,
      baseCurrency: baseCurrency,
      rate: selectedRate.rate,
      rateDate: selectedRate.rateDate,
      provider: selectedRate.provider,
    );
  }
}
