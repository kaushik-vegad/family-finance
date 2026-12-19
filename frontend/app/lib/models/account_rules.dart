import 'money_format.dart';

/// Which accounts make sense for each kind of entry, and how much can be
/// spent from an account.
///
/// Spending (an expense, or money sent by a transfer) comes from a bank
/// account, cash, a wallet or a credit card. Income goes into a bank
/// account, cash or a wallet. A transfer can go into any account, so a loan
/// payment, an investment or money lent can still be recorded.
const spendFromTypes = {'bank', 'cash', 'wallet', 'credit_card'};
const incomeIntoTypes = {'bank', 'cash', 'wallet'};

String accountTypeOf(Map<String, dynamic> account) =>
    account['account_type']?.toString() ?? 'other';

/// The accounts the first account field offers for [entryType]: where the
/// money comes from (expense, transfer) or goes into (income). If none fit
/// (a workspace with only unusual accounts), all are offered rather than
/// leaving the form unusable.
List<Map<String, dynamic>> accountsForEntry(
  String entryType,
  List<Map<String, dynamic>> accounts,
) {
  final allowed = entryType == 'income' ? incomeIntoTypes : spendFromTypes;
  final matching = [
    for (final account in accounts)
      if (allowed.contains(accountTypeOf(account))) account,
  ];
  return matching.isEmpty ? accounts : matching;
}

int _int(Object? value) =>
    value is num ? value.toInt() : int.tryParse('${value ?? ''}') ?? 0;

/// How much can be spent from [account] right now, or null when there is no
/// limit to check: loans, investments and other accounts, and credit cards
/// whose limit has not been set.
///
/// A bank account, cash or wallet can spend its balance. A credit card can
/// spend its limit less what is outstanding (outstanding = -balance when the
/// balance is negative; a card in credit can spend a little more).
int? availableToSpendMinor(Map<String, dynamic> account) {
  final type = accountTypeOf(account);
  final balance = _int(account['current_balance_minor']);
  if (type == 'credit_card') {
    final details = account['credit_card_details'];
    if (details is! Map) return null;
    final limit = details['credit_limit_minor'];
    if (limit == null) return null;
    return _int(limit) + balance;
  }
  if (type == 'bank' || type == 'cash' || type == 'wallet') return balance;
  return null;
}

/// The reason [amountMinor] cannot be spent from [account], or null if it
/// can. The same rule is enforced by the database.
String? overspendProblem(Map<String, dynamic> account, int amountMinor) {
  final available = availableToSpendMinor(account);
  if (available == null || amountMinor <= available) return null;
  final currency = account['currency_code']?.toString() ?? 'INR';
  final name = account['name']?.toString() ?? 'this account';
  final money = moneyFormat(currency);
  final shown = money.format((available < 0 ? 0 : available) / 100);
  if (accountTypeOf(account) == 'credit_card') {
    return 'This is over the credit limit. Only $shown is left to spend on '
        '$name.';
  }
  return 'Not enough money. Only $shown is available in $name.';
}

/// What a transfer was, named from where the money left and where it went:
/// "Card payment", "Loan payment", "Money lent" and so on. A plain move
/// between bank, cash and wallets is a "Transfer".
String transferLabel(String? fromType, String? toType) {
  switch (toType) {
    case 'credit_card':
      return 'Card payment';
    case 'loan':
      return 'Loan payment';
    case 'investment':
      return 'Investment';
    case 'receivable':
      return 'Money lent';
  }
  switch (fromType) {
    case 'loan':
      return 'Loan received';
    case 'receivable':
      return 'Repayment received';
    case 'investment':
      return 'Investment withdrawn';
    case 'credit_card':
      return 'Cash from card';
  }
  if (toType == 'cash') {
    return fromType == 'bank' ? 'Cash withdrawal' : 'Cash added';
  }
  if (fromType == 'cash' && toType == 'bank') return 'Cash deposit';
  if (toType == 'wallet') return 'Wallet top-up';
  return 'Transfer';
}
