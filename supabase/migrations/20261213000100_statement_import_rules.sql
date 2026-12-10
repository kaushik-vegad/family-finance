-- Statement import: category rules and an import history.
-- Review this migration before applying it to Supabase.
--
-- ADDITIVE ONLY: two new tables with RLS. The transactions table and every
-- existing row are untouched; imported rows are saved through the normal
-- transactions insert path with the person's own permissions.
--
--   * public.category_rules: "if the description contains X, use category Y",
--     one list per workspace. Rules can be added, re-pointed to another
--     category, and removed. Removing a rule changes no transaction.
--   * public.statement_imports: one row per import (file name, counts, totals)
--     so there is a record of what was brought in and when.

-- 1. Category rules -----------------------------------------------------------

CREATE TABLE public.category_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  pattern text NOT NULL CHECK (length(btrim(pattern)) BETWEEN 2 AND 80),
  kind text NOT NULL CHECK (kind IN ('expense', 'income')),
  category_name text NOT NULL CHECK (length(btrim(category_name)) BETWEEN 1 AND 80),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX category_rules_unique_pattern_idx
  ON public.category_rules (household_id, kind, lower(btrim(pattern)));

ALTER TABLE public.category_rules ENABLE ROW LEVEL SECURITY;

CREATE POLICY category_rules_select
ON public.category_rules FOR SELECT TO authenticated
USING (private.is_household_member(household_id));

CREATE POLICY category_rules_insert
ON public.category_rules FOR INSERT TO authenticated
WITH CHECK (
  created_by = auth.uid()
  AND private.can_write_household(household_id)
);

CREATE POLICY category_rules_update
ON public.category_rules FOR UPDATE TO authenticated
USING (private.can_write_household(household_id))
WITH CHECK (private.can_write_household(household_id));

CREATE POLICY category_rules_delete
ON public.category_rules FOR DELETE TO authenticated
USING (private.can_write_household(household_id));

REVOKE ALL ON public.category_rules FROM anon, authenticated;
GRANT SELECT, DELETE ON public.category_rules TO authenticated;
GRANT INSERT (household_id, pattern, kind, category_name, created_by)
  ON public.category_rules TO authenticated;
GRANT UPDATE (category_name) ON public.category_rules TO authenticated;

-- 2. Import history -------------------------------------------------------------

CREATE TABLE public.statement_imports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  account_id uuid NOT NULL REFERENCES public.accounts(id),
  file_name text CHECK (file_name IS NULL OR length(file_name) <= 200),
  rows_in_file integer NOT NULL CHECK (rows_in_file >= 0),
  imported_count integer NOT NULL CHECK (imported_count >= 0),
  duplicate_count integer NOT NULL CHECK (duplicate_count >= 0),
  skipped_count integer NOT NULL CHECK (skipped_count >= 0),
  imported_expense_minor bigint NOT NULL CHECK (imported_expense_minor >= 0),
  imported_income_minor bigint NOT NULL CHECK (imported_income_minor >= 0),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX statement_imports_household_idx
  ON public.statement_imports (household_id, created_at DESC);

ALTER TABLE public.statement_imports ENABLE ROW LEVEL SECURITY;

-- Personal accounts stay private to their owner.
CREATE POLICY statement_imports_select
ON public.statement_imports FOR SELECT TO authenticated
USING (private.can_access_account(account_id, household_id));

CREATE POLICY statement_imports_insert
ON public.statement_imports FOR INSERT TO authenticated
WITH CHECK (
  created_by = auth.uid()
  AND private.can_write_household(household_id)
  AND private.can_access_account(account_id, household_id)
);

REVOKE ALL ON public.statement_imports FROM anon, authenticated;
GRANT SELECT ON public.statement_imports TO authenticated;
GRANT INSERT (household_id, account_id, file_name, rows_in_file, imported_count,
              duplicate_count, skipped_count, imported_expense_minor,
              imported_income_minor, created_by)
  ON public.statement_imports TO authenticated;
-- No update or delete: the history is a record.
