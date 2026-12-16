-- ---------------------------------------------------------------------------
-- Remove the entries that came from a bill scan, so the bills can be scanned
-- again with the reader that reads them properly.
--
-- Only entries that have a bill attached are touched. Anything typed in by
-- hand, imported from a statement, or posted by a recurring rule is left
-- alone. The bill records and their lines go with them.
--
-- It refuses to run if it finds more than five such entries, in case this
-- file is ever run on a database where scanning has been used in earnest.
--
-- Run the whole file. The result table lists what was removed.
-- ---------------------------------------------------------------------------

create temp table if not exists removed_entries (
  transaction_date date,
  amount numeric,
  category text,
  description text,
  seller text
);

truncate removed_entries;

do $$
declare
  n int;
begin
  -- Every entry a bill points at, plus every entry that points at a bill.
  create temp table scanned_ids on commit drop as
  select t.id
  from public.transactions t
  where t.id in (select transaction_id from public.transaction_bills
                  where transaction_id is not null)
     or t.bill_id is not null;

  select count(*) into n from scanned_ids;
  if n = 0 then
    raise notice 'Nothing to remove: no entry here came from a bill scan.';
    return;
  end if;
  if n > 5 then
    raise exception
      'Found % scanned entries. That is more than this file expects, so '
      'nothing has been removed. Tell me the number and I will scope it.', n;
  end if;

  insert into removed_entries
  select t.transaction_date,
         t.amount_minor / 100.0,
         coalesce(t.category_name, '—'),
         coalesce(t.description, '—'),
         coalesce(b.seller_name, '—')
  from public.transactions t
  left join public.transaction_bills b
    on b.transaction_id = t.id or b.id = t.bill_id
  where t.id in (select id from scanned_ids);

  -- A reversal of one of these would hold it in place.
  delete from public.transactions
  where reversal_of_id in (select id from scanned_ids);

  -- The bill records and their lines go when the entries do.
  delete from public.transaction_bills
  where transaction_id in (select id from scanned_ids)
     or id in (select bill_id from public.transactions
                where id in (select id from scanned_ids)
                  and bill_id is not null);

  delete from public.transactions where id in (select id from scanned_ids);

  raise notice 'Removed % scanned entries.', n;
end $$;

select * from removed_entries order by transaction_date;
