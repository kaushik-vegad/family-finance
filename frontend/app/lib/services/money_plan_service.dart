import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/credit_card_statement.dart' show toDbDate;
import '../models/debt_plan.dart';
import '../models/finance_category.dart' show categoryKey;
import '../models/loan.dart';
import '../models/money_rule.dart';
import 'category_service.dart';
import 'loan_service.dart';
import 'perf_log.dart';
import 'transaction_queries.dart';

/// The household's entries and what is needed to sort them.
class MoneyData {
  const MoneyData({
    required this.entries,
    required this.loans,
    required this.investmentIds,
    required this.convertedIds,
    required this.groups,
    required this.from,
  });

  /// Without reversed entries, in the household's currency.
  final List<MoneyEntry> entries;
  final List<Loan> loans;
  final Set<String> investmentIds;
  final Set<String> convertedIds;

  /// Category group by category name (lower case).
  final Map<String, String> groups;

  /// The first day that was read.
  final DateTime from;

  Set<String> get loanIds => {
        for (final l in loans)
          if (l.isLiability) l.accountId,
      };

  MoneySplit split(DateTime from, DateTime before,
          Map<String, MoneyBucket> chosen) =>
      splitMoney(
        entries.where((e) => !e.date.isBefore(from) && e.date.isBefore(before)),
        loanIds: loanIds,
        investmentIds: investmentIds,
        convertedIds: convertedIds,
        groups: groups,
        chosen: chosen,
      );
}

/// Reads for the debt-free plan and the 50-30-20 page. It never writes to the
/// database; choices made on those pages are kept on the device.
class MoneyPlanService {
  MoneyPlanService([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  Future<MoneyData> load({
    required String householdId,
    required List<Map<String, dynamic>> accounts,
    required String currency,
    int months = 6,
  }) async {
    final now = DateTime.now();
    final from = DateTime(now.year, now.month - months, 1);
    final (rows, reversed, details, categories) = await (
      fetchAllPages((first, last) async => List<Map<String, dynamic>>.from(
          await _client
              .from('transactions')
              .select('id, transaction_type, account_id, transfer_account_id, '
                  'amount_minor, category_name, description, '
                  'transaction_date, reversal_of_id')
              .eq('household_id', householdId)
              .eq('currency_code', currency)
              .gte('transaction_date', toDbDate(from))
              .order('transaction_date')
              .order('id')
              .range(first, last))),
      fetchReversedIds(_client, householdId),
      LoanService(_client).loadDetails(householdId),
      CategoryService(_client).loadOrSeed(householdId, canWrite: false),
    ).wait;

    final loans = [
      for (final l in LoanService.combine(accounts, details))
        if (l.currencyCode == currency) l,
    ];
    final cardEmis = [
      for (final l in loans)
        if (l.kind == LoanKind.cardEmi) l.accountId,
    ];
    final converted = cardEmis.isEmpty
        ? const <Map<String, dynamic>>[]
        : await _client
            .from('transactions')
            .select('account_id')
            .eq('household_id', householdId)
            .eq('transaction_type', 'transfer')
            .inFilter('account_id', cardEmis)
            .ilike('description', 'Converted to EMI%');

    return MoneyData(
      from: from,
      loans: loans,
      investmentIds: {
        for (final a in accounts)
          if (a['account_type'] == 'investment') a['id'].toString(),
      },
      convertedIds: {for (final r in converted) r['account_id'].toString()},
      groups: {
        for (final c in categories)
          if (c.kind == 'expense' && c.groupName != null)
            categoryKey(c.name): c.groupName!,
      },
      entries: [
        for (final r in rows)
          if (r['reversal_of_id'] == null &&
              !reversed.contains(r['id'].toString()))
            MoneyEntry(
              date: DateTime.parse(
                  r['transaction_date'].toString().substring(0, 10)),
              type: r['transaction_type'].toString(),
              amountMinor: (r['amount_minor'] as num?)?.toInt() ?? 0,
              category: r['category_name']?.toString() ?? '',
              description: r['description']?.toString() ?? '',
              fromAccountId: r['account_id']?.toString(),
              toAccountId: r['transfer_account_id']?.toString(),
            ),
      ],
    );
  }
}

/// The last full months that have income in them, three at most, newest first.
List<DateTime> fullMonthsWithIncome(MoneyData data, DateTime today) => [
      for (var back = 1; back <= 3; back++)
        if (data.entries.any((e) =>
            e.type == 'income' &&
            e.date.year == DateTime(today.year, today.month - back).year &&
            e.date.month == DateTime(today.year, today.month - back).month))
          DateTime(today.year, today.month - back),
    ];

/// Choices kept on this device, for one household.
class MoneyPlanChoices {
  MoneyPlanChoices(this.householdId);

  final String householdId;

  DebtOrder order = DebtOrder.highestInterest;
  int safetyMonths = 6;

  /// Extra a month; null until chosen, then the safe amount is used.
  int? extraMinor;

  /// Cards whose balance is not paid in full, with the yearly rate in basis
  /// points.
  Map<String, int> cardRates = {};

  /// Where a category was moved to by hand.
  Map<String, MoneyBucket> buckets = {};

  String _key(String name) => 'money_plan.$householdId.$name';

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      order = prefs.getString(_key('order')) == 'smallest'
          ? DebtOrder.smallestLoan
          : DebtOrder.highestInterest;
      safetyMonths = prefs.getInt(_key('safety')) == 3 ? 3 : 6;
      extraMinor = prefs.getInt(_key('extra'));
      cardRates = {
        for (final (id, value) in _pairs(prefs, 'cards'))
          if (int.tryParse(value) case final rate?) id: rate,
      };
      buckets = {
        for (final (name, value) in _pairs(prefs, 'buckets'))
          for (final b in MoneyBucket.values)
            if (b.name == value) name: b,
      };
    } catch (failure) {
      noteProblem('money plan: load choices', failure);
    }
  }

  Iterable<(String, String)> _pairs(SharedPreferences prefs, String name) sync* {
    for (final line in prefs.getStringList(_key(name)) ?? const <String>[]) {
      final at = line.lastIndexOf('=');
      if (at > 0) yield (line.substring(0, at), line.substring(at + 1));
    }
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key('order'),
          order == DebtOrder.smallestLoan ? 'smallest' : 'highest');
      await prefs.setInt(_key('safety'), safetyMonths);
      final extra = extraMinor;
      if (extra == null) {
        await prefs.remove(_key('extra'));
      } else {
        await prefs.setInt(_key('extra'), extra);
      }
      await prefs.setStringList(_key('cards'),
          [for (final e in cardRates.entries) '${e.key}=${e.value}']);
      await prefs.setStringList(_key('buckets'),
          [for (final e in buckets.entries) '${e.key}=${e.value.name}']);
    } catch (failure) {
      noteProblem('money plan: save choices', failure);
    }
  }
}
