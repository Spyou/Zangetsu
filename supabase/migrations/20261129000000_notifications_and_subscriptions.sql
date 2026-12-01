-- Subscribed shows and the Notifications list, saved to the account so they
-- come back after a reinstall once the user signs in.
--
-- The app's cloud data lives on the VPS (see CloudPostgrest); Supabase only
-- issues login tokens. The file that matters for the app is the VPS flavour in
-- supabase/vps/. This copy keeps hosted Supabase in step in case it is ever used
-- for data again. There is no bridge journal for these tables: that bridge only
-- exists for tables old app versions already wrote to, and none knew these.
--
-- Rows are never hard-deleted by the app. A removal sets `deleted_at`, so a
-- stale copy on another device can't bring it back (the same rule the app uses
-- locally). The app reads the whole set for a user and merges it; see
-- lib/core/notify/ in the app.

-- ── subscribed shows ─────────────────────────────────────────────────────────
-- `profile_id` is '' while subscriptions are account-wide (today). It is in the
-- key so they can become per-profile later without another migration.
-- `id` is the same safe key the app uses locally for "<source>|<url>": the key
-- itself when it fits, else a hash, so a multi-kilobyte url can't bloat the
-- primary key.
create table if not exists public.subscriptions (
  user_key text not null,
  profile_id text not null default '',
  id text not null,
  source_id text not null,
  -- Shown when the source isn't installed on the new phone ("Install X to get
  -- alerts"). Empty until the app fills it.
  source_name text not null default '',
  url text not null,
  title text not null,
  cover text,
  cover_headers jsonb,
  last_count integer not null default 0 check (last_count >= 0),
  mode text not null default 'anime',
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  primary key (user_key, profile_id, id),
  check (char_length(title) <= 500),
  check (char_length(url) <= 8000)
);

create index if not exists subscriptions_user_updated
  on public.subscriptions (user_key, updated_at);

alter table public.subscriptions enable row level security;
drop policy if exists subscriptions_own on public.subscriptions;
create policy subscriptions_own on public.subscriptions
  for all using (user_key = auth.uid()::text)
  with check (user_key = auth.uid()::text);

-- ── notifications ────────────────────────────────────────────────────────────
-- `id` is the app's safe key for the notification id; `ref_id` is the real id
-- (announcement id, push id, or `ep:<source>|<url>|<number>` for an episode
-- alert), which a hashed key can't give back. `received_at` is the app's own
-- ordering stamp, in milliseconds.
create table if not exists public.notifications (
  user_key text not null,
  id text not null,
  ref_id text not null,
  title text not null,
  body text not null default '',
  type text not null default 'info',
  action_label text,
  action_url text,
  date text,
  image_url text,
  image_headers jsonb,
  source_id text,
  show_url text,
  mode text,
  seen boolean not null default false,
  received_at bigint not null default 0,
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  primary key (user_key, id),
  check (char_length(title) <= 500),
  check (char_length(body) <= 8000),
  check (char_length(ref_id) <= 8000)
);

create index if not exists notifications_user_updated
  on public.notifications (user_key, updated_at);

alter table public.notifications enable row level security;
drop policy if exists notifications_own on public.notifications;
create policy notifications_own on public.notifications
  for all using (user_key = auth.uid()::text)
  with check (user_key = auth.uid()::text);

-- ── a ceiling, so one account can't fill the database ────────────────────────
-- The product rule is "keep everything until the user deletes it", so these are
-- far above anything real and only stop a runaway or hostile client. Counts
-- include soft-deleted rows, which is also what keeps the ledger bounded.
create or replace function public.enforce_user_row_cap()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  cap integer := tg_argv[0]::integer;
  have integer;
begin
  execute format('select count(*) from public.%I where user_key = $1',
    tg_table_name) into have using new.user_key;
  if have >= cap then
    raise exception 'row limit reached for %', tg_table_name
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;
revoke all on function public.enforce_user_row_cap() from public;

drop trigger if exists subscriptions_row_cap on public.subscriptions;
create trigger subscriptions_row_cap
  before insert on public.subscriptions
  for each row execute function public.enforce_user_row_cap(5000);

drop trigger if exists notifications_row_cap on public.notifications;
create trigger notifications_row_cap
  before insert on public.notifications
  for each row execute function public.enforce_user_row_cap(20000);
