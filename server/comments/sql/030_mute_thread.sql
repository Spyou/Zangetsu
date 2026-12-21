-- Mute a thread: no more reply notifications (inbox or push) from one comment thread. Upvote milestones and moderator
-- notices are not about a thread, so they are not affected. Muting also marks that thread's unread notifications read and drops any push still waiting.

create table if not exists comments_private.notif_mutes (
  user_key   text   not null,
  thread_id  bigint not null references comments_private.comments(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_key, thread_id)
);
alter table comments_private.notif_mutes enable row level security;
revoke all on comments_private.notif_mutes from public;

-- same as 027, plus: a muted thread makes no notification
create or replace function comments_private.enqueue_reply()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_target text;
  v_prefs comments_private.notif_prefs;
  v_name text;
  v_preview text;
begin
  if new.parent_id is null or new.status <> 'visible' then return new; end if;
  select user_key into v_target from comments_private.comments where id = coalesce(new.reply_to, new.parent_id);
  if v_target is null or v_target = new.user_key then return new; end if;
  if exists (select 1 from comments_private.blocks where blocker_key = v_target and blocked_key = new.user_key) then
    return new;
  end if;
  if exists (select 1 from comments_private.notif_mutes where user_key = v_target and thread_id = new.parent_id) then
    return new;
  end if;
  select * into v_prefs from comments_private.notif_prefs where user_key = v_target;
  if found and not v_prefs.replies then return new; end if;
  select username into v_name from comments_private.usernames where user_key = new.user_key;
  v_preview := case
    when new.is_spoiler or (found and not v_prefs.previews) then null
    when new.body = '' and new.gif_url is not null then '[GIF]'
    else left(new.body, 300) end;
  insert into comments_private.notifications
    (user_key, kind, comment_id, thread_id, subject_key, actor_name, preview, push, dedupe_key)
  values (v_target, 'reply', new.id, new.parent_id, new.subject_key, coalesce(v_name, 'Someone'), v_preview,
          (select count(*) from comments_private.notifications
            where user_key = v_target and push and created_at > now() - interval '1 hour') < 20,
          'reply:' || new.id || ':' || v_target)
  on conflict (dedupe_key) do nothing;
  perform pg_notify('comments_notify', '');
  return new;
exception when others then
  return new;
end;
$$;

-- p_thread may be the top comment or any reply in it (the app sends whichever it has)
create or replace function sync_api.comments_mute_thread(p_thread bigint, p_muted boolean default true)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_top bigint;
begin
  select coalesce(parent_id, id) into v_top from comments_private.comments where id = p_thread;
  if v_top is null then perform comments_private.fail('PT422', 'BAD_VALUE'); end if;
  if coalesce(p_muted, true) then
    if (select count(*) from comments_private.notif_mutes where user_key = v_uid) >= 200 then
      perform comments_private.fail('PT422', 'BAD_VALUE');
    end if;
    insert into comments_private.notif_mutes (user_key, thread_id) values (v_uid, v_top) on conflict do nothing;
    -- what is already waiting for a push is dropped too (sent_at set = the worker skips it)
    update comments_private.notifications set read_at = coalesce(read_at, now()), sent_at = coalesce(sent_at, now())
      where user_key = v_uid and kind = 'reply' and thread_id = v_top and (read_at is null or sent_at is null);
  else
    delete from comments_private.notif_mutes where user_key = v_uid and thread_id = v_top;
  end if;
end;
$$;

create or replace function sync_api.comments_muted_threads()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'thread_id', m.thread_id, 'subject_key', c.subject_key,
           'preview', case when c.status = 'visible' and not c.is_spoiler then left(c.body, 100) end,
           'created_at', m.created_at) order by m.created_at desc), '[]'::jsonb)
  from comments_private.notif_mutes m
  join comments_private.comments c on c.id = m.thread_id
  where m.user_key = comments_private.uid();
$$;

revoke all on function sync_api.comments_mute_thread(bigint, boolean), sync_api.comments_muted_threads() from public;
grant execute on function sync_api.comments_mute_thread(bigint, boolean), sync_api.comments_muted_threads() to authenticated;
notify pgrst, 'reload schema';
