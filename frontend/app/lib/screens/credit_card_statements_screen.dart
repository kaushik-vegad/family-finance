import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/credit_card_statement.dart';
import '../models/statement_figures.dart';
import '../services/credit_card_statement_service.dart';

String _formatMoney(int minor, String currency) {
  final value = minor / 100;
  try {
    return NumberFormat.currency(name: currency, decimalDigits: 2)
        .format(value);
  } catch (_) {
    return '$currency ${value.toStringAsFixed(2)}';
  }
}

String _formatDate(DateTime date) => DateFormat('d MMM yyyy').format(date);

int _openingBalanceOf(Map<String, dynamic> account) {
  final value = account['opening_balance_minor'];
  return value is num ? value.toInt() : int.tryParse('$value') ?? 0;
}

Color _statusColor(StatementStatus status) {
  switch (status) {
    case StatementStatus.paid:
      return const Color(0xFF159C67);
    case StatementStatus.overdue:
      return Colors.red.shade700;
    case StatementStatus.partiallyPaid:
      return Colors.orange.shade800;
    case StatementStatus.unpaid:
      return const Color(0xFF3F5E8C);
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip(this.status);

  final StatementStatus status;

  @override
  Widget build(BuildContext context) {
    final color = _statusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        statementStatusLabel(status),
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _MetricRow extends StatelessWidget {
  const _MetricRow(this.label, this.value, {this.trailing});

  final String label;
  final String value;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
            ),
          ),
          if (trailing != null) ...[trailing!, const SizedBox(width: 8)],
          Text(
            value,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
        ],
      ),
    );
  }
}

/// Lists the statements of one credit-card account.
class CreditCardStatementsScreen extends StatefulWidget {
  const CreditCardStatementsScreen({
    super.key,
    required this.account,
    required this.householdId,
    required this.role,
    required this.canManageStatements,
    required this.accountNamesById,
    required this.onAddTransaction,
  });

  /// The credit-card account row (id, name, currency_code, credit_card_details).
  final Map<String, dynamic> account;
  final String householdId;
  final String role;

  /// Whether the user may add/edit/delete statements (personal owner, or
  /// family owner/admin). The database enforces the same rule.
  final bool canManageStatements;
  final Map<String, String> accountNamesById;
  final Future<void> Function() onAddTransaction;

  @override
  State<CreditCardStatementsScreen> createState() =>
      _CreditCardStatementsScreenState();
}

class _CreditCardStatementsScreenState
    extends State<CreditCardStatementsScreen> {
  final CreditCardStatementService _service = CreditCardStatementService();

  List<CreditCardStatement> _statements = [];
  List<UnallocatedPayment> _unallocated = [];
  StatementFigures? _cycle;
  DateTime? _cycleStart;
  bool _loading = true;
  String? _error;
  StatementStatus? _filter;

  String get _accountId => widget.account['id'].toString();
  String get _currency => widget.account['currency_code']?.toString() ?? 'INR';
  String get _accountName => widget.account['name']?.toString() ?? 'Credit card';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      var statements = await _service.loadStatements(_accountId);
      final unallocated = await _service.loadUnallocatedPayments(_accountId);

      // The ledger is used to keep statements in step with the transactions
      // and for the "since your last statement" summary. A failure here must
      // not hide the statements themselves.
      List<CardLedgerEntry>? ledger;
      try {
        ledger = await _service.loadCardLedger(_accountId);
      } catch (_) {
        ledger = null;
      }

      String? notice;
      if (ledger != null && widget.canManageStatements) {
        final result = await _keepStatementsCurrent(statements, ledger);
        if (result.changed) {
          statements = await _service.loadStatements(_accountId);
        }
        notice = result.notice;
      }

      StatementFigures? cycle;
      DateTime? cycleStart;
      if (statements.isNotEmpty && ledger != null) {
        final last = statements.first.statementDate; // newest first
        cycleStart = DateTime(last.year, last.month, last.day + 1);
        final today = DateTime.now();
        cycle = computeStatementFigures(
          openingBalanceMinor: _openingBalanceOf(widget.account),
          entries: ledger,
          cardAccountId: _accountId,
          periodStart: cycleStart,
          periodEnd: DateTime(today.year, today.month, today.day),
        );
      }
      if (!mounted) return;
      setState(() {
        _statements = statements;
        _unallocated = unallocated;
        _cycle = cycle;
        _cycleStart = cycleStart;
        _loading = false;
      });
      if (notice != null) _toast(notice);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = CreditCardStatementService.describeError(error);
        _loading = false;
      });
    }
  }

  /// Updates unpaid statements from the transactions, and creates the
  /// statement for the most recently closed billing cycle when the card has a
  /// closing day set and no statement covers that cycle yet. Never throws:
  /// a problem here must not stop the screen from loading.
  Future<({bool changed, String? notice})> _keepStatementsCurrent(
    List<CreditCardStatement> statements,
    List<CardLedgerEntry> ledger,
  ) async {
    var changed = false;
    String? notice;
    final opening = _openingBalanceOf(widget.account);

    for (final statement in statements) {
      try {
        final updated = await _service.syncStatementFromTransactions(
          statement: statement,
          ledger: ledger,
          openingBalanceMinor: opening,
        );
        if (updated != null) changed = true;
      } catch (_) {
        // Leave this statement as it is.
      }
    }

    try {
      final details = widget.account['credit_card_details'];
      int? closingDay;
      int? dueDay;
      if (details is Map) {
        closingDay = (details['statement_closing_day'] as num?)?.toInt();
        dueDay = (details['payment_due_day'] as num?)?.toInt();
      }
      if (closingDay != null && dueDay != null) {
        final suggestion =
            suggestStatementDates(DateTime.now(), closingDay, dueDay);
        final covered = statements.any((s) =>
            !s.periodEnd.isBefore(suggestion.periodEnd) ||
            !s.statementDate.isBefore(suggestion.statementDate));
        if (!covered) {
          final figures = computeStatementFigures(
            openingBalanceMinor: opening,
            entries: ledger,
            cardAccountId: _accountId,
            periodStart: suggestion.periodStart,
            periodEnd: suggestion.periodEnd,
          );
          if (figures.entryCount > 0 || figures.totalDueMinor > 0) {
            await _service.createStatement(
              accountId: _accountId,
              householdId: widget.householdId,
              periodStart: suggestion.periodStart,
              periodEnd: suggestion.periodEnd,
              statementDate: suggestion.statementDate,
              dueDate: suggestion.dueDate,
              totalMinor: figures.totalDueMinor,
              minimumDueMinor: estimateMinimumDueMinor(figures.totalDueMinor),
              notes: null,
            );
            changed = true;
            notice = 'Statement for ${_formatDate(suggestion.periodStart)} – '
                '${_formatDate(suggestion.periodEnd)} was created from your '
                'transactions.';
          }
        }
      }
    } catch (_) {
      // Another statement may already exist for that date; ignore.
    }
    return (changed: changed, notice: notice);
  }

  void _toast(String message) {
    if (!mounted) return;
    // Failures stay on screen (and can be copied) until dismissed.
    if (message.startsWith('Could not')) {
      showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Something went wrong'),
          content: SelectableText(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _addStatement() async {
    final details = widget.account['credit_card_details'];
    int? closingDay;
    int? dueDay;
    if (details is Map) {
      closingDay = (details['statement_closing_day'] as num?)?.toInt();
      dueDay = (details['payment_due_day'] as num?)?.toInt();
    }
    final suggestion = closingDay != null && dueDay != null
        ? suggestStatementDates(DateTime.now(), closingDay, dueDay)
        : null;

    final result = await showDialog<StatementFormResult>(
      context: context,
      builder: (_) => StatementFormDialog(
        currency: _currency,
        suggestion: suggestion,
        loadFigures: (start, end) => _service.figuresFor(
          accountId: _accountId,
          openingBalanceMinor: _openingBalanceOf(widget.account),
          periodStart: start,
          periodEnd: end,
        ),
      ),
    );
    if (result == null) return;

    try {
      await _service.createStatement(
        accountId: _accountId,
        householdId: widget.householdId,
        periodStart: result.periodStart,
        periodEnd: result.periodEnd,
        statementDate: result.statementDate,
        dueDate: result.dueDate,
        totalMinor: result.totalMinor,
        minimumDueMinor: result.minimumDueMinor,
        notes: result.notes,
      );
      _toast('Statement added.');
      await _load();
    } catch (error) {
      _toast('Could not add statement: '
          '${CreditCardStatementService.describeError(error)}');
    }
  }

  Future<void> _openStatement(CreditCardStatement statement) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => StatementDetailScreen(
          statementId: statement.id,
          account: widget.account,
          role: widget.role,
          canManageStatements: widget.canManageStatements,
          accountNamesById: widget.accountNamesById,
          onAddTransaction: widget.onAddTransaction,
        ),
      ),
    );
    if (mounted) await _load();
  }

  List<CreditCardStatement> get _visibleStatements {
    final filter = _filter;
    if (filter == null) return _statements;
    return _statements.where((s) => s.status == filter).toList();
  }

  CreditCardStatement? get _nextDue {
    final open = _statements
        .where((s) => s.status != StatementStatus.paid)
        .toList()
      ..sort((a, b) => a.dueDate.compareTo(b.dueDate));
    return open.isEmpty ? null : open.first;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Statements · $_accountName')),
      floatingActionButton: widget.canManageStatements
          ? FloatingActionButton.extended(
              onPressed: _addStatement,
              icon: const Icon(Icons.add),
              label: const Text('Add statement'),
            )
          : null,
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 40),
              const SizedBox(height: 12),
              Text(
                'Could not load statements.\n$_error',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('Try again')),
            ],
          ),
        ),
      );
    }

    final visible = _visibleStatements;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            children: [
              _buildNextDueCard(),
              _buildCycleCard(),
              _buildUnallocatedCard(),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  _filterChip('All', null),
                  _filterChip('Unpaid', StatementStatus.unpaid),
                  _filterChip('Partially paid', StatementStatus.partiallyPaid),
                  _filterChip('Overdue', StatementStatus.overdue),
                  _filterChip('Paid', StatementStatus.paid),
                ],
              ),
              const SizedBox(height: 12),
              if (_statements.isEmpty)
                _emptyState(
                  widget.canManageStatements
                      ? 'No statements yet. Tap "Add statement" and enter the '
                          'figures from your bank statement.'
                      : 'No statements have been added for this card yet.',
                )
              else if (visible.isEmpty)
                _emptyState('No statements match this filter.')
              else
                for (final statement in visible) _buildStatementCard(statement),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyState(String message) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Center(
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.grey.shade700),
        ),
      ),
    );
  }

  Widget _filterChip(String label, StatementStatus? value) {
    return ChoiceChip(
      label: Text(label),
      selected: _filter == value,
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  Widget _buildNextDueCard() {
    final next = _nextDue;
    if (next == null) return const SizedBox.shrink();
    final overdue = next.status == StatementStatus.overdue;
    final color = overdue ? Colors.red.shade700 : const Color(0xFF3F5E8C);
    return Card(
      color: color.withValues(alpha: 0.08),
      child: ListTile(
        leading: Icon(
          overdue ? Icons.warning_amber_rounded : Icons.event_outlined,
          color: color,
        ),
        title: Text(
          overdue ? 'Payment overdue' : 'Next payment due',
          style: TextStyle(fontWeight: FontWeight.w800, color: color),
        ),
        subtitle: Text(
          '${_formatMoney(next.remainingMinor, next.currencyCode)} remaining '
          'by ${_formatDate(next.dueDate)}'
          '${next.minimumPaid ? ' · minimum paid' : ''}',
        ),
        onTap: () => _openStatement(next),
      ),
    );
  }

  Widget _buildCycleCard() {
    final cycle = _cycle;
    final start = _cycleStart;
    if (cycle == null || start == null) return const SizedBox.shrink();
    if (cycle.entryCount == 0) return const SizedBox.shrink();
    return Card(
      child: ListTile(
        leading: const Icon(Icons.timelapse_outlined),
        title: Text(
          'Since your last statement (${_formatDate(start)})',
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
        subtitle: Text(
          '${_formatMoney(cycle.purchasesMinor, _currency)} spent · '
          '${_formatMoney(cycle.paymentsMinor, _currency)} paid · '
          '${_formatMoney(cycle.totalDueMinor, _currency)} owed now',
        ),
      ),
    );
  }

  Widget _buildUnallocatedCard() {
    if (_unallocated.isEmpty) return const SizedBox.shrink();
    final total =
        _unallocated.fold<int>(0, (sum, p) => sum + p.unallocatedMinor);
    final count = _unallocated.length;
    return Card(
      child: ListTile(
        leading: const Icon(Icons.link_off_outlined),
        title: Text(
          count == 1
              ? '1 payment is not linked to a statement'
              : '$count payments are not linked to a statement',
        ),
        subtitle: Text(
          '${_formatMoney(total, _currency)} paid into this card. '
          'Open a statement and tap "Record payment" to link it.',
        ),
      ),
    );
  }

  Widget _buildStatementCard(CreditCardStatement statement) {
    final currency = statement.currencyCode;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openStatement(statement),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_formatDate(statement.periodStart)} – '
                      '${_formatDate(statement.periodEnd)}',
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, fontSize: 14),
                    ),
                  ),
                  _StatusChip(statement.status),
                ],
              ),
              const SizedBox(height: 8),
              _MetricRow('Statement balance',
                  _formatMoney(statement.totalMinor, currency)),
              _MetricRow(
                'Minimum due',
                _formatMoney(statement.minimumDueMinor, currency),
                trailing: Text(
                  statement.minimumPaid ? 'Minimum paid' : 'Minimum not paid',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: statement.minimumPaid
                        ? const Color(0xFF159C67)
                        : Colors.grey.shade600,
                  ),
                ),
              ),
              _MetricRow(
                  'Paid', _formatMoney(statement.paidMinor, currency)),
              _MetricRow('Remaining',
                  _formatMoney(statement.remainingMinor, currency)),
              _MetricRow('Due date', _formatDate(statement.dueDate)),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: statement.paidFraction,
                  minHeight: 7,
                  backgroundColor: const Color(0xFFE9EDF3),
                  color: _statusColor(statement.status),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Statement detail
// ---------------------------------------------------------------------------

class StatementDetailScreen extends StatefulWidget {
  const StatementDetailScreen({
    super.key,
    required this.statementId,
    required this.account,
    required this.role,
    required this.canManageStatements,
    required this.accountNamesById,
    required this.onAddTransaction,
  });

  final String statementId;
  final Map<String, dynamic> account;
  final String role;
  final bool canManageStatements;
  final Map<String, String> accountNamesById;
  final Future<void> Function() onAddTransaction;

  @override
  State<StatementDetailScreen> createState() => _StatementDetailScreenState();
}

class _StatementDetailScreenState extends State<StatementDetailScreen> {
  final CreditCardStatementService _service = CreditCardStatementService();

  CreditCardStatement? _statement;
  List<StatementPayment> _payments = [];
  List<CardLedgerEntry> _entries = [];
  StatementFigures? _figures;
  String? _syncNotice;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  String get _accountId => widget.account['id'].toString();
  bool get _canAllocate => widget.role != 'viewer';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _statement == null;
      _error = null;
    });
    try {
      var statements = await _service.loadStatements(_accountId);
      var match = statements.where((s) => s.id == widget.statementId);
      if (match.isEmpty) {
        throw StateError('This statement no longer exists.');
      }

      // Transactions for this statement's period. If they cannot be loaded
      // the statement is still shown as stored.
      List<CardLedgerEntry> ledger = const [];
      try {
        ledger = await _service.loadCardLedger(_accountId);
      } catch (_) {
        ledger = const [];
      }

      String? notice;
      if (ledger.isNotEmpty && widget.canManageStatements) {
        final before = match.first.totalMinor;
        try {
          final updated = await _service.syncStatementFromTransactions(
            statement: match.first,
            ledger: ledger,
            openingBalanceMinor: _openingBalanceOf(widget.account),
          );
          if (updated != null) {
            statements = await _service.loadStatements(_accountId);
            match = statements.where((s) => s.id == widget.statementId);
            notice = 'Total updated from your transactions: '
                '${_formatMoney(before, match.first.currencyCode)} → '
                '${_formatMoney(updated, match.first.currencyCode)}.';
          }
        } catch (_) {
          // Keep the stored total.
        }
      }

      final statement = match.first;
      final payments = await _service.loadPayments(widget.statementId);
      final entries = statementEntries(
        entries: ledger,
        cardAccountId: _accountId,
        periodStart: statement.periodStart,
        periodEnd: statement.periodEnd,
      );
      final figures = ledger.isEmpty
          ? null
          : computeStatementFigures(
              openingBalanceMinor: _openingBalanceOf(widget.account),
              entries: ledger,
              cardAccountId: _accountId,
              periodStart: statement.periodStart,
              periodEnd: statement.periodEnd,
            );
      if (!mounted) return;
      setState(() {
        _statement = statement;
        _payments = payments;
        _entries = entries;
        _figures = figures;
        _syncNotice = notice;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = CreditCardStatementService.describeError(error);
        _loading = false;
      });
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    // Failures stay on screen (and can be copied) until dismissed.
    if (message.startsWith('Could not')) {
      showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Something went wrong'),
          content: SelectableText(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _editStatement() async {
    final statement = _statement;
    if (statement == null) return;
    final result = await showDialog<StatementFormResult>(
      context: context,
      builder: (_) => StatementFormDialog(
        currency: statement.currencyCode,
        existing: statement,
        loadFigures: (start, end) => _service.figuresFor(
          accountId: _accountId,
          openingBalanceMinor: _openingBalanceOf(widget.account),
          periodStart: start,
          periodEnd: end,
        ),
      ),
    );
    if (result == null) return;
    setState(() => _busy = true);
    try {
      await _service.updateStatement(
        statementId: statement.id,
        periodStart: result.periodStart,
        periodEnd: result.periodEnd,
        statementDate: result.statementDate,
        dueDate: result.dueDate,
        totalMinor: result.totalMinor,
        minimumDueMinor: result.minimumDueMinor,
        notes: result.notes,
      );
      _toast('Statement updated.');
      await _load();
    } catch (error) {
      _toast('Could not update statement: '
          '${CreditCardStatementService.describeError(error)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteStatement() async {
    final statement = _statement;
    if (statement == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete statement?'),
        content: const Text(
          'This removes the statement record only. Your transactions are not '
          'changed. A statement with linked payments cannot be deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _service.deleteStatement(statement.id);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (error) {
      _toast('Could not delete statement: '
          '${CreditCardStatementService.describeError(error)}');
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recordPayment() async {
    final statement = _statement;
    if (statement == null) return;
    setState(() => _busy = true);
    try {
      var unallocated = await _service.loadUnallocatedPayments(_accountId);
      if (unallocated.isEmpty) {
        if (!mounted) return;
        final record = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('No unlinked payments'),
            content: const Text(
              'A statement payment is a transfer into this card. There are no '
              'transfers waiting to be linked. Record a transfer from your '
              'bank account to this card first, then link it here.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Record a transfer'),
              ),
            ],
          ),
        );
        if (record != true) return;
        await widget.onAddTransaction();
        unallocated = await _service.loadUnallocatedPayments(_accountId);
        if (unallocated.isEmpty) return;
      }
      if (!mounted) return;
      final choice = await showDialog<AllocationChoice>(
        context: context,
        builder: (_) => AllocatePaymentDialog(
          currency: statement.currencyCode,
          remainingMinor: statement.remainingMinor,
          payments: unallocated,
          accountNamesById: widget.accountNamesById,
        ),
      );
      if (choice == null) return;
      await _service.allocatePayment(
        statementId: statement.id,
        transactionId: choice.transactionId,
        amountMinor: choice.amountMinor,
      );
      _toast('Payment linked to the statement.');
      await _load();
    } catch (error) {
      _toast('Could not link payment: '
          '${CreditCardStatementService.describeError(error)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removePayment(StatementPayment payment) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Unlink payment?'),
        content: const Text(
          'The transfer stays in your transactions. It will simply no longer '
          'count towards this statement.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Unlink'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await _service.removePayment(payment.id);
      _toast('Payment unlinked.');
      await _load();
    } catch (error) {
      _toast('Could not unlink payment: '
          '${CreditCardStatementService.describeError(error)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final statement = _statement;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Statement'),
        actions: [
          if (statement != null && widget.canManageStatements) ...[
            IconButton(
              tooltip: 'Edit statement',
              onPressed: _busy ? null : _editStatement,
              icon: const Icon(Icons.edit_outlined),
            ),
            if (_payments.isEmpty)
              IconButton(
                tooltip: 'Delete statement',
                onPressed: _busy ? null : _deleteStatement,
                icon: const Icon(Icons.delete_outline),
              ),
          ],
        ],
      ),
      body: _buildBody(statement),
    );
  }

  Widget _buildBody(CreditCardStatement? statement) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null || statement == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error ?? 'Statement not found.',
                  textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('Try again')),
            ],
          ),
        ),
      );
    }

    final currency = statement.currencyCode;
    final minimumOnly = statement.minimumPaid &&
        statement.remainingMinor > 0 &&
        statement.status != StatementStatus.paid;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${_formatDate(statement.periodStart)} – '
                            '${_formatDate(statement.periodEnd)}',
                            style: const TextStyle(
                                fontWeight: FontWeight.w800, fontSize: 16),
                          ),
                        ),
                        _StatusChip(statement.status),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _MetricRow('Total statement balance',
                        _formatMoney(statement.totalMinor, currency)),
                    _MetricRow(
                      'Minimum amount due',
                      _formatMoney(statement.minimumDueMinor, currency),
                      trailing: Text(
                        statement.minimumPaid
                            ? 'Minimum paid'
                            : 'Minimum not paid',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: statement.minimumPaid
                              ? const Color(0xFF159C67)
                              : Colors.grey.shade600,
                        ),
                      ),
                    ),
                    _MetricRow('Amount paid',
                        _formatMoney(statement.paidMinor, currency)),
                    _MetricRow('Remaining',
                        _formatMoney(statement.remainingMinor, currency)),
                    _MetricRow(
                      'Full payment',
                      statement.status == StatementStatus.paid
                          ? 'Paid in full'
                          : 'Not paid in full',
                    ),
                    const Divider(height: 20),
                    _MetricRow('Payment due date', _formatDate(statement.dueDate)),
                    _MetricRow(
                        'Statement date', _formatDate(statement.statementDate)),
                    if (statement.lastPaymentDate != null)
                      _MetricRow('Last payment recorded',
                          _formatDate(statement.lastPaymentDate!)),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: statement.paidFraction,
                        minHeight: 8,
                        backgroundColor: const Color(0xFFE9EDF3),
                        color: _statusColor(statement.status),
                      ),
                    ),
                    if (minimumOnly)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                          'The minimum due is paid, but the full statement '
                          'balance is not.',
                          style: TextStyle(
                              color: Colors.orange.shade900,
                              fontWeight: FontWeight.w700,
                              fontSize: 12),
                        ),
                      ),
                    if (statement.notes != null && statement.notes!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(statement.notes!,
                            style: TextStyle(color: Colors.grey.shade700)),
                      ),
                  ],
                ),
              ),
            ),
            if (_syncNotice != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_syncNotice!,
                    style: TextStyle(
                        color: Colors.blueGrey.shade700,
                        fontSize: 12,
                        fontWeight: FontWeight.w600)),
              ),
            _buildTransactionsCard(statement, currency),
            const SizedBox(height: 8),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Payment history',
                    style:
                        TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                  ),
                ),
                if (_canAllocate && statement.remainingMinor > 0)
                  FilledButton.icon(
                    onPressed: _busy ? null : _recordPayment,
                    icon: const Icon(Icons.add_card_outlined, size: 18),
                    label: const Text('Record payment'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (_payments.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    'No payments linked to this statement yet.',
                    style: TextStyle(color: Colors.grey.shade700),
                  ),
                ),
              )
            else
              for (final payment in _payments) _buildPaymentTile(payment, currency),
          ],
        ),
      ),
    );
  }

  Widget _buildTransactionsCard(CreditCardStatement statement, String currency) {
    final figures = _figures;
    final cardId = _accountId;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Transactions in this statement',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            const SizedBox(height: 4),
            Text(
              'Taken from your recorded transactions. The total updates by '
              'itself when you add or change them.',
              style: TextStyle(color: Colors.grey.shade700, fontSize: 12),
            ),
            if (figures != null) ...[
              const SizedBox(height: 10),
              _MetricRow('Previous balance',
                  _formatMoney(figures.previousOwedMinor < 0 ? 0 : figures.previousOwedMinor, currency)),
              _MetricRow('Purchases', _formatMoney(figures.purchasesMinor, currency)),
              _MetricRow('Refunds and credits',
                  _formatMoney(figures.creditsMinor, currency)),
              _MetricRow('Payments received',
                  _formatMoney(figures.paymentsMinor, currency)),
            ],
            const Divider(height: 20),
            if (_entries.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'No transactions on this card between '
                  '${_formatDate(statement.periodStart)} and '
                  '${_formatDate(statement.periodEnd)}.',
                  style: TextStyle(color: Colors.grey.shade700),
                ),
              )
            else
              for (final entry in _entries)
                _buildEntryRow(entry, cardId, currency),
          ],
        ),
      ),
    );
  }

  Widget _buildEntryRow(CardLedgerEntry entry, String cardId, String currency) {
    final delta = entry.deltaFor(cardId);
    final isCharge = delta < 0;
    final isTransfer = entry.type == 'transfer';
    final title = isTransfer
        ? (delta > 0 ? 'Payment received' : 'Transfer out')
        : ((entry.category != null && entry.category!.isNotEmpty)
            ? entry.category!
            : (isCharge ? 'Purchase' : 'Refund / credit'));
    final detail = <String>[
      _formatDate(entry.date),
      if (entry.description != null && entry.description!.isNotEmpty)
        entry.description!,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(
            isTransfer
                ? Icons.swap_horiz_rounded
                : (isCharge
                    ? Icons.shopping_bag_outlined
                    : Icons.south_west_rounded),
            size: 20,
            color: isCharge ? Colors.red.shade400 : const Color(0xFF159C67),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(detail,
                    style:
                        TextStyle(color: Colors.grey.shade700, fontSize: 12)),
              ],
            ),
          ),
          Text(
            '${isCharge ? '' : '−'}${_formatMoney(delta.abs(), currency)}',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: isCharge ? Colors.red.shade400 : const Color(0xFF159C67),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPaymentTile(StatementPayment payment, String currency) {
    final source = payment.sourceAccountId == null
        ? null
        : widget.accountNamesById[payment.sourceAccountId!];
    final date = payment.transactionDate;
    final parts = <String>[
      if (date != null) _formatDate(date),
      if (source != null) 'from $source',
    ];
    final reversed = payment.reversed;
    return Card(
      child: ListTile(
        leading: Icon(
          reversed ? Icons.undo_rounded : Icons.check_circle_outline,
          color: reversed ? Colors.grey : const Color(0xFF159C67),
        ),
        title: Text(
          _formatMoney(payment.allocatedMinor, currency),
          style: TextStyle(
            fontWeight: FontWeight.w700,
            decoration: reversed ? TextDecoration.lineThrough : null,
            color: reversed ? Colors.grey : null,
          ),
        ),
        subtitle: Text(
          reversed
              ? '${parts.join(' · ')}\nTransfer reversed — not counted'
              : parts.join(' · '),
        ),
        isThreeLine: reversed,
        trailing: !_canAllocate
            ? null
            : IconButton(
                tooltip: 'Unlink payment',
                onPressed: _busy ? null : () => _removePayment(payment),
                icon: const Icon(Icons.link_off_outlined),
              ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Add / edit statement dialog
// ---------------------------------------------------------------------------

class StatementFormResult {
  const StatementFormResult({
    required this.periodStart,
    required this.periodEnd,
    required this.statementDate,
    required this.dueDate,
    required this.totalMinor,
    required this.minimumDueMinor,
    this.notes,
  });

  final DateTime periodStart;
  final DateTime periodEnd;
  final DateTime statementDate;
  final DateTime dueDate;
  final int totalMinor;
  final int minimumDueMinor;
  final String? notes;
}

class StatementFormDialog extends StatefulWidget {
  const StatementFormDialog({
    super.key,
    required this.currency,
    this.existing,
    this.suggestion,
    this.loadFigures,
  });

  final String currency;
  final CreditCardStatement? existing;
  final SuggestedStatementDates? suggestion;

  /// Works out figures from recorded transactions for a period.
  final Future<StatementFigures> Function(DateTime start, DateTime end)?
      loadFigures;

  @override
  State<StatementFormDialog> createState() => _StatementFormDialogState();
}

class _StatementFormDialogState extends State<StatementFormDialog> {
  late DateTime _periodStart;
  late DateTime _periodEnd;
  late DateTime _statementDate;
  late DateTime _dueDate;
  late final TextEditingController _total;
  late final TextEditingController _minimum;
  late final TextEditingController _notes;
  String? _error;
  StatementFigures? _figures;
  bool _calculating = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    final suggestion = widget.suggestion;
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    if (existing != null) {
      _periodStart = existing.periodStart;
      _periodEnd = existing.periodEnd;
      _statementDate = existing.statementDate;
      _dueDate = existing.dueDate;
    } else if (suggestion != null) {
      _periodStart = suggestion.periodStart;
      _periodEnd = suggestion.periodEnd;
      _statementDate = suggestion.statementDate;
      _dueDate = suggestion.dueDate;
    } else {
      _periodStart = todayDate;
      _periodEnd = todayDate;
      _statementDate = todayDate;
      _dueDate = todayDate;
    }
    _total = TextEditingController(
      text: existing == null ? '' : minorToInputText(existing.totalMinor),
    );
    _minimum = TextEditingController(
      text: existing == null ? '' : minorToInputText(existing.minimumDueMinor),
    );
    _notes = TextEditingController(text: existing?.notes ?? '');
  }

  @override
  void dispose() {
    _total.dispose();
    _minimum.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<DateTime?> _pick(DateTime initial) {
    return showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
  }

  Widget _dateField(
    String label,
    DateTime value,
    ValueChanged<DateTime> onPicked,
  ) {
    return InkWell(
      onTap: () async {
        final picked = await _pick(value);
        if (picked != null) setState(() => onPicked(picked));
      },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: const Icon(Icons.calendar_today_outlined, size: 18),
        ),
        child: Text(_formatDate(value)),
      ),
    );
  }

  Future<void> _fillFromTransactions() async {
    final loader = widget.loadFigures;
    if (loader == null) return;
    if (_periodEnd.isBefore(_periodStart)) {
      setState(() => _error = 'The period end cannot be before the period start.');
      return;
    }
    setState(() {
      _calculating = true;
      _error = null;
    });
    try {
      final figures = await loader(_periodStart, _periodEnd);
      if (!mounted) return;
      setState(() {
        _figures = figures;
        _total.text = minorToInputText(figures.totalDueMinor);
        _minimum.text =
            minorToInputText(estimateMinimumDueMinor(figures.totalDueMinor));
        _calculating = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _calculating = false;
        _error = 'Could not calculate from transactions: $error';
      });
    }
  }

  Widget _figuresPanel(StatementFigures figures) {
    String money(int minor) => _formatMoney(minor, widget.currency);
    final lines = <String>[
      if (figures.previousOwedMinor > 0)
        'Owed before this period: ${money(figures.previousOwedMinor)}',
      'Purchases and charges: ${money(figures.purchasesMinor)}',
      if (figures.transfersOutMinor > 0)
        'Transfers out of the card: ${money(figures.transfersOutMinor)}',
      'Refunds and credits: ${money(figures.creditsMinor)}',
      'Payments received: ${money(figures.paymentsMinor)}',
      'Total due at period end: ${money(figures.totalDueMinor)}',
    ];
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF3F9),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final line in lines)
            Text(line, style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 6),
          Text(
            figures.entryCount == 0
                ? 'No transactions were found in this period. Check the dates, '
                    'or type the bank\'s figures yourself.'
                : 'Calculated from ${figures.entryCount} recorded transactions. '
                    'The minimum due is an estimate (5%). If your bank shows '
                    'different figures, type the bank\'s numbers.',
            style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
          ),
        ],
      ),
    );
  }

  void _save() {
    final total = parseMinorUnits(_total.text);
    final minimum = parseMinorUnits(_minimum.text);
    String? error;
    if (total == null) {
      error = 'Enter the statement total, for example 12500.50.';
    } else if (minimum == null) {
      error = 'Enter the minimum amount due (use 0 if there is none).';
    } else if (minimum > total) {
      error = 'The minimum due cannot be more than the statement total.';
    } else if (_periodEnd.isBefore(_periodStart)) {
      error = 'The period end cannot be before the period start.';
    } else if (_statementDate.isBefore(_periodEnd)) {
      error = 'The statement date cannot be before the end of the period.';
    } else if (_dueDate.isBefore(_statementDate)) {
      error = 'The due date cannot be before the statement date.';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    final notes = _notes.text.trim();
    Navigator.of(context).pop(
      StatementFormResult(
        periodStart: _periodStart,
        periodEnd: _periodEnd,
        statementDate: _statementDate,
        dueDate: _dueDate,
        totalMinor: total!,
        minimumDueMinor: minimum!,
        notes: notes.isEmpty ? null : notes,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? 'Add statement' : 'Edit statement'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Enter the figures exactly as printed on the bank statement.',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              _dateField('Period start', _periodStart, (d) {
                _periodStart = d;
              }),
              const SizedBox(height: 10),
              _dateField('Period end', _periodEnd, (d) {
                // Keep the statement date in step while it still equals the
                // period end (the usual case).
                if (_statementDate == _periodEnd) _statementDate = d;
                _periodEnd = d;
              }),
              const SizedBox(height: 10),
              _dateField('Statement date', _statementDate, (d) {
                _statementDate = d;
              }),
              const SizedBox(height: 10),
              _dateField('Payment due date', _dueDate, (d) {
                _dueDate = d;
              }),
              const SizedBox(height: 10),
              if (widget.loadFigures != null) ...[
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _calculating ? null : _fillFromTransactions,
                    icon: _calculating
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_fix_high_outlined, size: 18),
                    label: const Text('Fill from my transactions'),
                  ),
                ),
                if (_figures != null) _figuresPanel(_figures!),
                const SizedBox(height: 10),
              ],
              TextField(
                controller: _total,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Total statement balance (${widget.currency})',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _minimum,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Minimum amount due (${widget.currency})',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _notes,
                maxLength: 500,
                maxLines: 2,
                decoration:
                    const InputDecoration(labelText: 'Notes (optional)'),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: TextStyle(color: Colors.red.shade700, fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Link a payment to a statement
// ---------------------------------------------------------------------------

class AllocationChoice {
  const AllocationChoice({
    required this.transactionId,
    required this.amountMinor,
  });

  final String transactionId;
  final int amountMinor;
}

class AllocatePaymentDialog extends StatefulWidget {
  const AllocatePaymentDialog({
    super.key,
    required this.currency,
    required this.remainingMinor,
    required this.payments,
    required this.accountNamesById,
  });

  final String currency;
  final int remainingMinor;
  final List<UnallocatedPayment> payments;
  final Map<String, String> accountNamesById;

  @override
  State<AllocatePaymentDialog> createState() => _AllocatePaymentDialogState();
}

class _AllocatePaymentDialogState extends State<AllocatePaymentDialog> {
  late String _selectedId;
  late final TextEditingController _amount;
  String? _error;

  UnallocatedPayment get _selected =>
      widget.payments.firstWhere((p) => p.transactionId == _selectedId);

  int _suggestedAmount(UnallocatedPayment payment) {
    return payment.unallocatedMinor < widget.remainingMinor
        ? payment.unallocatedMinor
        : widget.remainingMinor;
  }

  @override
  void initState() {
    super.initState();
    _selectedId = widget.payments.first.transactionId;
    _amount = TextEditingController(
      text: minorToInputText(_suggestedAmount(widget.payments.first)),
    );
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  String _label(UnallocatedPayment payment) {
    final source = widget.accountNamesById[payment.sourceAccountId];
    return '${_formatDate(payment.transactionDate)} · '
        '${_formatMoney(payment.unallocatedMinor, widget.currency)} unlinked'
        '${source == null ? '' : ' · from $source'}';
  }

  void _save() {
    final amount = parseMinorUnits(_amount.text);
    final selected = _selected;
    String? error;
    if (amount == null || amount <= 0) {
      error = 'Enter an amount greater than zero.';
    } else if (amount > selected.unallocatedMinor) {
      error = 'That is more than the unlinked part of this payment '
          '(${_formatMoney(selected.unallocatedMinor, widget.currency)}).';
    } else if (amount > widget.remainingMinor) {
      error = 'That is more than the remaining statement balance '
          '(${_formatMoney(widget.remainingMinor, widget.currency)}).';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.of(context).pop(
      AllocationChoice(transactionId: _selectedId, amountMinor: amount!),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Record payment'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Remaining on this statement: '
                '${_formatMoney(widget.remainingMinor, widget.currency)}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              const Text(
                'Choose a transfer you already recorded into this card. No '
                'new expense is created.',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _selectedId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Payment'),
                items: [
                  for (final payment in widget.payments)
                    DropdownMenuItem(
                      value: payment.transactionId,
                      child: Text(
                        _label(payment),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() {
                    _selectedId = value;
                    _amount.text = minorToInputText(_suggestedAmount(_selected));
                    _error = null;
                  });
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _amount,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Amount to apply (${widget.currency})',
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: TextStyle(color: Colors.red.shade700, fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Link payment')),
      ],
    );
  }
}
