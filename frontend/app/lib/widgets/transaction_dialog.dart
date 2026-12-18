import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/credit_card_statement.dart' show minorToInputText;
import '../models/account_rules.dart';
import '../models/finance_category.dart';
import '../models/usage_ranking.dart';
import '../services/category_service.dart';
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
    this.usage = UsageRanking.empty,
  });
  final List<Map<String, dynamic>> accounts;

  /// What this person uses most, so the form opens with it chosen and the
  /// accounts listed most used first.
  final UsageRanking usage;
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

  /// The categories on offer, with any added from this form.
  late List<FinanceCategory> _categories;

  /// The main category and the sub-category chosen in it.
  String? _group;
  String? _subCategory;

  /// A category read from a bill that is not one of the workspace's own.
  String? _extraCategory;

  /// Once the person picks an account or a category themselves, changing
  /// the kind of entry no longer replaces it with the most used one.
  bool _accountChosen = false;
  bool _categoryChosen = false;

  static const String _newSubCategory = '__new_sub_category__';
  static const String _otherGroup = 'Other';

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _date = DateTime(now.year, now.month, now.day);
    _categories = [...widget.categories];
    _accountId = _sourceAccounts.first['id'] as String;
    final prefill = widget.prefill;
    if (prefill != null) {
      _amount.text = prefill.amountText;
      _description.text = prefill.description;
      _category.text = prefill.category;
      _date = DateTime(prefill.date.year, prefill.date.month, prefill.date.day);
      _pickCategoryByName(prefill.category);
    }
    _applyDefaults();
    _syncTarget();
  }

  String get _categoryKind => _type == 'income' ? 'income' : 'expense';

  List<FinanceCategory> get _kindCategories =>
      categoriesOfKind(_categories, _categoryKind);

  /// The workspace has categories of this kind, so they are picked in two
  /// steps. Without any, the form falls back to typing one in.
  bool get _twoStep => _kindCategories.isNotEmpty;

  String _groupOf(FinanceCategory category) {
    final group = (category.groupName ?? '').trim();
    return group.isEmpty ? _otherGroup : group;
  }

  List<String> get _groups {
    final groups = [
      for (final entry in groupCategories(_kindCategories)) entry.key,
    ];
    if (_extraCategory != null && !groups.contains(_otherGroup)) {
      groups.add(_otherGroup);
    }
    return groups;
  }

  List<String> _subCategoriesOf(String? group) => [
        for (final category in _kindCategories)
          if (_groupOf(category) == group) category.name,
        if (group == _otherGroup && _extraCategory != null) _extraCategory!,
      ];

  /// Selects [name] and its main category, if it is one of the workspace's.
  /// Otherwise it is kept under Other, as it would have been saved before.
  void _pickCategoryByName(String name) {
    final key = categoryKey(name);
    if (key.isEmpty) return;
    final match = _kindCategories
        .where((category) => categoryKey(category.name) == key)
        .firstOrNull;
    if (match != null) {
      _group = _groupOf(match);
      _subCategory = match.name;
    } else {
      _extraCategory = name.trim();
      _group = _otherGroup;
      _subCategory = _extraCategory;
    }
    _categoryChosen = true;
  }

  /// The most used account and category for this kind of entry, unless the
  /// person or a bill has already chosen them.
  void _applyDefaults() {
    final usage = widget.usage;
    final ids = [
      for (final account in _sourceAccounts) account['id'] as String,
    ];
    if (!_accountChosen || !ids.contains(_accountId)) {
      // A loan or an investment is never where spending comes from, so an
      // account chosen for a transfer is swapped when the kind changes.
      _accountId = usage.topAccount(_type, ids) ??
          (ids.contains(_accountId) ? _accountId : ids.first);
    }
    if (!_categoryChosen && _type != 'transfer') {
      final top = usage.topCategory(
          _categoryKind, [for (final c in _kindCategories) c.name]);
      final match = top == null
          ? null
          : _kindCategories.where((c) => c.name == top).firstOrNull;
      _group = match == null ? null : _groupOf(match);
      _subCategory = match?.name;
    }
  }

  /// The accounts, most used for this kind of entry first.
  /// The accounts this kind of entry can use: bank, cash, wallet and card
  /// to spend or send from; bank, cash and wallet to receive income.
  List<Map<String, dynamic>> get _sourceAccounts =>
      accountsForEntry(_type, widget.accounts);

  List<Map<String, dynamic>> get _rankedAccounts {
    final byId = {
      for (final account in _sourceAccounts) account['id'] as String: account,
    };
    return [
      for (final id in widget.usage.rankAccounts(_type, byId.keys.toList()))
        byId[id]!,
    ];
  }

  void _chooseGroup(String? group) {
    if (group == null) return;
    final subs = _subCategoriesOf(group);
    setState(() {
      _group = group;
      _categoryChosen = true;
      // The one used most in this group, or its first.
      _subCategory = widget.usage.topCategory(_categoryKind, subs) ??
          (subs.isEmpty ? null : subs.first);
      _error = null;
    });
  }

  Future<void> _chooseSubCategory(String? name) async {
    if (name == null) return;
    if (name != _newSubCategory) {
      setState(() {
        _subCategory = name;
        _categoryChosen = true;
        _error = null;
      });
      return;
    }
    final group = _group ?? _otherGroup;
    final typed = await _askNewSubCategory(group);
    if (typed == null || !mounted) {
      // Put the dropdown back on what was chosen before.
      setState(() {});
      return;
    }
    try {
      final created = await CategoryService().create(
        householdId: widget.householdId,
        name: typed,
        kind: _categoryKind,
        groupName: group == _otherGroup ? null : group,
      );
      if (!mounted) return;
      setState(() {
        if (!_categories.any((c) => c.id == created.id)) {
          _categories.add(created);
        }
        _group = _groupOf(created);
        _subCategory = created.name;
        _categoryChosen = true;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Could not add that sub-category: $error');
    }
  }

  Future<String?> _askNewSubCategory(String group) {
    final name = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('New sub-category in $group'),
        content: TextField(
          controller: name,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Name'),
          onSubmitted: (value) {
            if (value.trim().isNotEmpty) {
              Navigator.pop(dialogContext, value.trim());
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final value = name.text.trim();
              if (value.isNotEmpty) Navigator.pop(dialogContext, value);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    ).whenComplete(name.dispose);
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
                    isExpanded: true,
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
                          final next = value ?? 'expense';
                          final kindChanged = (next == 'income') !=
                              (_type == 'income');
                          _type = next;
                          // A category of the other kind does not apply.
                          if (kindChanged && widget.prefill == null) {
                            _categoryChosen = false;
                          }
                          _applyDefaults();
                          _syncTarget();
                        })),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                    // Rebuilt when the most used account is chosen for a new
                    // kind of entry, so the field shows it.
                    key: ValueKey('account-$_type-$_accountId'),
                    initialValue: _accountId,
                    // A long account name is cut short rather than pushing
                    // the field off the edge of a narrow phone.
                    isExpanded: true,
                    decoration: InputDecoration(
                        labelText:
                            _type == 'income' ? 'Into account' : 'From account'),
                    items: _rankedAccounts
                        .map((account) => DropdownMenuItem(
                            value: account['id'] as String,
                            child: Text(
                                '${account['name']} · ${account['currency_code']}',
                                overflow: TextOverflow.ellipsis)))
                        .toList(),
                    onChanged: (value) => setState(() {
                          _accountId = value;
                          _accountChosen = true;
                          _syncTarget();
                        })),
                if (transfer) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                      initialValue: _targetId,
                      isExpanded: true,
                      decoration:
                          const InputDecoration(labelText: 'To account'),
                      items: _eligibleTargets
                          .map((account) => DropdownMenuItem(
                              value: account['id'] as String,
                              child: Text(account['name'] as String,
                                  overflow: TextOverflow.ellipsis)))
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
                if (!transfer && _twoStep) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    key: ValueKey('group-$_type-$_group'),
                    initialValue: _groups.contains(_group) ? _group : null,
                    isExpanded: true,
                    decoration:
                        const InputDecoration(labelText: 'Category'),
                    items: [
                      for (final group in _groups)
                        DropdownMenuItem(value: group, child: Text(group)),
                    ],
                    onChanged: _chooseGroup,
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    key: ValueKey(
                        'sub-$_type-$_group-$_subCategory-${_categories.length}'),
                    initialValue: _subCategoriesOf(_group).contains(_subCategory)
                        ? _subCategory
                        : null,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: 'Sub-category',
                      helperText: _group == null
                          ? 'Choose a category first'
                          : null,
                    ),
                    items: _group == null
                        ? const []
                        : [
                            for (final name in _subCategoriesOf(_group))
                              DropdownMenuItem(
                                value: name,
                                child: Text(name,
                                    overflow: TextOverflow.ellipsis),
                              ),
                            const DropdownMenuItem(
                              value: _newSubCategory,
                              child: Text(
                                '+ New sub-category',
                                style: TextStyle(
                                  color: AppColors.violet,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                    onChanged: _group == null ? null : _chooseSubCategory,
                  ),
                ],
                // No categories set up for this kind: type one in, as before.
                if (!transfer && !_twoStep) ...[
                  const SizedBox(height: 12),
                  CategoryField(
                      controller: _category,
                      householdId: widget.householdId,
                      categories: widget.categories,
                      kind: _categoryKind,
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
              } else if (!transfer &&
                  _twoStep &&
                  (_subCategory ?? '').trim().isEmpty) {
                problem = 'Choose a category and a sub-category.';
              } else if (!transfer &&
                  !_twoStep &&
                  _category.text.trim().isEmpty) {
                problem = 'Enter a category, for example Groceries.';
              }
              if (problem == null && source != null && amount != null &&
                  _type != 'income') {
                problem = overspendProblem(source, (amount * 100).round());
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
                      category: transfer
                          ? 'Transfer'
                          : _twoStep
                              ? _subCategory!.trim()
                              : _category.text.trim(),
                      description: _description.text.trim(),
                      date: _date));
            },
            child: const Text('Save transaction'))
      ],
    );
  }
}
