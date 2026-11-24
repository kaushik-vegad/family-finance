-- Phase 3: Historical foreign exchange rates.
-- Direct currency pairs; no fixed reference currency.
-- Original account and transaction records are never modified.

-- Ensure new households default to INR.
-- Existing household currency values are preserved.
alter table public.households
  alter column base_currency set default 'INR';

create table if not exists public.fx_rates (
  rate_date date not null,
  base_currency text not null
    check (base_currency ~ '^[A-Z]{3}$'),
  quote_currency text not null
    check (quote_currency ~ '^[A-Z]{3}$'),
  rate numeric(24, 12) not null
    check (rate > 0),
  provider text not null default 'Frankfurter',
  fetched_at timestamptz not null default now(),

  constraint fx_rates_different_currencies
    check (base_currency <> quote_currency),

  primary key (
    rate_date,
    base_currency,
    quote_currency
  )
);

comment on table public.fx_rates is
  'Dated foreign-exchange reference rates. '
  'Original financial records remain unchanged.';

comment on column public.fx_rates.rate is
  'Units of quote_currency for one unit of base_currency.';

comment on column public.fx_rates.rate_date is
  'Actual observation date returned by the rate provider.';

create index if not exists fx_rates_pair_date_idx
  on public.fx_rates (
    base_currency,
    quote_currency,
    rate_date desc
  );

alter table public.fx_rates enable row level security;

revoke all on public.fx_rates
  from public, anon, authenticated;

grant select on public.fx_rates to authenticated;

grant select, insert, update on public.fx_rates
  to service_role;

drop policy if exists fx_rates_select_authenticated
  on public.fx_rates;

create policy fx_rates_select_authenticated
  on public.fx_rates
  for select
  to authenticated
  using (true);
