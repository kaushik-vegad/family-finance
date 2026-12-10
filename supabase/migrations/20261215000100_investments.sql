-- Investments: what each holding is, and what it is worth.
-- Review this migration before applying it to Supabase.
--
-- How it works: every holding is an ordinary ACCOUNT of type 'investment'
-- (an existing type). Money put in is a transfer into it and money taken out
-- is a transfer out of it, so SIPs set up under Recurring count by themselves
-- and nothing in transactions changes. This migration only adds:
--   * public.investment_details: the kind of holding (stocks, mutual funds,
--     FD, gold ...) and when the first money went in.
--   * public.investment_valuations: what the holding is worth on a date, typed
--     in by hand. The latest one is its current value.
--
-- ADDITIVE ONLY: two new tables and one function. No existing row is touched.

-- 1. What the holding is ---------------------------------------------------------
CREATE TABLE public.investment_details (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id uuid NOT NULL UNIQUE REFERENCES public.accounts(id) ON DELETE CASCADE,
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  asset_type text NOT NULL DEFAULT 'other' CHECK (asset_type IN (
    'stocks', 'mutual_funds', 'fixed_deposit', 'recurring_deposit',
    'ppf_epf_nps', 'gold', 'bonds', 'real_estate', 'crypto', 'other')),
  institution text CHECK (institution IS NULL OR length(btrim(institution)) BETWEEN 1 AND 100),
  -- When the money already in the account at the start first went in.
  opening_date date,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'closed')),
  notes text CHECK (notes IS NULL OR length(notes) <= 500),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX investment_details_household_idx ON public.investment_details (household_id);

-- 2. What it is worth ----------------------------------------------------------------
CREATE TABLE public.investment_valuations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id uuid NOT NULL REFERENCES public.accounts(id) ON DELETE CASCADE,
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  as_of_date date NOT NULL,
  value_minor bigint NOT NULL CHECK (value_minor >= 0),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT investment_valuations_one_per_day UNIQUE (account_id, as_of_date)
);

CREATE INDEX investment_valuations_household_idx
  ON public.investment_valuations (household_id, as_of_date DESC);

-- 3. Keep both attached to a real investment account in the same workspace -------
CREATE OR REPLACE FUNCTION private.validate_investment_row()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_type text;
  v_household uuid;
BEGIN
  IF TG_OP = 'UPDATE' AND (
    OLD.account_id IS DISTINCT FROM NEW.account_id
    OR OLD.household_id IS DISTINCT FROM NEW.household_id
  ) THEN
    RAISE EXCEPTION 'An investment record cannot be moved to another account or workspace.'
      USING ERRCODE = '42501';
  END IF;

  SELECT a.account_type, a.household_id INTO v_type, v_household
  FROM public.accounts a WHERE a.id = NEW.account_id;

  IF NOT FOUND OR v_household IS DISTINCT FROM NEW.household_id THEN
    RAISE EXCEPTION 'The investment account does not belong to this workspace.'
      USING ERRCODE = '23514';
  END IF;
  IF v_type IS DISTINCT FROM 'investment' THEN
    RAISE EXCEPTION 'This only applies to investment accounts.'
      USING ERRCODE = '23514';
  END IF;

  -- Only valuations have a date (read through jsonb so the same function can
  -- serve both tables).
  IF TG_TABLE_NAME = 'investment_valuations' THEN
    IF (to_jsonb(NEW) ->> 'as_of_date')::date > current_date + 1 THEN
      RAISE EXCEPTION 'A value cannot be dated in the future.'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  IF TG_OP = 'UPDATE' THEN NEW.updated_at := now(); END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER investment_details_validate
BEFORE INSERT OR UPDATE ON public.investment_details
FOR EACH ROW EXECUTE FUNCTION private.validate_investment_row();

CREATE TRIGGER investment_valuations_validate
BEFORE INSERT OR UPDATE ON public.investment_valuations
FOR EACH ROW EXECUTE FUNCTION private.validate_investment_row();

-- 4. Access follows the holding's own account, so personal holdings stay private --
ALTER TABLE public.investment_details ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.investment_valuations ENABLE ROW LEVEL SECURITY;

CREATE POLICY investment_details_select
ON public.investment_details FOR SELECT TO authenticated
USING (private.can_access_account(account_id, household_id));

CREATE POLICY investment_details_insert
ON public.investment_details FOR INSERT TO authenticated
WITH CHECK (
  created_by = auth.uid()
  AND private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
);

CREATE POLICY investment_details_update
ON public.investment_details FOR UPDATE TO authenticated
USING (
  private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
)
WITH CHECK (
  private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
);

CREATE POLICY investment_valuations_select
ON public.investment_valuations FOR SELECT TO authenticated
USING (private.can_access_account(account_id, household_id));

CREATE POLICY investment_valuations_insert
ON public.investment_valuations FOR INSERT TO authenticated
WITH CHECK (
  created_by = auth.uid()
  AND private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
);

CREATE POLICY investment_valuations_update
ON public.investment_valuations FOR UPDATE TO authenticated
USING (
  private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
)
WITH CHECK (
  private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
);

-- A wrong value can be removed; it is typed-in data, not a ledger entry.
CREATE POLICY investment_valuations_delete
ON public.investment_valuations FOR DELETE TO authenticated
USING (
  private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
);

REVOKE ALL ON public.investment_details FROM anon, authenticated;
GRANT SELECT ON public.investment_details TO authenticated;
GRANT INSERT (account_id, household_id, asset_type, institution, opening_date,
              notes, created_by)
  ON public.investment_details TO authenticated;
GRANT UPDATE (asset_type, institution, opening_date, status, notes)
  ON public.investment_details TO authenticated;

REVOKE ALL ON public.investment_valuations FROM anon, authenticated;
GRANT SELECT, DELETE ON public.investment_valuations TO authenticated;
GRANT INSERT (account_id, household_id, as_of_date, value_minor, created_by)
  ON public.investment_valuations TO authenticated;
GRANT UPDATE (value_minor) ON public.investment_valuations TO authenticated;

-- 5. Create the account, its details and a first value together -----------------
-- SECURITY INVOKER: it runs with the caller's own permissions, so the existing
-- account and investment policies decide whether it is allowed. If any step is
-- refused, nothing is saved.
CREATE OR REPLACE FUNCTION public.create_investment(
  p_household_id uuid,
  p_name text,
  p_asset_type text,
  p_currency text,
  p_invested_minor bigint,
  p_opening_date date,
  p_institution text,
  p_notes text,
  p_value_minor bigint,
  p_value_date date
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_workspace text;
  v_account_id uuid;
  v_visibility text;
  v_owner uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'You must be signed in.' USING ERRCODE = '42501';
  END IF;
  IF p_invested_minor IS NULL OR p_invested_minor < 0 THEN
    RAISE EXCEPTION 'The amount invested cannot be negative.' USING ERRCODE = '22023';
  END IF;
  IF p_value_minor IS NOT NULL AND p_value_minor < 0 THEN
    RAISE EXCEPTION 'The value cannot be negative.' USING ERRCODE = '22023';
  END IF;

  SELECT h.workspace_type INTO v_workspace
  FROM public.households h WHERE h.id = p_household_id;
  IF v_workspace IS NULL THEN
    RAISE EXCEPTION 'Workspace not found.' USING ERRCODE = '42501';
  END IF;

  IF v_workspace = 'personal' THEN
    v_visibility := 'personal';
    v_owner := auth.uid();
  ELSE
    v_visibility := 'shared';
    v_owner := NULL;
  END IF;

  -- The id is chosen here instead of read back with RETURNING: the account
  -- read policy cannot see a row that is still being inserted.
  v_account_id := gen_random_uuid();
  INSERT INTO public.accounts (
    id, household_id, name, account_type, visibility, owner_user_id,
    currency_code, opening_balance_minor
  ) VALUES (
    v_account_id, p_household_id, btrim(p_name), 'investment', v_visibility,
    v_owner, p_currency, p_invested_minor
  );

  INSERT INTO public.investment_details (
    account_id, household_id, asset_type, institution, opening_date, notes,
    created_by
  ) VALUES (
    v_account_id, p_household_id, p_asset_type,
    NULLIF(btrim(p_institution), ''),
    CASE WHEN p_invested_minor > 0 THEN COALESCE(p_opening_date, current_date) END,
    NULLIF(btrim(p_notes), ''), auth.uid()
  );

  IF p_value_minor IS NOT NULL THEN
    INSERT INTO public.investment_valuations (
      account_id, household_id, as_of_date, value_minor, created_by
    ) VALUES (
      v_account_id, p_household_id, COALESCE(p_value_date, current_date),
      p_value_minor, auth.uid()
    );
  END IF;

  RETURN v_account_id;
END;
$$;

REVOKE ALL ON FUNCTION public.create_investment(uuid, text, text, text, bigint,
  date, text, text, bigint, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_investment(uuid, text, text, text, bigint,
  date, text, text, bigint, date) TO authenticated;
