-- Join a Family Workspace without typing a code.
-- Review this migration before applying it to Supabase, and back up first.
-- Run it BEFORE installing the app version that goes with it. Additive only:
-- new functions. Codes already sent keep working, and those invites also show
-- up as a Join button.
--
-- An invite is for one email address. Whoever signs in with that address, and
-- has confirmed that it is theirs, sees the invite and can join or decline.
-- Keep "Confirm email" switched on in Supabase (Authentication > Sign In /
-- Providers > Email): with it off, every address counts as confirmed.

BEGIN;

-- The signed-in person's email, only when they have confirmed it.
CREATE OR REPLACE FUNCTION private.confirmed_email()
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  RETURN (
    SELECT lower(btrim(u.email)) FROM auth.users u
    WHERE u.id = auth.uid() AND u.email_confirmed_at IS NOT NULL
  );
END;
$$;
REVOKE ALL ON FUNCTION private.confirmed_email() FROM PUBLIC, anon, authenticated;

-- Invites someone, or sends a new invite in place of one still waiting.
-- create_household_invite checks who may do this, the address and the role.
CREATE OR REPLACE FUNCTION public.invite_household_member(
  p_household_id uuid,
  p_email text,
  p_role text DEFAULT 'member'
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_token text;
BEGIN
  v_token := public.create_household_invite(p_household_id, v_email, p_role);

  IF EXISTS (
    SELECT 1 FROM public.household_members hm
    JOIN auth.users u ON u.id = hm.user_id
    WHERE hm.household_id = p_household_id AND lower(btrim(u.email)) = v_email
  ) THEN
    RAISE EXCEPTION '% is already in this workspace.', v_email;
  END IF;

  DELETE FROM public.household_invitations i
  WHERE i.household_id = p_household_id
    AND lower(btrim(i.invite_email)) = v_email
    AND i.accepted_at IS NULL
    AND i.token_hash <> encode(
      extensions.digest(convert_to(v_token, 'UTF8'), 'sha256'), 'hex');
END;
$$;
REVOKE ALL ON FUNCTION public.invite_household_member(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.invite_household_member(uuid, text, text) TO authenticated;

-- Invites waiting for the signed-in person, the newest for each workspace.
CREATE OR REPLACE FUNCTION public.my_household_invites()
RETURNS TABLE (
  id uuid, household_name text, invited_role text, invited_by_name text,
  expires_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_email text := private.confirmed_email();
BEGIN
  IF v_email IS NULL THEN
    RETURN;
  END IF;
  RETURN QUERY
  SELECT DISTINCT ON (i.household_id)
    i.id, h.name, i.invited_role, p.display_name, i.expires_at
  FROM public.household_invitations i
  JOIN public.households h
    ON h.id = i.household_id AND h.workspace_type = 'family'
  LEFT JOIN public.profiles p ON p.id = i.invited_by
  WHERE lower(btrim(i.invite_email)) = v_email
    AND i.accepted_at IS NULL
    AND i.expires_at > now()
    AND NOT EXISTS (
      SELECT 1 FROM public.household_members hm
      WHERE hm.household_id = i.household_id AND hm.user_id = auth.uid())
  ORDER BY i.household_id, i.created_at DESC;
END;
$$;
REVOKE ALL ON FUNCTION public.my_household_invites() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_household_invites() TO authenticated;

-- Joins, or declines, one of them. Returns the workspace joined, or null.
CREATE OR REPLACE FUNCTION public.answer_household_invite(
  p_invite_id uuid,
  p_join boolean
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_email text := private.confirmed_email();
  v_invite public.household_invitations%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_join IS NULL THEN
    RAISE EXCEPTION 'Choose join or decline' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_invite FROM public.household_invitations i
  WHERE i.id = p_invite_id FOR UPDATE;
  -- One answer for every reason, so nothing is learned about other invites.
  IF v_invite.id IS NULL
     OR v_email IS NULL
     OR lower(btrim(v_invite.invite_email)) <> v_email
     OR v_invite.accepted_at IS NOT NULL
     OR v_invite.expires_at <= now()
     OR NOT EXISTS (SELECT 1 FROM public.households h
                    WHERE h.id = v_invite.household_id
                      AND h.workspace_type = 'family') THEN
    RAISE EXCEPTION 'This invite is no longer open. Ask them to invite you again.';
  END IF;

  IF p_join THEN
    INSERT INTO public.household_members (household_id, user_id, role)
    VALUES (v_invite.household_id, auth.uid(), v_invite.invited_role)
    ON CONFLICT (household_id, user_id) DO NOTHING;
    UPDATE public.household_invitations SET accepted_at = now()
    WHERE id = v_invite.id;
  END IF;

  -- Declined, or older ones for the same workspace that are now pointless.
  DELETE FROM public.household_invitations i
  WHERE i.household_id = v_invite.household_id
    AND lower(btrim(i.invite_email)) = v_email
    AND i.accepted_at IS NULL;

  RETURN CASE WHEN p_join THEN v_invite.household_id END;
END;
$$;
REVOKE ALL ON FUNCTION public.answer_household_invite(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.answer_household_invite(uuid, boolean) TO authenticated;

COMMIT;
