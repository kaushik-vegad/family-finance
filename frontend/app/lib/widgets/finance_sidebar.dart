import 'package:material_ui/material_ui.dart';

enum FinanceSection {
  dashboard,
  accounts,
  transactions,
  importStatement,
  scanBill,
  recurring,
  loans,
  investments,
  categories,
  budget,
  forecast,
  reminders,
  cashFlow,
  balanceSheet,
  netWorth,
  reports,
  yearlyTrends,
  goals,
  firePlanning,
  settings,
}

extension FinanceSectionDetails on FinanceSection {
  String get title => switch (this) {
        FinanceSection.dashboard => 'Dashboard',
        FinanceSection.accounts => 'Accounts',
        FinanceSection.transactions => 'Transactions',
        FinanceSection.importStatement => 'Import statements',
        FinanceSection.scanBill => 'Scan a bill',
        FinanceSection.recurring => 'Recurring',
        FinanceSection.loans => 'Loans & EMIs',
        FinanceSection.investments => 'Investments',
        FinanceSection.categories => 'Categories',
        FinanceSection.budget => 'Budget',
        FinanceSection.forecast => 'Safe to spend',
        FinanceSection.reminders => 'Reminders',
        FinanceSection.cashFlow => 'Cash Flow',
        FinanceSection.balanceSheet => 'Balance Sheet',
        FinanceSection.netWorth => 'Net Worth',
        FinanceSection.reports => 'Reports',
        FinanceSection.yearlyTrends => 'Yearly Trends',
        FinanceSection.goals => 'Goals & Milestones',
        FinanceSection.firePlanning => 'FIRE Planning',
        FinanceSection.settings => 'Settings',
      };

  String get description => switch (this) {
        FinanceSection.dashboard =>
          'Your household balances and recent financial activity.',
        FinanceSection.accounts =>
          'Manage personal and shared household accounts.',
        FinanceSection.transactions =>
          'Search, filter and review household transactions.',
        FinanceSection.importStatement =>
          'Bring in a bank or credit-card statement from a CSV file.',
        FinanceSection.scanBill =>
          'Add an expense from a bill photo or PDF invoice.',
        FinanceSection.recurring =>
          'Rent, EMIs, subscriptions, salary and bills that repeat.',
        FinanceSection.loans =>
          'Loans, card EMIs, and money borrowed from or lent to people.',
        FinanceSection.investments =>
          'Stocks, funds, FDs and gold: value, gains and yearly return.',
        FinanceSection.categories =>
          'Organise expense and income categories used everywhere.',
        FinanceSection.budget => 'Plan monthly spending limits by category.',
        FinanceSection.reminders =>
          'Card bills, EMIs and recurring payments that are due soon.',
        FinanceSection.forecast =>
          'See what is safe to spend and how your balance will move.',
        FinanceSection.cashFlow =>
          'Understand money coming in and going out over time.',
        FinanceSection.balanceSheet =>
          'Review assets, liabilities and household net worth.',
        FinanceSection.netWorth =>
          'See how your net worth has grown, month by month.',
        FinanceSection.reports =>
          'Explore monthly, yearly and category-wise reports.',
        FinanceSection.yearlyTrends =>
          'Compare financial performance across years.',
        FinanceSection.goals =>
          'Track savings targets and important milestones.',
        FinanceSection.firePlanning =>
          'Explore financial independence and retirement planning.',
        FinanceSection.settings =>
          'Manage profile, household and application preferences.',
      };

  IconData get icon => switch (this) {
        FinanceSection.dashboard => Icons.dashboard_outlined,
        FinanceSection.accounts => Icons.account_balance_wallet_outlined,
        FinanceSection.transactions => Icons.swap_horiz_rounded,
        FinanceSection.importStatement => Icons.upload_file_outlined,
        FinanceSection.scanBill => Icons.document_scanner_outlined,
        FinanceSection.recurring => Icons.event_repeat_outlined,
        FinanceSection.loans => Icons.request_quote_outlined,
        FinanceSection.investments => Icons.stacked_line_chart_rounded,
        FinanceSection.categories => Icons.category_outlined,
        FinanceSection.budget => Icons.pie_chart_outline_rounded,
        FinanceSection.forecast => Icons.savings_outlined,
        FinanceSection.reminders => Icons.notifications_none_rounded,
        FinanceSection.cashFlow => Icons.show_chart_rounded,
        FinanceSection.balanceSheet => Icons.account_balance_outlined,
        FinanceSection.netWorth => Icons.area_chart_outlined,
        FinanceSection.reports => Icons.description_outlined,
        FinanceSection.yearlyTrends => Icons.trending_up_rounded,
        FinanceSection.goals => Icons.flag_outlined,
        FinanceSection.firePlanning => Icons.local_fire_department_outlined,
        FinanceSection.settings => Icons.settings_outlined,
      };

  bool get isAvailable =>
      this == FinanceSection.dashboard ||
      this == FinanceSection.accounts ||
      this == FinanceSection.transactions ||
      this == FinanceSection.importStatement ||
      this == FinanceSection.scanBill ||
      this == FinanceSection.recurring ||
      this == FinanceSection.loans ||
      this == FinanceSection.investments ||
      this == FinanceSection.categories ||
      this == FinanceSection.budget ||
      this == FinanceSection.forecast ||
      this == FinanceSection.reminders ||
      this == FinanceSection.balanceSheet ||
      this == FinanceSection.netWorth ||
      this == FinanceSection.reports ||
      this == FinanceSection.yearlyTrends ||
      this == FinanceSection.goals ||
      this == FinanceSection.firePlanning ||
      this == FinanceSection.settings ||
      this == FinanceSection.cashFlow;
}

class FinanceSidebar extends StatelessWidget {
  const FinanceSidebar({
    super.key,
    required this.selectedSection,
    required this.onSelected,
    this.compact = false,
  });

  final FinanceSection selectedSection;
  final ValueChanged<FinanceSection> onSelected;
  final bool compact;

  static const _primary = Color(0xFF246BFD);
  static const _sections = [
    FinanceSection.dashboard,
    FinanceSection.accounts,
    FinanceSection.transactions,
    FinanceSection.importStatement,
    FinanceSection.scanBill,
    FinanceSection.recurring,
    FinanceSection.loans,
    FinanceSection.investments,
    FinanceSection.categories,
    FinanceSection.budget,
    FinanceSection.forecast,
    FinanceSection.reminders,
    FinanceSection.cashFlow,
    FinanceSection.balanceSheet,
    FinanceSection.netWorth,
    FinanceSection.reports,
    FinanceSection.yearlyTrends,
    FinanceSection.goals,
    FinanceSection.firePlanning,
    FinanceSection.settings,
  ];

  @override
  Widget build(BuildContext context) {
    final width = compact ? 72.0 : 226.0;

    return Container(
      width: width,
      color: Colors.white,
      child: Column(
        children: [
          if (!compact)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 20, 12, 18),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: _primary.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.savings_outlined,
                        color: _primary, size: 22),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Workspace',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.1,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            const SizedBox(height: 14),
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                  compact ? 8 : 10, 4, compact ? 8 : 10, 12),
              children: [
                for (var index = 0; index < _sections.length; index++) ...[
                  if (index == 3 || index == 10)
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        compact ? 4 : 12,
                        14,
                        compact ? 4 : 12,
                        8,
                      ),
                      child: const Divider(height: 1, color: Color(0xFFE9EDF4)),
                    ),
                  _NavigationItem(
                    section: _sections[index],
                    selected: selectedSection == _sections[index],
                    compact: compact,
                    onTap: () => onSelected(_sections[index]),
                  ),
                ],
              ],
            ),
          ),
          if (!compact)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 16),
              child: Row(
                children: [
                  Icon(Icons.shield_outlined,
                      size: 16, color: Colors.grey.shade500),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      'Private household workspace',
                      style: TextStyle(
                        color: Colors.grey.shade600,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            const SizedBox(height: 10),
        ],
      ),
    );
  }
}

class _NavigationItem extends StatelessWidget {
  const _NavigationItem({
    required this.section,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  final FinanceSection section;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const primary = Color(0xFF246BFD);
    final foreground = selected ? primary : const Color(0xFF687385);
    final background = selected ? const Color(0xFFEAF1FF) : Colors.transparent;

    final item = Material(
      color: background,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 0 : 12,
            vertical: 9,
          ),
          child: compact
              ? Center(child: Icon(section.icon, size: 21, color: foreground))
              : Row(
                  children: [
                    Icon(section.icon, size: 19, color: foreground),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Text(
                        section.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: foreground,
                          fontSize: 13,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                    ),
                    if (!section.isAvailable)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F3F7),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          'Soon',
                          style: TextStyle(
                            color: Colors.grey.shade600,
                            fontSize: 9,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );

    return compact
        ? Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: Tooltip(message: section.title, child: item),
          )
        : Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: item,
          );
  }
}
