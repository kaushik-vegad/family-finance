-- ---------------------------------------------------------------------------
-- Where a shop's total comes from, in one table.
--
-- Read-only. One statement, so the SQL Editor shows all of it at once.
-- Change 'dmart' below to look at another shop.
-- ---------------------------------------------------------------------------

with entries as (
  select
    t.id,
    t.transaction_date,
    t.transaction_type,
    t.amount_minor,
    t.category_name,
    t.description,
    t.reversal_of_id is not null as is_a_reversal,
    exists (select 1 from public.transactions r where r.reversal_of_id = t.id)
      as was_reversed
  from public.transactions t
  where t.description ilike '%dmart%'
)
select '1. every DMart entry' as section,
       to_char(transaction_date, 'DD Mon') as detail,
       coalesce(category_name, '—') as category,
       amount_minor / 100.0 as amount,
       case
         when is_a_reversal then 'is a reversal'
         when was_reversed then 'reversed, not counted'
         else 'counted'
       end as note,
       description
from entries

union all

select '2. what DMart adds up to',
       count(*)::text || ' entries counted',
       '',
       coalesce(sum(amount_minor), 0) / 100.0,
       'reversed entries and reversals left out',
       ''
from entries
where not is_a_reversal and not was_reversed

union all

select '3. this month by category',
       coalesce(nullif(trim(t.category_name), ''), 'Uncategorised'),
       '',
       sum(t.amount_minor) / 100.0,
       count(*)::text || ' entries',
       ''
from public.transactions t
where t.transaction_type = 'expense'
  and t.transaction_date >= date_trunc('month', current_date)
  and t.reversal_of_id is null
  and not exists (
    select 1 from public.transactions r where r.reversal_of_id = t.id
  )
group by 2

order by section, amount desc;
