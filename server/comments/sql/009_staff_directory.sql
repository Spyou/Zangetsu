-- Staff share a directory and can look up comment accounts by username.
create or replace function sync_api.comments_admin_staff()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.require_mod(comments_private.uid());
  return coalesce((
    select jsonb_agg(jsonb_build_object('account_ref', x.user_key, 'username', x.username, 'role', x.role)
                     order by (x.role = 'admin') desc, x.username)
    from (select ar.user_key, coalesce(un.username, '(no username)') as username, ar.role
          from comments_private.account_roles ar
          left join comments_private.usernames un on un.user_key = ar.user_key
          where ar.role in ('mod', 'admin')) x), '[]'::jsonb);
end;
$$;

revoke all on function sync_api.comments_admin_staff() from public;
grant execute on function sync_api.comments_admin_staff() to authenticated;
create or replace function sync_api.comments_mod_find(p_name text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.require_mod(comments_private.uid());
  if char_length(btrim(coalesce(p_name, ''))) < 2 then perform comments_private.fail('PT422', 'BAD_VALUE'); end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('account_ref', x.user_key, 'username', x.username, 'role', x.role, 'banned', x.banned))
    from (select un.user_key, un.username, coalesce(ar.role, 'user') as role,
                 coalesce(ar.comment_banned_until > now(), false) as banned
          from comments_private.usernames un
          left join comments_private.account_roles ar on ar.user_key = un.user_key
          where un.username ilike '%' || regexp_replace(btrim(p_name), '([\\%_])', '\\\1', 'g') || '%'
          order by un.username limit 20) x), '[]'::jsonb);
end;
$$;

-- Directory actions are limited to regular members with a comment username.
create or replace function sync_api.comments_mod_set_member_ban(
  p_account_ref text, p_on boolean, p_days integer default null
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_role text;
begin
  perform comments_private.require_mod(v_uid);
  if p_on is null or (p_days is not null and p_days not between 1 and 3650) then
    perform comments_private.fail('PT422', 'BAD_VALUE');
  end if;
  select ar.role into v_role
  from comments_private.account_roles ar
  join comments_private.usernames un on un.user_key = ar.user_key
  where ar.user_key = p_account_ref
  for update of ar;
  if v_role is distinct from 'user' or p_account_ref = v_uid then
    perform comments_private.fail('PT403', 'NOT_ALLOWED');
  end if;
  perform comments_private.set_ban(p_account_ref, case
    when not p_on then null
    when p_days is null then 'infinity'::timestamptz
    else now() + make_interval(days => p_days)
  end);
  perform comments_private.log_action(v_uid, case when p_on then 'ban' else 'unban' end,
    p_account_ref, case when p_on then coalesce(p_days::text || ' days', 'permanent') end);
end;
$$;

revoke all on function sync_api.comments_mod_find(text) from public;
revoke all on function sync_api.comments_mod_set_member_ban(text, boolean, integer) from public;
grant execute on function sync_api.comments_mod_find(text) to authenticated;
grant execute on function sync_api.comments_mod_set_member_ban(text, boolean, integer) to authenticated;
notify pgrst, 'reload schema';
