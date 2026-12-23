-- ════════════════════════════════════════════════════════════════════════════
-- LOCK DOWN: only the owner account can read or change data.
--
-- BEFORE RUNNING:
--   1. Supabase → Authentication → Users → "Add user" → "Create new user":
--      your email + a strong password, tick "Auto Confirm User".
--   2. Sign in to the dashboard (index.html) with that email + password
--      and check your properties load.
--   3. Replace OWNER_EMAIL_HERE below (one place) with that same email.
--   4. Supabase → SQL Editor → New query → paste this whole file → Run.
--
-- If the email doesn't match an account, the script stops and changes nothing.
-- Safe to run again (e.g. after adding a table).
--
-- After running, the public website (anon key) can only:
--   • read listing info through the public_listings view
--   • read basic property info apply/inquiry/pay pages show (name, address,
--     type, status; plus tenant first name + rent for the pay portal)
--   • submit waitlist / showing / application forms (insert only, no reading)
--   • log a tenant-portal payment (insert only, no reading)
--   • view listing photos (public bucket)
-- Everything else (tenant contact info, payments, loans, bills, notices,
-- screenings, documents) needs the owner login.
-- ════════════════════════════════════════════════════════════════════════════

begin;

-- 0) Listing deposit / lease columns (same as 2026-12-listing-deposit-lease.sql;
--    harmless if already added) so the grants below can reference them.
alter table public.sites
  add column if not exists list_deposit numeric,
  add column if not exists list_lease_term text default '12+ months';

-- 1) Owner list + helper
create table if not exists public.app_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

do $$
declare owner_email text := 'OWNER_EMAIL_HERE';
begin
  insert into public.app_admins(user_id)
  select id from auth.users where lower(email) = lower(owner_email)
  on conflict do nothing;
  if not exists (select 1 from public.app_admins) then
    raise exception 'No Supabase Auth user found for "%". Create the user first (Authentication → Users), put the exact email in this script, and run again. Nothing was changed.', owner_email;
  end if;
end $$;

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.app_admins where user_id = auth.uid());
$$;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to anon, authenticated;

-- 2) Every table in the public schema: RLS on, old policies removed,
--    owner gets full access, the public role gets nothing (yet).
do $$
declare t record; p record;
begin
  for t in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I enable row level security', t.tablename);
    for p in select policyname from pg_policies
             where schemaname = 'public' and tablename = t.tablename loop
      execute format('drop policy %I on public.%I', p.policyname, t.tablename);
    end loop;
    execute format('revoke all on public.%I from anon', t.tablename);
    execute format(
      'create policy owner_all on public.%I for all to authenticated using (public.is_admin()) with check (public.is_admin())',
      t.tablename);
  end loop;
end $$;

-- Nobody but the owner sees the owner list
revoke all on public.app_admins from anon, authenticated;
grant select on public.app_admins to authenticated;

-- 3) Public website access (anon key)

-- sites: rows are readable, but only these columns. Tenant email/phone/notes,
-- loans, deposits held, taxes, parcel info, notes, documents stay private.
create policy public_read on public.sites for select to anon using (true);
grant select (
  id, name, nickname, addr, type, state, status, sort_order,
  tenant, rent,                                   -- pay portal
  listed, listing_desc, photos,                   -- listings
  list_beds, list_baths, list_sqft, list_features, list_deposit, list_lease_term
) on public.sites to anon;

-- waitlist: listings / apply / inquiry forms can submit, not read
create policy public_submit on public.waitlist for insert to anon with check (true);
grant insert on public.waitlist to anon;

-- payments: tenant pay portal can log a payment, not read any
create policy portal_log on public.payments for insert to anon
  with check (source = 'tenant-portal');
grant insert on public.payments to anon;

-- sequences used by those inserts
grant usage, select on all sequences in schema public to anon;

-- views: only public_listings stays public
do $$
declare v record;
begin
  for v in select viewname from pg_views where schemaname = 'public' loop
    execute format('revoke all on public.%I from anon', v.viewname);
  end loop;
end $$;
grant select on public.public_listings to anon;

-- 4) File storage
--    Document buckets become private (the dashboard uses signed links, which
--    keep working for the owner). listing-photos stays public for the site.
update storage.buckets set public = false
 where id in ('lease-templates', 'loan-documents', 'property-documents');
update storage.buckets set public = true where id = 'listing-photos';

do $$
declare p record;
begin
  for p in select policyname from pg_policies
           where schemaname = 'storage' and tablename = 'objects' loop
    execute format('drop policy %I on storage.objects', p.policyname);
  end loop;
end $$;

create policy owner_files on storage.objects for all to authenticated
  using (bucket_id in ('lease-templates','loan-documents','property-documents','listing-photos') and public.is_admin())
  with check (bucket_id in ('lease-templates','loan-documents','property-documents','listing-photos') and public.is_admin());

commit;

notify pgrst, 'reload schema';

-- ── To undo in an emergency (re-opens everything to the public key) ─────────
-- do $$ declare t record; begin
--   for t in select tablename from pg_tables where schemaname='public' loop
--     execute format('create policy emergency_open on public.%I for all to anon, authenticated using (true) with check (true)', t.tablename);
--     execute format('grant all on public.%I to anon', t.tablename);
--   end loop; end $$;
