import 'package:supabase_flutter/supabase_flutter.dart';

import 'perf_log.dart';
import '../models/credit_card_statement.dart' show toDbDate;
import '../models/cash_forecast.dart' show forecastDate;
import '../models/investment.dart';
import '../models/investment_auto.dart';

/// Data access for investments. Permissions are enforced by the database (RLS
/// and the create_investment function, which runs with the caller's rights).
class InvestmentService {
  InvestmentService([SupabaseClient? client])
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

  Future<List<Map<String, dynamic>>> loadDetails(String householdId) async {
    final rows = await _client
        .from('investment_details')
        .select()
        .eq('household_id', householdId);
    return [for (final row in rows) Map<String, dynamic>.from(row)];
  }

  /// Every value typed in for the workspace, newest first.
  Future<List<Valuation>> loadValuations(String householdId) async {
    final rows = await _fetchAll((from, to) async =>
        List<Map<String, dynamic>>.from(await _client
            .from('investment_valuations')
            .select('account_id, as_of_date, value_minor')
            .eq('household_id', householdId)
            .order('as_of_date', ascending: false)
            .order('id')
            .range(from, to)));
    return [for (final row in rows) _valuation(row)].whereType<Valuation>().toList();
  }

  Valuation? _valuation(Map<String, dynamic> row) {
    final date = DateTime.tryParse(row['as_of_date']?.toString() ?? '');
    final value = row['value_minor'];
    if (date == null || value is! num) return null;
    return Valuation(
      accountId: row['account_id'].toString(),
      date: DateTime(date.year, date.month, date.day),
      valueMinor: value.toInt(),
    );
  }

  /// The latest value of each holding, as account id to minor units. Never
  /// throws: if the feature is not installed yet, there are simply no values
  /// and balances stay as they are.
  Future<Map<String, int>> latestValues(String householdId) async {
    try {
      final all = await loadValuations(householdId);
      final latest = latestValuations(all);
      final result = {
        for (final e in latest.entries) e.key: e.value.valueMinor,
      };
      // Holdings with an interest rate work out their own value for today.
      try {
        final today = forecastDate(DateTime.now());
        for (final holding in await loadAutoHoldings(householdId)) {
          result[holding.accountId] = accruedValueMinor(holding, today);
        }
      } catch (failure) {
        noteProblem('investment: latest values', failure);
        // Not installed yet, or offline: typed-in values still apply.
      }
      return result;
    } catch (failure) {
      noteProblem('investment: latest values', failure);
      return const {};
    }
  }

  /// Holdings that have an interest rate saved, with what is needed to grow
  /// them. Empty when none is set (or the columns do not exist yet).
  Future<List<AutoHolding>> loadAutoHoldings(String householdId) async {
    final detailRows = await _client
        .from('investment_details')
        .select('account_id, interest_rate_bps, compounding, maturity_date, '
            'opening_date')
        .eq('household_id', householdId)
        .not('interest_rate_bps', 'is', null);
    if (detailRows.isEmpty) return const [];

    final ids = [for (final row in detailRows) row['account_id'].toString()];
    final accountRows = await _client
        .from('accounts')
        .select('id, opening_balance_minor')
        .inFilter('id', ids);
    final openingById = {
      for (final row in accountRows)
        row['id'].toString(): (row['opening_balance_minor'] as num?)?.toInt() ?? 0,
    };
    final transfers =
        await loadTransfers(householdId: householdId, accountIds: ids);

    final result = <AutoHolding>[];
    for (final row in detailRows) {
      final id = row['account_id'].toString();
      final rate = (row['interest_rate_bps'] as num?)?.toInt();
      if (rate == null || !openingById.containsKey(id)) continue;
      result.add(AutoHolding(
        accountId: id,
        openingMinor: openingById[id] ?? 0,
        openingDate: DateTime.tryParse(row['opening_date']?.toString() ?? ''),
        transfers: transfers[id] ?? const [],
        rateBps: rate,
        compounding: row['compounding']?.toString(),
        maturityDate: DateTime.tryParse(row['maturity_date']?.toString() ?? ''),
      ));
    }
    return result;
  }

  /// Money moved into (positive) or out of (negative) each holding by
  /// transfers. Reversed transfers and their reversals are left out because
  /// they cancel each other.
  Future<Map<String, List<HoldingTransfer>>> loadTransfers({
    required String householdId,
    required List<String> accountIds,
  }) async {
    if (accountIds.isEmpty) return {};
    final ids = accountIds.join(',');

    final reversalRows = await _fetchAll((from, to) async =>
        List<Map<String, dynamic>>.from(await _client
            .from('transactions')
            .select('id, reversal_of_id')
            .eq('household_id', householdId)
            .not('reversal_of_id', 'is', null)
            .order('id')
            .range(from, to)));
    final reversed = reversalRows
        .map((row) => row['reversal_of_id']?.toString())
        .whereType<String>()
        .toSet();

    final rows = await _fetchAll((from, to) async =>
        List<Map<String, dynamic>>.from(await _client
            .from('transactions')
            .select('id, account_id, transfer_account_id, amount_minor, '
                'transaction_date, reversal_of_id')
            .eq('household_id', householdId)
            .eq('transaction_type', 'transfer')
            .or('account_id.in.($ids),transfer_account_id.in.($ids)')
            .order('transaction_date')
            .order('id')
            .range(from, to)));

    final wanted = accountIds.toSet();
    final result = <String, List<HoldingTransfer>>{};
    for (final row in rows) {
      if (row['reversal_of_id'] != null ||
          reversed.contains(row['id']?.toString())) {
        continue;
      }
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
      final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;
      if (date == null || amount <= 0) continue;
      final day = DateTime(date.year, date.month, date.day);
      final from = row['account_id']?.toString();
      final to = row['transfer_account_id']?.toString();
      // Into a holding: money put in. Out of a holding: money taken out.
      if (to != null && wanted.contains(to)) {
        (result[to] ??= []).add(HoldingTransfer(day, amount));
      }
      if (from != null && wanted.contains(from)) {
        (result[from] ??= []).add(HoldingTransfer(day, -amount));
      }
    }
    return result;
  }

  /// Creates the holding's account, its details and a first value together.
  Future<String> create({
    required String householdId,
    required String name,
    required String assetType,
    required String currency,
    required int investedMinor,
    required DateTime? openingDate,
    required String? institution,
    required String? notes,
    required int? valueMinor,
    required DateTime? valueDate,
  }) async {
    final id = await _client.rpc('create_investment', params: {
      'p_household_id': householdId,
      'p_name': name,
      'p_asset_type': assetType,
      'p_currency': currency,
      'p_invested_minor': investedMinor,
      'p_opening_date': openingDate == null ? null : toDbDate(openingDate),
      'p_institution': institution,
      'p_notes': notes,
      'p_value_minor': valueMinor,
      'p_value_date': valueDate == null ? null : toDbDate(valueDate),
    });
    return id.toString();
  }

  /// Saves the value on a date; a second value on the same date replaces it.
  Future<void> saveValuation({
    required String householdId,
    required String accountId,
    required DateTime date,
    required int valueMinor,
  }) async {
    try {
      await _client.from('investment_valuations').insert({
        'account_id': accountId,
        'household_id': householdId,
        'as_of_date': toDbDate(date),
        'value_minor': valueMinor,
        'created_by': _client.auth.currentUser!.id,
      });
    } on PostgrestException catch (error) {
      if (error.code != '23505') rethrow;
      await _client
          .from('investment_valuations')
          .update({'value_minor': valueMinor})
          .eq('account_id', accountId)
          .eq('as_of_date', toDbDate(date));
    }
  }

  Future<void> deleteValuation(String accountId, DateTime date) async {
    await _client
        .from('investment_valuations')
        .delete()
        .eq('account_id', accountId)
        .eq('as_of_date', toDbDate(date));
  }

  /// Adds details to an investment account that has none, or changes them.
  Future<void> saveDetails({
    required String householdId,
    required String accountId,
    required bool exists,
    required String assetType,
    required String? institution,
    required String? notes,
    AutoValueSettings? auto,
  }) async {
    final autoFields = auto == null ? const <String, Object?>{} : auto.toMap();
    if (exists) {
      await _client.from('investment_details').update({
        'asset_type': assetType,
        'institution': institution,
        'notes': notes,
        ...autoFields,
      }).eq('account_id', accountId);
    } else {
      await _client.from('investment_details').insert({
        'account_id': accountId,
        'household_id': householdId,
        'asset_type': assetType,
        'institution': institution,
        'notes': notes,
        ...autoFields,
        'created_by': _client.auth.currentUser!.id,
      });
    }
  }

  Future<void> setClosed(String accountId, bool closed) async {
    await _client
        .from('investment_details')
        .update({'status': closed ? 'closed' : 'active'})
        .eq('account_id', accountId);
  }

  /// Puts money into a holding (buying) or takes it out (selling) as a
  /// transfer with another account.
  Future<void> recordTransfer({
    required String householdId,
    required String holdingAccountId,
    required String otherAccountId,
    required bool moneyIn,
    required int amountMinor,
    required String currency,
    required DateTime date,
    required String description,
  }) async {
    await _client.from('transactions').insert({
      'household_id': householdId,
      'transaction_type': 'transfer',
      'account_id': moneyIn ? otherAccountId : holdingAccountId,
      'transfer_account_id': moneyIn ? holdingAccountId : otherAccountId,
      'amount_minor': amountMinor,
      'currency_code': currency,
      'category_name': 'Transfer',
      'description': description,
      'transaction_date': toDbDate(date),
      'created_by': _client.auth.currentUser!.id,
    });
  }

  /// A readable message for the errors people can actually run into.
  static String describeError(Object error) {
    final text = error is PostgrestException
        ? '${error.message} ${error.details ?? ''} ${error.code ?? ''}'
        : error.toString();
    final lower = text.toLowerCase();
    if (lower.contains('pgrst202') ||
        lower.contains('pgrst205') ||
        lower.contains('schema cache') ||
        (lower.contains('relation') && lower.contains('does not exist')) ||
        lower.contains('could not find the')) {
      return 'Investments are not set up on this database yet. '
          'The latest migration needs to be applied first.';
    }
    if (lower.contains('row-level security') ||
        lower.contains('permission denied')) {
      return 'You do not have permission to do that. In a family workspace, '
          'only owners and admins can add investments.';
    }
    if (lower.contains('transfers must')) {
      return 'That account cannot be used here. Pick an account from the same '
          'workspace.';
    }
    if (error is PostgrestException) return error.message;
    return text;
  }
}

/// The self-valuing settings of a holding. Fields that do not apply are null,
/// which clears them in the database.
class AutoValueSettings {
  const AutoValueSettings({
    this.rateBps,
    this.compounding,
    this.maturityDate,
    this.schemeCode,
    this.schemeName,
    this.units,
  });

  final int? rateBps;
  final String? compounding;
  final DateTime? maturityDate;
  final String? schemeCode;
  final String? schemeName;
  final double? units;

  Map<String, Object?> toMap() => {
        'interest_rate_bps': rateBps,
        'compounding': rateBps == null ? null : compounding,
        'maturity_date': maturityDate == null ? null : toDbDate(maturityDate!),
        'mf_scheme_code': schemeCode,
        'mf_scheme_name': schemeCode == null ? null : schemeName,
        'units': schemeCode == null ? null : units,
      };
}
