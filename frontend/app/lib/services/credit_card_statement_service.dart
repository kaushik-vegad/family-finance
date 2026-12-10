import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/credit_card_statement.dart';
import '../models/statement_figures.dart';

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

  /// Statements that still have something to pay, across several cards.
  Future<List<CreditCardStatement>> loadOpenStatements(
    List<String> accountIds,
  ) async {
    if (accountIds.isEmpty) return [];
    final rows = await _client
        .from('credit_card_statement_summary')
        .select()
        .inFilter('account_id', accountIds);
    return rows
        .map<CreditCardStatement>(
          (row) => CreditCardStatement.fromJson(Map<String, dynamic>.from(row)),
        )
        .where((statement) =>
            statement.status != StatementStatus.paid &&
            statement.remainingMinor > 0)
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

  /// Every transaction that touches the card, oldest first (paged, because
  /// the API returns at most 1000 rows per request).
  Future<List<CardLedgerEntry>> loadCardLedger(String accountId) async {
    const pageSize = 1000;
    final entries = <CardLedgerEntry>[];
    var from = 0;
    while (true) {
      final rows = await _client
          .from('transactions')
          .select(
              'id, transaction_type, account_id, transfer_account_id, amount_minor, transaction_date, category_name, description')
          .or('account_id.eq.$accountId,transfer_account_id.eq.$accountId')
          .order('transaction_date', ascending: true)
          .order('id', ascending: true)
          .range(from, from + pageSize - 1);
      for (final row in rows) {
        entries.add(CardLedgerEntry.fromJson(Map<String, dynamic>.from(row)));
      }
      if (rows.length < pageSize) break;
      from += pageSize;
    }
    return entries;
  }

  /// Statement figures worked out from recorded transactions.
  Future<StatementFigures> figuresFor({
    required String accountId,
    required int openingBalanceMinor,
    required DateTime periodStart,
    required DateTime periodEnd,
  }) async {
    final ledger = await loadCardLedger(accountId);
    return computeStatementFigures(
      openingBalanceMinor: openingBalanceMinor,
      entries: ledger,
      cardAccountId: accountId,
      periodStart: periodStart,
      periodEnd: periodEnd,
    );
  }

  /// Brings an unpaid statement's total in line with the recorded
  /// transactions. Returns the new total when it changed, otherwise null.
  /// Fully paid statements are left alone, and a total is never set below what
  /// has already been paid (the database would refuse it).
  Future<int?> syncStatementFromTransactions({
    required CreditCardStatement statement,
    required List<CardLedgerEntry> ledger,
    required int openingBalanceMinor,
  }) async {
    if (statement.status == StatementStatus.paid) return null;
    final figures = computeStatementFigures(
      openingBalanceMinor: openingBalanceMinor,
      entries: ledger,
      cardAccountId: statement.accountId,
      periodStart: statement.periodStart,
      periodEnd: statement.periodEnd,
    );
    final newTotal = figures.totalDueMinor;
    if (newTotal == statement.totalMinor) return null;
    if (newTotal < statement.paidMinor) return null;

    var minimum = statement.minimumDueMinor;
    if (minimum == estimateMinimumDueMinor(statement.totalMinor)) {
      minimum = estimateMinimumDueMinor(newTotal);
    }
    if (minimum > newTotal) minimum = newTotal;

    await _client.from('credit_card_statements').update({
      'total_amount_minor': newTotal,
      'minimum_due_minor': minimum,
    }).eq('id', statement.id);
    return newTotal;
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
