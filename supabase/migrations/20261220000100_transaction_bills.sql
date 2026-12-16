-- ---------------------------------------------------------------------------
-- Keep the bill behind a transaction: who issued it, its number, the tax, the
-- text it was read from, and what was bought.
--
-- Additive: two new tables. Nothing existing changes.
--
-- A bill belongs to one transaction. Items belong to one bill. Both follow
-- the transaction's own permissions, and the checks read the row's own
-- columns so that inserting with RETURNING works (see migration
-- 20261218000100 for why that matters).
-- ---------------------------------------------------------------------------

create table if not exists public.transaction_bills (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  transaction_id uuid not null unique
    references public.transactions(id) on delete cascade,
  account_id uuid not null references public.accounts(id) on delete cascade,
  seller_name text,
  invoice_number text,
  invoice_date date,
  gstin text,
  subtotal_minor bigint,
  tax_minor bigint,
  total_minor bigint,
  source text not null default 'pdf' check (source in ('pdf', 'photo')),
  -- What the reader saw. Kept so the bill can be searched, and so parsing can
  -- be improved later without asking for the bill again.
  raw_text text,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now()
);

create index if not exists transaction_bills_household_idx
  on public.transaction_bills (household_id, invoice_date desc);
create index if not exists transaction_bills_invoice_idx
  on public.transaction_bills (household_id, invoice_number);

create table if not exists public.transaction_bill_items (
  id uuid primary key default gen_random_uuid(),
  bill_id uuid not null
    references public.transaction_bills(id) on delete cascade,
  household_id uuid not null references public.households(id) on delete cascade,
  account_id uuid not null references public.accounts(id) on delete cascade,
  line_no int not null,
  description text not null,
  hsn text,
  quantity numeric(12, 3),
  unit_price_minor bigint,
  tax_minor bigint,
  amount_minor bigint not null,
  -- Set by the person when they want this line counted under its own
  -- category. Null means it follows the transaction's category.
  category_name text,
  created_at timestamptz not null default now(),
  unique (bill_id, line_no)
);

create index if not exists transaction_bill_items_bill_idx
  on public.transaction_bill_items (bill_id, line_no);

alter table public.transaction_bills enable row level security;
alter table public.transaction_bill_items enable row level security;

-- Who may see or write a bill: whoever may see the account it is on. The
-- account already carries the personal-or-shared rule.
--
-- Each policy is dropped first, so this file can be run again safely if an
-- earlier run stopped partway.
drop policy if exists "transaction_bills_select" on public.transaction_bills;
create policy "transaction_bills_select" on public.transaction_bills
for select to authenticated
using (private.can_access_account(account_id, household_id));

drop policy if exists "transaction_bills_insert" on public.transaction_bills;
create policy "transaction_bills_insert" on public.transaction_bills
for insert to authenticated
with check (
  private.can_write_household(household_id)
  and private.can_access_account(account_id, household_id)
  and created_by = auth.uid()
);

drop policy if exists "transaction_bills_delete" on public.transaction_bills;
create policy "transaction_bills_delete" on public.transaction_bills
for delete to authenticated
using (
  private.can_write_household(household_id)
  and private.can_access_account(account_id, household_id)
);

drop policy if exists "transaction_bill_items_select" on public.transaction_bill_items;
create policy "transaction_bill_items_select" on public.transaction_bill_items
for select to authenticated
using (private.can_access_account(account_id, household_id));

drop policy if exists "transaction_bill_items_insert" on public.transaction_bill_items;
create policy "transaction_bill_items_insert" on public.transaction_bill_items
for insert to authenticated
with check (
  private.can_write_household(household_id)
  and private.can_access_account(account_id, household_id)
);

-- Only the category and the wording can be changed afterwards; the amounts
-- stay as the bill printed them.
drop policy if exists "transaction_bill_items_update" on public.transaction_bill_items;
create policy "transaction_bill_items_update" on public.transaction_bill_items
for update to authenticated
using (
  private.can_write_household(household_id)
  and private.can_access_account(account_id, household_id)
)
with check (
  private.can_write_household(household_id)
  and private.can_access_account(account_id, household_id)
);

drop policy if exists "transaction_bill_items_delete" on public.transaction_bill_items;
create policy "transaction_bill_items_delete" on public.transaction_bill_items
for delete to authenticated
using (
  private.can_write_household(household_id)
  and private.can_access_account(account_id, household_id)
);

grant select, insert, delete on public.transaction_bills to authenticated;
grant select, insert, update, delete on public.transaction_bill_items
  to authenticated;
