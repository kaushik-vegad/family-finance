import 'perf_log.dart';
import '../models/credit_card_statement.dart';
import '../models/loan.dart';
import '../models/recurring_transaction.dart';
import 'credit_card_statement_service.dart';
import 'loan_service.dart';
import 'recurring_transaction_service.dart';

/// What reminders are worked out from.
class ReminderData {
  const ReminderData({
    required this.statements,
    required this.loans,
    required this.recurring,
    required this.accountNames,
  });

  final List<CreditCardStatement> statements;
  final List<Loan> loans;
  final List<RecurringTransaction> recurring;
  final Map<String, String> accountNames;
}

/// Loads what is due soon. Statements and loans are optional: if that part of
/// the app is not installed yet, reminders still work for the rest.
class ReminderService {
  Future<ReminderData> load(
    String householdId,
    List<Map<String, dynamic>> accounts,
  ) async {
    final recurring = await RecurringTransactionService().load(householdId);

    var statements = <CreditCardStatement>[];
    final cardIds = [
      for (final account in accounts)
        if (account['account_type']?.toString() == 'credit_card')
          account['id'].toString(),
    ];
    try {
      statements = await CreditCardStatementService().loadOpenStatements(cardIds);
    } catch (failure) {
      noteProblem('reminder: load', failure);
      // Statements may not be installed yet; the rest still works.
    }

    var loans = <Loan>[];
    try {
      final details = await LoanService().loadDetails(householdId);
      loans = LoanService.combine(accounts, details);
    } catch (failure) {
      noteProblem('reminder: load', failure);
      // Loans may not be installed yet; the rest still works.
    }

    return ReminderData(
      statements: statements,
      loans: loans,
      recurring: recurring,
      accountNames: {
        for (final account in accounts)
          account['id'].toString(): account['name']?.toString() ?? '',
      },
    );
  }
}
