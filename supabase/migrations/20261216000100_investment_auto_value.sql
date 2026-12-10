-- Investments: let some holdings value themselves.
-- Review this migration before applying it to Supabase.
--
-- Two kinds of holding can now work out their own value:
--   * Interest-bearing ones (FD, RD, PPF, bonds ...): the app grows what was
--     put in at the rate and compounding saved here, up to the maturity date.
--   * Mutual funds: the app multiplies the units saved here by the latest NAV
--     it looks up for the scheme code saved here.
-- Both are optional. A holding with none of these keeps using the values you
-- type in, exactly as before.
--
-- ADDITIVE ONLY: new nullable columns on investment_details, with checks and
-- column permissions. No existing row, policy or function is changed.

ALTER TABLE public.investment_details
  ADD COLUMN interest_rate_bps integer
    CHECK (interest_rate_bps IS NULL OR interest_rate_bps BETWEEN 0 AND 10000),
  ADD COLUMN compounding text
    CHECK (compounding IS NULL OR compounding IN (
      'simple', 'monthly', 'quarterly', 'half_yearly', 'yearly')),
  ADD COLUMN maturity_date date,
  ADD COLUMN mf_scheme_code text
    CHECK (mf_scheme_code IS NULL OR mf_scheme_code ~ '^[0-9]{3,10}$'),
  ADD COLUMN mf_scheme_name text
    CHECK (mf_scheme_name IS NULL OR length(btrim(mf_scheme_name)) BETWEEN 1 AND 200),
  ADD COLUMN units numeric(18, 4)
    CHECK (units IS NULL OR units >= 0);

-- Same column-level permissions as the other details columns.
GRANT INSERT (interest_rate_bps, compounding, maturity_date, mf_scheme_code,
              mf_scheme_name, units)
  ON public.investment_details TO authenticated;
GRANT UPDATE (interest_rate_bps, compounding, maturity_date, mf_scheme_code,
              mf_scheme_name, units)
  ON public.investment_details TO authenticated;
