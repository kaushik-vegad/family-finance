-- Read-only security audit of the public schema. Changes nothing.
-- Safe to run in the Supabase SQL Editor on the hosted project, and by
-- tools/security_audit_local.sh on a throwaway database.
-- Each section prints rows ONLY when something needs a look, except the
-- sections marked (inventory).

-- 1. Tables without row level security (should be none) -------------------
select '1 NO RLS' as check, c.relname as object, 'RLS is off' as detail
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r','p') and not c.relrowsecurity
order by 2;

-- 2. RLS on but no policy at all (nobody can read or write) -----------------
select '2 NO POLICY' as check, c.relname as object, 'RLS on, zero policies' as detail
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r','p') and c.relrowsecurity
  and not exists (select 1 from pg_policy p where p.polrelid = c.oid)
order by 2;

-- 3. Anything the signed-out (anon) role can touch --------------------------
select '3 ANON ACCESS' as check, table_name as object,
       string_agg(privilege_type, ', ' order by privilege_type) as detail
from information_schema.role_table_grants
where table_schema = 'public' and grantee = 'anon'
group by table_name
order by 2;

select '3 ANON FUNCTION' as check, p.proname as object, 'anon can execute' as detail
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.prokind = 'f'
  and has_function_privilege('anon', p.oid, 'execute')
order by 2;

-- 4. Policies that apply to everyone, or that always allow ------------------
select '4 WIDE POLICY' as check, tablename || '.' || policyname as object,
       cmd || ' for ' || array_to_string(roles, ',') ||
       ' using=' || coalesce(qual, 'none') ||
       ' check=' || coalesce(with_check, 'none') as detail
from pg_policies
where schemaname = 'public'
  and (
    'public' = any (roles) or 'anon' = any (roles)
    or coalesce(qual, '') in ('true', '(true)')
    or coalesce(with_check, '') in ('true', '(true)')
  )
order by 2;

-- 5. Write policies with no condition at all -------------------------------
select '5 UNCHECKED WRITE' as check, tablename || '.' || policyname as object, cmd as detail
from pg_policies
where schemaname = 'public'
  and ((cmd in ('INSERT') and with_check is null)
    or (cmd in ('UPDATE','DELETE') and qual is null)
    or (cmd = 'ALL' and qual is null and with_check is null))
order by 2;

-- 6. Views that bypass the caller's permissions ----------------------------
select '6 DEFINER VIEW' as check, c.relname as object,
       'view runs with its owner''s rights (no security_invoker)' as detail
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind = 'v'
  and not coalesce((select option_value = 'true'
                    from pg_options_to_table(c.reloptions)
                    where option_name = 'security_invoker'), false)
order by 2;

-- 7. SECURITY DEFINER functions without a fixed search_path ------------------
select '7 DEFINER NO SEARCH_PATH' as check, n.nspname || '.' || p.proname as object,
       'security definer without SET search_path' as detail
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname in ('public', 'private') and p.prosecdef
  and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%')
order by 2;

-- 8. SECURITY DEFINER functions that anyone signed in can call (review) ------
select '8 DEFINER CALLABLE' as check, n.nspname || '.' || p.proname as object,
       'authenticated can execute a security definer function' as detail
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prosecdef
  and has_function_privilege('authenticated', p.oid, 'execute')
order by 2;

-- 9. Private schema reachable from the API? --------------------------------
select '9 PRIVATE SCHEMA' as check, 'private' as object,
       'authenticated/anon has USAGE on schema private' as detail
where has_schema_privilege('anon', 'private', 'usage')
   or has_schema_privilege('authenticated', 'private', 'usage');

-- 10. (inventory) What signed-in users can change directly -------------------
select '10 WRITE GRANTS' as check, table_name as object,
       string_agg(distinct privilege_type, ', ' order by privilege_type) as detail
from information_schema.role_table_grants
where table_schema = 'public' and grantee = 'authenticated'
  and privilege_type in ('INSERT','UPDATE','DELETE','TRUNCATE')
group by table_name
order by 2;

-- 11. Dangerous table privileges for signed-in users -------------------------
select '11 TRUNCATE/TRIGGER/REFERENCES' as check, table_name as object, privilege_type as detail
from information_schema.role_table_grants
where table_schema = 'public' and grantee in ('authenticated','anon')
  and privilege_type in ('TRUNCATE','TRIGGER','REFERENCES')
order by 2, 3;
