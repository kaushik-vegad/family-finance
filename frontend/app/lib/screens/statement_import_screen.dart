import '../services/perf_log.dart';
import '../models/money_format.dart';
import 'package:intl/intl.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/csv_parser.dart';
import '../models/finance_category.dart';
import '../models/statement_import.dart';
import '../models/statement_text.dart';
import '../services/category_service.dart';
import '../services/document_picker.dart';
import '../services/statement_import_service.dart';
import '../widgets/category_field.dart';

/// A statement as read from a file or picture.
class _StatementReading {
  const _StatementReading({
    required this.source,
    required this.rows,
    this.text,
    this.found,
    this.recognised = false,
  });

  final String source;
  final List<List<String>> rows;

  /// Set for a PDF or picture, which has no columns of its own.
  final String? text;
  final StatementText? found;
  final bool recognised;
}

/// Import a bank or credit-card statement from a file or a photo.
///
/// Nothing is saved until the person confirms. Rows already in the app are
/// found and left out, so importing the same file twice is safe.
class StatementImportScreen extends StatefulWidget {
  const StatementImportScreen({
    super.key,
    required this.householdId,
    required this.accounts,
    required this.role,
    required this.onImported,
  });

  final String householdId;
  final List<Map<String, dynamic>> accounts;
  final String role;
  final Future<void> Function() onImported;

  @override
  State<StatementImportScreen> createState() => _StatementImportScreenState();
}

class _StatementImportScreenState extends State<StatementImportScreen> {
  static const _primaryColor = AppColors.violet;
  static const _incomeColor = AppColors.positive;
  static const _warningColor = Color(0xFFE0A12B);
  static const _expenseColor = AppColors.pinkText;

  final StatementImportService _service = StatementImportService();
  final CategoryService _categoryService = CategoryService();
  final TextEditingController _paste = TextEditingController();

  String? _accountId;
  String? _fileName;
  List<List<String>> _rows = [];
  StatementHeader? _header;
  StatementMapping? _mapping;
  List<ImportRow> _parsed = [];
  List<ImportDraft> _drafts = [];

  List<CategoryRule> _rules = [];
  bool _rulesAvailable = true;
  List<FinanceCategory> _categories = [];

  bool _busy = false;
  bool _showPaste = false;
  bool _showColumns = false;

  /// Where sweep rows go: null leaves them out; an account id records them
  /// as transfers with it.
  String? _sweepAccountId;
  bool _importing = false;
  double _progress = 0;
  String? _error;
  String _filter = 'import';
  int _rebuildCount = 0;
  _Outcome? _outcome;

  bool get _canImport => widget.role != 'viewer';

  Map<String, dynamic>? get _account {
    for (final account in widget.accounts) {
      if (account['id']?.toString() == _accountId) return account;
    }
    return null;
  }

  String get _currency => _account?['currency_code']?.toString() ?? 'INR';
  bool get _isCreditCard => _account?['account_type']?.toString() == 'credit_card';

  /// Accounts a bank or card statement can be imported into: not loans,
  /// money lent or investments.
  List<Map<String, dynamic>> get _importable => [
        for (final a in widget.accounts)
          if (!const {'loan', 'receivable', 'investment'}
              .contains(a['account_type']?.toString()))
            a,
      ];

  /// A bank account first, then a card, then anything else that fits.
  String? get _defaultAccountId {
    for (final type in const ['bank', 'credit_card', 'wallet', 'cash']) {
      for (final a in _importable) {
        if (a['account_type']?.toString() == type) return a['id']?.toString();
      }
    }
    return _importable.isEmpty ? null : _importable.first['id']?.toString();
  }

  bool _opening = false;

  /// The file as it was read, and what to say about it.
  _StatementReading? _reading;
  String? _readNote;

  /// The newest entry already in the chosen account, shown under it.
  DateTime? _lastEntry;

  Future<void> _loadLastEntry() async {
    final id = _accountId;
    if (id == null) return;
    try {
      final rows = await Supabase.instance.client
          .from('transactions')
          .select('transaction_date')
          .eq('household_id', widget.householdId)
          .or('account_id.eq.$id,transfer_account_id.eq.$id')
          .order('transaction_date', ascending: false)
          .limit(1);
      if (!mounted || _accountId != id) return;
      setState(() => _lastEntry = rows.isEmpty
          ? null
          : DateTime.tryParse(rows.first['transaction_date'].toString()));
    } catch (failure) {
      noteProblem('statement import: loadLastEntry', failure);
      // Only a hint; the import works without it.
    }
  }

  @override
  void initState() {
    super.initState();
    _accountId = _defaultAccountId;
    _loadSupportData();
    _loadLastEntry();
  }

  @override
  void didUpdateWidget(covariant StatementImportScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.householdId != widget.householdId) {
      _accountId = _defaultAccountId;
      _reset();
      _loadSupportData();
    }
  }

  @override
  void dispose() {
    _paste.dispose();
    super.dispose();
  }

  Future<void> _loadSupportData() async {
    final rules = await _service.loadRules(widget.householdId);
    final categories = await _categoryService.loadOrSeed(widget.householdId,
        canWrite: _canImport);
    if (!mounted) return;
    setState(() {
      _rules = rules.rules;
      _rulesAvailable = rules.available;
      _categories = categories;
    });
  }

  void _reset() {
    _reading = null;
    _readNote = null;
    _fileName = null;
    _rows = [];
    _header = null;
    _mapping = null;
    _parsed = [];
    _drafts = [];
    _error = null;
    _outcome = null;
    _filter = 'import';
    _paste.clear();
    _showPaste = false;
  }

  // -------------------------------------------------------------------------
  // Loading a file
  // -------------------------------------------------------------------------

  _StatementReading _read(String source,
      {String? text, List<List<String>>? rows, bool recognised = false}) {
    if (text == null) return _StatementReading(source: source, rows: rows!);
    final found = readStatementText(text,
        today: DateTime.now(), isCreditCard: _isCreditCard);
    return _StatementReading(
        source: source,
        rows: found.rows,
        text: text,
        found: found,
        recognised: recognised);
  }

  /// A file or photos from the phone, or a [camera] picture.
  Future<void> _pickFile({bool camera = false}) async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final reading = camera
          ? await photographDocument(_read)
          : await pickDocument(context,
              read: _read, found: (r) => r.found?.found ?? r.rows.isNotEmpty);
      if (reading == null || !mounted) return;
      await _loadReading(reading);
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() => _error = error.message);
    } catch (error) {
      noteProblem('statement import: open file', error);
      if (!mounted) return;
      setState(() => _error = 'Could not open the file: $error');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _loadReading(_StatementReading reading) async {
    final found = reading.found;
    if (found != null && !found.found) {
      setState(() => _error = 'No transactions could be found in '
          '${reading.source}. Check that it is the statement with the list of '
          'transactions. The Excel or CSV version from net banking is the '
          'surest.');
      return;
    }
    await _loadRows(reading.rows, reading.source);
    if (!mounted) return;
    setState(() {
      _reading = reading;
      _readNote = found == null
          ? null
          : [
              'Found ${found.count} transaction${found.count == 1 ? '' : 's'}.',
              if (found.unsure > 0)
                'Check whether money went in or out on '
                    '${{
                  for (final d in found.unsureOn) DateFormat('d MMM').format(d)
                }.take(6).join(', ')}'
                    '${found.unsure > 6 ? ' and more' : ''}: the statement '
                    'does not say.',
              if (reading.recognised)
                'Read from a picture, so compare the amounts before you '
                    'import.',
            ].join(' ');
    });
  }

  Future<void> _loadText(String text, String name) =>
      _loadRows(parseCsv(text), name);

  Future<void> _loadRows(List<List<String>> rows, String name) async {
    _reading = null;
    _readNote = null;
    if (rows.isEmpty) {
      setState(() => _error = 'That file looks empty.');
      return;
    }
    var header = detectStatementHeader(rows);
    var note = '';
    if (header == null) {
      // Let the person map the columns by hand.
      header = StatementHeader(
        rowIndex: 0,
        headers: rows.first,
        columns: guessColumns(rows.first),
      );
      note = 'I could not find the columns automatically. Please choose them below.';
    }
    final mapping = guessMapping(rows, header, isCreditCard: _isCreditCard);
    setState(() {
      _fileName = name;
      _rows = rows;
      _header = header;
      _mapping = mapping;
      _outcome = null;
      _error = note.isEmpty ? null : note;
      // Found by themselves: shown as one line with Change.
      _showColumns = note.isNotEmpty;
    });
    await _rebuild();
  }

  Future<void> _rebuild() async {
    final header = _header;
    final mapping = _mapping;
    final accountId = _accountId;
    if (header == null || mapping == null || accountId == null) return;

    setState(() => _busy = true);
    try {
      final parsed = parseStatementRows(_rows, header.rowIndex, mapping);
      final valid = parsed.where((row) => row.isValid).toList();

      var existing = <ExistingTransaction>[];
      if (valid.isNotEmpty) {
        final dates = valid.map((row) => row.date!).toList()..sort();
        existing = await _service.loadExisting(
          householdId: widget.householdId,
          accountId: accountId,
          from: dates.first,
          to: dates.last,
        );
      }

      final drafts = buildDrafts(
        rows: parsed,
        existing: existing,
        rules: _rules,
        isCreditCard: _isCreditCard,
        knownCategories: _categories.isEmpty
            ? null
            : {for (final c in _categories) c.name.trim().toLowerCase()},
      );
      if (!mounted) return;
      // Keep the sweep choice when the drafts are built again.
      final sweepTo = _sweepAccountId;
      if (sweepTo != null) {
        for (final d in drafts) {
          if (d.status != DraftStatus.sweep) continue;
          d
            ..transferAccountId = sweepTo
            ..include = true
            ..type = 'transfer';
        }
      }
      setState(() {
        _parsed = parsed;
        _drafts = drafts;
        _rebuildCount++;
        _busy = false;
        if (parsed.isEmpty) {
          _error = 'No transactions were found with these columns. Check the choices below.';
        } else if (_error != null && _error!.startsWith('No transactions')) {
          _error = null;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Could not check for duplicates: $error';
      });
    }
  }

  void _updateColumn(String role, int? index) {
    final mapping = _mapping;
    if (mapping == null) return;
    setState(() {
      _mapping = StatementMapping(
        columns: mapping.columns.withRole(role, index),
        dayFirst: mapping.dayFirst,
        convention: mapping.convention,
      );
    });
    _rebuild();
  }

  void _updateMapping({bool? dayFirst, AmountConvention? convention}) {
    final mapping = _mapping;
    if (mapping == null) return;
    setState(() {
      _mapping = StatementMapping(
        columns: mapping.columns,
        dayFirst: dayFirst ?? mapping.dayFirst,
        convention: convention ?? mapping.convention,
      );
    });
    _rebuild();
  }

  void _changeAccount(String? id) {
    if (id == null || id == _accountId) return;
    setState(() {
      _accountId = id;
      _lastEntry = null;
    });
    _loadLastEntry();
    final header = _header;
    final reading = _reading;
    if (reading?.text != null) {
      // A card and a bank statement are read differently.
      _loadReading(_read(reading!.source,
          text: reading.text, recognised: reading.recognised));
      return;
    }
    if (header != null && _mapping != null) {
      // A card statement lists purchases as positive amounts.
      _mapping = StatementMapping(
        columns: _mapping!.columns,
        dayFirst: _mapping!.dayFirst,
        convention: _isCreditCard
            ? AmountConvention.positiveIsMoneyOut
            : AmountConvention.negativeIsMoneyOut,
      );
      _rebuild();
    }
  }

  // -------------------------------------------------------------------------
  // Editing rows
  // -------------------------------------------------------------------------

  Future<void> _chooseCategory(ImportDraft draft) async {
    final pick = await pickCategory(
      context,
      categories: _categories,
      kind: draft.type,
      selected: draft.category,
      canCreate: _canImport,
    );
    if (pick == null || !mounted) return;

    var name = pick.name;
    if (pick.isNew) {
      try {
        final created = await _categoryService.create(
          householdId: widget.householdId,
          name: pick.name,
          kind: draft.type,
        );
        name = created.name;
        if (!mounted) return;
        setState(() {
          _categories = [
            ..._categories.where((c) => c.id != created.id),
            created,
          ];
        });
      } catch (failure) {
        noteProblem('statement import: chooseCategory', failure);
        // The category list may not exist yet; the name is still saved as text.
      }
    }
    setState(() {
      draft.category = name;
      draft.source = CategorySource.manual;
      draft.ruleId = null;
    });
    // The same shop or person elsewhere in the file: offer to set them too.
    final key = _payeeKey(draft.row.description);
    if (key.isEmpty) return;
    final similar = [
      for (final d in _drafts)
        if (!identical(d, draft) &&
            d.include &&
            d.needsCategory &&
            d.type == draft.type &&
            d.transferAccountId == null &&
            _payeeKey(d.row.description) == key)
          d,
    ];
    if (similar.isEmpty || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 8),
      content: Text('${similar.length} more from the same payee. '
          'Set them to $name too?'),
      action: SnackBarAction(
        label: 'Set all',
        onPressed: () => setState(() {
          for (final d in similar) {
            d
              ..category = name
              ..source = CategorySource.manual
              ..ruleId = null;
          }
        }),
      ),
    ));
  }

  /// Who a bank line is with, for finding the same payee: the name part of
  /// "UPI/SAMPLE STORE/store@upi/…", or the first words of anything else.
  static String _payeeKey(String description) {
    final text = description.toUpperCase();
    final parts = text.split('/');
    if (parts.length > 2 &&
        RegExp(r'^(UPI|IMPS|NEFT|RTGS|POS|ACH)').hasMatch(parts.first.trim())) {
      return parts[1].replaceAll(RegExp(r'[^A-Z ]'), '').trim();
    }
    final words = text
        .replaceAll(RegExp(r'[^A-Z ]'), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.length > 2)
        .take(2)
        .join(' ');
    return words;
  }

  void _toggleType(ImportDraft draft) {
    setState(() {
      draft.type = draft.type == 'expense' ? 'income' : 'expense';
      // A category belongs to one kind, so look again.
      final choice = chooseCategory(
        description: draft.row.description,
        moneyOut: draft.type == 'expense',
        rules: _rules,
        knownCategories: _categories.isEmpty
            ? null
            : {for (final c in _categories) c.name.trim().toLowerCase()},
      );
      draft.category = choice?.category ?? '';
      draft.source = choice?.source ?? CategorySource.none;
      draft.ruleId = choice?.ruleId;
    });
  }

  Future<void> _saveRule(ImportDraft draft) async {
    final pattern = await showDialog<String>(
      context: context,
      builder: (_) => _RuleDialog(
        initialPattern: suggestRulePattern(draft.row.description) ?? '',
        category: draft.category,
        sampleDescription: draft.row.description,
      ),
    );
    if (pattern == null || !mounted) return;

    try {
      await _service.saveRule(
        householdId: widget.householdId,
        pattern: pattern,
        kind: draft.type,
        category: draft.category,
      );
      final loaded = await _service.loadRules(widget.householdId);
      if (!mounted) return;
      setState(() {
        _rules = loaded.rules;
        // Apply the new rule to other rows the person has not set by hand.
        var changed = 0;
        final known = _categories.isEmpty
            ? null
            : {for (final c in _categories) c.name.trim().toLowerCase()};
        for (final other in _drafts) {
          if (other.source == CategorySource.manual && other != draft) continue;
          final choice = chooseCategory(
            description: other.row.description,
            moneyOut: other.type == 'expense',
            rules: _rules,
            knownCategories: known,
          );
          if (choice != null &&
              choice.source == CategorySource.rule &&
              (other.category != choice.category ||
                  other.source != CategorySource.rule)) {
            other.category = choice.category;
            other.source = CategorySource.rule;
            other.ruleId = choice.ruleId;
            changed++;
          }
        }
        _toast(changed > 1
            ? 'Rule saved. It also set the category on ${changed - 1} other ${changed - 1 == 1 ? 'row' : 'rows'}.'
            : 'Rule saved.');
      });
    } catch (error) {
      _toast('Could not save the rule: $error');
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // -------------------------------------------------------------------------
  // Importing
  // -------------------------------------------------------------------------

  String _money(int minor) {
    final value = minor / 100;
    try {
      return moneyFormat(_currency, decimalDigits: 2)
          .format(value);
    } catch (_) {
      return '$_currency ${value.toStringAsFixed(2)}';
    }
  }

  Future<void> _import() async {
    final accountId = _accountId;
    if (accountId == null || !_canImport) return;
    final chosen = _drafts.where((d) => d.include && d.row.isValid).toList();
    if (chosen.isEmpty) return;
    final summary = summariseDrafts(chosen);
    final account = _account;
    final balanceBefore = (account?['current_balance_minor'] as num?)?.toInt();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Import ${summary.count} transactions?'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Into ${account?['name'] ?? 'this account'}.'),
              const SizedBox(height: 10),
              Text('Money out: ${_money(summary.expenseMinor)}'),
              Text('Money in: ${_money(summary.incomeMinor)}'),
              if (balanceBefore != null) ...[
                const SizedBox(height: 10),
                Text(
                  'Balance of this account: ${_money(balanceBefore)} '
                  'to ${_money(balanceBefore + summary.incomeMinor - summary.expenseMinor)}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  'Money out lowers the balance and money in raises it. '
                  'The balance is the opening balance plus all transactions, so if the opening balance already includes this period, rows may be counted twice.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                ),
              ],
              if (summary.uncategorised > 0) ...[
                const SizedBox(height: 10),
                Text(
                  '${summary.uncategorised} without a category will be saved as '
                  '"Miscellaneous" or "Other Income". You can change them later.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
                ),
              ],
              const SizedBox(height: 10),
              Text(
                'Transactions are not deleted or edited later, only reversed. '
                'Please check the list before you continue.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 13),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Go back'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Import'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _importing = true;
      _progress = 0;
    });
    final ordered = inSavingOrder(chosen);
    final result = await _service.importDrafts(
      householdId: widget.householdId,
      accountId: accountId,
      currency: _currency,
      drafts: ordered,
      onProgress: (done, total) {
        if (mounted) setState(() => _progress = done / total);
      },
    );

    final savedRows = result.ok ? ordered : ordered.sublist(0, result.imported);
    final saved = summariseDrafts(savedRows);
    final duplicates =
        _drafts.where((d) => d.status == DraftStatus.duplicate).length;
    if (result.imported > 0) {
      await _service.recordImport(
        householdId: widget.householdId,
        accountId: accountId,
        fileName: _fileName,
        rowsInFile: _parsed.length,
        imported: result.imported,
        duplicates: duplicates,
        skipped: _parsed.length - result.imported - duplicates < 0
            ? 0
            : _parsed.length - result.imported - duplicates,
        expenseMinor: saved.expenseMinor,
        incomeMinor: saved.incomeMinor,
      );
      await widget.onImported();
    }
    if (!mounted) return;
    setState(() {
      _importing = false;
      _outcome = _Outcome(
        imported: result.imported,
        planned: chosen.length,
        duplicates: duplicates,
        error: result.error,
        expenseMinor: saved.expenseMinor,
        incomeMinor: saved.incomeMinor,
      );
    });
  }

  // -------------------------------------------------------------------------
  // Build
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 48),
          children: [
            const ScreenTitle(
                title: 'Import statement',
                subtitle: 'Many entries at once from your bank or card. You '
                    'check everything before it is saved.'),
            const SizedBox(height: 18),
            if (!_canImport)
              _card(
                title: 'Viewers cannot import',
                icon: Icons.lock_outline,
                child: const Text(
                    'Ask a workspace owner or member to import statements.'),
              )
            else if (widget.accounts.isEmpty)
              _card(
                title: 'No accounts yet',
                icon: Icons.account_balance_wallet_outlined,
                child: const Text('Create an account first, then import into it.'),
              )
            else ...[
              if (_outcome != null) _outcomeCard(_outcome!) else ...[
                _sourceCard(),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  _banner(_error!, _warningColor, Icons.info_outline),
                ],
                if (_header != null && _mapping != null) ...[
                  const SizedBox(height: 14),
                  _showColumns ? _mappingCard() : _columnsFound(),
                ],
                if (_drafts.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _reviewCard(),
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _card({
    required String title,
    required Widget child,
    IconData? icon,
    Widget? trailing,
  }) {
    // Titles start with "1. ", "2. " and so on: show that as a step badge.
    final match = RegExp(r'^(\d+)\.\s+(.*)$').firstMatch(title);
    final step = match?.group(1);
    final heading = match == null ? title : match.group(2)!;

    return SoftCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (step != null)
                Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  margin: const EdgeInsets.only(right: 10),
                  decoration: const BoxDecoration(
                    gradient: AppGradients.primary,
                    shape: BoxShape.circle,
                  ),
                  child: Text(step,
                      style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 15)),
                )
              else if (icon != null)
                Container(
                  width: 34,
                  height: 34,
                  margin: const EdgeInsets.only(right: 10),
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(icon, color: AppColors.violet, size: 19),
                ),
              Expanded(
                child: Text(heading,
                    style: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w700)),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  Widget _banner(String text, Color color, IconData icon) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: 10),
          Expanded(
              child: Text(text,
                  style: const TextStyle(fontSize: 13, height: 1.35))),
        ],
      ),
    );
  }

  Widget _sourceCard() {
    return _card(
      title: '1. Choose the account and the file',
      icon: Icons.upload_file_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 14,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 320,
                child: DropdownButtonFormField<String>(
                  key: ValueKey('account-$_accountId'),
                  initialValue: _accountId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                      labelText: 'Import into this account'),
                  items: [
                    for (final account in _importable)
                      DropdownMenuItem(
                        value: account['id'].toString(),
                        child: Text(
                          '${account['name']} · ${account['currency_code']}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _busy || _importing ? null : _changeAccount,
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _showPaste = !_showPaste),
                child: Text(_showPaste ? 'Hide pasted text' : 'Paste CSV text instead'),
              ),
            ],
          ),
          if (_lastEntry != null)
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 4),
              child: Text(
                'Last entry in this account: '
                '${DateFormat('d MMM yyyy').format(_lastEntry!)}',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
              ),
            ),
          const SizedBox(height: 12),
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: _busy || _importing || _opening ? null : _pickFile,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 16),
              decoration: BoxDecoration(
                color: const Color(0xFFFBFAFF),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                    color: const Color(0xFFD9D6F3), width: 1.5),
              ),
              child: Column(
                children: [
                  Icon(
                      _fileName == null
                          ? Icons.upload_file_outlined
                          : Icons.description_outlined,
                      size: 30,
                      color: AppColors.violet),
                  const SizedBox(height: 6),
                  Text(
                    _opening
                        ? 'Reading…'
                        : _fileName ?? 'Choose the statement file',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    _fileName == null
                        ? (canReadDocumentPhotos
                            ? 'PDF, Excel, CSV, a photo or screenshots'
                            : 'PDF, Excel or CSV')
                        : '${_rows.length} lines read · tap to choose another',
                    textAlign: TextAlign.center,
                    style:
                        TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                  ),
                ],
              ),
            ),
          ),
          if (canReadDocumentPhotos) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _busy || _importing || _opening
                  ? null
                  : () => _pickFile(camera: true),
              icon: const Icon(Icons.photo_camera_outlined, size: 18),
              label: const Text('Take photo of a statement'),
            ),
          ],
          if (_readNote != null) ...[
            const SizedBox(height: 10),
            Text(_readNote!,
                style:
                    const TextStyle(color: Color(0xFF15803D), fontSize: 13)),
          ],
          if (_showPaste) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _paste,
              minLines: 5,
              maxLines: 10,
              decoration: const InputDecoration(
                hintText: 'Paste the contents of the CSV file here',
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                onPressed: _busy
                    ? null
                    : () {
                        if (_paste.text.trim().isEmpty) return;
                        _loadText(_paste.text, 'Pasted text');
                      },
                child: const Text('Read this text'),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            'Works with any bank: HDFC, ICICI, SBI, Axis, Kotak and credit-card statements. '
            'A PDF with a password is fine: you are asked for it, and it is not saved. '
            'Everything is read on this device. The Excel or CSV version is the surest when your bank offers it.',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _columnPicker(String label, String role, int? current) {
    final headers = _header!.headers;
    final safeCurrent = current != null && current < headers.length ? current : null;
    return SizedBox(
      width: 230,
      child: DropdownButtonFormField<int?>(
        key: ValueKey('$role-$safeCurrent-$_rebuildCount'),
        initialValue: safeCurrent,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          const DropdownMenuItem<int?>(value: null, child: Text('Not in this file')),
          for (var i = 0; i < headers.length; i++)
            DropdownMenuItem<int?>(
              value: i,
              child: Text(
                headers[i].isEmpty ? 'Column ${i + 1}' : headers[i],
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: _busy ? null : (value) => _updateColumn(role, value),
      ),
    );
  }

  /// The columns, found by themselves, as one line.
  Widget _columnsFound() {
    final c = _mapping!.columns;
    final headers = _header!.headers;
    String name(int? i) =>
        i == null || i >= headers.length || headers[i].trim().isEmpty
            ? ''
            : headers[i].trim();
    final found = [
      name(c.date),
      name(c.description),
      if (c.debit != null) name(c.debit),
      if (c.credit != null) name(c.credit),
      if (c.amount != null) name(c.amount),
    ].where((t) => t.isNotEmpty).join(' · ');
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      child: Row(
        children: [
          const Icon(Icons.check_circle_outline,
              color: AppColors.positive, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Columns found',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                Text(found,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
              ],
            ),
          ),
          TextButton(
            onPressed: () => setState(() => _showColumns = true),
            child: const Text('Change'),
          ),
        ],
      ),
    );
  }

  Widget _mappingCard() {
    final mapping = _mapping!;
    final c = mapping.columns;
    final firstValid = _parsed.where((row) => row.isValid).toList();
    final sample = firstValid.isEmpty ? null : firstValid.first;
    final singleAmount = c.amount != null && c.debit == null && c.credit == null;

    return _card(
      title: '2. Check the columns',
      icon: Icons.view_column_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 14,
            runSpacing: 12,
            children: [
              _columnPicker('Date', 'date', c.date),
              _columnPicker('Description', 'description', c.description),
              _columnPicker('Money out (debit)', 'debit', c.debit),
              _columnPicker('Money in (credit)', 'credit', c.credit),
              _columnPicker('Single amount column', 'amount', c.amount),
              if (singleAmount)
                _columnPicker('Debit / Credit marker', 'direction', c.direction),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Use either "Money out" and "Money in", or one "Single amount column".',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text('Dates are written as'),
              ChoiceChip(
                label: const Text('Day first (31/12/2026)'),
                selected: mapping.dayFirst,
                onSelected: (_) => _updateMapping(dayFirst: true),
              ),
              ChoiceChip(
                label: const Text('Month first (12/31/2026)'),
                selected: !mapping.dayFirst,
                onSelected: (_) => _updateMapping(dayFirst: false),
              ),
            ],
          ),
          if (singleAmount && c.direction == null) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('A plain positive amount is'),
                ChoiceChip(
                  label: const Text('Money out (card purchases)'),
                  selected:
                      mapping.convention == AmountConvention.positiveIsMoneyOut,
                  onSelected: (_) => _updateMapping(
                      convention: AmountConvention.positiveIsMoneyOut),
                ),
                ChoiceChip(
                  label: const Text('Money in (minus means out)'),
                  selected:
                      mapping.convention == AmountConvention.negativeIsMoneyOut,
                  onSelected: (_) => _updateMapping(
                      convention: AmountConvention.negativeIsMoneyOut),
                ),
              ],
            ),
          ],
          if (sample != null) ...[
            const SizedBox(height: 14),
            _banner(
              'First row reads as: ${DateFormat('d MMM yyyy').format(sample.date!)}  ·  '
              '${sample.description.isEmpty ? '(no description)' : sample.description}  ·  '
              '${_money(sample.amountMinor)} ${sample.moneyOut ? 'money out' : 'money in'}',
              _primaryColor,
              Icons.check_circle_outline,
            ),
          ],
        ],
      ),
    );
  }

  List<ImportDraft> get _visible {
    switch (_filter) {
      case 'import':
        return _drafts.where((d) => d.include).toList();
      case 'duplicates':
        return _drafts.where((d) => d.status == DraftStatus.duplicate).toList();
      case 'uncategorised':
        return _drafts
            .where((d) => d.include && d.needsCategory)
            .toList();
      case 'attention':
        return _drafts
            .where((d) =>
                d.status == DraftStatus.error ||
                d.status == DraftStatus.cardPayment)
            .toList();
      case 'sweeps':
        return _drafts.where((d) => d.status == DraftStatus.sweep).toList();
      default:
        return _drafts;
    }
  }

  /// Sweeps found in the file: left out, or recorded as transfers with an
  /// account the person picks (the linked deposit).
  Widget _sweepCard(List<ImportDraft> sweeps) {
    var out = 0;
    var back = 0;
    for (final d in sweeps) {
      if (d.row.moneyOut) {
        out += d.row.amountMinor;
      } else {
        back += d.row.amountMinor;
      }
    }
    final targets = [
      for (final a in widget.accounts)
        if (a['id']?.toString() != _accountId &&
            const {'bank', 'investment', 'other', 'wallet', 'cash'}
                .contains(a['account_type']?.toString()))
          a,
    ];
    final drift = back - out;
    void apply(String? accountId) => setState(() {
          _sweepAccountId = accountId;
          for (final d in sweeps) {
            d.transferAccountId = accountId;
            d.include = accountId != null;
            d.type = accountId != null
                ? 'transfer'
                : (d.row.moneyOut ? 'expense' : 'income');
          }
        });
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F3FF),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${sweeps.length} sweep${sweeps.length == 1 ? '' : 's'} found: '
            '${_money(out)} to a linked deposit, ${_money(back)} back.',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          const Text(
            'Your own money moving, not income or spending, so they are not '
            'counted either way.',
            style: TextStyle(fontSize: 12.5),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String?>(
            key: ValueKey('sweep-$_sweepAccountId'),
            initialValue: _sweepAccountId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Sweeps'),
            items: [
              const DropdownMenuItem<String?>(
                  value: null, child: Text('Leave them out')),
              for (final a in targets)
                DropdownMenuItem<String?>(
                  value: a['id'].toString(),
                  child: Text('Transfers with ${a['name']}',
                      overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: apply,
          ),
          if (_sweepAccountId == null && drift != 0) ...[
            const SizedBox(height: 6),
            Text(
              'Left out, this account will show ${_money(drift.abs())} '
              '${drift > 0 ? 'less' : 'more'} than your bank. Record them as '
              'transfers with your deposit (add it as an Investment or Other '
              'account) to match exactly.',
              style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  Widget _filterChip(String id, String label, int count) {
    return ChoiceChip(
      label: Text('$label ($count)'),
      selected: _filter == id,
      onSelected: (_) => setState(() => _filter = id),
    );
  }

  Widget _reviewCard() {
    final summary = summariseDrafts(_drafts);
    final duplicates =
        _drafts.where((d) => d.status == DraftStatus.duplicate).length;
    final attention = _drafts
        .where((d) =>
            d.status == DraftStatus.error || d.status == DraftStatus.cardPayment)
        .length;
    final visible = _visible;
    final sweeps =
        _drafts.where((d) => d.status == DraftStatus.sweep).toList();

    return _card(
      title: '3. Review and import',
      icon: Icons.fact_check_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              for (final (label, value, color) in [
                ('Found', '${_drafts.length}', AppColors.ink),
                ('New', '${summary.count}', AppColors.positive),
                ('Already in app', '$duplicates', AppColors.inkSoft),
              ])
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label,
                          style: TextStyle(
                              color: AppColors.inkSoft, fontSize: 12)),
                      Text(value,
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 20,
                              color: color)),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _filterChip('import', 'To import', summary.count),
              _filterChip('duplicates', 'Already in app', duplicates),
              _filterChip('uncategorised', 'Need a category', summary.uncategorised),
              if (sweeps.isNotEmpty)
                _filterChip('sweeps', 'Sweeps', sweeps.length),
              _filterChip('attention', 'Skipped or unreadable', attention),
              _filterChip('all', 'All rows', _drafts.length),
            ],
          ),
          const SizedBox(height: 10),
          if (sweeps.isNotEmpty) ...[
            _sweepCard(sweeps),
            const SizedBox(height: 10),
          ],
          Wrap(
            spacing: 22,
            runSpacing: 6,
            children: [
              Text('Money out: ${_money(summary.expenseMinor)}',
                  style: const TextStyle(
                      color: _expenseColor, fontWeight: FontWeight.w700)),
              Text('Money in: ${_money(summary.incomeMinor)}',
                  style: const TextStyle(
                      color: _incomeColor, fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Transfers are not counted as money in or out. Rows already in '
            'your transactions (same date, amount and direction) are left '
            'out. Untick any row you do not want.',
            style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
          ),
          const SizedBox(height: 12),
          if (visible.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(child: Text('Nothing in this view.')),
            )
          else
            SizedBox(
              // A fixed height keeps a long statement scrolling lazily.
              height: (visible.length * 68.0).clamp(120.0, 620.0),
              child: ListView.separated(
                itemCount: visible.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (_, index) => _draftTile(visible[index]),
              ),
            ),
          const SizedBox(height: 16),
          if (_importing) ...[
            LinearProgressIndicator(value: _progress == 0 ? null : _progress),
            const SizedBox(height: 8),
            const Text('Importing...'),
          ] else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(50)),
                  onPressed: summary.count == 0 || _busy ? null : _import,
                  icon: const Icon(Icons.download_done_outlined, size: 18),
                  label: Text(summary.count == 0
                      ? 'Nothing to import'
                      : 'Import ${summary.count} entries'),
                ),
                const SizedBox(height: 8),
                if (summary.uncategorised > 0)
                  Center(
                    child: Text(
                      '${summary.uncategorised} without a category will be saved as Miscellaneous.',
                      style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _draftTile(ImportDraft draft) {
    final row = draft.row;
    final isError = draft.status == DraftStatus.error;
    final amountColor = draft.transferAccountId != null ||
            draft.status == DraftStatus.sweep
        ? AppColors.inkSoft
        : draft.type == 'expense'
            ? _expenseColor
            : _incomeColor;
    final amountText = isError
        ? ''
        : '${row.moneyOut ? '-' : '+'}${_money(row.amountMinor)}';

    final dateText =
        row.date == null ? 'Line ${row.lineNumber}' : DateFormat('d MMM yy').format(row.date!);

    final isTransfer = draft.transferAccountId != null;
    Widget pill(String text,
            {VoidCallback? onTap, Color? color, Color? border, IconData? icon}) =>
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: border ?? AppColors.outline),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 14, color: color ?? AppColors.ink),
                  const SizedBox(width: 4),
                ],
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 170),
                  child: Text(text,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: color ?? AppColors.ink)),
                ),
              ],
            ),
          ),
        );

    final controls = <Widget>[
      if (!isError && isTransfer)
        pill('Transfer',
            icon: Icons.swap_horiz_rounded, color: AppColors.violet),
      if (!isError && !isTransfer && draft.status != DraftStatus.sweep) ...[
        pill(draft.type == 'expense' ? 'Expense' : 'Income',
            onTap: () => _toggleType(draft),
            color: draft.type == 'expense' ? _expenseColor : _incomeColor),
        pill(draft.needsCategory ? 'Choose category' : draft.category,
            onTap: () => _chooseCategory(draft),
            icon: Icons.label_outline_rounded,
            color: draft.needsCategory ? _warningColor : AppColors.ink,
            border: draft.needsCategory ? _warningColor : null),
      ],
      if (!isError &&
          _rulesAvailable &&
          !draft.needsCategory &&
          draft.source != CategorySource.rule)
        IconButton(
          tooltip: 'Always use this category for similar descriptions',
          onPressed: () => _saveRule(draft),
          icon: const Icon(Icons.bookmark_add_outlined, size: 20),
        ),
    ];

    final sourceNote = switch (draft.source) {
      CategorySource.rule => 'Your rule',
      CategorySource.builtIn => 'Suggested',
      _ => null,
    };

    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          row.description.isEmpty ? '(no description)' : row.description,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        if (draft.note != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              draft.note!,
              style: TextStyle(
                color: isError ? _expenseColor : _warningColor,
                fontSize: 12,
              ),
            ),
          ),
        if (sourceNote != null && !draft.needsCategory)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(sourceNote,
                style: TextStyle(color: AppColors.inkSoft, fontSize: 11)),
          ),
      ],
    );

    return LayoutBuilder(builder: (context, constraints) {
      final narrow = constraints.maxWidth < 760;
      final check = Checkbox(
        value: draft.include,
        onChanged: isError ? null : (value) => setState(() => draft.include = value ?? false),
      );
      final amount = Text(
        amountText,
        textAlign: TextAlign.right,
        style: TextStyle(color: amountColor, fontWeight: FontWeight.w700),
      );

      if (narrow) {
        return Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.outline)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  check,
                  Expanded(child: info),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      amount,
                      Text(dateText,
                          style: TextStyle(
                              color: AppColors.inkSoft, fontSize: 11)),
                    ],
                  ),
                ],
              ),
              if (controls.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 48, top: 2),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: controls,
                  ),
                ),
            ],
          ),
        );
      }

      return Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: AppColors.outline)),
        ),
        child: Row(
          children: [
            check,
            SizedBox(
              width: 76,
              child: Text(dateText, style: const TextStyle(fontSize: 13)),
            ),
            Expanded(child: info),
            SizedBox(width: 120, child: amount),
            const SizedBox(width: 8),
            ...controls,
          ],
        ),
      );
    });
  }

  Widget _outcomeCard(_Outcome outcome) {
    final failed = outcome.error != null;
    return _card(
      title: failed ? 'Import stopped part-way' : 'Import complete',
      icon: failed ? Icons.warning_amber_rounded : Icons.check_circle_outline,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            failed
                ? '${outcome.imported} of ${outcome.planned} transactions were saved before an error.'
                : '${outcome.imported} transactions were added to ${_account?['name'] ?? 'the account'}.',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          Text('Money out: ${_money(outcome.expenseMinor)}   ·   Money in: ${_money(outcome.incomeMinor)}'),
          if (outcome.duplicates > 0) ...[
            const SizedBox(height: 4),
            Text('${outcome.duplicates} rows were already in the app and were skipped.'),
          ],
          if (failed) ...[
            const SizedBox(height: 10),
            _banner(
              '${outcome.error}\n\nNothing was lost. Import the same file again: '
              'rows that were saved are recognised and skipped.',
              _expenseColor,
              Icons.error_outline,
            ),
          ],
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: () => setState(_reset),
            icon: const Icon(Icons.upload_file_outlined, size: 18),
            label: Text(failed ? 'Try again' : 'Import another statement'),
          ),
        ],
      ),
    );
  }
}

class _Outcome {
  const _Outcome({
    required this.imported,
    required this.planned,
    required this.duplicates,
    required this.expenseMinor,
    required this.incomeMinor,
    this.error,
  });

  final int imported;
  final int planned;
  final int duplicates;
  final int expenseMinor;
  final int incomeMinor;
  final String? error;
}

class _RuleDialog extends StatefulWidget {
  const _RuleDialog({
    required this.initialPattern,
    required this.category,
    required this.sampleDescription,
  });

  final String initialPattern;
  final String category;
  final String sampleDescription;

  @override
  State<_RuleDialog> createState() => _RuleDialogState();
}

class _RuleDialogState extends State<_RuleDialog> {
  late final TextEditingController _pattern =
      TextEditingController(text: widget.initialPattern);
  String? _error;

  @override
  void dispose() {
    _pattern.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _pattern.text.trim();
    if (value.length < 2 || value.length > 80) {
      setState(() => _error = 'Enter 2 to 80 characters.');
      return;
    }
    if (!widget.sampleDescription.toLowerCase().contains(value.toLowerCase())) {
      setState(() => _error = 'The word should appear in this description.');
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Remember this category'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('When a description contains this word, use "${widget.category}".'),
            const SizedBox(height: 12),
            TextField(
              controller: _pattern,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Word or phrase'),
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 8),
            Text(
              widget.sampleDescription,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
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
        FilledButton(onPressed: _submit, child: const Text('Save rule')),
      ],
    );
  }
}
