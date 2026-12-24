-- Verification for migrations 20261209000100_credit_card_statements.sql and
-- 20261209000200_auto_link_card_payments.sql
--
-- Run against a LOCAL / scratch database ONLY, never the hosted project:
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/verify_credit_card_statements.sql
-- or:
--   npx supabase db query --file supabase/tests/verify_credit_card_statements.sql
--
-- It creates its own users, workspaces, accounts and transactions inside one
-- transaction and ROLLS BACK at the end, so nothing is left behind. It must be
-- run as a superuser (it inserts into auth.users and switches to the
-- `authenticated` role to exercise RLS). Any failed check aborts with FAIL: ...
-- and every passed check prints a NOTICE starting with PASS.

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
GRANT ALL ON ff_test.ids TO PUBLIC;

CREATE FUNCTION ff_test.id(p_k text) RETURNS uuid LANGUAGE sql STABLE AS
$$ SELECT v FROM ff_test.ids WHERE k = p_k $$;
GRANT EXECUTE ON FUNCTION ff_test.id(text) TO PUBLIC;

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

-- Runs p_sql and requires it to fail with a message containing p_needle.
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
-- Setup (as superuser): users, a family workspace, accounts, transfers.
-- A = family owner, B = member, C = viewer, D = unrelated user.
-- Each new auth user automatically receives a personal workspace.
-- ---------------------------------------------------------------------------
INSERT INTO ff_test.ids VALUES
  ('A', gen_random_uuid()), ('B', gen_random_uuid()),
  ('C', gen_random_uuid()), ('D', gen_random_uuid());

INSERT INTO auth.users (id, email)
SELECT v, lower(k) || '@example.test' FROM ff_test.ids;

DO $$
DECLARE
  v_fam uuid; v_pers_a uuid;
  v_bank uuid; v_card uuid; v_card2 uuid; v_card3 uuid; v_cash uuid;
  v_pbank uuid; v_pcard uuid;
  v_t uuid;
BEGIN
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF Test Family', 'INR', ff_test.id('A')) RETURNING id INTO v_fam;
  INSERT INTO public.household_members (household_id, user_id, role) VALUES
    (v_fam, ff_test.id('A'), 'owner'),
    (v_fam, ff_test.id('B'), 'member'),
    (v_fam, ff_test.id('C'), 'viewer');

  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Shared bank', 'bank', 'shared', 'INR') RETURNING id INTO v_bank;
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Shared card', 'credit_card', 'shared', 'INR') RETURNING id INTO v_card;
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Shared card 2', 'credit_card', 'shared', 'INR') RETURNING id INTO v_card2;
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Shared card 3', 'credit_card', 'shared', 'INR') RETURNING id INTO v_card3;
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Shared cash', 'cash', 'shared', 'INR') RETURNING id INTO v_cash;

  SELECT id INTO v_pers_a FROM public.households
  WHERE workspace_type = 'personal' AND personal_owner_user_id = ff_test.id('A');
  INSERT INTO public.accounts (household_id, name, account_type, visibility, owner_user_id, currency_code)
  VALUES (v_pers_a, 'A personal bank', 'bank', 'personal', ff_test.id('A'), 'INR') RETURNING id INTO v_pbank;
  INSERT INTO public.accounts (household_id, name, account_type, visibility, owner_user_id, currency_code)
  VALUES (v_pers_a, 'A personal card', 'credit_card', 'personal', ff_test.id('A'), 'INR') RETURNING id INTO v_pcard;

  INSERT INTO ff_test.ids VALUES
    ('fam', v_fam), ('pers_a', v_pers_a), ('bank', v_bank), ('card', v_card),
    ('card2', v_card2), ('card3', v_card3), ('cash', v_cash), ('pbank', v_pbank), ('pcard', v_pcard);

  -- Setup transfers are dated 60 days ago so they pre-date every statement and are
  -- NOT auto-linked; the manual-linking tests below stay deterministic.
  -- Transfers into the card: T1 30000, T2 70000, T3 80000 (bank), T4 5000 (cash),
  -- T5 9000 into the OTHER card.
  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, transaction_date, created_by)
  VALUES (v_fam,'transfer',v_bank,v_card,30000,'INR','Card payment',current_date-60,ff_test.id('A'))
  RETURNING id INTO v_t; INSERT INTO ff_test.ids VALUES ('T1', v_t);
  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, transaction_date, created_by)
  VALUES (v_fam,'transfer',v_bank,v_card,70000,'INR','Card payment',current_date-60,ff_test.id('A'))
  RETURNING id INTO v_t; INSERT INTO ff_test.ids VALUES ('T2', v_t);
  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, transaction_date, created_by)
  VALUES (v_fam,'transfer',v_bank,v_card,80000,'INR','Card payment',current_date-60,ff_test.id('A'))
  RETURNING id INTO v_t; INSERT INTO ff_test.ids VALUES ('T3', v_t);
  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, transaction_date, created_by)
  VALUES (v_fam,'transfer',v_cash,v_card,5000,'INR','Card payment',current_date-60,ff_test.id('A'))
  RETURNING id INTO v_t; INSERT INTO ff_test.ids VALUES ('T4', v_t);
  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, transaction_date, created_by)
  VALUES (v_fam,'transfer',v_bank,v_card2,9000,'INR','Card payment',current_date-60,ff_test.id('A'))
  RETURNING id INTO v_t; INSERT INTO ff_test.ids VALUES ('T5', v_t);
END $$;

-- ---------------------------------------------------------------------------
-- 1. Who can create statements
-- ---------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE v_id uuid; r record;
BEGIN
  INSERT INTO public.credit_card_statements (
    account_id, household_id, statement_period_start, statement_period_end,
    statement_date, payment_due_date, total_amount_minor, minimum_due_minor)
  VALUES (ff_test.id('card'), ff_test.id('fam'), current_date - 40, current_date - 10,
          current_date - 10, current_date + 10, 100000, 5000)
  RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('S1', v_id);

  SELECT currency_code INTO r
  FROM public.credit_card_statements WHERE id = v_id;
  PERFORM ff_test.check_(r.currency_code = 'INR', 'statement currency is copied from the card');
END $$;

SELECT ff_test.login(ff_test.id('B'));
SELECT ff_test.expect_error(
  format($q$INSERT INTO public.credit_card_statements (account_id, household_id,
    statement_period_start, statement_period_end, statement_date, payment_due_date,
    total_amount_minor, minimum_due_minor)
    VALUES (%L, %L, current_date-40, current_date-10, current_date-10, current_date+10, 1000, 100)$q$,
    ff_test.id('card'), ff_test.id('fam')),
  'row-level security', 'family member cannot create a statement');

SELECT ff_test.login(ff_test.id('C'));
SELECT ff_test.expect_error(
  format($q$INSERT INTO public.credit_card_statements (account_id, household_id,
    statement_period_start, statement_period_end, statement_date, payment_due_date,
    total_amount_minor, minimum_due_minor)
    VALUES (%L, %L, current_date-40, current_date-10, current_date-10, current_date+10, 1000, 100)$q$,
    ff_test.id('card'), ff_test.id('fam')),
  'row-level security', 'viewer cannot create a statement');
DO $$ BEGIN
  PERFORM ff_test.check_((SELECT count(*) FROM public.credit_card_statements) = 1,
    'viewer can read the shared statement');
END $$;

SELECT ff_test.login(ff_test.id('D'));
DO $$ BEGIN
  PERFORM ff_test.check_((SELECT count(*) FROM public.credit_card_statements) = 0
    AND (SELECT count(*) FROM public.credit_card_statement_summary) = 0,
    'unrelated user sees no statements');
END $$;
SELECT ff_test.expect_error(
  format($q$INSERT INTO public.credit_card_statements (account_id, household_id,
    statement_period_start, statement_period_end, statement_date, payment_due_date,
    total_amount_minor, minimum_due_minor)
    VALUES (%L, %L, current_date-40, current_date-10, current_date-10, current_date+10, 1000, 100)$q$,
    ff_test.id('card'), ff_test.id('fam')),
  'row-level security', 'unrelated user cannot create a statement on someone elses card');

-- ---------------------------------------------------------------------------
-- 2. Statement constraints (as owner)
-- ---------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
SELECT ff_test.expect_error(
  format($q$INSERT INTO public.credit_card_statements (account_id, household_id,
    statement_period_start, statement_period_end, statement_date, payment_due_date,
    total_amount_minor, minimum_due_minor)
    VALUES (%L, %L, current_date-40, current_date-10, current_date-10, current_date+10, 100, 50)$q$,
    ff_test.id('card'), ff_test.id('fam')),
  'credit_card_statements_unique_per_card', 'duplicate statement date for a card is rejected');
SELECT ff_test.expect_error(
  format($q$INSERT INTO public.credit_card_statements (account_id, household_id,
    statement_period_start, statement_period_end, statement_date, payment_due_date,
    total_amount_minor, minimum_due_minor)
    VALUES (%L, %L, current_date-70, current_date-40, current_date-40, current_date-20, 100, 500)$q$,
    ff_test.id('card'), ff_test.id('fam')),
  'credit_card_statements_minimum_check', 'minimum due cannot exceed total');
SELECT ff_test.expect_error(
  format($q$INSERT INTO public.credit_card_statements (account_id, household_id,
    statement_period_start, statement_period_end, statement_date, payment_due_date,
    total_amount_minor, minimum_due_minor)
    VALUES (%L, %L, current_date-70, current_date-40, current_date-40, current_date-45, 100, 50)$q$,
    ff_test.id('card'), ff_test.id('fam')),
  'credit_card_statements_due_check', 'due date cannot precede the statement date');
SELECT ff_test.expect_error(
  format($q$INSERT INTO public.credit_card_statements (account_id, household_id,
    statement_period_start, statement_period_end, statement_date, payment_due_date,
    total_amount_minor, minimum_due_minor)
    VALUES (%L, %L, current_date-70, current_date-40, current_date-40, current_date-20, 100, 50)$q$,
    ff_test.id('bank'), ff_test.id('fam')),
  'not a valid credit-card account', 'a statement cannot be attached to a non-card account');

-- ---------------------------------------------------------------------------
-- 3. Allocation rules and status calculation
-- ---------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('B'));  -- member may allocate
DO $$
DECLARE r record;
BEGIN
  PERFORM public.allocate_statement_payment(ff_test.id('S1'), ff_test.id('T1'), 30000);
  INSERT INTO ff_test.ids
    SELECT 'P1', id FROM public.credit_card_statement_payments WHERE transaction_id = ff_test.id('T1');
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = ff_test.id('S1');
  PERFORM ff_test.check_(r.paid_minor = 30000 AND r.remaining_minor = 70000
    AND r.status = 'partially_paid' AND r.minimum_paid,
    'partial payment: paid 30000, remaining 70000, partially_paid, minimum paid');
END $$;

SELECT ff_test.login(ff_test.id('C'));
SELECT ff_test.expect_error(
  format('SELECT public.allocate_statement_payment(%L, %L, 1000)', ff_test.id('S1'), ff_test.id('T2')),
  'permission', 'viewer cannot allocate a payment');
SELECT ff_test.expect_error(
  format('SELECT public.remove_statement_payment(%L)', ff_test.id('P1')),
  'permission', 'viewer cannot remove an allocation');
SELECT ff_test.expect_error(
  format($q$INSERT INTO public.credit_card_statement_payments (statement_id, transaction_id,
    account_id, household_id, allocated_amount_minor, created_by)
    VALUES (%L, %L, %L, %L, 1, %L)$q$,
    ff_test.id('S1'), ff_test.id('T2'), ff_test.id('card'), ff_test.id('fam'), ff_test.id('C')),
  'permission denied', 'clients cannot insert allocations directly');

SELECT ff_test.login(ff_test.id('D'));
SELECT ff_test.expect_error(
  format('SELECT public.allocate_statement_payment(%L, %L, 1000)', ff_test.id('S1'), ff_test.id('T2')),
  'permission', 'unrelated user cannot allocate to another workspace statement');

SELECT ff_test.login(ff_test.id('B'));
SELECT ff_test.expect_error(
  format('SELECT public.allocate_statement_payment(%L, %L, 1)', ff_test.id('S1'), ff_test.id('T1')),
  'unallocated part', 'a payment cannot be allocated beyond its own amount');
SELECT ff_test.expect_error(
  format('SELECT public.allocate_statement_payment(%L, %L, 80000)', ff_test.id('S1'), ff_test.id('T3')),
  'remaining balance', 'allocation cannot exceed the statement remaining balance');
SELECT ff_test.expect_error(
  format('SELECT public.allocate_statement_payment(%L, %L, 1000)', ff_test.id('S1'), ff_test.id('T5')),
  'into this credit card', 'a transfer into a different card cannot be allocated');
SELECT ff_test.expect_error(
  format('SELECT public.allocate_statement_payment(%L, %L, 0)', ff_test.id('S1'), ff_test.id('T3')),
  'greater than zero', 'zero allocation is rejected');

-- Second payment from a different (cash) source: any non-card account is allowed.
DO $$
DECLARE r record;
BEGIN
  PERFORM public.allocate_statement_payment(ff_test.id('S1'), ff_test.id('T4'), 5000);
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = ff_test.id('S1');
  PERFORM ff_test.check_(r.paid_minor = 35000 AND r.status = 'partially_paid',
    'cash-sourced payment can be allocated; multiple payments accumulate');
  -- Pay the rest with T2 (70000) minus 5000 already paid by cash = 65000.
  PERFORM public.allocate_statement_payment(ff_test.id('S1'), ff_test.id('T2'), 65000);
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = ff_test.id('S1');
  PERFORM ff_test.check_(r.paid_minor = 100000 AND r.remaining_minor = 0 AND r.status = 'paid',
    'statement becomes paid when allocations reach the total');
END $$;

-- ---------------------------------------------------------------------------
-- 4. Reversal handling
-- ---------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE r record; v_rev uuid;
BEGIN
  v_rev := public.reverse_transaction(ff_test.id('T2'), 'Verification reversal');
  INSERT INTO ff_test.ids VALUES ('REV_T2', v_rev);
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = ff_test.id('S1');
  PERFORM ff_test.check_(r.paid_minor = 35000 AND r.remaining_minor = 65000
    AND r.status = 'partially_paid',
    'reversed transfer stops counting: statement reverts to partially_paid');
END $$;

SELECT ff_test.expect_error(
  format('SELECT public.allocate_statement_payment(%L, %L, 100)', ff_test.id('S1'), ff_test.id('T2')),
  'reversed', 'a reversed payment cannot be allocated again');
SELECT ff_test.expect_error(
  format('SELECT public.allocate_statement_payment(%L, %L, 100)', ff_test.id('S1'), ff_test.id('REV_T2')),
  'into this credit card', 'the reversal row itself cannot be allocated');

-- ---------------------------------------------------------------------------
-- 5. Editing and deleting statements
-- ---------------------------------------------------------------------------
SELECT ff_test.expect_error(
  format('UPDATE public.credit_card_statements SET total_amount_minor = 30000 WHERE id = %L', ff_test.id('S1')),
  'cannot be less than the payments', 'total cannot drop below valid allocated payments');
SELECT ff_test.expect_error(
  format('DELETE FROM public.credit_card_statements WHERE id = %L', ff_test.id('S1')),
  'violates foreign key', 'a statement with allocations cannot be deleted');
SELECT ff_test.expect_error(
  format('UPDATE public.credit_card_statements SET account_id = %L WHERE id = %L',
         ff_test.id('card2'), ff_test.id('S1')),
  'permission denied', 'statement cannot be moved to another card');
DO $$
DECLARE r record;
BEGIN
  UPDATE public.credit_card_statements
  SET total_amount_minor = 120000, minimum_due_minor = 6000 WHERE id = ff_test.id('S1');
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = ff_test.id('S1');
  PERFORM ff_test.check_(r.total_amount_minor = 120000 AND r.remaining_minor = 85000,
    'owner can correct the statement total above what is paid');
END $$;

-- ---------------------------------------------------------------------------
-- 6. Overdue vs minimum payment, unallocated list, unlink
-- ---------------------------------------------------------------------------
DO $$
DECLARE r record; v_id uuid;
BEGIN
  INSERT INTO public.credit_card_statements (
    account_id, household_id, statement_period_start, statement_period_end,
    statement_date, payment_due_date, total_amount_minor, minimum_due_minor)
  VALUES (ff_test.id('card'), ff_test.id('fam'), current_date - 70, current_date - 40,
          current_date - 40, current_date - 5, 50000, 10000)
  RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('S2', v_id);
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = v_id;
  PERFORM ff_test.check_(r.status = 'overdue' AND NOT r.minimum_paid,
    'past-due statement with no payment is overdue and minimum is unpaid');

  PERFORM public.allocate_statement_payment(v_id, ff_test.id('T3'), 10000);
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = v_id;
  PERFORM ff_test.check_(r.status = 'overdue' AND r.minimum_paid AND r.remaining_minor = 40000,
    'minimum paid does not make a past-due statement paid (still overdue)');
END $$;

DO $$
DECLARE r record;
BEGIN
  SELECT * INTO r FROM public.credit_card_unallocated_payments WHERE transaction_id = ff_test.id('T3');
  PERFORM ff_test.check_(r.unallocated_minor = 70000, 'unallocated view shows the 70000 left on T3');
  PERFORM ff_test.check_(
    NOT EXISTS (SELECT 1 FROM public.credit_card_unallocated_payments
                WHERE transaction_id IN (ff_test.id('T1'), ff_test.id('T2'), ff_test.id('T4'), ff_test.id('REV_T2'))),
    'fully allocated, reversed and reversal transfers are not listed as unallocated');
END $$;

SELECT ff_test.login(ff_test.id('B'));
DO $$
DECLARE r record;
BEGIN
  PERFORM public.remove_statement_payment(ff_test.id('P1'));
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = ff_test.id('S1');
  PERFORM ff_test.check_(r.paid_minor = 5000, 'member can unlink an allocation; totals update');
  PERFORM ff_test.check_(
    (SELECT unallocated_minor FROM public.credit_card_unallocated_payments
     WHERE transaction_id = ff_test.id('T1')) = 30000,
    'unlinked payment reappears as unallocated');
END $$;

-- ---------------------------------------------------------------------------
-- 7. Personal workspace isolation and audit scope
-- ---------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE v_id uuid;
BEGIN
  INSERT INTO public.credit_card_statements (
    account_id, household_id, statement_period_start, statement_period_end,
    statement_date, payment_due_date, total_amount_minor, minimum_due_minor)
  VALUES (ff_test.id('pcard'), ff_test.id('pers_a'), current_date - 40, current_date - 10,
          current_date - 10, current_date + 10, 20000, 1000)
  RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('PS1', v_id);
  PERFORM ff_test.check_(v_id IS NOT NULL, 'owner can create a statement on a personal-workspace card');
END $$;

SELECT ff_test.login(ff_test.id('B'));
DO $$ BEGIN
  PERFORM ff_test.check_((SELECT count(*) FROM public.credit_card_statements
                          WHERE id = ff_test.id('PS1')) = 0,
    'another user cannot see a personal-workspace statement');
END $$;
SELECT ff_test.expect_error(
  format('SELECT public.allocate_statement_payment(%L, %L, 1)', ff_test.id('PS1'), ff_test.id('T3')),
  'permission', 'another user cannot allocate to a personal-workspace statement');


-- ---------------------------------------------------------------------------
-- 8. Automatic linking of payments (migration 20261209000200)
-- ---------------------------------------------------------------------------
SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE sa uuid; sb uuid; sc uuid; sd uuid; x1 uuid; x3 uuid; r record; n_before bigint;
BEGIN
  -- FIFO: two open statements on card3, then ONE payment that covers both.
  INSERT INTO public.credit_card_statements (account_id, household_id, statement_period_start,
    statement_period_end, statement_date, payment_due_date, total_amount_minor, minimum_due_minor)
  VALUES (ff_test.id('card3'), ff_test.id('fam'), current_date-50, current_date-20,
          current_date-20, current_date+10, 50000, 2500) RETURNING id INTO sa;
  INSERT INTO public.credit_card_statements (account_id, household_id, statement_period_start,
    statement_period_end, statement_date, payment_due_date, total_amount_minor, minimum_due_minor)
  VALUES (ff_test.id('card3'), ff_test.id('fam'), current_date-19, current_date-10,
          current_date-10, current_date+15, 30000, 1000) RETURNING id INTO sb;

  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, transaction_date, created_by)
  VALUES (ff_test.id('fam'), 'transfer', ff_test.id('bank'), ff_test.id('card3'),
          60000, 'INR', 'Card payment', current_date, ff_test.id('A'));

  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = sa;
  PERFORM ff_test.check_(r.paid_minor = 50000 AND r.status = 'paid',
    'auto-link: a new transfer fills the OLDEST statement first');
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = sb;
  PERFORM ff_test.check_(r.paid_minor = 10000 AND r.status = 'partially_paid',
    'auto-link: the rest of the transfer goes to the next statement');

  -- A payment dated BEFORE the statement date is not applied.
  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, transaction_date, created_by)
  VALUES (ff_test.id('fam'), 'transfer', ff_test.id('bank'), ff_test.id('card3'),
          5000, 'INR', 'Card payment', current_date-30, ff_test.id('A'));
  PERFORM ff_test.check_(
    (SELECT unallocated_minor FROM public.credit_card_unallocated_payments
     WHERE card_account_id = ff_test.id('card3') AND transaction_date = current_date-30) = 5000,
    'auto-link: a payment dated before the statement date stays unlinked');

  -- Leftover payments, then pick-up by a statement added later (card2).
  INSERT INTO public.credit_card_statements (account_id, household_id, statement_period_start,
    statement_period_end, statement_date, payment_due_date, total_amount_minor, minimum_due_minor)
  VALUES (ff_test.id('card2'), ff_test.id('fam'), current_date-35, current_date-5,
          current_date-5, current_date+10, 100000, 5000) RETURNING id INTO sc;
  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, transaction_date, created_by)
  VALUES (ff_test.id('fam'), 'transfer', ff_test.id('bank'), ff_test.id('card2'),
          30000, 'INR', 'Card payment', current_date, ff_test.id('A')) RETURNING id INTO x1;
  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, transaction_date, created_by)
  VALUES (ff_test.id('fam'), 'transfer', ff_test.id('cash'), ff_test.id('card2'),
          60000, 'INR', 'Card payment', current_date, ff_test.id('A'));
  INSERT INTO public.transactions (household_id, transaction_type, account_id, transfer_account_id,
    amount_minor, currency_code, category_name, transaction_date, created_by)
  VALUES (ff_test.id('fam'), 'transfer', ff_test.id('bank'), ff_test.id('card2'),
          50000, 'INR', 'Card payment', current_date, ff_test.id('A')) RETURNING id INTO x3;

  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = sc;
  PERFORM ff_test.check_(r.paid_minor = 100000 AND r.status = 'paid',
    'auto-link: several transfers (bank and cash) fill one statement exactly');
  PERFORM ff_test.check_(
    (SELECT unallocated_minor FROM public.credit_card_unallocated_payments
     WHERE transaction_id = x3) = 40000,
    'auto-link: the part of a payment that exceeds the statement stays unlinked');

  INSERT INTO public.credit_card_statements (account_id, household_id, statement_period_start,
    statement_period_end, statement_date, payment_due_date, total_amount_minor, minimum_due_minor)
  VALUES (ff_test.id('card2'), ff_test.id('fam'), current_date-4, current_date-2,
          current_date-2, current_date+20, 20000, 1000) RETURNING id INTO sd;
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = sd;
  PERFORM ff_test.check_(r.paid_minor = 20000 AND r.status = 'paid',
    'auto-link: a newly added statement picks up existing unlinked payments');
  PERFORM ff_test.check_(
    (SELECT unallocated_minor FROM public.credit_card_unallocated_payments
     WHERE transaction_id = x3) = 20000,
    'auto-link: leftover amount is reduced correctly');

  -- Reversal: the payment stops counting and nothing new is linked.
  SELECT count(*) INTO n_before FROM public.credit_card_statement_payments;
  PERFORM public.reverse_transaction(x1, 'Verification reversal of a linked payment');
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = sc;
  PERFORM ff_test.check_(r.paid_minor = 70000 AND r.status = 'partially_paid',
    'auto-link: reversing a linked payment reopens the statement');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.credit_card_statement_payments) = n_before,
    'auto-link: a reversal row is never linked as a payment');

  -- Manual unlink still works and is not undone by the automatic linking.
  PERFORM public.remove_statement_payment(
    (SELECT id FROM public.credit_card_statement_payments
     WHERE statement_id = sd LIMIT 1));
  SELECT * INTO r FROM public.credit_card_statement_summary WHERE id = sd;
  PERFORM ff_test.check_(r.paid_minor = 0 AND r.status <> 'paid',
    'manual unlink still works after automatic linking');
END $$;

RESET ROLE;
DO $$
BEGIN
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.audit_events
            WHERE entity_table = 'credit_card_statements' AND entity_id = ff_test.id('S1')
              AND entity_scope = 'family' AND action = 'INSERT'),
    'family statement insert is audited with family scope');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.audit_events
            WHERE entity_table = 'credit_card_statements' AND entity_id = ff_test.id('PS1')
              AND entity_scope = 'personal' AND entity_owner_user_id = ff_test.id('A')),
    'personal statement insert is audited with personal scope and owner');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.audit_events
            WHERE entity_table = 'credit_card_statement_payments' AND entity_id = ff_test.id('P1')
              AND action = 'DELETE' AND entity_scope = 'family'),
    'unlinking a payment is audited');
  PERFORM ff_test.check_(
    EXISTS (SELECT 1 FROM public.audit_events
            WHERE entity_table = 'transactions' AND entity_id = ff_test.id('T1')
              AND entity_scope = 'family'),
    'regression: audit function still classifies transactions');
END $$;

DO $$ BEGIN RAISE NOTICE 'ALL CREDIT CARD STATEMENT CHECKS PASSED'; END $$;

ROLLBACK;
