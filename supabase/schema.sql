-- ============================================================================
-- ModSync - Supabase schema for Phase 9 v1.5.0 (ZeroTier-first LAN hosting with
-- optional Network ID sharing in the existing note field, on top of the
-- optional app_config `bore_relays` fallback list, Phase 6's pure Dart bore
-- hosting, Android foreground service, Required Mods metadata mc_version /
-- loader / required_mods, Phase 5 lan_sessions table/RLS/Realtime, Phase 4
-- users_profile trigger, invite_code hardening + backfill + generator,
-- history-cleanup delete policy and everything from Phases 2-3).
-- NON-DESTRUCTIVE + IDEMPOTENT: safe to run on a fresh project or on top of
-- an existing Phase 2/3/4/5 database. The public user table is always
-- `public.users_profile` (there is no separate profiles table).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0) Clean slate (DISABLED: non-destructive migration; keep existing data).
--    Uncomment only if you really want to wipe all ModSync tables.
-- ---------------------------------------------------------------------------
-- drop table if exists
--   public.lan_sessions,
--   public.mod_recipients,
--   public.mod_transfers,
--   public.group_members,
--   public.groups,
--   public.users_profile,
--   public.app_config
-- cascade;

-- ---------------------------------------------------------------------------
-- 1) Tables
-- ---------------------------------------------------------------------------

-- key/value server settings. Row key = 'invite_code' holds the code required
-- to sign up.
create table if not exists public.app_config (
  key text primary key,
  value text not null,
  created_at timestamptz not null default now()
);

-- Public profile of every auth user. `username` is what friends type to send
-- a mod, add a group member, etc. The auth email is
-- `<username>@modsync.local`; the password is `<pin>_modsync`.
create table if not exists public.users_profile (
  id uuid primary key references auth.users (id) on delete cascade,
  username text not null unique,
  created_at timestamptz not null default now()
);
create unique index if not exists users_profile_username_lower_idx
  on public.users_profile (lower(username));

-- Phase 4: Auth trigger that creates the public profile row automatically for
-- every new auth user. Auth emails are `<username>@modsync.local`, so the
-- username is the local part before `@`. `on conflict (id) do nothing` makes
-- it safe when the app also inserts the row after signUp.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.users_profile (id, username)
  values (new.id, split_part(new.email, '@', 1))
  on conflict (id) do nothing;
  return new;
end;
$$;

revoke all on function public.handle_new_user() from public, anon, authenticated;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Backfill profiles for auth users created before the trigger existed. Existing
-- rows are kept; any unique-name collision is skipped silently.
insert into public.users_profile (id, username)
select u.id, split_part(u.email, '@', 1)
from auth.users u
where u.email is not null
  and split_part(u.email, '@', 1) <> ''
on conflict do nothing;

-- A group of friends sharing mods. `invite_code` is a short 5-character code.
create table if not exists public.groups (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  invite_code text not null unique,
  created_by uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now()
);

-- Membership of users in groups.
create table if not exists public.group_members (
  group_id uuid not null references public.groups (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (group_id, user_id)
);

-- One shared mod file. `group_id` is null when the mod was sent to a single
-- username (then there is exactly one `mod_recipients` row). `storage_path` is
-- `<transfer id>/<file name>` inside the private `mods` bucket.
create table if not exists public.mod_transfers (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references auth.users (id) on delete cascade,
  group_id uuid references public.groups (id) on delete set null,
  file_name text not null,
  file_size bigint,
  loader text not null,
  mc_version text not null,
  storage_path text not null,
  storage_deleted boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists mod_transfers_group_id_idx
  on public.mod_transfers (group_id, created_at desc);
create index if not exists mod_transfers_sender_id_idx
  on public.mod_transfers (sender_id);

-- One row per recipient of a transfer (never the sender).
-- status: 'pending' -> 'accepted' | 'rejected'.
create table if not exists public.mod_recipients (
  id uuid primary key default gen_random_uuid(),
  transfer_id uuid not null references public.mod_transfers (id) on delete cascade,
  recipient_id uuid not null references auth.users (id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending', 'accepted', 'rejected')),
  responded_at timestamptz,
  created_at timestamptz not null default now(),
  unique (transfer_id, recipient_id)
);
create index if not exists mod_recipients_recipient_status_idx
  on public.mod_recipients (recipient_id, status);
create index if not exists mod_recipients_transfer_id_idx
  on public.mod_recipients (transfer_id);

-- Phase 5/6: LAN Session Sharing. One live session per group (group_id is both
-- PK and FK, so deleting a group removes its session automatically). `address`
-- is a public host:port such as `bore.pub:34812` or a manual playit.gg /
-- Tailscale / ZeroTier address; `note` is an optional modpack / Minecraft
-- version hint (ZeroTier Network IDs are shared as a `ZT:<16-hex>` prefix).
-- `mc_version`, `loader` and `required_mods` (jsonb array of .jar names) let
-- friends compare their local profile before joining.
create table if not exists public.lan_sessions (
  group_id uuid primary key references public.groups (id) on delete cascade,
  host_id uuid not null references auth.users (id) on delete cascade,
  address text not null,
  note text,
  is_active boolean not null default true,
  updated_at timestamptz not null default now(),
  mc_version text,
  loader text,
  required_mods jsonb not null default '[]'::jsonb
);

-- Phase 6: extend existing lan_sessions tables in place (safe + non-destructive).
alter table public.lan_sessions
  add column if not exists mc_version text;
alter table public.lan_sessions
  add column if not exists loader text;
alter table public.lan_sessions
  add column if not exists required_mods jsonb not null default '[]'::jsonb;

-- Required mods must always be a JSON array. Added idempotently by name so a
-- fresh table (which may already have it inline) and older tables both work.
do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'public.lan_sessions'::regclass
      and conname = 'lan_sessions_required_mods_is_array'
  ) then
    alter table public.lan_sessions
      add constraint lan_sessions_required_mods_is_array
      check (jsonb_typeof(required_mods) = 'array');
  end if;
end $$;

-- Safety net for tables created by an earlier version of this schema.
alter table public.users_profile
  add column if not exists created_at timestamptz not null default now();
alter table public.groups
  add column if not exists created_at timestamptz not null default now();
-- Phase 4: invite_code may be missing on older databases. Added nullable first
-- so existing rows stay valid, then backfilled + constrained below.
alter table public.groups
  add column if not exists invite_code text;
alter table public.group_members
  add column if not exists created_at timestamptz not null default now();
alter table public.mod_transfers
  add column if not exists file_size bigint;
alter table public.mod_transfers
  add column if not exists storage_deleted boolean not null default false;
alter table public.mod_transfers
  add column if not exists created_at timestamptz not null default now();
alter table public.mod_recipients
  add column if not exists responded_at timestamptz;
alter table public.mod_recipients
  add column if not exists created_at timestamptz not null default now();

-- ---------------------------------------------------------------------------
-- 1b) Phase 4: group invite_code generator, backfill + unique constraint
-- ---------------------------------------------------------------------------
-- Short uppercase codes from an unambiguous alphabet (no 0/O/1/I/L), same as
-- the app's `generateInviteCode()` in lib/utils/ids.dart.
create or replace function public.generate_group_invite_code()
returns text
language plpgsql
volatile
set search_path = public
as $$
declare
  v_alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_code text;
  v_attempt integer := 0;
begin
  loop
    v_attempt := v_attempt + 1;
    select string_agg(
             substr(v_alphabet, 1 + floor(random() * length(v_alphabet))::int, 1),
             ''
           )
      into v_code
    from generate_series(1, 5);
    exit when not exists (
      select 1 from public.groups where invite_code = v_code
    );
    if v_attempt >= 50 then
      -- Practically unreachable fallback: still short (8 chars) + uppercase.
      v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
      exit;
    end if;
  end loop;
  return v_code;
end;
$$;

-- BEFORE INSERT trigger: fills a missing code automatically and normalizes
-- supplied codes to trimmed uppercase. The app supplies its own code on
-- createGroup; this keeps raw SQL inserts working too.
create or replace function public.set_group_invite_code()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.invite_code is null or btrim(new.invite_code) = '' then
    new.invite_code := public.generate_group_invite_code();
  else
    new.invite_code := upper(btrim(new.invite_code));
  end if;
  return new;
end;
$$;

drop trigger if exists groups_set_invite_code on public.groups;
create trigger groups_set_invite_code
  before insert on public.groups
  for each row execute function public.set_group_invite_code();

revoke all on function public.generate_group_invite_code() from public, anon, authenticated;
revoke all on function public.set_group_invite_code() from public, anon, authenticated;

-- Nullable-safe backfill: every existing group without a code gets a fresh,
-- unique 5-character uppercase code. Runs only when such rows exist.
do $$
declare
  v_group record;
begin
  for v_group in
    select id from public.groups
    where invite_code is null or btrim(invite_code) = ''
  loop
    update public.groups
    set invite_code = public.generate_group_invite_code()
    where id = v_group.id;
  end loop;
end $$;

-- Add the unique constraint idempotently (fresh tables already have it from
-- `create table`), then mark the column NOT NULL once every row is backfilled.
do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'public.groups'::regclass
      and conname = 'groups_invite_code_key'
  ) then
    alter table public.groups
      add constraint groups_invite_code_key unique (invite_code);
  end if;

  if not exists (select 1 from public.groups where invite_code is null) then
    alter table public.groups alter column invite_code set not null;
  end if;
end $$;

-- Default server invite code. CHANGE IT after running this script!
-- SECURITY NOTE - rotate `app_config.invite_code` whenever it leaks or after a
-- batch of sign-ups; deleting the old row/value stops new sign-ups with it:
--   update public.app_config set value = 'YOUR-NEW-CODE' where key = 'invite_code';
-- Existing accounts keep signing in; only Sign Up compares against this row.
--
-- Phase 3/4 update-checker settings are seeded alongside it. `on conflict (key)
-- do nothing` keeps any value you already changed (invite code, URLs, notes).
-- Release assets are expected to be named exactly like the URLs below.
insert into public.app_config (key, value)
values
  ('invite_code', 'MODSYNC'),
  ('latest_version', '1.5.0'),
  ('update_notes', 'Phase 9: ZeroTier is now the primary LAN hosting method across Android and Windows (Wi-Fi and 4G, all Minecraft Java versions), with optional Network ID sharing/persistence, local port test + Windows firewall helper, optional client-side mod hints with one-tap Ignore Optional, and bore relay/custom relay and manual playit.gg / Tailscale fallbacks under Alternative Methods.'),
  ('update_url_android_arm64',
   'https://github.com/toyotapois/modsync/releases/latest/download/app-arm64-v8a-release.apk'),
  ('update_url_android_armv7',
   'https://github.com/toyotapois/modsync/releases/latest/download/app-armeabi-v7a-release.apk'),
  ('update_url_windows',
   'https://github.com/toyotapois/modsync/releases/latest/download/modsync-windows-x64.zip')
on conflict (key) do nothing;

-- Phase 7 (v1.3.1, kept in v1.5.0): optional bore relay fallback list. Comma- or
-- newline-separated `host:port` endpoints tried in order after the user's
-- custom relay (if any) and before the built-in bore.pub:7835 default. Invalid
-- entries are skipped by the app; the row is optional and idempotent.
insert into public.app_config (key, value)
values ('bore_relays', 'bore.pub:7835')
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------
-- 2) Helper functions (SECURITY DEFINER so RLS policies never recurse)
-- ---------------------------------------------------------------------------
create or replace function public.is_group_member(gid uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.group_members gm
    where gm.group_id = gid
      and gm.user_id = auth.uid()
  );
$$;

create or replace function public.is_group_owner(gid uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.groups g
    where g.id = gid
      and g.created_by = auth.uid()
  );
$$;

create or replace function public.is_transfer_sender(tid uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.mod_transfers t
    where t.id = tid
      and t.sender_id = auth.uid()
  );
$$;

create or replace function public.can_view_transfer(tid uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.mod_transfers t
    where t.id = tid
      and (
        t.sender_id = auth.uid()
        or exists (
          select 1
          from public.mod_recipients r
          where r.transfer_id = t.id
            and r.recipient_id = auth.uid()
        )
        or (
          t.group_id is not null
          and exists (
            select 1
            from public.group_members gm
            where gm.group_id = t.group_id
              and gm.user_id = auth.uid()
          )
        )
      )
  );
$$;

create or replace function public.join_group_by_code(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_code text := upper(trim(coalesce(p_code, '')));
  v_group public.groups%rowtype;
begin
  if v_uid is null then
    raise exception 'Not signed in.' using errcode = '28000';
  end if;

  -- Codes are compared case-insensitively via trim + upper; empty input is
  -- simply "not found" (the function never reveals which codes exist).
  if v_code = '' then
    return null;
  end if;

  select * into v_group
  from public.groups g
  where g.invite_code = v_code;

  if not found then
    return null;
  end if;

  insert into public.group_members (group_id, user_id)
  values (v_group.id, v_uid)
  on conflict (group_id, user_id) do nothing;

  return jsonb_build_object(
    'id', v_group.id,
    'name', v_group.name,
    'invite_code', v_group.invite_code,
    'created_by', v_group.created_by,
    'created_at', v_group.created_at
  );
end;
$$;

revoke all on function public.is_group_member(uuid) from public, anon;
revoke all on function public.is_group_owner(uuid) from public, anon;
revoke all on function public.is_transfer_sender(uuid) from public, anon;
revoke all on function public.can_view_transfer(uuid) from public, anon;
revoke all on function public.join_group_by_code(text) from public, anon;
grant execute on function public.is_group_member(uuid) to authenticated;
grant execute on function public.is_group_owner(uuid) to authenticated;
grant execute on function public.is_transfer_sender(uuid) to authenticated;
grant execute on function public.can_view_transfer(uuid) to authenticated;
grant execute on function public.join_group_by_code(text) to authenticated;

-- ---------------------------------------------------------------------------
-- 3) Table privileges
-- ---------------------------------------------------------------------------
revoke all on public.app_config from anon, authenticated;
grant select on public.app_config to anon, authenticated;

revoke all on public.users_profile from anon, authenticated;
grant select, insert, update on public.users_profile to authenticated;

revoke all on public.groups from anon, authenticated;
grant select, insert, update, delete on public.groups to authenticated;

revoke all on public.group_members from anon, authenticated;
grant select, insert, delete on public.group_members to authenticated;

revoke all on public.mod_transfers from anon, authenticated;
grant select, insert, delete on public.mod_transfers to authenticated;
grant update (storage_deleted) on public.mod_transfers to authenticated;

revoke all on public.mod_recipients from anon, authenticated;
grant select, insert, delete on public.mod_recipients to authenticated;
grant update (status, responded_at) on public.mod_recipients to authenticated;

-- Phase 5: LAN session sharing privileges.
revoke all on public.lan_sessions from anon, authenticated;
grant select, insert, update, delete on public.lan_sessions to authenticated;

-- ---------------------------------------------------------------------------
-- 4) Row Level Security
-- ---------------------------------------------------------------------------
alter table public.app_config enable row level security;
alter table public.users_profile enable row level security;
alter table public.groups enable row level security;
alter table public.group_members enable row level security;
alter table public.mod_transfers enable row level security;
alter table public.mod_recipients enable row level security;
alter table public.lan_sessions enable row level security;

drop policy if exists app_config_read on public.app_config;
create policy app_config_read on public.app_config
  for select to anon, authenticated
  using (true);

drop policy if exists users_profile_select on public.users_profile;
create policy users_profile_select on public.users_profile
  for select to authenticated
  using (true);

drop policy if exists users_profile_insert_own on public.users_profile;
create policy users_profile_insert_own on public.users_profile
  for insert to authenticated
  with check (id = auth.uid());

drop policy if exists users_profile_update_own on public.users_profile;
create policy users_profile_update_own on public.users_profile
  for update to authenticated
  using (id = auth.uid())
  with check (id = auth.uid());

drop policy if exists groups_select_member on public.groups;
create policy groups_select_member on public.groups
  for select to authenticated
  using (created_by = auth.uid() or public.is_group_member(id));

drop policy if exists groups_insert_owner on public.groups;
create policy groups_insert_owner on public.groups
  for insert to authenticated
  with check (created_by = auth.uid());

drop policy if exists groups_update_owner on public.groups;
create policy groups_update_owner on public.groups
  for update to authenticated
  using (created_by = auth.uid())
  with check (created_by = auth.uid());

drop policy if exists groups_delete_owner on public.groups;
create policy groups_delete_owner on public.groups
  for delete to authenticated
  using (created_by = auth.uid());

drop policy if exists group_members_select_member on public.group_members;
create policy group_members_select_member on public.group_members
  for select to authenticated
  using (public.is_group_member(group_id));

drop policy if exists group_members_insert on public.group_members;
create policy group_members_insert on public.group_members
  for insert to authenticated
  with check (
    public.is_group_owner(group_id) or public.is_group_member(group_id)
  );

drop policy if exists group_members_delete on public.group_members;
create policy group_members_delete on public.group_members
  for delete to authenticated
  using (user_id = auth.uid() or public.is_group_owner(group_id));

drop policy if exists mod_transfers_select_participant on public.mod_transfers;
create policy mod_transfers_select_participant on public.mod_transfers
  for select to authenticated
  using (sender_id = auth.uid() or public.can_view_transfer(id));

drop policy if exists mod_transfers_insert_sender on public.mod_transfers;
create policy mod_transfers_insert_sender on public.mod_transfers
  for insert to authenticated
  with check (sender_id = auth.uid());

drop policy if exists mod_transfers_update_participant on public.mod_transfers;
create policy mod_transfers_update_participant on public.mod_transfers
  for update to authenticated
  using (public.can_view_transfer(id))
  with check (public.can_view_transfer(id));

drop policy if exists mod_transfers_delete_sender on public.mod_transfers;
create policy mod_transfers_delete_sender on public.mod_transfers
  for delete to authenticated
  using (sender_id = auth.uid());

drop policy if exists mod_recipients_select on public.mod_recipients;
create policy mod_recipients_select on public.mod_recipients
  for select to authenticated
  using (
    recipient_id = auth.uid()
    or public.can_view_transfer(transfer_id)
  );

drop policy if exists mod_recipients_insert_sender on public.mod_recipients;
create policy mod_recipients_insert_sender on public.mod_recipients
  for insert to authenticated
  with check (public.is_transfer_sender(transfer_id));

drop policy if exists mod_recipients_update_recipient on public.mod_recipients;
create policy mod_recipients_update_recipient on public.mod_recipients
  for update to authenticated
  using (recipient_id = auth.uid())
  with check (recipient_id = auth.uid());

-- Phase 4: "Clear Old History" may delete only my own ALREADY ANSWERED
-- received rows. Pending rows can never be deleted by a recipient, so a
-- transfer cannot silently disappear from the sender's pending list.
drop policy if exists mod_recipients_delete_own_history on public.mod_recipients;
create policy mod_recipients_delete_own_history on public.mod_recipients
  for delete to authenticated
  using (recipient_id = auth.uid() and status <> 'pending');

-- Phase 5: LAN session sharing RLS.
-- Select: only members of the group can see its session.
drop policy if exists lan_sessions_select_member on public.lan_sessions;
create policy lan_sessions_select_member on public.lan_sessions
  for select to authenticated
  using (public.is_group_member(group_id));

-- Insert/update: only group members may share, and only as themselves
-- (host_id = auth.uid()).
drop policy if exists lan_sessions_insert_host on public.lan_sessions;
create policy lan_sessions_insert_host on public.lan_sessions
  for insert to authenticated
  with check (
    host_id = auth.uid()
    and public.is_group_member(group_id)
  );

drop policy if exists lan_sessions_update_host on public.lan_sessions;
create policy lan_sessions_update_host on public.lan_sessions
  for update to authenticated
  using (
    host_id = auth.uid()
    and public.is_group_member(group_id)
  )
  with check (
    host_id = auth.uid()
    and public.is_group_member(group_id)
  );

-- Delete: the session host or the group's owner can stop sharing.
drop policy if exists lan_sessions_delete_host_or_owner on public.lan_sessions;
create policy lan_sessions_delete_host_or_owner on public.lan_sessions
  for delete to authenticated
  using (
    host_id = auth.uid()
    or public.is_group_owner(group_id)
  );

-- ---------------------------------------------------------------------------
-- 5) Storage: private `mods` bucket + object policies
-- ---------------------------------------------------------------------------
-- STORAGE BUCKET FILE SIZE LIMIT: `mods` is private and enforces a hard
-- 50 MB (52,428,800 bytes) per-file limit server-side, matching
-- AppConfig.maxModFileBytes. The upsert below re-applies the limit on every
-- run, which also fixes buckets created earlier with no limit.
-- Change it in Dashboard > Storage > mods > Settings or with SQL:
--   update storage.buckets set file_size_limit = 52428800 where id = 'mods';
insert into storage.buckets (id, name, public, file_size_limit)
values ('mods', 'mods', false, 52428800)
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit;

drop policy if exists modsync_mods_upload on storage.objects;
create policy modsync_mods_upload on storage.objects
  for insert to authenticated
  with check (bucket_id = 'mods');

drop policy if exists modsync_mods_read on storage.objects;
create policy modsync_mods_read on storage.objects
  for select to authenticated
  using (
    bucket_id = 'mods'
    and exists (
      select 1
      from public.mod_transfers t
      where t.storage_path = storage.objects.name
        and public.can_view_transfer(t.id)
    )
  );

drop policy if exists modsync_mods_delete on storage.objects;
create policy modsync_mods_delete on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'mods'
    and exists (
      select 1
      from public.mod_transfers t
      where t.storage_path = storage.objects.name
        and public.can_view_transfer(t.id)
    )
  );

-- ---------------------------------------------------------------------------
-- 6) Realtime (Postgres Changes) for live Inbox, groups and group detail
-- ---------------------------------------------------------------------------
-- Realtime respects the RLS policies above, so each user only receives
-- changes they are allowed to read. DELETE payloads carry the old row columns
-- (needed for filters like recipient_id / group_id) only with REPLICA IDENTITY
-- FULL; tables are tiny, so the extra WAL is negligible.
alter table public.mod_recipients replica identity full;
alter table public.mod_transfers replica identity full;
alter table public.groups replica identity full;
alter table public.group_members replica identity full;
alter table public.lan_sessions replica identity full;

-- Add the four tables to Supabase's realtime publication idempotently.
do $$
begin
  alter publication supabase_realtime add table public.mod_recipients;
exception
  when duplicate_object then null;
end $$;

do $$
begin
  alter publication supabase_realtime add table public.mod_transfers;
exception
  when duplicate_object then null;
end $$;

do $$
begin
  alter publication supabase_realtime add table public.groups;
exception
  when duplicate_object then null;
end $$;

do $$
begin
  alter publication supabase_realtime add table public.group_members;
exception
  when duplicate_object then null;
end $$;

-- Phase 5: add lan_sessions to the Realtime publication only when missing.
do $$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'lan_sessions'
  ) then
    alter publication supabase_realtime add table public.lan_sessions;
  end if;
exception
  when duplicate_object then null;
end $$;

-- ---------------------------------------------------------------------------
-- 7) Server-side Storage safety net: remove old answered mod files
-- ---------------------------------------------------------------------------
-- The app already deletes each mod file as soon as its last recipient answers
-- (cleanupTransferIfDone). This function is a periodic backstop for rows that
-- were missed: transfers older than p_older_than (default 7 days) with no
-- pending recipients and a file still marked on the server. Transfer rows
-- themselves are kept so Inbox history / group history stays intact.
create or replace function public.cleanup_old_mods(
  p_older_than interval default interval '7 days'
)
returns integer
language plpgsql
security definer
set search_path = public, storage
as $$
declare
  v_row record;
  v_removed integer := 0;
begin
  if p_older_than is null or p_older_than < interval '1 hour' then
    p_older_than := interval '7 days';
  end if;

  for v_row in
    select t.id, t.storage_path
    from public.mod_transfers t
    where t.storage_deleted = false
      and t.created_at < now() - p_older_than
      and not exists (
        select 1
        from public.mod_recipients r
        where r.transfer_id = t.id
          and r.status = 'pending'
      )
  loop
    delete from storage.objects o
    where o.bucket_id = 'mods'
      and o.name = v_row.storage_path;

    update public.mod_transfers
    set storage_deleted = true
    where id = v_row.id;

    v_removed := v_removed + 1;
  end loop;

  return v_removed;
end;
$$;

revoke all on function public.cleanup_old_mods(interval) from public, anon, authenticated;

-- Schedule the cleanup only when pg_cron is installed. On a fresh database
-- without pg_cron this block does nothing (no error). All failures while
-- scheduling (already scheduled, permissions) are swallowed so re-running the
-- schema never crashes. To enable: Dashboard > Database > Extensions > pg_cron,
-- then re-run this file or call cron.schedule manually:
--   select cron.schedule('modsync-cleanup-old-mods', '15 3 * * *',
--                        'select public.cleanup_old_mods();');
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron')
     and exists (select 1 from pg_namespace where nspname = 'cron') then
    begin
      if not exists (
        select 1 from cron.job where jobname = 'modsync-cleanup-old-mods'
      ) then
        execute 'select cron.schedule(''modsync-cleanup-old-mods'', '
             || '''15 3 * * *'', ''select public.cleanup_old_mods();'')';
      end if;
    exception
      when others then
        raise notice 'pg_cron scheduling skipped: %', sqlerrm;
    end;
  else
    raise notice 'pg_cron is not installed; skipped scheduling cleanup_old_mods()';
  end if;
end $$;