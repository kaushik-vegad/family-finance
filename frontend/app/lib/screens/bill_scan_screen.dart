import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../models/bill_parser.dart';
import '../models/credit_card_statement.dart'
    show minorToInputText, parseMinorUnits;
import '../models/finance_category.dart';
import '../models/statement_import.dart';
import '../services/bill_scan_service.dart';
import '../services/bill_text_reader.dart';
import '../services/category_service.dart';
import '../services/statement_import_service.dart';
import '../widgets/category_field.dart';

/// Add an expense from a bill: a photo (Android app), or a PDF.
///
/// The text is read on the device, the amount, date, shop and category are
/// suggested, and nothing is saved until the person checks them and taps Save.
class BillScanScreen extends StatefulWidget {
  const BillScanScreen({
    super.key,
    required this.householdId,
    required this.accounts,
    required this.role,
    required this.onSaved,
  });

  final String householdId;
  final List<Map<String, dynamic>> accounts;
  final String role;
  final Future<void> Function() onSaved;

  @override
  State<BillScanScreen> createState() => _BillScanScreenState();
}

class _BillScanScreenState extends State<BillScanScreen> {
  static const _primaryColor = Color(0xFF246BFD);
  static const _okColor = Color(0xFF159C67);
  static const _warningColor = Color(0xFFE0A12B);

  final BillTextReader _reader = const BillTextReader();
  final ImagePicker _picker = ImagePicker();
  final BillScanService _service = BillScanService();
  final StatementImportService _importService = StatementImportService();
  final CategoryService _categoryService = CategoryService();

  final TextEditingController _amount = TextEditingController();
  final TextEditingController _description = TextEditingController();
  final TextEditingController _category = TextEditingController();

  String? _accountId;
  DateTime _date = _today();
  ParsedBill? _bill;
  bool _dateFound = false;
  bool _busy = false;
  bool _saving = false;
  bool _duplicate = false;
  String? _error;
  String? _savedMessage;
  List<CategoryRule> _rules = [];
  List<FinanceCategory> _categories = [];

  static DateTime _today() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  bool get _canSave => widget.role != 'viewer';

  Map<String, dynamic>? get _account {
    for (final account in widget.accounts) {
      if (account['id']?.toString() == _accountId) return account;
    }
    return null;
  }

  String get _currency => _account?['currency_code']?.toString() ?? 'INR';

  @override
  void initState() {
    super.initState();
    _accountId =
        widget.accounts.isEmpty ? null : widget.accounts.first['id']?.toString();
    _loadSupportData();
  }

  @override
  void didUpdateWidget(covariant BillScanScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.householdId != widget.householdId) {
      _accountId = widget.accounts.isEmpty
          ? null
          : widget.accounts.first['id']?.toString();
      _reset();
      _loadSupportData();
    }
  }

  @override
  void dispose() {
    _amount.dispose();
    _description.dispose();
    _category.dispose();
    super.dispose();
  }

  Future<void> _loadSupportData() async {
    final rules = await _importService.loadRules(widget.householdId);
    final categories = await _categoryService.loadOrSeed(widget.householdId,
        canWrite: _canSave);
    if (!mounted) return;
    setState(() {
      _rules = rules.rules;
      _categories = categories;
    });
  }

  void _reset() {
    _amount.clear();
    _description.clear();
    _category.clear();
    _bill = null;
    _error = null;
    _duplicate = false;
    _dateFound = false;
    _date = _today();
  }

  // -------------------------------------------------------------------------
  // Reading a bill
  // -------------------------------------------------------------------------

  Future<void> _pickPhoto(ImageSource source) async {
    try {
      final file = await _picker.pickImage(
        source: source,
        maxWidth: 2600,
        imageQuality: 92,
      );
      if (file == null) return;
      await _read(
        () => _reader.readPhoto(file.path),
        emptyHint:
            'No text could be found in that photo. Try again in good light with the whole bill in view.',
      );
    } catch (error) {
      _fail('Could not open the photo: $error');
    }
  }

  Future<void> _pickPdf() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final bytes = result.files.first.bytes;
      if (bytes == null) {
        _fail('Could not read that file.');
        return;
      }
      await _read(
        () => _reader.readPdf(bytes),
        emptyHint:
            'That PDF has no readable text. It is probably a scan, which is only a picture. Take a photo of the bill instead.',
      );
    } catch (error) {
      _fail('Could not open the PDF: $error');
    }
  }

  Future<void> _read(
    Future<String> Function() read, {
    required String emptyHint,
  }) async {
    setState(() {
      _busy = true;
      _error = null;
      _savedMessage = null;
    });
    try {
      final text = await read();
      if (!mounted) return;
      if (text.trim().isEmpty) {
        _fail(emptyHint);
        return;
      }
      _apply(parseBillText(text));
      await _refreshDuplicate();
    } on UnsupportedError catch (error) {
      _fail('${error.message}');
    } catch (error) {
      _fail('Could not read the bill: $error');
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = message;
    });
  }

  void _apply(ParsedBill bill) {
    _amount.text =
        bill.totalMinor == null ? '' : minorToInputText(bill.totalMinor!);
    _description.text = bill.suggestedDescription;
    _category.text = _suggestCategory(bill);
    setState(() {
      _bill = bill;
      _dateFound = bill.date != null;
      _date = bill.date ?? _today();
      _busy = false;
      _error = null;
    });
  }

  /// The person's own rules first, then the built-in shop hints, then the
  /// bill reader's own guess. Only categories that exist in the person's list
  /// are used. Empty means "choose one".
  String _suggestCategory(ParsedBill bill) {
    final known = _categories.isEmpty
        ? null
        : {for (final c in _categories) c.name.trim().toLowerCase()};
    for (final description in [bill.merchant ?? '', bill.text]) {
      if (description.trim().isEmpty) continue;
      final choice = chooseCategory(
        description: description,
        moneyOut: true,
        rules: _rules,
        knownCategories: known,
      );
      if (choice != null) return choice.category;
    }
    final hint = bill.categoryHint;
    if (hint != null && (known == null || known.contains(hint.toLowerCase()))) {
      return hint;
    }
    return '';
  }

  // -------------------------------------------------------------------------
  // Duplicates and saving
  // -------------------------------------------------------------------------

  Future<bool> _isDuplicate() async {
    final accountId = _accountId;
    final amount = parseMinorUnits(_amount.text);
    if (accountId == null || amount == null || amount <= 0) return false;
    try {
      final existing = await _importService.loadExisting(
        householdId: widget.householdId,
        accountId: accountId,
        from: _date,
        to: _date,
      );
      return existing
          .any((e) => e.moneyOut && e.amountMinor == amount && e.date == _date);
    } catch (_) {
      return false;
    }
  }

  Future<void> _refreshDuplicate() async {
    final duplicate = await _isDuplicate();
    if (!mounted) return;
    setState(() => _duplicate = duplicate);
  }

  String _money(int minor) {
    final value = minor / 100;
    try {
      return NumberFormat.currency(name: _currency, decimalDigits: 2)
          .format(value);
    } catch (_) {
      return '$_currency ${value.toStringAsFixed(2)}';
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _save() async {
    final accountId = _accountId;
    final amount = parseMinorUnits(_amount.text);
    if (accountId == null) {
      _toast('Choose an account.');
      return;
    }
    if (amount == null || amount <= 0) {
      _toast('Enter the amount as a number, like 1234.50.');
      return;
    }

    if (await _isDuplicate()) {
      if (!mounted) return;
      final proceed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Already added?'),
          content: Text(
              'This account already has an expense of ${_money(amount)} on ${DateFormat('d MMM yyyy').format(_date)}. Save this one as well?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Go back'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Save anyway'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }

    setState(() => _saving = true);
    try {
      await _service.saveExpense(
        householdId: widget.householdId,
        accountId: accountId,
        currency: _currency,
        amountMinor: amount,
        category: _category.text,
        description: _description.text,
        date: _date,
      );
      await widget.onSaved();
      if (!mounted) return;
      final message =
          'Saved ${_money(amount)} on ${DateFormat('d MMM yyyy').format(_date)}.';
      setState(() {
        _saving = false;
        _reset();
        _savedMessage = message;
      });
    } on PostgrestException catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      _toast('Could not save: ${error.message}');
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      _toast('Could not save: $error');
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: _today().add(const Duration(days: 1)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _date = DateTime(picked.year, picked.month, picked.day);
      _dateFound = true;
    });
    await _refreshDuplicate();
  }

  // -------------------------------------------------------------------------
  // Screen
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 48),
          children: [
            Text('Scan a bill',
                style: Theme.of(context)
                    .textTheme
                    .headlineMedium
                    ?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(
              'Add an expense from a bill. You check the details before anything is saved.',
              style: TextStyle(color: Colors.grey.shade700),
            ),
            const SizedBox(height: 18),
            if (!_canSave)
              _card(
                title: 'Viewers cannot add expenses',
                icon: Icons.lock_outline,
                child: const Text(
                    'Ask a workspace owner or member to add this bill.'),
              )
            else if (widget.accounts.isEmpty)
              _card(
                title: 'No accounts yet',
                icon: Icons.account_balance_wallet_outlined,
                child: const Text('Create an account first, then add bills.'),
              )
            else ...[
              _sourceCard(),
              if (_busy) ...[
                const SizedBox(height: 14),
                const LinearProgressIndicator(),
                const SizedBox(height: 6),
                Text('Reading the bill…',
                    style: TextStyle(color: Colors.grey.shade700)),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                _banner(_error!, _warningColor, Icons.info_outline),
              ],
              if (_savedMessage != null) ...[
                const SizedBox(height: 12),
                _banner(_savedMessage!, _okColor, Icons.check_circle_outline),
              ],
              if (_bill != null) ...[
                const SizedBox(height: 14),
                _reviewCard(_bill!),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _sourceCard() {
    final canPhoto = _reader.canReadPhotos;
    return _card(
      title: 'Add a bill',
      icon: Icons.document_scanner_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              if (canPhoto)
                FilledButton.icon(
                  onPressed:
                      _busy ? null : () => _pickPhoto(ImageSource.camera),
                  icon: const Icon(Icons.photo_camera_outlined),
                  label: const Text('Take a photo'),
                ),
              if (canPhoto)
                OutlinedButton.icon(
                  onPressed:
                      _busy ? null : () => _pickPhoto(ImageSource.gallery),
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('Choose a photo'),
                ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _pickPdf,
                icon: const Icon(Icons.picture_as_pdf_outlined),
                label: const Text('Choose a PDF'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            canPhoto
                ? 'Photos are read on your phone and are not uploaded. Digital invoices (PDF) from Amazon, Flipkart, Swiggy, Zepto and similar apps work best.'
                : 'Photo scanning works in the Android app. Here you can add a digital invoice (PDF) from Amazon, Flipkart, Swiggy, Zepto and similar apps.',
            style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
          ),
          const SizedBox(height: 4),
          Text(
            'For a bank or credit-card statement in CSV or Excel, use Import statements.',
            style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _reviewCard(ParsedBill bill) {
    final candidates = bill.candidatesMinor;
    final typed = parseMinorUnits(_amount.text);
    return _card(
      title: 'Check the details',
      icon: Icons.fact_check_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (bill.totalMinor == null) ...[
            _banner(
                'No amount was found. Type the total from the bill.',
                _warningColor,
                Icons.info_outline),
            const SizedBox(height: 12),
          ] else if (bill.totalIsGuess) ...[
            _banner(
                'The bill has no "total" label, so the biggest amount was used. Please check it.',
                _warningColor,
                Icons.info_outline),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _amount,
            keyboardType:
                const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setState(() {}),
            onEditingComplete: () {
              FocusScope.of(context).unfocus();
              _refreshDuplicate();
            },
            decoration: InputDecoration(labelText: 'Amount ($_currency)'),
          ),
          if (candidates.length > 1) ...[
            const SizedBox(height: 8),
            Text('Other amounts on the bill:',
                style: TextStyle(color: Colors.grey.shade700, fontSize: 12)),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final minor in candidates)
                  ChoiceChip(
                    label: Text(_money(minor)),
                    selected: typed == minor,
                    onSelected: (_) {
                      _amount.text = minorToInputText(minor);
                      setState(() {});
                      _refreshDuplicate();
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _pickDate,
                icon: const Icon(Icons.calendar_today_outlined, size: 18),
                label: Text(DateFormat('d MMM yyyy').format(_date)),
              ),
              const SizedBox(width: 10),
              if (!_dateFound)
                Expanded(
                  child: Text(
                    'No date found on the bill. Today is used.',
                    style: TextStyle(color: Colors.grey.shade700, fontSize: 12),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          if (widget.accounts.length > 1) ...[
            DropdownButtonFormField<String>(
              initialValue: _accountId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Paid from'),
              items: [
                for (final account in widget.accounts)
                  DropdownMenuItem(
                    value: account['id']?.toString(),
                    child: Text(account['name']?.toString() ?? 'Account',
                        overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (value) {
                setState(() => _accountId = value);
                _refreshDuplicate();
              },
            ),
            const SizedBox(height: 14),
          ],
          TextField(
            controller: _description,
            decoration: const InputDecoration(labelText: 'Description'),
          ),
          const SizedBox(height: 14),
          CategoryField(
            controller: _category,
            householdId: widget.householdId,
            categories: _categories,
            kind: 'expense',
            canCreate: _canSave,
          ),
          if (_duplicate) ...[
            const SizedBox(height: 14),
            _banner(
                'An expense with this amount and date is already in this account.',
                _warningColor,
                Icons.copy_all_outlined),
          ],
          const SizedBox(height: 8),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Text read from the bill',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: SelectableText(
                  bill.text.trim(),
                  style: TextStyle(color: Colors.grey.shade800, fontSize: 12),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _saving
                    ? null
                    : () => setState(() {
                          _reset();
                          _savedMessage = null;
                        }),
                child: const Text('Start over'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check),
                label: const Text('Save expense'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _card({
    required String title,
    required Widget child,
    IconData? icon,
  }) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, color: _primaryColor, size: 20),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(title,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w800)),
                ),
              ],
            ),
            const SizedBox(height: 14),
            child,
          ],
        ),
      ),
    );
  }

  Widget _banner(String text, Color color, IconData icon) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}
