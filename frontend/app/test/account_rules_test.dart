import 'package:family_finance/models/account_rules.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> account(String id, String type,
        {int balance = 0, int? limit}) =>
    {
      'id': id,
      'name': id,
      'account_type': type,
      'currency_code': 'INR',
      'current_balance_minor': balance,
      if (limit != null) 'credit_card_details': {'credit_limit_minor': limit},
    };

void main() {
  final all = [
    account('Savings', 'bank'),
    account('Cash', 'cash'),
    account('Paytm', 'wallet'),
    account('Card', 'credit_card'),
    account('Home loan', 'loan'),
    account('Mutual fund', 'investment'),
    account('Lent to Ravi', 'receivable'),
  ];
  List<String> ids(List<Map<String, dynamic>> list) =>
      [for (final a in list) a['id'] as String];

  group('accountsForEntry', () {
    test('spending comes from bank, cash, wallet or card', () {
      expect(ids(accountsForEntry('expense', all)),
          ['Savings', 'Cash', 'Paytm', 'Card']);
      expect(ids(accountsForEntry('transfer', all)),
          ['Savings', 'Cash', 'Paytm', 'Card']);
    });

    test('income goes into bank, cash or wallet', () {
      expect(ids(accountsForEntry('income', all)), ['Savings', 'Cash', 'Paytm']);
    });

    test('falls back to every account when none fit', () {
      final odd = [account('Gold', 'investment')];
      expect(ids(accountsForEntry('expense', odd)), ['Gold']);
    });
  });

  group('overspendProblem', () {
    test('a wallet with 500 can spend 500 but not 500.01', () {
      final wallet = account('Paytm', 'wallet', balance: 50000);
      expect(overspendProblem(wallet, 50000), isNull);
      expect(overspendProblem(wallet, 50001), contains('Only'));
      expect(overspendProblem(wallet, 50001), contains('Paytm'));
    });

    test('an account already below zero cannot spend at all', () {
      final bank = account('Savings', 'bank', balance: -100);
      expect(overspendProblem(bank, 1), isNotNull);
    });

    test('a card can spend up to its limit less what is outstanding', () {
      // Limit 10,000; 9,000 outstanding; 1,000 left.
      final card = account('Card', 'credit_card',
          balance: -900000, limit: 1000000);
      expect(availableToSpendMinor(card), 100000);
      expect(overspendProblem(card, 100000), isNull);
      expect(overspendProblem(card, 100001), contains('credit limit'));
    });

    test('a card in credit can spend a little more than its limit', () {
      final card = account('Card', 'credit_card', balance: 5000, limit: 100000);
      expect(availableToSpendMinor(card), 105000);
    });

    test('no check without a card limit, or for loans and investments', () {
      expect(overspendProblem(account('Card', 'credit_card'), 99999999), isNull);
      expect(overspendProblem(account('Home loan', 'loan'), 99999999), isNull);
      expect(overspendProblem(account('Fund', 'investment', balance: 0), 5),
          isNull);
    });
  });

  group('transferLabel', () {
    test('names what a transfer was', () {
      expect(transferLabel('bank', 'credit_card'), 'Card payment');
      expect(transferLabel('bank', 'loan'), 'Loan payment');
      expect(transferLabel('bank', 'investment'), 'Investment');
      expect(transferLabel('bank', 'receivable'), 'Money lent');
      expect(transferLabel('loan', 'bank'), 'Loan received');
      expect(transferLabel('receivable', 'bank'), 'Repayment received');
      expect(transferLabel('investment', 'bank'), 'Investment withdrawn');
      expect(transferLabel('bank', 'wallet'), 'Wallet top-up');
      expect(transferLabel('bank', 'cash'), 'Cash withdrawal');
      expect(transferLabel('cash', 'bank'), 'Cash deposit');
      expect(transferLabel('bank', 'bank'), 'Transfer');
      expect(transferLabel(null, null), 'Transfer');
    });
  });
}
