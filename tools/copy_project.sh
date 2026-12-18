#!/usr/bin/env bash
# Copies the Family Finance database from one Supabase project to another
# (for example from Sydney to Mumbai): the app's tables, rules, functions,
# permissions and data, plus the login accounts, so everyone signs in with the
# same password and sees the same data.
#
#   bash tools/copy_project.sh dump      # reads the OLD project. Changes nothing there.
#   bash tools/copy_project.sh restore   # loads into the NEW, EMPTY project.
#
# Each step asks for a connection string (Supabase: Connect > Session pooler,
# with your database password filled in). It is typed, not shown, and never
# saved. Do not paste it into chat.
#
# The files go into ~/ff-move (never inside the repo). They hold all your
# financial data and the login password hashes: delete the folder once the
# move is checked (rm -rf ~/ff-move).
#
# What restore does, in ONE transaction (if anything fails, nothing is kept):
#   1. checks the new project is empty and has the extensions the old one uses;
#   2. removes the new project's "grant API access automatically" defaults, so
#      tables get exactly the old project's permissions and no more;
#   3. creates the structure, then loads the data with triggers paused (no
#      audit rows, no duplicate workspaces, no balance checks on old entries);
#   4. re-creates the two triggers on auth.users that the copy leaves out.
# Then it compares, table by table, the row counts and the full structure and
# security listing (tools/schema_fingerprint.sql) with the old project's.
#
# Needs PostgreSQL 17 client tools:  sudo apt install postgresql-client-17
set -euo pipefail
set +x

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIR="${FF_MOVE_DIR:-$HOME/ff-move}"
STEP="${1:-}"

case "$STEP" in
  dump|restore) ;;
  *) echo "Usage: bash tools/copy_project.sh dump|restore" >&2; exit 1 ;;
esac

# The newest pg_dump / psql installed (Supabase runs PostgreSQL 17).
BIN="$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1 || true)"
PG_DUMP="$BIN/pg_dump"; PSQL="$BIN/psql"
[ -x "$PG_DUMP" ] || PG_DUMP="$(command -v pg_dump)"
[ -x "$PSQL" ] || PSQL="$(command -v psql)"

ask_url() {  # $1 = label, $2 = variable to fill
  local url="${!2:-}"
  if [ -z "$url" ]; then
    read -rsp "Connection string for the $1 project (input hidden): " url
    echo
  fi
  [ -n "$url" ] || { echo "No connection string given." >&2; exit 1; }
  printf -v "$2" '%s' "$url"
}

q() { "$PSQL" "$1" -X -v ON_ERROR_STOP=1 -At -c "$2"; }

check_versions() {  # $1 = url
  local server client
  server="$(q "$1" 'show server_version_num' | cut -c1-2)"
  client="$("$PG_DUMP" --version | grep -oE '[0-9]+' | head -1)"
  if [ "$client" -lt "$server" ]; then
    echo "pg_dump is version $client but the database is $server." >&2
    echo "Install the matching tools:  sudo apt install postgresql-client-$server" >&2
    exit 1
  fi
}

APP_SCHEMAS_SQL="select nspname from pg_namespace
  where nspname in ('public', 'private') order by 1"

counts() {  # $1 = url -> 'schema.table rows' lines
  local url="$1"
  q "$url" "select n.nspname || '.' || c.relname from pg_class c
            join pg_namespace n on n.oid = c.relnamespace
            where c.relkind in ('r','p')
              and (n.nspname in ('public','private')
                   or (n.nspname = 'auth' and c.relname in ('users','identities')))
            order by 1" |
  while read -r table; do
    echo "$table $(q "$url" "select count(*) from $table")"
  done
}

fingerprint() {  # $1 = url
  "$PSQL" "$1" -X -v ON_ERROR_STOP=1 -At -F ' | ' -f "$ROOT/tools/schema_fingerprint.sql"
}

if [ "$STEP" = "dump" ]; then
  ask_url "OLD (copy from)" SOURCE_DB_URL
  check_versions "$SOURCE_DB_URL"
  umask 077
  mkdir -p "$DIR"; chmod 700 "$DIR"
  case "$DIR/" in "$ROOT"/*) echo "Refusing to write inside the repository." >&2; exit 1 ;; esac

  mapfile -t schemas < <(q "$SOURCE_DB_URL" "$APP_SCHEMAS_SQL")
  args=(); for s in "${schemas[@]}"; do args+=(--schema="$s"); done
  echo "App schemas: ${schemas[*]}"

  q "$SOURCE_DB_URL" "select extname from pg_extension order by 1" > "$DIR/extensions.txt"

  echo "Dumping the structure, rules and permissions..."
  "$PG_DUMP" "$SOURCE_DB_URL" --schema-only --no-owner "${args[@]}" --file="$DIR/schema.sql"
  # Every Supabase project already has the public schema.
  sed -i 's/^CREATE SCHEMA public;$/-- CREATE SCHEMA public;  (already exists)/' "$DIR/schema.sql"
  echo "Dumping the data..."
  "$PG_DUMP" "$SOURCE_DB_URL" --data-only --no-owner --no-privileges "${args[@]}" \
    --file="$DIR/data-app.sql"
  echo "Dumping the login accounts..."
  "$PG_DUMP" "$SOURCE_DB_URL" --data-only --no-owner --no-privileges \
    --table=auth.users --table=auth.identities --file="$DIR/data-auth.sql"

  # The two triggers on auth.users, exactly as the old project has them.
  # (search_path cleared so every name is written in full, e.g. public.fn())
  q "$SOURCE_DB_URL" "set search_path = ''; select pg_get_triggerdef(t.oid) || ';' from pg_trigger t
     where t.tgrelid = 'auth.users'::regclass and not t.tgisinternal order by t.tgname" \
     | grep '^CREATE' > "$DIR/auth-triggers.sql" || true

  echo "Counting rows and listing structure and security..."
  counts "$SOURCE_DB_URL" > "$DIR/counts-old.txt"
  fingerprint "$SOURCE_DB_URL" > "$DIR/fingerprint-old.txt"
  chmod 600 "$DIR"/*

  echo
  echo "Dump OK, in $DIR"
  echo "  tables: $(grep -c . "$DIR/counts-old.txt"), rows: $(awk '{s+=$2} END {print s+0}' "$DIR/counts-old.txt")"
  echo "  logins: $(grep '^auth.users ' "$DIR/counts-old.txt" | awk '{print $2}')"
  echo "  triggers on auth.users: $(grep -c . "$DIR/auth-triggers.sql")"
  echo "  structure and security items: $(grep -c . "$DIR/fingerprint-old.txt")"
  echo "Next: bash tools/copy_project.sh restore   (with the NEW project's connection string)"
  exit 0
fi

# ---- restore ---------------------------------------------------------------
for f in schema.sql data-app.sql data-auth.sql auth-triggers.sql counts-old.txt \
         fingerprint-old.txt extensions.txt; do
  [ -f "$DIR/$f" ] || { echo "Missing $DIR/$f. Run the dump step first." >&2; exit 1; }
done
ask_url "NEW (copy into)" TARGET_DB_URL
check_versions "$TARGET_DB_URL"

echo "Checking the new project is empty..."
existing="$(q "$TARGET_DB_URL" "select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in ('public','private') and c.relkind in ('r','p','v','m','S','f')")"
users="$(q "$TARGET_DB_URL" "select count(*) from auth.users")"
if [ "$existing" != "0" ] || [ "$users" != "0" ]; then
  echo "The new project is not empty ($existing tables, $users logins). Stopping: nothing was changed." >&2
  exit 1
fi

missing=""
while read -r ext; do
  [ -z "$ext" ] && continue
  present="$(q "$TARGET_DB_URL" "select count(*) from pg_extension where extname = '$ext'")"
  if [ "$present" = "0" ]; then
    available="$(q "$TARGET_DB_URL" "select count(*) from pg_available_extensions where name = '$ext'")"
    [ "$available" = "0" ] && continue   # not offered here; reported by the listing check
    missing="$missing $ext"
  fi
done < "$DIR/extensions.txt"
if [ -n "$missing" ]; then
  echo "Enable these extensions in the new project first (Database > Extensions):$missing" >&2
  echo "Nothing was changed." >&2
  exit 1
fi

# Step 2: the new project's own automatic grants. Cleared for the duration of
# the load, so each table ends up with exactly the permissions it has in the
# old project. The old project's own defaults come back from schema.sql.
cat > "$DIR/clear-defaults.sql" <<'SQL'
alter default privileges for role postgres in schema public
  revoke all on tables from anon, authenticated, service_role;
alter default privileges for role postgres in schema public
  revoke all on sequences from anon, authenticated, service_role;
alter default privileges for role postgres in schema public
  revoke all on functions from anon, authenticated, service_role;
SQL

# Default privileges that belong to Supabase's own roles (supabase_admin and
# the like) are set up by Supabase in every project, and the postgres user is
# not allowed to change them. Only postgres's own are applied from the copy.
awk '
  /^ALTER DEFAULT PRIVILEGES FOR ROLE / && $6 != "postgres" { print "-- skipped (Supabase role): " $0; skipped++; next }
  { print }
  END { print skipped + 0 > "/dev/stderr" }
' "$DIR/schema.sql" > "$DIR/schema-load.sql" 2> "$DIR/skipped.txt"
echo "Skipping $(cat "$DIR/skipped.txt") default-privilege line(s) that belong to Supabase's own roles."

echo "Loading (one transaction: all or nothing)..."
"$PSQL" "$TARGET_DB_URL" -X -q --single-transaction -v ON_ERROR_STOP=1 \
  -f "$DIR/clear-defaults.sql" \
  -f "$DIR/schema-load.sql" \
  -c "set session_replication_role = replica" \
  -f "$DIR/data-auth.sql" \
  -f "$DIR/data-app.sql" \
  -c "set session_replication_role = origin" \
  -f "$DIR/auth-triggers.sql" > "$DIR/restore.log" 2>&1 || {
    echo "The load failed, and nothing was kept in the new project. Last lines:" >&2
    tail -5 "$DIR/restore.log" | sed 's/postgresql:[^ ]*/[connection]/g' >&2
    exit 1
  }

echo "Comparing row counts..."
counts "$TARGET_DB_URL" > "$DIR/counts-new.txt"
echo "Comparing structure and security..."
fingerprint "$TARGET_DB_URL" > "$DIR/fingerprint-new.txt"
chmod 600 "$DIR"/*

ok=1
if diff -u "$DIR/counts-old.txt" "$DIR/counts-new.txt" > "$DIR/counts.diff"; then
  echo "  rows: identical ($(awk '{s+=$2} END {print s+0}' "$DIR/counts-new.txt") rows in $(grep -c . "$DIR/counts-new.txt") tables)"
else
  ok=0; echo "  rows: DIFFERENT (see $DIR/counts.diff)"
fi
if diff -u "$DIR/fingerprint-old.txt" "$DIR/fingerprint-new.txt" > "$DIR/fingerprint.diff"; then
  echo "  structure and security: identical ($(grep -c . "$DIR/fingerprint-new.txt") items)"
else
  ok=0; echo "  structure and security: DIFFERENT (see $DIR/fingerprint.diff)"
fi
if [ "$ok" = 1 ]; then
  echo "Copy OK. The new project matches the old one."
else
  echo "The copy finished but does not match. Send the .diff files' first lines (they hold names, not data)." >&2
  exit 1
fi
