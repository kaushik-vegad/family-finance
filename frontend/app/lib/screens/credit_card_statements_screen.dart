import '../services/perf_log.dart';
import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/credit_card_math.dart';
import '../models/credit_card_statement.dart';
import '../models/statement_figures.dart';
import '../services/credit_card_statement_service.dart';
import '../widgets/skeleton.dart';
import '../widgets/load_on_scroll.dart';

String _formatMoney(int minor, String currency) {
  final value = minor / 100;
  try {
    return moneyFormat(currency, decimalDigits: 2)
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
      return AppColors.positive;
    case StatementStatus.overdue:
      return AppColors.negative;
    case StatementStatus.partiallyPaid:
      return Colors.orange.shade800;
    case StatementStatus.unpaid:
      return AppColors.skyText;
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
              style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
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

  /// Whether the user may edit or delete statements (personal owner, or family
  /// owner/admin). The database enforces the same rule.
  final bool canManageStatements;
  final Map<String, String> accountNamesById;
  final Future<void> Function() onAddTransaction;

  @override
  State<CreditCardStatementsScreen> createState() =>
      _CreditCardStatementsScreenState();
}

/// One page for the card: an overview, recent transactions and statements for
/// this month, last month, earlier months, a year or any dates. Everything
/// follows the recorded transactions; payments are matched automatically.
class _CreditCardStatementsScreenState
    extends State<CreditCardStatementsScreen> {
  static const _step = 10;

  final CreditCardStatementService _service = CreditCardStatementService();

  List<CreditCardStatement> _statements = [];
  List<CardLedgerEntry> _ledger = [];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  String _mode = 'current'; // current | last | past | annual | custom
  String _tab = 'recent'; // recent | statements
  int _pastIndex = 0;
  int _annualIndex = 0;
  DateTime? _from;
  DateTime? _to;
  int _recentCount = _step;
  int _periodCount = _step;
  // Rows in the list on screen, and a reveal waiting for the next frame:
  // more rows appear as the page is scrolled near its end.
  int _listTotal = 0;
  bool _revealQueued = false;

  void _nearEnd(bool scrolling) {
    final shown = _tab == 'recent' ? _recentCount : _periodCount;
    if (_revealQueued || shown >= _listTotal) return;
    _revealQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealQueued = false;
      if (!mounted) return;
      setState(() {
        if (_tab == 'recent') {
          _recentCount += _step;
        } else {
          _periodCount += _step;
        }
      });
    });
  }

  String get _accountId => widget.account['id'].toString();
  String get _currency => widget.account['currency_code']?.toString() ?? 'INR';
  String get _accountName => widget.account['name']?.toString() ?? 'Credit card';

  Map? get _details {
    final details = widget.account['credit_card_details'];
    return details is Map ? details : null;
  }

  int? get _closingDay => (_details?['statement_closing_day'] as num?)?.toInt();

  int? get _limitMinor {
    final value = _details?['credit_limit_minor'];
    return value is num ? value.toInt() : int.tryParse('${value ?? ''}');
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _statements.isEmpty && _ledger.isEmpty;
      _error = null;
    });
    try {
      var statements = await _service.loadStatements(_accountId);

      // The transactions drive everything on this page. If they cannot be
      // loaded the statements are still shown as stored.
      List<CardLedgerEntry> ledger = const [];
      try {
        ledger = await _service.loadCardLedger(_accountId);
      } catch (failure) {
        noteProblem('credit card statements: initState', failure);
        ledger = const [];
      }

      String? notice;
      if (ledger.isNotEmpty && widget.canManageStatements) {
        final result = await _keepStatementsCurrent(statements, ledger);
        if (result.changed) {
          statements = await _service.loadStatements(_accountId);
        }
        notice = result.notice;
      }

      if (!mounted) return;
      setState(() {
        _statements = statements;
        _ledger = ledger;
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
      } catch (failure) {
        noteProblem('credit card statements: keepStatementsCurrent', failure);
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
    } catch (failure) {
      noteProblem('credit card statements: keepStatementsCurrent', failure);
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

  // -- Derived values --------------------------------------------------------

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  CreditCardStatement? get _nextDue {
    final open = _statements
        .where((s) => s.status != StatementStatus.paid)
        .toList()
      ..sort((a, b) => a.dueDate.compareTo(b.dueDate));
    return open.isEmpty ? null : open.first;
  }

  /// Current balance from every recorded transaction (negative when owed).
  int get _balanceMinor {
    var balance = _openingBalanceOf(widget.account);
    for (final entry in _ledger) {
      balance += entry.deltaFor(_accountId);
    }
    return balance;
  }

  List<StatementPeriod> get _monthly =>
      buildMonthlyPeriods(_today, _closingDay, count: 24);

  List<StatementPeriod> get _annual => buildAnnualPeriods(_today);

  /// The dates being viewed in the statements section.
  StatementPeriod? get _period {
    final monthly = _monthly;
    switch (_mode) {
      case 'current':
        return monthly[0];
      case 'last':
        return monthly[1];
      case 'past':
        final index = 2 + _pastIndex;
        return index < monthly.length ? monthly[index] : null;
      case 'annual':
        final annual = _annual;
        return _annualIndex < annual.length ? annual[_annualIndex] : null;
      default:
        return StatementPeriod(
          label: 'Custom dates',
          start: _from ?? DateTime(2000),
          end: _to ?? _today,
        );
    }
  }

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// The saved statement for a monthly period, if one exists.
  CreditCardStatement? _storedFor(StatementPeriod period) {
    if (_mode == 'annual' || _mode == 'custom') return null;
    for (final statement in _statements) {
      if (_sameDay(statement.periodEnd, period.end) ||
          _sameDay(statement.statementDate, period.end)) {
        return statement;
      }
    }
    return null;
  }

  StatementFigures _figuresFor(DateTime start, DateTime end) {
    return computeStatementFigures(
      openingBalanceMinor: _openingBalanceOf(widget.account),
      entries: _ledger,
      cardAccountId: _accountId,
      periodStart: start,
      periodEnd: end,
    );
  }

  List<CardLedgerEntry> _entriesBetween(DateTime start, DateTime end) {
    return statementEntries(
      entries: _ledger,
      cardAccountId: _accountId,
      periodStart: start,
      periodEnd: end,
    );
  }

  void _setMode(String mode) {
    setState(() {
      _mode = mode;
      _periodCount = _step;
    });
  }

  Future<void> _pickDate({required bool from}) async {
    final today = _today;
    final picked = await showDatePicker(
      context: context,
      initialDate: (from ? _from : _to) ?? today,
      firstDate: DateTime(2000),
      lastDate: today,
    );
    if (picked == null) return;
    setState(() {
      if (from) {
        _from = picked;
      } else {
        _to = picked;
      }
      _mode = 'custom';
      _periodCount = _step;
    });
  }

  Future<void> _addTransaction() async {
    await widget.onAddTransaction();
    if (mounted) await _load();
  }

  Future<void> _editStatement(CreditCardStatement statement) async {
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

  Future<void> _deleteStatement(CreditCardStatement statement) async {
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
      await _load();
    } catch (error) {
      _toast('Could not delete statement: '
          '${CreditCardStatementService.describeError(error)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final period = _loading ? null : _period;
    final viewed = period == null ? null : _storedFor(period);
    return GradientBackdrop(
        child: Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: Text(_accountName,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          if (widget.canManageStatements)
            PopupMenuButton<String>(
              enabled: !_busy,
              onSelected: (value) {
                if (value == 'add') {
                  _addStatement();
                } else if (value == 'edit' && viewed != null) {
                  _editStatement(viewed);
                } else if (value == 'delete' && viewed != null) {
                  _deleteStatement(viewed);
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(
                    value: 'add', child: Text('Add a statement manually')),
                if (viewed != null)
                  const PopupMenuItem(
                      value: 'edit', child: Text('Edit the statement shown')),
                if (viewed != null && viewed.paidMinor == 0)
                  const PopupMenuItem(
                      value: 'delete',
                      child: Text('Delete the statement shown')),
              ],
            ),
        ],
      ),
      body: _buildBody(),
    ));
  }

  Widget _buildBody() {
    if (_loading) return const SkeletonPage(SkeletonLayout.cards);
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

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: RefreshIndicator(
          onRefresh: _load,
          child: LoadOnScroll(
            onNearEnd: _nearEnd,
            child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _buildOverview(),
              const SizedBox(height: 16),
              _tabSwitch(),
              const SizedBox(height: 16),
              if (_tab == 'recent')
                _buildEntryList(
                  title: 'Recent transactions',
                  all: _entriesBetween(DateTime(2000), DateTime(2200)),
                  count: _recentCount,
                  showAdd: true,
                )
              else
                ..._buildStatementsSection(),
            ],
          ),
          ),
        ),
      ),
    );
  }

  // -- Overview ----------------------------------------------------------------

  Widget _buildOverview() {
    final due = _nextDue;
    final limit = _limitMinor;
    final balance = _balanceMinor;
    final used = creditCardOutstandingMinor(balance);
    final available =
        limit == null ? null : creditCardAvailableMinor(limit, balance);
    final overpaid = creditCardCreditBalanceMinor(balance);
    final utilization = (limit != null && limit > 0) ? used / limit : null;
    final overdue = due?.status == StatementStatus.overdue;

    final dueText = due == null
        ? _formatMoney(0, _currency)
        : _formatMoney(due.remainingMinor, due.currencyCode);
    final over = (utilization ?? 0) > 1;

    Widget cell(String label, String value, {CrossAxisAlignment? align}) =>
        Expanded(
          child: Column(
            crossAxisAlignment: align ?? CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: const TextStyle(color: AppColors.inkSoft, fontSize: 12)),
              const SizedBox(height: 3),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: align == CrossAxisAlignment.end
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: Text(value,
                    style: const TextStyle(
                        color: AppColors.ink,
                        fontSize: 21,
                        fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        );

    final divider = Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Divider(height: 1, color: AppColors.violetSoft.withValues(alpha: 0.25)),
    );

    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(28),
        boxShadow: const [
          BoxShadow(
            color: Color(0x406366F1),
            blurRadius: 30,
            offset: Offset(0, 14),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.credit_card, color: AppColors.violet, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _accountName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: AppColors.ink,
                      fontSize: 14,
                      fontWeight: FontWeight.w600),
                ),
              ),
              if (overdue)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.negative,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: const Text('Overdue',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w700)),
                ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              cell('Amount due', dueText),
              const SizedBox(width: 12),
              cell('Due date', due == null ? '—' : _formatDate(due.dueDate),
                  align: CrossAxisAlignment.end),
            ],
          ),
          divider,
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              cell('Limit used', _formatMoney(used, _currency)),
              const SizedBox(width: 12),
              cell('Total limit',
                  limit == null ? 'Not set' : _formatMoney(limit, _currency),
                  align: CrossAxisAlignment.end),
            ],
          ),
          if (utilization != null) ...[
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: utilization > 1 ? 1 : utilization,
                minHeight: 12,
                backgroundColor: Colors.white.withValues(alpha: 0.75),
                color: over ? AppColors.negative : AppColors.violetSoft,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '${(utilization * 100).toStringAsFixed(0)}% used'
                  '${over ? ' — over the limit' : ''}',
                  style: const TextStyle(
                      color: AppColors.inkSoft,
                      fontSize: 12,
                      fontWeight: FontWeight.w600),
                ),
                Text(
                  available == null
                      ? ''
                      : 'Available ${_formatMoney(available, _currency)}',
                  style: const TextStyle(
                      color: AppColors.ink,
                      fontSize: 14,
                      fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ],
          if (overpaid > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Credit balance (overpaid): '
                '${_formatMoney(overpaid, _currency)}',
                style: const TextStyle(color: AppColors.inkSoft, fontSize: 12),
              ),
            ),
          if (due == null)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('No payment is due right now.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
            ),
        ],
      ),
    );
  }

  Widget _tabSwitch() {
    Widget tab(String value, String label) {
      final selected = _tab == value;
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          child: Tappable(
            borderRadius: BorderRadius.circular(99),
            onTap: () => setState(() => _tab = value),
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(vertical: 13),
              decoration: BoxDecoration(
                gradient: selected ? AppGradients.primary : null,
                borderRadius: BorderRadius.circular(99),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: selected ? Colors.white : AppColors.inkSoft,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(99),
        boxShadow: appCardShadow,
      ),
      child: Row(
        children: [
          tab('recent', 'Recent transactions'),
          tab('statements', 'Statements'),
        ],
      ),
    );
  }

  // -- Statements section --------------------------------------------------------

  List<Widget> _buildStatementsSection() {
    final period = _period;
    final widgets = <Widget>[
      _buildSelector(),
      const SizedBox(height: 12),
    ];
    if (period == null) {
      widgets.add(Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text('No earlier statements.',
              style: TextStyle(color: AppColors.inkSoft)),
        ),
      ));
      return widgets;
    }

    widgets.add(Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        'Statement period: ${_formatDate(period.start)} – '
        '${_formatDate(period.end)}',
        style: TextStyle(
            color: AppColors.ink,
            fontWeight: FontWeight.w700,
            fontSize: 13),
      ),
    ));

    final stored = _storedFor(period);
    final end = period.end.isAfter(_today) ? _today : period.end;
    if (stored != null) {
      widgets.add(_buildStatementCard(stored));
    } else {
      final inProgress = period.end.isAfter(_today);
      widgets.add(_buildFiguresCard(
        _mode == 'annual'
            ? period.label
            : (inProgress ? 'In progress' : 'Statement summary'),
        inProgress
            ? 'Open until ${_formatDate(period.end)}. Figures are up to today.'
            : (_mode == 'custom' || _mode == 'annual'
                ? 'Worked out from your transactions.'
                : 'Worked out from your transactions. No saved statement for '
                    'these dates.'),
        _figuresFor(period.start, end),
      ));
    }

    if (_mode == 'annual') widgets.add(_buildAnnualBreakdown(period));

    widgets.add(const SizedBox(height: 12));
    widgets.add(_buildEntryList(
      title: 'Transactions in this period',
      all: _entriesBetween(period.start, period.end),
      count: _periodCount,
    ));
    return widgets;
  }

  Widget _buildSelector() {
    Widget chip(String label, String mode) => ChoiceChip(
          label: Text(label),
          selected: _mode == mode,
          onSelected: (_) => _setMode(mode),
        );

    final monthly = _monthly;
    final past = monthly.length > 2 ? monthly.sublist(2) : <StatementPeriod>[];
    final annual = _annual;

    Widget? extra;
    if (_mode == 'past') {
      extra = SizedBox(
        width: 320,
        child: InputDecorator(
          decoration: const InputDecoration(
            labelText: 'Month',
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              isExpanded: true,
              value: _pastIndex < past.length ? _pastIndex : 0,
              items: [
                for (var i = 0; i < past.length; i++)
                  DropdownMenuItem(
                    value: i,
                    child: Text('${past[i].label}  '
                        '(${_formatDate(past[i].start)} – '
                        '${_formatDate(past[i].end)})'),
                  ),
              ],
              onChanged: (value) => setState(() {
                _pastIndex = value ?? 0;
                _periodCount = _step;
              }),
            ),
          ),
        ),
      );
    } else if (_mode == 'annual') {
      extra = SizedBox(
        width: 320,
        child: InputDecorator(
          decoration: const InputDecoration(
            labelText: 'Year',
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              isExpanded: true,
              value: _annualIndex < annual.length ? _annualIndex : 0,
              items: [
                for (var i = 0; i < annual.length; i++)
                  DropdownMenuItem(value: i, child: Text(annual[i].label)),
              ],
              onChanged: (value) => setState(() {
                _annualIndex = value ?? 0;
                _periodCount = _step;
              }),
            ),
          ),
        ),
      );
    } else if (_mode == 'custom') {
      extra = Wrap(
        spacing: 12,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: () => _pickDate(from: true),
            icon: const Icon(Icons.calendar_today_outlined, size: 16),
            label: Text(_from == null ? 'From date' : _formatDate(_from!)),
          ),
          OutlinedButton.icon(
            onPressed: () => _pickDate(from: false),
            icon: const Icon(Icons.calendar_today_outlined, size: 16),
            label: Text(_to == null ? 'To date' : _formatDate(_to!)),
          ),
        ],
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                chip('This month', 'current'),
                chip('Last month', 'last'),
                chip('Past months', 'past'),
                chip('Annual', 'annual'),
                chip('Custom', 'custom'),
              ],
            ),
            if (extra != null) ...[
              const SizedBox(height: 10),
              extra,
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAnnualBreakdown(StatementPeriod period) {
    final rows = <Widget>[];
    var month = DateTime(period.start.year, period.start.month, 1);
    while (!month.isAfter(period.end) && !month.isAfter(_today)) {
      final monthEnd = DateTime(month.year, month.month + 1, 0);
      final figures = _figuresFor(month, monthEnd);
      rows.add(_MetricRow(
        DateFormat('MMM yyyy').format(month),
        'Spent ${_formatMoney(figures.purchasesMinor, _currency)} · '
            'Paid ${_formatMoney(figures.paymentsMinor, _currency)}',
      ));
      month = DateTime(month.year, month.month + 1, 1);
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Month by month',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              const SizedBox(height: 8),
              ...rows,
            ],
          ),
        ),
      ),
    );
  }

  // -- Cards ---------------------------------------------------------------------

  Widget _buildStatementCard(CreditCardStatement statement) {
    final currency = statement.currencyCode;
    final figures = _figuresFor(statement.periodStart, statement.periodEnd);
    final minimumOnly = statement.minimumPaid &&
        statement.remainingMinor > 0 &&
        statement.status != StatementStatus.paid;
    final isNext = statement.id == _nextDue?.id;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isNext)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  'Next payment due ${_formatDate(statement.dueDate)}',
                  style: TextStyle(
                      color: AppColors.inkSoft,
                      fontSize: 12,
                      fontWeight: FontWeight.w700),
                ),
              ),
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
                statement.minimumPaid ? 'Minimum paid' : 'Minimum not paid',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: statement.minimumPaid
                      ? AppColors.positive
                      : AppColors.inkSoft,
                ),
              ),
            ),
            _MetricRow(
                'Amount paid', _formatMoney(statement.paidMinor, currency)),
            _MetricRow(
                'Remaining', _formatMoney(statement.remainingMinor, currency)),
            const Divider(height: 20),
            _MetricRow('Payment due date', _formatDate(statement.dueDate)),
            _MetricRow('Statement date', _formatDate(statement.statementDate)),
            if (statement.lastPaymentDate != null)
              _MetricRow('Last payment recorded',
                  _formatDate(statement.lastPaymentDate!)),
            const Divider(height: 20),
            _MetricRow(
                'Previous balance',
                _formatMoney(
                    figures.previousOwedMinor < 0 ? 0 : figures.previousOwedMinor,
                    currency)),
            _MetricRow('Purchases and charges',
                _formatMoney(figures.purchasesMinor, currency)),
            if (figures.transfersOutMinor > 0)
              _MetricRow('EMI principal and transfers out',
                  _formatMoney(figures.transfersOutMinor, currency)),
            _MetricRow('Refunds and credits',
                _formatMoney(figures.creditsMinor, currency)),
            _MetricRow('Payments received',
                _formatMoney(figures.paymentsMinor, currency)),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: statement.paidFraction,
                minHeight: 8,
                backgroundColor: AppColors.outline,
                color: _statusColor(statement.status),
              ),
            ),
            if (minimumOnly)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  'The minimum due is paid, but the full statement balance '
                  'is not.',
                  style: TextStyle(
                      color: Colors.orange.shade900,
                      fontWeight: FontWeight.w700,
                      fontSize: 12),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                'Figures come from your transactions and update by '
                'themselves. Payments to the card are matched automatically.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 11),
              ),
            ),
            if (statement.notes != null && statement.notes!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(statement.notes!,
                    style: TextStyle(color: AppColors.inkSoft)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFiguresCard(
      String title, String subtitle, StatementFigures figures) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style:
                    const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            Text(subtitle,
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
            const SizedBox(height: 10),
            _MetricRow('Purchases and charges',
                _formatMoney(figures.purchasesMinor, _currency)),
            if (figures.transfersOutMinor > 0)
              _MetricRow('EMI principal and transfers out',
                  _formatMoney(figures.transfersOutMinor, _currency)),
            _MetricRow('Refunds and credits',
                _formatMoney(figures.creditsMinor, _currency)),
            _MetricRow('Payments received',
                _formatMoney(figures.paymentsMinor, _currency)),
          ],
        ),
      ),
    );
  }

  Widget _buildEntryList({
    required String title,
    required List<CardLedgerEntry> all,
    required int count,
    bool showAdd = false,
  }) {
    _listTotal = all.length;
    final shown = all.take(count).toList();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(title,
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, fontSize: 15)),
                ),
                if (showAdd && widget.role != 'viewer')
                  TextButton.icon(
                    onPressed: _busy ? null : _addTransaction,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add transaction'),
                  ),
              ],
            ),
            Text(
              all.isEmpty
                  ? 'No transactions found.'
                  : 'Showing ${shown.length} of ${all.length}',
              style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
            ),
            const Divider(height: 20),
            for (final entry in shown) _buildEntryRow(entry),
            if (all.length > shown.length)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'More appear as you scroll.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEntryRow(CardLedgerEntry entry) {
    final delta = entry.deltaFor(_accountId);
    final isCharge = delta < 0;
    final isTransfer = entry.type == 'transfer';
    final title = isTransfer
        ? (delta > 0 ? 'Payment received' : 'Transfer out')
        : ((entry.category != null && entry.category!.isNotEmpty)
            ? entry.category!
            : (isCharge ? 'Purchase' : 'Refund / credit'));
    String? other;
    if (isTransfer) {
      final id = delta > 0 ? entry.accountId : entry.transferAccountId;
      final name = id == null ? null : widget.accountNamesById[id];
      if (name != null) other = delta > 0 ? 'from $name' : 'to $name';
    }
    final detail = <String>[
      _formatDate(entry.date),
      if (other != null) other,
      if (entry.description != null && entry.description!.isNotEmpty)
        entry.description!,
    ].join(' · ');
    final color = isCharge ? Colors.red.shade400 : AppColors.positive;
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
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(detail,
                    style:
                        TextStyle(color: AppColors.inkSoft, fontSize: 12)),
              ],
            ),
          ),
          Text(
            '${isCharge ? '' : '−'}${_formatMoney(delta.abs(), _currency)}',
            style: TextStyle(fontWeight: FontWeight.w700, color: color),
          ),
        ],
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
            style: TextStyle(fontSize: 11, color: AppColors.inkSoft),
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
                    style: TextStyle(color: AppColors.negative, fontSize: 12),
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
