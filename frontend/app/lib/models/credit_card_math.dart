/// Credit-card figures derived from the account balance (minor units).
///
/// The balance is negative while money is owed and positive when the card is
/// overpaid (a credit balance). Plain comparisons only: no bit shifts.

/// What is currently owed: max(0, -balance).
int creditCardOutstandingMinor(int balanceMinor) {
  return balanceMinor < 0 ? -balanceMinor : 0;
}

/// Credit still available to spend. It never goes below zero and never above
/// the credit limit, even when the card has been overpaid.
int creditCardAvailableMinor(int creditLimitMinor, int balanceMinor) {
  final raw = creditLimitMinor + balanceMinor;
  if (raw <= 0) return 0;
  return raw > creditLimitMinor ? creditLimitMinor : raw;
}

/// Overpayment sitting on the card (a credit balance), or zero.
int creditCardCreditBalanceMinor(int balanceMinor) {
  return balanceMinor > 0 ? balanceMinor : 0;
}
