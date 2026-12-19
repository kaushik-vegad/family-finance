// Stores the bill behind a transaction, and what was bought on it.
//
// Nothing here is required for a transaction to work: a bill is extra detail,
// so every failure is swallowed rather than losing the transaction itself.

import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/bill_parser.dart';
import '../models/bill_review.dart';
import '../models/credit_card_statement.dart' show toDbDate;

/// One line of a saved bill, with the category the person has put it under.
class SavedBillItem {
  const SavedBillItem({
    required this.id,
    required this.lineNo,
    required this.description,
    required this.amountMinor,
    this.hsn,
    this.quantity,
    this.categoryName,
  });

  factory SavedBillItem.fromJson(Map<String, dynamic> json) => SavedBillItem(
        id: json['id'].toString(),
        lineNo: ((json['line_no'] as num?) ?? 0).toInt(),
        description: json['description']?.toString() ?? '',
        amountMinor: ((json['amount_minor'] as num?) ?? 0).toInt(),
        hsn: json['hsn']?.toString(),
        quantity: json['quantity'] as num?,
        categoryName: json['category_name']?.toString(),
      );

  final String id;
  final int lineNo;
  final String description;
  final int amountMinor;
  final String? hsn;
  final num? quantity;
  final String? categoryName;
}

/// A bill as it was saved, with its lines.
class SavedBill {
  const SavedBill({
    required this.id,
    required this.transactionId,
    required this.items,
    this.sellerName,
    this.invoiceNumber,
    this.invoiceDate,
    this.gstin,
    this.taxMinor,
    this.totalMinor,
    this.rawText,
    this.source = 'pdf',
  });

  factory SavedBill.fromJson(
    Map<String, dynamic> json,
    List<SavedBillItem> items,
  ) =>
      SavedBill(
        id: json['id'].toString(),
        transactionId: json['transaction_id'].toString(),
        items: items,
        sellerName: json['seller_name']?.toString(),
        invoiceNumber: json['invoice_number']?.toString(),
        invoiceDate:
            DateTime.tryParse(json['invoice_date']?.toString() ?? ''),
        gstin: json['gstin']?.toString(),
        taxMinor: (json['tax_minor'] as num?)?.toInt(),
        totalMinor: (json['total_minor'] as num?)?.toInt(),
        rawText: json['raw_text']?.toString(),
        source: json['source']?.toString() ?? 'pdf',
      );

  final String id;
  final String transactionId;
  final List<SavedBillItem> items;
  final String? sellerName;
  final String? invoiceNumber;
  final DateTime? invoiceDate;
  final String? gstin;
  final int? taxMinor;
  final int? totalMinor;
  final String? rawText;
  final String source;

  /// What the lines add up to. Usually a little under the bill total, which
  /// also carries delivery or handling.
  int get itemsTotalMinor =>
      items.fold<int>(0, (sum, item) => sum + item.amountMinor);

  bool get hasDetail =>
      items.isNotEmpty ||
      sellerName != null ||
      invoiceNumber != null ||
      taxMinor != null;
}

class BillService {
  BillService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  /// Saves what was read from a bill against a transaction that has just been
  /// created. Returns true when it was stored.
  Future<bool> saveForTransaction({
    required String transactionId,
    required String householdId,
    required String accountId,
    required ParsedBill bill,
    required String source,
  }) async {
    final user = _client.auth.currentUser;
    if (user == null) return false;
    try {
      final inserted = await _client
          .from('transaction_bills')
          .insert({
            'household_id': householdId,
            'transaction_id': transactionId,
            'account_id': accountId,
            'seller_name': bill.sellerName ?? bill.merchant,
            'invoice_number': bill.invoiceNumber,
            'invoice_date':
                bill.date == null ? null : toDbDate(bill.date!),
            'gstin': bill.gstin,
            'tax_minor': bill.taxMinor,
            'total_minor': bill.totalMinor,
            'source': source,
            // Long bills are trimmed: the useful part is near the top, and a
            // whole catalogue helps nobody.
            'raw_text': bill.text.length > 20000
                ? bill.text.substring(0, 20000)
                : bill.text,
            'created_by': user.id,
          })
          .select('id')
          .single();

      final billId = inserted['id'].toString();
      if (bill.items.isEmpty) return true;

      await _client.from('transaction_bill_items').insert([
        for (var i = 0; i < bill.items.length; i++)
          {
            'bill_id': billId,
            'household_id': householdId,
            'account_id': accountId,
            'line_no': i + 1,
            'description': bill.items[i].description,
            'hsn': bill.items[i].hsn,
            'quantity': bill.items[i].quantity,
            'unit_price_minor': bill.items[i].unitPriceMinor,
            'tax_minor': bill.items[i].taxMinor,
            'amount_minor': bill.items[i].amountMinor,
            // Worked out from the line's own words, so a bill can be split
            // between categories without typing each one in.
            'category_name': bill.items[i].category,
          },
      ]);
      return true;
    } catch (_) {
      // The transaction is saved either way; the bill is a nicety.
      return false;
    }
  }

  /// The bill behind a transaction, or null when there is none (or the
  /// tables are not installed yet).
  ///
  /// [billId] is set on entries that were saved a line at a time, where one
  /// bill stands behind several entries.
  Future<SavedBill?> loadForTransaction(String transactionId,
      {String? billId}) async {
    try {
      var query = _client.from('transaction_bills').select(
          'id, transaction_id, seller_name, invoice_number, invoice_date, gstin, tax_minor, total_minor, raw_text, source');
      final rows = billId == null
          ? await query.eq('transaction_id', transactionId).limit(1)
          : await query.eq('id', billId).limit(1);
      if (rows.isEmpty) return null;
      final bill = Map<String, dynamic>.from(rows.first);

      final itemRows = await _client
          .from('transaction_bill_items')
          .select(
              'id, line_no, description, hsn, quantity, amount_minor, category_name')
          .eq('bill_id', bill['id'])
          .order('line_no');

      return SavedBill.fromJson(bill, [
        for (final row in itemRows)
          SavedBillItem.fromJson(Map<String, dynamic>.from(row)),
      ]);
    } catch (_) {
      return null;
    }
  }

  /// Saves a scanned bill as one entry per line, all pointing at the same
  /// bill, so a shop trip is recorded the way it was actually spent.
  ///
  /// Anything the lines do not account for — delivery, handling, rounding —
  /// becomes one more entry, so the entries always come to what was charged.
  /// Returns how many entries were written, or 0 if nothing could be saved.
  Future<int> saveAsSeparateEntries({
    required String householdId,
    required String accountId,
    required String currency,
    required DateTime date,
    required int totalMinor,
    required String fallbackCategory,
    required String shopName,
    required ParsedBill bill,
    required String source,
  }) async {
    final user = _client.auth.currentUser;
    if (user == null || bill.items.length < 2) return 0;

    final inserted = await _client
        .from('transaction_bills')
        .insert({
          'household_id': householdId,
          'account_id': accountId,
          'seller_name': bill.sellerName ?? bill.merchant,
          'invoice_number': bill.invoiceNumber,
          'invoice_date': bill.date == null ? null : toDbDate(bill.date!),
          'gstin': bill.gstin,
          'tax_minor': bill.taxMinor,
          'total_minor': totalMinor,
          'source': source,
          'raw_text': bill.text.length > 20000
              ? bill.text.substring(0, 20000)
              : bill.text,
          'created_by': user.id,
        })
        .select('id')
        .single();
    final billId = inserted['id'].toString();

    final label = shopName.trim().isEmpty ? 'Bill' : shopName.trim();
    final day = toDbDate(date);
    final rows = <Map<String, dynamic>>[
      for (final item in bill.items)
        {
          'household_id': householdId,
          'transaction_type': 'expense',
          'account_id': accountId,
          'amount_minor': item.amountMinor,
          'currency_code': currency,
          'category_name': (item.category?.trim().isNotEmpty ?? false)
              ? item.category!.trim()
              : fallbackCategory,
          'description': '$label · ${item.description}',
          'transaction_date': day,
          'created_by': user.id,
          'bill_id': billId,
        },
    ];

    final covered =
        bill.items.fold<int>(0, (sum, item) => sum + item.amountMinor);
    final remainder = totalMinor - covered;
    if (remainder > 0) {
      rows.add({
        'household_id': householdId,
        'transaction_type': 'expense',
        'account_id': accountId,
        'amount_minor': remainder,
        'currency_code': currency,
        'category_name': fallbackCategory,
        'description': '$label · Other charges',
        'transaction_date': day,
        'created_by': user.id,
        'bill_id': billId,
      });
    }

    final saved = await _client.from('transactions').insert(rows).select('id');

    await _client.from('transaction_bill_items').insert([
      for (var i = 0; i < bill.items.length; i++)
        {
          'bill_id': billId,
          'household_id': householdId,
          'account_id': accountId,
          'line_no': i + 1,
          'description': bill.items[i].description,
          'hsn': bill.items[i].hsn,
          'quantity': bill.items[i].quantity,
          'amount_minor': bill.items[i].amountMinor,
          'category_name': bill.items[i].category,
          if (i < saved.length) 'transaction_id': saved[i]['id'],
        },
    ]);
    return rows.length;
  }

  /// What was chosen for each item on earlier bills, so the same item is
  /// filled in the same way next time. Empty when nothing is stored yet or
  /// it cannot be read.
  Future<Map<String, String>> loadItemMemory(String householdId) async {
    try {
      final rows = await _client
          .from('transaction_bill_items')
          .select('description, category_name')
          .eq('household_id', householdId)
          .not('category_name', 'is', null)
          .order('created_at', ascending: false)
          .limit(800);
      return buildItemMemory(
          [for (final row in rows) Map<String, dynamic>.from(row)]);
    } catch (_) {
      return const {};
    }
  }

  /// Saves a bill the person reviewed: one transaction for each planned
  /// entry, all pointing at the bill, and every line kept with the bill. A
  /// ticked line keeps its category (that is what is remembered next time)
  /// and points at its entry; an unticked line is kept for the record only.
  ///
  /// When [totalMinor] differs from what the entries add up to (the person
  /// changed the amount on the form), the difference is shared across them.
  /// Returns how many transactions were written.
  Future<int> saveReviewed({
    required String householdId,
    required String accountId,
    required String currency,
    required DateTime date,
    required int totalMinor,
    required String? description,
    required ParsedBill bill,
    required String source,
    required List<ReviewLine> lines,
    required List<PlannedEntry> entries,
  }) async {
    final user = _client.auth.currentUser;
    if (user == null || entries.isEmpty) return 0;

    final planned = entries.fold<int>(0, (s, e) => s + e.amountMinor);
    final amounts = shareAcross(
        [for (final e in entries) e.amountMinor], totalMinor - planned);

    final inserted = await _client
        .from('transaction_bills')
        .insert({
          'household_id': householdId,
          'account_id': accountId,
          'seller_name': bill.sellerName ?? bill.merchant,
          'invoice_number': bill.invoiceNumber,
          'invoice_date': bill.date == null ? null : toDbDate(bill.date!),
          'gstin': bill.gstin,
          'tax_minor': bill.taxMinor,
          'total_minor': bill.totalMinor ?? totalMinor,
          'source': source,
          'raw_text': bill.text.length > 20000
              ? bill.text.substring(0, 20000)
              : bill.text,
          'created_by': user.id,
        })
        .select('id')
        .single();
    final billId = inserted['id'].toString();

    final day = toDbDate(date);
    final single = entries.length == 1;
    final saved = await _client
        .from('transactions')
        .insert([
          for (var i = 0; i < entries.length; i++)
            {
              'household_id': householdId,
              'transaction_type': 'expense',
              'account_id': accountId,
              'amount_minor': amounts[i],
              'currency_code': currency,
              'category_name': entries[i].category,
              // A single entry keeps what was typed on the form.
              'description': single && (description?.trim().isNotEmpty ?? false)
                  ? description!.trim()
                  : entries[i].description,
              'transaction_date': day,
              'created_by': user.id,
              'bill_id': billId,
            },
        ])
        .select('id');

    final entryOfLine = <int, String>{};
    for (var i = 0; i < entries.length && i < saved.length; i++) {
      for (final line in entries[i].lines) {
        entryOfLine[line] = saved[i]['id'].toString();
      }
    }
    if (single && saved.isNotEmpty) {
      // Older screens find a one-entry bill through its transaction.
      try {
        await _client
            .from('transaction_bills')
            .update({'transaction_id': saved.first['id']}).eq('id', billId);
      } catch (_) {}
    }

    try {
      await _client.from('transaction_bill_items').insert([
        for (var i = 0; i < lines.length && i < bill.items.length; i++)
          {
            'bill_id': billId,
            'household_id': householdId,
            'account_id': accountId,
            'line_no': i + 1,
            'description': lines[i].description,
            'hsn': bill.items[i].hsn,
            'quantity': bill.items[i].quantity,
            'unit_price_minor': bill.items[i].unitPriceMinor,
            'tax_minor': bill.items[i].taxMinor,
            'amount_minor': lines[i].amountMinor,
            'category_name': lines[i].selected &&
                    lines[i].category.trim().isNotEmpty
                ? lines[i].category.trim()
                : null,
            if (entryOfLine[i] != null) 'transaction_id': entryOfLine[i],
          },
      ]);
    } catch (_) {
      // The entries are saved; the lines are a nicety.
    }
    return saved.length;
  }

  /// Puts one line under its own category, or back under the transaction's
  /// category when [categoryName] is null.
  Future<void> setItemCategory(String itemId, String? categoryName) async {
    await _client
        .from('transaction_bill_items')
        .update({'category_name': categoryName}).eq('id', itemId);
  }

  Future<void> renameItem(String itemId, String description) async {
    await _client
        .from('transaction_bill_items')
        .update({'description': description}).eq('id', itemId);
  }

  Future<void> deleteItem(String itemId) async {
    await _client.from('transaction_bill_items').delete().eq('id', itemId);
  }

  /// Splits a bill's transaction into one transaction per category.
  ///
  /// The original is reversed, so the ledger still shows what was recorded at
  /// the time, and a new transaction is written for each category found on
  /// the lines. Lines with no category of their own stay under the
  /// transaction's category, and anything the lines do not account for
  /// (delivery, handling, rounding) goes there too.
  ///
  /// Returns how many transactions were written.
  Future<int> splitByCategory({
    required Map<String, dynamic> transaction,
    required SavedBill bill,
  }) async {
    final user = _client.auth.currentUser;
    if (user == null) return 0;

    final fallback = () {
      final raw = transaction['category_name']?.toString().trim();
      return raw == null || raw.isEmpty ? 'Uncategorised' : raw;
    }();

    final groups = <String, int>{};
    for (final item in bill.items) {
      final key = (item.categoryName?.trim().isNotEmpty ?? false)
          ? item.categoryName!.trim()
          : fallback;
      groups[key] = (groups[key] ?? 0) + item.amountMinor;
    }
    if (groups.length < 2) return 0;

    // Whatever the lines do not cover belongs with the transaction's own
    // category: it is the delivery charge, the tip or the rounding.
    final total = ((transaction['amount_minor'] as num?) ?? 0).toInt();
    final covered = groups.values.fold<int>(0, (sum, value) => sum + value);
    final remainder = total - covered;
    if (remainder != 0) {
      groups[fallback] = (groups[fallback] ?? 0) + remainder;
    }
    groups.removeWhere((_, value) => value == 0);
    if (groups.length < 2) return 0;

    await _client.rpc('reverse_transaction', params: {
      'p_transaction_id': transaction['id'],
      'p_reason': 'Split into categories from the bill',
    });

    final baseDescription =
        transaction['description']?.toString().trim() ?? '';
    final rows = <Map<String, dynamic>>[
      for (final entry in groups.entries)
        {
          'household_id': transaction['household_id'],
          'transaction_type': transaction['transaction_type'],
          'account_id': transaction['account_id'],
          'transfer_account_id': transaction['transfer_account_id'],
          'amount_minor': entry.value,
          'currency_code': transaction['currency_code'],
          'category_name': entry.key,
          'description': baseDescription.isEmpty
              ? entry.key
              : '$baseDescription · ${entry.key}',
          'transaction_date': transaction['transaction_date'],
          'created_by': user.id,
        },
    ];
    await _client.from('transactions').insert(rows);
    return rows.length;
  }
}
