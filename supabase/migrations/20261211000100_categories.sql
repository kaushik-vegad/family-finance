-- Categories: one managed list of expense and income categories per workspace.
-- Review this migration before applying it to Supabase.
--
-- ADDITIVE ONLY: one new table, RLS policies and one RPC. The existing text
-- columns transactions.category_name, budgets.category_name and
-- recurring_transactions.category_name are NOT altered, so every existing row,
-- report and budget keeps working exactly as before. Nothing is renamed,
-- merged or deleted. Categories can be hidden (is_active = false) but not deleted.
--
-- public.ensure_categories(workspace) adds a default set for India and imports
-- every category name already used in that workspace's transactions, budgets and
-- recurring schedules. It is idempotent: running it again adds only what is missing.
-- The audit trigger is not extended to this table (it holds no money values).

-- 1. Table -------------------------------------------------------------------

CREATE TABLE public.categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES public.households(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  kind text NOT NULL CHECK (kind IN ('expense', 'income')),
  group_name text CHECK (group_name IS NULL OR length(btrim(group_name)) BETWEEN 1 AND 60),
  icon text CHECK (icon IS NULL OR length(icon) <= 40),
  sort_order integer NOT NULL DEFAULT 1000,
  is_default boolean NOT NULL DEFAULT false,
  is_active boolean NOT NULL DEFAULT true,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);

-- "Groceries" and "groceries " are the same category.
CREATE UNIQUE INDEX categories_unique_name_idx
  ON public.categories (household_id, kind, lower(btrim(name)));
CREATE INDEX categories_household_idx
  ON public.categories (household_id, kind, is_active);

-- 2. Row level security ---------------------------------------------------------

ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;

CREATE POLICY categories_select_member
ON public.categories FOR SELECT TO authenticated
USING (private.is_household_member(household_id));

CREATE POLICY categories_insert_writer
ON public.categories FOR INSERT TO authenticated
WITH CHECK (
  created_by = auth.uid()
  AND is_default = false
  AND private.can_write_household(household_id)
);

CREATE POLICY categories_update_writer
ON public.categories FOR UPDATE TO authenticated
USING (private.can_write_household(household_id))
WITH CHECK (private.can_write_household(household_id));

REVOKE ALL ON public.categories FROM anon, authenticated;
GRANT SELECT ON public.categories TO authenticated;
GRANT INSERT (household_id, name, kind, group_name, icon, created_by)
  ON public.categories TO authenticated;
-- Names and kinds are never edited: transactions store the name as text.
GRANT UPDATE (group_name, icon, sort_order, is_active)
  ON public.categories TO authenticated;

-- 3. Default list + import of existing names ------------------------------------------

CREATE FUNCTION public.ensure_categories(p_household_id uuid)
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

  -- Defaults (name, kind, group, icon). The order here is the display order.
  INSERT INTO public.categories
    (household_id, name, kind, group_name, icon, sort_order, is_default, created_by)
  SELECT p_household_id, d.name, d.kind, d.grp, d.icon, d.ord, true, auth.uid()
  FROM (VALUES
    -- Food
    ('Groceries', 'expense', 'Food', 'shopping_basket', 10),
    ('Food & Dining', 'expense', 'Food', 'restaurant', 11),
    ('Food Delivery', 'expense', 'Food', 'delivery_dining', 12),
    ('Tea, Coffee & Snacks', 'expense', 'Food', 'local_cafe', 13),
    ('Milk & Vegetables', 'expense', 'Food', 'eco', 14),
    -- Home
    ('Rent', 'expense', 'Home', 'home', 20),
    ('Home Loan EMI', 'expense', 'Home', 'account_balance', 21),
    ('Maintenance & Society', 'expense', 'Home', 'apartment', 22),
    ('Home Repairs', 'expense', 'Home', 'build', 23),
    ('Furniture & Appliances', 'expense', 'Home', 'chair', 24),
    ('Domestic Help', 'expense', 'Home', 'cleaning_services', 25),
    ('Electricity', 'expense', 'Bills & Utilities', 'bolt', 30),
    ('Water', 'expense', 'Bills & Utilities', 'water_drop', 31),
    ('Gas & LPG', 'expense', 'Bills & Utilities', 'local_fire_department', 32),
    ('Mobile & Recharge', 'expense', 'Bills & Utilities', 'smartphone', 33),
    ('Internet & Broadband', 'expense', 'Bills & Utilities', 'wifi', 34),
    ('DTH & Cable', 'expense', 'Bills & Utilities', 'tv', 35),
    -- Transport
    ('Fuel', 'expense', 'Transport', 'local_gas_station', 40),
    ('Public Transport', 'expense', 'Transport', 'directions_bus', 41),
    ('Cab & Auto', 'expense', 'Transport', 'local_taxi', 42),
    ('Vehicle Service & Repair', 'expense', 'Transport', 'car_repair', 43),
    ('Vehicle Loan EMI', 'expense', 'Transport', 'directions_car', 44),
    ('Parking & Tolls', 'expense', 'Transport', 'toll', 45),
    -- Health
    ('Medical & Doctor', 'expense', 'Health', 'medical_services', 50),
    ('Medicines', 'expense', 'Health', 'medication', 51),
    ('Health Insurance', 'expense', 'Health', 'health_and_safety', 52),
    ('Fitness & Gym', 'expense', 'Health', 'fitness_center', 53),
    -- Family
    ('Education & School Fees', 'expense', 'Family', 'school', 60),
    ('Courses & Books', 'expense', 'Family', 'menu_book', 61),
    ('Kids & Baby', 'expense', 'Family', 'child_care', 62),
    ('Pets', 'expense', 'Family', 'pets', 63),
    ('Parents & Family Support', 'expense', 'Family', 'family_restroom', 64),
    -- Lifestyle
    ('Shopping', 'expense', 'Lifestyle', 'shopping_bag', 70),
    ('Clothing', 'expense', 'Lifestyle', 'checkroom', 71),
    ('Electronics & Gadgets', 'expense', 'Lifestyle', 'devices', 72),
    ('Personal Care & Salon', 'expense', 'Lifestyle', 'spa', 73),
    ('Entertainment', 'expense', 'Lifestyle', 'movie', 74),
    ('Subscriptions & OTT', 'expense', 'Lifestyle', 'subscriptions', 75),
    ('Hobbies', 'expense', 'Lifestyle', 'palette', 76),
    ('Travel & Holidays', 'expense', 'Lifestyle', 'flight', 77),
    ('Gifts & Celebrations', 'expense', 'Lifestyle', 'card_giftcard', 78),
    ('Donations & Charity', 'expense', 'Lifestyle', 'volunteer_activism', 79),
    ('Religious & Festivals', 'expense', 'Lifestyle', 'temple_hindu', 80),
    -- Money
    ('Personal Loan EMI', 'expense', 'Loans & Insurance', 'payments', 90),
    ('Credit Card Interest & Fees', 'expense', 'Loans & Insurance', 'credit_card', 91),
    ('Life Insurance', 'expense', 'Loans & Insurance', 'shield', 92),
    ('Vehicle & Home Insurance', 'expense', 'Loans & Insurance', 'security', 93),
    ('Income Tax', 'expense', 'Taxes & Fees', 'receipt_long', 100),
    ('Property & Other Taxes', 'expense', 'Taxes & Fees', 'gavel', 101),
    ('Bank Charges', 'expense', 'Taxes & Fees', 'account_balance_wallet', 102),
    ('Cash Withdrawal', 'expense', 'Other', 'atm', 110),
    ('Miscellaneous', 'expense', 'Other', 'more_horiz', 111),
    -- Income
    ('Salary', 'income', 'Work', 'work', 200),
    ('Bonus', 'income', 'Work', 'star', 201),
    ('Business Income', 'income', 'Work', 'storefront', 202),
    ('Freelance & Side Income', 'income', 'Work', 'laptop', 203),
    ('Interest Income', 'income', 'Investments', 'savings', 210),
    ('Dividends', 'income', 'Investments', 'pie_chart', 211),
    ('Capital Gains', 'income', 'Investments', 'trending_up', 212),
    ('Rental Income', 'income', 'Investments', 'house', 213),
    ('Refunds & Cashback', 'income', 'Other income', 'undo', 220),
    ('Gifts Received', 'income', 'Other income', 'redeem', 221),
    ('Tax Refund', 'income', 'Other income', 'request_quote', 222),
    ('Other Income', 'income', 'Other income', 'add_circle_outline', 223)
  ) AS d(name, kind, grp, icon, ord)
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
