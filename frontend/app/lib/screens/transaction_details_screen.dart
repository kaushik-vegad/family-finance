import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../services/perf_log.dart';
import '../models/account_rules.dart';
import '../models/finance_category.dart';
import '../models/money_format.dart';
import '../models/recurring_transaction.dart' show firstRepeatDate;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/bill_service.dart';
import '../services/category_service.dart';
import '../services/recurring_transaction_service.dart';
import '../services/transaction_queries.dart';
import '../theme/app_theme.dart';
import '../widgets/category_field.dart';

/// What the details screen sends back, so the screen underneath knows whether
/// anything changed.
enum TransactionDetailsOutcome {
  none,
  reversed,
  madeRecurring,
  split,
  recategorised,
}

/// Everything known about one transaction, on a full screen: the amount up
/// top, then where it came from, when it happened, and what you can do with
/// it — repeat it every month, or reverse it.
class TransactionDetailsScreen extends StatefulWidget {
  const TransactionDetailsScreen({
    super.key,
    required this.transaction,
    required this.accountName,
    required this.transferAccountName,
    required this.householdId,
    required this.canWrite,
    required this.isReversed,
    required this.isReversal,
    this.onReverse,
    this.accountType,
    this.transferAccountType,
  });

  /// The kinds of the two accounts (bank, loan, credit_card...), so a
  /// transfer can say what it was: Card payment, Loan payment, Money lent.
  final String? accountType;
  final String? transferAccountType;

  final Map<String, dynamic> transaction;
  final String accountName;
  final String? transferAccountName;
  final String householdId;
  final bool canWrite;

  /// This one has already been reversed by a later entry.
  final bool isReversed;

  /// This one is itself the reversal of an earlier entry.
  final bool isReversal;

  /// Called when the person confirms a reversal. Returns true on success.
  final Future<bool> Function(Map<String, dynamic> transaction)? onReverse;

  @override
  State<TransactionDetailsScreen> createState() =>
      _TransactionDetailsScreenState();
}

class _TransactionDetailsScreenState extends State<TransactionDetailsScreen> {
  final RecurringTransactionService _recurring = RecurringTransactionService();
  final BillService _bills = BillService();
  bool _busy = false;
  SavedBill? _bill;
  List<FinanceCategory> _categories = const [];
  TransactionDetailsOutcome _outcome = TransactionDetailsOutcome.none;

  Map<String, dynamic> get _row => widget.transaction;

  /// True when this entry is one of several written from the same bill.
  bool get _fromSplitBill =>
      (_row['bill_id']?.toString() ?? '').isNotEmpty;

  @override
  void initState() {
    super.initState();
    _loadBill();
    if (widget.isReversed) _loadReversal();
    _loadAddedBy();
    _loadCategoryChanges();
  }

  /// "You" or the person's name.
  String? _addedBy;

  Future<void> _loadAddedBy() async {
    final who = _row['created_by']?.toString();
    if (who == null) return;
    final client = Supabase.instance.client;
    if (who == client.auth.currentUser?.id) {
      setState(() => _addedBy = 'You');
      return;
    }
    try {
      final names = await fetchMemberNames(client,
          _row['household_id']?.toString() ?? widget.householdId);
      final name = names[who] ?? '';
      if (mounted) {
        setState(() => _addedBy = name.isEmpty ? 'Someone else' : name);
      }
    } catch (failure) {
      noteProblem('transaction details: loadAddedBy', failure);
    }
  }

  /// Earlier categories of this entry, newest first.
  List<Map<String, dynamic>> _categoryChanges = const [];

  Future<void> _loadCategoryChanges() async {
    final id = _row['id']?.toString();
    if (id == null || _isTransfer) return;
    try {
      final rows = await Supabase.instance.client
          .from('transaction_category_changes')
          .select('from_category, to_category, changed_at')
          .eq('transaction_id', id)
          .order('changed_at', ascending: false)
          .limit(10);
      if (mounted) {
        setState(() =>
            _categoryChanges = List<Map<String, dynamic>>.from(rows));
      }
    } catch (failure) {
      noteProblem('transaction details: loadCategoryChanges', failure);
      // Before the database update there is no history to show.
    }
  }

  bool get _canChangeCategory =>
      widget.canWrite && !_isTransfer && !widget.isReversal;

  /// Pick a new category. Only the category changes; the change is kept.
  Future<void> _changeCategory() async {
    final householdId = _row['household_id']?.toString() ?? widget.householdId;
    if (_categories.isEmpty) {
      try {
        final list =
            await CategoryService().quick(householdId, canWrite: false);
        if (mounted) setState(() => _categories = list);
      } catch (failure) {
        noteProblem('transaction details: changeCategory', failure);
      }
    }
    if (!mounted) return;
    final pick = await pickCategory(
      context,
      categories: _categories,
      kind: _type,
      selected: _category,
      canCreate: widget.canWrite,
    );
    if (pick == null || !mounted) return;
    var name = pick.name;
    setState(() => _busy = true);
    try {
      if (pick.isNew) {
        final created = await CategoryService().create(
          householdId: householdId,
          name: pick.name,
          kind: _type,
          groupName: pick.group,
        );
        name = created.name;
        _categories = [..._categories, created];
      }
      await Supabase.instance.client.rpc('set_transaction_category', params: {
        'p_transaction_id': _row['id'],
        'p_category': name,
      });
      final before = _category;
      setState(() {
        _row['category_name'] = name;
        _outcome = TransactionDetailsOutcome.recategorised;
      });
      _show('Moved from $before to $name.');
      _loadCategoryChanges();
    } on PostgrestException catch (error) {
      final missing = error.code == 'PGRST202' ||
          error.message.contains('set_transaction_category');
      _show(missing
          ? 'Changing a category needs the latest database update '
              '(change entry category).'
          : error.message);
    } catch (error) {
      _show('Could not change the category: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The entry that reversed this one: when, and why. It is hidden from the
  /// lists, so this is where it is told.
  Map<String, dynamic>? _reversal;

  Future<void> _loadReversal() async {
    final id = _row['id']?.toString();
    if (id == null) return;
    try {
      final rows = await Supabase.instance.client
          .from('transactions')
          .select('transaction_date, reversal_reason, created_at')
          .eq('reversal_of_id', id)
          .limit(1);
      if (!mounted || rows.isEmpty) return;
      setState(() => _reversal = Map<String, dynamic>.from(rows.first));
    } catch (failure) {
      noteProblem('transaction details: loadReversal', failure);
      // The plain notice still says it was reversed.
    }
  }

  /// "Reversed on 15 Dec 2026: ₹500.00 back to ICICI Bank. Reason: …"
  String _reversedText() {
    final money = moneyFormat(_currency).format(_amountMinor / 100);
    final account = widget.accountName;
    final where = _isIncome
        ? '$money taken back from $account'
        : _isTransfer
            ? '$money moved back to $account'
            : '$money back to $account';
    final reversal = _reversal;
    if (reversal == null) {
      return 'Reversed: $where. It no longer counts towards your totals.';
    }
    final date =
        DateTime.tryParse(reversal['transaction_date']?.toString() ?? '');
    final reason = reversal['reversal_reason']?.toString().trim() ?? '';
    return [
      date == null
          ? 'Reversed: $where.'
          : 'Reversed on ${DateFormat('d MMM yyyy').format(date)}: $where.',
      if (reason.isNotEmpty) 'Reason: $reason.',
      'It no longer counts towards your totals.',
    ].join(' ');
  }

  Future<void> _loadBill() async {
    final id = _row['id']?.toString();
    if (id == null) return;
    // An entry saved a line at a time points at its bill; one saved whole is
    // pointed at by the bill.
    final bill = await _bills.loadForTransaction(id,
        billId: _row['bill_id']?.toString());
    if (!mounted || bill == null) return;
    setState(() => _bill = bill);
    // Only needed once there is a bill to put categories on.
    final householdId = _row['household_id']?.toString();
    if (householdId == null) return;
    try {
      final categories =
          await CategoryService().quick(householdId, canWrite: false);
      if (mounted) setState(() => _categories = categories);
    } catch (failure) {
      noteProblem('transaction details: loadBill', failure);
      // The picker falls back to free text.
    }
  }

  String get _type => _row['transaction_type']?.toString() ?? 'expense';
  bool get _isIncome => _type == 'income';
  bool get _isTransfer => _type == 'transfer';

  int get _amountMinor => ((_row['amount_minor'] as num?) ?? 0).toInt();
  String get _currency => _row['currency_code']?.toString() ?? 'INR';

  /// What the header shows: the category, or for a transfer what it was.
  String get _title => _isTransfer
      ? transferLabel(widget.accountType, widget.transferAccountType)
      : _category;

  String get _category {
    final raw = _row['category_name']?.toString().trim();
    return raw == null || raw.isEmpty ? 'Uncategorised' : raw;
  }

  String get _note {
    final raw = _row['description']?.toString().trim();
    return raw == null || raw.isEmpty ? '' : raw;
  }

  DateTime? get _date =>
      DateTime.tryParse(_row['transaction_date']?.toString() ?? '');

  Color get _accent => _isTransfer
      ? AppColors.violet
      : (_isIncome ? AppColors.positive : AppColors.pinkText);

  String get _signedAmount {
    final money = moneyFormat(_currency,
            decimalDigits: _amountMinor % 100 == 0 ? 0 : 2)
        .format(_amountMinor / 100);
    if (_isTransfer) return money;
    return '${_isIncome ? '+' : '−'}$money';
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _setAsRecurring() async {
    final date = _date;
    if (date == null) return;

    final choice = await showModalBottomSheet<_RepeatChoice>(
      context: context,
      showDragHandle: true,
      builder: (_) => const _RepeatSheet(),
    );
    if (choice == null || !mounted) return;

    setState(() => _busy = true);
    try {
      await _recurring.create(
        householdId: widget.householdId,
        type: _type,
        accountId: _row['account_id'].toString(),
        transferAccountId: _row['transfer_account_id']?.toString(),
        amountMinor: _amountMinor,
        currencyCode: _currency,
        category: _category,
        description: _note.isEmpty ? null : _note,
        frequency: choice.frequency,
        intervalCount: 1,
        // The next one is due a period after this transaction, not today.
        startDate: firstRepeatDate(date, choice.frequency),
        dayOfMonth: date.day,
        endDate: null,
        autoPost: choice.autoPost,
      );
      _outcome = TransactionDetailsOutcome.madeRecurring;
      _show(choice.autoPost
          ? 'Repeats ${choice.label.toLowerCase()}, added automatically.'
          : 'Repeats ${choice.label.toLowerCase()}. You confirm each one.');
    } catch (error) {
      _show('Could not set this up: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reverse() async {
    final onReverse = widget.onReverse;
    if (onReverse == null) return;
    setState(() => _busy = true);
    final done = await onReverse(_row);
    if (!mounted) return;
    setState(() => _busy = false);
    if (done) {
      _outcome = TransactionDetailsOutcome.reversed;
      Navigator.of(context).pop(_outcome);
    }
  }

  @override
  Widget build(BuildContext context) {
    final date = _date;
    final canRepeat = widget.canWrite &&
        !widget.isReversed &&
        !widget.isReversal &&
        _row['account_id'] != null;

    final added = _addedAt;
    final addedBy = [
      if (_addedBy != null) _addedBy!,
      if (added != null)
        _sameDay(added, DateTime.now())
            ? DateFormat('h:mm a').format(added).toLowerCase()
            : DateFormat('d MMM, h:mm a').format(added),
    ].join(' · ');
    final lastChange =
        _categoryChanges.isEmpty ? null : _categoryChanges.first;

    return PopScope(
      canPop: _outcome == TransactionDetailsOutcome.none,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_outcome);
      },
      child: GradientBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_headline,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 19)),
              const Text('Entry details',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
            ],
          ),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
            children: [
              _header(),
              const SizedBox(height: 18),
              SoftCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    if (!_isTransfer)
                      _row_(
                        'Category',
                        _category,
                        categoryIconForName(_category),
                        detail: lastChange == null
                            ? null
                            : 'Was ${lastChange['from_category'] ?? 'empty'}',
                        onTap: _canChangeCategory && !_busy
                            ? _changeCategory
                            : null,
                      ),
                    _row_(
                      _isTransfer
                          ? 'From'
                          : _isIncome
                              ? 'Received into'
                              : 'Paid from',
                      widget.accountName,
                      Icons.account_balance_wallet_outlined,
                    ),
                    if (_isTransfer && widget.transferAccountName != null)
                      _row_(
                        'To',
                        widget.transferAccountName!,
                        Icons.south_east,
                      ),
                    _row_(
                      'Date',
                      date == null
                          ? 'Unknown'
                          : DateFormat('EEE d MMM yyyy').format(date),
                      Icons.event_outlined,
                      last: _note.isEmpty && addedBy.isEmpty,
                    ),
                    if (_note.isNotEmpty)
                      _row_('Note', _note, Icons.notes_outlined,
                          last: addedBy.isEmpty),
                    if (addedBy.isNotEmpty)
                      _row_('Added by', addedBy, Icons.person_outline_rounded,
                          last: true),
                  ],
                ),
              ),
              if (widget.isReversed || widget.isReversal) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.negative.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: AppColors.negative.withValues(alpha: 0.2),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.undo_rounded,
                          size: 18, color: AppColors.negative),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          widget.isReversal
                              ? 'This entry reverses an earlier one. Both are '
                                  'kept so the history stays honest.'
                              : _reversedText(),
                          style: const TextStyle(
                              color: AppColors.ink, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_bill != null && _bill!.hasDetail) ...[
                const SizedBox(height: 18),
                _billCard(_bill!),
              ],
              if (_bill != null && _bill!.items.isNotEmpty) ...[
                const SizedBox(height: 14),
                _itemsCard(_bill!),
              ],
              if (_canChangeCategory ||
                  _canSplit() ||
                  canRepeat ||
                  (widget.canWrite &&
                      !widget.isReversed &&
                      !widget.isReversal &&
                      widget.onReverse != null)) ...[
                const SizedBox(height: 18),
                Row(
                  children: [
                    if (_canChangeCategory)
                      _action(
                        icon: Icons.sell_outlined,
                        title: 'Category',
                        onTap: _busy ? null : _changeCategory,
                      ),
                    if (_canSplit())
                      _action(
                        icon: Icons.call_split_rounded,
                        title: 'Split',
                        onTap: _busy ? null : _split,
                      ),
                    if (canRepeat)
                      _action(
                        icon: Icons.repeat_rounded,
                        title: 'Repeat',
                        onTap: _busy ? null : _setAsRecurring,
                      ),
                    if (widget.canWrite &&
                        !widget.isReversed &&
                        !widget.isReversal &&
                        widget.onReverse != null)
                      _action(
                        icon: Icons.undo_rounded,
                        title: 'Reverse',
                        danger: true,
                        onTap: _busy ? null : _reverse,
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.violet.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text.rich(
                    TextSpan(
                      style: const TextStyle(fontSize: 12.5, height: 1.4),
                      children: [
                        if (_canChangeCategory) ...[
                          const TextSpan(
                              text: 'Category',
                              style: TextStyle(fontWeight: FontWeight.w700)),
                          const TextSpan(
                              text: ' moves it under another one; the '
                                  'change is kept. '),
                        ],
                        if (_canSplit()) ...[
                          const TextSpan(
                              text: 'Split',
                              style: TextStyle(fontWeight: FontWeight.w700)),
                          const TextSpan(
                              text: ' makes one entry per category on the '
                                  'bill. '),
                        ],
                        if (canRepeat) ...[
                          const TextSpan(
                              text: 'Repeat',
                              style: TextStyle(fontWeight: FontWeight.w700)),
                          const TextSpan(
                              text: ' adds it every week, month or year. '),
                        ],
                        if (widget.canWrite &&
                            !widget.isReversed &&
                            !widget.isReversal &&
                            widget.onReverse != null) ...[
                          const TextSpan(
                              text: 'Reverse',
                              style: TextStyle(fontWeight: FontWeight.w700)),
                          const TextSpan(
                              text: ' cancels it out and keeps both entries, '
                                  'e.g. for a refund or a mistake.'),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Center(
                child: Text(
                  'Amounts, accounts and dates are never edited or deleted, '
                  'so the record always matches what happened. Only the '
                  'category can change, and each change is kept.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// The name at the top: the note (e.g. "Swiggy"), else the category.
  String get _headline => _note.isNotEmpty ? _note : _title;

  // -------------------------------------------------------------------------
  // The bill behind the transaction
  // -------------------------------------------------------------------------

  Widget _billCard(SavedBill bill) {
    final money = moneyFormat(_currency);
    final facts = <List<String>>[
      if ((bill.sellerName ?? '').trim().isNotEmpty)
        ['Billed by', bill.sellerName!.trim()],
      if ((bill.invoiceNumber ?? '').trim().isNotEmpty)
        ['Invoice no.', bill.invoiceNumber!.trim()],
      if (bill.invoiceDate != null)
        ['Bill date', DateFormat('d MMM yyyy').format(bill.invoiceDate!)],
      if ((bill.gstin ?? '').trim().isNotEmpty) ['GSTIN', bill.gstin!.trim()],
      if (bill.taxMinor != null && bill.taxMinor! > 0)
        ['GST paid', money.format(bill.taxMinor! / 100)],
    ];

    return SoftCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: AppColors.sky.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  bill.source == 'photo'
                      ? Icons.photo_camera_outlined
                      : Icons.receipt_long_outlined,
                  size: 18,
                  color: AppColors.skyText,
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(child: CardTitle('From the bill')),
            ],
          ),
          if (facts.isNotEmpty) const SizedBox(height: 12),
          for (final fact in facts)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 96,
                    child: Text(
                      fact[0],
                      style: const TextStyle(
                          color: AppColors.inkSoft, fontSize: 12.5),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      fact[1],
                      style: const TextStyle(
                        color: AppColors.ink,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if ((bill.rawText ?? '').trim().isNotEmpty)
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                title: const Text(
                  'What the bill said',
                  style: TextStyle(
                      color: AppColors.violet,
                      fontSize: 13,
                      fontWeight: FontWeight.w600),
                ),
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.outline),
                    ),
                    child: SelectableText(
                      bill.rawText!.trim(),
                      style: const TextStyle(
                        color: AppColors.inkSoft,
                        fontSize: 11.5,
                        height: 1.45,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _itemsCard(SavedBill bill) {
    final money = moneyFormat(_currency);
    // One entry per line: the lines belong to the whole bill, not to this
    // entry, so they are measured against the bill's own total.
    final against =
        _fromSplitBill ? (bill.totalMinor ?? bill.itemsTotalMinor) : _amountMinor;
    final difference = against - bill.itemsTotalMinor;

    return SoftCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CardTitle('What was bought (${bill.items.length})'),
          const SizedBox(height: 4),
          Text(
            _fromSplitBill
                ? 'This is one of ${bill.items.length} entries written from '
                    'this bill.'
                : widget.canWrite
                    ? 'Tap a line to rename it or put it under its own category.'
                    : 'Read from the bill.',
            style: const TextStyle(color: AppColors.inkSoft, fontSize: 12),
          ),
          const SizedBox(height: 10),
          for (final item in bill.items)
            InkWell(
              onTap: widget.canWrite && !widget.isReversed && !_fromSplitBill
                  ? () => _editItem(bill, item)
                  : null,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.description,
                            style: const TextStyle(
                                color: AppColors.ink, fontSize: 13.5),
                          ),
                          if ((item.categoryName ?? '').isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Text(
                                item.categoryName!,
                                style: const TextStyle(
                                  color: AppColors.violet,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      money.format(item.amountMinor / 100),
                      style: const TextStyle(
                        color: AppColors.ink,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          const Divider(height: 22, color: AppColors.outline),
          Row(
            children: [
              Expanded(
                child: Text(
                    _fromSplitBill ? 'The bill came to' : 'Lines add up to',
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12.5)),
              ),
              Text(
                money.format(
                    (_fromSplitBill ? against : bill.itemsTotalMinor) / 100),
                style: const TextStyle(
                    color: AppColors.ink,
                    fontSize: 13,
                    fontWeight: FontWeight.w700),
              ),
            ],
          ),
          if (difference != 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                difference > 0
                    ? '${money.format(difference / 100)} more was charged than the lines cover — delivery, handling or rounding.'
                    : 'The lines come to ${money.format(-difference / 100)} more than was charged.',
                style:
                    const TextStyle(color: AppColors.inkSoft, fontSize: 11.5),
              ),
            ),
        ],
      ),
    );
  }

  /// Renaming a line, giving it its own category, or dropping it when the
  /// reader picked up something that was not a product.
  Future<void> _editItem(SavedBill bill, SavedBillItem item) async {
    final name = TextEditingController(text: item.description);
    final category = TextEditingController(text: item.categoryName ?? '');
    final householdId = _row['household_id']?.toString() ?? '';

    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
        ),
        child: Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.outline,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const CardTitle('This line'),
              const SizedBox(height: 12),
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'What it was'),
              ),
              const SizedBox(height: 12),
              CategoryField(
                controller: category,
                householdId: householdId,
                categories: _categories,
                kind: _isIncome ? 'income' : 'expense',
                canCreate: false,
                label: 'Its own category',
                hint: 'Leave empty to follow the transaction',
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () => Navigator.pop(sheetContext, 'delete'),
                    icon: const Icon(Icons.delete_outline,
                        size: 18, color: AppColors.negative),
                    label: const Text('Remove line',
                        style: TextStyle(color: AppColors.negative)),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(sheetContext),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 6),
                  GradientButton(
                    label: 'Save',
                    onPressed: () => Navigator.pop(sheetContext, 'save'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    final newName = name.text.trim();
    final newCategory = category.text.trim();
    name.dispose();
    category.dispose();
    if (action == null) return;

    try {
      if (action == 'delete') {
        await _bills.deleteItem(item.id);
      } else {
        if (newName.isNotEmpty && newName != item.description) {
          await _bills.renameItem(item.id, newName);
        }
        if (newCategory != (item.categoryName ?? '')) {
          await _bills.setItemCategory(
              item.id, newCategory.isEmpty ? null : newCategory);
        }
      }
      await _reloadBill();
    } catch (error) {
      _show('Could not update that line: $error');
    }
  }

  Future<void> _reloadBill() async {
    final id = _row['id']?.toString();
    if (id == null) return;
    final bill = await _bills.loadForTransaction(id,
        billId: _row['bill_id']?.toString());
    if (mounted) setState(() => _bill = bill);
  }

  /// Splitting only makes sense once at least one line sits under a category
  /// of its own.
  bool _canSplit() {
    final bill = _bill;
    if (bill == null || bill.items.isEmpty) return false;
    // Already one entry per line: splitting again would count it twice.
    if (_fromSplitBill) return false;
    if (!widget.canWrite || widget.isReversed || widget.isReversal) {
      return false;
    }
    if (_isTransfer) return false;
    final own = bill.items
        .where((item) => (item.categoryName ?? '').trim().isNotEmpty)
        .map((item) => item.categoryName!.trim())
        .toSet();
    if (own.isEmpty) return false;
    // Two groups at least: either two different categories of their own, or
    // one plus the lines still following the transaction.
    final rest = bill.items
        .any((item) => (item.categoryName ?? '').trim().isEmpty);
    return own.length > 1 || rest;
  }

  Future<void> _split() async {
    final bill = _bill;
    if (bill == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Split this bill?'),
        content: const Text(
          'This entry will be reversed and replaced by one entry per '
          'category, on the same date and account. Both the reversal and the '
          'new entries stay in your history.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Split it'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      final written =
          await _bills.splitByCategory(transaction: _row, bill: bill);
      if (!mounted) return;
      if (written == 0) {
        setState(() => _busy = false);
        _show('Nothing to split: every line is under the same category.');
        return;
      }
      _outcome = TransactionDetailsOutcome.split;
      Navigator.of(context).pop(_outcome);
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      _show('Could not split the bill: $error');
    }
  }

  DateTime? get _addedAt {
    final raw = _row['created_at']?.toString();
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw)?.toLocal();
  }

  Widget _header() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 20),
      decoration: BoxDecoration(
        gradient: AppGradients.heroSoft,
        borderRadius: BorderRadius.circular(26),
        boxShadow: appCardShadow,
      ),
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.75),
              shape: BoxShape.circle,
            ),
            child: Icon(
                _isTransfer ? Icons.swap_horiz_rounded : categoryIconForName(_category),
                size: 30,
                color: _accent),
          ),
          const SizedBox(height: 12),
          Text(
            _isTransfer
                ? _title
                : '${_isIncome ? 'Income' : 'Expense'} · $_category',
            textAlign: TextAlign.center,
            style: const TextStyle(
                fontSize: 15, fontWeight: FontWeight.w600,
                color: AppColors.inkSoft),
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              _signedAmount,
              style: TextStyle(
                fontSize: 36,
                fontWeight: FontWeight.w700,
                color: _accent,
                letterSpacing: -0.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row_(String label, String value, IconData icon,
      {bool last = false, String? detail, VoidCallback? onTap}) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
        decoration: BoxDecoration(
          border: last
              ? null
              : const Border(bottom: BorderSide(color: AppColors.outline)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 19, color: AppColors.inkSoft),
            const SizedBox(width: 12),
            Expanded(
              child: Text(label,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 13)),
            ),
            const SizedBox(width: 12),
            Flexible(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    value,
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, fontSize: 14),
                  ),
                  if (detail != null)
                    Text(detail,
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                            color: AppColors.inkSoft, fontSize: 12)),
                ],
              ),
            ),
            if (onTap != null)
              const Padding(
                padding: EdgeInsets.only(left: 4),
                child: Icon(Icons.chevron_right_rounded,
                    size: 20, color: AppColors.inkSoft),
              ),
          ],
        ),
      ),
    );
  }

  Widget _action({
    required IconData icon,
    required String title,
    required VoidCallback? onTap,
    bool danger = false,
  }) {
    final color = danger ? AppColors.negative : AppColors.violet;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: SoftCard(
          padding: EdgeInsets.zero,
          child: InkWell(
            borderRadius: BorderRadius.circular(24),
            onTap: onTap,
            child: SizedBox(
              height: 76,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.11),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: _busy
                        ? Padding(
                            padding: const EdgeInsets.all(9),
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: color),
                          )
                        : Icon(icon, color: color, size: 19),
                  ),
                  const SizedBox(height: 6),
                  Text(title,
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: danger ? color : AppColors.ink)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RepeatChoice {
  const _RepeatChoice(this.frequency, this.label, this.autoPost);

  final String frequency;
  final String label;
  final bool autoPost;
}

/// Asks how often to repeat, and whether to add it without asking.
class _RepeatSheet extends StatefulWidget {
  const _RepeatSheet();

  @override
  State<_RepeatSheet> createState() => _RepeatSheetState();
}

class _RepeatSheetState extends State<_RepeatSheet> {
  String _frequency = 'monthly';
  bool _autoPost = true;

  static const _options = [
    ('weekly', 'Every week'),
    ('monthly', 'Every month'),
    ('yearly', 'Every year'),
  ];

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, MediaQuery.of(context).viewInsets.bottom + 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Repeat this',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text(
            'The same amount, account and category, added again on schedule.',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
          ),
          const SizedBox(height: 16),
          RadioGroup<String>(
            groupValue: _frequency,
            onChanged: (value) =>
                setState(() => _frequency = value ?? 'monthly'),
            child: Column(
              children: [
                for (final option in _options)
                  RadioListTile<String>(
                    value: option.$1,
                    title: Text(option.$2),
                    contentPadding: EdgeInsets.zero,
                  ),
              ],
            ),
          ),
          const Divider(color: AppColors.outline),
          SwitchListTile(
            value: _autoPost,
            onChanged: (value) => setState(() => _autoPost = value),
            contentPadding: EdgeInsets.zero,
            title: const Text('Add it automatically'),
            subtitle: Text(
              _autoPost
                  ? 'It appears on its own when due.'
                  : 'It waits in Recurring for you to confirm.',
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
              const Spacer(),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(
                  _RepeatChoice(
                    _frequency,
                    _options
                        .firstWhere((option) => option.$1 == _frequency)
                        .$2,
                    _autoPost,
                  ),
                ),
                child: const Text('Set it up'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
