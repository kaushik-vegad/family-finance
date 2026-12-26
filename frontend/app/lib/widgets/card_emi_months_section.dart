import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/card_emi.dart';
import '../models/credit_card_statement.dart';
import '../models/loan.dart';
import '../models/money_format.dart';
import '../services/credit_card_statement_service.dart';
import '../services/loan_service.dart';
import '../services/perf_log.dart';
import '../theme/app_theme.dart';

/// The bank's table of a card EMI on the loan's page: every month with its
/// principal, interest and GST, and where it is. The first month is checked
/// and added here; one that is on the card can be corrected.
class CardEmiMonthsSection extends StatefulWidget {
  const CardEmiMonthsSection({
    super.key,
    required this.loan,
    required this.canEdit,
    required this.onChanged,
  });

  final Loan loan;
  final bool canEdit;

  /// Something was saved: the page needs fresh figures.
  final VoidCallback onChanged;

  @override
  State<CardEmiMonthsSection> createState() => _CardEmiMonthsSectionState();
}

class _CardEmiMonthsSectionState extends State<CardEmiMonthsSection> {
  final LoanService _service = LoanService();
  List<CardEmiMonth>? _months;
  List<CreditCardStatement> _statements = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final months = await _service.cardEmiMonths(widget.loan.accountId);
      if (!mounted) return;
      setState(() => _months = months);
    } catch (error) {
      if (mounted) {
        setState(() => _error = LoanService.describeError(error));
      }
      return;
    }
    final card = widget.loan.payFromAccountId;
    if (card == null) return;
    try {
      final statements =
          await CreditCardStatementService().loadStatements(card);
      if (mounted) setState(() => _statements = statements);
    } catch (failure) {
      // Only "Card bill paid" is missing then.
      noteProblem('card EMI: statements', failure);
    }
  }

  String _money(int minor) =>
      moneyFormat(widget.loan.currencyCode, decimalDigits: 2)
          .format(minor / 100);

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _open(CardEmiMonth month) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _MonthDialog(
          loan: widget.loan, month: month, service: _service),
    );
    if (saved == true) widget.onChanged();
  }

  /// "18", "12.5".
  String get _gstText => (widget.loan.gstBps / 100)
      .toStringAsFixed(2)
      .replaceFirst(RegExp(r'\.?0+$'), '');

  Future<void> _changeGst() async {
    final field = TextEditingController(
        text: _gstText);
    final bps = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('GST on interest'),
        content: TextField(
          controller: field,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
              suffixText: '%',
              helperText: 'For the months not on the card yet.'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () {
                final value = parseRateBps(field.text);
                if (value != null) Navigator.pop(dialogContext, value);
              },
              child: const Text('Save')),
        ],
      ),
    );
    if (bps == null) return;
    try {
      await _service.setCardEmiGst(widget.loan.accountId, bps);
      widget.onChanged();
    } catch (error) {
      _say('Could not save: ${LoanService.describeError(error)}');
    }
  }

  Color _colour(CardEmiStatus status) => switch (status) {
        CardEmiStatus.upcoming => AppColors.inkSoft,
        CardEmiStatus.toAdd => AppColors.negative,
        CardEmiStatus.billed => AppColors.violet,
        CardEmiStatus.billPaid => AppColors.positive,
      };

  Widget _row(CardEmiMonth month, DateTime today) {
    final status = month.statusOn(today, _statements);
    // Paid off early: the months after that were never billed.
    final ended = widget.loan.isClosed && !month.isBilled;
    final canOpen = widget.canEdit &&
        !ended &&
        !month.beforeApp &&
        widget.loan.payFromAccountId != null &&
        status != CardEmiStatus.upcoming;
    return InkWell(
      onTap: canOpen ? () => _open(month) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      '${month.number}. '
                      '${DateFormat('d MMM yyyy').format(month.date)}',
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 13.5)),
                  Text(ended ? 'Not billed' : cardEmiStatusLabel(status),
                      style: TextStyle(
                          color: ended ? AppColors.inkSoft : _colour(status),
                          fontWeight: FontWeight.w600,
                          fontSize: 12)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                // The GST of months from before the app is only worked out.
                Text(_money(month.totalMinor),
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 13.5)),
                Text(
                    '${_money(month.principalMinor)} + '
                    '${_money(month.interestMinor)} int.'
                    '${month.gstMinor > 0 ? ' + ${_money(month.gstMinor)} GST' : ''}',
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 11)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final months = _months;
    if (_error != null) {
      return Text(_error!, style: const TextStyle(color: AppColors.negative));
    }
    if (months == null) return const LinearProgressIndicator(minHeight: 2);
    final today = DateTime.now();
    final toAdd = months
        .where((m) => m.statusOn(today, _statements) == CardEmiStatus.toAdd)
        .firstOrNull;
    final billed = months.where((m) => m.isBilled).length;
    final auto = widget.loan.autoBill == true;
    final closed = widget.loan.isClosed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        if (toAdd != null && widget.canEdit && !closed) ...[
          SoftCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                    'The EMI of ${DateFormat('d MMM').format(toAdd.date)} is '
                    'not on the card yet',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(
                    auto
                        ? 'It could not be added by itself: it may be over the '
                            'card\'s limit in the app.'
                        : 'Check it with your statement and add it. Later '
                            'months are then added by themselves.',
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 13)),
                const SizedBox(height: 10),
                FilledButton(
                    onPressed: widget.loan.payFromAccountId == null
                        ? null
                        : () => _open(toAdd),
                    child: const Text('Check and add')),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        Row(
          children: [
            Expanded(
              child: Text('$billed of ${months.length} billed',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
            if (widget.canEdit && billed < months.length && !closed)
              TextButton(
                  onPressed: _changeGst,
                  child: Text('GST $_gstText%')),
          ],
        ),
        Text(
          closed
              ? 'This EMI is closed.'
              : auto
              ? 'Each month goes on the card on its date, when the app is '
                  'opened. Paying the card bill pays it.'
              : 'The first new month waits for you to check it.',
          style: const TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
        ),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: AppColors.outline),
            borderRadius: BorderRadius.circular(14),
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            color: Colors.transparent,
            child: Column(
              children: [
                for (final (i, month) in months.indexed) ...[
                  if (i > 0) const Divider(height: 1, color: AppColors.outline),
                  _row(month, today),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// The three amounts of a month, to check with the statement.
class _MonthDialog extends StatefulWidget {
  const _MonthDialog(
      {required this.loan, required this.month, required this.service});

  final Loan loan;
  final CardEmiMonth month;
  final LoanService service;

  @override
  State<_MonthDialog> createState() => _MonthDialogState();
}

class _MonthDialogState extends State<_MonthDialog> {
  late final _principal = TextEditingController(
      text: minorToInputText(widget.month.principalMinor));
  late final _interest =
      TextEditingController(text: minorToInputText(widget.month.interestMinor));
  late final _gst =
      TextEditingController(text: minorToInputText(widget.month.gstMinor));
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _principal.dispose();
    _interest.dispose();
    _gst.dispose();
    super.dispose();
  }

  int? _value(TextEditingController field) =>
      field.text.trim().isEmpty ? 0 : parseMinorUnits(field.text);

  Future<void> _save() async {
    final principal = _value(_principal);
    final interest = _value(_interest);
    final gst = _value(_gst);
    if (principal == null || interest == null || gst == null) {
      setState(() => _error = 'Enter amounts such as 110.27.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.setCardEmiMonth(
        accountId: widget.loan.accountId,
        number: widget.month.number,
        principalMinor: principal,
        interestMinor: interest,
        gstMinor: gst,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = LoanService.describeError(error);
        });
      }
    }
  }

  Widget _field(String label, TextEditingController field) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: TextField(
          controller: field,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: label),
          onChanged: (_) => setState(() {}),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final total =
        (_value(_principal) ?? 0) + (_value(_interest) ?? 0) + (_value(_gst) ?? 0);
    final correcting = widget.month.isBilled;
    return AlertDialog(
      scrollable: true,
      title: Text(correcting ? 'Correct this month' : 'Check with the statement'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('EMI ${widget.month.number}, '
              '${DateFormat('d MMM yyyy').format(widget.month.date)}'),
          _field('Principal', _principal),
          _field('Interest', _interest),
          _field('GST on interest', _gst),
          const SizedBox(height: 12),
          Text(
              'Total ${moneyFormat(widget.loan.currencyCode, decimalDigits: 2).format(total / 100)}',
              style: const TextStyle(fontWeight: FontWeight.w800)),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: const TextStyle(color: AppColors.negative)),
          ],
        ],
      ),
      actions: [
        TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(false),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: _busy ? null : _save,
            child: Text(_busy
                ? 'Saving…'
                : correcting
                    ? 'Save'
                    : 'Add to card')),
      ],
    );
  }
}
