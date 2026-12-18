-- The duplicate guard now only stops an accidental double-send (same thread, within a minute).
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
  -- only an accidental double-send: the same words on the same thread within a minute
  if exists (select 1 from comments_private.comments
             where user_key = v_uid and subject_key = p_subject and lower(body) = lower(v_body)
               and gif_url is not distinct from v_gif
               and created_at > now() - interval '1 minute') then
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

notify pgrst, 'reload schema';
