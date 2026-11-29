-- December To Remember with BB — Supabase setup
-- Run this entire file once in Supabase Dashboard > SQL Editor.
-- It creates a private shared calendar for exactly the accounts you add to calendar_members.

create extension if not exists pgcrypto;
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated;

-- Only the two user IDs you add to this table will be calendar members.
create table if not exists public.calendar_members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'Calendar member',
  created_at timestamptz not null default now()
);

-- One shared record for each December day.
create table if not exists public.advent_days (
  day smallint primary key check (day between 1 and 24),
  title text not null default '',
  message text not null default '',
  customized boolean not null default false,
  music_url text not null default '',
  video_url text not null default '',
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

-- Keep this migration compatible if the table already exists from an earlier setup.
alter table public.advent_days add column if not exists customized boolean not null default false;

-- Multiple photos can be attached to one day.
create table if not exists public.advent_photos (
  id uuid primary key default gen_random_uuid(),
  day smallint not null references public.advent_days(day) on delete cascade,
  storage_path text not null unique,
  uploaded_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.advent_photos add column if not exists caption text not null default '';

create index if not exists advent_photos_day_created_idx
  on public.advent_photos(day, created_at);

-- This SECURITY DEFINER helper can safely check the membership table without
-- causing RLS recursion. Its search_path is pinned to the empty string and
-- every referenced object is schema-qualified.
create or replace function private.is_calendar_member()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.calendar_members as cm
    where cm.user_id = (select auth.uid())
  );
$$;

revoke all on function private.is_calendar_member() from public, anon;
grant execute on function private.is_calendar_member() to authenticated;

-- Enable RLS and set explicit table grants.
alter table public.calendar_members enable row level security;
alter table public.advent_days enable row level security;
alter table public.advent_photos enable row level security;

revoke all on table public.calendar_members from anon, authenticated;
revoke all on table public.advent_days from anon, authenticated;
revoke all on table public.advent_photos from anon, authenticated;

grant select on table public.calendar_members to authenticated;
grant select, update on table public.advent_days to authenticated;
grant select, insert, delete on table public.advent_photos to authenticated;
-- Members may edit only the caption column on an existing photo row.
grant update (caption) on table public.advent_photos to authenticated;

-- Remove old copies of these policies so this script can be re-run safely.
drop policy if exists "Members can read their own membership row" on public.calendar_members;
drop policy if exists "Calendar members can read days" on public.advent_days;
drop policy if exists "Calendar members can update days" on public.advent_days;
drop policy if exists "Calendar members can read photos" on public.advent_photos;
drop policy if exists "Calendar members can add photos as themselves" on public.advent_photos;
drop policy if exists "Calendar members can delete photos" on public.advent_photos;
drop policy if exists "Calendar members can update photo captions" on public.advent_photos;

create policy "Members can read their own membership row"
on public.calendar_members for select to authenticated
using (user_id = (select auth.uid()));

create policy "Calendar members can read days"
on public.advent_days for select to authenticated
using ((select private.is_calendar_member()));

create policy "Calendar members can update days"
on public.advent_days for update to authenticated
using ((select private.is_calendar_member()))
with check ((select private.is_calendar_member()));

create policy "Calendar members can read photos"
on public.advent_photos for select to authenticated
using ((select private.is_calendar_member()));

create policy "Calendar members can add photos as themselves"
on public.advent_photos for insert to authenticated
with check (
  (select private.is_calendar_member())
  and uploaded_by = (select auth.uid())
);

create policy "Calendar members can delete photos"
on public.advent_photos for delete to authenticated
using ((select private.is_calendar_member()));

create policy "Calendar members can update photo captions"
on public.advent_photos for update to authenticated
using ((select private.is_calendar_member()))
with check ((select private.is_calendar_member()));

-- Pre-create all 24 rows. The website supplies its starter text when a field is blank.
insert into public.advent_days(day)
select generate_series(1, 24)::smallint
on conflict (day) do nothing;

-- Private photo bucket: only approved members may read, upload, or delete.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'advent-photos',
  'advent-photos',
  false,
  10485760,
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif']::text[]
)
on conflict (id) do update set
  name = excluded.name,
  public = false,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Approved calendar members can view advent photos" on storage.objects;
drop policy if exists "Approved calendar members can upload advent photos" on storage.objects;
drop policy if exists "Approved calendar members can delete advent photos" on storage.objects;

create policy "Approved calendar members can view advent photos"
on storage.objects for select to authenticated
using (
  bucket_id = 'advent-photos'
  and (select private.is_calendar_member())
);

create policy "Approved calendar members can upload advent photos"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'advent-photos'
  and (select private.is_calendar_member())
);

create policy "Approved calendar members can delete advent photos"
on storage.objects for delete to authenticated
using (
  bucket_id = 'advent-photos'
  and (select private.is_calendar_member())
);

-- Enable Postgres Changes for shared live updates (safe to re-run).
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = 'advent_days'
    ) then
      execute 'alter publication supabase_realtime add table public.advent_days';
    end if;
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = 'advent_photos'
    ) then
      execute 'alter publication supabase_realtime add table public.advent_photos';
    end if;
  end if;
end $$;

-- IMPORTANT: After both people create accounts and confirm their email addresses,
-- add their Auth user IDs to calendar_members. Example (replace both UUIDs):
-- insert into public.calendar_members (user_id, display_name) values
--   ('YOUR-AUTH-USER-UUID', 'Ellie'),
--   ('BB-AUTH-USER-UUID', 'BB')
-- on conflict (user_id) do update set display_name = excluded.display_name;
