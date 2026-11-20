from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DASHBOARD = ROOT / "frontend/app/lib/screens/dashboard_screen.dart"
SIDEBAR = ROOT / "frontend/app/lib/widgets/finance_sidebar.dart"


def backup(path: Path) -> None:
    backup_path = path.with_suffix(path.suffix + ".fire-planning.bak")
    if not backup_path.exists():
        backup_path.write_text(path.read_text())


def main() -> None:
    dashboard = DASHBOARD.read_text()
    sidebar = SIDEBAR.read_text()
    dashboard_changed = False
    sidebar_changed = False

    import_line = "import 'fire_planning_screen.dart';"
    goals_import = "import 'goals_screen.dart';"
    if import_line not in dashboard:
        if goals_import not in dashboard:
            raise SystemExit("Could not find goals_screen.dart import in dashboard_screen.dart")
        backup(DASHBOARD)
        dashboard = dashboard.replace(goals_import, goals_import + "\n" + import_line, 1)
        dashboard_changed = True

    branch_marker = "    if (_activeSection == FinanceSection.goals) {"
    if "_activeSection == FinanceSection.firePlanning" not in dashboard:
        if branch_marker not in dashboard:
            raise SystemExit("Could not find Goals route in dashboard_screen.dart")
        fire_branch = """    if (_activeSection == FinanceSection.firePlanning) {
      final household = _household;
      if (household == null) return const SizedBox.shrink();

      return FirePlanningScreen(
        householdId: household['id'] as String,
        householdName: household['name'] as String? ?? 'My household',
        accounts: List<Map<String, dynamic>>.from(_accounts),
        initialCurrency: currency,
        role: _role ?? 'viewer',
      );
    }

"""
        if not dashboard_changed:
            backup(DASHBOARD)
        dashboard = dashboard.replace(branch_marker, fire_branch + branch_marker, 1)
        dashboard_changed = True

    available_marker = "      this == FinanceSection.goals ||"
    fire_available = "      this == FinanceSection.firePlanning ||"
    if fire_available not in sidebar:
        if available_marker not in sidebar:
            raise SystemExit("Could not find Goals availability entry in finance_sidebar.dart")
        backup(SIDEBAR)
        sidebar = sidebar.replace(available_marker, available_marker + "\n" + fire_available, 1)
        sidebar_changed = True

    if dashboard_changed:
        DASHBOARD.write_text(dashboard)
    if sidebar_changed:
        SIDEBAR.write_text(sidebar)

    if dashboard_changed or sidebar_changed:
        print("FIRE Planning navigation connected.")
    else:
        print("FIRE Planning navigation was already connected; no changes made.")


if __name__ == "__main__":
    main()
