import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Saves a scanned bill as one expense. The database enforces who may write,
/// the same as for any transaction added by hand.
class BillScanService {
  BillScanService([SupabaseClient? client])
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;
  static final _dateFormat = DateFormat('yyyy-MM-dd');

  Future<void> saveExpense({
    required String householdId,
    required String accountId,
    required String currency,
    required int amountMinor,
    required String category,
    required String description,
    required DateTime date,
  }) async {
    final cleaned = description.replaceAll(RegExp(r'\s+'), ' ').trim();
    await _client.from('transactions').insert({
      'household_id': householdId,
      'transaction_type': 'expense',
      'account_id': accountId,
      'transfer_account_id': null,
      'amount_minor': amountMinor,
      'currency_code': currency,
      'category_name': category.trim().isEmpty ? 'Miscellaneous' : category.trim(),
      'description': cleaned.isEmpty
          ? null
          : (cleaned.length <= 500 ? cleaned : cleaned.substring(0, 500)),
      'transaction_date': _dateFormat.format(date),
      'created_by': _client.auth.currentUser!.id,
    });
  }
}
