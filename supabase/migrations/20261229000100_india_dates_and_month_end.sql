-- Dates in India time, and monthly schedules that keep the 29th, 30th or 31st.
-- Review this migration before applying it to Supabase, and back up first.
-- Run it BEFORE installing the app version that goes with it. The older app
-- keeps working on the updated database. No row is changed or deleted.
--
-- India time: the database runs on UTC, so from midnight to 5:30 am in India
-- its "today" was still yesterday. Due items did not post, reversals got
-- yesterday's date and a card bill turned overdue late. Only the functions
-- that use today's date are changed; the database's own setting is not.
--
-- NOTE: a later CREATE OR REPLACE of any function below must repeat
-- SET timezone = 'Asia/Kolkata', or it goes back to UTC.
-- verify_india_dates.sql fails if one is missed.

BEGIN;

-- 1. Schedules keep their day ------------------------------------------------------
-- Same body as 20261210000100 except for how anchor_day is set.
CREATE OR REPLACE FUNCTION private.validate_recurring_transaction()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
SET timezone = 'Asia/Kolkata'
AS $$
DECLARE
  v_source public.accounts%ROWTYPE;
  v_target public.accounts%ROWTYPE;
  v_guard integer := 0;
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.next_due_date := NEW.start_date;
    -- A later day is kept only when the start had to be shortened to fit its
    -- month: due on the 31st, starting on 28 February.
    IF NEW.anchor_day IS NULL
       OR NEW.frequency = 'weekly'
       OR NEW.anchor_day <= extract(day FROM NEW.start_date)
       OR extract(month FROM NEW.start_date + 1)
          = extract(month FROM NEW.start_date) THEN
      NEW.anchor_day := extract(day FROM NEW.start_date)::smallint;
    END IF;
    NEW.is_active := true;
  ELSE
    -- Fields that define what the schedule is can never change after creation.
    IF NEW.household_id IS DISTINCT FROM OLD.household_id
       OR NEW.account_id IS DISTINCT FROM OLD.account_id
       OR NEW.transfer_account_id IS DISTINCT FROM OLD.transfer_account_id
       OR NEW.transaction_type IS DISTINCT FROM OLD.transaction_type
       OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
       OR NEW.start_date IS DISTINCT FROM OLD.start_date
       OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
      RAISE EXCEPTION 'The accounts, type, currency and start date of a recurring transaction cannot be changed';
    END IF;
    NEW.updated_at := now();

    -- Switching a stopped schedule back on resumes from the next upcoming
    -- date; it never back-posts the time it was stopped.
    IF NOT OLD.is_active AND NEW.is_active THEN
      WHILE NEW.next_due_date < current_date AND v_guard < 2000 LOOP
        NEW.next_due_date := private.recurring_next_date(
          NEW.next_due_date, NEW.frequency, NEW.interval_count, NEW.anchor_day);
        v_guard := v_guard + 1;
      END LOOP;
    END IF;
  END IF;

  SELECT * INTO v_source FROM public.accounts WHERE id = NEW.account_id;
  IF NOT FOUND
     OR v_source.household_id <> NEW.household_id
     OR v_source.currency_code <> NEW.currency_code THEN
    RAISE EXCEPTION 'Source account, household and currency must match the recurring transaction';
  END IF;

  IF NEW.transaction_type = 'transfer' THEN
    SELECT * INTO v_target FROM public.accounts WHERE id = NEW.transfer_account_id;
    IF NOT FOUND
       OR v_target.household_id <> NEW.household_id
       OR v_target.currency_code <> NEW.currency_code THEN
      RAISE EXCEPTION 'Transfers must use accounts in the same household and currency';
    END IF;
    IF v_source.visibility <> v_target.visibility
       OR (v_source.visibility = 'personal'
           AND v_source.owner_user_id <> v_target.owner_user_id) THEN
      RAISE EXCEPTION 'Transfers must stay within shared accounts or the same person''s personal accounts';
    END IF;
  END IF;

  IF NEW.end_date IS NOT NULL AND NEW.next_due_date > NEW.end_date THEN
    NEW.is_active := false;
  END IF;

  RETURN NEW;
END;
$$;

GRANT INSERT (anchor_day) ON public.recurring_transactions TO authenticated;

-- 2. "Today" is today in India --------------------------------------------------------
ALTER FUNCTION public.reverse_transaction(uuid, text)
  SET timezone = 'Asia/Kolkata';
ALTER FUNCTION public.post_due_recurring_transactions(uuid)
  SET timezone = 'Asia/Kolkata';
ALTER FUNCTION public.confirm_recurring_occurrence(uuid, bigint, date)
  SET timezone = 'Asia/Kolkata';
ALTER FUNCTION private.post_recurring_occurrence(public.recurring_transactions, bigint)
  SET timezone = 'Asia/Kolkata';
ALTER FUNCTION public.add_goal_contribution(uuid, bigint, date, text)
  SET timezone = 'Asia/Kolkata';
ALTER FUNCTION public.record_goal_contribution(uuid, bigint, date, text, text, uuid, uuid)
  SET timezone = 'Asia/Kolkata';
ALTER FUNCTION private.validate_investment_row()
  SET timezone = 'Asia/Kolkata';
ALTER FUNCTION public.create_investment(uuid, text, text, text, bigint, date, text, text, bigint, date)
  SET timezone = 'Asia/Kolkata';

ALTER TABLE public.transactions
  ALTER COLUMN transaction_date SET DEFAULT ((now() AT TIME ZONE 'Asia/Kolkata')::date);

-- Same view as 20261209000100, with overdue judged by India's date.
CREATE OR REPLACE VIEW public.credit_card_statement_summary
WITH (security_invoker = true)
AS
SELECT
  s.id,
  s.account_id,
  s.household_id,
  s.statement_period_start,
  s.statement_period_end,
  s.statement_date,
  s.payment_due_date,
  s.total_amount_minor,
  s.minimum_due_minor,
  s.currency_code,
  s.notes,
  s.created_at,
  s.updated_at,
  COALESCE(pay.paid_minor, 0)::bigint AS paid_minor,
  GREATEST(s.total_amount_minor - COALESCE(pay.paid_minor, 0), 0)::bigint
    AS remaining_minor,
  (COALESCE(pay.paid_minor, 0) >= s.minimum_due_minor) AS minimum_paid,
  pay.last_payment_date,
  CASE
    WHEN s.total_amount_minor - COALESCE(pay.paid_minor, 0) <= 0 THEN 'paid'
    WHEN s.payment_due_date < (now() AT TIME ZONE 'Asia/Kolkata')::date THEN 'overdue'
    WHEN COALESCE(pay.paid_minor, 0) > 0 THEN 'partially_paid'
    ELSE 'unpaid'
  END AS status
FROM public.credit_card_statements AS s
LEFT JOIN LATERAL (
  SELECT
    SUM(p.allocated_amount_minor) AS paid_minor,
    MAX(t.transaction_date) AS last_payment_date
  FROM public.credit_card_statement_payments AS p
  JOIN public.transactions AS t ON t.id = p.transaction_id
  WHERE p.statement_id = s.id
    AND NOT EXISTS (
      SELECT 1 FROM public.transactions AS r WHERE r.reversal_of_id = p.transaction_id
    )
) AS pay ON true;

COMMIT;
