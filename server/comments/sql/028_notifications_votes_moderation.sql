-- Notifications for comments, phase 2: upvote milestones and moderation notices. Needs sql/027.
-- Both ride the same table, inbox and push worker as replies. Two small triggers feed them, so no existing
-- function changes: the score trigger fires when a comment's score goes up, the log trigger when a moderation
-- action is written to mod_log (every hide, delete, ban and role change already goes through it).
-- Like the reply trigger, neither can ever stop the action that caused it.

alter table comments_private.notifications add column if not exists detail text;   -- votes: the milestone; moderation: what happened

alter table comments_private.notifications drop constraint if exists notifications_kind_check;
alter table comments_private.notifications add constraint notifications_kind_check
  check (kind in ('reply', 'votes', 'moderation'));

-- One place for the rules every new kind shares: the person's switch for it, and the hourly cap on pushes.
-- Moderation notices are rare and matter, so they ignore the cap.
create or replace function comments_private.enqueue_note(
  p_user text, p_kind text, p_comment bigint, p_thread bigint, p_subject text, p_preview text, p_detail text, p_dedupe text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_prefs comments_private.notif_prefs;
  v_has boolean;
begin
  select * into v_prefs from comments_private.notif_prefs where user_key = p_user;
  v_has := found;
  if v_has and ((p_kind = 'votes' and not v_prefs.votes) or (p_kind = 'moderation' and not v_prefs.moderation)) then
    return;
  end if;
  insert into comments_private.notifications
    (user_key, kind, comment_id, thread_id, subject_key, preview, detail, push, dedupe_key)
  values (p_user, p_kind, p_comment, p_thread, p_subject,
          case when v_has and not v_prefs.previews then null else p_preview end, p_detail,
          p_kind = 'moderation' or (select count(*) from comments_private.notifications
                                    where user_key = p_user and push and created_at > now() - interval '1 hour') < 20,
          p_dedupe)
  on conflict (dedupe_key) do nothing;
  perform pg_notify('comments_notify', '');
end;
$$;

-- ---- upvote milestones --------------------------------------------------------------------------------------

-- 5, 10, 25, 50, 100, then every 100. Only on the way up, and each milestone only once per comment (the dedupe key),
-- so a score that wobbles around a milestone does not tell the author again.
create or replace function comments_private.enqueue_milestone()
returns trigger language plpgsql security definer set search_path = '' as $$
declare m integer;
begin
  if new.vote_score <= old.vote_score or new.status <> 'visible' then return new; end if;
  for m in select t from unnest(array[5, 10, 25, 50]) t where t > old.vote_score and t <= new.vote_score
           union select h from generate_series((old.vote_score / 100 + 1) * 100, new.vote_score, 100) h
           where h > old.vote_score order by 1 loop
    perform comments_private.enqueue_note(
      new.user_key, 'votes', new.id, new.id, new.subject_key,
      case when new.is_spoiler then null when new.body = '' and new.gif_url is not null then '[GIF]' else left(new.body, 300) end,
      m::text, 'votes:' || new.id || ':' || m);
  end loop;
  return new;
exception when others then
  return new;
end;
$$;

drop trigger if exists comments_enqueue_milestone on comments_private.comments;
create trigger comments_enqueue_milestone after update of vote_score on comments_private.comments
  for each row execute function comments_private.enqueue_milestone();

-- ---- moderation notices -------------------------------------------------------------------------------------

-- A fixed sentence per action, picked in the app and the push worker from `detail`. Never the moderator's name.
create or replace function comments_private.enqueue_moderation()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  c comments_private.comments;
  v_detail text;
  v_account text;
begin
  if new.action in ('hide', 'delete') then
    select * into c from comments_private.comments where id = nullif(new.target, '')::bigint;
    if not found or c.user_key = new.actor_key then return new; end if;
    v_detail := case when new.action = 'delete' then 'removed' when new.actor_key = 'ai' then 'ai_hidden' else 'hidden' end;
    perform comments_private.enqueue_note(c.user_key, 'moderation', c.id, c.id, c.subject_key, null, v_detail,
                                          'mod:' || new.id);
  elsif new.action in ('ban', 'unban') or (new.action = 'set_role' and new.note = 'mod') then
    v_account := new.target;
    if v_account is null or v_account = new.actor_key then return new; end if;
    v_detail := case new.action when 'ban' then 'banned' when 'unban' then 'unbanned' else 'promoted' end;
    perform comments_private.enqueue_note(v_account, 'moderation', null, null, null, null, v_detail, 'mod:' || new.id);
  end if;
  return new;
exception when others then
  return new;
end;
$$;

drop trigger if exists comments_enqueue_moderation on comments_private.mod_log;
create trigger comments_enqueue_moderation after insert on comments_private.mod_log
  for each row execute function comments_private.enqueue_moderation();

-- ---- what the app and the worker read -----------------------------------------------------------------------

-- The text of a reply or milestone is only shown while the comment is still visible; moderation rows have no text.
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
           'subject_key', n.subject_key, 'actor_name', n.actor_name, 'detail', n.detail,
           'preview', case when n.comment_status = 'visible' then n.preview end,
           'created_at', n.created_at, 'read', n.read_at is not null) order by n.id desc), '[]'::jsonb),
         coalesce(array_agg(n.id order by n.id desc), '{}')
    into v_items, v_ids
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

-- Waiting pushes. A reply or milestone for a comment that is gone is dropped; a moderation notice is about a comment
-- that is gone, so it is not held to that.
drop function if exists comments_private.push_pending(integer);
create function comments_private.push_pending(p_limit integer default 100)
returns table (id bigint, user_key text, kind text, subject_key text, thread_id bigint, comment_id bigint,
               actor_name text, preview text, detail text, tokens text[])
language sql stable security definer set search_path = '' as $$
  select n.id, n.user_key, n.kind, n.subject_key, n.thread_id, n.comment_id, n.actor_name, n.preview, n.detail,
         coalesce((select array_agg(t.token) from comments_private.push_tokens t where t.user_key = n.user_key), '{}')
  from comments_private.notifications n
  where n.push and n.sent_at is null and n.created_at < now() - interval '5 seconds'
    and n.created_at > now() - interval '1 day'      -- a push stuck for a day is given up on (it stays in the inbox)
    and (n.kind = 'moderation'
         or exists (select 1 from comments_private.comments c where c.id = n.comment_id and c.status = 'visible'))
  order by n.id limit least(greatest(p_limit, 1), 500);
$$;

revoke all on function comments_private.push_pending(integer) from public;
grant execute on function comments_private.push_pending(integer) to comments_push;
revoke all on function comments_private.enqueue_note(text, text, bigint, bigint, text, text, text, text) from public;
notify pgrst, 'reload schema';
