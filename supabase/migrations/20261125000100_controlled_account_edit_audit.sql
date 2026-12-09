-- Controlled account editing with field-level audit history.
-- Direct UPDATE privileges on public.accounts remain revoked from clients.
-- Apply only after reviewing this migration.

BEGIN;

CREATE TABLE IF NOT EXISTS public.account_change_history (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  household_id uuid NOT NULL,
  account_id uuid NOT NULL,
  actor_user_id uuid REFERENCES auth.users(id),
  changed_at timestamptz NOT NULL DEFAULT now(),
  old_name text,
  new_name text,
  old_institution_name text,
  new_institution_name text,
  old_last_four text,
  new_last_four text,
  old_opening_balance_minor bigint,
  new_opening_balance_minor bigint
);

CREATE INDEX IF NOT EXISTS account_change_history_account_date_idx
  ON public.account_change_history(account_id, changed_at DESC);

ALTER TABLE public.account_change_history ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS account_change_history_read_authorized
  ON public.account_change_history;
CREATE POLICY account_change_history_read_authorized
  ON public.account_change_history
  FOR SELECT TO authenticated
  USING (private.can_access_account(account_id, household_id));

REVOKE ALL ON TABLE public.account_change_history FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.account_change_history TO authenticated;

CREATE OR REPLACE FUNCTION private.write_account_change_history()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.account_change_history (
    household_id,
    account_id,
    actor_user_id,
    old_name,
    new_name,
    old_institution_name,
    new_institution_name,
    old_last_four,
    new_last_four,
    old_opening_balance_minor,
    new_opening_balance_minor
  ) VALUES (
    NEW.household_id,
    NEW.id,
    auth.uid(),
    OLD.name,
    NEW.name,
    OLD.institution_name,
    NEW.institution_name,
    OLD.last_four,
    NEW.last_four,
    OLD.opening_balance_minor,
    NEW.opening_balance_minor
  );
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.write_account_change_history()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS accounts_write_change_history ON public.accounts;
CREATE TRIGGER accounts_write_change_history
AFTER UPDATE OF name, institution_name, last_four, opening_balance_minor
ON public.accounts
FOR EACH ROW
WHEN (
  OLD.name IS DISTINCT FROM NEW.name
  OR OLD.institution_name IS DISTINCT FROM NEW.institution_name
  OR OLD.last_four IS DISTINCT FROM NEW.last_four
  OR OLD.opening_balance_minor IS DISTINCT FROM NEW.opening_balance_minor
)
EXECUTE FUNCTION private.write_account_change_history();

CREATE OR REPLACE FUNCTION public.update_account_details(
  p_account_id uuid,
  p_name text,
  p_institution_name text,
  p_last_four text,
  p_opening_balance_minor bigint
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_account public.accounts%ROWTYPE;
  v_workspace_type text;
  v_personal_owner_user_id uuid;
  v_name text;
  v_institution_name text;
  v_last_four text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING ERRCODE = '42501';
  END IF;

  v_name := btrim(coalesce(p_name, ''));
  v_institution_name := NULLIF(btrim(coalesce(p_institution_name, '')), '');
  v_last_four := NULLIF(btrim(coalesce(p_last_four, '')), '');

  IF length(v_name) NOT BETWEEN 1 AND 80 THEN
    RAISE EXCEPTION 'Account name must be between 1 and 80 characters'
      USING ERRCODE = '22023';
  END IF;
  IF v_institution_name IS NOT NULL AND length(v_institution_name) > 100 THEN
    RAISE EXCEPTION 'Institution name must be 100 characters or fewer'
      USING ERRCODE = '22023';
  END IF;
  IF v_last_four IS NOT NULL AND v_last_four !~ '^[0-9]{4}$' THEN
    RAISE EXCEPTION 'Last four digits must contain exactly four numbers'
      USING ERRCODE = '22023';
  END IF;
  IF p_opening_balance_minor IS NULL THEN
    RAISE EXCEPTION 'Opening balance is required'
      USING ERRCODE = '22023';
  END IF;

  SELECT a.*
  INTO v_account
  FROM public.accounts AS a
  WHERE a.id = p_account_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Account not found';
  END IF;

  IF NOT private.can_access_account(v_account.id, v_account.household_id) THEN
    RAISE EXCEPTION 'You cannot access this account'
      USING ERRCODE = '42501';
  END IF;

  SELECT h.workspace_type, h.personal_owner_user_id
  INTO v_workspace_type, v_personal_owner_user_id
  FROM public.households AS h
  WHERE h.id = v_account.household_id;

  IF v_workspace_type = 'personal' THEN
    IF v_account.visibility <> 'personal'
       OR v_account.owner_user_id <> auth.uid()
       OR v_personal_owner_user_id <> auth.uid()
       OR NOT private.has_household_role(
         v_account.household_id, ARRAY['owner']::text[]
       ) THEN
      RAISE EXCEPTION 'Only the Personal Workspace owner can edit this account'
        USING ERRCODE = '42501';
    END IF;
  ELSIF v_workspace_type = 'family' THEN
    IF v_account.visibility <> 'shared'
       OR v_account.owner_user_id IS NOT NULL
       OR NOT private.has_household_role(
         v_account.household_id, ARRAY['owner', 'admin']::text[]
       ) THEN
      RAISE EXCEPTION 'Only Family Workspace owners and admins can edit shared accounts'
        USING ERRCODE = '42501';
    END IF;
  ELSE
    RAISE EXCEPTION 'Unsupported workspace type'
      USING ERRCODE = '42501';
  END IF;

  -- Workspace, visibility, ownership, account type and currency are immutable here.
  -- Existing transactions are not modified. The balance view recalculates from
  -- the new opening balance plus the unchanged transaction history.
  UPDATE public.accounts
  SET name = v_name,
      institution_name = v_institution_name,
      last_four = v_last_four,
      opening_balance_minor = p_opening_balance_minor,
      updated_at = now()
  WHERE id = v_account.id;
END;
$$;

REVOKE ALL ON FUNCTION public.update_account_details(uuid, text, text, text, bigint)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.update_account_details(uuid, text, text, text, bigint)
  TO authenticated;

COMMIT;
