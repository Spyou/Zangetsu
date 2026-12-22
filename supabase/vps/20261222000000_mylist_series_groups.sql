begin;
-- Series groups: several My List titles shown as one card. One row per group;
-- `member_keys` holds its titles in order. Columns match SeriesGroupStore._rowFor.
--
-- The name is NOT `series_groups` on purpose. App versions up to 2.3.9-beta.2
-- ask for `/series_groups` and replace the phone's groups with the answer, so
-- an empty table there would delete everyone's groups. Never add
-- `/series_groups` to the Caddy allowlist.
--
-- Needs sync_private.enforce_user_row_cap from
-- 20261129000000_notifications_and_subscriptions.sql.
create table if not exists sync_api.mylist_series_groups (
  user_key text not null,
  id uuid not null,
  title text not null,
  position integer not null default 0,
  member_keys jsonb not null default '[]',
  cover_mode text not null default 'auto',
  cover_member_key text,
  primary key (user_key, id)
);

alter table sync_api.mylist_series_groups enable row level security;
alter table sync_api.mylist_series_groups force row level security;
grant select, insert, update, delete on sync_api.mylist_series_groups to authenticated;
drop policy if exists own_rows on sync_api.mylist_series_groups;
create policy own_rows on sync_api.mylist_series_groups
  to authenticated using (user_key = sync_private.jwt_user_key())
  with check (user_key = sync_private.jwt_user_key());

drop trigger if exists mylist_series_groups_row_cap on sync_api.mylist_series_groups;
create trigger mylist_series_groups_row_cap
  before insert on sync_api.mylist_series_groups
  for each row execute function sync_private.enforce_user_row_cap(5000);

notify pgrst, 'reload schema';
commit;
