-- Change the category of an entry.
--
-- Entries stay append-only from the client: there is still no UPDATE policy
-- on public.transactions. This adds one function that changes only
-- category_name, and a table that keeps every change (from, to, who, when),
-- so the record still shows what happened. Amount, account, date, type and
-- everything else stay locked.
--
-- Additive only: one new table, one new function. Nothing is dropped,
-- renamed or rewritten.
--
-- Rules (checked in the function):
--   - signed in, and an owner, admin or member of the entry's workspace;
--   - the entry is one the caller can see (same rule as reading entries);
--   - only expenses and income, not transfers, and not a reversal row;
--   - the new category is an existing category of the same kind (expense or
--     income) in that workspace;
--   - nothing happens if it is already that category.
-- The existing audit trigger on transactions also logs the UPDATE.

BEGIN;

CREATE TABLE IF NOT EXISTS public.transaction_category_changes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id uuid NOT NULL REFERENCES public.transactions(id),
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  from_category text,
  to_category text NOT NULL,
  changed_by uuid REFERENCES auth.users(id),
  changed_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS transaction_category_changes_txn_idx
  ON public.transaction_category_changes (transaction_id, changed_at DESC);

ALTER TABLE public.transaction_category_changes ENABLE ROW LEVEL SECURITY;

-- Read: whoever can see the entry. No insert, update or delete policies:
-- rows are written only by the function below.
DROP POLICY IF EXISTS transaction_category_changes_select
  ON public.transaction_category_changes;
CREATE POLICY transaction_category_changes_select
ON public.transaction_category_changes FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.transactions t
    WHERE t.id = transaction_category_changes.transaction_id
  )
);

REVOKE ALL ON public.transaction_category_changes FROM anon;
GRANT SELECT ON public.transaction_category_changes TO authenticated;

CREATE OR REPLACE FUNCTION public.set_transaction_category(
  p_transaction_id uuid,
  p_category text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_row public.transactions%rowtype;
  v_name text := btrim(coalesce(p_category, ''));
  v_canonical text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Sign in first' USING errcode = '42501';
  END IF;

  IF length(v_name) < 1 OR length(v_name) > 80 THEN
    RAISE EXCEPTION 'Choose a category' USING errcode = '22023';
  END IF;

  SELECT * INTO v_row
  FROM public.transactions
  WHERE id = p_transaction_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Entry not found' USING errcode = 'P0002';
  END IF;

  IF NOT private.has_household_role(
    v_row.household_id,
    array['owner', 'admin', 'member']::text[]
  ) THEN
    RAISE EXCEPTION 'You can only look at entries in this workspace'
      USING errcode = '42501';
  END IF;

  -- The same rule as reading entries: both accounts must be visible.
  IF (v_row.account_id, v_row.household_id)
       NOT IN (SELECT * FROM private.visible_accounts())
     OR (v_row.transfer_account_id IS NOT NULL
         AND (v_row.transfer_account_id, v_row.household_id)
               NOT IN (SELECT * FROM private.visible_accounts())) THEN
    RAISE EXCEPTION 'Entry not found' USING errcode = 'P0002';
  END IF;

  IF v_row.transaction_type NOT IN ('expense', 'income') THEN
    RAISE EXCEPTION 'Only expenses and income have a category'
      USING errcode = '22023';
  END IF;

  IF v_row.reversal_of_id IS NOT NULL THEN
    RAISE EXCEPTION 'A reversal keeps the category of what it reverses'
      USING errcode = '22023';
  END IF;

  SELECT c.name INTO v_canonical
  FROM public.categories c
  WHERE c.household_id = v_row.household_id
    AND c.kind = v_row.transaction_type
    AND lower(btrim(c.name)) = lower(v_name)
  LIMIT 1;

  IF v_canonical IS NULL THEN
    RAISE EXCEPTION 'No % category called %', v_row.transaction_type, v_name
      USING errcode = '22023';
  END IF;

  IF v_row.category_name IS NOT DISTINCT FROM v_canonical THEN
    RETURN;
  END IF;

  UPDATE public.transactions
  SET category_name = v_canonical
  WHERE id = v_row.id;

  INSERT INTO public.transaction_category_changes (
    transaction_id, household_id, from_category, to_category, changed_by
  ) VALUES (
    v_row.id, v_row.household_id, v_row.category_name, v_canonical, auth.uid()
  );
END;
$$;

REVOKE ALL ON FUNCTION public.set_transaction_category(uuid, text)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION public.set_transaction_category(uuid, text)
  TO authenticated;

COMMIT;
