// The forms and other smaller pieces of budget_screen.dart.

part of 'budget_screen.dart';

class _CategorySpend {
  _CategorySpend({required this.category, required this.amount});

  final String category;
  int amount;
  int count = 1;
}

class _BudgetInput {
  const _BudgetInput({
    required this.category,
    required this.limitMinor,
    required this.planScope,
    this.rollover = false,
    this.group = BudgetGroup.flexible,
    this.targetMinor,
    this.targetDate,
  });

  final String category;
  final int limitMinor;
  final String planScope;
  final bool rollover;
  final BudgetGroup group;
  final int? targetMinor;
  final DateTime? targetDate;
}

/// Adding or changing a budget, as a sheet: the amount with suggestions
/// (usual, last month, 20% less), its group, carry-over, and for an
/// occasional cost the target and when it is due.
class _BudgetDialog extends StatefulWidget {
  const _BudgetDialog({
    required this.initialCategory,
    required this.initialAmountMinor,
    required this.suggestedCategories,
    required this.rolloverAvailable,
    required this.initialRollover,
    required this.householdId,
    required this.categories,
    required this.canChoosePlanScope,
    required this.initialPlanScope,
    required this.groupsAvailable,
    required this.initialGroup,
    required this.initialTargetMinor,
    required this.initialTargetDate,
    required this.usualMinor,
    required this.lastMonthMinor,
    required this.monthLabel,
    required this.freeToSpend,
    required this.existingLimitMinor,
    required this.existingGroup,
    required this.money,
  });

  final String initialCategory;
  final int? initialAmountMinor;
  final List<String> suggestedCategories;
  final bool rolloverAvailable;
  final bool initialRollover;
  final String householdId;
  final List<FinanceCategory> categories;
  final bool canChoosePlanScope;
  final String initialPlanScope;
  final bool groupsAvailable;
  final BudgetGroup initialGroup;
  final int? initialTargetMinor;
  final DateTime? initialTargetDate;
  final int usualMinor;
  final int lastMonthMinor;
  final String monthLabel;
  final int freeToSpend;
  final int? existingLimitMinor;
  final BudgetGroup? existingGroup;
  final String Function(int minor) money;

  @override
  State<_BudgetDialog> createState() => _BudgetDialogState();
}

class _BudgetDialogState extends State<_BudgetDialog> {
  late final TextEditingController _categoryController;
  late final TextEditingController _amountController;
  late final TextEditingController _targetController;
  String? _validationError;
  late String _planScope;
  late bool _rollover;
  late BudgetGroup _group;
  DateTime? _targetDate;

  @override
  void initState() {
    super.initState();
    _planScope = widget.initialPlanScope;
    _rollover = widget.initialRollover;
    _group = widget.initialGroup;
    _targetDate = widget.initialTargetDate;
    _categoryController = TextEditingController(text: widget.initialCategory);
    _amountController = TextEditingController(
      text: widget.initialAmountMinor == null
          ? ''
          : _plain(widget.initialAmountMinor!),
    );
    _targetController = TextEditingController(
      text: widget.initialTargetMinor == null
          ? ''
          : _plain(widget.initialTargetMinor!),
    );
  }

  static String _plain(int minor) => minor % 100 == 0
      ? (minor ~/ 100).toString()
      : (minor / 100).toStringAsFixed(2);

  @override
  void dispose() {
    _categoryController.dispose();
    _amountController.dispose();
    _targetController.dispose();
    super.dispose();
  }

  int? get _amountMinor {
    final value = double.tryParse(_amountController.text.trim().replaceAll(',', ''));
    if (value == null || !value.isFinite || value <= 0) return null;
    return (value * 100).round();
  }

  void _use(int minor) => setState(() {
        _amountController.text = _plain(minor);
        _validationError = null;
      });

  void _submit() {
    final category = _categoryController.text.trim();
    final minor = _amountMinor;
    int? target;
    if (category.isEmpty || category.length > 80) {
      setState(() =>
          _validationError = 'Enter a category name (up to 80 characters).');
      return;
    }
    if (minor == null || minor <= 0) {
      setState(
          () => _validationError = 'Enter a budget amount greater than zero.');
      return;
    }
    if (_group == BudgetGroup.occasional &&
        _targetController.text.trim().isNotEmpty) {
      final value =
          double.tryParse(_targetController.text.trim().replaceAll(',', ''));
      if (value == null || value <= 0) {
        setState(() => _validationError = 'The target must be an amount.');
        return;
      }
      target = (value * 100).round();
    }
    Navigator.pop(
      context,
      _BudgetInput(
        category: category,
        limitMinor: minor,
        planScope: _planScope,
        // What is set aside for an occasional cost builds up month to month.
        rollover: _group == BudgetGroup.occasional ? true : _rollover,
        group: _group,
        targetMinor: target,
        targetDate: _group == BudgetGroup.occasional ? _targetDate : null,
      ),
    );
  }

  Widget _chip(String label, int minor) {
    final selected = _amountMinor == minor;
    return ChoiceChip(
      label: Text('$label ${widget.money(minor)}'),
      selected: selected,
      showCheckmark: false,
      selectedColor: AppColors.violet,
      labelStyle: TextStyle(
        color: selected ? Colors.white : AppColors.ink,
        fontWeight: FontWeight.w600,
      ),
      onSelected: (_) => _use(minor),
    );
  }

  /// The category, as one tappable line that opens the usual picker.
  Widget _categoryPicker() {
    final name = _categoryController.text.trim();
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () async {
        final pick = await pickCategory(
          context,
          categories: widget.categories,
          kind: 'expense',
          selected: name,
          canCreate: true,
        );
        if (pick == null || !mounted) return;
        var chosen = pick.name;
        if (pick.isNew) {
          try {
            final created = await CategoryService().create(
              householdId: widget.householdId,
              name: pick.name,
              kind: 'expense',
              groupName: pick.group,
            );
            chosen = created.name;
          } catch (error) {
            if (mounted) {
              setState(() => _validationError = 'Could not add it: $error');
            }
            return;
          }
        }
        if (!mounted) return;
        setState(() {
          _categoryController.text = chosen;
          _validationError = null;
          if (widget.groupsAvailable) _group = guessBudgetGroup(chosen);
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          color: const Color(0xFFF8F7FD),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFE9E6F7)),
        ),
        child: Row(
          children: [
            Icon(name.isEmpty ? Icons.sell_outlined : categoryIconForName(name),
                size: 20, color: AppColors.violet),
            const SizedBox(width: 10),
            Expanded(
              child: Text(name.isEmpty ? 'Choose a category' : name,
                  style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: name.isEmpty ? AppColors.inkSoft : AppColors.ink)),
            ),
            const Icon(Icons.chevron_right_rounded, color: AppColors.inkSoft),
          ],
        ),
      ),
    );
  }

  /// Fixed / Flexible / Occasional, each with a few words under it.
  Widget _groupTile(BudgetGroup group) {
    final on = _group == group;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => setState(() => _group = group),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: on ? const Color(0xFFF3EEFF) : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: on ? AppColors.violet : const Color(0xFFE9E6F7),
              width: on ? 1.5 : 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(budgetGroupLabel(group),
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: on ? AppColors.violet : AppColors.ink)),
            Text(
              switch (group) {
                BudgetGroup.fixed => 'bills, EMIs',
                BudgetGroup.flexible => 'day-to-day',
                BudgetGroup.occasional => 'yearly, festivals',
              },
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 11.5, color: AppColors.inkSoft),
            ),
          ],
        ),
      ),
    );
  }

  /// How "free to spend" changes once this is saved. Only flexible budgets
  /// count there.
  String? get _effect {
    final minor = _amountMinor;
    if (minor == null) return null;
    final before = widget.existingGroup == BudgetGroup.flexible
        ? widget.existingLimitMinor ?? 0
        : 0;
    final after = _group == BudgetGroup.flexible ? minor : 0;
    final change = after - before;
    if (change == 0) return null;
    return 'Free to spend this month becomes '
        '${widget.money(widget.freeToSpend + change)} '
        '(${change > 0 ? '+' : '−'}${widget.money(change.abs())}).';
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.existingLimitMinor != null;
    final name = _categoryController.text.trim();
    final cut = (widget.usualMinor * 0.8).round();
    final effect = _effect;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(editing ? 'Change budget' : 'Add a budget',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.inkSoft)),
              Text(
                editing
                    ? 'Budget for ${widget.initialCategory}'
                    : name.isEmpty
                        ? 'New budget'
                        : 'Budget for $name',
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
              Text('From ${widget.monthLabel}, every month',
                  style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft)),
              const SizedBox(height: 16),
              if (!editing && widget.initialCategory.isEmpty) ...[
                if (widget.categories.isNotEmpty)
                  _categoryPicker()
                else
                  TextField(
                    controller: _categoryController,
                    maxLength: 80,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      labelText: 'Category',
                      hintText: 'e.g. Groceries, Rent, Transport',
                    ),
                    onChanged: (_) => setState(() => _validationError = null),
                  ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _amountController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                style:
                    const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                decoration: const InputDecoration(
                  labelText: 'Amount a month',
                  prefixText: '₹ ',
                ),
                onChanged: (_) => setState(() => _validationError = null),
                onSubmitted: (_) => _submit(),
              ),
              if (widget.usualMinor > 0 || widget.lastMonthMinor > 0) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (widget.usualMinor > 0)
                      _chip('Usual', suggestedBudgetMinor(widget.usualMinor)),
                    if (widget.lastMonthMinor > 0)
                      _chip('Last month', widget.lastMonthMinor),
                    if (cut > 0) _chip('Cut 20%', suggestedBudgetMinor(cut)),
                  ],
                ),
                const SizedBox(height: 6),
                Text('"Usual" is your average over the last 3 months.',
                    style: TextStyle(fontSize: 11.5, color: AppColors.inkSoft)),
              ],
              if (widget.groupsAvailable) ...[
                const SizedBox(height: 16),
                Text('Group',
                    style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (final (i, group) in BudgetGroup.values.indexed) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(child: _groupTile(group)),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  switch (_group) {
                    BudgetGroup.fixed =>
                      'Bills and EMIs that are the same every month.',
                    BudgetGroup.flexible =>
                      'Day-to-day spending. Counts towards free to spend.',
                    BudgetGroup.occasional =>
                      'Set aside each month for a yearly or festival cost. What is saved builds up.',
                  },
                  style: TextStyle(fontSize: 11.5, color: AppColors.inkSoft),
                ),
              ],
              if (_group == BudgetGroup.occasional) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _targetController,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'Target (optional)',
                          prefixText: '₹ ',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final now = DateTime.now();
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: _targetDate ??
                              DateTime(now.year + 1, now.month, 1),
                          firstDate: DateTime(now.year, now.month, 1),
                          lastDate: DateTime(now.year + 10, 12, 31),
                        );
                        if (picked != null) setState(() => _targetDate = picked);
                      },
                      icon: const Icon(Icons.event_outlined, size: 18),
                      label: Text(_targetDate == null
                          ? 'Due date'
                          : DateFormat('MMM yyyy').format(_targetDate!)),
                    ),
                  ],
                ),
              ] else if (widget.rolloverAvailable) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8F7FD),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text("Carry what's left into next month",
                            style: TextStyle(
                                fontWeight: FontWeight.w600, fontSize: 13.5)),
                      ),
                      Switch(
                        value: _rollover,
                        onChanged: (value) =>
                            setState(() => _rollover = value),
                      ),
                    ],
                  ),
                ),
              ],
              if (widget.canChoosePlanScope) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _planScope,
                  decoration:
                      const InputDecoration(labelText: 'Who owns this budget?'),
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
              if (effect != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFECFDF3),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(effect,
                      style: TextStyle(fontSize: 12.5, color: AppColors.ink)),
                ),
              ],
              if (_validationError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _validationError!,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.error, fontSize: 12.5),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 50,
                      child: TextButton(
                        onPressed: () => Navigator.pop(context),
                        style: TextButton.styleFrom(
                          backgroundColor: const Color(0xFFF3F1FB),
                          foregroundColor: AppColors.ink,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                        ),
                        child: const Text('Cancel'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: SizedBox(
                      height: 50,
                      child: FilledButton(
                        onPressed: _submit,
                        style: FilledButton.styleFrom(
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                        ),
                        child: Text(_amountMinor == null
                            ? 'Save budget'
                            : 'Save ${widget.money(_amountMinor!)} a month'),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _IncomePlanDialog extends StatefulWidget {
  const _IncomePlanDialog({
    required this.initialMinor,
    required this.monthLabel,
    required this.currency,
  });

  final int? initialMinor;
  final String monthLabel;
  final String currency;

  @override
  State<_IncomePlanDialog> createState() => _IncomePlanDialogState();
}

class _IncomePlanDialogState extends State<_IncomePlanDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialMinor == null
        ? ''
        : (widget.initialMinor! / 100).toStringAsFixed(2),
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = double.tryParse(_controller.text.trim().replaceAll(',', ''));
    if (value == null || !value.isFinite || value < 0) {
      setState(() => _error = 'Enter an amount of zero or more.');
      return;
    }
    Navigator.pop(context, (value * 100).round());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Expected income, ${widget.monthLabel}'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Expected income (${widget.currency})',
                hintText: 'e.g. 85000',
              ),
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              DialogErrorText(_error!),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Save')),
      ],
    );
  }
}

/// The headline's pace line: the dashed line is an even pace to the budget
/// by the month's end; the solid line is what has been spent so far.
class _PacePainter extends CustomPainter {
  _PacePainter({
    required this.series,
    required this.daysInMonth,
    required this.limit,
    this.picked,
  });

  final List<int> series;
  final int daysInMonth;
  final int limit;

  /// A day picked by touch (1-based), marked with a line and a dot.
  final int? picked;

  @override
  void paint(Canvas canvas, Size size) {
    final top = [limit, ...series].reduce((a, b) => a > b ? a : b);
    if (top <= 0) return;
    double x(int dayIndex) => size.width * dayIndex / daysInMonth;
    double y(int value) => size.height - 4 - (size.height - 8) * value / top;

    final dash = Paint()
      ..color = Colors.white.withValues(alpha: 0.55)
      ..strokeWidth = 2;
    final start = Offset(0, y(0));
    final end = Offset(size.width, y(limit));
    const segments = 36;
    for (var i = 0; i < segments; i += 2) {
      canvas.drawLine(Offset.lerp(start, end, i / segments)!,
          Offset.lerp(start, end, (i + 1) / segments)!, dash);
    }

    if (series.isEmpty) return;
    final line = Paint()
      ..color = Colors.white
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    final path = Path()..moveTo(0, y(0));
    for (var i = 0; i < series.length; i++) {
      path.lineTo(x(i + 1), y(series[i]));
    }
    canvas.drawPath(path, line);
    canvas.drawCircle(Offset(x(series.length), y(series.last)), 5,
        Paint()..color = const Color(0xFFFDE68A));

    final day = picked;
    if (day != null && day >= 1 && day <= series.length) {
      final px = x(day);
      canvas.drawLine(
          Offset(px, 0),
          Offset(px, size.height),
          Paint()
            ..color = Colors.white.withValues(alpha: 0.6)
            ..strokeWidth = 1.5);
      canvas.drawCircle(Offset(px, y(limit * day ~/ daysInMonth)), 4,
          Paint()..color = Colors.white.withValues(alpha: 0.8));
      canvas.drawCircle(
          Offset(px, y(series[day - 1])), 6, Paint()..color = Colors.white);
      canvas.drawCircle(Offset(px, y(series[day - 1])), 3.5,
          Paint()..color = AppColors.violet);
    }
  }

  @override
  bool shouldRepaint(_PacePainter old) =>
      old.series != series ||
      old.limit != limit ||
      old.daysInMonth != daysInMonth ||
      old.picked != picked;
}
