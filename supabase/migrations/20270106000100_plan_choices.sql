-- ---------------------------------------------------------------------------
-- Choices on the Debt-free plan and 50-30-20 pages, shared by the household.
--
-- Until now they were kept on each phone: months of safety money, extra a
-- month, which loan first, which cards carry a balance, and categories moved
-- between needs, wants and savings. One row per choice, so two people changing
-- different things never undo each other.
--
-- Additive: one table. Nothing else reads it.
-- ---------------------------------------------------------------------------

BEGIN;

CREATE TABLE IF NOT EXISTS public.plan_choices (
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  choice text NOT NULL,
  value text NOT NULL CHECK (char_length(value) BETWEEN 1 AND 40),
  PRIMARY KEY (household_id, choice),
  CONSTRAINT plan_choices_choice_check CHECK (
    choice IN ('order', 'safety', 'extra')
    OR (choice LIKE 'card:%' AND char_length(choice) <= 60)
    OR (choice LIKE 'bucket:%' AND char_length(choice) <= 220)
  )
);

ALTER TABLE public.plan_choices ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS plan_choices_select ON public.plan_choices;
CREATE POLICY plan_choices_select ON public.plan_choices
  FOR SELECT TO authenticated USING (private.is_household_member(household_id));
DROP POLICY IF EXISTS plan_choices_insert ON public.plan_choices;
CREATE POLICY plan_choices_insert ON public.plan_choices
  FOR INSERT TO authenticated WITH CHECK (private.can_write_household(household_id));
DROP POLICY IF EXISTS plan_choices_update ON public.plan_choices;
CREATE POLICY plan_choices_update ON public.plan_choices
  FOR UPDATE TO authenticated
  USING (private.can_write_household(household_id))
  WITH CHECK (private.can_write_household(household_id));
DROP POLICY IF EXISTS plan_choices_delete ON public.plan_choices;
CREATE POLICY plan_choices_delete ON public.plan_choices
  FOR DELETE TO authenticated USING (private.can_write_household(household_id));

REVOKE ALL ON public.plan_choices FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.plan_choices TO authenticated;

COMMIT;
