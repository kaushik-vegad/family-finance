# Backups

Free Supabase projects have no automatic backups, so take one yourself:
monthly, and before any big change.

## Take a backup

Get the connection string from Supabase > Connect > **Session pooler**. It
contains your database password: never commit it or paste it in chat.

```
DATABASE_URL='postgresql://postgres.xxxx:PASSWORD@...pooler.supabase.com:5432/postgres' \
  bash tools/backup_database.sh
```

Needs the PostgreSQL client tools, at least as new as your Supabase database
(it is on Postgres 17). Ubuntu's own packages stop at 16, so use the official
repository:

```
sudo apt install -y postgresql-common
sudo /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y
sudo apt install -y postgresql-client-17 postgresql-17
```

If `pg_dump --version` still says 16, run the backup with
`PATH=/usr/lib/postgresql/17/bin:$PATH` in front of the command.

Use the **Session pooler** connection string (Connect button in the dashboard),
not the Direct one: the direct host is IPv6 only and fails on most home and
Codespace networks.

It writes to `~/ff-backups` (never inside the repo):

| File | What it is |
|---|---|
| `ff-DATE.dump` | all your data (the `public` schema) |
| `ff-DATE.counts.txt` | row count of every table, used by the restore check |
| `ff-DATE-auth.dump` | login accounts, with password hashes: the most sensitive file |

Copy them to a second place (another drive or a private encrypted folder).
They are **not encrypted** and hold all your financial data.

## Prove it restores

```
bash tools/restore_check_local.sh ~/ff-backups/ff-DATE.dump
```

This loads the backup into a throwaway local database and compares every
table's row count with the counts taken at backup time. It prints
`RESTORE CHECK PASSED` or lists the tables that differ. Your Supabase project is
never touched. Needs the `postgresql-17` server package (see above).

## If you ever have to rebuild

1. Create a new Supabase project.
2. Apply every migration in `supabase/migrations`, in order (SQL Editor).
3. Restore the login accounts first, then the data:
   `pg_restore --data-only --no-owner -d "$NEW_DATABASE_URL" ff-DATE-auth.dump`
   then `pg_restore --data-only --no-owner --disable-triggers -d "$NEW_DATABASE_URL" ff-DATE.dump`.
4. Run `tools/security_audit.sql` in the SQL Editor to confirm the permissions
   match, then sign in and check balances.

Practise steps 1-4 on a spare free project once, so the first time is not during
an emergency.
