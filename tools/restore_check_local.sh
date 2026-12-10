#!/usr/bin/env bash
# Proves a backup can be restored: loads it into a THROWAWAY local PostgreSQL and
# compares the row count of every table with the counts taken at backup time.
# Nothing leaves this machine and your Supabase project is never touched.
#
#   bash tools/restore_check_local.sh ~/ff-backups/ff-2026-12-10-1530.dump
#
# Run as a normal user (not root). Needs the PostgreSQL server package:
#   sudo apt install postgresql
set -euo pipefail

DUMP="${1:-}"
if [ -z "$DUMP" ] || [ ! -f "$DUMP" ]; then
  echo "Usage: bash tools/restore_check_local.sh path/to/ff-....dump" >&2
  exit 1
fi
COUNTS="${DUMP%.dump}.counts.txt"
if [ ! -f "$COUNTS" ]; then
  echo "Missing $COUNTS (it is written next to the backup)." >&2
  exit 1
fi
if [ "$(id -u)" = "0" ]; then
  echo "Run this as a normal user (PostgreSQL refuses to start as root)." >&2
  exit 1
fi

PGBIN="${PGBIN:-$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1 || true)}"
if [ -z "$PGBIN" ] || [ ! -x "$PGBIN/initdb" ]; then
  echo "PostgreSQL server not found. Install it with: sudo apt install postgresql" >&2
  exit 1
fi

WORK="$(mktemp -d)"
PORT="${PGPORT:-55434}"
cleanup() {
  "$PGBIN/pg_ctl" -D "$WORK/data" stop -m fast >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

"$PGBIN/initdb" -D "$WORK/data" -A trust -U postgres >/dev/null
"$PGBIN/pg_ctl" -D "$WORK/data" -o "-p $PORT -k $WORK" -l "$WORK/log" -w start >/dev/null
run() { "$PGBIN/psql" -h "$WORK" -p "$PORT" -U postgres -X -q "$@"; }

run -c "create database ff" >/dev/null
# Stand-ins for the Supabase pieces the backup refers to.
run -d ff >/dev/null <<'SQL'
create schema extensions;
create schema auth;
create role anon nologin;
create role authenticated nologin;
create role service_role nologin;
create table auth.users(id uuid primary key default gen_random_uuid(), email text);
create function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
create extension if not exists pgcrypto schema extensions;
SQL

echo "Restoring (errors about auth.users links are expected: users are not in this backup)..."
"$PGBIN/pg_restore" -h "$WORK" -p "$PORT" -U postgres -d ff --no-owner --no-privileges \
  "$DUMP" 2>"$WORK/restore.log" || true
echo "  restore messages: $(grep -c . "$WORK/restore.log" || true) (only the data matters; checking now)"

bad=0
checked=0
while read -r table expected; do
  [ -z "$table" ] && continue
  actual="$(run -d ff -At -c "select count(*) from public.\"$table\"" 2>/dev/null || echo MISSING)"
  checked=$((checked + 1))
  if [ "$actual" = "$expected" ]; then
    printf '  ok       %-32s %s\n' "$table" "$actual"
  else
    printf '  MISMATCH %-32s backup said %s, restored %s\n' "$table" "$expected" "$actual"
    bad=$((bad + 1))
  fi
done < "$COUNTS"

echo
if [ "$bad" -gt 0 ] || [ "$checked" -eq 0 ]; then
  echo "RESTORE CHECK FAILED: $bad table(s) differ. Restore messages:" >&2
  head -20 "$WORK/restore.log" >&2
  exit 1
fi
echo "RESTORE CHECK PASSED: all $checked tables restored with the same row counts."
