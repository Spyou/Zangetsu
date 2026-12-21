-- Two small things for notifications.
--
-- 1. prune_notifications: the inbox keeps every row forever; the worker calls this once a day and old ones go.
--    Never less than 30 days, whatever is asked.
-- 2. comments_get: one comment plus the top comment of its thread, so a tap on a notification can open the exact
--    reply. Nothing comes back (null) for a comment that is hidden, deleted, or by someone you blocked.

create or replace function comments_private.prune_notifications(p_days integer default 90)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  n integer;
begin
  with gone as (
    delete from comments_private.notifications
    where created_at < now() - make_interval(days => greatest(coalesce(p_days, 90), 30))
    returning 1)
  select count(*) into n from gone;
  return n;
end;
$$;

create or replace function sync_api.comments_get(p_id bigint)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_top bigint;
begin
  select coalesce(c.parent_id, c.id) into v_top
  from comments_private.comments c
  where c.id = p_id and c.status = 'visible'
    and not exists (select 1 from comments_private.blocks b where b.blocker_key = v_uid and b.blocked_key = c.user_key);
  if v_top is null or not exists (
       select 1 from comments_private.comments t
       where t.id = v_top and t.status = 'visible'
         and not exists (select 1 from comments_private.blocks b where b.blocker_key = v_uid and b.blocked_key = t.user_key)) then
    return null;
  end if;
  return jsonb_build_object(
    'comment', comments_private.render(array[p_id], v_uid) -> 0,
    'top', comments_private.render(array[v_top], v_uid) -> 0);
end;
$$;

revoke all on function comments_private.prune_notifications(integer), sync_api.comments_get(bigint) from public;
grant execute on function comments_private.prune_notifications(integer) to comments_push;
grant execute on function sync_api.comments_get(bigint) to authenticated;
notify pgrst, 'reload schema';
