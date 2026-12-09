import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/credit_card_statement.dart' show toDbDate;
import '../models/recurring_transaction.dart';

/// Data access for recurring transactions. Permissions are enforced by the
/// database (RLS and the posting RPCs); this class only shapes requests.
class RecurringTransactionService {
  RecurringTransactionService([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  Future<List<RecurringTransaction>> load(String householdId) async {
    final rows = await _client
        .from('recurring_transactions')
        .select()
        .eq('household_id', householdId)
        .order('next_due_date', ascending: true);
    return [
      for (final row in rows)
        RecurringTransaction.fromJson(Map<String, dynamic>.from(row)),
    ];
  }

  /// Posts every automatic occurrence that is due. Returns how many were
  /// posted. Never throws: if the feature is not installed on the database
  /// yet, or the call fails, the app simply carries on without it.
  Future<int> postDue(String householdId) async {
    try {
      final result = await _client.rpc(
        'post_due_recurring_transactions',
        params: {'p_household_id': householdId},
      );
      return result is num ? result.toInt() : 0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> create({
    required String householdId,
    required String type,
    required String accountId,
    required String? transferAccountId,
    required int amountMinor,
    required String currencyCode,
    required String category,
    required String? description,
    required String frequency,
    required int intervalCount,
    required DateTime startDate,
    required DateTime? endDate,
    required bool autoPost,
  }) async {
    await _client.from('recurring_transactions').insert({
      'household_id': householdId,
      'transaction_type': type,
      'account_id': accountId,
      'transfer_account_id': transferAccountId,
      'amount_minor': amountMinor,
      'currency_code': currencyCode,
      'category_name': category,
      'description': (description == null || description.isEmpty)
          ? null
          : description,
      'frequency': frequency,
      'interval_count': intervalCount,
      'start_date': toDbDate(startDate),
      'end_date': endDate == null ? null : toDbDate(endDate),
      'auto_post': autoPost,
      'created_by': _client.auth.currentUser!.id,
    });
  }

  Future<void> update({
    required String id,
    required int amountMinor,
    required String category,
    required String? description,
    required String frequency,
    required int intervalCount,
    required DateTime? endDate,
    required bool autoPost,
  }) async {
    await _client.from('recurring_transactions').update({
      'amount_minor': amountMinor,
      'category_name': category,
      'description': (description == null || description.isEmpty)
          ? null
          : description,
      'frequency': frequency,
      'interval_count': intervalCount,
      'end_date': endDate == null ? null : toDbDate(endDate),
      'auto_post': autoPost,
    }).eq('id', id);
  }

  Future<void> setActive(String id, bool active) async {
    await _client
        .from('recurring_transactions')
        .update({'is_active': active}).eq('id', id);
  }

  /// Posts the next occurrence now, optionally with a different amount.
  Future<void> confirm(String id, {int? amountMinor}) async {
    await _client.rpc('confirm_recurring_occurrence', params: {
      'p_id': id,
      if (amountMinor != null) 'p_amount_minor': amountMinor,
    });
  }

  /// Skips the next occurrence without posting anything.
  Future<void> skip(String id) async {
    await _client.rpc('skip_recurring_occurrence', params: {'p_id': id});
  }

  Future<void> delete(String id) async {
    await _client.from('recurring_transactions').delete().eq('id', id);
  }

  /// A readable message for the errors people can actually run into.
  static String describeError(Object error) {
    final text = error is PostgrestException
        ? '${error.message} ${error.details ?? ''} ${error.code ?? ''}'
        : error.toString();
    final lower = text.toLowerCase();
    if (lower.contains('pgrst202') ||
        lower.contains('schema cache') ||
        (lower.contains('relation') && lower.contains('does not exist')) ||
        lower.contains('could not find the')) {
      return 'Recurring transactions are not set up on this database yet. '
          'The latest migration needs to be applied first.';
    }
    if (lower.contains('foreign key')) {
      return 'This schedule has posted or skipped history, so it cannot be '
          'deleted. Stop it instead.';
    }
    if (lower.contains('row-level security') ||
        lower.contains('permission')) {
      return 'You do not have permission to do that.';
    }
    if (error is PostgrestException) return error.message;
    return text;
  }
}
