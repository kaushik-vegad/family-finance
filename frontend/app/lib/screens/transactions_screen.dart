import 'dart:convert';
import 'dart:typed_data';

import 'package:file_saver/file_saver.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../widgets/finance_sidebar.dart';

class TransactionsScreen extends StatefulWidget {
  const TransactionsScreen({
    super.key,
    required this.householdId,
    required this.householdName,
    required this.accounts,
    required this.role,
    required this.onAddTransaction,
  });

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
  bool _exporting = false;
  String? _error;

  String _search = '';
  String _typeFilter = 'all';
  String _accountFilter = 'all';
  String _categoryFilter = 'all';
  String _currencyFilter = 'all';
  DateTimeRange? _dateRange;

  Map<String, dynamic> get _accountsById => {
        for (final account in widget.accounts) account['id'] as String: account,
      };

  @override
  void initState() {
    super.initState();
    _loadTransactions(reset: true);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadTransactions({bool reset = false}) async {
    if (_loadingMore || (_loading && !reset)) return;

    if (reset) {
      setState(() {
        _loading = true;
        _error = null;
        _nextOffset = 0;
        _hasMore = true;
        _transactions.clear();
        _reversedTransactionIds.clear();
      });
    } else {
      setState(() => _loadingMore = true);
    }

    final offset = reset ? 0 : _nextOffset;

    try {
      final rows = await _client
          .from('transactions')
          .select(
            'id, household_id, transaction_type, account_id, '
            'transfer_account_id, amount_minor, currency_code, '
            'category_name, description, transaction_date, created_by, created_at, '
            'reversal_of_id, reversal_reason',
          )
          .eq('household_id', widget.householdId)
          .order('transaction_date', ascending: false)
          .order('created_at', ascending: false)
          .range(offset, offset + _pageSize - 1);

      if (!mounted) return;
      final page = List<Map<String, dynamic>>.from(rows);
      final reversedIds = <String>{};
      if (reset) {
        final reversalRows = await _client
            .from('transactions')
            .select('reversal_of_id')
            .eq('household_id', widget.householdId)
            .not('reversal_of_id', 'is', null);
        reversedIds.addAll(
          reversalRows
              .map((row) => row['reversal_of_id']?.toString())
              .whereType<String>(),
        );
      }
      if (!mounted) return;
      setState(() {
        _reversedTransactionIds.addAll(reversedIds);
        _transactions.addAll(page);
        _nextOffset = offset + page.length;
        _hasMore = page.length == _pageSize;
        _loading = false;
        _loadingMore = false;
        _error = null;
      });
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

  List<Map<String, dynamic>> get _filteredTransactions {
    final query = _search.trim().toLowerCase();

    return _transactions.where((row) {
      final type = row['transaction_type']?.toString() ?? '';
      final accountId = row['account_id']?.toString() ?? '';
      final transferAccountId = row['transfer_account_id']?.toString();
      final category = row['category_name']?.toString() ?? '';
      final description = row['description']?.toString() ?? '';
      final currency = row['currency_code']?.toString() ?? '';
      final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');

      if (_typeFilter != 'all' && type != _typeFilter) return false;
      if (_accountFilter != 'all' &&
          accountId != _accountFilter &&
          transferAccountId != _accountFilter) {
        return false;
      }
      if (_categoryFilter != 'all' && category != _categoryFilter) return false;
      if (_currencyFilter != 'all' && currency != _currencyFilter) return false;
      if (_dateRange != null) {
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

      if (query.isNotEmpty) {
        final accountName = _accountName(accountId).toLowerCase();
        final targetName = transferAccountId == null
            ? ''
            : _accountName(transferAccountId).toLowerCase();
        final searchable =
            '$category $description $accountName $targetName'.toLowerCase();
        if (!searchable.contains(query)) return false;
      }

      return true;
    }).toList();
  }

  String _accountName(String? id) {
    if (id == null) return 'Account';
    return _accountsById[id]?['name']?.toString() ?? 'Account';
  }

  String _money(int minor, String currency) {
    final amount = minor / 100;
    try {
      return NumberFormat.currency(name: currency, decimalDigits: 2)
          .format(amount);
    } catch (_) {
      return '$currency ${amount.toStringAsFixed(2)}';
    }
  }

  bool _isReversal(Map<String, dynamic> row) => row['reversal_of_id'] != null;

  bool _isReversedOriginal(Map<String, dynamic> row) =>
      _reversedTransactionIds.contains(row['id']?.toString());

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

  int _totalReversals(String currency) {
    return _filteredTransactions
        .where((row) => _isReversal(row) && row['currency_code'] == currency)
        .fold<int>(
          0,
          (sum, row) => sum + (row['amount_minor'] as num).toInt(),
        );
  }

  List<Widget> _summaryCards() {
    final currencies =
        _currencyFilter == 'all' ? _currencies : <String>[_currencyFilter];

    if (currencies.isEmpty) {
      return [
        _summaryCard(
            'Income', 'INR', 0, const Color(0xFF159C67), Icons.trending_up),
        _summaryCard(
            'Expenses', 'INR', 0, const Color(0xFFE16A48), Icons.trending_down),
        _summaryCard(
            'Transfers', 'INR', 0, const Color(0xFF68758A), Icons.swap_horiz),
        _summaryCard(
            'Reversals', 'INR', 0, const Color(0xFF7B61A8), Icons.undo),
      ];
    }

    return currencies
        .expand((currency) => [
              _summaryCard('Income', currency, _totalFor('income', currency),
                  const Color(0xFF159C67), Icons.trending_up),
              _summaryCard('Expenses', currency, _totalFor('expense', currency),
                  const Color(0xFFE16A48), Icons.trending_down),
              _summaryCard(
                  'Transfers',
                  currency,
                  _totalFor('transfer', currency),
                  const Color(0xFF68758A),
                  Icons.swap_horiz),
              _summaryCard('Reversals', currency, _totalReversals(currency),
                  const Color(0xFF7B61A8), Icons.undo),
            ])
        .toList();
  }

  Widget _summaryCard(
    String label,
    String currency,
    int amount,
    Color color,
    IconData icon,
  ) {
    return SizedBox(
      width: 220,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: color.withValues(alpha: 0.12),
                foregroundColor: color,
                child: Icon(icon),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('$label · $currency',
                        style: TextStyle(
                            color: Colors.grey.shade700, fontSize: 12)),
                    const SizedBox(height: 4),
                    Text(_money(amount, currency),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _chooseDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 10),
      lastDate: DateTime(now.year + 1),
      initialDateRange: _dateRange,
      helpText: 'Filter transactions by date',
    );
    if (picked != null && mounted) {
      setState(() => _dateRange = picked);
    }
  }

  void _clearFilters() {
    _searchController.clear();
    setState(() {
      _search = '';
      _typeFilter = 'all';
      _accountFilter = 'all';
      _categoryFilter = 'all';
      _currencyFilter = 'all';
      _dateRange = null;
    });
  }

  String _csvCell(Object? value) {
    final text = value?.toString() ?? '';
    return '"${text.replaceAll('"', '""')}"';
  }

  Future<void> _exportCsv() async {
    final rows = _filteredTransactions;
    if (rows.isEmpty) {
      _showMessage('There are no loaded transactions to export.');
      return;
    }

    setState(() => _exporting = true);
    try {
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
        final status = _isReversal(row)
            ? 'Reversal'
            : _isReversedOriginal(row)
                ? 'Reversed'
                : 'Active';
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
          'family_finance_transactions_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}';

      await FileSaver.instance.saveFile(
        name: fileName,
        bytes: Uint8List.fromList(utf8.encode('\uFEFF$csv')),
        fileExtension: 'csv',
        mimeType: MimeType.custom,
        customMimeType: 'text/csv',
      );

      if (mounted)
        _showMessage('CSV export prepared (${rows.length} loaded rows).');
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
                backgroundColor: const Color(0xFFE16A48),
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
            child: Text(label, style: TextStyle(color: Colors.grey.shade700)),
          ),
          Expanded(child: SelectableText(value)),
        ],
      ),
    );
  }

  Widget _transactionTile(Map<String, dynamic> row) {
    final type = row['transaction_type']?.toString() ?? '';
    final currency = row['currency_code']?.toString() ?? '';
    final amount = (row['amount_minor'] as num).toInt();
    final date = DateTime.tryParse(row['transaction_date']?.toString() ?? '');
    final isIncome = type == 'income';
    final isExpense = type == 'expense';
    final isReversal = _isReversal(row);
    final isReversed = _isReversedOriginal(row);
    final color = isIncome
        ? const Color(0xFF159C67)
        : isExpense
            ? const Color(0xFFE16A48)
            : const Color(0xFF68758A);
    final sign = isIncome
        ? '+'
        : isExpense
            ? '−'
            : '';
    final fromName = _accountName(row['account_id']?.toString());
    final toName = row['transfer_account_id'] == null
        ? null
        : _accountName(row['transfer_account_id'].toString());
    final description = row['description']?.toString() ?? '';
    final subtitleParts = <String>[
      if (description.isNotEmpty) description,
      if (type == 'transfer' && toName != null)
        '$fromName → $toName'
      else
        fromName,
      if (date != null) DateFormat('d MMM yyyy').format(date),
    ];

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        onTap: () => _showDetails(row),
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.12),
          foregroundColor: color,
          child: Icon(
            isIncome
                ? Icons.south_west
                : isExpense
                    ? Icons.north_east
                    : Icons.swap_horiz,
          ),
        ),
        title: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              row['category_name']?.toString() ?? 'Transaction',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            if (isReversal)
              _transactionStatusBadge('REVERSAL', const Color(0xFF7B61A8))
            else if (isReversed)
              _transactionStatusBadge('REVERSED', const Color(0xFF68758A)),
          ],
        ),
        subtitle: Text(
          subtitleParts.join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Text(
          '$sign${_money(amount, currency)}',
          style: TextStyle(color: color, fontWeight: FontWeight.w700),
        ),
      ),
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

  Widget _filterDropdown({
    required String label,
    required String value,
    required List<DropdownMenuItem<String>> items,
    required ValueChanged<String?> onChanged,
    double width = 170,
  }) {
    return SizedBox(
      width: width,
      child: DropdownButtonFormField<String>(
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: items,
        onChanged: onChanged,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredTransactions;
    final isViewer = widget.role == 'viewer';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Transactions',
            style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            tooltip: 'Refresh transactions',
            onPressed: _loading ? null : () => _loadTransactions(reset: true),
            icon: const Icon(Icons.refresh),
          ),
          if (!isViewer)
            IconButton(
              tooltip: 'Add transaction',
              onPressed: () async {
                await widget.onAddTransaction();
                if (mounted) await _loadTransactions(reset: true);
              },
              icon: const Icon(Icons.add_circle_outline),
            ),
          IconButton(
            tooltip: 'Export loaded filtered rows as CSV',
            onPressed: _exporting || filtered.isEmpty ? null : _exportCsv,
            icon: _exporting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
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
              FinanceSidebar(
                selectedSection: FinanceSection.transactions,
                compact: compactSidebar,
                onSelected: (section) {
                  if (section != FinanceSection.transactions) {
                    Navigator.of(context).pop(section);
                  }
                },
              ),
              const VerticalDivider(
                  width: 1, thickness: 1, color: Color(0xFFE8ECF3)),
              Expanded(
                child: _loading && _transactions.isEmpty
                    ? const Center(child: CircularProgressIndicator())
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
                                    const BoxConstraints(maxWidth: 1250),
                                child: ListView(
                                  padding:
                                      const EdgeInsets.fromLTRB(20, 20, 20, 32),
                                  children: [
                                    Text(widget.householdName,
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleMedium
                                            ?.copyWith(
                                                color: Colors.grey.shade700)),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Search, filter and review your household financial activity.',
                                      style: TextStyle(
                                          color: Colors.grey.shade600),
                                    ),
                                    const SizedBox(height: 18),
                                    Wrap(
                                        spacing: 10,
                                        runSpacing: 10,
                                        children: _summaryCards()),
                                    const SizedBox(height: 22),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text('All transactions',
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .titleLarge
                                                  ?.copyWith(
                                                      fontWeight:
                                                          FontWeight.bold)),
                                        ),
                                        Text('${filtered.length} shown',
                                            style: TextStyle(
                                                color: Colors.grey.shade600)),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    Wrap(
                                      spacing: 12,
                                      runSpacing: 12,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        SizedBox(
                                          width: 300,
                                          child: TextField(
                                            controller: _searchController,
                                            onChanged: (value) =>
                                                setState(() => _search = value),
                                            decoration: InputDecoration(
                                              labelText: 'Search transactions',
                                              hintText:
                                                  'Category, description or account',
                                              prefixIcon:
                                                  const Icon(Icons.search),
                                              suffixIcon: _search.isEmpty
                                                  ? null
                                                  : IconButton(
                                                      tooltip: 'Clear search',
                                                      onPressed: () {
                                                        _searchController
                                                            .clear();
                                                        setState(
                                                            () => _search = '');
                                                      },
                                                      icon: const Icon(
                                                          Icons.close),
                                                    ),
                                            ),
                                          ),
                                        ),
                                        _filterDropdown(
                                          label: 'Type',
                                          value: _typeFilter,
                                          items: const [
                                            DropdownMenuItem(
                                                value: 'all',
                                                child: Text('All types')),
                                            DropdownMenuItem(
                                                value: 'income',
                                                child: Text('Income')),
                                            DropdownMenuItem(
                                                value: 'expense',
                                                child: Text('Expenses')),
                                            DropdownMenuItem(
                                                value: 'transfer',
                                                child: Text('Transfers')),
                                          ],
                                          onChanged: (value) => setState(() =>
                                              _typeFilter = value ?? 'all'),
                                        ),
                                        _filterDropdown(
                                          label: 'Account',
                                          value: _accountFilter,
                                          width: 210,
                                          items: [
                                            const DropdownMenuItem(
                                                value: 'all',
                                                child: Text('All accounts')),
                                            ...widget.accounts.map(
                                                (account) => DropdownMenuItem(
                                                      value: account['id']
                                                          as String,
                                                      child: Text(
                                                          account['name']
                                                                  ?.toString() ??
                                                              'Account',
                                                          overflow: TextOverflow
                                                              .ellipsis),
                                                    )),
                                          ],
                                          onChanged: (value) => setState(() =>
                                              _accountFilter = value ?? 'all'),
                                        ),
                                        _filterDropdown(
                                          label: 'Category',
                                          value: _categoryFilter,
                                          width: 190,
                                          items: [
                                            const DropdownMenuItem(
                                                value: 'all',
                                                child: Text('All categories')),
                                            ..._categories.map((category) =>
                                                DropdownMenuItem(
                                                    value: category,
                                                    child: Text(category,
                                                        overflow: TextOverflow
                                                            .ellipsis))),
                                          ],
                                          onChanged: (value) => setState(() =>
                                              _categoryFilter = value ?? 'all'),
                                        ),
                                        _filterDropdown(
                                          label: 'Currency',
                                          value: _currencyFilter,
                                          width: 150,
                                          items: [
                                            const DropdownMenuItem(
                                                value: 'all',
                                                child: Text('All currencies')),
                                            ..._currencies.map((currency) =>
                                                DropdownMenuItem(
                                                    value: currency,
                                                    child: Text(currency))),
                                          ],
                                          onChanged: (value) => setState(() =>
                                              _currencyFilter = value ?? 'all'),
                                        ),
                                        OutlinedButton.icon(
                                          onPressed: _chooseDateRange,
                                          icon: const Icon(Icons.date_range),
                                          label: Text(_dateRange == null
                                              ? 'Date range'
                                              : '${DateFormat('d MMM yy').format(_dateRange!.start)} – ${DateFormat('d MMM yy').format(_dateRange!.end)}'),
                                        ),
                                        TextButton.icon(
                                          onPressed: _clearFilters,
                                          icon:
                                              const Icon(Icons.filter_alt_off),
                                          label: const Text('Clear filters'),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    if (_hasMore)
                                      Text(
                                        'Search and filters apply to transactions loaded so far. Load older transactions to include them.',
                                        style: TextStyle(
                                            color: Colors.grey.shade600,
                                            fontSize: 12),
                                      ),
                                    const SizedBox(height: 8),
                                    if (filtered.isEmpty)
                                      Card(
                                        child: Padding(
                                          padding: const EdgeInsets.all(28),
                                          child: Column(
                                            children: [
                                              const Icon(
                                                  Icons.receipt_long_outlined,
                                                  size: 36,
                                                  color: Colors.grey),
                                              const SizedBox(height: 8),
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
                                    else
                                      ...filtered.map(_transactionTile),
                                    if (_hasMore) ...[
                                      const SizedBox(height: 8),
                                      Center(
                                        child: OutlinedButton.icon(
                                          onPressed: _loadingMore
                                              ? null
                                              : () => _loadTransactions(),
                                          icon: _loadingMore
                                              ? const SizedBox(
                                                  width: 16,
                                                  height: 16,
                                                  child:
                                                      CircularProgressIndicator(
                                                          strokeWidth: 2))
                                              : const Icon(Icons.expand_more),
                                          label: Text(_loadingMore
                                              ? 'Loading…'
                                              : 'Load older transactions'),
                                        ),
                                      ),
                                    ],
                                    if (_error != null) ...[
                                      const SizedBox(height: 8),
                                      Text(
                                          'Could not load the next page: $_error',
                                          style: TextStyle(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .error)),
                                    ],
                                    if (isViewer)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 12),
                                        child: Text(
                                            'Viewer access: transactions are read-only.',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                                color: Colors.grey.shade600,
                                                fontSize: 12)),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
              ),
            ],
          );
        },
      ),
    );
  }
}
