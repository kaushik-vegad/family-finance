import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import 'finance_sidebar.dart';

/// Bottom navigation for phones. Four main places and a "More" sheet that
/// lists every other section.
class PhoneNavBar extends StatelessWidget {
  const PhoneNavBar({
    super.key,
    required this.selectedSection,
    required this.onSelected,
  });

  final FinanceSection selectedSection;
  final ValueChanged<FinanceSection> onSelected;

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
    final picked = await showModalBottomSheet<FinanceSection>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _MoreSheet(selected: selectedSection),
    );
    if (picked != null) onSelected(picked);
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

class _MoreSheet extends StatelessWidget {
  const _MoreSheet({required this.selected});

  final FinanceSection selected;

  /// The sections, grouped the way people look for them.
  static const _groups = <(String, List<(FinanceSection, String)>)>[
    ('MONEY', [
      (FinanceSection.recurring, 'Rent, EMIs, SIPs, bills'),
      (FinanceSection.loans, 'What you owe and are owed'),
      (FinanceSection.investments, 'Funds, FDs, stocks, gold'),
      (FinanceSection.importStatement, 'PDF or CSV'),
      (FinanceSection.categories, 'How money is grouped'),
    ]),
    ('SEE', [
      (FinanceSection.cashFlow, 'In, out, where it went'),
      (FinanceSection.netWorth, 'Own minus owe'),
      (FinanceSection.yearlyTrends, 'The year by month'),
      (FinanceSection.forecast, 'Without running short'),
      (FinanceSection.balanceSheet, 'Assets and liabilities'),
    ]),
    ('PLAN', [
      (FinanceSection.goals, 'Save towards things'),
      (FinanceSection.firePlanning, 'When work is optional'),
    ]),
    ('WORKSPACE', [
      (FinanceSection.reminders, 'Bills and EMIs due'),
      (FinanceSection.settings, 'PIN, password, members'),
    ]),
  ];

  @override
  Widget build(BuildContext context) {
    final width = (MediaQuery.sizeOf(context).width - 32 - 8) / 2;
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
                  for (final (section, note) in items)
                    if (section.isAvailable)
                      SizedBox(
                        width: width,
                        child: _SheetTile(
                          section: section,
                          note: note,
                          selected: section == selected,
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
  const _SheetTile(
      {required this.section, required this.note, required this.selected});

  final FinanceSection section;
  final String note;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => Navigator.of(context).pop(section),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFF5F0FF) : Colors.white,
          border: Border.all(
            color: selected ? const Color(0xFFA78BFA) : AppColors.outline,
          ),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: AppColors.violet.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(section.icon, size: 19, color: AppColors.violet),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(section.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink)),
                  Text(note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 11, color: AppColors.inkSoft)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
