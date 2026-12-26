import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'perf_log.dart';
import '../models/statement_import.dart';

class ImportRules {
  const ImportRules({required this.rules, required this.available});

  final List<CategoryRule> rules;

  /// False when the rules table does not exist yet (migration not applied).
  final bool available;
}

class ImportResult {
  const ImportResult({
    required this.imported,
    required this.failedAt,
    this.error,
  });

  /// How many rows were saved.
  final int imported;

  /// Index (within the list sent) of the first row that was not saved, or null
  /// when everything was saved.
  final int? failedAt;
  final String? error;

  bool get ok => failedAt == null;
}

/// Data access for statement import. Permissions are enforced by the database.
class StatementImportService {
  StatementImportService([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;
  static final _dateFormat = DateFormat('yyyy-MM-dd');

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

  Future<ImportRules> loadRules(String householdId) async {
    try {
      final rows = await _fetchAll((from, to) async =>
          List<Map<String, dynamic>>.from(await _client
              .from('category_rules')
              .select('id, pattern, kind, category_name')
              .eq('household_id', householdId)
              .order('id')
              .range(from, to)));
      return ImportRules(
        rules: [
          for (final row in rows)
            CategoryRule(
              id: row['id'].toString(),
              pattern: row['pattern'].toString(),
              kind: row['kind'].toString(),
              category: row['category_name'].toString(),
            ),
        ],
        available: true,
      );
    } catch (failure) {
      noteProblem('statement import: loadRules', failure);
      return const ImportRules(rules: [], available: false);
    }
  }

  /// Saves a rule, or re-points the existing rule for the same pattern.
  Future<void> saveRule({
    required String householdId,
    required String pattern,
    required String kind,
    required String category,
  }) async {
    final userId = _client.auth.currentUser!.id;
    try {
      await _client.from('category_rules').insert({
        'household_id': householdId,
        'pattern': pattern.trim(),
        'kind': kind,
        'category_name': category,
        'created_by': userId,
      });
    } on PostgrestException catch (error) {
      if (error.code != '23505') rethrow;
      final existing = await _client
          .from('category_rules')
          .select('id, pattern')
          .eq('household_id', householdId)
          .eq('kind', kind);
      final key = pattern.trim().toLowerCase();
      final match = existing.firstWhere(
        (row) => row['pattern'].toString().trim().toLowerCase() == key,
      );
      await _client
          .from('category_rules')
          .update({'category_name': category}).eq('id', match['id']);
    }
  }

  /// Transactions already in the app for [accountId] between the two dates,
  /// as money in or out of that account. Reversed entries and the reversals
  /// themselves are left out because they cancel each other.
  Future<List<ExistingTransaction>> loadExisting({
    required String householdId,
    required String accountId,
    required DateTime from,
    required DateTime to,
  }) async {
    final reversalRows = await _fetchAll((start, end) async =>
        List<Map<String, dynamic>>.from(await _client
            .from('transactions')
            .select('id, reversal_of_id')
            .eq('household_id', householdId)
            .not('reversal_of_id', 'is', null)
            .order('id')
            .range(start, end)));
    final reversedIds = reversalRows
        .map((row) => row['reversal_of_id']?.toString())
        .whereType<String>()
        .toSet();

    final rows = await _fetchAll((start, end) async =>
        List<Map<String, dynamic>>.from(await _client
            .from('transactions')
            .select('id, transaction_type, account_id, transfer_account_id, '
                'amount_minor, transaction_date, reversal_of_id')
            .eq('household_id', householdId)
            .or('account_id.eq.$accountId,transfer_account_id.eq.$accountId')
            .gte('transaction_date', _dateFormat.format(from))
            .lte('transaction_date', _dateFormat.format(to))
            .order('transaction_date')
            .order('id')
            .range(start, end)));

    final result = <ExistingTransaction>[];
    for (final row in rows) {
      if (row['reversal_of_id'] != null ||
          reversedIds.contains(row['id']?.toString())) {
        continue;
      }
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
      final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;
      if (date == null || amount <= 0) continue;

      final type = row['transaction_type']?.toString();
      final bool moneyOut;
      if (type == 'expense') {
        moneyOut = true;
      } else if (type == 'income') {
        moneyOut = false;
      } else if (type == 'transfer') {
        moneyOut = row['account_id']?.toString() == accountId;
      } else {
        continue;
      }
      result.add(ExistingTransaction(
        date: DateTime(date.year, date.month, date.day),
        amountMinor: amount,
        moneyOut: moneyOut,
      ));
    }
    result.addAll(await _emiTotals(householdId, accountId, from, to));
    return result;
  }

  /// A bank can print a card EMI as one line where the app has two or three
  /// (principal, interest, GST), so the sums count as being there too.
  Future<List<ExistingTransaction>> _emiTotals(
    String householdId,
    String accountId,
    DateTime from,
    DateTime to,
  ) async {
    try {
      final emis = await _client
          .from('loan_details')
          .select('account_id')
          .eq('household_id', householdId)
          .eq('kind', 'card_emi')
          .eq('pay_from_account_id', accountId);
      if (emis.isEmpty) return const [];
      final months = await _client
          .from('card_emi_months')
          .select('due_date, principal_minor, interest_minor, gst_minor')
          .inFilter('account_id', [for (final e in emis) e['account_id']])
          .not('billed_at', 'is', null)
          .gte('due_date', _dateFormat.format(from))
          .lte('due_date', _dateFormat.format(to));
      final result = <ExistingTransaction>[];
      for (final month in months) {
        final date = DateTime.parse(month['due_date'].toString());
        final principal = (month['principal_minor'] as num).toInt();
        final interest = (month['interest_minor'] as num).toInt();
        final gst = (month['gst_minor'] as num).toInt();
        for (final sum in {
          if (principal > 0 && interest > 0) principal + interest,
          if (principal > 0 && gst > 0) principal + interest + gst,
          if (interest > 0 && gst > 0) interest + gst,
        }) {
          result.add(ExistingTransaction(
            date: DateTime(date.year, date.month, date.day),
            amountMinor: sum,
            moneyOut: true,
          ));
        }
      }
      return result;
    } catch (failure) {
      noteProblem('statement import: EMI totals', failure);
      return const [];
    }
  }

  /// Saves the ticked rows, in the order given (see [inSavingOrder]), up to
  /// 1000 in one go. Each batch is saved whole or not at all. Stops at the first failed batch;
  /// rows before it stay saved, and importing the same file again skips them as
  /// duplicates.
  Future<ImportResult> importDrafts({
    required String householdId,
    required String accountId,
    required String currency,
    required List<ImportDraft> drafts,
    String expenseFallback = 'Miscellaneous',
    String incomeFallback = 'Other Income',
    void Function(int done, int total)? onProgress,
  }) async {
    final userId = _client.auth.currentUser!.id;
    final rows = <Map<String, dynamic>>[
      for (final draft in drafts)
        if (draft.transferAccountId != null)
          // The person's own money moving (a sweep): out of this account to
          // the other one, or back from it.
          {
            'household_id': householdId,
            'transaction_type': 'transfer',
            'account_id':
                draft.row.moneyOut ? accountId : draft.transferAccountId,
            'transfer_account_id':
                draft.row.moneyOut ? draft.transferAccountId : accountId,
            'amount_minor': draft.row.amountMinor,
            'currency_code': currency,
            'category_name': 'Transfer',
            'description': _description(draft.row.description),
            'transaction_date': _dateFormat.format(draft.row.date!),
            'created_by': userId,
          }
        else
        {
          'household_id': householdId,
          'transaction_type': draft.type,
          'account_id': accountId,
          'transfer_account_id': null,
          'amount_minor': draft.row.amountMinor,
          'currency_code': currency,
          'category_name': draft.needsCategory
              ? (draft.type == 'income' ? incomeFallback : expenseFallback)
              : draft.category.trim(),
          'description': _description(draft.row.description),
          'transaction_date': _dateFormat.format(draft.row.date!),
          'created_by': userId,
        },
    ];

    var done = 0;
    for (var start = 0; start < rows.length; start += 1000) {
      final end = start + 1000 < rows.length ? start + 1000 : rows.length;
      try {
        await _client.from('transactions').insert(rows.sublist(start, end));
      } on PostgrestException catch (error) {
        return ImportResult(imported: done, failedAt: start, error: error.message);
      } catch (error) {
        return ImportResult(imported: done, failedAt: start, error: '$error');
      }
      done = end;
      onProgress?.call(done, rows.length);
    }
    return ImportResult(imported: done, failedAt: null);
  }

  String? _description(String text) {
    final cleaned = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty) return null;
    return cleaned.length <= 500 ? cleaned : cleaned.substring(0, 500);
  }

  /// Best effort: the import is already saved, so a missing history table must
  /// not turn it into an error.
  Future<void> recordImport({
    required String householdId,
    required String accountId,
    required String? fileName,
    required int rowsInFile,
    required int imported,
    required int duplicates,
    required int skipped,
    required int expenseMinor,
    required int incomeMinor,
  }) async {
    try {
      await _client.from('statement_imports').insert({
        'household_id': householdId,
        'account_id': accountId,
        'file_name': fileName != null && fileName.length > 200
            ? fileName.substring(0, 200)
            : fileName,
        'rows_in_file': rowsInFile,
        'imported_count': imported,
        'duplicate_count': duplicates,
        'skipped_count': skipped,
        'imported_expense_minor': expenseMinor,
        'imported_income_minor': incomeMinor,
        'created_by': _client.auth.currentUser!.id,
      });
    } catch (failure) {
      noteProblem('statement import: history', failure);
    }
  }
}
