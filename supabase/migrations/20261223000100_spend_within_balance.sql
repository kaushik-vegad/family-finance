-- ---------------------------------------------------------------------------
-- No spending beyond what an account holds.
--
-- A bank account, cash or wallet cannot spend more than its balance, and a
-- credit card cannot spend past its limit (limit less what is outstanding).
-- "Spending" is an expense from the account, or money sent from it by a
-- transfer. The app checks this before saving; this rule makes the database
-- refuse it too, so older app versions and every other way of saving
-- (bills, loan payments, investments, statement imports, recurring items)
-- follow the same rule.
--
-- What is checked: once each save finishes, the balance of every account
-- money left. A save of several rows at once (a bill split into lines, a
-- statement import) is judged by where it ends up, not line by line.
--
-- What is never checked:
--   * reversals, so a mistake can always be undone;
--   * money coming in (income, or a transfer into the account);
--   * loans, investments, money lent and other accounts;
--   * credit cards whose limit has not been set.
--
-- Additive: one new function and one new trigger. The recurring auto-post
-- function is replaced with one that skips an item it cannot afford (leaving
-- it due) instead of failing all the others. No table or row is changed.
-- ---------------------------------------------------------------------------

begin;

create or replace function private.check_spending_within_balance()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
begin
  for r in
    with spent as (
      select n.account_id, sum(n.amount_minor)::bigint as spent_minor
      from new_rows n
      where n.reversal_of_id is null
        and n.transaction_type in ('expense', 'transfer')
      group by n.account_id
    )
    select
      a.id,
      a.name,
      a.account_type,
      a.currency_code,
      s.spent_minor,
      cc.credit_limit_minor,
      a.opening_balance_minor
        + coalesce((
            select sum(case when t.transaction_type = 'income'
                            then t.amount_minor else -t.amount_minor end)
            from public.transactions t
            where t.account_id = a.id
          ), 0)
        + coalesce((
            select sum(t.amount_minor)
            from public.transactions t
            where t.transaction_type = 'transfer'
              and t.transfer_account_id = a.id
          ), 0) as balance_minor
    from spent s
    join public.accounts a on a.id = s.account_id
    left join public.credit_card_details cc on cc.account_id = a.id
    where a.account_type in ('bank', 'cash', 'wallet', 'credit_card')
  loop
    if r.account_type = 'credit_card' then
      if r.credit_limit_minor is not null
         and -r.balance_minor > r.credit_limit_minor then
        raise exception
          'This is over the credit limit. Only % % is left to spend on %.',
          r.currency_code,
          to_char(greatest(r.credit_limit_minor + r.balance_minor
                           + r.spent_minor, 0) / 100.0, 'FM999999999990.00'),
          r.name
          using errcode = '23514';
      end if;
    elsif r.balance_minor < 0 then
      raise exception
        'Not enough money. Only % % is available in %.',
        r.currency_code,
        to_char(greatest(r.balance_minor + r.spent_minor, 0) / 100.0,
                'FM999999999990.00'),
        r.name
        using errcode = '23514';
    end if;
  end loop;
  return null;
end;
$$;

revoke all on function private.check_spending_within_balance() from public;

drop trigger if exists transactions_spend_within_balance on public.transactions;
create trigger transactions_spend_within_balance
after insert on public.transactions
referencing new table as new_rows
for each statement
execute function private.check_spending_within_balance();

-- Recurring items: one that cannot be afforded stays due (it is tried again
-- next time, or can be confirmed by hand once there is money), and the rest
-- still post. Otherwise unchanged from 20261210000100.
create or replace function public.post_due_recurring_transactions(
  p_household_id uuid
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rec public.recurring_transactions%rowtype;
  v_id uuid;
  v_posted integer := 0;
  v_count integer;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if not private.can_write_household(p_household_id) then
    return 0;
  end if;

  for v_id in
    select id from public.recurring_transactions
    where household_id = p_household_id
      and is_active and auto_post
      and next_due_date <= current_date
    order by next_due_date, created_at
  loop
    select * into v_rec from public.recurring_transactions
    where id = v_id for update skip locked;
    continue when not found;
    continue when not private.can_use_recurring(v_rec);

    v_count := 0;
    while v_rec.is_active
          and v_rec.next_due_date <= current_date
          and v_count < 60 loop
      begin
        perform private.post_recurring_occurrence(v_rec);
        perform private.advance_recurring(v_rec.id);
      exception when check_violation then
        -- Not enough money (or another rule refused it): leave it due.
        exit;
      end;
      v_posted := v_posted + 1;
      v_count := v_count + 1;
      select * into v_rec from public.recurring_transactions where id = v_id;
    end loop;
  end loop;

  return v_posted;
end;
$$;

commit;
