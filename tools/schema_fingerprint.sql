-- Read-only. Lists everything that decides how the app's database behaves
-- and who may do what: tables and their columns, row security and policies,
-- every permission (table, column, function, schema), functions, triggers,
-- and default privileges, for the app's own schemas (public, private) plus
-- the triggers on auth.users.
--
-- Run it on two projects and compare: if the outputs are identical, the two
-- databases have the same structure and the same security. Used by
-- tools/copy_project.sh; safe to run in the Supabase SQL Editor too.
-- Names only, never data. Owners and grantors are left out on purpose:
-- they differ between projects without changing who can do what.

with app_schemas(nspname) as (values ('public'), ('private')),
items(section, object, detail) as (
  -- Tables, row security
  select 'table', n.nspname || '.' || c.relname,
         'kind=' || c.relkind::text || ' rls=' || c.relrowsecurity || ' force=' || c.relforcerowsecurity
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in (select nspname from app_schemas) and c.relkind in ('r','p','v','m','S')

  union all
  -- Columns
  select 'column', n.nspname || '.' || c.relname || '.' || a.attname,
         format_type(a.atttypid, a.atttypmod)
         || case when a.attnotnull then ' not null' else '' end
         || coalesce(' default ' || pg_get_expr(d.adbin, d.adrelid), '')
         || case when a.attgenerated <> '' then ' generated' else '' end
  from pg_attribute a
  join pg_class c on c.oid = a.attrelid
  join pg_namespace n on n.oid = c.relnamespace
  left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
  where n.nspname in (select nspname from app_schemas) and c.relkind in ('r','p','v','m')
    and a.attnum > 0 and not a.attisdropped

  union all
  -- Constraints and indexes
  select 'constraint', n.nspname || '.' || c.relname || '.' || k.conname,
         pg_get_constraintdef(k.oid)
  from pg_constraint k
  join pg_class c on c.oid = k.conrelid
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in (select nspname from app_schemas)

  union all
  select 'index', n.nspname || '.' || i.relname, pg_get_indexdef(i.oid)
  from pg_index x
  join pg_class i on i.oid = x.indexrelid
  join pg_namespace n on n.oid = i.relnamespace
  where n.nspname in (select nspname from app_schemas)

  union all
  -- Table, view and sequence permissions
  select 'grant', n.nspname || '.' || c.relname,
         coalesce(nullif(r.rolname, ''), 'PUBLIC') || ' ' || e.privilege_type
         || case when e.is_grantable then ' (grantable)' else '' end
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  cross join lateral aclexplode(coalesce(c.relacl, acldefault(
    (case when c.relkind = 'S' then 's' else 'r' end)::"char", c.relowner))) e
  left join pg_roles r on r.oid = e.grantee
  where n.nspname in (select nspname from app_schemas) and c.relkind in ('r','p','v','m','S')
    and e.grantee <> c.relowner

  union all
  -- Column permissions
  select 'column grant', n.nspname || '.' || c.relname || '.' || a.attname,
         coalesce(nullif(r.rolname, ''), 'PUBLIC') || ' ' || e.privilege_type
  from pg_attribute a
  join pg_class c on c.oid = a.attrelid
  join pg_namespace n on n.oid = c.relnamespace
  cross join lateral aclexplode(a.attacl) e
  left join pg_roles r on r.oid = e.grantee
  where n.nspname in (select nspname from app_schemas) and a.attacl is not null

  union all
  -- Row security policies
  select 'policy', p.schemaname || '.' || p.tablename || '.' || p.policyname,
         p.permissive || ' ' || p.cmd || ' to ' || array_to_string(p.roles, ',')
         || ' using ' || coalesce(p.qual, '-') || ' check ' || coalesce(p.with_check, '-')
  from pg_policies p
  where p.schemaname in (select nspname from app_schemas)

  union all
  -- Functions: what they do and how they run
  select 'function', n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')',
         'definer=' || p.prosecdef || ' config=' || coalesce(array_to_string(p.proconfig, ';'), '-')
         || ' body=' || md5(p.prosrc)
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in (select nspname from app_schemas)

  union all
  -- Function permissions
  select 'function grant',
         n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')',
         coalesce(nullif(r.rolname, ''), 'PUBLIC') || ' ' || e.privilege_type
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  cross join lateral aclexplode(coalesce(p.proacl, acldefault('f'::"char", p.proowner))) e
  left join pg_roles r on r.oid = e.grantee
  where n.nspname in (select nspname from app_schemas) and e.grantee <> p.proowner

  union all
  -- Schema permissions
  select 'schema grant', n.nspname,
         coalesce(nullif(r.rolname, ''), 'PUBLIC') || ' ' || e.privilege_type
  from pg_namespace n
  cross join lateral aclexplode(coalesce(n.nspacl, acldefault('n'::"char", n.nspowner))) e
  left join pg_roles r on r.oid = e.grantee
  where n.nspname in (select nspname from app_schemas) and e.grantee <> n.nspowner

  union all
  -- Triggers, including the two on auth.users
  select 'trigger', n.nspname || '.' || c.relname || '.' || t.tgname,
         pg_get_triggerdef(t.oid) || ' enabled=' || t.tgenabled::text
  from pg_trigger t
  join pg_class c on c.oid = t.tgrelid
  join pg_namespace n on n.oid = c.relnamespace
  where not t.tgisinternal
    and (n.nspname in (select nspname from app_schemas)
         or (n.nspname = 'auth' and c.relname = 'users'))

  union all
  -- Default privileges for tables and functions created later
  select 'default privilege',
         coalesce(n.nspname, '(all schemas)') || ' ' || r.rolname || ' ' || d.defaclobjtype::text,
         coalesce(nullif(g.rolname, ''), 'PUBLIC') || ' ' || e.privilege_type
  from pg_default_acl d
  join pg_roles r on r.oid = d.defaclrole
  left join pg_namespace n on n.oid = d.defaclnamespace
  cross join lateral aclexplode(d.defaclacl) e
  left join pg_roles g on g.oid = e.grantee
  where r.rolname = 'postgres'
    and (n.nspname is null or n.nspname in (select nspname from app_schemas))
)
select section, object, detail
from items
order by section, object, detail;
