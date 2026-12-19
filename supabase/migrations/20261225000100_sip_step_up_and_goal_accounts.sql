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

COMMIT;
