import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/credit_card_statement.dart' show minorToInputText;
import '../models/finance_category.dart';
import 'category_field.dart';

class TransactionInput {
  const TransactionInput(
      {required this.type,
      required this.accountId,
      required this.transferAccountId,
      required this.amountMinor,
      required this.currency,
      required this.category,
      required this.description,
      required this.date});
  final String type, accountId, currency, category, description;
  final String? transferAccountId;
  final int amountMinor;
  final DateTime date;
}

/// What was read from a bill, to fill the form with.
/// What the dialog sends back when the camera button is tapped instead of
/// Save: the caller reads a bill and opens the dialog again, filled in.
const String kScanBillRequested = '__scan_bill__';

class TransactionPrefill {
  const TransactionPrefill({
    required this.amountText,
    required this.date,
    required this.description,
    required this.category,
    required this.notice,
    this.otherAmountsMinor = const [],
  });
  final String amountText, description, category, notice;
  final DateTime date;
  final List<int> otherAmountsMinor;
}

class TransactionDialog extends StatefulWidget {
  const TransactionDialog({
    super.key,
    required this.accounts,
    required this.householdId,
    this.categories = const [],
    this.prefill,
    this.canScanBill = false,
  });
  final List<Map<String, dynamic>> accounts;
  final String householdId;
  final List<FinanceCategory> categories;
  final TransactionPrefill? prefill;

  /// Shows the camera button that reads a bill and fills the form in.
  final bool canScanBill;
  @override
  State<TransactionDialog> createState() => _TransactionDialogState();
}

class _TransactionDialogState extends State<TransactionDialog> {
  final _amount = TextEditingController();
  final _category = TextEditingController();
  final _description = TextEditingController();
  String _type = 'expense';
  String? _accountId;
  String? _targetId;
  late DateTime _date;
  String? _error;
  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _date = DateTime(now.year, now.month, now.day);
    _accountId = widget.accounts.first['id'] as String;
    final prefill = widget.prefill;
    if (prefill != null) {
      _amount.text = prefill.amountText;
      _description.text = prefill.description;
      _category.text = prefill.category;
      _date = DateTime(prefill.date.year, prefill.date.month, prefill.date.day);
    }
    _syncTarget();
  }

  @override
  void dispose() {
    _amount.dispose();
    _category.dispose();
    _description.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get _eligibleTargets => widget.accounts
      .where((account) =>
          account['id'] != _accountId &&
          account['currency_code'] == _source?['currency_code'] &&
          account['visibility'] == _source?['visibility'] &&
          (account['visibility'] == 'shared' ||
              account['owner_user_id'] == _source?['owner_user_id']))
      .toList();
  Map<String, dynamic>? get _source => widget.accounts
      .where((account) => account['id'] == _accountId)
      .firstOrNull;
  void _syncTarget() {
    final eligible = _eligibleTargets;
    if (!eligible.any((item) => item['id'] == _targetId)) {
      _targetId = eligible.isEmpty ? null : eligible.first['id'] as String;
    }
  }

  @override
  Widget build(BuildContext context) {
    final source = _source;
    final transfer = _type == 'transfer';
    return AlertDialog(
      scrollable: true,
      title: Row(
        children: [
          const Expanded(child: Text('Add transaction')),
          if (widget.canScanBill)
            Tooltip(
              message: 'Fill this in from a bill',
              child: IconButton(
                onPressed: () =>
                    Navigator.pop(context, kScanBillRequested),
                icon: const Icon(Icons.photo_camera_outlined),
                color: AppColors.violet,
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.violet.withValues(alpha: 0.10),
                ),
              ),
            ),
        ],
      ),
      content: SizedBox(
              width: 440,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (widget.prefill != null) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.violet.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.document_scanner_outlined,
                            size: 20, color: AppColors.violet),
                        const SizedBox(width: 10),
                        Expanded(child: Text(widget.prefill!.notice)),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                DropdownButtonFormField<String>(
                    initialValue: _type,
                    decoration:
                        const InputDecoration(labelText: 'Transaction type'),
                    items: const [
                      DropdownMenuItem(
                          value: 'expense', child: Text('Expense')),
                      DropdownMenuItem(value: 'income', child: Text('Income')),
                      DropdownMenuItem(
                          value: 'transfer', child: Text('Transfer'))
                    ],
                    onChanged: (value) => setState(() {
                          _type = value ?? 'expense';
                          _syncTarget();
                        })),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                    initialValue: _accountId,
                    decoration:
                        const InputDecoration(labelText: 'From account'),
                    items: widget.accounts
                        .map((account) => DropdownMenuItem(
                            value: account['id'] as String,
                            child: Text(
                                '${account['name']} · ${account['currency_code']}')))
                        .toList(),
                    onChanged: (value) => setState(() {
                          _accountId = value;
                          _syncTarget();
                        })),
                if (transfer) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                      initialValue: _targetId,
                      decoration:
                          const InputDecoration(labelText: 'To account'),
                      items: _eligibleTargets
                          .map((account) => DropdownMenuItem(
                              value: account['id'] as String,
                              child: Text(account['name'] as String)))
                          .toList(),
                      onChanged: (value) => setState(() => _targetId = value)),
                ],
                const SizedBox(height: 12),
                TextField(
                    controller: _amount,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                        labelText:
                            'Amount (${source?['currency_code'] ?? ''})')),
                if ((widget.prefill?.otherAmountsMinor.length ?? 0) > 1) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Other amounts on the bill:',
                        style: TextStyle(
                            color: AppColors.inkSoft, fontSize: 12)),
                  ),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(spacing: 8, runSpacing: 4, children: [
                      for (final minor in widget.prefill!.otherAmountsMinor)
                        ActionChip(
                          label: Text(minorToInputText(minor)),
                          onPressed: () => setState(
                              () => _amount.text = minorToInputText(minor)),
                        ),
                    ]),
                  ),
                ],
                const SizedBox(height: 12),
                InkWell(
                    onTap: () async {
                      final now = DateTime.now();
                      final picked = await showDatePicker(
                          context: context,
                          initialDate: _date,
                          firstDate: DateTime(2000),
                          lastDate: DateTime(now.year, now.month, now.day));
                      if (picked != null) setState(() => _date = picked);
                    },
                    child: InputDecorator(
                        decoration: const InputDecoration(
                            labelText: 'Date',
                            suffixIcon:
                                Icon(Icons.calendar_today_outlined, size: 18)),
                        child: Text(DateFormat('d MMM yyyy').format(_date)))),
                if (!transfer) ...[
                  const SizedBox(height: 12),
                  CategoryField(
                      controller: _category,
                      householdId: widget.householdId,
                      categories: widget.categories,
                      kind: _type == 'income' ? 'income' : 'expense',
                      hint: 'e.g. Groceries, Salary, Rent'),
                ],
                const SizedBox(height: 12),
                TextField(
                    controller: _description,
                    decoration: const InputDecoration(
                        labelText: 'Description (optional)')),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!,
                      style:
                          TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
              ])),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: () {
              final amount = double.tryParse(_amount.text.trim());
              String? problem;
              if (source == null) {
                problem = 'Choose an account.';
              } else if (amount == null || amount <= 0) {
                problem = 'Enter an amount greater than zero.';
              } else if (transfer && _targetId == null) {
                problem = 'Choose the account to transfer to.';
              } else if (!transfer && _category.text.trim().isEmpty) {
                problem = 'Enter a category, for example Groceries.';
              }
              if (problem != null) {
                setState(() => _error = problem);
                return;
              }
              if (source == null || amount == null) return;
              Navigator.pop(
                  context,
                  TransactionInput(
                      type: _type,
                      accountId: _accountId!,
                      transferAccountId: transfer ? _targetId : null,
                      amountMinor: (amount * 100).round(),
                      currency: source['currency_code'] as String,
                      category: transfer ? 'Transfer' : _category.text.trim(),
                      description: _description.text.trim(),
                      date: _date));
            },
            child: const Text('Save transaction'))
      ],
    );
  }
}
