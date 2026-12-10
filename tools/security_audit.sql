-- Read-only security audit of the public schema. Changes nothing.
-- Safe to run in the Supabase SQL Editor on the hosted project, and by
-- tools/security_audit_local.sh on a throwaway database.
-- ONE result table (the SQL Editor only shows the last result, so everything
-- is combined). Rows appear only when something needs a look, except check 10,
-- which is an inventory of what signed-in users may change directly.
-- Checks: 1 RLS off, 2 no policy, 3 anon access, 4 wide policy, 5 unchecked
-- write, 6 definer view, 7 definer without search_path, 8 callable definer
-- functions (review), 9 private schema, 10 inventory, 11 extra privileges.


select * from (
(select '1 NO RLS' as check, c.relname as object, 'RLS is off' as detail
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r','p') and not c.relrowsecurity)
  union all
(select '2 NO POLICY' as check, c.relname as object, 'RLS on, zero policies' as detail
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r','p') and c.relrowsecurity
  and not exists (select 1 from pg_policy p where p.polrelid = c.oid))
  union all
(select '3 ANON ACCESS' as check, table_name as object,
       string_agg(privilege_type, ', ' order by privilege_type) as detail
from information_schema.role_table_grants
where table_schema = 'public' and grantee = 'anon'
group by table_name)
  union all
(select '3 ANON FUNCTION' as check, p.proname as object, 'anon can execute' as detail
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.prokind = 'f'
  and has_function_privilege('anon', p.oid, 'execute'))
  union all
(select '4 WIDE POLICY' as check, tablename || '.' || policyname as object,
       cmd || ' for ' || array_to_string(roles, ',') ||
       ' using=' || coalesce(qual, 'none') ||
       ' check=' || coalesce(with_check, 'none') as detail
from pg_policies
where schemaname = 'public'
  and (
    'public' = any (roles) or 'anon' = any (roles)
    or coalesce(qual, '') in ('true', '(true)')
    or coalesce(with_check, '') in ('true', '(true)')
  ))
  union all
(select '5 UNCHECKED WRITE' as check, tablename || '.' || policyname as object, cmd as detail
from pg_policies
where schemaname = 'public'
  and ((cmd in ('INSERT') and with_check is null)
    or (cmd in ('UPDATE','DELETE') and qual is null)
    or (cmd = 'ALL' and qual is null and with_check is null)))
  union all
(select '6 DEFINER VIEW' as check, c.relname as object,
       'view runs with its owner''s rights (no security_invoker)' as detail
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind = 'v'
  and not coalesce((select option_value = 'true'
                    from pg_options_to_table(c.reloptions)
                    where option_name = 'security_invoker'), false))
  union all
(select '7 DEFINER NO SEARCH_PATH' as check, n.nspname || '.' || p.proname as object,
       'security definer without SET search_path' as detail
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname in ('public', 'private') and p.prosecdef
  and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%'))
  union all
(select '8 DEFINER CALLABLE' as check, n.nspname || '.' || p.proname as object,
       'authenticated can execute a security definer function' as detail
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prosecdef
  and has_function_privilege('authenticated', p.oid, 'execute'))
  union all
(select '9 PRIVATE SCHEMA' as check, 'private' as object,
       'authenticated/anon has USAGE on schema private' as detail
where has_schema_privilege('anon', 'private', 'usage')
   or has_schema_privilege('authenticated', 'private', 'usage'))
  union all
(select '10 WRITE GRANTS' as check, table_name as object,
       string_agg(distinct privilege_type, ', ' order by privilege_type) as detail
from information_schema.role_table_grants
where table_schema = 'public' and grantee = 'authenticated'
  and privilege_type in ('INSERT','UPDATE','DELETE','TRUNCATE')
group by table_name)
  union all
(select '11 TRUNCATE/TRIGGER/REFERENCES' as check, table_name as object, privilege_type as detail
from information_schema.role_table_grants
where table_schema = 'public' and grantee in ('authenticated','anon')
  and privilege_type in ('TRUNCATE','TRIGGER','REFERENCES'))
) as audit
order by 1, 2;
