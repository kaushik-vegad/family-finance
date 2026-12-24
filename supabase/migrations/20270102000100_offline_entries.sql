-- Entries added without a connection.
-- Review this migration before applying it to Supabase, and back up first.
-- Run it BEFORE installing the app version that goes with it. Additive only;
-- the older app keeps working.
--
-- The app gives every new entry a reference of its own. If a save got through
-- but its answer was lost, trying again brings the same reference, and the
-- database refuses the second copy.

BEGIN;

ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS client_ref uuid;
COMMENT ON COLUMN public.transactions.client_ref IS
  'Made by the app for each entry, so that saving it again cannot add it twice.';

CREATE UNIQUE INDEX IF NOT EXISTS transactions_client_ref_key
  ON public.transactions (created_by, client_ref)
  WHERE client_ref IS NOT NULL;

GRANT INSERT (client_ref) ON public.transactions TO authenticated;

COMMIT;
