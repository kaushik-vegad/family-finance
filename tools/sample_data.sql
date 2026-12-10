-- ---------------------------------------------------------------------------
-- Family Finance · sample data for testing the charts
--
-- Adds income and expenses across many categories for the last three months,
-- into ONE account of your personal workspace. Nothing else is touched.
--
-- Every row is marked "[sample]" in its description, so you can remove them
-- all again with the DELETE at the bottom of this file.
--
-- How to run: Supabase dashboard -> SQL Editor -> paste -> Run.
-- ---------------------------------------------------------------------------

do $$
declare
  -- 1. Change this to the email you sign in with.
  v_email        text := 'kaushikvegad1@gmail.com';

  v_user         uuid;
  v_household    uuid;
  v_account      uuid;
  v_currency     text;
  v_month_start  date := date_trunc('month', current_date)::date;
  v_day          date;
  v_rows         int  := 0;
begin
  select id into v_user from auth.users where lower(email) = lower(v_email);
  if v_user is null then
    raise exception 'No user with email %. Edit v_email at the top.', v_email;
  end if;

  -- The personal workspace you own.
  select h.id into v_household
  from public.households h
  where h.created_by = v_user
    and h.workspace_type = 'personal'
  order by h.created_at
  limit 1;

  if v_household is null then
    raise exception 'No personal workspace found for %.', v_email;
  end if;

  -- A bank account in that workspace, else any account.
  select a.id, a.currency_code into v_account, v_currency
  from public.accounts a
  where a.household_id = v_household
  order by (a.account_type = 'bank') desc, a.created_at
  limit 1;

  if v_account is null then
    raise exception 'No account in that workspace. Add one in the app first.';
  end if;

  -- ---------------------------------------------------------------------
  -- Three months of data: this month and the two before it.
  -- ---------------------------------------------------------------------
  for i in 0..2 loop
    v_day := (v_month_start - (i || ' months')::interval)::date;

    -- Income
    insert into public.transactions
      (household_id, transaction_type, account_id, amount_minor,
       currency_code, category_name, description, transaction_date, created_by)
    values
      (v_household, 'income', v_account, 9000000 + i * 250000, v_currency,
       'Salary', '[sample] Monthly salary', v_day + 1, v_user),
      (v_household, 'income', v_account, 1850000, v_currency,
       'Freelancing', '[sample] Side project', v_day + 12, v_user),
      (v_household, 'income', v_account, 420000, v_currency,
       'Rental Income', '[sample] Flat rent received', v_day + 5, v_user),
      (v_household, 'income', v_account, 65000, v_currency,
       'Interest Income', '[sample] Savings interest', v_day + 27, v_user);
    v_rows := v_rows + 4;

    -- Expenses, spread through the month
    insert into public.transactions
      (household_id, transaction_type, account_id, amount_minor,
       currency_code, category_name, description, transaction_date, created_by)
    values
      (v_household, 'expense', v_account, 2500000, v_currency,
       'Rent', '[sample] House rent', v_day + 2, v_user),
      (v_household, 'expense', v_account, 1240000, v_currency,
       'Groceries', '[sample] Big monthly shop', v_day + 3, v_user),
      (v_household, 'expense', v_account, 386000, v_currency,
       'Groceries', '[sample] Vegetables and milk', v_day + 14, v_user),
      (v_household, 'expense', v_account, 254000, v_currency,
       'Groceries', '[sample] Weekend shop', v_day + 22, v_user),
      (v_household, 'expense', v_account, 712000, v_currency,
       'Food & Dining', '[sample] Dinner out', v_day + 8, v_user),
      (v_household, 'expense', v_account, 348000, v_currency,
       'Food & Dining', '[sample] Coffee and snacks', v_day + 17, v_user),
      (v_household, 'expense', v_account, 560000, v_currency,
       'Transport', '[sample] Fuel', v_day + 6, v_user),
      (v_household, 'expense', v_account, 180000, v_currency,
       'Transport', '[sample] Cab rides', v_day + 19, v_user),
      (v_household, 'expense', v_account, 430000, v_currency,
       'Utilities', '[sample] Electricity bill', v_day + 9, v_user),
      (v_household, 'expense', v_account, 99900, v_currency,
       'Utilities', '[sample] Broadband', v_day + 10, v_user),
      (v_household, 'expense', v_account, 890000, v_currency,
       'Shopping', '[sample] Clothes', v_day + 15, v_user),
      (v_household, 'expense', v_account, 275000, v_currency,
       'Health', '[sample] Pharmacy', v_day + 20, v_user),
      (v_household, 'expense', v_account, 150000, v_currency,
       'Entertainment', '[sample] Streaming and movies', v_day + 24, v_user),
      (v_household, 'expense', v_account, 300000, v_currency,
       'Education', '[sample] Online course', v_day + 11, v_user),
      (v_household, 'expense', v_account, 200000, v_currency,
       'Cash Withdrawal', '[sample] ATM', v_day + 16, v_user),
      (v_household, 'expense', v_account, 120000, v_currency,
       'Insurance', '[sample] Term plan premium', v_day + 26, v_user);
    v_rows := v_rows + 15;
  end loop;

  raise notice 'Added % sample transactions to account % (%).',
    v_rows, v_account, v_currency;
end $$;

-- ---------------------------------------------------------------------------
-- Remove the sample data again (run this on its own when you are done):
--
-- delete from public.transactions where description like '[sample]%';
-- ---------------------------------------------------------------------------
