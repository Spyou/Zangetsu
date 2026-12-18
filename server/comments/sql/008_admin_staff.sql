-- The admin screen lists who is staff today (mods and admins), so removing a mod doesn't need a search first.
create or replace function sync_api.comments_admin_staff()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.require_admin(comments_private.uid());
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
notify pgrst, 'reload schema';
