#!/usr/bin/env bash
# Verifies the credit-card statements migrations on a THROWAWAY local PostgreSQL.
# No Docker, no Supabase, no hosted project: it starts a temporary database in
# a temp folder, applies every migration in supabase/migrations, runs
# supabase/tests/verify_credit_card_statements.sql and verify_recurring_transactions.sql,
# then deletes everything.
#
# Usage (from the repository root, as a normal user, not root):
#   bash tools/verify_statements_local.sh
# Needs the PostgreSQL server package:  sudo apt install postgresql
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "$(id -u)" = "0" ]; then
  echo "Run this as a normal user (PostgreSQL refuses to start as root)." >&2
  exit 1
fi

PGBIN="${PGBIN:-$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1 || true)}"
if [ -z "$PGBIN" ] || [ ! -x "$PGBIN/initdb" ]; then
  echo "PostgreSQL server not found. Install it with: sudo apt install postgresql" >&2
  exit 1
fi
PSQL_BIN="$PGBIN/psql"
[ -x "$PSQL_BIN" ] || PSQL_BIN="$(command -v psql)"

WORK="$(mktemp -d)"
PORT="${PGPORT:-55432}"
cleanup() {
  "$PGBIN/pg_ctl" -D "$WORK/data" stop -m fast >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

"$PGBIN/initdb" -D "$WORK/data" -A trust -U postgres >/dev/null
"$PGBIN/pg_ctl" -D "$WORK/data" -o "-p $PORT -k $WORK" -l "$WORK/log" -w start >/dev/null

run() { "$PSQL_BIN" -h "$WORK" -p "$PORT" -U postgres -v ON_ERROR_STOP=1 -q "$@"; }

run -c "create database ff"

# Minimal stand-in for the Supabase pieces the migrations rely on.
run -d ff <<'SQL'
create schema extensions;
create schema auth;
create role anon nologin;
create role authenticated nologin;
create role service_role nologin;
create role supabase_admin nologin;
grant usage on schema public, extensions to anon, authenticated, service_role;
create table auth.users(id uuid primary key default gen_random_uuid(), email text, raw_user_meta_data jsonb, email_confirmed_at timestamptz default now());
create function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to authenticated, anon, service_role;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
SQL

echo "Applying migrations..."
for f in $(ls "$ROOT"/supabase/migrations/*.sql | sort); do
  echo "  $(basename "$f")"
  run -d ff -f "$f" >/dev/null
done

run_checks() {  # file, label, final marker
  echo "Running $2..."
  OUT="$(run -d ff -f "$ROOT/supabase/tests/$1" 2>&1)" || {
    echo "$OUT" | grep -E "NOTICE|ERROR|FAIL|CONTEXT" | sed 's/^psql:[^ ]* //' | cut -c1-200
    echo "VERIFICATION FAILED ($1)" >&2
    exit 1
  }
  echo "$OUT" | grep -E "PASS|PASSED" | sed 's/^psql:[^ ]* //' | cut -c1-120
  echo "$OUT" | grep -q "$3" || { echo "VERIFICATION INCOMPLETE ($1)" >&2; exit 1; }
}

run_checks verify_credit_card_statements.sql "statement checks" "ALL CREDIT CARD STATEMENT CHECKS PASSED"
if [ -f "$ROOT/supabase/tests/verify_recurring_transactions.sql" ]; then
  run_checks verify_recurring_transactions.sql "recurring transaction checks" "ALL RECURRING TRANSACTION CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_categories.sql" ]; then
  run_checks verify_categories.sql "category checks" "ALL CATEGORY CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_budget_rollover_income.sql" ]; then
  run_checks verify_budget_rollover_income.sql "rollover and income plan checks" "ALL ROLLOVER AND INCOME PLAN CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_statement_import.sql" ]; then
  run_checks verify_statement_import.sql "statement import checks" "ALL STATEMENT IMPORT CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_loans.sql" ]; then
  run_checks verify_loans.sql "loan checks" "ALL LOAN CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_investments.sql" ]; then
  run_checks verify_investments.sql "investment checks" "ALL INVESTMENT CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_security.sql" ]; then
  run_checks verify_security.sql "security checks" "ALL SECURITY CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_spend_within_balance.sql" ]; then
  run_checks verify_spend_within_balance.sql "spend within balance checks" "ALL SPEND WITHIN BALANCE CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_loan_rate_changes.sql" ]; then
  run_checks verify_loan_rate_changes.sql "loan rate change checks" "ALL LOAN RATE CHANGE CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_budget_groups.sql" ]; then
  run_checks verify_budget_groups.sql "budget group checks" "ALL BUDGET GROUP CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_sip_goal_accounts.sql" ]; then
  run_checks verify_sip_goal_accounts.sql "SIP and goal account checks" "ALL SIP AND GOAL ACCOUNT CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_code_review_fixes.sql" ]; then
  run_checks verify_code_review_fixes.sql "code review fix checks" "ALL CODE REVIEW FIX CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_india_dates.sql" ]; then
  run_checks verify_india_dates.sql "India date checks" "ALL INDIA DATE CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_family_controls_and_goal_undo.sql" ]; then
  run_checks verify_family_controls_and_goal_undo.sql "family and goal undo checks" "ALL FAMILY AND GOAL UNDO CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_join_without_code.sql" ]; then
  run_checks verify_join_without_code.sql "join without a code checks" "ALL JOIN WITHOUT CODE CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_release_live_and_invite_email.sql" ]; then
  run_checks verify_release_live_and_invite_email.sql "release, live and email checks" "ALL RELEASE, LIVE AND EMAIL CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_offline_entries.sql" ]; then
  run_checks verify_offline_entries.sql "offline entry checks" "ALL OFFLINE ENTRY CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_category_list_v2.sql" ]; then
  run_checks verify_category_list_v2.sql "category list checks" "ALL CATEGORY LIST V2 CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_card_emis.sql" ]; then
  run_checks verify_card_emis.sql "card EMI checks" "ALL CARD EMI CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_loan_disbursements.sql" ]; then
  run_checks verify_loan_disbursements.sql "loan disbursement checks" "ALL LOAN DISBURSEMENT CHECKS PASSED"
fi
if [ -f "$ROOT/supabase/tests/verify_plan_choices.sql" ]; then
  run_checks verify_plan_choices.sql "plan choice checks" "ALL PLAN CHOICE CHECKS PASSED"
fi
echo "OK: all checks passed (throwaway database removed)."
