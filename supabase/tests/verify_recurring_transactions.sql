-- Verification for migration 20261210000100_recurring_transactions.sql
--
-- Run against a LOCAL / scratch database ONLY, never the hosted project (see
-- tools/verify_statements_local.sh, which applies every migration and runs this).
-- It creates its own users, workspaces and accounts inside one transaction and
-- ROLLS BACK at the end. Run as a superuser. A failed check aborts with FAIL: ...

BEGIN;

-- These checks use accounts that start with no money in them. The rule
-- that refuses spending beyond a balance is tested on its own in
-- verify_spend_within_balance.sql, so it is switched off here (inside
-- this transaction only; everything is rolled back at the end).
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'transactions_spend_within_balance') THEN
    ALTER TABLE public.transactions DISABLE TRIGGER transactions_spend_within_balance;
  END IF;
END $$;

CREATE SCHEMA ff_test;
GRANT USAGE ON SCHEMA ff_test TO PUBLIC;
CREATE TABLE ff_test.ids (k text PRIMARY KEY, v uuid NOT NULL);
CREATE TABLE ff_test.nums (k text PRIMARY KEY, n integer NOT NULL);
GRANT ALL ON ff_test.ids, ff_test.nums TO PUBLIC;

CREATE FUNCTION ff_test.id(p_k text) RETURNS uuid LANGUAGE sql STABLE AS
$$ SELECT v FROM ff_test.ids WHERE k = p_k $$;
GRANT EXECUTE ON FUNCTION ff_test.id(text) TO PUBLIC;
CREATE FUNCTION ff_test.num(p_k text) RETURNS integer LANGUAGE sql STABLE AS
$$ SELECT n FROM ff_test.nums WHERE k = p_k $$;
GRANT EXECUTE ON FUNCTION ff_test.num(text) TO PUBLIC;

CREATE FUNCTION ff_test.login(p_user uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE 'SET LOCAL ROLE authenticated';
  PERFORM set_config('request.jwt.claim.sub', p_user::text, true);
END $$;
GRANT EXECUTE ON FUNCTION ff_test.login(uuid) TO PUBLIC;

CREATE FUNCTION ff_test.check_(p_ok boolean, p_msg text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL: %', p_msg; END IF;
  RAISE NOTICE 'PASS: %', p_msg;
END $$;
GRANT EXECUTE ON FUNCTION ff_test.check_(boolean, text) TO PUBLIC;

CREATE FUNCTION ff_test.expect_error(p_sql text, p_needle text, p_msg text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    IF sqlerrm ILIKE '%' || p_needle || '%' THEN
      RAISE NOTICE 'PASS: % (%)', p_msg, sqlerrm;
      RETURN;
    END IF;
    RAISE EXCEPTION 'FAIL: % - wrong error: %', p_msg, sqlerrm;
  END;
  RAISE EXCEPTION 'FAIL: % - expected an error containing [%] but none was raised', p_msg, p_needle;
END $$;
GRANT EXECUTE ON FUNCTION ff_test.expect_error(text, text, text) TO PUBLIC;

-- ---------------------------------------------------------------------------
-- Setup: A = family owner, B = member, C = viewer, D = unrelated user.
-- ---------------------------------------------------------------------------
INSERT INTO ff_test.ids VALUES
  ('A', gen_random_uuid()), ('B', gen_random_uuid()),
  ('C', gen_random_uuid()), ('D', gen_random_uuid());
INSERT INTO auth.users (id, email)
SELECT v, lower(k) || '@example.test' FROM ff_test.ids;

DO $$
DECLARE
  v_fam uuid; v_pers_a uuid; v_bank uuid; v_cash uuid; v_pbank uuid;
BEGIN
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF Recurring Family', 'INR', ff_test.id('A')) RETURNING id INTO v_fam;
  INSERT INTO public.household_members (household_id, user_id, role) VALUES
    (v_fam, ff_test.id('A'), 'owner'),
    (v_fam, ff_test.id('B'), 'member'),
    (v_fam, ff_test.id('C'), 'viewer');
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Shared bank', 'bank', 'shared', 'INR') RETURNING id INTO v_bank;
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Shared cash', 'cash', 'shared', 'INR') RETURNING id INTO v_cash;
  SELECT id INTO v_pers_a FROM public.households
  WHERE workspace_type = 'personal' AND personal_owner_user_id = ff_test.id('A');
  INSERT INTO public.accounts (household_id, name, account_type, visibility, owner_user_id, currency_code)
  VALUES (v_pers_a, 'A personal bank', 'bank', 'personal', ff_test.id('A'), 'INR')
  RETURNING id INTO v_pbank;
  INSERT INTO ff_test.ids VALUES
    ('fam', v_fam), ('pers_a', v_pers_a), ('bank', v_bank),
    ('cash', v_cash), ('pbank', v_pbank);
END $$;

-- ---------------------------------------------------------------------------
-- 0. Date maths (superuser: the function is not callable by clients)
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  PERFORM ff_test.check_(
    private.recurring_next_date(DATE '2026-01-31', 'monthly', 1, 31) = DATE '2026-02-28',
    'monthly on the 31st clamps to the end of February');
  PERFORM ff_test.check_(
    private.recurring_next_date(DATE '2026-02-28', 'monthly', 1, 31) = DATE '2026-03-31',
    'monthly returns to the 31st after a short month');
  PERFORM ff_test.check_(
    private.recurring_next_date(DATE '2026-01-15', 'monthly', 2, 15) = DATE '2026-03-15',
    'every 2 months');
  PERFORM ff_test.check_(
    private.recurring_next_date(DATE '2026-03-02', 'weekly', 1, 2) = DATE '2026-03-09',
    'weekly adds 7 days');
  PERFORM ff_test.check_(
    private.recurring_next_date(DATE '2026-03-02', 'weekly', 2, 2) = DATE '2026-03-16',
    'every 2 weeks');
  PERFORM ff_test.check_(
    private.recurring_next_date(DATE '2028-02-29', 'yearly', 1, 29) = DATE '2029-02-28',
    'yearly on 29 Feb clamps in a non-leap year');
  PERFORM ff_test.check_(
    private.recurring_next_date(DATE '2028-12-31', 'monthly', 1, 31) = DATE '2029-01-31',
    'monthly rolls over the year end');
END $$;

-- Expected number of monthly occurrences between (today - 65) and today.
DO $$
DECLARE v_d date := current_date - 65; v_n integer := 0;
BEGIN
  WHILE v_d <= current_date LOOP
    v_n := v_n + 1;
    v_d := private.recurring_next_date(v_d, 'monthly', 1, extract(day FROM current_date - 65)::integer);
  END LOOP;
  INSERT INTO ff_test.nums VALUES ('E1', v_n);
END $$;

-- ---------------------------------------------------------------------------
-- 1. Who can create schedules
-- ---------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('B'));
DO $$
DECLARE v_id uuid; r record;
BEGIN
  INSERT INTO public.recurring_transactions (
    household_id, transaction_type, account_id, amount_minor, currency_code,
    category_name, description, frequency, start_date, created_by)
  VALUES (ff_test.id('fam'), 'expense', ff_test.id('bank'), 1200000, 'INR',
    'Rent', 'REC-R1', 'monthly', current_date - 65, ff_test.id('B'))
  RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('R1', v_id);
  SELECT * INTO r FROM public.recurring_transactions WHERE id = v_id;
  PERFORM ff_test.check_(r.next_due_date = current_date - 65, 'next due date starts at the start date');
  PERFORM ff_test.check_(r.anchor_day = extract(day FROM current_date - 65)::int, 'anchor day comes from the start date');
  PERFORM ff_test.check_(r.is_active AND r.auto_post, 'new schedules are active and automatic');

  -- Manual-confirmation bill (weekly, due 3 days ago).
  INSERT INTO public.recurring_transactions (
    household_id, transaction_type, account_id, amount_minor, currency_code,
    category_name, description, frequency, start_date, auto_post, created_by)
  VALUES (ff_test.id('fam'), 'expense', ff_test.id('bank'), 50000, 'INR',
    'Electricity', 'REC-R2', 'weekly', current_date - 3, false, ff_test.id('B'))
  RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('R2', v_id);

  -- Ends 6 days ago: occurrences at -20, -13, -6.
  INSERT INTO public.recurring_transactions (
    household_id, transaction_type, account_id, amount_minor, currency_code,
    category_name, description, frequency, start_date, end_date, created_by)
  VALUES (ff_test.id('fam'), 'expense', ff_test.id('bank'), 700, 'INR',
    'Subscription', 'REC-R3', 'weekly', current_date - 20, current_date - 6, ff_test.id('B'))
  RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('R3', v_id);

  -- Two years of weekly occurrences: exercises the 60-per-call cap.
  INSERT INTO public.recurring_transactions (
    household_id, transaction_type, account_id, amount_minor, currency_code,
    category_name, description, frequency, start_date, created_by)
  VALUES (ff_test.id('fam'), 'expense', ff_test.id('cash'), 100, 'INR',
    'Tea', 'REC-R4', 'weekly', current_date - 730, ff_test.id('B'))
  RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('R4', v_id);

  -- Recurring transfer bank -> cash.
  INSERT INTO public.recurring_transactions (
    household_id, transaction_type, account_id, transfer_account_id, amount_minor,
    currency_code, category_name, description, frequency, start_date, created_by)
  VALUES (ff_test.id('fam'), 'transfer', ff_test.id('bank'), ff_test.id('cash'), 100000,
    'INR', 'Transfer', 'REC-R5', 'monthly', current_date - 10, ff_test.id('B'))
  RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('R5', v_id);
END $$;

DO $$
BEGIN
  PERFORM ff_test.expect_error(
    format($q$INSERT INTO public.recurring_transactions (household_id, transaction_type,
      account_id, amount_minor, currency_code, category_name, frequency, start_date,
      next_due_date, created_by) VALUES (%L,'expense',%L,100,'INR','X','monthly',
      current_date, current_date - 100, %L)$q$,
      ff_test.id('fam'), ff_test.id('bank'), ff_test.id('B')),
    'permission denied', 'clients cannot set the next due date directly');
  PERFORM ff_test.expect_error(
    format($q$INSERT INTO public.recurring_transactions (household_id, transaction_type,
      account_id, amount_minor, currency_code, category_name, frequency, start_date, created_by)
      VALUES (%L,'expense',%L,100,'INR','X','monthly',current_date,%L)$q$,
      ff_test.id('pers_a'), ff_test.id('pbank'), ff_test.id('B')),
    'row-level security', 'a member cannot schedule on someone else''s personal workspace');
  PERFORM ff_test.expect_error(
    format($q$INSERT INTO public.recurring_transactions (household_id, transaction_type,
      account_id, amount_minor, currency_code, category_name, frequency, start_date, created_by)
      VALUES (%L,'expense',%L,100,'USD','X','monthly',current_date,%L)$q$,
      ff_test.id('fam'), ff_test.id('bank'), ff_test.id('B')),
    'currency must match', 'currency must match the account');
  PERFORM ff_test.expect_error(
    format($q$INSERT INTO public.recurring_transactions (household_id, transaction_type,
      account_id, transfer_account_id, amount_minor, currency_code, category_name,
      frequency, start_date, created_by)
      VALUES (%L,'transfer',%L,%L,100,'INR','T','monthly',current_date,%L)$q$,
      ff_test.id('fam'), ff_test.id('bank'), ff_test.id('pbank'), ff_test.id('B')),
    'Transfers must', 'transfers cannot cross shared and personal accounts');
  PERFORM ff_test.expect_error(
    format($q$INSERT INTO public.recurring_transactions (household_id, transaction_type,
      account_id, amount_minor, currency_code, category_name, frequency, start_date, created_by)
      VALUES (%L,'expense',%L,0,'INR','X','monthly',current_date,%L)$q$,
      ff_test.id('fam'), ff_test.id('bank'), ff_test.id('B')),
    'amount_minor', 'amount must be positive');
END $$;

SELECT ff_test.login(ff_test.id('C'));
DO $$
BEGIN
  PERFORM ff_test.expect_error(
    format($q$INSERT INTO public.recurring_transactions (household_id, transaction_type,
      account_id, amount_minor, currency_code, category_name, frequency, start_date, created_by)
      VALUES (%L,'expense',%L,100,'INR','X','monthly',current_date,%L)$q$,
      ff_test.id('fam'), ff_test.id('bank'), ff_test.id('C')),
    'row-level security', 'a viewer cannot create schedules');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.recurring_transactions) = 5,
    'a viewer can see the shared schedules');
  PERFORM ff_test.check_(public.post_due_recurring_transactions(ff_test.id('fam')) = 0,
    'a viewer posting due items posts nothing');
  PERFORM ff_test.expect_error(
    format('SELECT public.confirm_recurring_occurrence(%L)', ff_test.id('R2')),
    'permission', 'a viewer cannot confirm an occurrence');
  PERFORM ff_test.expect_error(
    format('SELECT public.skip_recurring_occurrence(%L)', ff_test.id('R2')),
    'permission', 'a viewer cannot skip an occurrence');
END $$;

SELECT ff_test.login(ff_test.id('D'));
DO $$
BEGIN
  PERFORM ff_test.check_((SELECT count(*) FROM public.recurring_transactions) = 0,
    'an unrelated user sees no schedules');
  PERFORM ff_test.check_(public.post_due_recurring_transactions(ff_test.id('fam')) = 0,
    'an unrelated user posting for the workspace posts nothing');
  PERFORM ff_test.expect_error(
    format('SELECT public.confirm_recurring_occurrence(%L)', ff_test.id('R1')),
    'permission', 'an unrelated user cannot confirm');
END $$;

-- A's personal schedule is private to A.
SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE v_id uuid;
BEGIN
  INSERT INTO public.recurring_transactions (
    household_id, transaction_type, account_id, amount_minor, currency_code,
    category_name, description, frequency, start_date, created_by)
  VALUES (ff_test.id('pers_a'), 'expense', ff_test.id('pbank'), 25000, 'INR',
    'Gym', 'REC-R6', 'monthly', current_date, ff_test.id('A'))
  RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('R6', v_id);
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.recurring_transactions) = 6,
    'the owner sees family and personal schedules');
END $$;
SELECT ff_test.login(ff_test.id('B'));
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.recurring_transactions WHERE id = ff_test.id('R6')) = 0,
    'a personal schedule is hidden from family members');
END $$;

-- ---------------------------------------------------------------------------
-- 2. Posting due items
-- ---------------------------------------------------------------------------
DO $$
DECLARE v_n integer; r record;
BEGIN
  v_n := public.post_due_recurring_transactions(ff_test.id('fam'));
  PERFORM ff_test.check_(v_n = ff_test.num('E1') + 3 + 60 + 1,
    format('first run posts due items (got %s, expected %s)', v_n, ff_test.num('E1') + 64));

  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.transactions WHERE description = 'REC-R1') = ff_test.num('E1'),
    'rent was posted once per due month');
  PERFORM ff_test.check_(
    (SELECT min(transaction_date) FROM public.transactions WHERE description = 'REC-R1') = current_date - 65,
    'the first occurrence is dated on its due date');
  PERFORM ff_test.check_(
    (SELECT bool_and(created_by = ff_test.id('B') AND amount_minor = 1200000
                     AND category_name = 'Rent' AND transaction_type = 'expense')
     FROM public.transactions WHERE description = 'REC-R1'),
    'posted transactions carry the schedule fields and the caller as creator');

  SELECT * INTO r FROM public.recurring_transactions WHERE id = ff_test.id('R1');
  PERFORM ff_test.check_(r.next_due_date > current_date AND r.is_active,
    'after posting, the next due date is in the future');

  SELECT * INTO r FROM public.recurring_transactions WHERE id = ff_test.id('R3');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.transactions WHERE description = 'REC-R3') = 3,
    'a schedule with an end date posts only up to that date');
  PERFORM ff_test.check_(NOT r.is_active, 'a finished schedule switches itself off');

  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.recurring_transaction_runs WHERE recurring_id = ff_test.id('R4')) = 60,
    'a long catch-up is capped at 60 per run');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.transactions WHERE description = 'REC-R2') = 0,
    'manual-confirmation items are not auto-posted');

  PERFORM ff_test.check_(
    (SELECT transaction_type = 'transfer' AND transfer_account_id = ff_test.id('cash')
            AND account_id = ff_test.id('bank')
     FROM public.transactions WHERE description = 'REC-R5'),
    'a recurring transfer posts as a transfer between the two accounts');

  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.transactions t WHERE t.description LIKE 'REC-R%'
       AND NOT EXISTS (SELECT 1 FROM public.recurring_transaction_runs u WHERE u.transaction_id = t.id)) = 0,
    'every posted transaction is linked to a run record');

  -- Second and third runs.
  PERFORM ff_test.check_(public.post_due_recurring_transactions(ff_test.id('fam')) = 45,
    'the second run posts the remaining 45 catch-up occurrences');
  PERFORM ff_test.check_(public.post_due_recurring_transactions(ff_test.id('fam')) = 0,
    'running again posts nothing (idempotent)');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.recurring_transaction_runs WHERE recurring_id = ff_test.id('R4')) = 105,
    'two years of weekly items total 105 occurrences');
END $$;

-- The owner's personal schedule is posted only by the owner.
DO $$
BEGIN
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.transactions WHERE description = 'REC-R6') = 0,
    'a family member posting does not touch the personal schedule');
END $$;
SELECT ff_test.login(ff_test.id('A'));
DO $$
BEGIN
  PERFORM ff_test.check_(public.post_due_recurring_transactions(ff_test.id('pers_a')) = 1,
    'the owner posts the personal schedule (due today)');
  PERFORM ff_test.check_(
    (SELECT household_id = ff_test.id('pers_a') FROM public.transactions WHERE description = 'REC-R6'),
    'the personal transaction lands in the personal workspace');
END $$;

-- ---------------------------------------------------------------------------
-- 3. Confirm and skip
-- ---------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('B'));
DO $$
DECLARE v_tx uuid; r record;
BEGIN
  v_tx := public.confirm_recurring_occurrence(ff_test.id('R2'), 75000);
  SELECT * INTO r FROM public.transactions WHERE id = v_tx;
  PERFORM ff_test.check_(r.amount_minor = 75000 AND r.transaction_date = current_date - 3,
    'confirming posts the given amount on the due date');
  PERFORM ff_test.check_(
    (SELECT next_due_date FROM public.recurring_transactions WHERE id = ff_test.id('R2')) = current_date + 4,
    'confirming moves to the next occurrence');

  v_tx := public.confirm_recurring_occurrence(ff_test.id('R2'));
  SELECT * INTO r FROM public.transactions WHERE id = v_tx;
  PERFORM ff_test.check_(r.amount_minor = 50000 AND r.transaction_date = current_date,
    'confirming early without an amount uses the schedule amount, dated today');

  PERFORM ff_test.check_(
    public.skip_recurring_occurrence(ff_test.id('R2')) = current_date + 18,
    'skipping moves to the occurrence after the next');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.transactions WHERE description = 'REC-R2') = 2,
    'skipping posts no transaction');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.recurring_transaction_runs
     WHERE recurring_id = ff_test.id('R2') AND status = 'skipped') = 1,
    'the skip is recorded');
  PERFORM ff_test.expect_error(
    format('SELECT public.confirm_recurring_occurrence(%L, -5)', ff_test.id('R2')),
    'greater than zero', 'a confirm amount must be positive');
  PERFORM ff_test.expect_error(
    format('SELECT public.confirm_recurring_occurrence(%L)', ff_test.id('R3')),
    'stopped', 'a finished schedule cannot be confirmed');
END $$;

-- ---------------------------------------------------------------------------
-- 4. Editing, stopping, resuming, deleting
-- ---------------------------------------------------------------------------
DO $$
DECLARE v_id uuid; r record;
BEGIN
  UPDATE public.recurring_transactions SET amount_minor = 1250000, frequency = 'monthly'
  WHERE id = ff_test.id('R1');
  PERFORM ff_test.check_(
    (SELECT amount_minor FROM public.recurring_transactions WHERE id = ff_test.id('R1')) = 1250000,
    'the amount can be edited');

  PERFORM ff_test.expect_error(
    format('UPDATE public.recurring_transactions SET account_id = %L WHERE id = %L',
           ff_test.id('cash'), ff_test.id('R1')),
    'permission denied', 'the account cannot be changed');
  PERFORM ff_test.expect_error(
    format('UPDATE public.recurring_transactions SET next_due_date = current_date WHERE id = %L',
           ff_test.id('R1')),
    'permission denied', 'the next due date cannot be edited directly');
  PERFORM ff_test.expect_error(
    format('UPDATE public.recurring_transactions SET start_date = current_date WHERE id = %L',
           ff_test.id('R1')),
    'permission denied', 'the start date cannot be changed');
  PERFORM ff_test.expect_error(
    format('INSERT INTO public.recurring_transaction_runs (recurring_id, household_id, occurrence_date, status)
            VALUES (%L, %L, current_date, %L)', ff_test.id('R1'), ff_test.id('fam'), 'skipped'),
    'permission denied', 'clients cannot write run records');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.recurring_transaction_runs) > 0,
    'clients can read run records');

  -- Stop a schedule with a long backlog before anything is posted, then resume.
  INSERT INTO public.recurring_transactions (
    household_id, transaction_type, account_id, amount_minor, currency_code,
    category_name, description, frequency, start_date, created_by)
  VALUES (ff_test.id('fam'), 'expense', ff_test.id('cash'), 300, 'INR',
    'Paper', 'REC-R7', 'weekly', current_date - 400, ff_test.id('B'))
  RETURNING id INTO v_id;
  UPDATE public.recurring_transactions SET is_active = false WHERE id = v_id;
  PERFORM ff_test.check_(public.post_due_recurring_transactions(ff_test.id('fam')) = 0,
    'a stopped schedule is not posted');
  UPDATE public.recurring_transactions SET is_active = true WHERE id = v_id;
  SELECT * INTO r FROM public.recurring_transactions WHERE id = v_id;
  PERFORM ff_test.check_(r.is_active AND r.next_due_date >= current_date
                         AND r.next_due_date < current_date + 7,
    'resuming jumps to the next upcoming date');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.recurring_transaction_runs WHERE recurring_id = v_id) = 0,
    'resuming does not back-post the stopped period');

  -- Delete: allowed with no history, refused once something was posted.
  INSERT INTO public.recurring_transactions (
    household_id, transaction_type, account_id, amount_minor, currency_code,
    category_name, frequency, start_date, created_by)
  VALUES (ff_test.id('fam'), 'expense', ff_test.id('cash'), 10, 'INR', 'Temp', 'monthly',
          current_date + 30, ff_test.id('B'))
  RETURNING id INTO v_id;
  DELETE FROM public.recurring_transactions WHERE id = v_id;
  PERFORM ff_test.check_(
    NOT EXISTS (SELECT 1 FROM public.recurring_transactions WHERE id = v_id),
    'a schedule with no history can be deleted');
  PERFORM ff_test.expect_error(
    format('DELETE FROM public.recurring_transactions WHERE id = %L', ff_test.id('R1')),
    'foreign key', 'a schedule with posted history cannot be deleted');
END $$;

-- A posted transaction can be reversed like any other.
DO $$
DECLARE v_tx uuid;
BEGIN
  SELECT id INTO v_tx FROM public.transactions WHERE description = 'REC-R1' LIMIT 1;
  PERFORM ff_test.check_(public.reverse_transaction(v_tx, 'testing reversal') IS NOT NULL,
    'a posted recurring transaction can be reversed');
  PERFORM ff_test.check_(public.post_due_recurring_transactions(ff_test.id('fam')) = 0,
    'reversing does not make the occurrence post again');
END $$;

-- ---------------------------------------------------------------------------
-- 5. Audit
-- ---------------------------------------------------------------------------
RESET ROLE;
DO $$
BEGIN
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.audit_events
            WHERE entity_table = 'recurring_transactions' AND entity_id = ff_test.id('R1')
              AND action = 'INSERT' AND entity_scope = 'family'),
    'creating a family schedule is audited as family');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.audit_events
            WHERE entity_table = 'recurring_transactions' AND entity_id = ff_test.id('R1')
              AND action = 'UPDATE' AND actor_user_id = ff_test.id('B')),
    'editing a schedule is audited with the actor');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.audit_events
            WHERE entity_table = 'recurring_transactions' AND entity_id = ff_test.id('R6')
              AND entity_scope = 'personal' AND entity_owner_user_id = ff_test.id('A')),
    'a personal schedule is audited as personal for its owner');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.audit_events
            WHERE entity_table = 'transactions' AND entity_scope = 'family'
              AND entity_id = (SELECT id FROM public.transactions
                               WHERE description = 'REC-R1' LIMIT 1)),
    'posted transactions are audited as usual');
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL RECURRING TRANSACTION CHECKS PASSED'; END $$;

ROLLBACK;
