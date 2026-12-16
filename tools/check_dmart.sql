-- ---------------------------------------------------------------------------
-- What is actually recorded for a shop, and how a month's spending adds up.
--
-- Read-only. Change the shop name below if you want to look at another one.
-- Run the whole file and paste all three result tables.
-- ---------------------------------------------------------------------------

-- 1. Every entry that mentions the shop, newest first, with whether it has
--    been reversed and whether it is itself a reversal.
select
  t.transaction_date,
  t.transaction_type,
  t.amount_minor / 100.0 as amount,
  t.category_name,
  t.description,
  t.reversal_of_id is not null as is_a_reversal,
  exists (
    select 1 from public.transactions r where r.reversal_of_id = t.id
  ) as was_reversed,
  t.id
from public.transactions t
where t.description ilike '%dmart%'
   or t.category_name ilike '%dmart%'
order by t.transaction_date desc, t.created_at desc;

-- 2. This month by category, counting each entry once and leaving out
--    anything reversed and the reversals themselves. This is what the app
--    adds up.
select
  coalesce(nullif(trim(t.category_name), ''), 'Uncategorised') as category,
  count(*) as entries,
  sum(t.amount_minor) / 100.0 as total
from public.transactions t
where t.transaction_type = 'expense'
  and t.transaction_date >= date_trunc('month', current_date)
  and t.reversal_of_id is null
  and not exists (
    select 1 from public.transactions r where r.reversal_of_id = t.id
  )
group by 1
order by total desc;

-- 3. The bills kept against those entries, and what their lines say.
--    Lines are detail only: they are not added into any total.
select
  b.invoice_number,
  b.seller_name,
  b.invoice_date,
  b.total_minor / 100.0 as bill_total,
  count(i.id) as lines,
  coalesce(sum(i.amount_minor), 0) / 100.0 as lines_add_up_to
from public.transaction_bills b
left join public.transaction_bill_items i on i.bill_id = b.id
group by b.id, b.invoice_number, b.seller_name, b.invoice_date, b.total_minor
order by b.invoice_date desc nulls last;
