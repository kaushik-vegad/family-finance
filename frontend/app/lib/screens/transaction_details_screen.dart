import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/money_format.dart';
import '../services/recurring_transaction_service.dart';
import '../theme/app_theme.dart';
import '../widgets/category_field.dart';

/// What the details screen sends back, so the screen underneath knows whether
/// anything changed.
enum TransactionDetailsOutcome { none, reversed, madeRecurring }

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
  });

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
  bool _busy = false;
  TransactionDetailsOutcome _outcome = TransactionDetailsOutcome.none;

  Map<String, dynamic> get _row => widget.transaction;

  String get _type => _row['transaction_type']?.toString() ?? 'expense';
  bool get _isIncome => _type == 'income';
  bool get _isTransfer => _type == 'transfer';

  int get _amountMinor => ((_row['amount_minor'] as num?) ?? 0).toInt();
  String get _currency => _row['currency_code']?.toString() ?? 'INR';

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
    final money = moneyFormat(_currency).format(_amountMinor / 100);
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
        startDate: _nextDate(date, choice.frequency),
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

  DateTime _nextDate(DateTime from, String frequency) {
    switch (frequency) {
      case 'weekly':
        return from.add(const Duration(days: 7));
      case 'yearly':
        return DateTime(from.year + 1, from.month, from.day);
      case 'monthly':
      default:
        final month = from.month == 12 ? 1 : from.month + 1;
        final year = from.month == 12 ? from.year + 1 : from.year;
        final lastDay = DateTime(year, month + 1, 0).day;
        return DateTime(year, month, from.day > lastDay ? lastDay : from.day);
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

    return GradientBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          title: const Text('Transaction'),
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
                    _row_(
                      'Paid from',
                      widget.accountName,
                      Icons.account_balance_wallet_outlined,
                    ),
                    if (_isTransfer && widget.transferAccountName != null)
                      _row_(
                        'Into',
                        widget.transferAccountName!,
                        Icons.south_west,
                      ),
                    _row_(
                      'When',
                      date == null
                          ? 'Unknown'
                          : DateFormat('EEEE, d MMMM yyyy').format(date),
                      Icons.event_outlined,
                    ),
                    _row_('Kind', _kindLabel(), Icons.swap_vert_rounded),
                    if (_note.isNotEmpty)
                      _row_('Note', _note, Icons.notes_outlined, last: true),
                  ],
                ),
              ),
              if (widget.isReversed || widget.isReversal) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.negative.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(18),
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
                              : 'This one has been reversed by a later entry. '
                                  'It no longer counts towards your spending.',
                          style: const TextStyle(
                              color: AppColors.ink, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 18),
              if (canRepeat)
                _action(
                  icon: Icons.repeat_rounded,
                  title: 'Repeat this',
                  subtitle: 'Add it every week, month or year',
                  onTap: _busy ? null : _setAsRecurring,
                ),
              if (widget.canWrite &&
                  !widget.isReversed &&
                  !widget.isReversal &&
                  widget.onReverse != null) ...[
                const SizedBox(height: 12),
                _action(
                  icon: Icons.undo_rounded,
                  title: 'Reverse this',
                  subtitle: 'Cancels it out and keeps both entries',
                  danger: true,
                  onTap: _busy ? null : _reverse,
                ),
              ],
              const SizedBox(height: 20),
              Center(
                child: Text(
                  'Transactions are never edited or deleted, so the record '
                  'always matches what happened.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _kindLabel() {
    if (_isTransfer) return 'Transfer between your accounts';
    return _isIncome ? 'Money in' : 'Money out';
  }

  Widget _header() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 20),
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
            child: Icon(categoryIcon(_category), size: 30, color: _accent),
          ),
          const SizedBox(height: 12),
          Text(
            _category,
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
      {bool last = false}) {
    return Container(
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
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                  fontWeight: FontWeight.w600, fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }

  Widget _action({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback? onTap,
    bool danger = false,
  }) {
    final color = danger ? AppColors.negative : AppColors.violet;
    return SoftCard(
      padding: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: color),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: danger ? color : AppColors.ink)),
                    const SizedBox(height: 2),
                    Text(subtitle,
                        style: const TextStyle(
                            color: AppColors.inkSoft, fontSize: 12.5)),
                  ],
                ),
              ),
              if (_busy)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                const Icon(Icons.chevron_right, color: AppColors.inkSoft),
            ],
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
