import 'package:family_finance/models/money_format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('rupees use the symbol and Indian grouping', () {
    expect(moneyFormat('INR').format(1234567.5), '₹12,34,567.50');
    expect(moneyFormat('INR', decimalDigits: 0).format(100000), '₹1,00,000');
  });

  test('dollars and other currencies use their symbols', () {
    expect(moneyFormat('USD').format(1234.5), r'$1,234.50');
    expect(moneyFormat('EUR').format(10), '€10.00');
    expect(moneyFormat('GBP').format(10), '£10.00');
  });

  test('negative amounts keep the minus sign', () {
    expect(moneyFormat('INR').format(-250), '-₹250.00');
  });

  test('unknown codes fall back to the code', () {
    expect(currencySymbol('XYZ'), 'XYZ ');
    expect(currencyLabel('INR'), '₹ INR');
    expect(currencyLabel('XYZ'), 'XYZ');
  });
}
