-- The staff list, member search and action log now carry each person's avatar, and the log can be limited to
-- recent days. Nothing here changes who may do what.

create or replace function sync_api.comments_admin_staff()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.require_mod(comments_private.uid());
  return coalesce((
    select jsonb_agg(jsonb_build_object('account_ref', x.user_key, 'username', x.username, 'role', x.role,
                                        'avatar', x.avatar, 'photo_url', x.photo_url)
                     order by (x.role = 'admin') desc, x.username)
    from (select ar.user_key, coalesce(un.username, '(no username)') as username, ar.role, vp.avatar, vp.photo_url
          from comments_private.account_roles ar
          left join comments_private.usernames un on un.user_key = ar.user_key
          left join sync_api.viewer_profiles vp on vp.user_key = ar.user_key and vp.profile_id = 'default'
          where ar.role in ('mod', 'admin')) x), '[]'::jsonb);
end;
$$;

create or replace function sync_api.comments_mod_find(p_name text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.require_mod(comments_private.uid());
  if char_length(btrim(coalesce(p_name, ''))) < 2 then perform comments_private.fail('PT422', 'BAD_VALUE'); end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('account_ref', x.user_key, 'username', x.username, 'role', x.role,
                                        'banned', x.banned, 'avatar', x.avatar, 'photo_url', x.photo_url))
    from (select un.user_key, un.username, coalesce(ar.role, 'user') as role,
                 coalesce(ar.comment_banned_until > now(), false) as banned, vp.avatar, vp.photo_url
          from comments_private.usernames un
          left join comments_private.account_roles ar on ar.user_key = un.user_key
          left join sync_api.viewer_profiles vp on vp.user_key = un.user_key and vp.profile_id = 'default'
          where un.username ilike '%' || regexp_replace(btrim(p_name), '([\\%_])', '\\\1', 'g') || '%'
          order by un.username limit 20) x), '[]'::jsonb);
end;
$$;

-- The log: optional start date, and the person who acted comes with their avatar.
drop function if exists sync_api.comments_mod_log(integer, bigint);
create or replace function sync_api.comments_mod_log(
  p_limit integer default 40, p_after bigint default null, p_since timestamptz default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 40), 1), 100);
  v_rows record;
  v_items jsonb := '[]'::jsonb;
  v_last bigint;
  v_n integer := 0;
  v_more boolean := false;
begin
  perform comments_private.require_admin(comments_private.uid());
  for v_rows in
    select l.id, l.created_at, l.action, l.target, l.note,
           case when l.actor_key = 'ai' then 'AI' else (select username from comments_private.usernames where user_key = l.actor_key) end as actor,
           vp.avatar as actor_avatar, vp.photo_url as actor_photo,
           c.id as comment_id, left(c.body, 80) as body,
           (select username from comments_private.usernames where user_key = c.user_key) as comment_author,
           (select username from comments_private.usernames where user_key = l.target) as account_name
    from comments_private.mod_log l
    left join sync_api.viewer_profiles vp on vp.user_key = l.actor_key and vp.profile_id = 'default'
    left join comments_private.comments c on l.action in ('hide', 'restore', 'dismiss', 'delete', 'pin', 'unpin')
                                          and c.id = case when l.target ~ '^[0-9]{1,18}$' then l.target::bigint end
    where (p_after is null or l.id < p_after) and (p_since is null or l.created_at >= p_since)
    order by l.id desc limit v_limit + 1
  loop
    v_n := v_n + 1;
    if v_n > v_limit then v_more := true; exit; end if;
    v_last := v_rows.id;
    v_items := v_items || jsonb_build_object(
      'id', v_rows.id, 'at', v_rows.created_at, 'action', v_rows.action,
      'actor', coalesce(v_rows.actor, 'someone'),
      'actor_avatar', v_rows.actor_avatar, 'actor_photo', v_rows.actor_photo,
      'comment_author', v_rows.comment_author, 'body', v_rows.body,
      'account', v_rows.account_name,
      'note', case when v_rows.action in ('set_role', 'ban', 'hide', 'delete') then v_rows.note end,
      'target', case when v_rows.action in ('pause', 'resume') then v_rows.target end);
  end loop;
  return jsonb_build_object('items', v_items, 'next', case when v_more then to_jsonb(v_last) end);
end;
$$;

revoke all on function sync_api.comments_mod_log(integer, bigint, timestamptz) from public;
grant execute on function sync_api.comments_mod_log(integer, bigint, timestamptz) to authenticated;
revoke all on function sync_api.comments_admin_staff() from public;
grant execute on function sync_api.comments_admin_staff() to authenticated;
revoke all on function sync_api.comments_mod_find(text) from public;
grant execute on function sync_api.comments_mod_find(text) to authenticated;
notify pgrst, 'reload schema';
