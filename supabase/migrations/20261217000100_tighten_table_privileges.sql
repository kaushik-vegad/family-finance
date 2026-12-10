-- Security hardening: remove table privileges that nothing uses.
-- Review this migration before applying it to Supabase.
--
-- Why: row level security already stops signed-in users from changing rows
-- unless a policy allows it, so today these extra privileges do nothing. But
-- they are a second lock that is currently left open: if a policy were ever
-- added by mistake, or RLS switched off on a table, the privilege would let
-- the change through. This closes the second lock.
--
-- What it removes from the roles `anon` and `authenticated`, in schema public:
--   * TRUNCATE, TRIGGER and REFERENCES on every table (never needed by the app;
--     TRUNCATE is not covered by row level security at all).
--   * INSERT / UPDATE / DELETE on a table when NO policy allows that kind of
--     change. Those changes are already refused today, so nothing the app does
--     can stop working.
--   * Every privilege except SELECT on views.
-- Column-level privileges (for example on investment_details) are not touched.
-- Future tables: TRUNCATE, TRIGGER and REFERENCES are no longer granted by
-- default.
--
-- NO DATA IS CHANGED OR DELETED. It only removes privileges, and it can be
-- undone with GRANT. Each removal is printed as a NOTICE.

DO $$
DECLARE
  r record;
  v_role text;
  v_cmd text;
  v_polcmd "char";
BEGIN
  FOR r IN
    SELECT c.oid, c.relname, c.relkind
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'v', 'm')
    ORDER BY c.relname
  LOOP
    FOREACH v_role IN ARRAY ARRAY['anon', 'authenticated'] LOOP
      -- Never needed, and not covered by RLS.
      FOREACH v_cmd IN ARRAY ARRAY['TRUNCATE', 'TRIGGER', 'REFERENCES'] LOOP
        IF has_table_privilege(v_role, r.oid, v_cmd) THEN
          EXECUTE format('REVOKE %s ON TABLE public.%I FROM %I', v_cmd, r.relname, v_role);
          RAISE NOTICE 'revoked % on % from %', v_cmd, r.relname, v_role;
        END IF;
      END LOOP;

      -- Writes: tables keep a privilege only if a policy exists for it; views
      -- are read-only.
      FOREACH v_cmd IN ARRAY ARRAY['INSERT', 'UPDATE', 'DELETE'] LOOP
        IF NOT has_table_privilege(v_role, r.oid, v_cmd) THEN
          CONTINUE;
        END IF;
        IF r.relkind IN ('v', 'm') THEN
          EXECUTE format('REVOKE %s ON TABLE public.%I FROM %I', v_cmd, r.relname, v_role);
          RAISE NOTICE 'revoked % on view % from %', v_cmd, r.relname, v_role;
          CONTINUE;
        END IF;
        v_polcmd := CASE v_cmd WHEN 'INSERT' THEN 'a' WHEN 'UPDATE' THEN 'w' ELSE 'd' END;
        IF NOT EXISTS (
          SELECT 1 FROM pg_policy p
          WHERE p.polrelid = r.oid AND p.polcmd IN (v_polcmd, '*')
        ) THEN
          EXECUTE format('REVOKE %s ON TABLE public.%I FROM %I', v_cmd, r.relname, v_role);
          RAISE NOTICE 'revoked % on % from % (no policy allows it)', v_cmd, r.relname, v_role;
        END IF;
      END LOOP;
    END LOOP;
  END LOOP;
END $$;

-- Tables created from now on do not get these three by default.
ALTER DEFAULT PRIVILEGES IN SCHEMA public
  REVOKE TRUNCATE, TRIGGER, REFERENCES ON TABLES FROM anon, authenticated;
