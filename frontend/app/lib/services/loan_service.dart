import 'package:supabase_flutter/supabase_flutter.dart';

import 'perf_log.dart';
import '../models/credit_card_statement.dart' show toDbDate;
import '../models/card_emi.dart';
import '../models/loan.dart';
import '../models/loan_history.dart';
import '../models/loan_rate_change.dart';
import 'category_service.dart';

/// How a loan that the bank pays out in parts is followed.
class LoanPartTerms {
  const LoanPartTerms({
    required this.sanctionedMinor,
    required this.dailyInterest,
    required this.interestOnly,
  });

  final int? sanctionedMinor;
  final bool dailyInterest;
  final bool interestOnly;
}

/// Data access for loans. Permissions are enforced by the database (RLS and
/// the create_loan function, which runs with the caller's own rights).
class LoanService {
  LoanService([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  static const interestExpenseCategory = 'Loan Interest';
  static const interestIncomeCategory = 'Interest Income';
  static const chargesCategory = 'Loan Charges';
  static const writtenOffCategory = 'Written Off';
  static const adjustmentCategory = 'Loan Adjustment';

  Future<List<Map<String, dynamic>>> loadDetails(String householdId) async {
    final rows = await _client
        .from('loan_details')
        .select()
        .eq('household_id', householdId)
        .order('created_at');
    final details = [for (final row in rows) Map<String, dynamic>.from(row)];
    await _addStory(householdId, details);
    return details;
  }

  /// Adds the payouts and rate changes of loans whose interest is counted by
  /// the day: the interest of a month they fall in depends on them.
  Future<void> _addStory(
      String householdId, List<Map<String, dynamic>> details) async {
    if (!details.any((d) =>
        d['daily_interest'] == true || d['sanctioned_minor'] != null)) {
      return;
    }
    final found = await Future.wait([
      _client
          .from('loan_disbursements')
          .select('id, account_id, paid_on, amount_minor, before_app')
          .eq('household_id', householdId)
          .order('paid_on'),
      _client
          .from('loan_rate_changes')
          .select('account_id, effective_date, old_rate_bps, new_rate_bps')
          .eq('household_id', householdId)
          .order('effective_date')
          .order('created_at'),
    ]);
    for (final d in details) {
      bool mine(Map<String, dynamic> row) => row['account_id'] == d['account_id'];
      d['disbursements'] = found[0].where(mine).toList();
      d['rate_events'] = found[1].where(mine).toList();
    }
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

  /// Creates a loan the bank pays out in parts, with what it has paid out so
  /// far and the rates until now. Returns the account id.
  Future<String> createInParts({
    required String householdId,
    required String name,
    required String currency,
    required int outstandingMinor,
    required int principalMinor,
    required int? sanctionedMinor,
    required int annualRateBps,
    required int? tenureMonths,
    required int? emiMinor,
    required DateTime startDate,
    required DateTime? nextDueDate,
    required String? payFromAccountId,
    required String? counterparty,
    required String? notes,
    required bool dailyInterest,
    required bool interestOnly,
    required List<(DateTime, int)> disbursements,
    required List<(DateTime, int)> rates,
  }) async {
    final id = await _client.rpc('create_part_loan', params: {
      'p_household_id': householdId,
      'p_name': name,
      'p_currency': currency,
      'p_outstanding_minor': outstandingMinor,
      'p_principal_minor': principalMinor,
      'p_sanctioned_minor': sanctionedMinor,
      'p_annual_rate_bps': annualRateBps,
      'p_tenure_months': tenureMonths,
      'p_emi_minor': emiMinor,
      'p_start_date': toDbDate(startDate),
      'p_next_due_date': nextDueDate == null ? null : toDbDate(nextDueDate),
      'p_pay_from_account_id': payFromAccountId,
      'p_counterparty': counterparty,
      'p_notes': notes,
      'p_daily_interest': dailyInterest,
      'p_interest_only': interestOnly,
      'p_payouts': [
        for (final (date, amount) in disbursements)
          {'date': toDbDate(date), 'amount': amount},
      ],
      'p_rates': [
        for (final (date, rate) in rates)
          {'date': toDbDate(date), 'rate': rate},
      ],
    });
    return id.toString();
  }

  /// The bank paid out some more: into [intoAccountId], or straight to the
  /// builder or seller when it is null.
  Future<void> addDisbursement({
    required String accountId,
    required DateTime date,
    required int amountMinor,
    required String? intoAccountId,
    required int? newEmiMinor,
  }) =>
      _client.rpc('add_loan_disbursement', params: {
        'p_account_id': accountId,
        'p_paid_on': toDbDate(date),
        'p_amount_minor': amountMinor,
        'p_into_account_id': intoAccountId,
        'p_new_emi_minor': newEmiMinor,
      });

  Future<void> removeDisbursement(String id) => _client
      .rpc('remove_loan_disbursement', params: {'p_disbursement_id': id});

  /// The interest-only months are over: the full EMI is paid from [firstDue].
  Future<void> startFullEmi({
    required String accountId,
    required int emiMinor,
    required int months,
    required DateTime firstDue,
  }) async {
    await _client.from('loan_details').update({
      'interest_only': false,
      'emi_minor': emiMinor,
      'tenure_months': months,
      'next_due_date': toDbDate(firstDue),
    }).eq('account_id', accountId);
  }

  /// Adds a card EMI with the bank's own monthly table. With [takeOffCard],
  /// what is not billed yet moves off the card, because the whole purchase is
  /// still in its balance.
  Future<void> createCardEmi({
    required String householdId,
    required String cardAccountId,
    required String name,
    required BankEmi emi,
    required int gstBps,
    required bool takeOffCard,
  }) async {
    await _client.rpc('create_card_emi', params: {
      'p_household_id': householdId,
      'p_card_account_id': cardAccountId,
      'p_name': name,
      'p_annual_rate_bps': emi.annualRateBps,
      'p_gst_bps': gstBps,
      'p_months': [for (final m in emi.months) m.toJson()],
      'p_take_off_card': takeOffCard,
    });
  }

  Future<List<CardEmiMonth>> cardEmiMonths(String accountId) async {
    final rows = await _client
        .from('card_emi_months')
        .select('number, due_date, principal_minor, interest_minor, '
            'gst_minor, before_app, billed_at')
        .eq('account_id', accountId)
        .order('number');
    return [
      for (final row in rows)
        CardEmiMonth.fromJson(Map<String, dynamic>.from(row)),
    ];
  }

  /// Puts a month on the card, or corrects one that is on it.
  Future<void> setCardEmiMonth({
    required String accountId,
    required int number,
    required int principalMinor,
    required int interestMinor,
    required int gstMinor,
  }) async {
    await _client.rpc('set_card_emi_month', params: {
      'p_account_id': accountId,
      'p_number': number,
      'p_principal_minor': principalMinor,
      'p_interest_minor': interestMinor,
      'p_gst_minor': gstMinor,
    });
  }

  Future<void> setCardEmiGst(String accountId, int gstBps) async {
    await _client.rpc('set_card_emi_gst',
        params: {'p_account_id': accountId, 'p_gst_bps': gstBps});
  }

  /// Puts the months whose date has come on their cards. Returns how many.
  Future<int> billDueCardEmis(String householdId) async {
    try {
      final count = await _client.rpc('bill_due_card_emis',
          params: {'p_household_id': householdId});
      return count is num ? count.toInt() : 0;
    } catch (failure) {
      noteProblem('loan: billDueCardEmis', failure);
      return 0;
    }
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
    } catch (failure) {
      noteProblem('loan: ensureCategory', failure);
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
            loan.householdId, category, 'expense', 'Loans & EMIs');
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

  /// Pays off what is left of a loan you owe, from [fromAccountId]: the
  /// balance as a transfer into the loan (so it ends at zero), plus any
  /// interest up to today and closing charges as expenses. All entries are
  /// saved together or not at all, then the loan is closed.
  ///
  /// [amountMinor] is what the lender asked for (their closure letter), which
  /// can differ a little from the app's own figure. The loan still ends at
  /// zero: paying more saves the extra as a closing adjustment expense;
  /// paying less adjusts the loan itself by the gap.
  Future<void> payOff({
    required Loan loan,
    required String fromAccountId,
    required DateTime date,
    required int amountMinor,
    required int interestMinor,
    required int chargesMinor,
  }) async {
    final userId = _client.auth.currentUser!.id;
    Map<String, dynamic> expense(int amount, String category, String text) => {
          'household_id': loan.householdId,
          'transaction_type': 'expense',
          'account_id': fromAccountId,
          'transfer_account_id': null,
          'amount_minor': amount,
          'currency_code': loan.currencyCode,
          'category_name': category,
          'description': text,
          'transaction_date': toDbDate(date),
          'created_by': userId,
        };
    final rows = <Map<String, dynamic>>[
      if (amountMinor > 0)
        _transfer(
          householdId: loan.householdId,
          from: fromAccountId,
          to: loan.accountId,
          amountMinor: amountMinor < loan.outstandingMinor
              ? amountMinor
              : loan.outstandingMinor,
          currency: loan.currencyCode,
          date: date,
          description: loanPaidOffDescription(loan),
        ),
      // Paid more than the app's figure: the extra is a cost.
      if (amountMinor > loan.outstandingMinor)
        expense(amountMinor - loan.outstandingMinor, chargesCategory,
            loanClosingAdjustmentDescription(loan)),
      // Paid less: the lender settled for less, so the loan is adjusted by
      // the gap without touching any account.
      if (amountMinor < loan.outstandingMinor)
        {
          'household_id': loan.householdId,
          'transaction_type': 'income',
          'account_id': loan.accountId,
          'transfer_account_id': null,
          'amount_minor': loan.outstandingMinor - amountMinor,
          'currency_code': loan.currencyCode,
          'category_name': adjustmentCategory,
          'description': loanClosingAdjustmentDescription(loan),
          'transaction_date': toDbDate(date),
          'created_by': userId,
        },
      if (interestMinor > 0)
        expense(interestMinor, interestExpenseCategory,
            loanInterestDescription(loan)),
      if (chargesMinor > 0)
        expense(chargesMinor, chargesCategory, loanChargesDescription(loan)),
    ];
    if (interestMinor > 0) {
      await _ensureCategory(loan.householdId, interestExpenseCategory,
          'expense', 'Loans & EMIs');
    }
    if (chargesMinor > 0 || amountMinor > loan.outstandingMinor) {
      await _ensureCategory(
          loan.householdId, chargesCategory, 'expense', 'Loans & EMIs');
    }
    if (amountMinor < loan.outstandingMinor) {
      await _ensureCategory(
          loan.householdId, adjustmentCategory, 'income', 'Other Income');
    }
    if (rows.isNotEmpty) await _client.from('transactions').insert(rows);
    await setClosed(loan.accountId, true);
  }

  /// Settles money you lent: either it came back into [intoAccountId], or
  /// (with [writeOff]) it will not, and what is left is written off as an
  /// expense so it no longer counts as money owed to you.
  Future<void> settleLent({
    required Loan loan,
    required DateTime date,
    String? intoAccountId,
    bool writeOff = false,
  }) async {
    final userId = _client.auth.currentUser!.id;
    if (loan.outstandingMinor > 0) {
      if (writeOff) {
        await _ensureCategory(loan.householdId, writtenOffCategory, 'expense',
            'Loans & EMIs');
        await _client.from('transactions').insert({
          'household_id': loan.householdId,
          'transaction_type': 'expense',
          'account_id': loan.accountId,
          'transfer_account_id': null,
          'amount_minor': loan.outstandingMinor,
          'currency_code': loan.currencyCode,
          'category_name': writtenOffCategory,
          'description': loanWrittenOffDescription(loan),
          'transaction_date': toDbDate(date),
          'created_by': userId,
        });
      } else {
        await _client.from('transactions').insert(_transfer(
          householdId: loan.householdId,
          from: loan.accountId,
          to: intoAccountId!,
          amountMinor: loan.outstandingMinor,
          currency: loan.currencyCode,
          date: date,
          description: loanSettledDescription(loan),
        ));
      }
    }
    await setClosed(loan.accountId, true);
  }

  /// Pays [amountMinor] extra off a loan you owe, from [fromAccountId]: a
  /// transfer into the loan, plus any prepayment charges as an expense, all
  /// saved together. With [newEmiMinor] the EMI drops to it (the loan ends
  /// on the same date); without, the EMI stays and the loan ends sooner.
  Future<void> prepay({
    required Loan loan,
    required String fromAccountId,
    required DateTime date,
    required int amountMinor,
    int chargesMinor = 0,
    int? newEmiMinor,
  }) async {
    final userId = _client.auth.currentUser!.id;
    if (chargesMinor > 0) {
      await _ensureCategory(
          loan.householdId, chargesCategory, 'expense', 'Loans & EMIs');
    }
    await _client.from('transactions').insert([
      _transfer(
        householdId: loan.householdId,
        from: fromAccountId,
        to: loan.accountId,
        amountMinor: amountMinor,
        currency: loan.currencyCode,
        date: date,
        description: 'Extra payment: ${loan.name}',
      ),
      if (chargesMinor > 0)
        {
          'household_id': loan.householdId,
          'transaction_type': 'expense',
          'account_id': fromAccountId,
          'transfer_account_id': null,
          'amount_minor': chargesMinor,
          'currency_code': loan.currencyCode,
          'category_name': chargesCategory,
          'description': 'Prepayment charges: ${loan.name}',
          'transaction_date': toDbDate(date),
          'created_by': userId,
        },
    ]);
    if (newEmiMinor != null && newEmiMinor > 0) {
      await _client
          .from('loan_details')
          .update({'emi_minor': newEmiMinor}).eq('account_id', loan.accountId);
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
    LoanPartTerms? parts,
  }) async {
    await _client.from('loan_details').update({
      if (parts != null) ...{
        'sanctioned_minor': parts.sanctionedMinor,
        'daily_interest': parts.dailyInterest,
        'interest_only': parts.interestOnly,
      },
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
    if (lower.contains('create_part_loan') ||
        lower.contains('loan_disbursement') ||
        lower.contains('sanctioned_minor')) {
      return lower.contains('loan_details_sanctioned_check')
          ? 'The sanctioned amount cannot be less than what is disbursed.'
          : 'Loans paid out in parts are not set up on this database yet. '
              'Migration 20270105000100 needs to be applied first.';
    }
    if (lower.contains('record_loan_rate_change') ||
        lower.contains('loan_rate_changes')) {
      return 'Rate changes are not set up on this database yet. '
          'Migration 20261223000200 needs to be applied first.';
    }
    if (lower.contains('not enough money') ||
        lower.contains('over the credit limit')) {
      return error is PostgrestException ? error.message : text;
    }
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

  static const _movementColumns =
      'id, household_id, transaction_type, account_id, transfer_account_id, '
      'amount_minor, currency_code, category_name, description, '
      'transaction_date, created_by, created_at, reversal_of_id, '
      'reversal_reason, bill_id';

  /// Everything booked on [loan]: transfers into and out of its account,
  /// the interest entries named for it, and any reversals of those.
  Future<List<Map<String, dynamic>>> transactionsFor(Loan loan) async {
    final results = await Future.wait([
      _client
          .from('transactions')
          .select(_movementColumns)
          .eq('household_id', loan.householdId)
          .or('account_id.eq.${loan.accountId},'
              'transfer_account_id.eq.${loan.accountId}')
          .order('transaction_date', ascending: false)
          .limit(600),
      _client
          .from('transactions')
          .select(_movementColumns)
          .eq('household_id', loan.householdId)
          .inFilter('description', [
            loanInterestDescription(loan),
            loanGstDescription(loan),
            loanChargesDescription(loan),
            loanClosingAdjustmentDescription(loan),
          ])
          .order('transaction_date', ascending: false)
          .limit(600),
    ]);
    final rows = <String, Map<String, dynamic>>{};
    for (final list in results) {
      for (final row in list) {
        final map = Map<String, dynamic>.from(row);
        rows[map['id'].toString()] = map;
      }
    }
    // A reversed interest entry's reversal sits on the bank account with
    // another description, so it is fetched by what it reverses.
    final ids = rows.keys.toList();
    for (var start = 0; start < ids.length; start += 100) {
      final end = start + 100 < ids.length ? start + 100 : ids.length;
      final reversals = await _client
          .from('transactions')
          .select(_movementColumns)
          .inFilter('reversal_of_id', ids.sublist(start, end));
      for (final row in reversals) {
        final map = Map<String, dynamic>.from(row);
        rows[map['id'].toString()] = map;
      }
    }
    return rows.values.toList();
  }

  /// The rate changes recorded for [loan], newest first. Empty if the
  /// database does not have rate history yet (migration 20261223000200).
  Future<List<LoanRateChangeRecord>> rateChanges(Loan loan) async {
    try {
      final rows = await _client
          .from('loan_rate_changes')
          .select('effective_date, old_rate_bps, new_rate_bps, kept, '
              'old_emi_minor, new_emi_minor, old_tenure_months, '
              'new_tenure_months')
          .eq('account_id', loan.accountId)
          .order('effective_date', ascending: false)
          .order('created_at', ascending: false);
      return [
        for (final row in rows)
          LoanRateChangeRecord.fromJson(Map<String, dynamic>.from(row)),
      ];
    } on PostgrestException {
      return const [];
    }
  }

  /// Saves a new rate from [effectiveDate], keeping either the EMI (the
  /// tenure becomes [newTenureMonths]) or the tenure (the EMI becomes
  /// [newEmiMinor]), and updates the loan's terms in the same step.
  Future<void> recordRateChange({
    required Loan loan,
    required DateTime effectiveDate,
    required int newRateBps,
    required bool keepEmi,
    int? newEmiMinor,
    int? newTenureMonths,
  }) async {
    await _client.rpc('record_loan_rate_change', params: {
      'p_account_id': loan.accountId,
      'p_effective_date': toDbDate(effectiveDate),
      'p_new_rate_bps': newRateBps,
      'p_kept': keepEmi ? 'emi' : 'tenure',
      'p_new_emi_minor': keepEmi ? null : newEmiMinor,
      'p_new_tenure_months': keepEmi ? newTenureMonths : null,
    });
  }
}
