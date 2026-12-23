-- One-time update: listing deposit + lease term on the public listings page.
-- Run once in Supabase: Dashboard -> SQL Editor -> New query -> paste -> Run.
-- Safe to run more than once.

-- 1) New listing fields on the sites table
alter table public.sites
  add column if not exists list_deposit numeric,
  add column if not exists list_lease_term text default '12+ months';

-- 2) Add them to the public_listings view as "deposit" and "lease_term",
--    keeping the view's existing columns, filters, options and grants.
do $$
declare
  d    text;
  pfx  text;
  opts text;
begin
  d := pg_get_viewdef('public.public_listings'::regclass, true);
  if position('list_deposit' in d) > 0 then
    raise notice 'public_listings already has the new columns; nothing to do.';
    return;
  end if;
  d := rtrim(rtrim(d), ';');
  -- reuse whatever table name/alias the view uses for list_beds (e.g. "sites.")
  pfx := coalesce(substring(d from '([A-Za-z_][A-Za-z0-9_]*\.)list_beds'), '');
  -- insert the two new columns just before the first FROM
  d := regexp_replace(d, '(\s+FROM\s)',
         ', ' || pfx || 'list_deposit AS deposit, ' || pfx || 'list_lease_term AS lease_term\1', 'i');
  select array_to_string(reloptions, ', ') into opts
    from pg_class where oid = 'public.public_listings'::regclass;
  execute 'create or replace view public.public_listings'
          || case when opts is not null then ' with (' || opts || ')' else '' end
          || ' as ' || d;
end $$;

-- 3) Tell the API to pick up the new columns right away
notify pgrst, 'reload schema';
