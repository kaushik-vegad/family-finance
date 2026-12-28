import 'dart:async';

import '../models/account_rules.dart';
import '../models/money_format.dart';
import 'dart:convert';
import 'dart:typed_data';

import '../services/report_export.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import '../widgets/phone_nav_bar.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../widgets/finance_sidebar.dart';
import 'transaction_details_screen.dart';
import '../services/category_service.dart';
import '../widgets/category_field.dart';
import '../widgets/skeleton.dart';
import '../services/live_updates.dart';
import '../services/local_snapshot.dart';
import '../services/perf_log.dart';
import '../widgets/load_on_scroll.dart';
import '../widgets/stat_tiles.dart';

class TransactionsScreen extends StatefulWidget {
  const TransactionsScreen({
    super.key,
    required this.householdId,
    required this.householdName,
    required this.accounts,
    required this.role,
    required this.onAddTransaction,
    this.initialCategory,
    this.initialType,
  });

  /// Opens with this category filter, e.g. 'unsorted' for entries still in
  /// Miscellaneous (or with none).
  final String? initialCategory;

  /// Opens with this type filter, e.g. 'expense'.
  final String? initialType;

  final String householdId;
  final String householdName;
  final List<Map<String, dynamic>> accounts;
  final String role;
  final Future<void> Function() onAddTransaction;

  @override
  State<TransactionsScreen> createState() => _TransactionsScreenState();
}

class _TransactionsScreenState extends State<TransactionsScreen> {
  static const int _pageSize = 50;

  final SupabaseClient _client = Supabase.instance.client;
  final TextEditingController _searchController = TextEditingController();
  final List<Map<String, dynamic>> _transactions = [];
  final Set<String> _reversedTransactionIds = <String>{};

  int _nextOffset = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  // Pages fetched on their own (no scrolling) since the person last
  // scrolled: a filter that matches little would otherwise pull in the
  // whole history.
  int _autoPages = 0;
  bool _pageQueued = false;
  bool _exporting = false;
  String? _error;

  String _search = '';

  String _typeFilter = 'all';
  String _accountFilter = 'all';
  String _categoryFilter = 'all';
  String _currencyFilter = 'all';
  // This month by default: its totals are complete, where "everything"
  // could only ever add up what had been scrolled to.
  String _periodFilter = 'thismonth';
  String _statusFilter = 'all';
  String _amountFilter = 'any';
  DateTimeRange? _dateRange;
  int _sortColumnIndex = 0;
  bool _sortAscending = false;

  Map<String, dynamic> get _accountsById => {
        for (final account in widget.accounts) account['id'] as String: account,
      };

  @override
  void initState() {
    super.initState();
    _categoryFilter = widget.initialCategory ?? 'all';
    _typeFilter = widget.initialType ?? 'all';
    _showKept();
    _loadTransactions(reset: true);
    _loadCategoryGroups();
    LiveUpdates.instance.changes.addListener(_onLiveChange);
  }

  /// Someone else changed something. The list stays where it is until the
  /// person asks for the new one.
  void _onLiveChange() {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: const Text('Your family changed something here.'),
        action: SnackBarAction(
          label: 'Show',
          onPressed: () {
            if (mounted) _loadTransactions(reset: true);
          },
        ),
      ));
  }

  /// Each category's main category, for filtering by a whole group.
  Map<String, String> _groupOfCategory = const {};

  Future<void> _loadCategoryGroups() async {
    try {
      final list = await CategoryService().load(widget.householdId);
      if (!mounted) return;
      setState(() => _groupOfCategory = {
            for (final c in list)
              if ((c.groupName ?? '').trim().isNotEmpty)
                c.name: c.groupName!.trim(),
          });
    } catch (failure) {
      noteProblem('transactions: loadCategoryGroups', failure);
      // Without groups the lists are still searchable, just not grouped.
    }
  }

  /// Account groups, in the order of the Accounts page.
  static const _accountGroups = <(String, Set<String>, IconData)>[
    ('Bank', {'bank'}, Icons.account_balance_outlined),
    ('Cards', {'credit_card'}, Icons.credit_card_outlined),
    ('Loans & lending', {'loan', 'receivable'}, Icons.request_quote_outlined),
    ('Investments', {'investment'}, Icons.show_chart),
    ('Cash & wallets', {'cash', 'wallet'}, Icons.account_balance_wallet_outlined),
  ];

  String _accountGroupOf(String? id) {
    final type = _accountsById[id]?['account_type']?.toString() ?? 'other';
    for (final (title, types, _) in _accountGroups) {
      if (types.contains(type)) return title;
    }
    return 'Other';
  }

  /// The category filter in words: a category, or "Food · all".
  String _categoryLabel(String value) => value == 'unsorted'
      ? 'Miscellaneous'
      : value.startsWith('group:')
          ? '${value.substring(6)} · all'
          : value;

  bool _categoryMatches(String category) {
    if (_categoryFilter == 'all') return true;
    if (_categoryFilter == 'unsorted') {
      final name = category.trim().toLowerCase();
      return name.isEmpty ||
          name == 'miscellaneous' ||
          name == 'uncategorised' ||
          name == 'uncategorized';
    }
    if (_categoryFilter.startsWith('group:')) {
      final group = _categoryFilter.substring(6);
      return category == group || _groupOfCategory[category] == group;
    }
    return category == _categoryFilter;
  }

  bool _accountMatches(String? accountId, String? transferAccountId) {
    if (_accountFilter == 'all') return true;
    if (_accountFilter.startsWith('type:')) {
      final group = _accountFilter.substring(5);
      return (accountId != null && _accountGroupOf(accountId) == group) ||
          (transferAccountId != null &&
              _accountGroupOf(transferAccountId) == group);
    }
    return accountId == _accountFilter || transferAccountId == _accountFilter;
  }

  String get _keptName => 'spend.${widget.householdId}';

  /// The first page as it was last time, kept on the phone, shown at once
  /// while the fresh one loads.
  Future<void> _showKept() async {
    final user = _client.auth.currentUser;
    if (user == null) return;
    final kept = await const LocalSnapshot().load(user.id, _keptName);
    // Too late if the fresh page has already arrived.
    if (kept is! Map || !mounted || _transactions.isNotEmpty) return;
    try {
      final rows = [
        for (final row in kept['rows'] as List)
          Map<String, dynamic>.from(row as Map)
      ];
      final reversed = [
        for (final id in kept['reversed'] as List) id.toString()
      ];
      setState(() {
        _transactions.addAll(rows);
        _reversedTransactionIds.addAll(reversed);
      });
      mark('spend: last list shown from the phone');
    } catch (_) {
      // A kept list that cannot be read is simply not used.
    }
  }

  @override
  void dispose() {
    LiveUpdates.instance.changes.removeListener(_onLiveChange);
    _searchController.dispose();
    super.dispose();
  }

  /// The end of the list is near: fetch the next page now, so it is there
  /// before the person scrolls to it.
  void _nearEnd(bool scrolling) {
    if (scrolling) _autoPages = 0;
    if (!_hasMore || _loading || _loadingMore || _error != null) return;
    if (_pageQueued || (!scrolling && _autoPages >= 5)) return;
    if (!scrolling) _autoPages++;
    _pageQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pageQueued = false;
      if (mounted) _loadTransactions();
    });
  }

  Future<void> _loadTransactions({bool reset = false}) async {
    if (_loadingMore || (_loading && !reset)) return;

    if (reset) {
      // The list on screen stays until the new one arrives, rather than
      // emptying to a spinner for each reload.
      setState(() {
        _loading = true;
        _error = null;
      });
    } else {
      setState(() => _loadingMore = true);
    }

    final offset = reset ? 0 : _nextOffset;

    try {
      final pageQuery = _client
          .from('transactions')
          .select(
            'id, household_id, transaction_type, account_id, '
            'transfer_account_id, amount_minor, currency_code, '
            'category_name, description, transaction_date, created_by, created_at, '
            'reversal_of_id, reversal_reason, bill_id',
          )
          .eq('household_id', widget.householdId)
          .order('transaction_date', ascending: false)
          .order('created_at', ascending: false)
          // Imported rows share a date and a time: without this, a page
          // could repeat one entry and miss another.
          .order('id', ascending: false)
          .range(offset, offset + _pageSize - 1);
      // On a fresh load the reversal links go out at the same time as the
      // page, not after it.
      final results = await timed(
          reset ? 'spend: first page' : 'spend: older page',
          () => Future.wait<List<Map<String, dynamic>>>([
                pageQuery,
                if (reset)
                  _client
                      .from('transactions')
                      .select('reversal_of_id')
                      .eq('household_id', widget.householdId)
                      .not('reversal_of_id', 'is', null),
              ]));

      if (!mounted) return;
      final page = List<Map<String, dynamic>>.from(results[0]);
      final reversedIds = <String>{
        if (reset)
          ...results[1]
              .map((row) => row['reversal_of_id']?.toString())
              .whereType<String>(),
      };
      if (reset) {
        final user = _client.auth.currentUser;
        if (user != null) {
          unawaited(const LocalSnapshot().save(user.id, _keptName, {
            'rows': page,
            'reversed': reversedIds.toList(),
          }));
        }
      }
      setState(() {
        if (reset) {
          // Swapped in whole, so the list never stands empty in between.
          _transactions.clear();
          _reversedTransactionIds.clear();
        }
        _reversedTransactionIds.addAll(reversedIds);
        _transactions.addAll(page);
        _nextOffset = offset + page.length;
        _hasMore = page.length == _pageSize;
        _loading = false;
        _loadingMore = false;
        _error = null;
      });
      // A dated period is filled in whole, so its totals are complete.
      if (reset && _periodStart(DateTime.now()) != null) {
        unawaited(_loadAllMatching());
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = error.toString();
      });
    }
  }

  List<String> get _categories {
    final values = _transactions
        .map((row) => row['category_name']?.toString() ?? '')
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    return values;
  }

  List<String> get _currencies {
    final values = _transactions
        .map((row) => row['currency_code']?.toString() ?? '')
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    return values;
  }

  /// What the list shows. Reversal entries are hidden unless the Status
  /// filter asks for them: the entry they reverse already shows, struck
  /// through, where the money went back.
  List<Map<String, dynamic>> get _filteredTransactions =>
      _matching(hideReversalEntries: _statusFilter == 'all');

  /// What a download holds: the same filters, but reversal entries are always
  /// kept, so the exported history is complete.
  List<Map<String, dynamic>> get _exportedTransactions =>
      _matching(hideReversalEntries: false);

  /// The first day the period filter shows, or null for no lower limit.
  DateTime? _periodStart(DateTime now) => switch (_periodFilter) {
        'thismonth' => DateTime(now.year, now.month, 1),
        'lastmonth' => DateTime(now.year, now.month - 1, 1),
        'last30' => DateTime(now.year, now.month, now.day)
            .subtract(const Duration(days: 29)),
        'last3months' => DateTime(now.year, now.month - 2, 1),
        'thisyear' => DateTime(now.year, 1, 1),
        'custom' => _dateRange?.start,
        _ => null,
      };

  /// The last day the period filter shows, or null for up to today.
  DateTime? _periodEnd(DateTime now) => switch (_periodFilter) {
        'lastmonth' => DateTime(now.year, now.month, 0),
        'custom' => _dateRange?.end,
        _ => null,
      };

  String get _periodLabel {
    final now = DateTime.now();
    return switch (_periodFilter) {
      'thismonth' => DateFormat('MMMM').format(now),
      'lastmonth' => DateFormat('MMMM').format(DateTime(now.year, now.month - 1)),
      'last30' => 'Last 30 days',
      'last3months' => '3 months',
      'thisyear' => '${now.year}',
      'custom' when _dateRange != null =>
        '${DateFormat('d MMM').format(_dateRange!.start)} – '
            '${DateFormat('d MMM').format(_dateRange!.end)}',
      _ => 'All time',
    };
  }

  /// True when every entry of the period is loaded, so totals are complete.
  bool get _periodComplete {
    if (!_hasMore) return true;
    final start = _periodStart(DateTime.now());
    if (start == null || _transactions.isEmpty) return false;
    final oldest = DateTime.tryParse(
        _transactions.last['transaction_date']?.toString() ?? '');
    return oldest != null && oldest.isBefore(start);
  }

  /// Loads older pages until everything the filters can show is here, so a
  /// download holds every matching entry and not only what was scrolled to.
  Future<void> _loadAllMatching() async {
    final start = _periodStart(DateTime.now());
    var guard = 0;
    while (_hasMore && mounted && guard < 400) {
      if (start != null && _transactions.isNotEmpty) {
        final oldest = DateTime.tryParse(
            _transactions.last['transaction_date']?.toString() ?? '');
        if (oldest != null && oldest.isBefore(start)) break;
      }
      final before = _transactions.length;
      await _loadTransactions();
      if (_error != null || _transactions.length == before) break;
      guard++;
    }
  }

  List<Map<String, dynamic>> _matching({required bool hideReversalEntries}) {
    final query = _search.trim().toLowerCase();
    final now = DateTime.now();
    final periodStart = _periodStart(now);
    final periodEnd = _periodEnd(now);

    return _transactions.where((row) {
      final type = row['transaction_type']?.toString() ?? '';
      final accountId = row['account_id']?.toString() ?? '';
      final transferAccountId = row['transfer_account_id']?.toString();
      final category = row['category_name']?.toString() ?? '';
      final description = _tableDescription(row);
      final currency = row['currency_code']?.toString() ?? '';
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');

      if (_typeFilter != 'all' && type != _typeFilter) return false;
      if (!_accountMatches(accountId, transferAccountId)) return false;
      if (!_categoryMatches(category)) return false;
      if (_currencyFilter != 'all' && currency != _currencyFilter) return false;

      if (periodStart != null && (date == null || date.isBefore(periodStart))) {
        return false;
      }
      if (periodEnd != null &&
          (date == null ||
              DateTime(date.year, date.month, date.day).isAfter(DateTime(
                  periodEnd.year, periodEnd.month, periodEnd.day)))) {
        return false;
      }
      final amountMinor = (row['amount_minor'] as num?)?.toInt() ?? 0;
      final amountOk = switch (_amountFilter) {
        'under500' => amountMinor < 50000,
        'mid' => amountMinor >= 50000 && amountMinor <= 500000,
        'over5000' => amountMinor > 500000,
        _ => true,
      };
      if (!amountOk) return false;
      if (_periodFilter == 'custom' && _dateRange != null) {
        if (date == null) return false;
        final day = DateTime(date.year, date.month, date.day);
        final start = DateTime(
          _dateRange!.start.year,
          _dateRange!.start.month,
          _dateRange!.start.day,
        );
        final end = DateTime(
          _dateRange!.end.year,
          _dateRange!.end.month,
          _dateRange!.end.day,
        );
        if (day.isBefore(start) || day.isAfter(end)) return false;
      }

      if (hideReversalEntries && _isReversal(row)) return false;
      if (_statusFilter == 'reversal' && !_isReversal(row)) return false;
      if (_statusFilter == 'reversed' && !_isReversedOriginal(row)) {
        return false;
      }
      if (_statusFilter == 'active' &&
          (_isReversal(row) || _isReversedOriginal(row))) {
        return false;
      }

      if (query.isNotEmpty) {
        final accountName = _accountName(accountId).toLowerCase();
        final targetName = transferAccountId == null
            ? ''
            : _accountName(transferAccountId).toLowerCase();
        final transactionIds =
            '${row['id'] ?? ''} ${row['reversal_of_id'] ?? ''}';
        final searchable =
            '$category $description $accountName $targetName $transactionIds '
                    '${(amountMinor / 100).toStringAsFixed(0)} '
                    '${(amountMinor / 100).toStringAsFixed(2)}'
                .toLowerCase();
        if (!searchable.contains(query)) return false;
      }

      return true;
    }).toList();
  }

  String _accountName(String? id) {
    if (id == null) return 'Account';
    if (id.startsWith('type:')) return '${id.substring(5)} · all';
    return _accountsById[id]?['name']?.toString() ?? 'Account';
  }

  String _money(int minor, String currency) {
    final amount = minor / 100;
    try {
      return moneyFormat(currency, decimalDigits: 2)
          .format(amount);
    } catch (_) {
      return '$currency ${amount.toStringAsFixed(2)}';
    }
  }

  bool _isReversal(Map<String, dynamic> row) => row['reversal_of_id'] != null;

  bool _isReversedOriginal(Map<String, dynamic> row) =>
      _reversedTransactionIds.contains(row['id']?.toString());

  String _statusLabel(Map<String, dynamic> row) => _isReversal(row)
      ? 'Reversal'
      : _isReversedOriginal(row)
          ? 'Reversed'
          : 'Active';

  /// Produces a readable table description without exposing generated UUIDs.
  String _tableDescription(Map<String, dynamic> row) {
    if (_isReversal(row)) {
      final reason = row['reversal_reason']?.toString().trim() ?? '';
      return reason.isEmpty ? 'Reversal transaction' : 'Reversal · $reason';
    }

    final description = row['description']?.toString().trim() ?? '';
    if (description.isNotEmpty) return description;

    final category = row['category_name']?.toString().trim() ?? '';
    if (category.isNotEmpty) return category;

    final type = row['transaction_type']?.toString().trim() ?? '';
    if (type.isEmpty) return 'No description';
    return '${type[0].toUpperCase()}${type.substring(1)} transaction';
  }

  int _totalFor(String type, String currency) {
    return _filteredTransactions
        .where((row) =>
            row['transaction_type'] == type &&
            row['currency_code'] == currency &&
            !_isReversal(row) &&
            !_isReversedOriginal(row))
        .fold<int>(
          0,
          (sum, row) => sum + (row['amount_minor'] as num).toInt(),
        );
  }

  /// Money in, money out and the difference, one row per currency.
  List<StatTile> _summaryTiles() {
    final currencies =
        _currencyFilter == 'all' ? _currencies : <String>[_currencyFilter];
    final visibleCurrencies = currencies.isEmpty ? <String>['INR'] : currencies;
    final several = visibleCurrencies.length > 1;
    return [
      for (final currency in visibleCurrencies) ...() {
        final income = _totalFor('income', currency);
        final expenses = _totalFor('expense', currency);
        final net = income - expenses;
        final suffix = several ? ' · $currency' : '';
        return [
          StatTile(
              label: 'Money in$suffix',
              value: _money(income, currency),
              icon: Icons.trending_up,
              color: AppColors.positive),
          StatTile(
              label: 'Money out$suffix',
              value: _money(expenses, currency),
              icon: Icons.trending_down,
              color: AppColors.pinkText),
          StatTile(
              label: 'Net$suffix',
              value: _money(net, currency),
              icon: Icons.show_chart,
              color: net >= 0 ? AppColors.violet : AppColors.pinkText),
        ];
      }(),
    ];
  }


  void _clearFilters() {
    _searchController.clear();
    setState(() {
      _search = '';
      _typeFilter = 'all';
      _accountFilter = 'all';
      _categoryFilter = 'all';
      _currencyFilter = 'all';
      _periodFilter = 'thismonth';
      _statusFilter = 'all';
      _amountFilter = 'any';
      _dateRange = null;
    });
    unawaited(_loadAllMatching());
  }

  bool get _filtersChanged =>
      _typeFilter != 'all' ||
      _accountFilter != 'all' ||
      _categoryFilter != 'all' ||
      _currencyFilter != 'all' ||
      _periodFilter != 'thismonth' ||
      _statusFilter != 'all' ||
      _amountFilter != 'any';

  String _csvCell(Object? value) {
    final text = value?.toString() ?? '';
    return '"${text.replaceAll('"', '""')}"';
  }

  Future<void> _exportCsv() async {
    setState(() => _exporting = true);
    try {
      await _loadAllMatching();
      if (!mounted) return;
      final rows = _exportedTransactions;
      if (rows.isEmpty) {
        _showMessage('Nothing matches these filters.');
        return;
      }
      final csvRows = <List<String>>[
        [
          'Date',
          'Type',
          'Status',
          'Category',
          'Description',
          'From account',
          'To account',
          'Amount',
          'Currency',
        ],
      ];

      for (final row in rows) {
        final amount = (row['amount_minor'] as num).toInt() / 100;
        final status = _statusLabel(row);
        csvRows.add([
          row['transaction_date']?.toString() ?? '',
          row['transaction_type']?.toString() ?? '',
          status,
          row['category_name']?.toString() ?? '',
          row['description']?.toString() ?? '',
          _accountName(row['account_id']?.toString()),
          row['transfer_account_id'] == null
              ? ''
              : _accountName(row['transfer_account_id'].toString()),
          amount.toStringAsFixed(2),
          row['currency_code']?.toString() ?? '',
        ]);
      }

      final csv =
          csvRows.map((row) => row.map(_csvCell).join(',')).join('\r\n');
      final fileName =
          'Family Finance entries ${DateFormat('d MMM yyyy').format(DateTime.now())}';

      // Saved where the person chooses; it used to go into the app's private
      // folder on Android, where nobody could find it.
      final saved = await saveExport(
        name: fileName,
        bytes: Uint8List.fromList(utf8.encode('\uFEFF$csv')),
        extension: 'csv',
        mime: 'text/csv',
      );

      if (mounted && saved) {
        _showMessage('Saved ${rows.length} entries.');
      }
    } catch (error) {
      if (mounted) _showMessage('Could not export CSV: $error');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _reverseTransaction(
    Map<String, dynamic> row,
  ) async {
    if (!const ['owner', 'admin', 'member'].contains(widget.role)) {
      _showMessage('You do not have permission to reverse transactions.');
      return;
    }

    final controller = TextEditingController();

    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Reverse transaction'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'This will create an opposite transaction. '
                  'The original record will remain unchanged.',
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: controller,
                  minLines: 2,
                  maxLines: 4,
                  maxLength: 500,
                  decoration: const InputDecoration(
                    labelText: 'Reason for reversal',
                    hintText: 'e.g. Incorrect amount entered',
                    alignLabelWithHint: true,
                  ),
                  onChanged: (_) => setDialogState(() {}),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: controller.text.trim().length < 5
                  ? null
                  : () => Navigator.pop(
                        dialogContext,
                        controller.text.trim(),
                      ),
              icon: const Icon(Icons.undo, size: 18),
              label: const Text('Confirm reversal'),
            ),
          ],
        ),
      ),
    );

    controller.dispose();

    if (reason == null) return;

    try {
      await _client.rpc(
        'reverse_transaction',
        params: {
          'p_transaction_id': row['id'],
          'p_reason': reason,
        },
      );

      if (!mounted) return;

      _showMessage('Transaction reversed successfully.');

      await _loadTransactions(reset: true);
    } on PostgrestException catch (error) {
      _showMessage('Reversal failed: ${error.message}');
    } catch (error) {
      _showMessage('Could not reverse transaction: $error');
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _showDetails(Map<String, dynamic> row) async {
    final type = row['transaction_type']?.toString() ?? '';
    final currency = row['currency_code']?.toString() ?? '';
    final amount = (row['amount_minor'] as num).toInt();
    final date = DateTime.tryParse(
      row['transaction_date']?.toString() ?? '',
    );
    final accountName = _accountName(
      row['account_id']?.toString(),
    );

    final transferTarget = row['transfer_account_id'] == null
        ? null
        : _accountName(row['transfer_account_id'].toString());

    final isReversal = row['reversal_of_id'] != null;

    Map<String, dynamic>? linkedReversal;

    if (!isReversal) {
      final reversals = await _client
          .from('transactions')
          .select('id, transaction_date')
          .eq('reversal_of_id', row['id'])
          .limit(1);

      if (reversals.isNotEmpty) {
        linkedReversal = Map<String, dynamic>.from(reversals.first);
      }
    }

    if (!mounted) return;

    final isReversed = linkedReversal != null;

    final canReverse =
        const ['owner', 'admin', 'member'].contains(widget.role) &&
            !isReversal &&
            !isReversed;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          row['category_name']?.toString() ?? 'Transaction details',
        ),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _detailLine('Type', type.toUpperCase()),
                _detailLine('Amount', _money(amount, currency)),
                _detailLine(
                  'Date',
                  date == null
                      ? 'Unknown'
                      : DateFormat('d MMM yyyy').format(date),
                ),
                _detailLine('From account', accountName),
                if (transferTarget != null)
                  _detailLine('To account', transferTarget),
                _detailLine(
                  'Category',
                  row['category_name']?.toString() ?? '',
                ),
                _detailLine(
                  'Description',
                  row['description']?.toString() ?? '—',
                ),
                const Divider(height: 24),
                _detailLine(
                  'Status',
                  isReversal
                      ? 'Reversal'
                      : isReversed
                          ? 'Reversed'
                          : 'Active',
                ),
                if (isReversal) ...[
                  _detailLine(
                    'Original transaction',
                    row['reversal_of_id'].toString(),
                  ),
                  _detailLine(
                    'Reversal reason',
                    row['reversal_reason']?.toString() ?? '',
                  ),
                ],
                if (isReversed)
                  _detailLine(
                    'Reversal ID',
                    linkedReversal?['id']?.toString() ?? 'Unknown',
                  ),
                _detailLine(
                  'Transaction ID',
                  row['id']?.toString() ?? '',
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
          if (canReverse)
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.pinkText,
              ),
              onPressed: () async {
                Navigator.pop(dialogContext);
                await _reverseTransaction(row);
              },
              icon: const Icon(Icons.undo, size: 18),
              label: const Text('Reverse transaction'),
            ),
        ],
      ),
    );
  }

  Widget _detailLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 125,
            child: Text(label, style: TextStyle(color: AppColors.inkSoft)),
          ),
          Expanded(child: SelectableText(value)),
        ],
      ),
    );
  }

  /// One row per transaction, grouped under the day it happened, with that
  /// day's total on the right. Tapping one opens its details.
  /// One heading and one card for each day, so that only the days in view are
  /// drawn and a long month opens as fast as a short one.
  List<Widget> _transactionList(List<Map<String, dynamic>> rows) {
    final sorted = List<Map<String, dynamic>>.from(rows)
      ..sort((a, b) {
        final dateA =
            DateTime.tryParse(a['transaction_date']?.toString() ?? '') ??
                DateTime(1970);
        final dateB =
            DateTime.tryParse(b['transaction_date']?.toString() ?? '') ??
                DateTime(1970);
        return dateB.compareTo(dateA);
      });

    final days = <String, List<Map<String, dynamic>>>{};
    for (final row in sorted) {
      final key = row['transaction_date']?.toString().split('T').first ?? '';
      days.putIfAbsent(key, () => []).add(row);
    }

    final children = <Widget>[];
    days.forEach((key, dayRows) {
      final date = DateTime.tryParse(key);
      // Money out minus money in for that day, ignoring transfers and
      // anything that has been reversed.
      var net = 0;
      for (final row in dayRows) {
        if (_isReversal(row) || _isReversedOriginal(row)) continue;
        final type = row['transaction_type']?.toString();
        final amount = ((row['amount_minor'] as num?) ?? 0).toInt();
        if (type == 'expense') net -= amount;
        if (type == 'income') net += amount;
      }
      final currency = dayRows.first['currency_code']?.toString() ?? 'INR';

      children.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                date == null
                    ? key
                    : DateFormat('EEEE, d MMMM').format(date),
                style: const TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 15),
              ),
            ),
            Text(
              net == 0
                  ? ''
                  : '${net < 0 ? '−' : '+'}${_money(net.abs(), currency)}',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 14,
                color: net < 0 ? AppColors.pinkText : AppColors.positive,
              ),
            ),
          ],
        ),
      ));

      children.add(SoftCard(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            for (var i = 0; i < dayRows.length; i++)
              _transactionRow(dayRows[i], last: i == dayRows.length - 1),
          ],
        ),
      ));
    });

    return children;
  }

  /// Where the money of a reversed entry went: back to the account it was
  /// paid from, out of the account it came into, or back across a transfer.
  String _reversedLine(Map<String, dynamic> row, int amount, String currency) {
    final money = _money(amount, currency);
    final account = _accountName(row['account_id']?.toString());
    switch (row['transaction_type']?.toString()) {
      case 'income':
        return 'Reversed · $money taken back from $account';
      case 'transfer':
        return 'Reversed · $money moved back to $account';
      default:
        return 'Reversed · $money back to $account';
    }
  }

  Widget _transactionRow(Map<String, dynamic> row, {required bool last}) {
    final type = row['transaction_type']?.toString() ?? 'expense';
    final isIncome = type == 'income';
    final isTransfer = type == 'transfer';
    final reversed = _isReversedOriginal(row);
    final isReversal = _isReversal(row);
    final colour = isTransfer
        ? AppColors.violet
        : (isIncome ? AppColors.positive : AppColors.pinkText);
    final rawCategory = row['category_name']?.toString().trim();
    final fromId = row['account_id']?.toString();
    final toId = row['transfer_account_id']?.toString();
    // A transfer says what it was (Card payment, Loan payment, Money lent)
    // and where the money went: "HDFC Savings → ICICI Card".
    final category = isTransfer
        ? transferLabel(
            _accountsById[fromId]?['account_type']?.toString(),
            _accountsById[toId]?['account_type']?.toString())
        : rawCategory == null || rawCategory.isEmpty
            ? 'Uncategorised'
            : rawCategory;
    final note = row['description']?.toString().trim() ?? '';
    final amount = ((row['amount_minor'] as num?) ?? 0).toInt();
    final currency = row['currency_code']?.toString() ?? 'INR';
    final detail = isTransfer
        ? [
            '${_accountName(fromId)} → ${_accountName(toId)}',
            if (note.isNotEmpty) note,
          ].join(' · ')
        : [
            if (note.isNotEmpty) note,
            _accountName(fromId),
          ].join(' · ');

    return InkWell(
      onTap: () => _openDetails(row),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          border: last
              ? null
              : const Border(bottom: BorderSide(color: AppColors.outline)),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: colour.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(
                  isTransfer ? Icons.swap_horiz_rounded : categoryIconForName(category),
                  size: 21,
                  color: colour),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    category,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                      color: reversed ? AppColors.inkSoft : AppColors.ink,
                      decoration:
                          reversed ? TextDecoration.lineThrough : null,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    reversed ? _reversedLine(row, amount, currency) : detail,
                    maxLines: isTransfer ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12.5),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  isTransfer
                      ? _money(amount, currency)
                      : '${isIncome ? '+' : '−'}${_money(amount, currency)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    color: reversed ? AppColors.inkSoft : colour,
                    decoration: reversed ? TextDecoration.lineThrough : null,
                  ),
                ),
                if (reversed || isReversal) ...[
                  const SizedBox(height: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      isReversal ? 'Reversal' : 'Reversed',
                      style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.inkSoft),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openDetails(Map<String, dynamic> row) async {
    final transferId = row['transfer_account_id']?.toString();
    final outcome = await Navigator.of(context).push<TransactionDetailsOutcome>(
      MaterialPageRoute<TransactionDetailsOutcome>(
        builder: (_) => TransactionDetailsScreen(
          transaction: row,
          accountName: _accountName(row['account_id']?.toString()),
          transferAccountName:
              transferId == null ? null : _accountName(transferId),
          accountType: _accountsById[row['account_id']?.toString()]
                  ?['account_type']
              ?.toString(),
          transferAccountType: transferId == null
              ? null
              : _accountsById[transferId]?['account_type']?.toString(),
          householdId: widget.householdId,
          canWrite:
              const ['owner', 'admin', 'member'].contains(widget.role),
          isReversed: _isReversedOriginal(row),
          isReversal: _isReversal(row),
          onReverse: (transaction) async {
            await _reverseTransaction(transaction);
            return true;
          },
        ),
      ),
    );
    if (outcome != null && mounted) await _loadTransactions(reset: true);
  }

  Widget _transactionTable(List<Map<String, dynamic>> rows) {
    final sortedRows = List<Map<String, dynamic>>.from(rows);
    sortedRows.sort((a, b) {
      int result;
      switch (_sortColumnIndex) {
        case 1:
          result = _tableDescription(a)
              .toLowerCase()
              .compareTo(_tableDescription(b).toLowerCase());
          break;
        case 2:
          result = (a['category_name']?.toString() ?? '')
              .toLowerCase()
              .compareTo((b['category_name']?.toString() ?? '').toLowerCase());
          break;
        case 3:
          result = _accountName(a['account_id']?.toString())
              .toLowerCase()
              .compareTo(
                  _accountName(b['account_id']?.toString()).toLowerCase());
          break;
        case 4:
          result = ((a['amount_minor'] as num?) ?? 0)
              .compareTo((b['amount_minor'] as num?) ?? 0);
          break;
        case 5:
          result = _statusLabel(a).compareTo(_statusLabel(b));
          break;
        case 0:
        default:
          final dateA =
              DateTime.tryParse(a['transaction_date']?.toString() ?? '') ??
                  DateTime(1970);
          final dateB =
              DateTime.tryParse(b['transaction_date']?.toString() ?? '') ??
                  DateTime(1970);
          result = dateA.compareTo(dateB);
      }
      return _sortAscending ? result : -result;
    });

    void setSort(int columnIndex, bool ascending) {
      setState(() {
        _sortColumnIndex = columnIndex;
        _sortAscending = ascending;
      });
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        return Card(
          clipBehavior: Clip.antiAlias,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: constraints.maxWidth),
              child: DataTable(
                sortColumnIndex: _sortColumnIndex,
                sortAscending: _sortAscending,
                headingRowHeight: 50,
                dataRowMinHeight: 64,
                dataRowMaxHeight: 78,
                columnSpacing: 12,
                horizontalMargin: 20,
                columns: [
                  DataColumn(label: const Text('DATE'), onSort: setSort),
                  DataColumn(label: const Text('DESCRIPTION'), onSort: setSort),
                  DataColumn(label: const Text('CATEGORY'), onSort: setSort),
                  DataColumn(label: const Text('ACCOUNT'), onSort: setSort),
                  DataColumn(
                    label: const Text('AMOUNT'),
                    numeric: true,
                    onSort: setSort,
                  ),
                  DataColumn(label: const Text('STATUS'), onSort: setSort),
                  const DataColumn(label: Text('ACTIONS')),
                ],
                rows: sortedRows.map((row) {
                  final type = row['transaction_type']?.toString() ?? '';
                  final currency = row['currency_code']?.toString() ?? '';
                  final amount = (row['amount_minor'] as num).toInt();
                  final date = DateTime.tryParse(
                    row['transaction_date']?.toString() ?? '',
                  );
                  final isIncome = type == 'income';
                  final isExpense = type == 'expense';
                  final amountColor = isIncome
                      ? AppColors.positive
                      : isExpense
                          ? AppColors.pinkText
                          : const Color(0xFF68758A);
                  final sign = isIncome
                      ? '+'
                      : isExpense
                          ? '−'
                          : '';
                  final description = _tableDescription(row);
                  final category =
                      row['category_name']?.toString().trim() ?? '';
                  final fromName = _accountName(
                    row['account_id']?.toString(),
                  );
                  final toName = row['transfer_account_id'] == null
                      ? null
                      : _accountName(row['transfer_account_id'].toString());
                  final accountLabel = type == 'transfer' && toName != null
                      ? '$fromName → $toName'
                      : fromName;
                  final status = _statusLabel(row);
                  final statusColor = status == 'Reversal'
                      ? AppColors.violet
                      : status == 'Reversed'
                          ? const Color(0xFF68758A)
                          : AppColors.positive;

                  return DataRow(
                    cells: [
                      DataCell(
                        SizedBox(
                          width: 118,
                          child: Text(
                            date == null
                                ? '—'
                                : DateFormat('dd MMM yyyy').format(date),
                            style: const TextStyle(fontSize: 13),
                            maxLines: 1,
                          ),
                        ),
                      ),
                      DataCell(
                        SizedBox(
                          width: 300,
                          child: Text(
                            description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ),
                      DataCell(
                        SizedBox(
                          width: 160,
                          child: Text(
                            category.isEmpty ? 'Uncategorised' : category,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ),
                      DataCell(
                        SizedBox(
                          width: 220,
                          child: Text(
                            accountLabel,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ),
                      DataCell(
                        SizedBox(
                          width: 150,
                          child: Text(
                            '$sign${_money(amount, currency)}',
                            textAlign: TextAlign.end,
                            style: TextStyle(
                              color: amountColor,
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                      DataCell(
                        SizedBox(
                          width: 120,
                          child: _transactionStatusBadge(
                            status.toUpperCase(),
                            statusColor,
                          ),
                        ),
                      ),
                      DataCell(
                        IconButton(
                          tooltip: 'View transaction details',
                          onPressed: () => _showDetails(row),
                          icon: const Icon(Icons.visibility_outlined, size: 19),
                        ),
                      ),
                    ],
                  );
                }).toList(),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _transactionStatusBadge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  String get _accountLabel => _accountFilter == 'all'
      ? 'All accounts'
      : _accountName(_accountFilter);

  String get _typeLabel => switch (_typeFilter) {
        'income' => 'Income',
        'expense' => 'Spent',
        'transfer' => 'Transfers',
        _ => 'All types',
      };

  /// The filters as chips: each shows what it is set to; any opens the
  /// filter sheet.
  Widget _filterChips() {
    Widget chip(String label, bool active) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: ActionChip(
            label: Text(label),
            avatar: Icon(Icons.expand_more,
                size: 16, color: active ? Colors.white : AppColors.ink),
            labelStyle: TextStyle(
                color: active ? Colors.white : AppColors.ink,
                fontWeight: FontWeight.w600,
                fontSize: 12.5),
            backgroundColor: active ? AppColors.violet : Colors.white,
            side: active
                ? BorderSide.none
                : const BorderSide(color: Color(0xFFD9D6F3)),
            shape: const StadiumBorder(),
            onPressed: _openFilters,
          ),
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          chip(_periodLabel, _periodFilter != 'all'),
          chip(_accountLabel, _accountFilter != 'all'),
          chip(_typeLabel, _typeFilter != 'all'),
          chip(
              _categoryFilter == 'all'
                  ? 'Category'
                  : _categoryLabel(_categoryFilter),
              _categoryFilter != 'all'),
          if (_amountFilter != 'any' || _statusFilter != 'all')
            chip('More filters', true),
          if (_filtersChanged || _search.isNotEmpty)
            TextButton(onPressed: _clearFilters, child: const Text('Clear')),
        ],
      ),
    );
  }

  /// One card for the whole filter: what went out, with in and net beside.
  Widget _summaryCard(List<Map<String, dynamic>> filtered) {
    final currencies =
        _currencyFilter == 'all' ? _currencies : <String>[_currencyFilter];
    if (currencies.length > 1) return StatTiles(_summaryTiles());
    final currency = currencies.isEmpty ? 'INR' : currencies.first;
    final income = _totalFor('income', currency);
    final expenses = _totalFor('expense', currency);
    final net = income - expenses;
    final complete = _periodComplete;
    final count = filtered.length;
    final what = switch (_typeFilter) {
      'income' => 'Came in',
      'transfer' => 'Transfers',
      _ => 'Spent',
    };
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$what · ${_periodFilter == 'all' ? 'all time' : _periodLabel}'
                  ' · $count ${count == 1 ? 'entry' : 'entries'}',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                ),
                const SizedBox(height: 2),
                Text(
                  _money(_typeFilter == 'income' ? income : expenses, currency),
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: _typeFilter == 'income'
                        ? AppColors.positive
                        : AppColors.pinkText,
                  ),
                ),
                if (!complete)
                  Text(
                    _loadingMore
                        ? 'Adding up older entries…'
                        : 'Counts the entries loaded so far',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 11.5),
                  ),
              ],
            ),
          ),
          if (_typeFilter == 'all')
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('In ${_money(income, currency)}',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
                const SizedBox(height: 2),
                Text.rich(TextSpan(
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                  children: [
                    const TextSpan(text: 'Net '),
                    TextSpan(
                      text:
                          '${net < 0 ? '−' : '+'}${_money(net.abs(), currency)}',
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: net < 0
                              ? AppColors.pinkText
                              : AppColors.positive),
                    ),
                  ],
                )),
              ],
            ),
        ],
      ),
    );
  }

  /// Accounts by kind, for the grouped picker.
  List<_PickGroup> _accountPickGroups() {
    final groups = <_PickGroup>[];
    for (final (title, _, icon) in [
      ..._accountGroups,
      ('Other', <String>{}, Icons.savings_outlined),
    ]) {
      final items = [
        for (final a in widget.accounts)
          if (_accountGroupOf(a['id']?.toString()) == title)
            (a['id'].toString(), a['name']?.toString() ?? 'Account'),
      ]..sort((x, y) => x.$2.toLowerCase().compareTo(y.$2.toLowerCase()));
      if (items.isEmpty) continue;
      groups.add(_PickGroup(title, icon, items,
          allValue: items.length > 1 ? 'type:$title' : null));
    }
    return groups;
  }

  /// Categories under their main category.
  List<_PickGroup> _categoryPickGroups() {
    final byGroup = <String, List<(String, String)>>{};
    for (final name in _categories) {
      final group = _groupOfCategory[name] ?? name;
      (byGroup[group] ??= []).add((name, name));
    }
    final titles = byGroup.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return [
      for (final title in titles)
        _PickGroup(
          title,
          categoryIconForName(title),
          byGroup[title]!
            ..sort((x, y) => x.$2.toLowerCase().compareTo(y.$2.toLowerCase())),
          allValue: byGroup[title]!.length > 1 ? 'group:$title' : null,
        ),
    ];
  }

  /// Main groups first, then what is in one; a search looks through all.
  Future<String?> _pickGrouped(
      String title, List<_PickGroup> groups, String selected) {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      barrierColor: Colors.black38,
      builder: (_) => _GroupedPicker(
        title: title,
        groups: groups,
        selected: selected,
        itemIcon: title == 'Account' ? null : categoryIconForName,
      ),
    );
  }

  /// Every filter in one sheet. Changes apply when it closes with "Show".
  Future<void> _openFilters() async {
    var period = _periodFilter;
    var range = _dateRange;
    var type = _typeFilter;
    var account = _accountFilter;
    var category = _categoryFilter;
    var amount = _amountFilter;
    var status = _statusFilter;
    var currency = _currencyFilter;

    final apply = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(builder: (context, setSheet) {
        Widget group(String label, List<(String, String)> options,
            String selected, void Function(String) onPick) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.inkSoft)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final (value, text) in options)
                      ChoiceChip(
                        label: Text(text),
                        selected: selected == value,
                        showCheckmark: false,
                        selectedColor: AppColors.violet,
                        labelStyle: TextStyle(
                          color: selected == value
                              ? Colors.white
                              : AppColors.ink,
                          fontWeight: FontWeight.w600,
                          fontSize: 12.5,
                        ),
                        onSelected: (_) {
                          onPick(value);
                          setSheet(() {});
                        },
                      ),
                  ],
                ),
              ],
            ),
          );
        }

        final categories = _categories;
        final shownCategories = categories.take(8).toList();
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                20, 0, 20, 12 + MediaQuery.viewInsetsOf(context).bottom),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text('Filter',
                            style: TextStyle(
                                fontSize: 20, fontWeight: FontWeight.w700)),
                      ),
                      TextButton(
                        onPressed: () => setSheet(() {
                          period = 'thismonth';
                          range = null;
                          type = 'all';
                          account = 'all';
                          category = 'all';
                          amount = 'any';
                          status = 'all';
                          currency = 'all';
                        }),
                        child: const Text('Clear all'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          group(
                            'When',
                            [
                              ('thismonth', 'This month'),
                              ('lastmonth', 'Last month'),
                              ('last30', 'Last 30 days'),
                              ('last3months', '3 months'),
                              ('thisyear', 'This year'),
                              ('all', 'All time'),
                              (
                                'custom',
                                period == 'custom' && range != null
                                    ? '${DateFormat('d MMM').format(range!.start)} – ${DateFormat('d MMM').format(range!.end)}'
                                    : 'Custom…'
                              ),
                            ],
                            period,
                            (value) async {
                              if (value != 'custom') {
                                period = value;
                                return;
                              }
                              final now = DateTime.now();
                              final picked = await showDateRangePicker(
                                context: context,
                                firstDate: DateTime(now.year - 10),
                                lastDate: DateTime(now.year + 1),
                                initialDateRange: range,
                                helpText: 'Show entries between',
                              );
                              if (picked != null) {
                                setSheet(() {
                                  period = 'custom';
                                  range = picked;
                                });
                              }
                            },
                          ),
                          group(
                            'Type',
                            const [
                              ('all', 'All'),
                              ('expense', 'Spent'),
                              ('income', 'Income'),
                              ('transfer', 'Transfers'),
                            ],
                            type,
                            (value) => type = value,
                          ),
                          group(
                            'Account',
                            [
                              ('all', 'All'),
                              for (final a in widget.accounts.take(6))
                                (
                                  a['id'].toString(),
                                  a['name']?.toString() ?? 'Account'
                                ),
                              if (account != 'all' &&
                                  !widget.accounts
                                      .take(6)
                                      .any((a) => a['id'].toString() == account))
                                (account, _accountName(account)),
                              if (widget.accounts.length > 3)
                                ('__more_accounts__', 'More… (${widget.accounts.length})'),
                            ],
                            account,
                            (value) async {
                              if (value != '__more_accounts__') {
                                account = value;
                                return;
                              }
                              final picked = await _pickGrouped(
                                  'Account', _accountPickGroups(), account);
                              if (picked != null) {
                                setSheet(() => account = picked);
                              }
                            },
                          ),
                          group(
                            'Category',
                            [
                              ('all', 'All'),
                              for (final c in shownCategories) (c, c),
                              if (category != 'all' &&
                                  !shownCategories.contains(category))
                                (category, _categoryLabel(category)),
                              if (categories.length > shownCategories.length ||
                                  _groupOfCategory.isNotEmpty)
                                ('__more_categories__',
                                    'More… (${categories.length})'),
                            ],
                            category,
                            (value) async {
                              if (value != '__more_categories__') {
                                category = value;
                                return;
                              }
                              final picked = await _pickGrouped(
                                  'Category', _categoryPickGroups(), category);
                              if (picked != null) {
                                setSheet(() => category = picked);
                              }
                            },
                          ),
                          group(
                            'Amount',
                            const [
                              ('any', 'Any'),
                              ('under500', 'Under ₹500'),
                              ('mid', '₹500 – ₹5,000'),
                              ('over5000', 'Over ₹5,000'),
                            ],
                            amount,
                            (value) => amount = value,
                          ),
                          group(
                            'Reversed entries',
                            const [
                              ('all', 'Show crossed out'),
                              ('active', 'Hide'),
                              ('reversed', 'Only reversed'),
                              ('withReversals', 'With reversal entries'),
                              ('reversal', 'Only reversal entries'),
                            ],
                            status,
                            (value) => status = value,
                          ),
                          if (_currencies.length > 1)
                            group(
                              'Currency',
                              [
                                ('all', 'All'),
                                for (final c in _currencies) (c, c),
                              ],
                              currency,
                              (value) => currency = value,
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(context, 'download'),
                          child: const Text('Download these'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton(
                          onPressed: () => Navigator.pop(context, 'show'),
                          child: const Text('Show entries'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      }),
    );
    if (apply == null || !mounted) return;
    setState(() {
      _periodFilter = period;
      _dateRange = period == 'custom' ? range : null;
      _typeFilter = type;
      _accountFilter = account;
      _categoryFilter = category;
      _amountFilter = amount;
      _statusFilter = status;
      _currencyFilter = currency;
    });
    if (apply == 'download') {
      await _exportCsv();
    } else {
      await _loadAllMatching();
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredTransactions;
    final isViewer = widget.role == 'viewer';

    final isPhone = MediaQuery.sizeOf(context).width < 700;
    return GradientBackdrop(
        child: Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: isViewer
          ? null
          : FloatingActionButton(
              onPressed: () async {
                await widget.onAddTransaction();
                if (mounted) await _loadTransactions(reset: true);
              },
              tooltip: 'Add transaction',
              child: const Icon(Icons.add, size: 28),
            ),
      bottomNavigationBar: isPhone
          ? PhoneNavBar(
              selectedSection: FinanceSection.transactions,
              onSelected: (section) {
                if (section != FinanceSection.transactions) {
                  Navigator.of(context).pop(section);
                }
              },
            )
          : null,
      appBar: AppBar(
        title: Text(widget.householdName,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          IconButton(
            tooltip: 'Refresh transactions',
            onPressed: _loading ? null : () => _loadTransactions(reset: true),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Download what the filters show (CSV)',
            onPressed: _exporting || filtered.isEmpty ? null : _exportCsv,
            icon: _exporting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.file_download_outlined),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final compactSidebar = constraints.maxWidth < 1050;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!isPhone)
              FinanceSidebar(
                selectedSection: FinanceSection.transactions,
                compact: compactSidebar,
                onSelected: (section) {
                  if (section != FinanceSection.transactions) {
                    Navigator.of(context).pop(section);
                  }
                },
              ),
              if (!isPhone)
              const VerticalDivider(
                width: 1,
                thickness: 1,
                color: AppColors.outline,
              ),
              Expanded(
                child: _loading && _transactions.isEmpty
                    ? const SkeletonPage(SkeletonLayout.list)
                    : _error != null && _transactions.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.cloud_off_outlined,
                                      size: 42),
                                  const SizedBox(height: 12),
                                  const Text('Could not load transactions'),
                                  const SizedBox(height: 8),
                                  SelectableText(_error!,
                                      textAlign: TextAlign.center),
                                  const SizedBox(height: 16),
                                  FilledButton(
                                    onPressed: () =>
                                        _loadTransactions(reset: true),
                                    child: const Text('Try again'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: () => _loadTransactions(reset: true),
                            child: Center(
                              child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 1450),
                                child: LoadOnScroll(
                                  onNearEnd: _nearEnd,
                                  enabled: _hasMore && _error == null,
                                  child: ListView(
                                  padding:
                                      const EdgeInsets.fromLTRB(24, 24, 24, 36),
                                  children: [
                                    const ScreenTitle(
                                      title: 'Spend',
                                      subtitle:
                                          'Everything in and out, newest first.',
                                    ),
                                    const SizedBox(height: 14),
                                    TextField(
                                      controller: _searchController,
                                      onChanged: (value) =>
                                          setState(() => _search = value),
                                      decoration: InputDecoration(
                                        hintText: 'Search shop, note, amount',
                                        prefixIcon: const Icon(Icons.search),
                                        suffixIcon: _search.isEmpty
                                            ? null
                                            : IconButton(
                                                tooltip: 'Clear search',
                                                onPressed: () {
                                                  _searchController.clear();
                                                  setState(() => _search = '');
                                                },
                                                icon: const Icon(Icons.close),
                                              ),
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    _filterChips(),
                                    const SizedBox(height: 14),
                                    _summaryCard(filtered),
                                    const SizedBox(height: 16),
                                    if (filtered.isEmpty)
                                      Card(
                                        child: Padding(
                                          padding: const EdgeInsets.all(32),
                                          child: Column(
                                            children: [
                                              const Icon(
                                                  Icons.receipt_long_outlined,
                                                  size: 38,
                                                  color: Colors.grey),
                                              const SizedBox(height: 10),
                                              const Text(
                                                  'No matching transactions',
                                                  style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.w700)),
                                              const SizedBox(height: 4),
                                              Text(
                                                  'Try changing your search or filters.',
                                                  style: TextStyle(
                                                      color: Colors
                                                          .grey.shade600)),
                                            ],
                                          ),
                                        ),
                                      )
                                    else if (MediaQuery.sizeOf(context).width <
                                        700)
                                      ..._transactionList(filtered)
                                    else
                                      _transactionTable(filtered),
                                    if (_hasMore && _loadingMore)
                                      const Padding(
                                        padding: EdgeInsets.only(top: 14),
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2),
                                            ),
                                            SizedBox(width: 10),
                                            Text('Loading older entries…',
                                                style: TextStyle(
                                                    color: AppColors.inkSoft,
                                                    fontSize: 12.5)),
                                          ],
                                        ),
                                      )
                                    else if (_hasMore && _error == null)
                                      // Room to scroll into while the next
                                      // page is fetched.
                                      const SizedBox(height: 40)
                                    else if (!_hasMore &&
                                        _transactions.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 14),
                                        child: Text(
                                          'That is everything.',
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                              color: AppColors.inkSoft,
                                              fontSize: 12),
                                        ),
                                      ),
                                    if (_error != null) ...[
                                      const SizedBox(height: 8),
                                      Text(
                                        'Could not load the next page: $_error',
                                        style: TextStyle(
                                            color: Theme.of(context)
                                                .colorScheme
                                                .error),
                                      ),
                                      Center(
                                        child: TextButton.icon(
                                          onPressed: () {
                                            setState(() => _error = null);
                                            _loadTransactions();
                                          },
                                          icon: const Icon(Icons.refresh),
                                          label: const Text('Try again'),
                                        ),
                                      ),
                                    ],
                                    if (isViewer)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 14),
                                        child: Text(
                                          'Viewer access: transactions are read-only.',
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                              color: AppColors.inkSoft,
                                              fontSize: 12),
                                        ),
                                      ),
                                  ],
                                ),
                                ),
                              ),
                            ),
                          ),
              ),
            ],
          );
        },
      ),
    ));
  }
}


/// One main group in the grouped picker: an account kind or a main
/// category, with what is in it. [allValue] picks the whole group.
class _PickGroup {
  const _PickGroup(this.title, this.icon, this.items, {this.allValue});

  final String title;
  final IconData icon;
  final List<(String, String)> items;
  final String? allValue;
}

/// Picks an account or a category in two steps: the main groups with how
/// many are in each, then the group's own list with "All …" at the top.
/// Typing searches everything at once.
class _GroupedPicker extends StatefulWidget {
  const _GroupedPicker({
    required this.title,
    required this.groups,
    required this.selected,
    this.itemIcon,
  });

  final String title;
  final List<_PickGroup> groups;
  final String selected;

  /// Each item's own icon (a category's); without it, its group's icon.
  final IconData Function(String label)? itemIcon;

  @override
  State<_GroupedPicker> createState() => _GroupedPickerState();
}

class _GroupedPickerState extends State<_GroupedPicker> {
  _PickGroup? _open;
  String _query = '';

  bool _groupHasSelected(_PickGroup g) =>
      g.allValue == widget.selected ||
      g.items.any((i) => i.$1 == widget.selected);

  IconData _iconOf(_PickGroup g, String label) =>
      widget.itemIcon?.call(label) ?? g.icon;

  Widget _iconBox(IconData icon, {bool on = false}) => Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: on ? AppColors.violet : const Color(0xFFF3EEFF),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, size: 19, color: on ? Colors.white : AppColors.violet),
      );

  Widget _row({
    required Widget leading,
    required String title,
    String? subtitle,
    bool selected = false,
    bool chevron = false,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFF7F3FF) : null,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            leading,
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight:
                              selected ? FontWeight.w800 : FontWeight.w600)),
                  if (subtitle != null)
                    Text(subtitle,
                        style: const TextStyle(
                            color: AppColors.inkSoft, fontSize: 12.5)),
                ],
              ),
            ),
            if (selected)
              const Icon(Icons.check_rounded, color: AppColors.violet)
            else if (chevron)
              const Icon(Icons.chevron_right_rounded,
                  color: AppColors.inkSoft),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final query = _query.trim().toLowerCase();
    final open = _open;
    final rows = <Widget>[];

    if (query.isNotEmpty) {
      // Everything that matches, each with the group it is in.
      for (final g in widget.groups) {
        if (g.allValue != null && g.title.toLowerCase().contains(query)) {
          rows.add(_row(
            leading: _iconBox(g.icon),
            title: 'All ${g.title}',
            subtitle: '${g.items.length} in this group',
            selected: widget.selected == g.allValue,
            onTap: () => Navigator.pop(context, g.allValue),
          ));
        }
        for (final (value, label) in g.items) {
          if (!label.toLowerCase().contains(query)) continue;
          rows.add(_row(
            leading: _iconBox(_iconOf(g, label)),
            title: label,
            subtitle: g.title == label ? null : g.title,
            selected: widget.selected == value,
            onTap: () => Navigator.pop(context, value),
          ));
        }
      }
      if (rows.isEmpty) {
        rows.add(const Padding(
          padding: EdgeInsets.all(20),
          child: Text('Nothing matches.',
              style: TextStyle(color: AppColors.inkSoft)),
        ));
      }
    } else if (open == null) {
      for (final g in widget.groups) {
        final single = g.items.length == 1;
        rows.add(_row(
          leading: _iconBox(
              single ? _iconOf(g, g.items.single.$2) : g.icon,
              on: _groupHasSelected(g)),
          title: single ? g.items.single.$2 : g.title,
          subtitle: single
              ? (g.items.single.$2 == g.title ? null : g.title)
              : '${g.items.length} ${widget.title == 'Account' ? 'accounts' : 'categories'}',
          selected: single && widget.selected == g.items.single.$1,
          chevron: !single,
          onTap: () => single
              ? Navigator.pop(context, g.items.single.$1)
              : setState(() => _open = g),
        ));
      }
    } else {
      if (open.allValue != null) {
        rows.add(_row(
          leading: _iconBox(open.icon, on: true),
          title: 'All ${open.title}',
          subtitle: 'Everything in this group',
          selected: widget.selected == open.allValue,
          onTap: () => Navigator.pop(context, open.allValue),
        ));
      }
      for (final (value, label) in open.items) {
        rows.add(_row(
          leading: _iconBox(_iconOf(open, label),
              on: widget.selected == value),
          title: label,
          selected: widget.selected == value,
          onTap: () => Navigator.pop(context, value),
        ));
      }
    }

    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.88,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 20, 8),
              child: Row(
                children: [
                  if (open != null && query.isEmpty)
                    IconButton(
                      tooltip: 'Back',
                      onPressed: () => setState(() => _open = null),
                      icon: const Icon(Icons.arrow_back_rounded),
                    )
                  else
                    const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      open != null && query.isEmpty ? open.title : widget.title,
                      style: const TextStyle(
                          fontSize: 20, fontWeight: FontWeight.w800),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context, 'all'),
                    child: Text(widget.title == 'Account'
                        ? 'All accounts'
                        : 'All categories'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: widget.title == 'Account'
                      ? 'Search accounts'
                      : 'Search categories',
                  prefixIcon: const Icon(Icons.search_rounded),
                  filled: true,
                  fillColor: const Color(0xFFF7F6FD),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                children: [
                  for (final (i, row) in rows.indexed) ...[
                    if (i > 0)
                      const Divider(
                          height: 1,
                          thickness: 1,
                          indent: 58,
                          color: Color(0xFFF0EFFA)),
                    row,
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
