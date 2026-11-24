
BEGIN;

-- 1. Add audit scope columns safely.
ALTER TABLE public.audit_events
  ADD COLUMN IF NOT EXISTS entity_scope text NOT NULL DEFAULT 'legacy_unknown',
  ADD COLUMN IF NOT EXISTS entity_owner_user_id uuid;

-- 2. Add the scope constraint if it does not already exist.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.audit_events'::regclass
      AND conname = 'audit_events_entity_scope_check'
  ) THEN
    ALTER TABLE public.audit_events
      ADD CONSTRAINT audit_events_entity_scope_check
      CHECK (entity_scope IN ('personal', 'family', 'legacy_unknown'))
      NOT VALID;
  END IF;
END
$$;

-- 3. Classify existing account events.
UPDATE public.audit_events ae
SET
  entity_scope = CASE
    WHEN a.visibility = 'personal' THEN 'personal'
    WHEN a.visibility = 'shared' THEN 'family'
    ELSE 'legacy_unknown'
  END,
  entity_owner_user_id = CASE
    WHEN a.visibility = 'personal' THEN a.owner_user_id
    ELSE NULL
  END
FROM public.accounts a
WHERE ae.entity_scope = 'legacy_unknown'
  AND ae.entity_table = 'accounts'
  AND ae.entity_id = a.id
  AND ae.household_id = a.household_id;

-- 4. Classify budget events.
UPDATE public.audit_events ae
SET
  entity_scope = CASE
    WHEN b.plan_scope = 'personal' THEN 'personal'
    WHEN b.plan_scope = 'family' THEN 'family'
    ELSE 'legacy_unknown'
  END,
  entity_owner_user_id = CASE
    WHEN b.plan_scope = 'personal' THEN b.owner_user_id
    ELSE NULL
  END
FROM public.budgets b
WHERE ae.entity_scope = 'legacy_unknown'
  AND ae.entity_table = 'budgets'
  AND ae.entity_id = b.id
  AND ae.household_id = b.household_id;

-- 5. Classify FIRE plan events.
UPDATE public.audit_events ae
SET
  entity_scope = CASE
    WHEN f.plan_scope = 'personal' THEN 'personal'
    WHEN f.plan_scope = 'family' THEN 'family'
    ELSE 'legacy_unknown'
  END,
  entity_owner_user_id = CASE
    WHEN f.plan_scope = 'personal' THEN f.owner_user_id
    ELSE NULL
  END
FROM public.fire_plans f
WHERE ae.entity_scope = 'legacy_unknown'
  AND ae.entity_table = 'fire_plans'
  AND ae.entity_id = f.id
  AND ae.household_id = f.household_id;

-- 6. Classify savings goal events.
UPDATE public.audit_events ae
SET
  entity_scope = CASE
    WHEN g.plan_scope = 'personal' THEN 'personal'
    WHEN g.plan_scope = 'family' THEN 'family'
    ELSE 'legacy_unknown'
  END,
  entity_owner_user_id = CASE
    WHEN g.plan_scope = 'personal' THEN g.owner_user_id
    ELSE NULL
  END
FROM public.savings_goals g
WHERE ae.entity_scope = 'legacy_unknown'
  AND ae.entity_table = 'savings_goals'
  AND ae.entity_id = g.id
  AND ae.household_id = g.household_id;

-- 7. Classify milestone events using their parent goal.
UPDATE public.audit_events ae
SET
  entity_scope = g.plan_scope,
  entity_owner_user_id = CASE
    WHEN g.plan_scope = 'personal' THEN g.owner_user_id
    ELSE NULL
  END
FROM public.goal_milestones m
JOIN public.savings_goals g
  ON g.id = m.goal_id
 AND g.household_id = m.household_id
WHERE ae.entity_scope = 'legacy_unknown'
  AND ae.entity_table = 'goal_milestones'
  AND ae.entity_id = m.id
  AND ae.household_id = m.household_id
  AND g.plan_scope IN ('personal', 'family');

-- 8. Classify contribution events using their parent goal.
UPDATE public.audit_events ae
SET
  entity_scope = g.plan_scope,
  entity_owner_user_id = CASE
    WHEN g.plan_scope = 'personal' THEN g.owner_user_id
    ELSE NULL
  END
FROM public.goal_contributions c
JOIN public.savings_goals g
  ON g.id = c.goal_id
 AND g.household_id = c.household_id
WHERE ae.entity_scope = 'legacy_unknown'
  AND ae.entity_table = 'goal_contributions'
  AND ae.entity_id = c.id
  AND ae.household_id = c.household_id
  AND g.plan_scope IN ('personal', 'family');

-- 9. Classify transactions using both accounts.
UPDATE public.audit_events ae
SET
  entity_scope = CASE
    WHEN src.visibility = 'personal'
      AND (
        t.transfer_account_id IS NULL
        OR (
          dst.visibility = 'personal'
          AND dst.owner_user_id = src.owner_user_id
        )
      )
      THEN 'personal'
    WHEN src.visibility = 'shared'
      AND (
        t.transfer_account_id IS NULL
        OR (
          dst.visibility = 'shared'
          AND dst.owner_user_id IS NULL
        )
      )
      THEN 'family'
    ELSE 'legacy_unknown'
  END,
  entity_owner_user_id = CASE
    WHEN src.visibility = 'personal' THEN src.owner_user_id
    ELSE NULL
  END
FROM public.transactions t
JOIN public.accounts src
  ON src.id = t.account_id
 AND src.household_id = t.household_id
LEFT JOIN public.accounts dst
  ON dst.id = t.transfer_account_id
 AND dst.household_id = t.household_id
WHERE ae.entity_scope = 'legacy_unknown'
  AND ae.entity_table = 'transactions'
  AND ae.entity_id = t.id
  AND ae.household_id = t.household_id;

-- 10. Validate the constraint.
ALTER TABLE public.audit_events
  VALIDATE CONSTRAINT audit_events_entity_scope_check;

COMMIT;
