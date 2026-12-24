-- New default category list: milk and vegetables apart, EMIs and insurance in
-- one place each, Lifestyle split in three, and a few everyday categories that
-- were missing (meat and eggs, drinking water, household supplies, laundry,
-- tuition, household contribution, pension, reimbursements).
-- Review this migration before applying it to Supabase, and back up first.
-- Run it BEFORE installing the app version that goes with it. The older app
-- keeps working on the updated database.
--
-- No row is deleted and no category is renamed (entries store the name as
-- text). It:
--   1. keeps the default list in one place, private.default_categories();
--   2. makes ensure_categories use it, so new workspaces get the new list;
--   3. adds the new categories to every existing workspace;
--   4. moves the default categories to their new groups and order;
--   5. hides the old "Milk & Vegetables" (is_active = false). Entries that
--      already use it keep it, and it can be shown again from Categories.

-- 1. The default list ---------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.default_categories()
RETURNS TABLE (name text, kind text, grp text, icon text, ord integer)
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  VALUES
    -- Food
    ('Groceries', 'expense', 'Food', 'shopping_basket', 10),
    ('Milk & Dairy', 'expense', 'Food', 'local_drink', 11),
    ('Fruits & Vegetables', 'expense', 'Food', 'eco', 12),
    ('Meat, Fish & Eggs', 'expense', 'Food', 'set_meal', 13),
    ('Drinking Water', 'expense', 'Food', 'water_drop', 14),
    ('Tea, Coffee & Snacks', 'expense', 'Food', 'local_cafe', 15),
    ('Food & Dining', 'expense', 'Food', 'restaurant', 16),
    ('Food Delivery', 'expense', 'Food', 'delivery_dining', 17),
    -- Home
    ('Rent', 'expense', 'Home', 'home', 20),
    ('Maintenance & Society', 'expense', 'Home', 'apartment', 21),
    ('Domestic Help', 'expense', 'Home', 'cleaning_services', 22),
    ('Household Supplies', 'expense', 'Home', 'soap', 23),
    ('Laundry & Ironing', 'expense', 'Home', 'local_laundry_service', 24),
    ('Home Repairs', 'expense', 'Home', 'build', 25),
    ('Furniture & Appliances', 'expense', 'Home', 'chair', 26),
    -- Bills & Utilities
    ('Electricity', 'expense', 'Bills & Utilities', 'bolt', 30),
    ('Water', 'expense', 'Bills & Utilities', 'water_drop', 31),
    ('Gas & LPG', 'expense', 'Bills & Utilities', 'local_fire_department', 32),
    ('Mobile & Recharge', 'expense', 'Bills & Utilities', 'smartphone', 33),
    ('Internet & Broadband', 'expense', 'Bills & Utilities', 'wifi', 34),
    ('DTH & Cable', 'expense', 'Bills & Utilities', 'tv', 35),
    -- Education
    ('Education & School Fees', 'expense', 'Education', 'school', 40),
    ('Tuition & Coaching', 'expense', 'Education', 'cast_for_education', 41),
    ('Courses & Books', 'expense', 'Education', 'menu_book', 42),
    -- Family
    ('Kids & Baby', 'expense', 'Family', 'child_care', 50),
    ('Parents & Family Support', 'expense', 'Family', 'family_restroom', 51),
    ('Pets', 'expense', 'Family', 'pets', 52),
    ('Household Contribution', 'expense', 'Family', 'handshake', 53),
    -- Health
    ('Medicines', 'expense', 'Health', 'medication', 60),
    ('Medical & Doctor', 'expense', 'Health', 'medical_services', 61),
    ('Fitness & Gym', 'expense', 'Health', 'fitness_center', 62),
    -- Transport
    ('Fuel', 'expense', 'Transport', 'local_gas_station', 70),
    ('Cab & Auto', 'expense', 'Transport', 'local_taxi', 71),
    ('Public Transport', 'expense', 'Transport', 'directions_bus', 72),
    ('Parking & Tolls', 'expense', 'Transport', 'toll', 73),
    ('Vehicle Service & Repair', 'expense', 'Transport', 'car_repair', 74),
    -- Loans & EMIs
    ('Home Loan EMI', 'expense', 'Loans & EMIs', 'account_balance', 80),
    ('Vehicle Loan EMI', 'expense', 'Loans & EMIs', 'directions_car', 81),
    ('Personal Loan EMI', 'expense', 'Loans & EMIs', 'payments', 82),
    ('Credit Card Interest & Fees', 'expense', 'Loans & EMIs', 'credit_card', 83),
    -- Insurance
    ('Health Insurance', 'expense', 'Insurance', 'health_and_safety', 85),
    ('Life Insurance', 'expense', 'Insurance', 'shield', 86),
    ('Vehicle & Home Insurance', 'expense', 'Insurance', 'security', 87),
    -- Shopping
    ('Shopping', 'expense', 'Shopping', 'shopping_bag', 90),
    ('Clothing', 'expense', 'Shopping', 'checkroom', 91),
    ('Electronics & Gadgets', 'expense', 'Shopping', 'devices', 92),
    ('Gifts & Celebrations', 'expense', 'Shopping', 'card_giftcard', 93),
    -- Fun & Travel
    ('Entertainment', 'expense', 'Fun & Travel', 'movie', 95),
    ('Subscriptions & OTT', 'expense', 'Fun & Travel', 'subscriptions', 96),
    ('Hobbies', 'expense', 'Fun & Travel', 'palette', 97),
    ('Travel & Holidays', 'expense', 'Fun & Travel', 'flight', 98),
    -- Personal & Giving
    ('Personal Care & Salon', 'expense', 'Personal & Giving', 'spa', 100),
    ('Religious & Festivals', 'expense', 'Personal & Giving', 'temple_hindu', 101),
    ('Donations & Charity', 'expense', 'Personal & Giving', 'volunteer_activism', 102),
    -- Taxes & Fees
    ('Income Tax', 'expense', 'Taxes & Fees', 'receipt_long', 105),
    ('Property & Other Taxes', 'expense', 'Taxes & Fees', 'gavel', 106),
    ('Bank Charges', 'expense', 'Taxes & Fees', 'account_balance_wallet', 107),
    -- Other
    ('Cash Withdrawal', 'expense', 'Other', 'atm', 110),
    ('Miscellaneous', 'expense', 'Other', 'more_horiz', 111),
    -- Income
    ('Salary', 'income', 'Work', 'work', 200),
    ('Bonus', 'income', 'Work', 'star', 201),
    ('Business Income', 'income', 'Work', 'storefront', 202),
    ('Freelance & Side Income', 'income', 'Work', 'laptop', 203),
    ('Reimbursements', 'income', 'Work', 'receipt', 204),
    ('Interest Income', 'income', 'Investments', 'savings', 210),
    ('Dividends', 'income', 'Investments', 'pie_chart', 211),
    ('Capital Gains', 'income', 'Investments', 'trending_up', 212),
    ('Rental Income', 'income', 'Investments', 'house', 213),
    ('Pension', 'income', 'Other income', 'elderly', 219),
    ('Refunds & Cashback', 'income', 'Other income', 'undo', 220),
    ('Gifts Received', 'income', 'Other income', 'redeem', 221),
    ('Tax Refund', 'income', 'Other income', 'request_quote', 222),
    ('Family Contribution', 'income', 'Other income', 'diversity_3', 223),
    ('Other Income', 'income', 'Other income', 'add_circle_outline', 224)
$$;

REVOKE ALL ON FUNCTION private.default_categories() FROM PUBLIC, anon, authenticated;

-- 2. ensure_categories uses the list (the rest is unchanged) ------------------------

CREATE OR REPLACE FUNCTION public.ensure_categories(p_household_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_before integer;
  v_after integer;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not signed in';
  END IF;
  IF NOT private.can_write_household(p_household_id) THEN
    RAISE EXCEPTION 'You cannot change categories in this workspace';
  END IF;

  SELECT count(*) INTO v_before FROM public.categories
  WHERE household_id = p_household_id;

  INSERT INTO public.categories
    (household_id, name, kind, group_name, icon, sort_order, is_default, created_by)
  SELECT p_household_id, d.name, d.kind, d.grp, d.icon, d.ord, true, auth.uid()
  FROM private.default_categories() AS d
  ON CONFLICT (household_id, kind, lower(btrim(name))) DO NOTHING;

  -- Names already in use (any spelling, any case): keep exactly as written.
  INSERT INTO public.categories
    (household_id, name, kind, group_name, sort_order, is_default, created_by)
  SELECT DISTINCT ON (u.kind, lower(btrim(u.name)))
    p_household_id, btrim(u.name), u.kind, 'My categories', 1000, false, auth.uid()
  FROM (
    SELECT t.category_name AS name, t.transaction_type AS kind
    FROM public.transactions AS t
    WHERE t.household_id = p_household_id
      AND t.transaction_type IN ('expense', 'income')
    UNION ALL
    SELECT b.category_name, 'expense'
    FROM public.budgets AS b
    WHERE b.household_id = p_household_id
    UNION ALL
    SELECT r.category_name, r.transaction_type
    FROM public.recurring_transactions AS r
    WHERE r.household_id = p_household_id
      AND r.transaction_type IN ('expense', 'income')
  ) AS u
  WHERE length(btrim(u.name)) BETWEEN 1 AND 80
  ORDER BY u.kind, lower(btrim(u.name)), u.name
  ON CONFLICT (household_id, kind, lower(btrim(name))) DO NOTHING;

  SELECT count(*) INTO v_after FROM public.categories
  WHERE household_id = p_household_id;
  RETURN v_after - v_before;
END;
$$;

REVOKE ALL ON FUNCTION public.ensure_categories(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ensure_categories(uuid) TO authenticated;

-- 3-5. Bring existing workspaces up to the list --------------------------------------
-- A function, so the check in supabase/tests can run exactly this on an old-style
-- workspace. Returns how many categories were added, moved and hidden.

CREATE OR REPLACE FUNCTION private.apply_default_categories(
  OUT added integer, OUT moved integer, OUT hidden integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- 3. New categories, only in workspaces that already have categories: the
  --    others get the whole list the first time the app opens them.
  INSERT INTO public.categories
    (household_id, name, kind, group_name, icon, sort_order, is_default, created_by)
  SELECT h.id, d.name, d.kind, d.grp, d.icon, d.ord, true, h.created_by
  FROM public.households AS h
  CROSS JOIN private.default_categories() AS d
  WHERE EXISTS (SELECT 1 FROM public.categories c WHERE c.household_id = h.id)
  ON CONFLICT (household_id, kind, lower(btrim(name))) DO NOTHING;
  GET DIAGNOSTICS added = ROW_COUNT;

  -- 4. Default categories into their new groups and order.
  UPDATE public.categories AS c
  SET group_name = d.grp,
      sort_order = d.ord,
      icon = coalesce(c.icon, d.icon)
  FROM private.default_categories() AS d
  WHERE c.is_default
    AND c.kind = d.kind
    AND lower(btrim(c.name)) = lower(d.name)
    AND (c.group_name IS DISTINCT FROM d.grp OR c.sort_order <> d.ord OR c.icon IS NULL);
  GET DIAGNOSTICS moved = ROW_COUNT;

  -- 5. The old combined category is hidden.
  UPDATE public.categories
  SET is_active = false
  WHERE is_default
    AND kind = 'expense'
    AND lower(btrim(name)) = 'milk & vegetables'
    AND is_active;
  GET DIAGNOSTICS hidden = ROW_COUNT;
END;
$$;

REVOKE ALL ON FUNCTION private.apply_default_categories() FROM PUBLIC, anon, authenticated;

DO $$
DECLARE r record;
BEGIN
  SELECT * INTO r FROM private.apply_default_categories();
  RAISE NOTICE 'Categories added: %, moved to new groups: %, hidden: %',
    r.added, r.moved, r.hidden;
END $$;
