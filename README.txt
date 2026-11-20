FAMILY FINANCE — ANNUAL INVESTMENT STEP-UP

WHAT THIS ADDS
- An editable "Annual investment step-up" percentage.
- The monthly contribution stays unchanged for the first 12 months.
- At the start of each following year, the monthly contribution increases by
  the step-up percentage (for example, 10% raises INR 20,000/month to
  INR 22,000/month in year 2).
- The updated contribution assumption is saved per household and currency.
- Existing FIRE plans receive 0% step-up by default, so their projections do
  not change unless the user enters a step-up value.

SAFETY / DATA
- Migration 0006 adds one numeric column to public.fire_plans with DEFAULT 0.
- The existing household Row Level Security policies are retained.
- Column-level INSERT and UPDATE privileges are granted only for the new
  assumption column to authenticated users. Existing table grants/policies
  continue to govern all other columns and rows.
- No accounts, balances, transactions, budgets, savings goals or contributions
  are changed.

INSTALL
1. Extract this package into the repository root, preserving folders.
2. From the repository root run:

   python3 tools/apply_fire_step_up.py

   The script creates a backup beside fire_planning_screen.dart before writing.
   It intentionally stops if it cannot find the expected code anchors.
3. In Supabase Dashboard > SQL Editor, run this file once:

   supabase/migrations/0006_fire_plan_annual_step_up.sql

4. From frontend/app run:

   dart format lib/screens/fire_planning_screen.dart
   flutter analyze
   flutter test

5. Reload the app. Existing plans should show 0 in Annual investment step-up.
   Enter a value such as 10, click Save FIRE plan, reload the browser, and
   check that the value is still present.

EXAMPLE
Using the prior sample assumptions (INR 50,000 monthly expenses, INR 10 lakh
current corpus, INR 20,000 monthly investment, 8% return, 6% inflation and 4%
withdrawal rate), a 0% step-up preserves the previous estimate of about
69 years and 6 months. A 10% annual step-up can reduce the estimate to about
27 years and 2 months under the same simplified monthly compounding model.
This is a mathematical illustration, not a guarantee or investment advice.

PROJECTION RULE
The initial monthly investment applies in months 1–12. The monthly amount is
multiplied by (1 + step-up percentage) at month 13, 25, 37, etc. The monthly
portfolio return is applied before each month's contribution. Future FIRE
expenses continue to increase monthly based on the inflation assumption.
