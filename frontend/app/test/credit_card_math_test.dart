import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/credit_card_math.dart';

void main() {
  const limit = 10000000; // 100,000.00

  test('available credit is limit minus what is owed', () {
    expect(creditCardAvailableMinor(limit, -2500000), 7500000);
    expect(creditCardOutstandingMinor(-2500000), 2500000);
  });

  test('available credit never exceeds the limit when overpaid', () {
    expect(creditCardAvailableMinor(limit, 100000), limit);
    expect(creditCardAvailableMinor(limit, 0), limit);
    expect(creditCardOutstandingMinor(100000), 0);
    expect(creditCardCreditBalanceMinor(100000), 100000);
  });

  test('available credit never goes below zero when over the limit', () {
    expect(creditCardAvailableMinor(limit, -limit), 0);
    expect(creditCardAvailableMinor(limit, -limit - 500), 0);
    expect(creditCardCreditBalanceMinor(-500), 0);
  });
}
