-- Comments: GIFs. Needs 001, 002, 004.
-- A comment may carry one GIF. Only the link is stored, and only for KLIPY's own media hosts,
-- so reading comments never touches the KLIPY API and nobody can post an arbitrary image link.

alter table comments_private.comments add column if not exists gif_url text;

-- one place that decides which links are allowed (the app only ever sends links KLIPY gave it)
create or replace function comments_private.gif_allowed(p_url text)
returns boolean language sql immutable set search_path = '' as $$
  select p_url ~ '^https://static[12]?\.klipy\.com/[A-Za-z0-9/_.@%+-]+$' and char_length(p_url) <= 300;
$$;

alter table comments_private.comments drop constraint if exists comments_gif_url_check;
alter table comments_private.comments add constraint comments_gif_url_check
  check (gif_url is null or comments_private.gif_allowed(gif_url));

-- body may be empty, but only when a GIF is there
alter table comments_private.comments drop constraint if exists comments_body_check;
alter table comments_private.comments add constraint comments_body_check
  check (char_length(body) <= 500 and (char_length(body) >= 1 or gif_url is not null));

-- the argument list changed, so the old signature goes (otherwise PostgREST sees two functions)
drop function if exists sync_api.comments_post(text, text, text, boolean, bigint);

create or replace function sync_api.comments_post(
  p_subject text, p_body text, p_profile_id text default 'default',
  p_spoiler boolean default false, p_parent bigint default null,
  p_gif_url text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_body text := coalesce(p_body, '');
  v_new boolean;
  v_per_min integer;
  v_links integer;
  v_word text;
  v_root bigint;
  v_parent record;
  v_id bigint;
  v_gif text := nullif(btrim(coalesce(p_gif_url, '')), '');
begin
  perform comments_private.touch_account(v_uid);
  perform pg_advisory_xact_lock(hashtext('comments:' || v_uid));
  if not comments_private.valid_subject(p_subject) then
    perform comments_private.fail('PT422', 'BAD_SUBJECT');
  end if;
  if v_gif is not null and not comments_private.gif_allowed(v_gif) then
    perform comments_private.fail('PT422', 'BAD_GIF');
  end if;
  if char_length(v_body) <= 2000 then v_body := comments_private.clean_body(v_body); end if;
  -- a GIF can stand on its own; plain text still needs 1 to 500 characters
  if char_length(v_body) not between (case when v_gif is null then 1 else 0 end) and 500 then
    perform comments_private.fail('PT422', 'BODY_LENGTH');
  end if;
  perform comments_private.require_can_write(v_uid, p_profile_id, p_subject);

  v_new := comments_private.is_new_account(v_uid);
  v_per_min := case when v_new then comments_private.setting('new_per_minute')
                    else comments_private.setting('per_minute') end;
  if (select count(*) from comments_private.comments
      where user_key = v_uid and created_at > now() - interval '1 minute') >= v_per_min
     or (select count(*) from comments_private.comments
         where user_key = v_uid and created_at > now() - interval '1 day')
        >= comments_private.setting('per_day') then
    perform comments_private.fail('PT429', 'RATE_LIMIT');
  end if;
  if exists (select 1 from comments_private.comments
             where user_key = v_uid and lower(body) = lower(v_body) and gif_url is not distinct from v_gif
               and created_at > now() - interval '1 day') then
    perform comments_private.fail('PT422', 'DUPLICATE');
  end if;
  v_links := case when v_new then 0 else comments_private.setting('max_links') end;
  if comments_private.link_count(v_body) > v_links then
    perform comments_private.fail('PT422', 'TOO_MANY_LINKS');
  end if;
  v_word := comments_private.word_check(v_body);
  if v_word = 'hard' then perform comments_private.fail('PT422', 'WORD_BLOCKED'); end if;

  if p_parent is not null then
    select id, parent_id, subject_key, status into v_parent
      from comments_private.comments where id = p_parent;
    if not found or v_parent.status <> 'visible' or v_parent.subject_key <> p_subject then
      perform comments_private.fail('PT422', 'BAD_PARENT');
    end if;
    v_root := coalesce(v_parent.parent_id, v_parent.id);   -- replies stay one level deep
  end if;

  insert into comments_private.comments
    (user_key, profile_id, subject_key, parent_id, body, gif_url, is_spoiler, needs_review)
  values (v_uid, p_profile_id, p_subject, v_root, v_body, v_gif, coalesce(p_spoiler, false), coalesce(v_word = 'soft', false))
  returning id into v_id;

  return comments_private.render(array[v_id], v_uid) -> 0;
end;
$$;

create or replace function comments_private.render(p_ids bigint[], p_uid text)
returns jsonb language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(x.item order by x.ord), '[]'::jsonb) from (
    select t.ord, jsonb_build_object(
      'id', c.id,
      'parent_id', c.parent_id,
      'subject_key', c.subject_key,
      'body', c.body,
      'gif_url', c.gif_url,
      'is_spoiler', c.is_spoiler,
      'pinned', c.pinned,
      'score', c.vote_score,
      'reply_count', c.reply_count,
      'created_at', c.created_at,
      'edited_at', c.edited_at,
      'mine', c.user_key = p_uid,
      'my_vote', coalesce(v.value, 0),
      'author', jsonb_build_object(
        'name', case when un.username is not null
                          and exists (select 1 from sync_api.viewer_profiles x where x.user_key = c.user_key)
                     then un.username else '[deleted user]' end,
        'avatar', vp.avatar,
        'photo_url', vp.photo_url),
      'badge', case when c.profile_id = 'default' and ar.role in ('mod', 'admin') then ar.role end
    ) as item
    from unnest(p_ids) with ordinality as t(id, ord)
    join comments_private.comments c on c.id = t.id
    left join sync_api.viewer_profiles vp on vp.user_key = c.user_key and vp.profile_id = 'default'
    left join comments_private.account_roles ar on ar.user_key = c.user_key
    left join comments_private.usernames un on un.user_key = c.user_key
    left join comments_private.votes v on v.comment_id = c.id and v.user_key = p_uid
  ) x;
$$;

revoke all on all functions in schema comments_private from public;
do $$
declare f text;
begin
  for f in select p.oid::regprocedure::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'sync_api' and p.proname like 'comments\_%' loop
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end;
$$;
notify pgrst, 'reload schema';
