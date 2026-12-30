import '../services/perf_log.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/finance_category.dart';
import '../models/money_format.dart';
import '../services/category_service.dart';
import '../widgets/category_field.dart';
import '../widgets/skeleton.dart';

/// Manage the expense and income categories of one workspace.
///
/// Categories are added or hidden, never renamed or deleted, because existing
/// transactions, budgets and recurring schedules refer to them by name.
class CategoriesScreen extends StatefulWidget {
  const CategoriesScreen({
    super.key,
    required this.householdId,
    required this.role,
    this.searchOpen = false,
  });

  final String householdId;
  final String role;

  /// Opened from the magnifier in the top bar.
  final bool searchOpen;

  @override
  State<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends State<CategoriesScreen> {
  final CategoryService _service = CategoryService();

  List<FinanceCategory> _all = [];
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String _kind = 'expense';
  String _query = '';
  bool _showHidden = false;
  final _searchController = TextEditingController();

  bool get _canEdit => widget.role != 'viewer';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant CategoriesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.householdId != widget.householdId) _load();
    if (oldWidget.searchOpen && !widget.searchOpen) {
      _searchController.clear();
      _query = '';
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// This month's total and number of entries per category (lower case).
  Map<String, (int, int)> _month = const {};
  String _currency = 'INR';

  Future<void> _loadMonth() async {
    final now = DateTime.now();
    try {
      final client = Supabase.instance.client;
      final rows = await client
          .from('transactions')
          .select('id, category_name, amount_minor, currency_code, '
              'transaction_type, reversal_of_id')
          .eq('household_id', widget.householdId)
          .neq('transaction_type', 'transfer')
          .gte('transaction_date',
              DateFormat('yyyy-MM-dd').format(DateTime(now.year, now.month)));
      final reversed = {
        for (final r in rows)
          if (r['reversal_of_id'] != null) r['reversal_of_id'].toString(),
      };
      final totals = <String, (int, int)>{};
      for (final r in rows) {
        if (r['reversal_of_id'] != null ||
            reversed.contains(r['id']?.toString())) {
          continue;
        }
        final key = (r['category_name'] ?? '').toString().trim().toLowerCase();
        final (sum, count) = totals[key] ?? (0, 0);
        totals[key] =
            (sum + ((r['amount_minor'] as num?)?.toInt() ?? 0), count + 1);
        _currency = r['currency_code']?.toString() ?? _currency;
      }
      if (mounted) setState(() => _month = totals);
    } catch (failure) {
      noteProblem('categories: loadMonth', failure);
      // The amounts are a nicety; the list works without them.
    }
  }

  Future<void> _load() async {
    _loadMonth();
    setState(() {
      _loading = _all.isEmpty;
      _error = null;
    });
    try {
      var list = await _service.load(widget.householdId);
      if (list.isEmpty && _canEdit) {
        await _service.addDefaultsAndImport(widget.householdId);
        list = await _service.load(widget.householdId);
      }
      if (!mounted) return;
      setState(() {
        _all = list;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = _service.describeError(error);
        _loading = false;
      });
    }
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function() action, {String? success}) async {
    setState(() => _busy = true);
    try {
      await action();
      if (success != null) _message(success);
      await _load();
    } catch (error) {
      _message('Could not update categories: ${_service.describeError(error)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _add() async {
    final groups = categoriesOfKind(_all, _kind, includeHidden: true)
        .map((c) => (c.groupName ?? '').trim())
        .where((g) => g.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final result = await showDialog<_NewCategory>(
      context: context,
      builder: (_) => _AddCategoryDialog(kind: _kind, groups: groups),
    );
    if (result == null) return;
    if (categoryNameExists(_all, result.name, _kind)) {
      _message('That category already exists. Check the hidden ones too.');
      return;
    }
    await _run(
      () async {
        await _service.create(
          householdId: widget.householdId,
          name: result.name,
          kind: _kind,
          groupName: result.group,
        );
      },
      success: 'Added "${result.name}".',
    );
  }

  Future<void> _importAndAddDefaults() async {
    await _run(() async {
      final added = await _service.addDefaultsAndImport(widget.householdId);
      _message(added == 0
          ? 'Everything is already in the list.'
          : 'Added $added ${added == 1 ? 'category' : 'categories'}.');
    });
  }

  String _moneyText(int minor) {
    try {
      return moneyFormat(_currency, decimalDigits: 0).format(minor / 100);
    } catch (_) {
      return '$_currency ${(minor / 100).toStringAsFixed(0)}';
    }
  }

  Widget _categoryRow(FinanceCategory category, bool last) {
    final on = category.isActive;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border: last
            ? null
            : const Border(bottom: BorderSide(color: AppColors.outline)),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: on ? AppColors.background : Colors.transparent,
              borderRadius: BorderRadius.circular(13),
              border: on ? null : Border.all(color: AppColors.outline),
            ),
            child: Icon(categoryIcon(category.icon),
                size: 20,
                color: on ? AppColors.violet : AppColors.inkSoft),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  category.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: on ? AppColors.ink : AppColors.inkSoft,
                  ),
                ),
                if ((_month[category.name.trim().toLowerCase()]?.$2 ?? 0) > 0)
                  Text(
                    '${_month[category.name.trim().toLowerCase()]!.$2} '
                    'this month',
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12),
                  ),
              ],
            ),
          ),
          if ((_month[category.name.trim().toLowerCase()]?.$1 ?? 0) > 0)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                _moneyText(_month[category.name.trim().toLowerCase()]!.$1),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          if (!on)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(99),
              ),
              child: const Text('Hidden',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AppColors.inkSoft)),
            ),
          if (_canEdit)
            Switch(
              value: on,
              onChanged: _busy
                  ? null
                  : (value) => _run(() => _service.setActive(category.id, value)),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = searchCategories(
      categoriesOfKind(_all, _kind, includeHidden: _showHidden),
      _query,
    );
    final groups = groupCategories(visible);
    final hiddenCount =
        categoriesOfKind(_all, _kind, includeHidden: true).length -
            categoriesOfKind(_all, _kind).length;

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: _canEdit
          ? FloatingActionButton(
              onPressed: _busy || _loading ? null : _add,
              tooltip: 'Add category',
              child: const Icon(Icons.add, size: 28),
            )
          : null,
      body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 96),
          children: [
            const ScreenTitle(
              title: 'Categories',
              subtitle:
                  'One list used by transactions, budgets and recurring items.',
            ),
            const SizedBox(height: 16),
            if (widget.searchOpen) ...[
              TextField(
                controller: _searchController,
                autofocus: true,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: 'Search categories',
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                          icon: const Icon(Icons.close),
                        ),
                ),
                onChanged: (value) => setState(() => _query = value),
              ),
              const SizedBox(height: 12),
            ],
            Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ChoiceChip(
                          label: const Text('Expense'),
                          selected: _kind == 'expense',
                          onSelected: (_) => setState(() => _kind = 'expense'),
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: const Text('Income'),
                          selected: _kind == 'income',
                          onSelected: (_) => setState(() => _kind = 'income'),
                        ),
                        if (hiddenCount > 0 || _showHidden) ...[
                          const SizedBox(width: 8),
                          FilterChip(
                            label: Text('Show hidden ($hiddenCount)'),
                            selected: _showHidden,
                            onSelected: (value) =>
                                setState(() => _showHidden = value),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (_canEdit)
                  PopupMenuButton<String>(
                    tooltip: 'More',
                    icon: const Icon(Icons.more_vert),
                    enabled: !_busy && !_loading,
                    onSelected: (value) {
                      if (value == 'missing') _importAndAddDefaults();
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'missing',
                        child: ListTile(
                          leading: Icon(Icons.playlist_add),
                          title: Text('Find missing categories'),
                          subtitle: Text(
                              'Adds the standard list and any name already '
                              'used in transactions, budgets or recurring '
                              'items'),
                          contentPadding: EdgeInsets.zero,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 16),
            if (_loading)
              const SkeletonPage(SkeletonLayout.list,
                  withTitle: false, scrollable: false)
            else if (_error != null)
              SoftCard(
                padding: const EdgeInsets.all(20),
                child: Padding(
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      const Icon(Icons.cloud_off_outlined, size: 36),
                      const SizedBox(height: 8),
                      SelectableText(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _load,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Try again'),
                      ),
                    ],
                  ),
                ),
              )
            else if (visible.isEmpty)
              SoftCard(
                padding: const EdgeInsets.all(32),
                child: const Center(
                  child: Text('No categories found.',
                      style: TextStyle(color: AppColors.inkSoft)),
                ),
              )
            else
              for (final group in groups) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 18, 4, 10),
                  child: Row(
                    children: [
                      CardTitle(group.key),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(color: AppColors.outline),
                        ),
                        child: Text('${group.value.length}',
                            style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: AppColors.inkSoft)),
                      ),
                    ],
                  ),
                ),
                SoftCard(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Column(
                    children: [
                      for (var i = 0; i < group.value.length; i++)
                        _categoryRow(
                            group.value[i], i == group.value.length - 1),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
              ],
            const SizedBox(height: 20),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(20),
                border:
                    Border.all(color: AppColors.outline.withValues(alpha: 0.9)),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline, size: 15, color: AppColors.inkSoft),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Hidden categories stay on past transactions and budgets but are not offered when adding new ones. '
                      'Categories are never renamed or deleted, so your history stays intact.',
                      style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

class _NewCategory {
  const _NewCategory(this.name, this.group);
  final String name;
  final String group;
}

class _AddCategoryDialog extends StatefulWidget {
  const _AddCategoryDialog({required this.kind, required this.groups});

  final String kind;
  final List<String> groups;

  @override
  State<_AddCategoryDialog> createState() => _AddCategoryDialogState();
}

class _AddCategoryDialogState extends State<_AddCategoryDialog> {
  final _name = TextEditingController();
  final _group = TextEditingController(text: 'My categories');
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _group.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isEmpty || name.length > 80) {
      setState(() => _error = 'Enter a name (up to 80 characters).');
      return;
    }
    final group = _group.text.trim();
    if (group.length > 60) {
      setState(() => _error = 'The group name is too long.');
      return;
    }
    Navigator.pop(context, _NewCategory(name, group));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
          widget.kind == 'income' ? 'Add income category' : 'Add expense category'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              maxLength: 80,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Name'),
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _group,
              decoration: const InputDecoration(labelText: 'Group'),
            ),
            if (widget.groups.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final group in widget.groups)
                    ActionChip(
                      label: Text(group),
                      onPressed: () => setState(() => _group.text = group),
                    ),
                ],
              ),
            ],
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
        FilledButton(onPressed: _submit, child: const Text('Add')),
      ],
    );
  }
}
