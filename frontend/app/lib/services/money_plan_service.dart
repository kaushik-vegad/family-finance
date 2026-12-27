import 'dart:async';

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

/// Reads for the debt-free plan and the 50-30-20 page. It changes no entry.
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

/// The average income of the last full months that have any (three at most),
/// or null when there is none.
Future<int?> averageMonthlyIncome(String householdId, String currency) async {
  final client = Supabase.instance.client;
  final now = DateTime.now();
  try {
    final (rows, reversed) = await (
      fetchAllPages((first, last) async => List<Map<String, dynamic>>.from(
          await client
              .from('transactions')
              .select('id, amount_minor, transaction_date, reversal_of_id')
              .eq('household_id', householdId)
              .eq('transaction_type', 'income')
              .eq('currency_code', currency)
              .gte('transaction_date',
                  toDbDate(DateTime(now.year, now.month - 3, 1)))
              .lt('transaction_date', toDbDate(DateTime(now.year, now.month)))
              .order('id')
              .range(first, last))),
      fetchReversedIds(client, householdId),
    ).wait;
    final months = <String>{};
    var total = 0;
    for (final r in rows) {
      if (r['reversal_of_id'] != null || reversed.contains(r['id'].toString())) {
        continue;
      }
      months.add(r['transaction_date'].toString().substring(0, 7));
      total += (r['amount_minor'] as num?)?.toInt() ?? 0;
    }
    return months.isEmpty || total <= 0 ? null : total ~/ months.length;
  } catch (failure) {
    noteProblem('money plan: average income', failure);
    return null;
  }
}

/// The extra payments ever made on each loan, as (amount, months ago).
Future<Map<String, List<(int, int)>>> extraPayments(
    String householdId, Set<String> loanIds) async {
  if (loanIds.isEmpty) return const {};
  final client = Supabase.instance.client;
  final now = DateTime.now();
  final (rows, reversed) = await (
    fetchAllPages((first, last) async => List<Map<String, dynamic>>.from(
        await client
            .from('transactions')
            .select('id, amount_minor, transaction_date, transfer_account_id, '
                'reversal_of_id')
            .eq('household_id', householdId)
            .eq('transaction_type', 'transfer')
            .inFilter('transfer_account_id', loanIds.toList())
            .ilike('description', 'Extra payment:%')
            .order('id')
            .range(first, last))),
    fetchReversedIds(client, householdId),
  ).wait;
  final result = <String, List<(int, int)>>{};
  for (final r in rows) {
    if (r['reversal_of_id'] != null || reversed.contains(r['id'].toString())) {
      continue;
    }
    final date = DateTime.parse(r['transaction_date'].toString().substring(0, 10));
    final ago = (now.year - date.year) * 12 + now.month - date.month;
    result
        .putIfAbsent(r['transfer_account_id'].toString(), () => [])
        .add(((r['amount_minor'] as num?)?.toInt() ?? 0, ago < 0 ? 0 : ago));
  }
  return result;
}

/// Choices on the plan pages, shared by everyone in the household. Each is one
/// row, so two people changing different things never undo each other. A copy
/// is kept on the device for when there is no connection.
class MoneyPlanChoices {
  MoneyPlanChoices(this.householdId, {this.onNotShared});

  final String householdId;

  /// Told when a change could not be saved for the others.
  final void Function()? onNotShared;

  DebtOrder order = DebtOrder.highestInterest;
  int safetyMonths = 6;

  /// Extra a month; null until chosen, then the safe amount is used.
  int? extraMinor;

  /// Cards whose balance is not paid in full, with the yearly rate in basis
  /// points.
  Map<String, int> cardRates = {};

  /// Where a category was moved to by hand.
  Map<String, MoneyBucket> buckets = {};

  /// What the database has, to send only what changed.
  Map<String, String> _shared = {};
  bool _reached = false;
  Timer? _soon;

  String get _key => 'money_plan.$householdId.choices';

  Map<String, String> _pack() => {
        'order': order == DebtOrder.smallestLoan ? 'smallest' : 'highest',
        'safety': '$safetyMonths',
        if (extraMinor case final extra?) 'extra': '$extra',
        for (final e in cardRates.entries) 'card:${e.key}': '${e.value}',
        for (final e in buckets.entries)
          if (e.key.length <= 200) 'bucket:${e.key}': e.value.name,
      };

  void _unpack(Map<String, String> from) {
    order = from['order'] == 'smallest'
        ? DebtOrder.smallestLoan
        : DebtOrder.highestInterest;
    safetyMonths = from['safety'] == '3' ? 3 : 6;
    extraMinor = int.tryParse(from['extra'] ?? '');
    cardRates = {
      for (final e in from.entries)
        if (e.key.startsWith('card:'))
          if (int.tryParse(e.value) case final rate?) e.key.substring(5): rate,
    };
    buckets = {
      for (final e in from.entries)
        if (e.key.startsWith('bucket:'))
          for (final b in MoneyBucket.values)
            if (b.name == e.value) e.key.substring(7): b,
    };
  }

  Future<void> load() async {
    final kept = await _kept();
    if (kept.isNotEmpty) _unpack(kept);
    try {
      final rows = await Supabase.instance.client
          .from('plan_choices')
          .select('choice, value')
          .eq('household_id', householdId);
      _shared = {
        for (final r in rows) r['choice'].toString(): r['value'].toString(),
      };
      _reached = true;
      // Nothing shared yet: this phone's own choices stay, and are shared with
      // the next change.
      if (_shared.isNotEmpty) {
        _unpack(_shared);
        await _keep();
      }
    } catch (failure) {
      noteProblem('money plan: load choices', failure);
    }
  }

  /// Keeps the choices here now, and shares them once typing has stopped.
  Future<void> save() async {
    _soon?.cancel();
    _soon = Timer(const Duration(milliseconds: 700), share);
    await _keep();
  }

  /// Call when leaving the page, so a last change is not lost.
  void close() {
    if (_soon?.isActive ?? false) {
      _soon!.cancel();
      share();
    }
  }

  Future<void> share() async {
    final now = _pack();
    final client = Supabase.instance.client;
    try {
      // Without the last look, what is here could be older than what the
      // others chose, so only add and change, never remove.
      final gone = [
        for (final key in _shared.keys)
          if (_reached && !now.containsKey(key)) key,
      ];
      final changed = {
        for (final e in now.entries)
          if (_shared[e.key] != e.value) e.key: e.value,
      };
      if (changed.isNotEmpty) {
        await client.from('plan_choices').upsert([
          for (final e in changed.entries)
            {'household_id': householdId, 'choice': e.key, 'value': e.value},
        ], onConflict: 'household_id,choice');
      }
      if (gone.isNotEmpty) {
        await client
            .from('plan_choices')
            .delete()
            .eq('household_id', householdId)
            .inFilter('choice', gone);
      }
      _shared = now;
    } catch (failure) {
      noteProblem('money plan: share choices', failure);
      onNotShared?.call();
    }
  }

  Future<Map<String, String>> _kept() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return {
        for (final line in prefs.getStringList(_key) ?? const <String>[])
          if (line.lastIndexOf('=') case final at when at > 0)
            line.substring(0, at): line.substring(at + 1),
      };
    } catch (failure) {
      noteProblem('money plan: read kept choices', failure);
      return const {};
    }
  }

  Future<void> _keep() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
          _key, [for (final e in _pack().entries) '${e.key}=${e.value}']);
    } catch (failure) {
      noteProblem('money plan: keep choices', failure);
    }
  }
}
