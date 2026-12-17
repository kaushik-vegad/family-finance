import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/cash_forecast.dart' show forecastDate;
import '../models/investment.dart';
import '../models/investment_auto.dart';
import '../models/net_worth_history.dart';
import 'investment_service.dart';

/// Everything needed to rebuild net worth over time.
class NetWorthData {
  const NetWorthData({
    required this.accounts,
    required this.currencyOf,
    required this.events,
    required this.valuations,
  });

  final List<HistoryAccount> accounts;
  final Map<String, String> currencyOf;
  final List<BalanceEvent> events;
  final List<Valuation> valuations;
}

/// Reads accounts, transactions and typed-in investment values for the
/// workspace. Access follows the database rules, so personal accounts that
/// the person cannot see are never included.
class NetWorthService {
  NetWorthService([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  Future<List<Map<String, dynamic>>> _fetchAll(
    Future<List<Map<String, dynamic>>> Function(int from, int to) page,
  ) async {
    final all = <Map<String, dynamic>>[];
    var from = 0;
    while (true) {
      final rows = await page(from, from + 999);
      all.addAll(rows);
      if (rows.length < 1000) break;
      from += 1000;
    }
    return all;
  }

  Future<NetWorthData> load(String householdId) async {
    final accountRows = await _client
        .from('account_balances')
        .select(
            'id, name, account_type, currency_code, opening_balance_minor, created_at')
        .eq('household_id', householdId);

    final accounts = <HistoryAccount>[];
    final currencyOf = <String, String>{};
    for (final row in accountRows) {
      final id = row['id'].toString();
      final created = DateTime.tryParse(row['created_at']?.toString() ?? '');
      accounts.add(HistoryAccount(
        id: id,
        name: row['name']?.toString() ?? '',
        type: row['account_type']?.toString() ?? 'other',
        openingMinor: (row['opening_balance_minor'] as num?)?.toInt() ?? 0,
        createdAt: (created ?? DateTime.now()).toLocal(),
      ));
      currencyOf[id] = row['currency_code']?.toString() ?? 'INR';
    }

    final transactionRows = await _fetchAll((from, to) async =>
        List<Map<String, dynamic>>.from(await _client
            .from('transactions')
            .select('transaction_type, account_id, transfer_account_id, '
                'amount_minor, transaction_date')
            .eq('household_id', householdId)
            .order('transaction_date')
            .order('id')
            .range(from, to)));

    final events = <BalanceEvent>[];
    for (final row in transactionRows) {
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
      final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;
      if (date == null || amount <= 0) continue;
      events.addAll(balanceEventsFor(
        type: row['transaction_type']?.toString() ?? '',
        accountId: row['account_id'].toString(),
        transferAccountId: row['transfer_account_id']?.toString(),
        amountMinor: amount,
        date: date,
      ));
    }

    var valuations = <Valuation>[];
    try {
      final service = InvestmentService(_client);
      valuations = await service.loadValuations(householdId);
      // Holdings that grow at a rate work out their own values, month by
      // month, in place of any typed-in ones.
      final auto = await service.loadAutoHoldings(householdId);
      if (auto.isNotEmpty) {
        final autoIds = {for (final h in auto) h.accountId};
        final today = forecastDate(DateTime.now());
        valuations = [
          for (final v in valuations)
            if (!autoIds.contains(v.accountId)) v,
          for (final h in auto) ...accruedValuations(h, today),
        ];
      }
    } catch (_) {
      // Investments may not be installed yet; net worth works without them.
    }

    return NetWorthData(
      accounts: accounts,
      currencyOf: currencyOf,
      events: events,
      valuations: valuations,
    );
  }
}
