-- SIPs with a yearly step-up, and goals tied to real accounts.
-- Additive only: new nullable columns and one trigger. Nothing is dropped,
-- renamed or rewritten.
--
-- SIP step-up
--   A SIP is a monthly recurring transfer into an investment account. It can
--   go up once a year, by a percentage (step_up_bps, 1000 = 10%) or by a fixed
--   amount (step_up_minor). step_up_from is the date the yearly count runs
--   from (the start date unless given). Whenever the schedule moves past the
--   next anniversary, by automatic posting, Confirm or Skip, a trigger raises
--   amount_minor once per year passed. The posting code is untouched.
--
-- Goals
--   goal_contributions.account_id: the account the money was set aside in or
--     moved to (bank, cash or wallet), or put into (an investment).
--   goal_contributions.method: 'set_aside' (stays in the account, no
--     transfer), 'moved' (a transfer to another account) or 'invested'.
--   goal_contributions.transaction_id: the transfer, when there was one.
--   savings_goals.investment_account_id: an investment whose value counts
--     towards the goal (a SIP linked to it).
--   Old contributions keep all three empty: "not linked to an account".

BEGIN;

ALTER TABLE public.recurring_transactions
  ADD COLUMN IF NOT EXISTS step_up_bps integer,
  ADD COLUMN IF NOT EXISTS step_up_minor bigint,
  ADD COLUMN IF NOT EXISTS step_up_from date;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                 WHERE conname = 'recurring_step_up_check') THEN
    ALTER TABLE public.recurring_transactions
      ADD CONSTRAINT recurring_step_up_check CHECK (
        (step_up_bps IS NULL OR step_up_bps BETWEEN 1 AND 10000)
        AND (step_up_minor IS NULL OR step_up_minor > 0)
        AND NOT (step_up_bps IS NOT NULL AND step_up_minor IS NOT NULL)
      );
  END IF;
END $$;

CREATE OR REPLACE FUNCTION private.apply_recurring_step_up()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_next date;
  v_guard integer := 0;
BEGIN
  IF NEW.step_up_bps IS NULL AND NEW.step_up_minor IS NULL THEN
    RETURN NEW;
  END IF;
  IF NEW.next_due_date IS NULL OR OLD.next_due_date IS NULL
     OR NEW.next_due_date <= OLD.next_due_date THEN
    RETURN NEW;
  END IF;
  -- Only when the schedule moved, and the amount was not changed by hand in
  -- the same update.
  IF NEW.amount_minor IS DISTINCT FROM OLD.amount_minor THEN
    RETURN NEW;
  END IF;

  v_next := (COALESCE(NEW.step_up_from, NEW.start_date) + interval '1 year')::date;
  WHILE NEW.next_due_date >= v_next AND v_guard < 50 LOOP
    IF NEW.step_up_bps IS NOT NULL THEN
      NEW.amount_minor := NEW.amount_minor
        + (NEW.amount_minor * NEW.step_up_bps + 5000) / 10000;
    ELSE
      NEW.amount_minor := NEW.amount_minor + NEW.step_up_minor;
    END IF;
    NEW.step_up_from := v_next;
    v_next := (v_next + interval '1 year')::date;
    v_guard := v_guard + 1;
  END LOOP;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS recurring_step_up ON public.recurring_transactions;
CREATE TRIGGER recurring_step_up
  BEFORE UPDATE OF next_due_date ON public.recurring_transactions
  FOR EACH ROW EXECUTE FUNCTION private.apply_recurring_step_up();

ALTER TABLE public.goal_contributions
  ADD COLUMN IF NOT EXISTS account_id uuid
    REFERENCES public.accounts(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS method text,
  ADD COLUMN IF NOT EXISTS transaction_id uuid
    REFERENCES public.transactions(id) ON DELETE SET NULL;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                 WHERE conname = 'goal_contributions_method_check') THEN
    ALTER TABLE public.goal_contributions
      ADD CONSTRAINT goal_contributions_method_check CHECK (
        method IS NULL OR method IN ('set_aside', 'moved', 'invested')
      );
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS goal_contributions_account_idx
  ON public.goal_contributions (account_id) WHERE account_id IS NOT NULL;

ALTER TABLE public.savings_goals
  ADD COLUMN IF NOT EXISTS investment_account_id uuid
    REFERENCES public.accounts(id) ON DELETE SET NULL;

-- Contributions are written only through functions. This one records where
-- the money for a contribution the caller just added went: the account, how
-- (set_aside / moved / invested) and the transfer, if any. Only the person
-- who added the contribution, with write access, and only accounts they can
-- see in the same workspace: bank, cash or wallet to set aside in or move
-- to, an investment to invest in.
CREATE OR REPLACE FUNCTION public.link_goal_contribution(
  p_contribution_id uuid,
  p_account_id uuid,
  p_method text,
  p_transaction_id uuid DEFAULT NULL
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_row public.goal_contributions%rowtype;
  v_type text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING errcode = '42501';
  END IF;
  SELECT * INTO v_row FROM public.goal_contributions
  WHERE id = p_contribution_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Contribution not found';
  END IF;
  IF NOT private.can_write_household(v_row.household_id)
     OR v_row.created_by <> auth.uid() THEN
    RAISE EXCEPTION 'You cannot change this contribution' USING errcode = '42501';
  END IF;
  IF p_method NOT IN ('set_aside', 'moved', 'invested') THEN
    RAISE EXCEPTION 'Choose how the money is kept';
  END IF;
  SELECT account_type INTO v_type FROM public.accounts
  WHERE id = p_account_id AND household_id = v_row.household_id;
  IF v_type IS NULL
     OR NOT private.can_access_account(p_account_id, v_row.household_id) THEN
    RAISE EXCEPTION 'Account not found';
  END IF;
  IF (p_method = 'invested' AND v_type <> 'investment')
     OR (p_method <> 'invested' AND v_type NOT IN ('bank', 'cash', 'wallet')) THEN
    RAISE EXCEPTION 'Goal money is kept in a bank, cash or wallet account, or an investment';
  END IF;
  IF p_transaction_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.transactions
    WHERE id = p_transaction_id AND household_id = v_row.household_id
  ) THEN
    RAISE EXCEPTION 'Transfer not found';
  END IF;
  UPDATE public.goal_contributions
  SET account_id = p_account_id,
      method = p_method,
      transaction_id = p_transaction_id
  WHERE id = p_contribution_id;
END $$;

REVOKE ALL ON FUNCTION public.link_goal_contribution(uuid, uuid, text, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION public.link_goal_contribution(uuid, uuid, text, uuid)
  TO authenticated;

COMMIT;
