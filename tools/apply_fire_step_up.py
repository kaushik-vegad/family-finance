#!/usr/bin/env python3
"""Safely add the annual investment step-up field to the FIRE screen.

Run from anywhere inside the repository. The script keeps the existing screen
and its save implementation, makes a one-time backup, and refuses to proceed
when an expected code anchor is missing or ambiguous.
"""

from __future__ import annotations

from pathlib import Path
import re
import sys


def replace_one(source: str, old: str, new: str, label: str) -> str:
    count = source.count(old)
    if count == 0 and new in source:
        print(f"Already present: {label}")
        return source
    if count != 1:
        raise RuntimeError(
            f"Could not safely patch {label}: expected one match, found {count}. "
            "No source file was changed."
        )
    print(f"Patched: {label}")
    return source.replace(old, new, 1)


def main() -> int:
    repo = Path(__file__).resolve().parents[1]
    screen = repo / "frontend/app/lib/screens/fire_planning_screen.dart"
    if not screen.is_file():
        print(f"ERROR: FIRE screen not found: {screen}", file=sys.stderr)
        return 1

    original = screen.read_text(encoding="utf-8")
    updated = original

    # 1. Controller and lifecycle.
    updated = replace_one(
        updated,
        "  final _withdrawalRateController = TextEditingController();",
        "  final _withdrawalRateController = TextEditingController();\n"
        "  final _annualInvestmentStepUpController = TextEditingController();",
        "step-up input controller",
    )
    updated = replace_one(
        updated,
        "    _withdrawalRateController.dispose();",
        "    _withdrawalRateController.dispose();\n"
        "    _annualInvestmentStepUpController.dispose();",
        "step-up controller disposal",
    )

    # 2. Load the saved value. Old records default to zero step-up.
    updated = replace_one(
        updated,
        "    _withdrawalRateController.text =\n"
        "        (plan?['withdrawal_rate_percent'] as num?)?.toString() ?? '4';",
        "    _withdrawalRateController.text =\n"
        "        (plan?['withdrawal_rate_percent'] as num?)?.toString() ?? '4';\n"
        "    _annualInvestmentStepUpController.text = (\n"
        "      plan?['annual_investment_step_up_percent'] as num?\n"
        "    )?.toString() ?? '0';",
        "load saved step-up value",
    )

    # 3. Include the new column when plans are loaded from Supabase.
    updated = replace_one(
        updated,
        "            'withdrawal_rate_percent, created_by, created_at, updated_at',",
        "            'withdrawal_rate_percent, annual_investment_step_up_percent, '\n"
        "            'created_by, created_at, updated_at',",
        "Supabase select column",
    )

    # 4. Validate and save the new assumption. The existing insert/update flow
    # is left intact so any previous permission fix remains in place.
    save_anchor = "    final withdrawalRate = _percentValue(_withdrawalRateController);"
    if updated.count(save_anchor) < 1:
        raise RuntimeError("Could not find FIRE save assumptions. No source file was changed.")
    save_pos = updated.index(save_anchor)
    updated = (
        updated[: save_pos + len(save_anchor)]
        + "\n    final annualInvestmentStepUp =\n"
        "        _percentValue(_annualInvestmentStepUpController);"
        + updated[save_pos + len(save_anchor) :]
    )
    print("Patched: step-up save value")

    validation_anchor = (
        "    if (withdrawalRate < 0.1 || withdrawalRate > 20) {\n"
        "      _show('Withdrawal rate must be between 0.1% and 20%.');\n"
        "      return;\n"
        "    }"
    )
    updated = replace_one(
        updated,
        validation_anchor,
        validation_anchor
        + "\n    if (annualInvestmentStepUp < 0 || annualInvestmentStepUp > 50) {\n"
        "      _show('Annual investment step-up must be between 0% and 50%.');\n"
        "      return;\n"
        "    }",
        "step-up range validation",
    )

    payload_anchor = "      'withdrawal_rate_percent': withdrawalRate,"
    updated = replace_one(
        updated,
        payload_anchor,
        payload_anchor
        + "\n      'annual_investment_step_up_percent': annualInvestmentStepUp,",
        "step-up save payload",
    )

    # Keep the earlier INSERT-permission fix: updated_at belongs on UPDATE,
    # not in a shared insert payload. Some installations already have this
    # fix, so only adjust the original shared-payload variant.
    save_start = updated.index("  Future<void> _savePlan()")
    projection_start_for_save = updated.index("  _FireProjection? get _projection {")
    save_region = updated[save_start:projection_start_for_save]
    payload_start = save_region.find("    final payload = <String, dynamic>{")
    try_start = save_region.find("    try {", payload_start)
    if payload_start >= 0 and try_start > payload_start:
        payload_region = save_region[payload_start:try_start]
        if "'updated_at': DateTime.now().toUtc().toIso8601String()," in payload_region:
            payload_region = payload_region.replace(
                "      'updated_at': DateTime.now().toUtc().toIso8601String(),\n",
                "",
                1,
            )
            save_region = (
                save_region[:payload_start]
                + payload_region
                + save_region[try_start:]
            )
            save_region = replace_one(
                save_region,
                ".update(payload)",
                ".update({\n              ...payload,\n"
                "              'updated_at': DateTime.now().toUtc().toIso8601String(),\n"
                "            })",
                "preserve updated_at only on UPDATE",
            )
            updated = updated[:save_start] + save_region + updated[projection_start_for_save:]
        elif ".update({" in save_region and "'updated_at': DateTime.now().toUtc().toIso8601String()," in save_region:
            print("Already correct: updated_at is only sent on UPDATE")
        else:
            print("Note: save method does not send updated_at explicitly on UPDATE")

    # 5. Use the step-up in the month-by-month projection. The monthly
    # contribution increases after each completed 12-month period.
    projection_marker = "  _FireProjection? get _projection {"
    if projection_marker not in updated:
        raise RuntimeError("Could not find FIRE projection getter. No source file was changed.")
    projection_start = updated.index(projection_marker)
    projection_tail = updated[projection_start:]
    projection_anchor = "    final withdrawalRate = _percentValue(_withdrawalRateController);"
    updated = replace_one(
        updated,
        projection_tail[: projection_tail.index(projection_anchor) + len(projection_anchor)],
        projection_tail[: projection_tail.index(projection_anchor) + len(projection_anchor)]
        + "\n    final annualInvestmentStepUp =\n"
        "        _percentValue(_annualInvestmentStepUpController);",
        "projection step-up input",
    )

    guard_old = (
        "        annualReturn < 0 ||\n"
        "        inflation < 0) {"
    )
    guard_new = (
        "        annualReturn < 0 ||\n"
        "        inflation < 0 ||\n"
        "        annualInvestmentStepUp < 0 ||\n"
        "        annualInvestmentStepUp > 50) {"
    )
    updated = replace_one(updated, guard_old, guard_new, "projection step-up validation")

    corpus_init = "    var projectedCorpus = currentCorpus;"
    updated = replace_one(
        updated,
        corpus_init,
        corpus_init + "\n    var projectedMonthlyInvestment = monthlyInvestment;",
        "projection contribution tracker",
    )
    loop_old = (
        "    for (var month = 1; month <= 1200; month++) {\n"
        "      projectedCorpus =\n"
        "          projectedCorpus * (1 + monthlyReturn) + monthlyInvestment;"
    )
    loop_new = (
        "    for (var month = 1; month <= 1200; month++) {\n"
        "      if (month > 1 && (month - 1) % 12 == 0) {\n"
        "        projectedMonthlyInvestment *=\n"
        "            1 + annualInvestmentStepUp / 100;\n"
        "      }\n"
        "      projectedCorpus = projectedCorpus * (1 + monthlyReturn) +\n"
        "          projectedMonthlyInvestment;"
    )
    updated = replace_one(updated, loop_old, loop_new, "annual step-up projection calculation")

    # 6. Add the input to the Planning assumptions section.
    withdrawal_field = (
        "              SizedBox(\n"
        "                width: fieldWidth,\n"
        "                child: _assumptionField(\n"
        "                  label: 'Annual withdrawal rate',\n"
        "                  helper: 'Share of the corpus planned for yearly withdrawals',\n"
        "                  controller: _withdrawalRateController,\n"
        "                  readOnly: readOnly,\n"
        "                ),\n"
        "              ),"
    )
    stepup_field = (
        "              SizedBox(\n"
        "                width: fieldWidth,\n"
        "                child: _assumptionField(\n"
        "                  label: 'Annual investment step-up',\n"
        "                  helper: 'Increase your monthly investment by this percentage each year',\n"
        "                  controller: _annualInvestmentStepUpController,\n"
        "                  readOnly: readOnly,\n"
        "                ),\n"
        "              ),"
    )
    updated = replace_one(
        updated,
        withdrawal_field,
        withdrawal_field + "\n" + stepup_field,
        "step-up input field",
    )

    disclaimer_old = (
        "Planning estimate only. The default assumptions (8% annual return, 6% inflation and 4% withdrawal rate) are editable examples, not recommendations or guarantees. This simple model does not include taxes, fees, market volatility, changing contributions or changes in household spending."
    )
    disclaimer_new = (
        "Planning estimate only. Default assumptions (8% annual return, 6% inflation, 4% withdrawal rate and 0% annual investment step-up) are editable examples, not recommendations or guarantees. This simple model does not include taxes, fees, market volatility or changes in household spending. Monthly contributions increase once each year by the step-up percentage."
    )
    updated = replace_one(updated, disclaimer_old, disclaimer_new, "planning disclaimer")

    if updated == original:
        print("No changes were needed; the screen already contains the step-up feature.")
        return 0

    backup = screen.with_suffix(screen.suffix + ".before-step-up.bak")
    if backup.exists():
        print(f"ERROR: Backup already exists: {backup}\n"
              "Move or rename that backup before running again.", file=sys.stderr)
        return 1

    backup.write_text(original, encoding="utf-8")
    screen.write_text(updated, encoding="utf-8")
    print(f"\nUpdated: {screen}")
    print(f"Backup:  {backup}")
    print("Next: run dart format, flutter analyze and flutter test.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except RuntimeError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
