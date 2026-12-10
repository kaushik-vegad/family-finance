#!/usr/bin/env bash
# Takes a backup of the Family Finance data (the `public` schema) and checks it.
#
#   DATABASE_URL='postgresql://postgres.xxxx:PASSWORD@...pooler.supabase.com:5432/postgres' \
#     bash tools/backup_database.sh [folder]
#
# Get the connection string from Supabase: Connect > Session pooler. It contains
# your database password, so keep it out of files in the repo and out of chat.
#
# Writes into [folder] (default ~/ff-backups, never inside the repo):
#   ff-YYYY-MM-DD-HHMM.dump          the backup (pg_dump custom format)
#   ff-YYYY-MM-DD-HHMM.counts.txt    how many rows each table had, for the restore check
#   ff-YYYY-MM-DD-HHMM-auth.dump     login accounts (has password hashes: most sensitive)
#
# The backup holds all your financial data and is NOT encrypted. Keep it on
# your own drive or in a private, encrypted place. Never commit it.
#
# Needs the PostgreSQL client tools (pg_dump, pg_restore, psql), version at least
# that of your Supabase database:  sudo apt install postgresql-client
set -euo pipefail
set +x

if [ -z "${DATABASE_URL:-}" ]; then
  echo "Set DATABASE_URL first (see the top of this script)." >&2
  exit 1
fi
for tool in pg_dump pg_restore psql; do
  command -v "$tool" >/dev/null || { echo "$tool not found. Install: sudo apt install postgresql-client" >&2; exit 1; }
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$HOME/ff-backups}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
case "$OUT/" in
  "$ROOT"/*) echo "Refusing to write backups inside the repository ($OUT)." >&2; exit 1 ;;
esac
chmod 700 "$OUT"

STAMP="$(date +%Y-%m-%d-%H%M)"
DUMP="$OUT/ff-$STAMP.dump"
COUNTS="$OUT/ff-$STAMP.counts.txt"
umask 077

echo "Dumping..."
pg_dump "$DATABASE_URL" --schema=public --no-owner --no-privileges \
  --format=custom --file="$DUMP"

# The login accounts live in the auth schema, not public. Without them a
# restore into a new project would have data nobody can sign in to, and the
# user ids that the data points to would be lost. This file contains password
# hashes, so it is the most sensitive file here.
AUTHDUMP="$OUT/ff-$STAMP-auth.dump"
echo "Dumping login accounts (auth.users, auth.identities)..."
if pg_dump "$DATABASE_URL" --data-only --no-owner --no-privileges --format=custom \
     --table=auth.users --table=auth.identities --file="$AUTHDUMP" 2>/dev/null; then
  chmod 600 "$AUTHDUMP"
else
  rm -f "$AUTHDUMP"
  echo "  (could not dump login accounts; the main backup is still fine)" >&2
  AUTHDUMP=""
fi

echo "Counting rows in every table..."
psql "$DATABASE_URL" -X -At -c \
  "select tablename from pg_tables where schemaname = 'public' order by 1" |
while read -r table; do
  count="$(psql "$DATABASE_URL" -X -At -c "select count(*) from public.\"$table\"")"
  echo "$table $count"
done > "$COUNTS"

echo "Checking the file can be read..."
ITEMS="$(pg_restore --list "$DUMP" | grep -c . || true)"
SIZE="$(du -h "$DUMP" | cut -f1)"
TABLES="$(grep -c . "$COUNTS" || true)"
ROWS="$(awk '{s+=$2} END {print s+0}' "$COUNTS")"
if [ "$ITEMS" -lt 10 ] || [ "$TABLES" -lt 1 ]; then
  echo "The backup looks empty or damaged. Do not rely on it." >&2
  exit 1
fi

echo
echo "Backup OK"
echo "  file:   $DUMP ($SIZE)"
echo "  tables: $TABLES, rows: $ROWS"
if [ -n "$AUTHDUMP" ]; then
  echo "  logins: $AUTHDUMP (contains password hashes: guard it like a password)"
fi
echo "Next: copy it somewhere safe, and test it with: bash tools/restore_check_local.sh \"$DUMP\""
