-- Link an investment to a savings goal ("Link SIP" on Goals).
--
-- savings_goals.investment_account_id was added in 20261225000100, but the
-- client can only update the columns granted in 0004 (name, description,
-- target, date, status), so setting it from the app failed with "permission
-- denied for table savings_goals". Rather than widen that column grant (it
-- would let any id be stored), this adds one function that checks it.
--
-- Additive only: one new function. No table, policy or grant on a table
-- changes.
--
-- Rules (checked in the function):
--   - signed in, and allowed to change this goal (the same rule as the
--     update policy: private.can_write_plan);
--   - the account is an investment in the same workspace, in the goal's
--     currency, that the caller can see (private.can_access_account);
--   - NULL unlinks.

BEGIN;

CREATE OR REPLACE FUNCTION public.set_goal_investment(
  p_goal_id uuid,
  p_account_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_goal public.savings_goals%rowtype;
  v_account public.accounts%rowtype;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Sign in first' USING errcode = '42501';
  END IF;

  SELECT * INTO v_goal
  FROM public.savings_goals
  WHERE id = p_goal_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Goal not found' USING errcode = 'P0002';
  END IF;

  IF NOT private.can_write_plan(
    v_goal.household_id, v_goal.plan_scope, v_goal.owner_user_id
  ) THEN
    RAISE EXCEPTION 'You cannot change this goal' USING errcode = '42501';
  END IF;

  IF p_account_id IS NOT NULL THEN
    SELECT * INTO v_account
    FROM public.accounts
    WHERE id = p_account_id;

    IF NOT FOUND
       OR v_account.household_id <> v_goal.household_id
       OR NOT private.can_access_account(v_account.id, v_account.household_id)
    THEN
      RAISE EXCEPTION 'Investment not found' USING errcode = 'P0002';
    END IF;

    IF v_account.account_type <> 'investment' THEN
      RAISE EXCEPTION 'Only an investment can be linked to a goal'
        USING errcode = '22023';
    END IF;

    IF v_account.currency_code <> v_goal.currency_code THEN
      RAISE EXCEPTION 'The investment is in % and the goal in %',
        v_account.currency_code, v_goal.currency_code
        USING errcode = '22023';
    END IF;
  END IF;

  UPDATE public.savings_goals
  SET investment_account_id = p_account_id,
      updated_at = now()
  WHERE id = v_goal.id;
END;
$$;

REVOKE ALL ON FUNCTION public.set_goal_investment(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION public.set_goal_investment(uuid, uuid)
  TO authenticated;

COMMIT;
