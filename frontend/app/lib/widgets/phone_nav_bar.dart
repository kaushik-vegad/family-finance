import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/money_format.dart';
import '../theme/app_theme.dart';
import 'finance_sidebar.dart';

/// Bottom navigation for phones. Four main places and a "More" sheet that
/// lists every other section.
class PhoneNavBar extends StatelessWidget {
  const PhoneNavBar({
    super.key,
    required this.selectedSection,
    required this.onSelected,
    this.householdId,
    this.accounts = const [],
    this.currency = 'INR',
    this.isFamily = false,
    this.onOpenMembers,
  });

  final FinanceSection selectedSection;
  final ValueChanged<FinanceSection> onSelected;

  /// When given, the More sheet shows live figures under each place.
  final String? householdId;
  final List<Map<String, dynamic>> accounts;
  final String currency;
  final bool isFamily;

  /// Opens the members page. Without it, Members opens Settings.
  final Future<void> Function()? onOpenMembers;

  static const mainSections = [
    FinanceSection.dashboard,
    FinanceSection.transactions,
    FinanceSection.budget,
    FinanceSection.accounts,
  ];

  static const _labels = {
    FinanceSection.dashboard: 'Home',
    FinanceSection.transactions: 'Spend',
    FinanceSection.budget: 'Budget',
    FinanceSection.accounts: 'Accounts',
  };

  Future<void> _openMore(BuildContext context) async {
    final picked = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _MoreSheet(
        selected: selectedSection,
        householdId: householdId,
        accounts: accounts,
        currency: currency,
        isFamily: isFamily,
      ),
    );
    if (picked is FinanceSection) {
      onSelected(picked);
    } else if (picked == _MoreSheet.members) {
      final open = onOpenMembers;
      if (open != null) {
        await open();
      } else {
        onSelected(FinanceSection.settings);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final moreSelected = !mainSections.contains(selectedSection);
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(28),
          boxShadow: const [
            BoxShadow(
              color: Color(0x2E6366F1),
              blurRadius: 30,
              offset: Offset(0, 10),
            ),
          ],
        ),
        child: Row(
          children: [
            for (final section in mainSections)
              Expanded(
                child: _NavButton(
                  icon: section.icon,
                  label: _labels[section]!,
                  selected: selectedSection == section,
                  onTap: () => onSelected(section),
                ),
              ),
            Expanded(
              child: _NavButton(
                icon: Icons.grid_view_rounded,
                label: 'More',
                selected: moreSelected,
                onTap: () => _openMore(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final foreground = selected ? Colors.white : AppColors.inkSoft;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          decoration: BoxDecoration(
            gradient: selected ? AppGradients.primary : null,
            borderRadius: BorderRadius.circular(22),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22, color: foreground),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: foreground,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Live figures for the More sheet, loaded when it opens.
class _MoreFigures {
  int? recurring;
  int? sips;
  int? categories;
  int? goals;
  int? members;
}

class _MoreSheet extends StatefulWidget {
  const _MoreSheet({
    required this.selected,
    this.householdId,
    this.accounts = const [],
    this.currency = 'INR',
    this.isFamily = false,
  });

  /// Returned when Members is tapped (it is not a section of its own).
  static const members = 'members';

  final FinanceSection selected;
  final String? householdId;
  final List<Map<String, dynamic>> accounts;
  final String currency;
  final bool isFamily;

  @override
  State<_MoreSheet> createState() => _MoreSheetState();
}

class _MoreSheetState extends State<_MoreSheet> {
  final _figures = _MoreFigures();

  /// The sections, grouped the way people look for them, with their colours
  /// (background, icon) and the words shown when there is no figure.
  static const _violet = (Color(0xFFF3EEFF), Color(0xFF6D28D9));
  static const _groups = <(String, List<(FinanceSection, String, (Color, Color))>)>[
    ('MONEY', [
      (FinanceSection.recurring, 'Rent, EMIs, SIPs, bills', _violet),
      (FinanceSection.loans, 'What you owe and are owed',
          (Color(0xFFFCE7F3), Color(0xFFBE185D))),
      (FinanceSection.investments, 'Funds, FDs, stocks, gold',
          (Color(0xFFDCFCE7), Color(0xFF15803D))),
      (FinanceSection.importStatement, 'PDF or CSV',
          (Color(0xFFE0F2FE), Color(0xFF0369A1))),
      (FinanceSection.categories, 'How money is grouped', _violet),
    ]),
    ('SEE', [
      (FinanceSection.cashFlow, 'In, out, where it went', _violet),
      (FinanceSection.netWorth, 'Own minus owe', _violet),
      (FinanceSection.yearlyTrends, 'The year by month', _violet),
      (FinanceSection.forecast, 'Without running short',
          (Color(0xFFDCFCE7), Color(0xFF15803D))),
    ]),
    ('PLAN', [
      (FinanceSection.moneyRule, 'Needs, wants, savings',
          (Color(0xFFE0F2FE), Color(0xFF0369A1))),
      (FinanceSection.debtPlan, 'When every loan ends',
          (Color(0xFFDCFCE7), Color(0xFF15803D))),
      (FinanceSection.goals, 'Save towards things',
          (Color(0xFFFEF3C7), Color(0xFFB45309))),
      (FinanceSection.firePlanning, 'When work is optional',
          (Color(0xFFFFEDD5), Color(0xFFC2410C))),
    ]),
    ('WORKSPACE', [
      (FinanceSection.settings, 'PIN, password', _violet),
    ]),
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  int _balance(Map<String, dynamic> a) =>
      (a['current_balance_minor'] as num?)?.toInt() ?? 0;

  /// The figures that need a query. Each is only a hint: one that fails
  /// keeps the words.
  Future<void> _load() async {
    final id = widget.householdId;
    if (id == null) return;
    final client = Supabase.instance.client;
    final investmentIds = {
      for (final a in widget.accounts)
        if (a['account_type'] == 'investment') a['id'].toString(),
    };
    await Future.wait([
      () async {
        final rows = await client
            .from('recurring_transactions')
            .select('is_active, transfer_account_id')
            .eq('household_id', id);
        final active = rows.where((r) => r['is_active'] == true).toList();
        _figures
          ..recurring = active.length
          ..sips = active
              .where((r) => investmentIds
                  .contains(r['transfer_account_id']?.toString()))
              .length;
      }(),
      () async {
        final rows = await client
            .from('categories')
            .select('id')
            .eq('household_id', id)
            .eq('is_active', true);
        _figures.categories = rows.length;
      }(),
      () async {
        final rows = await client
            .from('savings_goals')
            .select('status')
            .eq('household_id', id);
        _figures.goals =
            rows.where((r) => (r['status'] ?? 'active') == 'active').length;
      }(),
      () async {
        final rows = await client
            .from('household_members')
            .select('user_id')
            .eq('household_id', id);
        _figures.members = rows.length;
      }(),
    ].map((f) => f.catchError((_) {})));
    if (mounted) setState(() {});
  }

  /// ₹45,000 · ₹3.4 L · ₹1.2 Cr.
  String _short(int minor) {
    final rupees = minor.abs() / 100;
    final sign = minor < 0 ? '-' : '';
    final symbol = currencySymbol(widget.currency);
    if (widget.currency.toUpperCase() == 'INR') {
      if (rupees >= 1e7) {
        return '$sign$symbol${(rupees / 1e7).toStringAsFixed(2)} Cr';
      }
      if (rupees >= 1e5) {
        final l = rupees / 1e5;
        return '$sign$symbol${l.toStringAsFixed(l >= 10 ? 1 : 2)} L';
      }
    }
    try {
      return sign +
          moneyFormat(widget.currency, decimalDigits: 0).format(rupees);
    } catch (_) {
      return '$sign${widget.currency} ${rupees.round()}';
    }
  }

  /// The live line for a place, or null to keep its words.
  String? _figure(FinanceSection section) {
    final f = _figures;
    final accounts = widget.accounts
        .where((a) => (a['currency_code'] ?? widget.currency) == widget.currency)
        .toList();
    String plural(int n, String one, String many) =>
        '$n ${n == 1 ? one : many}';
    switch (section) {
      case FinanceSection.recurring:
        final n = f.recurring;
        return n == null || n == 0 ? null : '$n active';
      case FinanceSection.loans:
        final running = accounts
            .where((a) =>
                (a['account_type'] == 'loan' ||
                    a['account_type'] == 'receivable') &&
                _balance(a) != 0)
            .length;
        return running == 0 || widget.accounts.isEmpty
            ? null
            : '$running running';
      case FinanceSection.investments:
        final held =
            accounts.where((a) => a['account_type'] == 'investment').toList();
        if (held.isEmpty) return null;
        final total = held.fold<int>(0, (t, a) => t + _balance(a));
        final sips = f.sips ?? 0;
        return sips == 0
            ? _short(total)
            : '${_short(total)} · ${plural(sips, 'SIP', 'SIPs')}';
      case FinanceSection.categories:
        final n = f.categories;
        return n == null || n == 0 ? null : '$n in use';
      case FinanceSection.netWorth:
        if (accounts.isEmpty) return null;
        return _short(accounts.fold<int>(0, (t, a) => t + _balance(a)));
      case FinanceSection.yearlyTrends:
        return '${DateTime.now().year}';
      case FinanceSection.goals:
        final n = f.goals;
        return n == null || n == 0 ? null : '$n active';
      default:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = (MediaQuery.sizeOf(context).width - 32 - 8) / 2;
    final members = _figures.members;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          shrinkWrap: true,
          children: [
            for (final (title, items) in _groups) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                child: Text(title,
                    style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                        color: AppColors.inkSoft)),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (title == 'WORKSPACE')
                    SizedBox(
                      width: width,
                      child: _SheetTile(
                        icon: Icons.group_outlined,
                        title: 'Members',
                        note: '${widget.isFamily ? 'Family' : 'Personal'}'
                            '${members == null ? '' : ' · $members'}',
                        colors: _violet,
                        selected: false,
                        onTap: () =>
                            Navigator.of(context).pop(_MoreSheet.members),
                      ),
                    ),
                  for (final (section, note, colors) in items)
                    if (section.isAvailable)
                      SizedBox(
                        width: width,
                        child: _SheetTile(
                          icon: section.icon,
                          title: section.title,
                          note: _figure(section) ?? note,
                          colors: colors,
                          selected: section == widget.selected,
                          onTap: () => Navigator.of(context).pop(section),
                        ),
                      ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SheetTile extends StatelessWidget {
  const _SheetTile({
    required this.icon,
    required this.title,
    required this.note,
    required this.colors,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String note;
  final (Color, Color) colors;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (background, foreground) = colors;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFF5F0FF) : Colors.white,
          border: Border.all(
            color: selected ? const Color(0xFFA78BFA) : const Color(0xFFF0EFFA),
          ),
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [
            BoxShadow(
                color: Color(0x0F4C3CA0), blurRadius: 20, offset: Offset(0, 6)),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 20, color: foreground),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink)),
                  Text(note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 11.5, color: AppColors.inkSoft)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
