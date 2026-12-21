// One account's own page: its balance and this month on top, a few one-tap
// actions, what is coming up from it, then its entries (newest first, older
// ones loading as you scroll). Bank, cash, wallet, credit card and other
// accounts open here; loans and investments have pages of their own.

import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/account_rules.dart';
import '../models/credit_card_math.dart';
import '../models/credit_card_statement.dart';
import '../services/credit_card_statement_service.dart';
import '../models/money_format.dart';
import '../models/reminders.dart';
import '../services/report_export.dart';
import '../theme/app_theme.dart';
import '../widgets/load_on_scroll.dart';
import 'transaction_details_screen.dart';

/// What the page asks the rest of the app to do.
class AccountActions {
  const AccountActions({
    required this.addEntry,
    this.edit,
    this.statements,
    this.manageCard,
  });

  /// Opens the entry form: [type] 'expense', 'income' or 'transfer', from
  /// [accountId], to [targetId], for [amountMinor], with [notice] on top.
  final Future<void> Function({
    required String type,
    String? accountId,
    String? targetId,
    int? amountMinor,
    String? notice,
  }) addEntry;
  final Future<void> Function()? edit;
  final Future<void> Function()? statements;
  final Future<void> Function()? manageCard;
}

class AccountScreen extends StatefulWidget {
  const AccountScreen({
    super.key,
    required this.account,
    required this.accounts,
    required this.householdId,
    required this.role,
    required this.upcoming,
    required this.actions,
  });

  final Map<String, dynamic> account;
  final List<Map<String, dynamic>> accounts;
  final String householdId;
  final String role;
  final List<Reminder> upcoming;
  final AccountActions actions;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  static const _pageSize = 50;
  final _client = Supabase.instance.client;
  final _search = TextEditingController();
  final List<Map<String, dynamic>> _rows = [];
  final Set<String> _reversed = {};
  late Map<String, dynamic> _account = widget.account;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  bool _busy = false;
  String? _error;
  String _query = '';
  int _monthIn = 0;
  int _monthOut = 0;
  int _monthCount = 0;

  /// A card's recent bills, newest first.
  List<CreditCardStatement> _bills = const [];

  Future<void> _loadBills() async {
    if (_type != 'credit_card') return;
    try {
      final all = await CreditCardStatementService().loadStatements(_id);
      all.sort((a, b) => b.statementDate.compareTo(a.statementDate));
      if (mounted) setState(() => _bills = all.take(4).toList());
    } catch (_) {
      // Bills are a nicety; the page works without them.
    }
  }

  Widget _billsCard() {
    if (_bills.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: SoftCard(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text('Bills',
                      style:
                          TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                ),
                if (widget.actions.statements != null)
                  TextButton(
                    onPressed: () => _refreshAfter(widget.actions.statements!),
                    child: const Text('All bills'),
                  ),
              ],
            ),
            for (final b in _bills)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${DateFormat('MMMM').format(b.statementDate)} bill',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600)),
                          Text(
                            b.status == StatementStatus.paid
                                ? 'Paid${b.lastPaymentDate == null ? '' : ' ${DateFormat('d MMM').format(b.lastPaymentDate!)}'}'
                                : 'Pay by ${DateFormat('d MMM').format(b.dueDate)}'
                                    '${b.paidMinor > 0 ? ' · ${_money(b.paidMinor)} paid' : ''}',
                            style: TextStyle(
                                color: b.status == StatementStatus.overdue
                                    ? AppColors.negative
                                    : AppColors.inkSoft,
                                fontSize: 12.5),
                          ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(_money(b.totalMinor),
                            style:
                                const TextStyle(fontWeight: FontWeight.w700)),
                        Text(
                          switch (b.status) {
                            StatementStatus.paid => 'Paid',
                            StatementStatus.partiallyPaid =>
                              '${_money(b.remainingMinor)} left',
                            StatementStatus.overdue => 'Late',
                            StatementStatus.unpaid => 'Not paid',
                          },
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: switch (b.status) {
                              StatementStatus.paid => AppColors.positive,
                              StatementStatus.overdue => AppColors.negative,
                              _ => const Color(0xFFB45309),
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// A card paid in full here: its bill reminder no longer applies.
  bool _paidOff = false;

  String get _id => _account['id'].toString();
  String get _type => accountTypeOf(_account);
  String get _currency => _account['currency_code']?.toString() ?? 'INR';
  bool get _canWrite => const ['owner', 'admin', 'member'].contains(widget.role);
  int get _balance => (_account['current_balance_minor'] as num?)?.toInt() ?? 0;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
    _loadMonth();
    _loadBills();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _money(int minor) {
    try {
      return moneyFormat(_currency, decimalDigits: 0).format(minor / 100);
    } catch (_) {
      return '$_currency ${(minor / 100).toStringAsFixed(0)}';
    }
  }

  String _name(String? id) {
    if (id == null) return '';
    for (final a in widget.accounts) {
      if (a['id']?.toString() == id) return a['name']?.toString() ?? '';
    }
    return '';
  }

  Map<String, dynamic>? _accountById(String? id) {
    for (final a in widget.accounts) {
      if (a['id']?.toString() == id) return a;
    }
    return null;
  }

  Future<void> _load({bool reset = false}) async {
    if (_loadingMore) return;
    setState(() {
      if (reset) {
        _loading = true;
      } else {
        _loadingMore = true;
      }
      _error = null;
    });
    final offset = reset ? 0 : _rows.length;
    try {
      final results = await Future.wait<List<Map<String, dynamic>>>([
        _client
            .from('transactions')
            .select('id, transaction_type, account_id, transfer_account_id, '
                'amount_minor, currency_code, category_name, description, '
                'transaction_date, created_by, created_at, reversal_of_id, '
                'reversal_reason, bill_id')
            .eq('household_id', widget.householdId)
            .or('account_id.eq.$_id,transfer_account_id.eq.$_id')
            .order('transaction_date', ascending: false)
            .order('created_at', ascending: false)
            .range(offset, offset + _pageSize - 1),
        if (reset)
          _client
              .from('transactions')
              .select('reversal_of_id')
              .eq('household_id', widget.householdId)
              .or('account_id.eq.$_id,transfer_account_id.eq.$_id')
              .not('reversal_of_id', 'is', null),
      ]);
      if (!mounted) return;
      final page = results[0];
      setState(() {
        if (reset) {
          _rows.clear();
          _reversed
            ..clear()
            ..addAll(results[1]
                .map((r) => r['reversal_of_id']?.toString())
                .whereType<String>());
        }
        _rows.addAll(page);
        _hasMore = page.length == _pageSize;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  /// This month's money in and out of this account, transfers included.
  Future<void> _loadMonth() async {
    final now = DateTime.now();
    final start = DateFormat('yyyy-MM-dd').format(DateTime(now.year, now.month));
    try {
      final rows = await _client
          .from('transactions')
          .select('id, transaction_type, account_id, transfer_account_id, '
              'amount_minor, reversal_of_id')
          .eq('household_id', widget.householdId)
          .or('account_id.eq.$_id,transfer_account_id.eq.$_id')
          .gte('transaction_date', start);
      final reversedIds = {
        for (final r in rows)
          if (r['reversal_of_id'] != null) r['reversal_of_id'].toString(),
      };
      var moneyIn = 0, moneyOut = 0, count = 0;
      for (final r in rows) {
        if (r['reversal_of_id'] != null ||
            reversedIds.contains(r['id']?.toString())) {
          continue;
        }
        final amount = (r['amount_minor'] as num?)?.toInt() ?? 0;
        final type = r['transaction_type']?.toString();
        final into = type == 'income' ||
            (type == 'transfer' && r['transfer_account_id']?.toString() == _id);
        if (into) {
          moneyIn += amount;
        } else {
          moneyOut += amount;
        }
        count++;
      }
      if (!mounted) return;
      setState(() {
        _monthIn = moneyIn;
        _monthOut = moneyOut;
        _monthCount = count;
      });
    } catch (_) {
      // The month's figures are a nicety; the page works without them.
    }
  }

  Future<void> _refreshAfter(Future<void> Function() action) async {
    await action();
    if (!mounted) return;
    // The balance may have changed: read it again (balances live in the
    // account_balances view, not the accounts table).
    try {
      final row = await _client
          .from('account_balances')
          .select('current_balance_minor')
          .eq('id', _id)
          .maybeSingle();
      if (row != null && mounted) {
        setState(() => _account = {
              ..._account,
              'current_balance_minor': row['current_balance_minor'],
            });
      }
    } catch (_) {}
    _paidOff = _type == 'credit_card' && _balance >= 0;
    await Future.wait([_load(reset: true), _loadMonth(), _loadBills()]);
  }

  // ---------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------

  /// A card's bill: a transfer from a bank into the card for what is owed.
  Future<void> _payBill() async {
    final owed = _balance < 0 ? -_balance : 0;
    await _refreshAfter(() => widget.actions.addEntry(
          type: 'transfer',
          targetId: _id,
          amountMinor: owed > 0 ? owed : null,
          notice: 'Paying ${_account['name']}: a transfer from a bank. What '
              'you bought was counted when you used the card.',
        ));
  }

  /// Cash: type what is in hand; any difference becomes one entry.
  Future<void> _countCash() async {
    final controller = TextEditingController();
    // Count by notes: how many of each, and coins as an amount.
    const notes = [500, 200, 100, 50, 20, 10];
    final counts = {for (final n in notes) n: TextEditingController()};
    final coins = TextEditingController();
    var byNotes = false;
    void fromNotes() {
      var total = 0;
      for (final n in notes) {
        total += n * (int.tryParse(counts[n]!.text.trim()) ?? 0);
      }
      final c = double.tryParse(coins.text.trim()) ?? 0;
      final value = total + c;
      controller.text = value == value.roundToDouble()
          ? value.toStringAsFixed(0)
          : value.toStringAsFixed(2);
    }
    final counted = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(builder: (context, setSheet) {
        final typed = double.tryParse(controller.text.replaceAll(',', ''));
        final typedMinor = typed == null ? null : (typed * 100).round();
        final diff = typedMinor == null ? null : typedMinor - _balance;
        return Padding(
          padding: EdgeInsets.fromLTRB(
              20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
          child: SingleChildScrollView(
           child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Count cash',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              Text('${_account['name']} · the app shows ${_money(_balance)}',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 13)),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 32, fontWeight: FontWeight.w800),
                decoration: InputDecoration(
                  hintText: '0',
                  prefixText: '${currencySymbol(_currency).trim()} ',
                  labelText: 'Cash in hand now',
                ),
                onChanged: (_) => setSheet(() {}),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setSheet(() => byNotes = !byNotes),
                  icon: Icon(byNotes ? Icons.expand_less : Icons.grid_view,
                      size: 18),
                  label: Text(byNotes ? 'Hide notes' : 'Count by notes'),
                ),
              ),
              if (byNotes)
                GridView.count(
                  crossAxisCount: 3,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 2.4,
                  children: [
                    for (final n in notes)
                      TextField(
                        controller: counts[n],
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: '₹$n ×',
                          isDense: true,
                        ),
                        onChanged: (_) => setSheet(fromNotes),
                      ),
                    TextField(
                      controller: coins,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      decoration: const InputDecoration(
                          labelText: 'Coins ₹', isDense: true),
                      onChanged: (_) => setSheet(fromNotes),
                    ),
                  ],
                ),
              const SizedBox(height: 12),
              if (diff != null)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: diff == 0
                        ? AppColors.positive.withValues(alpha: 0.08)
                        : const Color(0xFFFEF3C7),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    diff == 0
                        ? 'It matches. Nothing to record.'
                        : diff < 0
                            ? '${_money(-diff)} less than the app shows. '
                                'Saving adds one entry, Cash difference '
                                '${_money(-diff)}, dated today.'
                            : '${_money(diff)} more than the app shows. '
                                'Saving adds ${_money(diff)} as income, '
                                'Cash difference, dated today.',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              const SizedBox(height: 12),
              FilledButton(
                style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(50)),
                onPressed: typedMinor == null || typedMinor < 0
                    ? null
                    : () => Navigator.pop(context, typedMinor),
                child: const Text('Save count'),
              ),
            ],
           ),
          ),
        );
      }),
    );
    controller.dispose();
    for (final c in counts.values) {
      c.dispose();
    }
    coins.dispose();
    if (counted == null || !mounted) return;
    final diff = counted - _balance;
    if (diff == 0) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('It matches.')));
      return;
    }
    setState(() => _busy = true);
    try {
      await _refreshAfter(() async {
        await _client.from('transactions').insert({
          'household_id': widget.householdId,
          'transaction_type': diff < 0 ? 'expense' : 'income',
          'account_id': _id,
          'amount_minor': diff.abs(),
          'currency_code': _currency,
          'category_name': 'Miscellaneous',
          'description': 'Cash difference (counted ${_money(counted)})',
          'transaction_date': DateFormat('yyyy-MM-dd').format(DateTime.now()),
          'created_by': _client.auth.currentUser!.id,
        });
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Counted. The balance now matches.')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save the count: $error')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _download() async {
    setState(() => _busy = true);
    try {
      while (_hasMore && mounted) {
        final before = _rows.length;
        await _load();
        if (_error != null || _rows.length == before) break;
      }
      final table = <List<Object?>>[
        ['Date', 'Type', 'Status', 'Category', 'Description', 'From account',
          'To account', 'Amount', 'Currency'],
        for (final r in _rows)
          [
            r['transaction_date'],
            r['transaction_type'],
            r['reversal_of_id'] != null
                ? 'Reversal'
                : _reversed.contains(r['id']?.toString())
                    ? 'Reversed'
                    : 'Active',
            r['category_name'],
            r['description'],
            _name(r['account_id']?.toString()),
            _name(r['transfer_account_id']?.toString()),
            (((r['amount_minor'] as num?)?.toInt() ?? 0) / 100)
                .toStringAsFixed(2),
            r['currency_code'],
          ],
      ];
      final name =
          '${_account['name'] ?? 'Account'} ${DateFormat('d MMM yyyy').format(DateTime.now())}'
              .replaceAll(RegExp(r'[^A-Za-z0-9 ._-]'), '');
      final ok = await saveExport(
          name: name, bytes: csvBytes(table), extension: 'csv', mime: 'text/csv');
      if (ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Saved ${_rows.length} entries.')));
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not download: $error')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------------------
  // Building blocks
  // ---------------------------------------------------------------------

  Widget _hero() {
    final cardDetails = _account['credit_card_details'] is Map
        ? Map<String, dynamic>.from(_account['credit_card_details'] as Map)
        : null;
    final List<Widget> top;
    if (_type == 'credit_card') {
      final owed = _balance < 0 ? -_balance : 0;
      final credit = _balance > 0 ? _balance : 0;
      final limit = (cardDetails?['credit_limit_minor'] as num?)?.toInt();
      final dueDay = (cardDetails?['payment_due_day'] as num?)?.toInt();
      final closeDay = (cardDetails?['statement_closing_day'] as num?)?.toInt();
      final used = limit == null || limit <= 0 ? null : owed / limit;
      final bill = _cardBillReminder;
      top = [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(credit > 0 ? 'In credit' : 'You owe',
                      style: TextStyle(color: AppColors.inkSoft, fontSize: 13)),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(_money(credit > 0 ? credit : owed),
                        style: TextStyle(
                            fontSize: 32,
                            fontWeight: FontWeight.w800,
                            color: credit > 0
                                ? AppColors.positive
                                : owed > 0
                                    ? AppColors.negative
                                    : AppColors.ink)),
                  ),
                ],
              ),
            ),
            if (bill != null && owed > 0)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: bill.isOverdue
                      ? const Color(0xFFFEE2E2)
                      : const Color(0xFFFEF3C7),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                    bill.isOverdue
                        ? 'Overdue'
                        : bill.daysUntil == 0
                            ? 'Due today'
                            : 'Due in ${bill.daysUntil} day${bill.daysUntil == 1 ? '' : 's'}',
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: bill.isOverdue
                            ? AppColors.negative
                            : const Color(0xFFB45309))),
              ),
          ],
        ),
        if (used != null) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text('Limit used ${(used * 100).toStringAsFixed(0)}%',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
              ),
              Text(
                  '${_money(creditCardAvailableMinor(limit!, _balance))} '
                  'available of ${_money(limit)}',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              // Only the bar is capped; the figure above is not.
              value: used.clamp(0.0, 1.0),
              minHeight: 8,
              color: used > 1
                  ? AppColors.negative
                  : used >= 0.8
                      ? const Color(0xFFB45309)
                      : AppColors.violet,
              backgroundColor: Colors.white.withValues(alpha: 0.8),
            ),
          ),
        ],
        if (dueDay != null || closeDay != null) ...[
          const SizedBox(height: 8),
          Text(
            [
              if (closeDay != null) 'Bill closes on the ${_ordinal(closeDay)}',
              if (dueDay != null) 'pay by the ${_ordinal(dueDay)}',
            ].join(', '),
            style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
          ),
        ],
      ];
    } else {
      final counted = _lastCounted;
      top = [
        Text(_type == 'cash' ? 'In hand' : 'Balance',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 13)),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(_money(_balance),
              style: TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.w800,
                  color: _balance < 0 ? AppColors.negative : AppColors.ink)),
        ),
        if (_type == 'cash')
          Row(
            children: [
              Text(
                  counted == null
                      ? 'Not counted yet · '
                      : 'Counted on ${DateFormat('d MMM').format(counted)} · ',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
              if (_canWrite)
                InkWell(
                  onTap: _busy ? null : _countCash,
                  child: Text(counted == null ? 'Count now' : 'Count again',
                      style: const TextStyle(
                          color: AppColors.violet,
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5)),
                ),
            ],
          ),
      ];
    }
    Widget figure(String label, String value, Color color) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value,
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                        color: color)),
              ),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...top,
          const SizedBox(height: 14),
          if (_type == 'credit_card' && _bills.isNotEmpty)
            Row(
              children: [
                figure(
                    'Bill (closed ${DateFormat('d MMM').format(_bills.first.statementDate)})',
                    _money(_bills.first.totalMinor),
                    AppColors.ink),
                figure(
                    'Pay by',
                    DateFormat('d MMM').format(_bills.first.dueDate),
                    AppColors.ink),
                figure('Since the bill', _money(_spentSinceBill),
                    AppColors.ink),
              ],
            )
          else
            Row(
              children: [
                figure(
                    _type == 'credit_card'
                        ? 'Paid in this month'
                        : _type == 'cash' || _type == 'wallet'
                            ? 'Added this month'
                            : 'In this month',
                    _money(_monthIn),
                    AppColors.positive),
                figure(
                    _type == 'credit_card' || _type == 'cash' || _type == 'wallet'
                        ? 'Spent this month'
                        : 'Out this month',
                    _money(_monthOut),
                    AppColors.pinkText),
                figure('Entries', '$_monthCount', AppColors.ink),
              ],
            ),
        ],
      ),
    );
  }

  String get _cardCycleNote {
    final details = _account['credit_card_details'] is Map
        ? Map<String, dynamic>.from(_account['credit_card_details'] as Map)
        : null;
    final close = (details?['statement_closing_day'] as num?)?.toInt();
    final due = (details?['payment_due_day'] as num?)?.toInt();
    return [
      if (close != null && due != null)
        'Bill closes on the ${_ordinal(close)}, payment due on the ${_ordinal(due)}.',
      'Paying it from a bank is a transfer, not spending.',
    ].join(' ');
  }

  /// The card's next bill from Coming up.
  Reminder? get _cardBillReminder {
    for (final r in widget.upcoming) {
      if (r.kind == ReminderKind.cardBill && r.accountIds.contains(_id)) {
        return r;
      }
    }
    return null;
  }

  /// Spent on the card since its latest bill closed (from loaded entries).
  int get _spentSinceBill {
    if (_bills.isEmpty) return 0;
    final closed = _bills.first.statementDate;
    var total = 0;
    for (final r in _rows) {
      final date = DateTime.tryParse(r['transaction_date']?.toString() ?? '');
      if (date == null || !date.isAfter(closed)) continue;
      if (r['transaction_type'] != 'expense' || r['reversal_of_id'] != null) {
        continue;
      }
      if (_reversed.contains(r['id']?.toString())) continue;
      total += (r['amount_minor'] as num?)?.toInt() ?? 0;
    }
    return total;
  }

  /// When cash was last counted: the newest "Cash difference" entry.
  DateTime? get _lastCounted {
    for (final r in _rows) {
      if ((r['description'] ?? '').toString().startsWith('Cash difference')) {
        return DateTime.tryParse(r['transaction_date']?.toString() ?? '');
      }
    }
    return null;
  }

  String _ordinal(int day) {
    if (day >= 11 && day <= 13) return '${day}th';
    return switch (day % 10) {
      1 => '${day}st',
      2 => '${day}nd',
      3 => '${day}rd',
      _ => '${day}th',
    };
  }

  Widget _buttons() {
    final buttons = <(IconData, String, VoidCallback?, bool)>[
      if (_type == 'credit_card') ...[
        (Icons.account_balance_outlined, 'Pay bill', _payBill, true),
        (
          Icons.add,
          'Add spend',
          () => _refreshAfter(
              () => widget.actions.addEntry(type: 'expense', accountId: _id)),
          false
        ),
        if (widget.actions.statements != null)
          (
            Icons.receipt_long_outlined,
            'Statements',
            () => _refreshAfter(widget.actions.statements!),
            false
          ),
      ] else if (_type == 'cash' || _type == 'wallet') ...[
        (
          Icons.add,
          _type == 'cash' ? 'Spent cash' : 'Spent',
          () => _refreshAfter(
              () => widget.actions.addEntry(type: 'expense', accountId: _id)),
          true
        ),
        if (_type == 'cash')
          (Icons.payments_outlined, 'Count cash', _countCash, false)
        else
          (
            Icons.swap_horiz_rounded,
            'Top up',
            () => _refreshAfter(() =>
                widget.actions.addEntry(type: 'transfer', targetId: _id)),
            false
          ),
      ] else ...[
        (
          Icons.add,
          'Add entry',
          () => _refreshAfter(
              () => widget.actions.addEntry(type: 'expense', accountId: _id)),
          true
        ),
        (
          Icons.swap_horiz_rounded,
          'Transfer',
          () => _refreshAfter(
              () => widget.actions.addEntry(type: 'transfer', accountId: _id)),
          false
        ),
        if (widget.actions.statements != null)
          (
            Icons.document_scanner_outlined,
            'Statement',
            () => _refreshAfter(widget.actions.statements!),
            false
          ),
      ],
    ];
    return Row(
      children: [
        for (var i = 0; i < buttons.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: buttons[i].$4
                ? FilledButton.icon(
                    onPressed: _busy ? null : buttons[i].$3,
                    icon: Icon(buttons[i].$1, size: 17),
                    label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(buttons[i].$2, maxLines: 1)),
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(46),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14))),
                  )
                : OutlinedButton.icon(
                    onPressed: _busy ? null : buttons[i].$3,
                    icon: Icon(buttons[i].$1, size: 17),
                    label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(buttons[i].$2, maxLines: 1)),
                    style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(46),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        foregroundColor: AppColors.ink,
                        backgroundColor: Colors.white,
                        side: const BorderSide(color: AppColors.outline),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14))),
                  ),
          ),
        ],
      ],
    );
  }

  Widget _comingUp() {
    final items = [
      for (final r in widget.upcoming)
        if (r.accountIds.contains(_id) &&
            !(_paidOff && r.kind == ReminderKind.cardBill))
          r,
    ].take(4).toList();
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: SoftCard(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Coming up from this account',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            for (final r in items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(r.title,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600)),
                          Text(DateFormat('EEE d MMM').format(r.date),
                              style: TextStyle(
                                  color: r.isOverdue
                                      ? AppColors.negative
                                      : AppColors.inkSoft,
                                  fontSize: 12.5)),
                        ],
                      ),
                    ),
                    Text(_money(r.amountMinor),
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<Map<String, dynamic>> get _visibleRows {
    final q = _query.trim().toLowerCase();
    return [
      for (final r in _rows)
        if (q.isEmpty ||
            [
              r['description'],
              r['category_name'],
              _name(r['account_id']?.toString()),
              _name(r['transfer_account_id']?.toString()),
              (((r['amount_minor'] as num?)?.toInt() ?? 0) / 100)
                  .toStringAsFixed(0),
            ].whereType<Object>().join(' ').toLowerCase().contains(q))
          r,
    ];
  }

  Widget _entries() {
    final rows = _visibleRows;
    if (_loading && _rows.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          _query.isEmpty ? 'No entries yet.' : 'Nothing matches.',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppColors.inkSoft),
        ),
      );
    }
    // Each day's net for this account: what came in less what went out,
    // leaving reversed entries and reversals out.
    final dayTotal = <String, int>{};
    String dayOf(Map<String, dynamic> r) {
      final date = DateTime.tryParse(r['transaction_date']?.toString() ?? '');
      if (date == null) return '';
      final today = DateTime.now();
      final label = DateFormat('EEE d MMM').format(date);
      return date.year == today.year &&
              date.month == today.month &&
              date.day == today.day
          ? 'Today, $label'
          : label;
    }

    for (final r in rows) {
      if (r['reversal_of_id'] != null || _reversed.contains(r['id']?.toString())) {
        continue;
      }
      final type = r['transaction_type']?.toString() ?? '';
      final into = type == 'income' ||
          (type == 'transfer' && r['transfer_account_id']?.toString() == _id);
      final amount = (r['amount_minor'] as num?)?.toInt() ?? 0;
      dayTotal[dayOf(r)] = (dayTotal[dayOf(r)] ?? 0) + (into ? amount : -amount);
    }
    final children = <Widget>[];
    String? day;
    for (final r in rows) {
      final label = dayOf(r);
      if (label != day) {
        final total = dayTotal[label] ?? 0;
        if (day != null) {
          children.add(const Divider(height: 1, color: AppColors.outline));
        }
        day = label;
        children.add(Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 2),
          child: Row(
            children: [
              Expanded(
                child: Text(label,
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, fontSize: 13)),
              ),
              Text(
                  total == 0
                      ? ''
                      : '${total > 0 ? '+' : '−'}${_money(total.abs())}',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
            ],
          ),
        ));
      }
      children.add(_entryRow(r));
    }
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 6, 4, 0),
            child: Text('Entries',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          ),
          ...children,
        ],
      ),
    );
  }

  Widget _entryRow(Map<String, dynamic> r) {
    final type = r['transaction_type']?.toString() ?? '';
    final isReversal = r['reversal_of_id'] != null;
    final reversed = _reversed.contains(r['id']?.toString());
    final amount = (r['amount_minor'] as num?)?.toInt() ?? 0;
    final fromId = r['account_id']?.toString();
    final toId = r['transfer_account_id']?.toString();
    final into = type == 'income' || (type == 'transfer' && toId == _id);
    final description = (r['description'] ?? '').toString().trim();
    final category = (r['category_name'] ?? '').toString();
    final title = type == 'transfer'
        ? transferLabel(accountTypeOf(_accountById(fromId) ?? const {}),
            accountTypeOf(_accountById(toId) ?? const {}))
        : description.isNotEmpty
            ? description
            : category.isNotEmpty
                ? category
                : 'Entry';
    final subtitle = type == 'transfer'
        ? '${_name(fromId)} → ${_name(toId)}'
        : category;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () async {
        await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => TransactionDetailsScreen(
            transaction: r,
            accountName: _name(fromId),
            transferAccountName: toId == null ? null : _name(toId),
            accountType: _accountById(fromId)?['account_type']?.toString(),
            transferAccountType:
                toId == null ? null : _accountById(toId)?['account_type']?.toString(),
            householdId: widget.householdId,
            canWrite: _canWrite,
            isReversed: reversed,
            isReversal: isReversal,
          ),
        ));
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: (into ? AppColors.positive : AppColors.violet)
                    .withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                type == 'transfer'
                    ? Icons.swap_horiz_rounded
                    : into
                        ? Icons.south_west
                        : Icons.north_east,
                size: 18,
                color: into ? AppColors.positive : AppColors.violet,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        decoration:
                            reversed ? TextDecoration.lineThrough : null,
                        color: reversed ? AppColors.inkSoft : AppColors.ink,
                      )),
                  if (subtitle.isNotEmpty || isReversal || reversed)
                    Text(
                      isReversal
                          ? 'Reversal'
                          : reversed
                              ? 'Reversed'
                              : subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                    ),
                ],
              ),
            ),
            Text(
              '${into ? '+' : '−'}${_money(amount)}',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: reversed || isReversal
                    ? AppColors.inkSoft
                    : into
                        ? AppColors.positive
                        : AppColors.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final subtitle = [
      switch (_type) {
        'bank' => 'Bank account',
        'credit_card' => 'Credit card',
        'cash' => 'Cash',
        'wallet' => 'Wallet',
        _ => 'Account',
      },
      if ((_account['last_four'] ?? '').toString().isNotEmpty)
        'ends ${_account['last_four']}',
      if (_account['visibility'] == 'shared') 'Shared',
    ].join(' · ');
    final menu = <(String, Future<void> Function())>[
      if (widget.actions.edit != null) ('Edit', widget.actions.edit!),
      if (_type != 'credit_card' && widget.actions.statements != null)
        ('Statements', widget.actions.statements!),
      if (widget.actions.manageCard != null)
        ('Card settings', widget.actions.manageCard!),
      ('Download entries', _download),
    ];
    return GradientBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          titleSpacing: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_account['name']?.toString() ?? 'Account',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              Text(subtitle,
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
            ],
          ),
          actions: [
            PopupMenuButton<int>(
              tooltip: 'More options',
              onSelected: (i) => _refreshAfter(menu[i].$2),
              itemBuilder: (_) => [
                for (var i = 0; i < menu.length; i++)
                  PopupMenuItem(value: i, child: Text(menu[i].$1)),
              ],
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: () => _refreshAfter(() async {}),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: LoadOnScroll(
                enabled: _hasMore && _error == null && !_loading,
                onNearEnd: (_) {
                  if (!_loadingMore) unawaited(_load());
                },
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                  children: [
                    _hero(),
                    if (_canWrite) ...[
                      const SizedBox(height: 14),
                      _buttons(),
                    ],
                    _billsCard(),
                    _comingUp(),
                    if (_type == 'credit_card' || _type == 'cash')
                      Padding(
                        padding: const EdgeInsets.only(top: 14),
                        child: SoftCard(
                          padding: const EdgeInsets.all(14),
                          child: Text(
                            _type == 'cash'
                                ? 'Count: type what is actually in hand. If it '
                                    'differs, the app adds one "Cash difference" '
                                    'entry so the balance matches, instead of you '
                                    'hunting for every small spend.'
                                : _cardCycleNote,
                            style: TextStyle(
                                color: AppColors.inkSoft,
                                fontSize: 13,
                                height: 1.45),
                          ),
                        ),
                      ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _search,
                      onChanged: (v) => setState(() => _query = v),
                      decoration: InputDecoration(
                        hintText: 'Search this account',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: _query.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Clear search',
                                onPressed: () {
                                  _search.clear();
                                  setState(() => _query = '');
                                },
                                icon: const Icon(Icons.close),
                              ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    _entries(),
                    if (_loadingMore)
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: Center(
                            child: SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))),
                      )
                    else if (_hasMore && _rows.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text('Older entries load as you scroll',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: AppColors.inkSoft, fontSize: 12)),
                      )
                    else if (!_hasMore && _rows.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text('That is everything.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: AppColors.inkSoft, fontSize: 12)),
                      ),
                    if (_error != null)
                      Center(
                        child: TextButton.icon(
                          onPressed: () => _load(reset: _rows.isEmpty),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Try again'),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
