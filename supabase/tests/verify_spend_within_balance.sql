-- Verification for migration 20261223000100_spend_within_balance.sql
--
-- Run against a LOCAL / scratch database ONLY, never the hosted project (see
-- tools/verify_statements_local.sh, which applies every migration and runs this).
-- It creates its own users, workspace and accounts inside one transaction and
-- ROLLS BACK at the end. Run as a superuser. A failed check aborts with FAIL: ...

BEGIN;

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
-- Setup: A = owner. Bank ₹500, wallet ₹50, card with a ₹1,000 limit, card
-- with no limit set, a home loan and an investment.
-- ---------------------------------------------------------------------------
INSERT INTO ff_test.ids VALUES ('A', gen_random_uuid());
INSERT INTO auth.users (id, email) VALUES (ff_test.id('A'), 'a@example.test');

DO $$
DECLARE v_fam uuid; v_id uuid;
BEGIN
  INSERT INTO public.households (name, base_currency, created_by)
  VALUES ('FF Balance Family', 'INR', ff_test.id('A')) RETURNING id INTO v_fam;
  INSERT INTO public.household_members (household_id, user_id, role)
  VALUES (v_fam, ff_test.id('A'), 'owner');
  INSERT INTO ff_test.ids VALUES ('fam', v_fam);

  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code, opening_balance_minor)
  VALUES (v_fam, 'Savings', 'bank', 'shared', 'INR', 50000) RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('bank', v_id);
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code, opening_balance_minor)
  VALUES (v_fam, 'Paytm', 'wallet', 'shared', 'INR', 5000) RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('wallet', v_id);
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code, opening_balance_minor)
  VALUES (v_fam, 'Spare cash', 'cash', 'shared', 'INR', 0) RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('cash', v_id);
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Card', 'credit_card', 'shared', 'INR') RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('card', v_id);
  INSERT INTO public.credit_card_details (account_id, household_id, credit_limit_minor,
    statement_closing_day, payment_due_day, entity_scope, entity_owner_user_id)
  VALUES (v_id, v_fam, 100000, 10, 25, 'family', NULL);
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Card without limit', 'credit_card', 'shared', 'INR') RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('card_nolimit', v_id);
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Home loan', 'loan', 'shared', 'INR') RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('loan', v_id);
  INSERT INTO public.accounts (household_id, name, account_type, visibility, currency_code)
  VALUES (v_fam, 'Mutual fund', 'investment', 'shared', 'INR') RETURNING id INTO v_id;
  INSERT INTO ff_test.ids VALUES ('fund', v_id);
END $$;

CREATE FUNCTION ff_test.add(p_type text, p_from text, p_amount bigint,
  p_to text DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v_id uuid;
BEGIN
  INSERT INTO public.transactions (household_id, transaction_type, account_id,
    transfer_account_id, amount_minor, currency_code, category_name, created_by)
  VALUES (ff_test.id('fam'), p_type, ff_test.id(p_from),
    CASE WHEN p_to IS NULL THEN NULL ELSE ff_test.id(p_to) END,
    p_amount, 'INR', CASE WHEN p_type = 'transfer' THEN 'Transfer' ELSE 'Test' END,
    ff_test.id('A'))
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;
GRANT EXECUTE ON FUNCTION ff_test.add(text, text, bigint, text) TO PUBLIC;

CREATE FUNCTION ff_test.balance(p_k text) RETURNS bigint LANGUAGE sql STABLE AS
$$ SELECT current_balance_minor FROM public.account_balances WHERE id = ff_test.id(p_k) $$;
GRANT EXECUTE ON FUNCTION ff_test.balance(text) TO PUBLIC;

-- Everything below runs as the signed-in owner, through row security.
SELECT ff_test.login(ff_test.id('A'));

-- 1. Bank: ₹500 can be spent, not a paisa more ----------------------------------
SELECT ff_test.expect_error($q$ SELECT ff_test.add('expense', 'bank', 50001) $q$,
  'Only INR 500.00 is available in Savings', 'bank: ₹500.01 from ₹500 is refused');
SELECT ff_test.add('expense', 'bank', 50000);
SELECT ff_test.check_(ff_test.balance('bank') = 0, 'bank: exactly ₹500 can be spent');
SELECT ff_test.expect_error($q$ SELECT ff_test.add('expense', 'bank', 1) $q$,
  'Not enough money', 'bank at ₹0: even ₹0.01 is refused');

-- 2. Money coming in is never refused, and can then be spent -------------------
SELECT ff_test.add('income', 'bank', 200000);
SELECT ff_test.check_(ff_test.balance('bank') = 200000, 'income into the bank is accepted');
SELECT ff_test.expect_error($q$ SELECT ff_test.add('transfer', 'bank', 200001, 'wallet') $q$,
  'Not enough money', 'transfer out beyond the balance is refused');
SELECT ff_test.add('transfer', 'bank', 20000, 'wallet');
SELECT ff_test.check_(ff_test.balance('wallet') = 25000,
  'transfer within the balance is accepted, and arrives');

-- 3. A save of several rows is judged by where it ends up -----------------------
SELECT ff_test.expect_error($q$
  INSERT INTO public.transactions (household_id, transaction_type, account_id,
    amount_minor, currency_code, category_name, created_by)
  VALUES (ff_test.id('fam'), 'expense', ff_test.id('wallet'), 15000, 'INR', 'Milk', ff_test.id('A')),
         (ff_test.id('fam'), 'expense', ff_test.id('wallet'), 15000, 'INR', 'Rice', ff_test.id('A'))
$q$, 'Paytm', 'two lines that together pass the balance are refused together');
SELECT ff_test.check_(ff_test.balance('wallet') = 25000, 'and neither line was saved');
INSERT INTO public.transactions (household_id, transaction_type, account_id,
  amount_minor, currency_code, category_name, created_by)
VALUES (ff_test.id('fam'), 'income', ff_test.id('cash'), 10000, 'INR', 'Refund', ff_test.id('A')),
       (ff_test.id('fam'), 'expense', ff_test.id('cash'), 8000, 'INR', 'Snacks', ff_test.id('A'));
SELECT ff_test.check_(ff_test.balance('cash') = 2000,
  'an import with money in and out that ends above zero is accepted');

-- 4. Credit card: up to the limit less what is outstanding ----------------------
SELECT ff_test.add('expense', 'card', 90000);
SELECT ff_test.expect_error($q$ SELECT ff_test.add('expense', 'card', 10001) $q$,
  'Only INR 100.00 is left to spend on Card', 'card: past the limit is refused');
SELECT ff_test.add('expense', 'card', 10000);
SELECT ff_test.check_(ff_test.balance('card') = -100000, 'card: spending up to the limit is accepted');
SELECT ff_test.add('transfer', 'bank', 50000, 'card');
SELECT ff_test.add('expense', 'card', 50000);
SELECT ff_test.check_(ff_test.balance('card') = -100000,
  'card: a payment frees the limit up again');
SELECT ff_test.add('expense', 'card_nolimit', 99999999);
SELECT ff_test.check_(ff_test.balance('card_nolimit') = -99999999,
  'card without a limit set: not checked');

-- 5. Loans and investments are not checked --------------------------------------
SELECT ff_test.add('transfer', 'loan', 5000000, 'bank');
SELECT ff_test.check_(ff_test.balance('loan') = -5000000,
  'loan disbursal from the loan account is accepted');
SELECT ff_test.add('transfer', 'fund', 100, 'bank');
SELECT ff_test.check_(ff_test.balance('fund') = -100, 'selling from an investment is not checked');

-- 6. A reversal is always allowed, even when it takes the balance below zero ---
DO $$
DECLARE v_in uuid;
BEGIN
  v_in := ff_test.add('income', 'cash', 30000);
  PERFORM ff_test.add('expense', 'cash', 32000);
  PERFORM ff_test.check_(ff_test.balance('cash') = 0, 'cash spent down to zero');
  PERFORM public.reverse_transaction(v_in, 'Entered by mistake');
  PERFORM ff_test.check_(ff_test.balance('cash') = -30000,
    'reversing income is allowed even though it leaves cash below zero');
END $$;
SELECT ff_test.expect_error($q$ SELECT ff_test.add('expense', 'cash', 1) $q$,
  'Only INR 0.00 is available in Spare cash', 'and nothing more can be spent from it');

RESET ROLE;

-- 7. Recurring items: the one that can't be afforded waits; the rest post -------
INSERT INTO public.recurring_transactions (household_id, transaction_type, account_id,
  amount_minor, currency_code, category_name, description, frequency, start_date, created_by)
VALUES (ff_test.id('fam'), 'expense', ff_test.id('wallet'), 99900000, 'INR', 'Rent',
        'REC-BIG', 'monthly', current_date, ff_test.id('A')),
       (ff_test.id('fam'), 'expense', ff_test.id('wallet'), 1000, 'INR', 'Newspaper',
        'REC-SMALL', 'monthly', current_date, ff_test.id('A'));

SELECT ff_test.login(ff_test.id('A'));
DO $$
DECLARE v_posted integer;
BEGIN
  v_posted := public.post_due_recurring_transactions(ff_test.id('fam'));
  PERFORM ff_test.check_(v_posted = 1, 'auto-post: one of two posted (' || v_posted || ')');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.transactions WHERE description = 'REC-SMALL') = 1,
    'the affordable item posted');
  PERFORM ff_test.check_(
    (SELECT count(*) FROM public.transactions WHERE description = 'REC-BIG') = 0,
    'the unaffordable item did not post');
  PERFORM ff_test.check_(
    (SELECT next_due_date FROM public.recurring_transactions WHERE description = 'REC-BIG') = current_date,
    'and it is still due');
END $$;
SELECT ff_test.expect_error($q$
  SELECT public.confirm_recurring_occurrence(
    (SELECT id FROM public.recurring_transactions WHERE description = 'REC-BIG'))
$q$, 'Not enough money', 'confirming it by hand says why');
RESET ROLE;

DO $$ BEGIN RAISE NOTICE 'ALL SPEND WITHIN BALANCE CHECKS PASSED'; END $$;

ROLLBACK;
