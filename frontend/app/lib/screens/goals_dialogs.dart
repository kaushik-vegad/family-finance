// The forms and other smaller pieces of goals_screen.dart.

part of 'goals_screen.dart';

class _GoalInput {
  const _GoalInput({
    required this.name,
    required this.description,
    required this.targetAmountMinor,
    required this.currency,
    required this.targetDate,
    required this.planScope,
  });

  final String name;
  final String description;
  final int targetAmountMinor;
  final String currency;
  final DateTime? targetDate;
  final String planScope;
}

class _GoalDialog extends StatefulWidget {
  const _GoalDialog({
    required this.currencies,
    required this.initialCurrency,
    this.existing,
    required this.canChoosePlanScope,
    required this.initialPlanScope,
  });

  final List<String> currencies;
  final String initialCurrency;
  final Map<String, dynamic>? existing;
  final bool canChoosePlanScope;
  final String initialPlanScope;

  @override
  State<_GoalDialog> createState() => _GoalDialogState();
}

class _GoalDialogState extends State<_GoalDialog> {
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final TextEditingController _target;
  late String _currency;
  late String _planScope;
  DateTime? _targetDate;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final goal = widget.existing;
    _name = TextEditingController(text: goal?['name']?.toString() ?? '');
    _description =
        TextEditingController(text: goal?['description']?.toString() ?? '');
    final existingTarget = (goal?['target_amount_minor'] as num?)?.toInt();
    _target = TextEditingController(
      text: existingTarget == null
          ? ''
          : (existingTarget / 100).toStringAsFixed(2),
    );
    _currency = widget.currencies.contains(widget.initialCurrency)
        ? widget.initialCurrency
        : widget.currencies.first;
    _planScope = widget.initialPlanScope;
    _targetDate = DateTime.tryParse(goal?['target_date']?.toString() ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _target.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final today = DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: _targetDate ?? today,
      firstDate: DateTime(today.year - 1),
      lastDate: DateTime(today.year + 30),
    );
    if (selected != null) setState(() => _targetDate = selected);
  }

  void _save() {
    final name = _name.text.trim();
    final parsed = double.tryParse(_target.text.trim().replaceAll(',', ''));
    if (name.length < 2 || name.length > 100) {
      setState(
          () => _validationError = 'Enter a goal name (2–100 characters).');
      return;
    }
    if (parsed == null ||
        !parsed.isFinite ||
        parsed <= 0 ||
        (parsed * 100).round() <= 0) {
      setState(
          () => _validationError = 'Enter a target amount greater than zero.');
      return;
    }
    if (_description.text.trim().length > 500) {
      setState(
          () => _validationError = 'Description cannot exceed 500 characters.');
      return;
    }
    Navigator.pop(
      context,
      _GoalInput(
        name: name,
        description: _description.text.trim(),
        targetAmountMinor: (parsed * 100).round(),
        currency: _currency,
        targetDate: _targetDate,
        planScope: _planScope,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null
          ? 'Create savings goal'
          : 'Edit savings goal'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _name,
                maxLength: 100,
                decoration: const InputDecoration(
                  labelText: 'Goal name',
                  hintText: 'e.g. Emergency fund, New car, House deposit',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _description,
                maxLines: 2,
                maxLength: 500,
                decoration: const InputDecoration(
                  labelText: 'Description (optional)',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _target,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Target amount',
                  hintText: 'e.g. 100000',
                ),
              ),
              if (widget.currencies.length > 1) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _currency,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Currency'),
                items: widget.currencies
                    .map((value) => DropdownMenuItem(
                          value: value,
                          child: Text(value),
                        ))
                    .toList(),
                onChanged: widget.existing == null
                    ? (value) => setState(() => _currency = value ?? _currency)
                    : null,
              ),
              ],
              if (widget.canChoosePlanScope) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _planScope,
                  decoration:
                      const InputDecoration(labelText: 'Who owns this goal?'),
                  items: const [
                    DropdownMenuItem(
                        value: 'family',
                        child:
                            Text('Family – stays with the Family Workspace')),
                    DropdownMenuItem(
                        value: 'personal',
                        child: Text('Personal – moves with me if I leave')),
                  ],
                  onChanged: (value) =>
                      setState(() => _planScope = value ?? _planScope),
                ),
              ],
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _pickDate,
                icon: const Icon(Icons.calendar_month_outlined),
                label: Text(_targetDate == null
                    ? 'Set target date (optional)'
                    : DateFormat('d MMM yyyy').format(_targetDate!)),
              ),
              if (_targetDate != null)
                TextButton(
                  onPressed: () => setState(() => _targetDate = null),
                  child: const Text('Clear target date'),
                ),
              if (_validationError != null) ...[
                const SizedBox(height: 8),
                Text(_validationError!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _save,
          child: Text(widget.existing == null ? 'Create goal' : 'Save changes'),
        ),
      ],
    );
  }
}

class _ContributionInput {
  const _ContributionInput({
    required this.amountMinor,
    required this.contributionDate,
    required this.note,
    this.fromAccountId,
    this.method,
    this.toAccountId,
  });

  /// Where the money comes from (bank, cash or wallet); null for an entry
  /// not tied to an account, as before.
  final String? fromAccountId;

  /// 'set_aside', 'moved' or 'invested'.
  final String? method;

  /// For moved or invested: where it goes.
  final String? toAccountId;

  final int amountMinor;
  final DateTime contributionDate;
  final String note;
}

class _ContributionDialog extends StatefulWidget {
  const _ContributionDialog({
    required this.currency,
    required this.goalName,
    required this.accounts,
    this.summary = '',
    this.keptIn = const [],
  });

  final String currency;
  final String goalName;
  final List<Map<String, dynamic>> accounts;

  /// "₹50,000 of ₹1,50,000 · by Oct 2027".
  final String summary;

  /// Where the goal's money already is: account name, amount, method.
  final List<(String, int, String)> keptIn;

  @override
  State<_ContributionDialog> createState() => _ContributionDialogState();
}

class _ContributionDialogState extends State<_ContributionDialog> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  DateTime _date = DateTime.now();
  String? _validationError;
  String? _from;
  String _method = 'set_aside';
  String? _to;

  static const _cashTypes = {'bank', 'cash', 'wallet'};

  List<Map<String, dynamic>> get _sources => [
        for (final a in widget.accounts)
          if (_cashTypes.contains(a['account_type']?.toString()) &&
              a['currency_code'] == widget.currency)
            a,
      ];

  List<Map<String, dynamic>> get _targets => [
        for (final a in widget.accounts)
          if (a['id']?.toString() != _from &&
              a['currency_code'] == widget.currency &&
              (_method == 'invested'
                  ? a['account_type'] == 'investment'
                  : _cashTypes.contains(a['account_type']?.toString())))
            a,
      ];

  @override
  void initState() {
    super.initState();
    _from = _sources.isEmpty ? null : _sources.first['id'].toString();
    _syncTo();
  }

  void _syncTo() {
    final ids = [for (final a in _targets) a['id'].toString()];
    if (!ids.contains(_to)) _to = ids.isEmpty ? null : ids.first;
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (selected != null) setState(() => _date = selected);
  }

  void _save() {
    final parsed = double.tryParse(_amount.text.trim().replaceAll(',', ''));
    if (parsed == null ||
        !parsed.isFinite ||
        parsed <= 0 ||
        (parsed * 100).round() <= 0) {
      setState(() => _validationError = 'Enter an amount greater than zero.');
      return;
    }
    if (_note.text.trim().length > 500) {
      setState(() => _validationError = 'Note cannot exceed 500 characters.');
      return;
    }
    final amount = (parsed * 100).round();
    if (_from != null) {
      final from =
          _sources.where((a) => a['id'].toString() == _from).firstOrNull;
      final balance = (from?['current_balance_minor'] as num?)?.toInt();
      if (balance != null && amount > balance) {
        setState(() => _validationError =
            'Not enough in ${from!['name']}: it has ${_fmt(balance)}.');
        return;
      }
      if (_method != 'set_aside' && _to == null) {
        setState(() => _validationError = _method == 'invested'
            ? 'Add an investment first, or keep it in an account.'
            : 'Choose the account to move it to.');
        return;
      }
    }
    Navigator.pop(
      context,
      _ContributionInput(
        amountMinor: amount,
        contributionDate: _date,
        note: _note.text.trim(),
        fromAccountId: _from,
        method: _from == null ? null : _method,
        toAccountId: _from == null || _method == 'set_aside' ? null : _to,
      ),
    );
  }

  Widget _choice(String value, String title, String detail) {
    final selected = _method == value;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? const Color(0xFFF7F3FF) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
              color: selected ? AppColors.violet : AppColors.outline,
              width: selected ? 2 : 1),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => setState(() {
            _method = value;
            _syncTo();
            _validationError = null;
          }),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 20,
                    color: AppColors.violet),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                      Text(detail,
                          style: const TextStyle(
                              color: AppColors.inkSoft, fontSize: 12.5)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _nameOf(String? id) =>
      widget.accounts
          .where((a) => a['id']?.toString() == id)
          .firstOrNull?['name']
          ?.toString() ??
      'the account';

  String _fmt(int minor) {
    try {
      return moneyFormat(widget.currency,
              decimalDigits: minor % 100 == 0 ? 0 : 2)
          .format(minor / 100);
    } catch (_) {
      return '${widget.currency} ${(minor / 100).toStringAsFixed(2)}';
    }
  }

  int? get _typed {
    final v = double.tryParse(_amount.text.trim().replaceAll(',', ''));
    if (v == null || !v.isFinite || v <= 0) return null;
    return (v * 100).round();
  }

  @override
  Widget build(BuildContext context) {
    final sources = _sources;
    final targets = _targets;
    final from = _sources.where((a) => a['id'].toString() == _from).firstOrNull;
    final available = (from?['current_balance_minor'] as num?)?.toInt();
    final typed = _typed;
    return Padding(
      padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Add money · ${widget.goalName}',
                style: const TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 18)),
            if (widget.summary.isNotEmpty)
              Text(widget.summary,
                  style: const TextStyle(
                      color: AppColors.inkSoft, fontSize: 13)),
            const SizedBox(height: 14),
            TextField(
              controller: _amount,
              autofocus: true,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() => _validationError = null),
              style:
                  const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              decoration: InputDecoration(
                labelText: 'Amount',
                prefixText: currencySymbol(widget.currency),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              initialValue: _from,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'From',
                helperText: available == null
                    ? null
                    : '${_fmt(available)} available',
              ),
              items: [
                for (final a in sources)
                  DropdownMenuItem(
                    value: a['id'].toString(),
                    child: Text(a['name']?.toString() ?? 'Account',
                        overflow: TextOverflow.ellipsis),
                  ),
                const DropdownMenuItem(
                  value: null,
                  child: Text('Not from an account (just record it)'),
                ),
              ],
              onChanged: (v) => setState(() {
                _from = v;
                _syncTo();
                _validationError = null;
              }),
            ),
            if (_from != null) ...[
              const SizedBox(height: 14),
              _choice('set_aside', 'Keep it',
                  'Set aside in ${_nameOf(_from)}. Stays in the account, no '
                      'transfer. No longer counted as spendable.'),
              _choice('moved', 'Move to another account',
                  'Recorded as a transfer, e.g. to a savings account or '
                      'Cash.'),
              _choice('invested', 'Put into an investment',
                  'A transfer into a fund or FD. The goal counts its value '
                      'now.'),
              if (_method != 'set_aside')
                targets.isEmpty
                    ? Text(
                        _method == 'invested'
                            ? 'No investment yet. Add one under Investments.'
                            : 'No other account in this currency.',
                        style: const TextStyle(
                            color: AppColors.negative, fontSize: 13))
                    : DropdownButtonFormField<String>(
                        key: ValueKey('to-$_method-$_from'),
                        initialValue: _to,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'To'),
                        items: [
                          for (final a in targets)
                            DropdownMenuItem(
                              value: a['id'].toString(),
                              child: Text(a['name']?.toString() ?? 'Account',
                                  overflow: TextOverflow.ellipsis),
                            ),
                        ],
                        onChanged: (v) => setState(() => _to = v),
                      ),
            ],
            if (widget.keptIn.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF7F3FF),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  '${widget.goalName} is kept in: '
                  '${[for (final k in widget.keptIn) '${k.$1} ${_fmt(k.$2)}'].join(' · ')}'
                  '. Any mix is fine: cash, bank, wallet, or a SIP.',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _note,
                    maxLength: 500,
                    decoration: const InputDecoration(
                        labelText: 'Note (optional)', counterText: ''),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _pickDate,
                  icon: const Icon(Icons.calendar_today_outlined, size: 16),
                  label: Text(DateFormat('d MMM').format(_date)),
                ),
              ],
            ),
            if (_validationError != null) ...[
              const SizedBox(height: 8),
              Text(_validationError!,
                  style:
                      TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 16),
            SizedBox(
              height: 50,
              child: FilledButton(
                onPressed: _save,
                style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16))),
                child: Text(typed == null ? 'Add money' : 'Add ${_fmt(typed)}'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MilestoneInput {
  const _MilestoneInput({
    required this.title,
    required this.targetAmountMinor,
    required this.targetDate,
  });

  final String title;
  final int targetAmountMinor;
  final DateTime? targetDate;
}

class _MilestoneDialog extends StatefulWidget {
  const _MilestoneDialog({
    required this.currency,
    required this.goalTargetMinor,
  });

  final String currency;
  final int goalTargetMinor;

  @override
  State<_MilestoneDialog> createState() => _MilestoneDialogState();
}

class _MilestoneDialogState extends State<_MilestoneDialog> {
  final _title = TextEditingController();
  final _amount = TextEditingController();
  DateTime? _targetDate;
  String? _validationError;

  @override
  void dispose() {
    _title.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final today = DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: _targetDate ?? today,
      firstDate: DateTime(today.year - 1),
      lastDate: DateTime(today.year + 30),
    );
    if (selected != null) setState(() => _targetDate = selected);
  }

  void _save() {
    final title = _title.text.trim();
    final parsed = double.tryParse(_amount.text.trim().replaceAll(',', ''));
    if (title.length < 2 || title.length > 100) {
      setState(() =>
          _validationError = 'Enter a milestone name (2–100 characters).');
      return;
    }
    if (parsed == null ||
        !parsed.isFinite ||
        parsed <= 0 ||
        (parsed * 100).round() <= 0) {
      setState(() =>
          _validationError = 'Enter a milestone amount greater than zero.');
      return;
    }
    final minor = (parsed * 100).round();
    if (minor > widget.goalTargetMinor) {
      setState(() =>
          _validationError = 'Milestone amount cannot exceed the goal target.');
      return;
    }
    Navigator.pop(
      context,
      _MilestoneInput(
        title: title,
        targetAmountMinor: minor,
        targetDate: _targetDate,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add milestone'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _title,
              maxLength: 100,
              decoration: const InputDecoration(
                labelText: 'Milestone name',
                hintText: 'e.g. First 25% saved',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amount,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Checkpoint amount (${widget.currency})',
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _pickDate,
              icon: const Icon(Icons.calendar_month_outlined),
              label: Text(_targetDate == null
                  ? 'Target date (optional)'
                  : DateFormat('d MMM yyyy').format(_targetDate!)),
            ),
            if (_targetDate != null)
              TextButton(
                onPressed: () => setState(() => _targetDate = null),
                child: const Text('Clear date'),
              ),
            if (_validationError != null) ...[
              const SizedBox(height: 8),
              Text(_validationError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Add milestone')),
      ],
    );
  }
}
