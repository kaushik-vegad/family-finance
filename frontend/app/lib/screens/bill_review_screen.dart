// Review a scanned bill before it is saved: tick the lines to keep, check the
// category of each, and choose how to record them.

import 'package:material_ui/material_ui.dart';

import '../models/bill_parser.dart';
import '../models/bill_review.dart';
import '../models/finance_category.dart';
import '../models/money_format.dart';
import '../services/category_service.dart';
import '../services/on_device_ai.dart';
import '../theme/app_theme.dart';
import '../widgets/category_field.dart';

/// What the person settled on.
class BillReviewResult {
  const BillReviewResult({
    required this.lines,
    required this.mode,
    required this.entries,
  });

  final List<ReviewLine> lines;
  final BillSaveMode mode;
  final List<PlannedEntry> entries;

  int get totalMinor => entries.fold<int>(0, (s, e) => s + e.amountMinor);

  /// The category with the most money in it, for the form.
  String get mainCategory => entries.isEmpty
      ? ''
      : entries.reduce((a, b) => b.amountMinor > a.amountMinor ? b : a).category;
}

/// Opens the review. Returns null when the person backs out.
Future<BillReviewResult?> showBillReview(
  BuildContext context, {
  required ParsedBill bill,
  required List<ReviewLine> lines,
  required List<FinanceCategory> categories,
  required String currency,
  required String householdId,
  required bool canCreateCategories,
  required String fallbackCategory,
}) {
  return Navigator.of(context).push<BillReviewResult>(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => BillReviewScreen(
      bill: bill,
      lines: lines,
      categories: categories,
      currency: currency,
      householdId: householdId,
      canCreateCategories: canCreateCategories,
      fallbackCategory: fallbackCategory,
    ),
  ));
}

class BillReviewScreen extends StatefulWidget {
  const BillReviewScreen({
    super.key,
    required this.bill,
    required this.lines,
    required this.categories,
    required this.currency,
    required this.householdId,
    required this.canCreateCategories,
    required this.fallbackCategory,
  });

  final ParsedBill bill;
  final List<ReviewLine> lines;
  final List<FinanceCategory> categories;
  final String currency;
  final String householdId;
  final bool canCreateCategories;
  final String fallbackCategory;

  @override
  State<BillReviewScreen> createState() => _BillReviewScreenState();
}

class _BillReviewScreenState extends State<BillReviewScreen> {
  late final List<FinanceCategory> _categories = [...widget.categories];
  BillSaveMode _mode = BillSaveMode.byCategory;

  /// True while the phone's own AI is suggesting categories.
  bool _aiWorking = false;
  int _aiFilled = 0;

  @override
  void initState() {
    super.initState();
    _askOnDeviceAi();
  }

  /// On phones with Google's on-device model, asks it about the lines that
  /// have no category of their own yet. Nothing leaves the phone, and lines
  /// the person has already touched are left alone.
  Future<void> _askOnDeviceAi() async {
    final ask = linesForAi(_lines);
    if (ask.isEmpty) return;
    if (!await OnDeviceAi.instance.ready() || !mounted) return;
    final names = [
      for (final c in categoriesOfKind(_categories, 'expense')) c.name,
    ];
    if (names.isEmpty) return;
    setState(() => _aiWorking = true);
    final answer = await OnDeviceAi.instance.generate(billCategoryPrompt(
      lines: _lines,
      ask: ask,
      categories: names,
      shop: _shop,
    ));
    if (!mounted) return;
    final found = answer == null
        ? const <int, String>{}
        : parseBillCategoryAnswer(answer, asked: ask, categories: names);
    setState(() {
      _aiWorking = false;
      for (final entry in found.entries) {
        final line = _lines[entry.key];
        // Only guesses are replaced; anything the person picked while the
        // model was thinking stays.
        if (line.source != LineCategorySource.none &&
            line.source != LineCategorySource.bill &&
            line.source != LineCategorySource.billReader) {
          continue;
        }
        line
          ..category = entry.value
          ..source = LineCategorySource.ai;
        _aiFilled++;
      }
    });
  }

  List<ReviewLine> get _lines => widget.lines;

  String _money(int minor) {
    try {
      return moneyFormat(widget.currency).format(minor / 100);
    } catch (_) {
      return '${widget.currency} ${(minor / 100).toStringAsFixed(2)}';
    }
  }

  String get _shop =>
      (widget.bill.sellerName ?? widget.bill.merchant ?? '').trim();

  List<PlannedEntry> get _plan => planBillEntries(
        lines: _lines,
        billTotalMinor: widget.bill.totalMinor,
        mode: _mode,
        shopName: _shop,
        fallbackCategory: widget.fallbackCategory,
      );

  int get _linesTotal => _lines.fold<int>(0, (s, l) => s + l.amountMinor);

  Future<void> _chooseCategory(int index) async {
    final line = _lines[index];
    final pick = await pickCategory(
      context,
      categories: _categories,
      kind: 'expense',
      selected: line.category,
      canCreate: widget.canCreateCategories,
    );
    if (pick == null || !mounted) return;
    var name = pick.name.trim();
    if (pick.isNew) {
      try {
        final created = await CategoryService().create(
            householdId: widget.householdId, name: name, kind: 'expense');
        _categories.add(created);
        name = created.name;
      } catch (error) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not add the category: $error')));
        return;
      }
    }
    if (!mounted) return;
    // The same item further down the bill usually belongs with it too.
    final key = billItemKey(line.description);
    setState(() {
      line
        ..category = name
        ..source = LineCategorySource.chosen;
      if (key.isEmpty) return;
      for (final other in _lines) {
        if (other.source != LineCategorySource.chosen &&
            other.source != LineCategorySource.remembered &&
            billItemKey(other.description) == key) {
          other
            ..category = name
            ..source = LineCategorySource.chosen;
        }
      }
    });
  }

  void _setAll(bool value) {
    setState(() {
      for (final line in _lines) {
        line.selected = value;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final selected = _lines.where((l) => l.selected).length;
    final total = plan.fold<int>(0, (s, e) => s + e.amountMinor);
    final billTotal = widget.bill.totalMinor;
    final extra = billTotal == null ? 0 : billTotal - _linesTotal;
    final allSelected = selected == _lines.length;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Review bill'),
            if (_shop.isNotEmpty)
              Text(_shop,
                  style: const TextStyle(
                      fontSize: 12.5, color: AppColors.inkSoft)),
          ],
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 120),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Selected',
                                style: TextStyle(
                                    fontSize: 12.5, color: AppColors.inkSoft)),
                            Text(_money(total),
                                style: const TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.ink)),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          const Text('Bill total',
                              style: TextStyle(
                                  fontSize: 12.5, color: AppColors.inkSoft)),
                          Text(_money(billTotal ?? _linesTotal),
                              style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.inkSoft)),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '$selected of ${_lines.length} lines ticked'
                    '${extra == 0 ? '' : extra > 0 ? ' · ${_money(extra)} of charges and tax shared across them' : ' · ${_money(-extra)} discount shared across them'}',
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.inkSoft),
                  ),
                  if (_aiWorking || _aiFilled > 0) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        if (_aiWorking)
                          const SizedBox(
                              width: 14,
                              height: 14,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2))
                        else
                          const Icon(Icons.auto_awesome,
                              size: 16, color: AppColors.violet),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _aiWorking
                                ? "Your phone's AI is suggesting categories…"
                                : "Your phone's AI suggested $_aiFilled "
                                    '${_aiFilled == 1 ? 'category' : 'categories'}. Please check them.',
                            style: const TextStyle(
                                fontSize: 12.5, color: AppColors.inkSoft),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  const Text('Save as',
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.inkSoft)),
                  const SizedBox(height: 6),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<BillSaveMode>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(
                            value: BillSaveMode.one, label: Text('One entry')),
                        ButtonSegment(
                            value: BillSaveMode.byCategory,
                            label: Text('Per category')),
                        ButtonSegment(
                            value: BillSaveMode.eachLine,
                            label: Text('Per line')),
                      ],
                      selected: {_mode},
                      onSelectionChanged: (value) =>
                          setState(() => _mode = value.first),
                    ),
                  ),
                  if (plan.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      plan.length == 1
                          ? 'Saves 1 entry: ${plan.first.category} ${_money(plan.first.amountMinor)}'
                          : 'Saves ${plan.length} entries'
                              '${_mode == BillSaveMode.byCategory ? ': ${plan.take(4).map((e) => '${e.category} ${_money(e.amountMinor)}').join(', ')}${plan.length > 4 ? '…' : ''}' : ''}',
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.ink),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 2),
            child: Row(
              children: [
                const Expanded(
                  child: Text('Lines on the bill',
                      style: TextStyle(
                          fontWeight: FontWeight.w600, color: AppColors.ink)),
                ),
                TextButton(
                  onPressed: () => _setAll(!allSelected),
                  child: Text(allSelected ? 'Select none' : 'Select all'),
                ),
              ],
            ),
          ),
          Card(
            child: Column(
              children: [
                for (var i = 0; i < _lines.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _lineRow(i),
                ],
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton(
            onPressed: plan.isEmpty
                ? null
                : () => Navigator.pop(
                      context,
                      BillReviewResult(
                          lines: _lines, mode: _mode, entries: plan),
                    ),
            child: Text(plan.isEmpty
                ? 'Tick at least one line'
                : 'Continue with ${_money(total)}'),
          ),
        ),
      ),
    );
  }

  Widget _lineRow(int index) {
    final line = _lines[index];
    final hasCategory = line.category.trim().isNotEmpty;
    final hint = lineCategorySourceLabel(line.source);
    final dim = !line.selected;
    return InkWell(
      onTap: () => setState(() => line.selected = !line.selected),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 12, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: line.selected,
              onChanged: (value) =>
                  setState(() => line.selected = value ?? false),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            line.description,
                            style: TextStyle(
                              fontSize: 14,
                              color: dim ? AppColors.inkSoft : AppColors.ink,
                              decoration:
                                  dim ? TextDecoration.lineThrough : null,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _money(line.amountMinor),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: dim ? AppColors.inkSoft : AppColors.ink,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ActionChip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(
                            hasCategory
                                ? categoryIcon(_iconFor(line.category))
                                : Icons.help_outline,
                            size: 16,
                            color: hasCategory
                                ? AppColors.violet
                                : AppColors.pinkText,
                          ),
                          label: Text(
                            hasCategory ? line.category : 'Choose category',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: hasCategory
                                  ? AppColors.ink
                                  : AppColors.pinkText,
                            ),
                          ),
                          onPressed: line.selected
                              ? () => _chooseCategory(index)
                              : null,
                        ),
                        if (hint != null && line.selected)
                          Text(hint,
                              style: const TextStyle(
                                  fontSize: 11.5, color: AppColors.inkSoft)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String? _iconFor(String name) {
    final key = name.trim().toLowerCase();
    for (final category in _categories) {
      if (category.name.trim().toLowerCase() == key) return category.icon;
    }
    return null;
  }
}
