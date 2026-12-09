import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/credit_card_statement.dart';

/// Data access for credit-card statements. Security is enforced by the
/// database (RLS and the allocation RPCs); this class only shapes requests.
class CreditCardStatementService {
  CreditCardStatementService([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  Future<List<CreditCardStatement>> loadStatements(String accountId) async {
    final rows = await _client
        .from('credit_card_statement_summary')
        .select()
        .eq('account_id', accountId)
        .order('statement_date', ascending: false);
    return rows
        .map<CreditCardStatement>(
          (row) => CreditCardStatement.fromJson(Map<String, dynamic>.from(row)),
        )
        .toList();
  }

  Future<List<UnallocatedPayment>> loadUnallocatedPayments(
    String accountId,
  ) async {
    final rows = await _client
        .from('credit_card_unallocated_payments')
        .select()
        .eq('card_account_id', accountId)
        .order('transaction_date', ascending: false);
    return rows
        .map<UnallocatedPayment>(
          (row) => UnallocatedPayment.fromJson(Map<String, dynamic>.from(row)),
        )
        .toList();
  }

  Future<List<StatementPayment>> loadPayments(String statementId) async {
    final allocations = await _client
        .from('credit_card_statement_payments')
        .select('id, transaction_id, allocated_amount_minor, created_at')
        .eq('statement_id', statementId)
        .order('created_at', ascending: false);
    if (allocations.isEmpty) return [];

    final transactionIds =
        allocations.map((row) => row['transaction_id'].toString()).toList();

    final transactions = await _client
        .from('transactions')
        .select('id, account_id, transaction_date, description')
        .inFilter('id', transactionIds);
    final byId = <String, Map<String, dynamic>>{
      for (final row in transactions)
        row['id'].toString(): Map<String, dynamic>.from(row),
    };

    final reversals = await _client
        .from('transactions')
        .select('reversal_of_id')
        .inFilter('reversal_of_id', transactionIds);
    final reversedIds = <String>{
      for (final row in reversals) row['reversal_of_id'].toString(),
    };

    return allocations.map<StatementPayment>((row) {
      final transactionId = row['transaction_id'].toString();
      final transaction = byId[transactionId];
      final dateText = transaction?['transaction_date']?.toString();
      final amount = row['allocated_amount_minor'];
      return StatementPayment(
        id: row['id'].toString(),
        transactionId: transactionId,
        allocatedMinor: amount is num ? amount.toInt() : 0,
        createdAt: DateTime.parse(row['created_at'].toString()),
        transactionDate: dateText == null || dateText.length < 10
            ? null
            : DateTime.parse(dateText.substring(0, 10)),
        sourceAccountId: transaction?['account_id']?.toString(),
        description: transaction?['description']?.toString(),
        reversed: reversedIds.contains(transactionId),
      );
    }).toList();
  }

  Future<void> createStatement({
    required String accountId,
    required String householdId,
    required DateTime periodStart,
    required DateTime periodEnd,
    required DateTime statementDate,
    required DateTime dueDate,
    required int totalMinor,
    required int minimumDueMinor,
    String? notes,
  }) async {
    await _client.from('credit_card_statements').insert({
      'account_id': accountId,
      'household_id': householdId,
      'statement_period_start': toDbDate(periodStart),
      'statement_period_end': toDbDate(periodEnd),
      'statement_date': toDbDate(statementDate),
      'payment_due_date': toDbDate(dueDate),
      'total_amount_minor': totalMinor,
      'minimum_due_minor': minimumDueMinor,
      'notes': notes,
    });
  }

  Future<void> updateStatement({
    required String statementId,
    required DateTime periodStart,
    required DateTime periodEnd,
    required DateTime statementDate,
    required DateTime dueDate,
    required int totalMinor,
    required int minimumDueMinor,
    String? notes,
  }) async {
    await _client.from('credit_card_statements').update({
      'statement_period_start': toDbDate(periodStart),
      'statement_period_end': toDbDate(periodEnd),
      'statement_date': toDbDate(statementDate),
      'payment_due_date': toDbDate(dueDate),
      'total_amount_minor': totalMinor,
      'minimum_due_minor': minimumDueMinor,
      'notes': notes,
    }).eq('id', statementId);
  }

  /// Fails at the database if payments are allocated to the statement.
  Future<void> deleteStatement(String statementId) async {
    await _client
        .from('credit_card_statements')
        .delete()
        .eq('id', statementId);
  }

  Future<void> allocatePayment({
    required String statementId,
    required String transactionId,
    required int amountMinor,
  }) async {
    await _client.rpc('allocate_statement_payment', params: {
      'p_statement_id': statementId,
      'p_transaction_id': transactionId,
      'p_amount_minor': amountMinor,
    });
  }

  Future<void> removePayment(String paymentId) async {
    await _client.rpc('remove_statement_payment', params: {
      'p_payment_id': paymentId,
    });
  }

  /// A readable message for database errors raised by the statement tables
  /// and RPCs.
  static String describeError(Object error) {
    if (error is PostgrestException) {
      final message = error.message;
      if (message.contains('credit_card_statements_unique_per_card')) {
        return 'A statement with this statement date already exists for this card.';
      }
      if (message.contains('credit_card_statements_minimum_check')) {
        return 'The minimum due cannot be more than the statement total.';
      }
      if (message.contains('credit_card_statements_due_check')) {
        return 'The due date cannot be before the statement date.';
      }
      if (message.contains('credit_card_statements_date_check')) {
        return 'The statement date cannot be before the end of the period.';
      }
      if (message.contains('credit_card_statements_period_check')) {
        return 'The period end cannot be before the period start.';
      }
      if (message.contains('credit_card_statement_payments_statement_id_fkey')) {
        return 'This statement has payments linked to it. Remove them first.';
      }
      if (message.contains('row-level security')) {
        return 'You do not have permission to do that.';
      }
      return message;
    }
    return error.toString();
  }
}
