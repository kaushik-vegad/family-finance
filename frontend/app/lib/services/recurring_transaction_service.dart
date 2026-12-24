import 'package:supabase_flutter/supabase_flutter.dart';

import 'perf_log.dart';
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
    } catch (failure) {
      noteProblem('recurring transaction: postDue', failure);
      return 0;
    }
  }

  /// [dayOfMonth] is given when [startDate] had to be shortened to fit its
  /// month (the 31st, starting on 28 February), so later months go back to it.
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
    int? dayOfMonth,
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
      if (dayOfMonth != null &&
          frequency != 'weekly' &&
          dayOfMonth > startDate.day)
        'anchor_day': dayOfMonth,
      'end_date': endDate == null ? null : toDbDate(endDate),
      'auto_post': autoPost,
      'created_by': _client.auth.currentUser!.id,
    });
  }

  /// A SIP: a monthly transfer from [fromAccountId] into the investment
  /// [fundAccountId], posted automatically, optionally stepping up once a
  /// year. Returns false when the step-up could not be saved because the
  /// database update for it has not been run yet (the SIP itself is saved).
  Future<bool> createSip({
    required String householdId,
    required String fromAccountId,
    required String fundAccountId,
    required int amountMinor,
    required String currencyCode,
    required DateTime startDate,
    required String fundName,
    int? stepUpBps,
    int? stepUpMinor,
  }) async {
    final row = {
      'household_id': householdId,
      'transaction_type': 'transfer',
      'account_id': fromAccountId,
      'transfer_account_id': fundAccountId,
      'amount_minor': amountMinor,
      'currency_code': currencyCode,
      'category_name': 'Transfer',
      'description': 'SIP: $fundName',
      'frequency': 'monthly',
      'interval_count': 1,
      'start_date': toDbDate(startDate),
      'end_date': null,
      'auto_post': true,
      'created_by': _client.auth.currentUser!.id,
    };
    final stepUp = {
      if (stepUpBps != null) 'step_up_bps': stepUpBps,
      if (stepUpMinor != null) 'step_up_minor': stepUpMinor,
    };
    if (stepUp.isEmpty) {
      await _client.from('recurring_transactions').insert(row);
      return true;
    }
    try {
      await _client.from('recurring_transactions').insert({...row, ...stepUp});
      return true;
    } on PostgrestException catch (error) {
      if (!error.message.contains('step_up')) rethrow;
      await _client.from('recurring_transactions').insert(row);
      return false;
    }
  }

  /// Changes a SIP's monthly amount (its step-up, if any, runs on from it).
  Future<void> setAmount(String id, int amountMinor) async {
    await _client
        .from('recurring_transactions')
        .update({'amount_minor': amountMinor}).eq('id', id);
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

  /// Posts the occurrence due on [dueDate] now, optionally with a different
  /// amount. It is refused if that one was already posted or skipped, for
  /// example from another phone.
  Future<void> confirm(
    String id, {
    required DateTime dueDate,
    int? amountMinor,
  }) async {
    await _client.rpc('confirm_recurring_occurrence', params: {
      'p_id': id,
      'p_expected_date': toDbDate(dueDate),
      if (amountMinor != null) 'p_amount_minor': amountMinor,
    });
  }

  /// Skips the next occurrence without posting anything.
  Future<void> skip(String id) async {
    await _client.rpc('skip_recurring_occurrence', params: {'p_id': id});
  }

  /// Stops it for good, keeping its history: nothing more is posted, and
  /// it shows as finished. Used for stopping a SIP, and when one that has
  /// already posted or skipped something is deleted.
  Future<void> stop(String id) async {
    final row = await _client
        .from('recurring_transactions')
        .select('start_date, next_due_date')
        .eq('id', id)
        .single();
    final start = DateTime.parse(row['start_date'].toString());
    final next = DateTime.parse(row['next_due_date'].toString());
    final today = DateTime.now();
    // The day before the next one, so it reads as finished; never before
    // it began.
    var end = next.subtract(const Duration(days: 1));
    final todayDate = DateTime(today.year, today.month, today.day);
    if (end.isAfter(todayDate)) end = todayDate;
    if (end.isBefore(start)) end = start;
    await _client.from('recurring_transactions').update({
      'is_active': false,
      'end_date': toDbDate(end),
    }).eq('id', id);
  }

  /// Deletes it, or, when it already has history (posted or skipped
  /// payments), stops it instead so that history stays. Returns true when
  /// it was deleted.
  Future<bool> delete(String id) async {
    try {
      await _client.from('recurring_transactions').delete().eq('id', id);
      return true;
    } on PostgrestException catch (error) {
      if (error.code != '23503') rethrow;
      await stop(id);
      return false;
    }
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
