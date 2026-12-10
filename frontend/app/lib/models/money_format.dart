import 'package:intl/intl.dart';

/// Currency symbols shown instead of codes such as "INR".
const Map<String, String> _symbols = {
  'INR': '₹',
  'USD': r'$',
  'EUR': '€',
  'GBP': '£',
  'JPY': '¥',
  'CNY': '¥',
  'AED': 'AED ',
  'CAD': r'CA$',
  'AUD': r'A$',
  'SGD': r'S$',
  'CHF': 'CHF ',
};

/// The symbol for a currency code, or the code itself when there is no
/// well-known symbol (so nothing is ever shown wrongly).
String currencySymbol(String code) {
  final upper = code.toUpperCase();
  return _symbols[upper] ?? '$upper ';
}

/// A label such as "₹ INR" for pickers where the code still helps.
String currencyLabel(String code) {
  final upper = code.toUpperCase();
  final symbol = _symbols[upper]?.trim();
  return symbol == null || symbol == upper ? upper : '$symbol $upper';
}

/// Number formatter for a currency. Rupees use Indian digit grouping
/// (12,34,567.00); other currencies use the usual grouping.
NumberFormat moneyFormat(String code, {int decimalDigits = 2}) {
  final upper = code.toUpperCase();
  return NumberFormat.currency(
    locale: upper == 'INR' ? 'en_IN' : 'en_US',
    name: upper,
    symbol: currencySymbol(upper),
    decimalDigits: decimalDigits,
  );
}
