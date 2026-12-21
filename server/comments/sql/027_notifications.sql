-- Notifications for comments, phase 1: a reply to your comment. One table is both the in-app inbox and the push
-- queue. The push worker (push_service.py) runs as the limited role comments_push and can only read the queue and
-- say "sent". Nothing here ever carries a user key out to a device: only the author's username and a short preview.

create table if not exists comments_private.push_tokens (
  token text primary key check (char_length(token) between 20 and 4096),
  user_key text not null,
  platform text not null check (platform in ('android', 'ios')),
  updated_at timestamptz not null default now()
);
create index if not exists push_tokens_by_user on comments_private.push_tokens (user_key);

create table if not exists comments_private.notif_prefs (
  user_key text primary key,
  replies boolean not null default true,
  votes boolean not null default true,
  moderation boolean not null default true,
  previews boolean not null default true
);

create table if not exists comments_private.notifications (
  id bigint generated always as identity primary key,
  user_key text not null,
  kind text not null check (kind in ('reply')),
  comment_id bigint,
  thread_id bigint,
  subject_key text,
  actor_name text,
  preview text,
  created_at timestamptz not null default now(),
  read_at timestamptz,
  push boolean not null default true,      -- false: inbox only (over the hourly cap)
  sent_at timestamptz,
  dedupe_key text not null unique
);
create index if not exists notifications_by_user on comments_private.notifications (user_key, id desc);
create index if not exists notifications_unsent on comments_private.notifications (id) where push and sent_at is null;

alter table comments_private.push_tokens enable row level security;
alter table comments_private.notif_prefs enable row level security;
alter table comments_private.notifications enable row level security;

-- Put a reply in its target's inbox. The target is the comment answered: the reply it answers, or the top comment.
-- A failure here must never stop the reply from being posted.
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

drop trigger if exists comments_enqueue_reply on comments_private.comments;
create trigger comments_enqueue_reply after insert on comments_private.comments
  for each row execute function comments_private.enqueue_reply();

-- ---- what the app calls ----------------------------------------------------------------------------------------

create or replace function sync_api.comments_register_push_token(p_token text, p_platform text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  if p_platform not in ('android', 'ios') or char_length(coalesce(p_token, '')) not between 20 and 4096 then
    perform comments_private.fail('PT422', 'BAD_VALUE');
  end if;
  insert into comments_private.push_tokens (token, user_key, platform) values (p_token, v_uid, p_platform)
  on conflict (token) do update set user_key = excluded.user_key, platform = excluded.platform, updated_at = now();
end;
$$;

create or replace function sync_api.comments_unregister_push_token(p_token text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  delete from comments_private.push_tokens where token = p_token and user_key = comments_private.uid();
end;
$$;

create or replace function sync_api.comments_notifications(p_limit integer default 30, p_after bigint default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_limit integer := least(greatest(coalesce(p_limit, 30), 1), 100);
  v_items jsonb;
  v_ids bigint[];
begin
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', n.id, 'kind', n.kind, 'comment_id', n.comment_id, 'thread_id', n.thread_id,
           'subject_key', n.subject_key, 'actor_name', n.actor_name,
           'preview', case when n.comment_status = 'visible' then n.preview end,
           'created_at', n.created_at, 'read', n.read_at is not null) order by n.id desc), '[]'::jsonb),
         coalesce(array_agg(n.id order by n.id desc), '{}')
    into v_items, v_ids
  -- a reply that was deleted or hidden afterwards keeps its row but loses its text
  from (select x.*, c.status as comment_status from comments_private.notifications x
        left join comments_private.comments c on c.id = x.comment_id
        where x.user_key = v_uid and (p_after is null or x.id < p_after)
        order by x.id desc limit v_limit + 1) n;
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(e) from jsonb_array_elements(v_items) with ordinality t(e, i) where i <= v_limit), '[]'::jsonb),
    'next', case when jsonb_array_length(v_items) > v_limit then v_ids[v_limit] end,
    'unread', (select count(*) from comments_private.notifications where user_key = v_uid and read_at is null));
end;
$$;

-- p_ids null = everything
create or replace function sync_api.comments_notifications_read(p_ids bigint[] default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update comments_private.notifications set read_at = now()
  where user_key = comments_private.uid() and read_at is null and (p_ids is null or id = any (p_ids));
end;
$$;

create or replace function sync_api.comments_notif_prefs_get()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  return coalesce((select jsonb_build_object('replies', replies, 'votes', votes, 'moderation', moderation, 'previews', previews)
                   from comments_private.notif_prefs where user_key = v_uid),
                  jsonb_build_object('replies', true, 'votes', true, 'moderation', true, 'previews', true));
end;
$$;

create or replace function sync_api.comments_notif_prefs_set(
  p_replies boolean default null, p_votes boolean default null, p_moderation boolean default null, p_previews boolean default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  insert into comments_private.notif_prefs (user_key, replies, votes, moderation, previews)
  values (v_uid, coalesce(p_replies, true), coalesce(p_votes, true), coalesce(p_moderation, true), coalesce(p_previews, true))
  on conflict (user_key) do update set
    replies = coalesce(p_replies, comments_private.notif_prefs.replies),
    votes = coalesce(p_votes, comments_private.notif_prefs.votes),
    moderation = coalesce(p_moderation, comments_private.notif_prefs.moderation),
    previews = coalesce(p_previews, comments_private.notif_prefs.previews);
end;
$$;

-- ---- what the push worker calls ----------------------------------------------------------------------------------

-- Waiting pushes, with the device tokens to send each to. Held back a few seconds so a burst can be collapsed.
create or replace function comments_private.push_pending(p_limit integer default 100)
returns table (id bigint, user_key text, kind text, subject_key text, thread_id bigint, comment_id bigint,
               actor_name text, preview text, tokens text[])
language sql stable security definer set search_path = '' as $$
  select n.id, n.user_key, n.kind, n.subject_key, n.thread_id, n.comment_id, n.actor_name, n.preview,
         coalesce((select array_agg(t.token) from comments_private.push_tokens t where t.user_key = n.user_key), '{}')
  from comments_private.notifications n
  where n.push and n.sent_at is null and n.created_at < now() - interval '5 seconds'
    and n.created_at > now() - interval '1 day'      -- a push stuck for a day is given up on (it stays in the inbox)
    and exists (select 1 from comments_private.comments c where c.id = n.comment_id and c.status = 'visible')
  order by n.id limit least(greatest(p_limit, 1), 500);
$$;

create or replace function comments_private.push_done(p_ids bigint[])
returns void language sql security definer set search_path = '' as $$
  update comments_private.notifications set sent_at = now() where id = any (p_ids) and sent_at is null;
$$;

create or replace function comments_private.push_drop_token(p_token text)
returns void language sql security definer set search_path = '' as $$
  delete from comments_private.push_tokens where token = p_token;
$$;

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'comments_push') then
    create role comments_push nologin;
  end if;
end $$;
grant usage on schema comments_private to comments_push;
revoke all on function comments_private.push_pending(integer), comments_private.push_done(bigint[]),
  comments_private.push_drop_token(text) from public;
grant execute on function comments_private.push_pending(integer), comments_private.push_done(bigint[]),
  comments_private.push_drop_token(text) to comments_push;

revoke all on function sync_api.comments_register_push_token(text, text), sync_api.comments_unregister_push_token(text),
  sync_api.comments_notifications(integer, bigint), sync_api.comments_notifications_read(bigint[]),
  sync_api.comments_notif_prefs_get(), sync_api.comments_notif_prefs_set(boolean, boolean, boolean, boolean) from public;
grant execute on function sync_api.comments_register_push_token(text, text), sync_api.comments_unregister_push_token(text),
  sync_api.comments_notifications(integer, bigint), sync_api.comments_notifications_read(bigint[]),
  sync_api.comments_notif_prefs_get(), sync_api.comments_notif_prefs_set(boolean, boolean, boolean, boolean) to authenticated;
notify pgrst, 'reload schema';
