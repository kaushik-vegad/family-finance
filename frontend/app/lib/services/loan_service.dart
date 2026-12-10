import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/credit_card_statement.dart' show toDbDate;
import '../models/loan.dart';
import 'category_service.dart';

/// Data access for loans. Permissions are enforced by the database (RLS and
/// the create_loan function, which runs with the caller's own rights).
class LoanService {
  LoanService([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  static const interestExpenseCategory = 'Loan Interest';
  static const interestIncomeCategory = 'Interest Income';

  Future<List<Map<String, dynamic>>> loadDetails(String householdId) async {
    final rows = await _client
        .from('loan_details')
        .select()
        .eq('household_id', householdId)
        .order('created_at');
    return [for (final row in rows) Map<String, dynamic>.from(row)];
  }

  /// Pairs each set of terms with its account (which carries the balance).
  static List<Loan> combine(
    List<Map<String, dynamic>> accounts,
    List<Map<String, dynamic>> details,
  ) {
    final byId = {
      for (final account in accounts) account['id'].toString(): account,
    };
    final loans = <Loan>[];
    for (final row in details) {
      final account = byId[row['account_id'].toString()];
      if (account == null) continue;
      loans.add(Loan.fromJson(account, row));
    }
    return loans;
  }

  /// Creates the loan account and its terms together. Returns the account id.
  Future<String> create({
    required String householdId,
    required String name,
    required LoanKind kind,
    required String currency,
    required int outstandingMinor,
    required int principalMinor,
    required int annualRateBps,
    required int? tenureMonths,
    required int? emiMinor,
    required DateTime startDate,
    required DateTime? nextDueDate,
    required String? payFromAccountId,
    required String? counterparty,
    required String? notes,
  }) async {
    final id = await _client.rpc('create_loan', params: {
      'p_household_id': householdId,
      'p_name': name,
      'p_kind': loanKindToString(kind),
      'p_currency': currency,
      'p_outstanding_minor': outstandingMinor,
      'p_principal_minor': principalMinor,
      'p_annual_rate_bps': annualRateBps,
      'p_tenure_months': tenureMonths,
      'p_emi_minor': emiMinor,
      'p_start_date': toDbDate(startDate),
      'p_next_due_date': nextDueDate == null ? null : toDbDate(nextDueDate),
      'p_pay_from_account_id': payFromAccountId,
      'p_counterparty': counterparty,
      'p_notes': notes,
    });
    return id.toString();
  }

  Map<String, dynamic> _transfer({
    required String householdId,
    required String from,
    required String to,
    required int amountMinor,
    required String currency,
    required DateTime date,
    required String description,
  }) {
    return {
      'household_id': householdId,
      'transaction_type': 'transfer',
      'account_id': from,
      'transfer_account_id': to,
      'amount_minor': amountMinor,
      'currency_code': currency,
      'category_name': 'Transfer',
      'description': description,
      'transaction_date': toDbDate(date),
      'created_by': _client.auth.currentUser!.id,
    };
  }

  /// Moves the money when a new loan starts: a loan or card EMI sends the
  /// amount to [otherAccountId]; money you lend goes out of it.
  Future<void> recordStart({
    required Loan loan,
    required String otherAccountId,
    required DateTime date,
  }) async {
    final amount = loan.principalMinor;
    final row = loan.isLiability
        ? _transfer(
            householdId: loan.householdId,
            from: loan.accountId,
            to: otherAccountId,
            amountMinor: amount,
            currency: loan.currencyCode,
            date: date,
            description: loan.kind == LoanKind.cardEmi
                ? 'Converted to EMI: ${loan.name}'
                : 'Loan received: ${loan.name}',
          )
        : _transfer(
            householdId: loan.householdId,
            from: otherAccountId,
            to: loan.accountId,
            amountMinor: amount,
            currency: loan.currencyCode,
            date: date,
            description: 'Lent: ${loan.name}',
          );
    await _client.from('transactions').insert(row);
  }

  Future<void> _ensureCategory(
    String householdId,
    String name,
    String kind,
    String group,
  ) async {
    try {
      await CategoryService(_client).create(
        householdId: householdId,
        name: name,
        kind: kind,
        groupName: group,
      );
    } catch (_) {
      // The category list may not be installed; the name still works.
    }
  }

  /// Records a payment (or, for money lent, a repayment received). The
  /// principal part is a transfer; the interest part is an expense, or income
  /// when it was lent. All rows are saved together or not at all.
  Future<void> recordPayment({
    required Loan loan,
    required String otherAccountId,
    required DateTime date,
    required int principalMinor,
    required int interestMinor,
    required DateTime? newNextDue,
  }) async {
    final userId = _client.auth.currentUser!.id;
    final rows = <Map<String, dynamic>>[];
    final label = loan.isLiability ? 'Payment' : 'Repayment received';

    if (principalMinor > 0) {
      rows.add(loan.isLiability
          ? _transfer(
              householdId: loan.householdId,
              from: otherAccountId,
              to: loan.accountId,
              amountMinor: principalMinor,
              currency: loan.currencyCode,
              date: date,
              description: '$label: ${loan.name}',
            )
          : _transfer(
              householdId: loan.householdId,
              from: loan.accountId,
              to: otherAccountId,
              amountMinor: principalMinor,
              currency: loan.currencyCode,
              date: date,
              description: '$label: ${loan.name}',
            ));
    }

    if (interestMinor > 0) {
      final category = loan.isLiability
          ? interestExpenseCategory
          : interestIncomeCategory;
      if (loan.isLiability) {
        await _ensureCategory(
            loan.householdId, category, 'expense', 'Loans & Insurance');
      }
      rows.add({
        'household_id': loan.householdId,
        'transaction_type': loan.isLiability ? 'expense' : 'income',
        'account_id': otherAccountId,
        'transfer_account_id': null,
        'amount_minor': interestMinor,
        'currency_code': loan.currencyCode,
        'category_name': category,
        'description': 'Interest: ${loan.name}',
        'transaction_date': toDbDate(date),
        'created_by': userId,
      });
    }

    if (rows.isEmpty) return;
    await _client.from('transactions').insert(rows);

    final repaid = principalMinor >= loan.outstandingMinor;
    final changes = <String, dynamic>{
      if (newNextDue != null && !repaid) 'next_due_date': toDbDate(newNextDue),
      if (repaid) 'status': 'closed',
    };
    if (changes.isNotEmpty) {
      await _client
          .from('loan_details')
          .update(changes)
          .eq('account_id', loan.accountId);
    }
  }

  Future<void> updateTerms({
    required String accountId,
    required int annualRateBps,
    required int? tenureMonths,
    required int? emiMinor,
    required DateTime? nextDueDate,
    required String? counterparty,
    required String? notes,
  }) async {
    await _client.from('loan_details').update({
      'annual_rate_bps': annualRateBps,
      'tenure_months': tenureMonths,
      'emi_minor': emiMinor,
      'next_due_date': nextDueDate == null ? null : toDbDate(nextDueDate),
      'counterparty': counterparty,
      'notes': notes,
    }).eq('account_id', accountId);
  }

  Future<void> setClosed(String accountId, bool closed) async {
    await _client
        .from('loan_details')
        .update({'status': closed ? 'closed' : 'active'}).eq(
            'account_id', accountId);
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
      return 'Loans are not set up on this database yet. '
          'The latest migration needs to be applied first.';
    }
    if (lower.contains('accounts_account_type_check')) {
      return 'Loans are not set up on this database yet. '
          'The latest migration needs to be applied first.';
    }
    if (lower.contains('row-level security') ||
        lower.contains('permission denied')) {
      return 'You do not have permission to do that. In a family workspace, '
          'only owners and admins can add loans.';
    }
    if (lower.contains('transfers must')) {
      return 'That account cannot be used here. Pick an account from the same '
          'workspace.';
    }
    if (error is PostgrestException) return error.message;
    return text;
  }
}
