-- Read-only verification checks for Family Finance migration 0008.
-- Run against the LOCAL Supabase database only:
-- npx supabase db query --file supabase/tests/verify_workspace_migration_0008.sql --read-only

WITH plan_rows AS (
  SELECT 'budgets'::text AS plan_table, household_id, plan_scope, owner_user_id
  FROM public.budgets
  UNION ALL
  SELECT 'savings_goals', household_id, plan_scope, owner_user_id
  FROM public.savings_goals
  UNION ALL
  SELECT 'fire_plans', household_id, plan_scope, owner_user_id
  FROM public.fire_plans
),
checks AS (
  SELECT
    'Auth users missing a Personal Workspace'::text AS check_name,
    count(*)::bigint AS issue_count
  FROM auth.users u
  WHERE NOT EXISTS (
    SELECT 1 FROM public.households h
    WHERE h.workspace_type = 'personal'
      AND h.personal_owner_user_id = u.id
  )

  UNION ALL
  SELECT
    'Personal Workspaces with missing/incorrect owner membership',
    count(*)::bigint
  FROM public.households h
  WHERE h.workspace_type = 'personal'
    AND NOT EXISTS (
      SELECT 1 FROM public.household_members hm
      WHERE hm.household_id = h.id
        AND hm.user_id = h.personal_owner_user_id
        AND hm.role = 'owner'
    )

  UNION ALL
  SELECT
    'Personal accounts outside their owner Personal Workspace',
    count(*)::bigint
  FROM public.accounts a
  LEFT JOIN public.households h ON h.id = a.household_id
  WHERE a.visibility = 'personal'
    AND (
      h.id IS NULL
      OR h.workspace_type <> 'personal'
      OR h.personal_owner_user_id IS DISTINCT FROM a.owner_user_id
    )

  UNION ALL
  SELECT
    'Transactions whose source/transfer accounts are in another workspace',
    count(*)::bigint
  FROM public.transactions t
  LEFT JOIN public.accounts source_account ON source_account.id = t.account_id
  LEFT JOIN public.accounts target_account ON target_account.id = t.transfer_account_id
  WHERE source_account.id IS NULL
     OR source_account.household_id IS DISTINCT FROM t.household_id
     OR (
       t.transaction_type = 'transfer'
       AND (
         target_account.id IS NULL
         OR target_account.household_id IS DISTINCT FROM t.household_id
         OR source_account.visibility IS DISTINCT FROM target_account.visibility
         OR (
           source_account.visibility = 'personal'
           AND source_account.owner_user_id IS DISTINCT FROM target_account.owner_user_id
         )
       )
     )

  UNION ALL
  SELECT
    'Plans with invalid scope/owner classification',
    count(*)::bigint
  FROM plan_rows p
  WHERE NOT (
    (p.plan_scope = 'family' AND p.owner_user_id IS NULL)
    OR (p.plan_scope = 'personal' AND p.owner_user_id IS NOT NULL)
  )

  UNION ALL
  SELECT
    'Personal plans with an invalid workspace or missing owner membership',
    count(*)::bigint
  FROM plan_rows p
  LEFT JOIN public.households h ON h.id = p.household_id
  WHERE p.plan_scope = 'personal'
    AND (
      h.id IS NULL
      OR (
        h.workspace_type = 'personal'
        AND h.personal_owner_user_id IS DISTINCT FROM p.owner_user_id
      )
      OR (
        h.workspace_type = 'family'
        AND NOT EXISTS (
          SELECT 1 FROM public.household_members hm
          WHERE hm.household_id = p.household_id
            AND hm.user_id = p.owner_user_id
        )
      )
    )

  UNION ALL
  SELECT
    'Family plans stored outside a Family Workspace',
    count(*)::bigint
  FROM plan_rows p
  LEFT JOIN public.households h ON h.id = p.household_id
  WHERE p.plan_scope = 'family'
    AND (h.id IS NULL OR h.workspace_type <> 'family')

  UNION ALL
  SELECT
    'Goal milestones with a mismatched parent household',
    count(*)::bigint
  FROM public.goal_milestones m
  LEFT JOIN public.savings_goals g ON g.id = m.goal_id
  WHERE g.id IS NULL OR g.household_id IS DISTINCT FROM m.household_id

  UNION ALL
  SELECT
    'Goal contributions with a mismatched parent household',
    count(*)::bigint
  FROM public.goal_contributions c
  LEFT JOIN public.savings_goals g ON g.id = c.goal_id
  WHERE g.id IS NULL OR g.household_id IS DISTINCT FROM c.household_id

  UNION ALL
  SELECT
    'Key tables with Row Level Security disabled',
    count(*)::bigint
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relname IN (
      'households', 'household_members', 'accounts', 'transactions',
      'budgets', 'savings_goals', 'goal_milestones', 'goal_contributions',
      'fire_plans', 'audit_events'
    )
    AND c.relrowsecurity = false

  UNION ALL
  SELECT
    'Required workspace RPCs missing',
    count(*)::bigint
  FROM (VALUES
    ('public.create_household(text,text)'::text),
    ('public.create_household_invite(uuid,text,text)'::text),
    ('public.accept_household_invite(text)'::text),
    ('public.remove_household_member(uuid,uuid)'::text)
  ) AS required(function_signature)
  WHERE to_regprocedure(required.function_signature) IS NULL
)
SELECT
  check_name,
  issue_count,
  CASE WHEN issue_count = 0 THEN 'PASS' ELSE 'CHECK' END AS status
FROM checks
ORDER BY check_name;
