import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/credit_card_statement.dart' show minorToInputText;
import '../models/account_rules.dart';
import '../models/finance_category.dart';
import '../models/usage_ranking.dart';
import '../services/category_service.dart';
import '../models/money_format.dart';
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
      required this.date,
      this.addAnother = false,
      this.repeatMonthly = false});
  final String type, accountId, currency, category, description;
  final String? transferAccountId;
  final int amountMinor;
  final DateTime date;

  /// Saved with "Save & add another": the form opens again, empty.
  final bool addAnother;

  /// "Repeat monthly" was on: the same entry is set up to come back every
  /// month, from a month after [date].
  final bool repeatMonthly;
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
    this.initialType,
    this.initialAccountId,
    this.initialTargetId,
  });
  final List<Map<String, dynamic>> accounts;

  /// 'expense', 'income' or 'transfer' to open on; the most used otherwise.
  final String? initialType;

  /// An account to start from, e.g. the one whose page the form opened on.
  final String? initialAccountId;

  /// For a transfer: the account to send to, e.g. the card being paid.
  final String? initialTargetId;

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

  /// The category chosen.
  String? _subCategory;

  /// A category read from a bill that is not one of the workspace's own.
  String? _extraCategory;

  /// Once the person picks an account or a category themselves, changing
  /// the kind of entry no longer replaces it with the most used one.
  bool _accountChosen = false;
  bool _categoryChosen = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _date = DateTime(now.year, now.month, now.day);
    _categories = [...widget.categories];
    final initialType = widget.initialType;
    if (initialType == 'income' ||
        initialType == 'expense' ||
        initialType == 'transfer') {
      _type = initialType!;
    }
    _accountId = _sourceAccounts.isEmpty
        ? null
        : _sourceAccounts.first['id'] as String;
    final initialAccount = widget.initialAccountId;
    if (initialAccount != null &&
        _sourceAccounts.any((a) => a['id'] == initialAccount)) {
      _accountId = initialAccount;
      _accountChosen = true;
    }
    final prefill = widget.prefill;
    if (prefill != null) {
      _amount.text = prefill.amountText;
      _description.text = prefill.description;
      _category.text = prefill.category;
      _date = DateTime(prefill.date.year, prefill.date.month, prefill.date.day);
      _pickCategoryByName(prefill.category);
    }
    _applyDefaults();
    _targetId = widget.initialTargetId;
    _syncTarget();
  }

  String get _categoryKind => _type == 'income' ? 'income' : 'expense';

  List<FinanceCategory> get _kindCategories =>
      categoriesOfKind(_categories, _categoryKind);

  /// The workspace has categories of this kind, so they are offered as
  /// chips. Without any, the form falls back to typing one in.
  bool get _twoStep => _kindCategories.isNotEmpty;

  /// Selects [name], if it is one of the workspace's. Otherwise it is kept
  /// as it was read, as it would have been saved before.
  void _pickCategoryByName(String name) {
    final key = categoryKey(name);
    if (key.isEmpty) return;
    final match = _kindCategories
        .where((category) => categoryKey(category.name) == key)
        .firstOrNull;
    if (match != null) {
      _subCategory = match.name;
    } else {
      _extraCategory = name.trim();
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
    if (ids.isNotEmpty && (!_accountChosen || !ids.contains(_accountId))) {
      // A loan or an investment is never where spending comes from, so an
      // account chosen for a transfer is swapped when the kind changes.
      _accountId = usage.topAccount(_type, ids) ??
          (ids.contains(_accountId) ? _accountId : ids.first);
    }
    if (!_categoryChosen && _type != 'transfer') {
      _subCategory = usage.topCategory(
          _categoryKind, [for (final c in _kindCategories) c.name]);
    }
  }

  /// The accounts this kind of entry can use: bank, cash, wallet and card
  /// to spend or send from; bank, cash and wallet to receive income.
  List<Map<String, dynamic>> get _sourceAccounts =>
      accountsForEntry(_type, widget.accounts);

  /// The accounts, most used for this kind of entry first.
  List<Map<String, dynamic>> get _rankedAccounts {
    final byId = {
      for (final account in _sourceAccounts) account['id'] as String: account,
    };
    return [
      for (final id in widget.usage.rankAccounts(_type, byId.keys.toList()))
        byId[id]!,
    ];
  }

  /// Up to six categories as chips: the most used, plus the chosen one.
  List<String> get _chipCategories {
    final names = [for (final c in _kindCategories) c.name];
    final ranked = widget.usage.rankCategories(_categoryKind, names);
    final chips = ranked.take(6).toList();
    final chosen = _subCategory;
    if (chosen != null && chosen.isNotEmpty && !chips.contains(chosen)) {
      if (chips.length == 6) chips.removeLast();
      chips.insert(0, chosen);
    }
    return chips;
  }

  Future<void> _moreCategories() async {
    final pick = await pickCategory(
      context,
      categories: _categories,
      kind: _categoryKind,
      selected: _subCategory ?? '',
      suggested: [
        for (final n in widget.usage.rankCategories(
            _categoryKind, [for (final c in _kindCategories) c.name]))
          if (widget.usage.categoryUses(_categoryKind, n) > 0) n,
      ],
    );
    if (pick == null || !mounted) return;
    var name = pick.name.trim();
    if (pick.isNew) {
      try {
        final created = await CategoryService().create(
            householdId: widget.householdId,
            name: name,
            kind: _categoryKind,
            groupName: pick.group);
        if (!mounted) return;
        if (!_categories.any((c) => c.id == created.id)) {
          _categories.add(created);
        }
        name = created.name;
      } catch (error) {
        if (!mounted) return;
        setState(() => _error = 'Could not add that category: $error');
        return;
      }
    }
    setState(() {
      _subCategory = name;
      _categoryChosen = true;
      _error = null;
    });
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
  Map<String, dynamic>? get _target => widget.accounts
      .where((account) => account['id'] == _targetId)
      .firstOrNull;
  void _syncTarget() {
    final eligible = _eligibleTargets;
    if (!eligible.any((item) => item['id'] == _targetId)) {
      _targetId = eligible.isEmpty ? null : eligible.first['id'] as String;
    }
  }

  void _setType(String next) {
    setState(() {
      final kindChanged = (next == 'income') != (_type == 'income');
      _type = next;
      // A category of the other kind does not apply.
      if (kindChanged && widget.prefill == null) _categoryChosen = false;
      _applyDefaults();
      _syncTarget();
      _error = null;
    });
  }

  String _balanceLine(Map<String, dynamic> account) {
    final available = availableToSpendMinor(account);
    if (available == null) return accountTypeOf(account).replaceAll('_', ' ');
    final code = account['currency_code']?.toString() ?? 'INR';
    String money(int minor) {
      try {
        return moneyFormat(code).format(minor / 100);
      } catch (_) {
        return '$code ${(minor / 100).toStringAsFixed(2)}';
      }
    }
    final type = accountTypeOf(account);
    if (type == 'credit_card') return '${money(available)} limit left';
    if (type == 'cash') return '${money(available)} in hand';
    return '${money(available)} available';
  }

  IconData _accountIcon(Map<String, dynamic>? account) =>
      switch (account == null ? '' : accountTypeOf(account)) {
        'credit_card' => Icons.credit_card,
        'cash' => Icons.payments_outlined,
        'wallet' => Icons.account_balance_wallet_outlined,
        'loan' => Icons.request_quote_outlined,
        'investment' => Icons.trending_up,
        'receivable' => Icons.handshake_outlined,
        _ => Icons.account_balance_outlined,
      };

  Future<String?> _chooseAccount(
      String title, List<Map<String, dynamic>> options, String? selected) {
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.7),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Text(title,
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700)),
              ),
              for (final account in options)
                ListTile(
                  leading: Icon(_accountIcon(account), color: AppColors.violet),
                  title: Text(account['name']?.toString() ?? 'Account'),
                  subtitle: Text(_balanceLine(account)),
                  trailing: account['id'] == selected
                      ? const Icon(Icons.check, color: AppColors.violet)
                      : null,
                  onTap: () => Navigator.pop(context, account['id'] as String),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.inkSoft)),
      );

  Widget _accountTile({
    required String label,
    required Map<String, dynamic>? account,
    required VoidCallback? onTap,
    String empty = 'Choose an account',
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label(label),
        Material(
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Color(0xFFD9D6F3)),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: AppColors.violet.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(_accountIcon(account),
                        size: 19, color: AppColors.violet),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(account?['name']?.toString() ?? empty,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 14.5)),
                        if (account != null)
                          Text(_balanceLine(account),
                              style: TextStyle(
                                  color: AppColors.inkSoft, fontSize: 12.5)),
                      ],
                    ),
                  ),
                  const Icon(Icons.expand_more, size: 20),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _choice(String text, bool selected, VoidCallback onTap) {
    return ChoiceChip(
      label: Text(text),
      selected: selected,
      showCheckmark: false,
      selectedColor: AppColors.violet,
      labelStyle: TextStyle(
        color: selected ? Colors.white : AppColors.ink,
        fontWeight: FontWeight.w600,
        fontSize: 13,
      ),
      onSelected: (_) => onTap(),
    );
  }

  /// "Repeat monthly" under the note.
  bool _repeatMonthly = false;

  void _save({bool addAnother = false}) {
    final source = _source;
    final transfer = _type == 'transfer';
    final amount = double.tryParse(_amount.text.trim().replaceAll(',', ''));
    String? problem;
    if (source == null) {
      problem = 'Choose an account.';
    } else if (amount == null || !amount.isFinite || amount <= 0) {
      problem = 'Enter an amount greater than zero.';
    } else if (amount > 1e13) {
      problem = 'That amount is too large.';
    } else if (transfer && _targetId == null) {
      problem = 'Choose the account to transfer to.';
    } else if (!transfer && _twoStep && (_subCategory ?? '').trim().isEmpty) {
      problem = 'Choose a category.';
    } else if (!transfer && !_twoStep && _category.text.trim().isEmpty) {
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
            date: _date,
            addAnother: addAnother,
            repeatMonthly: _repeatMonthly));
  }

  @override
  Widget build(BuildContext context) {
    final source = _source;
    final transfer = _type == 'transfer';
    final today = DateTime.now();
    final todayDay = DateTime(today.year, today.month, today.day);
    final yesterday = todayDay.subtract(const Duration(days: 1));
    final phone = MediaQuery.sizeOf(context).width < 700;
    final symbol = currencySymbol(source?['currency_code']?.toString() ?? 'INR')
        .trim();

    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.prefill != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.violet.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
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
          const SizedBox(height: 14),
        ],
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'expense', label: Text('Expense')),
            ButtonSegment(value: 'income', label: Text('Income')),
            ButtonSegment(value: 'transfer', label: Text('Transfer')),
          ],
          selected: {_type},
          onSelectionChanged: (value) => _setType(value.first),
        ),
        const SizedBox(height: 12),
        Text('Amount',
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.inkSoft)),
        TextField(
          controller: _amount,
          autofocus: widget.prefill == null,
          textAlign: TextAlign.center,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: const TextStyle(
              fontSize: 38, fontWeight: FontWeight.w800, letterSpacing: -1),
          decoration: InputDecoration(
            hintText: '0',
            prefixText: '$symbol ',
            prefixStyle: const TextStyle(
                fontSize: 38, fontWeight: FontWeight.w800, color: AppColors.ink),
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
          ),
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
        ),
        if ((widget.prefill?.otherAmountsMinor.length ?? 0) > 1) ...[
          Text('Other amounts on the bill:',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
          const SizedBox(height: 4),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final minor in widget.prefill!.otherAmountsMinor)
                ActionChip(
                  label: Text(minorToInputText(minor)),
                  onPressed: () =>
                      setState(() => _amount.text = minorToInputText(minor)),
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        if (!transfer && _twoStep) ...[
          _label('Category'),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final name in _chipCategories)
                _choice(name, name == _subCategory, () {
                  setState(() {
                    _subCategory = name;
                    _categoryChosen = true;
                    _error = null;
                  });
                }),
              ActionChip(
                avatar: const Icon(Icons.more_horiz, size: 18),
                label: const Text('More…'),
                onPressed: _moreCategories,
              ),
            ],
          ),
          const SizedBox(height: 14),
        ],
        // No categories set up for this kind: type one in, as before.
        if (!transfer && !_twoStep) ...[
          CategoryField(
              controller: _category,
              householdId: widget.householdId,
              categories: widget.categories,
              kind: _categoryKind,
              hint: 'e.g. Groceries, Salary, Rent'),
          const SizedBox(height: 14),
        ],
        _accountTile(
          label: _type == 'income'
              ? 'Into'
              : transfer
                  ? 'From'
                  : 'Paid from',
          account: source,
          onTap: () async {
            final picked = await _chooseAccount(
                _type == 'income' ? 'Into which account?' : 'From which account?',
                _rankedAccounts,
                _accountId);
            if (picked == null || !mounted) return;
            setState(() {
              _accountId = picked;
              _accountChosen = true;
              _syncTarget();
              _error = null;
            });
          },
        ),
        if (transfer) ...[
          Center(
            child: IconButton(
              tooltip: 'Swap from and to',
              onPressed: _target == null ||
                      !_sourceAccounts.any((a) => a['id'] == _targetId)
                  ? null
                  : () => setState(() {
                        final from = _accountId;
                        _accountId = _targetId;
                        _targetId = from;
                        _syncTarget();
                      }),
              icon: const Icon(Icons.swap_vert, color: AppColors.violet),
            ),
          ),
          _accountTile(
            label: 'To',
            account: _target,
            empty: 'No account to move it to',
            onTap: _eligibleTargets.isEmpty
                ? null
                : () async {
                    final picked = await _chooseAccount(
                        'To which account?', _eligibleTargets, _targetId);
                    if (picked == null || !mounted) return;
                    setState(() => _targetId = picked);
                  },
          ),
          if (_target != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.violet.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                'Shows as ${transferLabel(source == null ? null : accountTypeOf(source), accountTypeOf(_target!))}. '
                'Not counted as spending, so your budget stays the same.',
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ],
        const SizedBox(height: 14),
        _label('When'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _choice('Today', _date == todayDay,
                () => setState(() => _date = todayDay)),
            _choice('Yesterday', _date == yesterday,
                () => setState(() => _date = yesterday)),
            _choice(
              _date == todayDay || _date == yesterday
                  ? 'Pick date'
                  : DateFormat('d MMM yyyy').format(_date),
              _date != todayDay && _date != yesterday,
              () async {
                final picked = await showDatePicker(
                    context: context,
                    initialDate: _date,
                    firstDate: DateTime(2000),
                    lastDate: todayDay);
                if (picked != null) setState(() => _date = picked);
              },
            ),
          ],
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _description,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Note (optional)'),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            if (widget.canScanBill && !transfer) ...[
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () =>
                      Navigator.pop(context, kScanBillRequested),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(42),
                    foregroundColor: AppColors.ink,
                    backgroundColor: Colors.white,
                    side: const BorderSide(color: AppColors.outline),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Icons.receipt_long_outlined, size: 17),
                  label: const Text('Attach bill'),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () =>
                    setState(() => _repeatMonthly = !_repeatMonthly),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(42),
                  foregroundColor:
                      _repeatMonthly ? AppColors.violet : AppColors.ink,
                  backgroundColor: _repeatMonthly
                      ? const Color(0xFFF7F3FF)
                      : Colors.white,
                  side: BorderSide(
                      color: _repeatMonthly
                          ? AppColors.violet
                          : AppColors.outline),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                icon: Icon(
                    _repeatMonthly
                        ? Icons.check_circle_rounded
                        : Icons.autorenew_rounded,
                    size: 17),
                label: Text(
                    _repeatMonthly ? 'Repeats monthly' : 'Repeat monthly'),
              ),
            ),
          ],
        ),
        if (_repeatMonthly)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'From ${DateFormat('d MMM').format(DateTime(_date.year, _date.month + 1, _date.day > 28 ? 28 : _date.day))}, '
              'every month. You confirm each one under Recurring.',
              style: const TextStyle(color: AppColors.inkSoft, fontSize: 12),
            ),
          ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      ],
    );

    final buttons = Row(
      children: [
        if (widget.prefill == null) ...[
          Expanded(
            child: OutlinedButton(
              onPressed: () => _save(addAnother: true),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(50)),
              child: const Text('Save & add another'),
            ),
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: FilledButton(
            onPressed: _save,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
            child: Text(transfer ? 'Save transfer' : 'Save'),
          ),
        ),
      ],
    );

    final body = Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Close',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
              const Expanded(
                child: Text('New entry',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              ),
              if (widget.canScanBill)
                TextButton.icon(
                  onPressed: () => Navigator.pop(context, kScanBillRequested),
                  icon: const Icon(Icons.document_scanner_outlined, size: 18),
                  label: const Text('Scan bill'),
                ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: form,
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: buttons,
          ),
        ),
      ],
    );

    if (phone) {
      return Dialog.fullscreen(
        backgroundColor: AppColors.background,
        child: body,
      );
    }
    return Dialog(
      backgroundColor: AppColors.background,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 780),
        child: body,
      ),
    );
  }
}
