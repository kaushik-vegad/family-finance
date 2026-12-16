-- ---------------------------------------------------------------------------
-- Let one bill stand behind several entries.
--
-- Until now a bill belonged to exactly one transaction. To record a shop trip
-- line by line — milk its own entry, rice its own — several transactions need
-- to point at the same bill, so that they can still be seen as one purchase
-- with one invoice number.
--
-- Additive: one constraint is relaxed and two nullable columns are added.
-- Nothing is deleted, and bills saved the old way keep working unchanged.
-- ---------------------------------------------------------------------------

-- A bill no longer has to name one transaction: when the lines become
-- entries of their own, the transactions point at the bill instead.
alter table public.transaction_bills
  alter column transaction_id drop not null;

-- Which bill an entry came from. Null for everything typed in by hand.
alter table public.transactions
  add column if not exists bill_id uuid
    references public.transaction_bills(id) on delete set null;

create index if not exists transactions_bill_idx
  on public.transactions (bill_id);

-- Which entry a line became, when the lines were saved separately.
alter table public.transaction_bill_items
  add column if not exists transaction_id uuid
    references public.transactions(id) on delete set null;

create index if not exists transaction_bill_items_transaction_idx
  on public.transaction_bill_items (transaction_id);
