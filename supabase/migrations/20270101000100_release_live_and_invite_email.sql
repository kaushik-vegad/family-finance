-- "New version" message, live family updates, and invite emails.
-- Review this migration before applying it to Supabase, and back up first.
-- Run it BEFORE installing the app version that goes with it. Additive only;
-- the older app keeps working.

BEGIN;

-- 1. The newest app version ------------------------------------------------
-- At most one row. Written only from the SQL Editor (tools/announce_release.sql);
-- the app can only read it.
CREATE TABLE IF NOT EXISTS public.app_release (
  only_row boolean PRIMARY KEY DEFAULT true CHECK (only_row),
  version_code integer NOT NULL CHECK (version_code > 0),
  version_name text NOT NULL CHECK (char_length(version_name) BETWEEN 1 AND 30),
  download_url text NOT NULL CHECK (
    download_url ~ '^https://[^[:space:]]+$' AND char_length(download_url) <= 500),
  notes text CHECK (char_length(notes) <= 300),
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.app_release ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.app_release FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.app_release TO authenticated;
DROP POLICY IF EXISTS app_release_read ON public.app_release;
CREATE POLICY app_release_read ON public.app_release
  FOR SELECT TO authenticated USING (true);

-- 2. Live updates ------------------------------------------------------------
-- Supabase Realtime tells the app when these change. It sends a row only to
-- people whose own row rules let them read it.
DO $$
DECLARE
  t text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    CREATE PUBLICATION supabase_realtime;
  END IF;
  FOREACH t IN ARRAY ARRAY['transactions', 'accounts'] LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = t
    ) THEN
      EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
    END IF;
  END LOOP;
END $$;

-- 3. Invite emails -----------------------------------------------------------
-- Who asked for an email to whom, so that nobody can use this to send spam.
CREATE TABLE IF NOT EXISTS private.invite_email_log (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  sent_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  email text NOT NULL,
  sent_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS invite_email_log_sent_at_idx
  ON private.invite_email_log (sent_at);
ALTER TABLE private.invite_email_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.invite_email_log FROM PUBLIC, anon, authenticated;

-- Called by the send-invite function as the person who is inviting. Checks
-- that they may, that the invite is really waiting, and the limits; notes the
-- email; and returns what goes into it.
CREATE OR REPLACE FUNCTION public.prepare_invite_email(
  p_household_id uuid,
  p_email text
)
RETURNS TABLE (household_name text, invited_by_name text, app_link text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_since timestamptz := now() - interval '24 hours';
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.household_members hm
    JOIN public.households h ON h.id = hm.household_id
    WHERE hm.household_id = p_household_id AND hm.user_id = v_user
      AND hm.role IN ('owner', 'admin') AND h.workspace_type = 'family'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.household_invitations i
    WHERE i.household_id = p_household_id
      AND lower(btrim(i.invite_email)) = v_email
      AND i.accepted_at IS NULL AND i.expires_at > now()
  ) THEN
    RAISE EXCEPTION 'There is no open invite for this email' USING ERRCODE = '42501';
  END IF;

  -- One at a time, so that the limits hold for requests sent together.
  PERFORM pg_advisory_xact_lock(hashtextextended('invite_email', 0));
  DELETE FROM private.invite_email_log l WHERE l.sent_at < now() - interval '30 days';
  IF (SELECT count(*) FROM private.invite_email_log l
      WHERE l.sent_by = v_user AND l.sent_at > v_since) >= 10
     OR (SELECT count(*) FROM private.invite_email_log l
         WHERE l.email = v_email AND l.sent_at > v_since) >= 3
     OR (SELECT count(*) FROM private.invite_email_log l
         WHERE l.sent_at > v_since) >= 100 THEN
    RAISE EXCEPTION 'Too many invite emails today' USING ERRCODE = '54000';
  END IF;
  INSERT INTO private.invite_email_log (sent_by, email) VALUES (v_user, v_email);

  RETURN QUERY
  SELECT h.name, p.display_name, (SELECT r.download_url FROM public.app_release r)
  FROM public.households h
  LEFT JOIN public.profiles p ON p.id = v_user
  WHERE h.id = p_household_id;
END;
$$;
REVOKE ALL ON FUNCTION public.prepare_invite_email(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.prepare_invite_email(uuid, text) TO authenticated;

COMMIT;
