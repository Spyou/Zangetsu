-- Profile card: what the app may show about a commenter, found through one of their comments.
-- The app never learns the account key; only name, photo, badge, join date and two counts.
create or replace function sync_api.comments_profile(p_id bigint)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_author text;
  r jsonb;
begin
  select user_key into v_author from comments_private.comments where id = p_id and status = 'visible';
  if v_author is null then perform comments_private.fail('PT404', 'NOT_FOUND'); end if;
  select jsonb_build_object(
    'name', case when un.username is not null and vp.user_key is not null then un.username else '[deleted user]' end,
    'avatar', vp.avatar,
    'photo_url', vp.photo_url,
    'badge', case when ar.role in ('mod', 'admin') then ar.role end,
    'joined', ar.created_at,
    'comments', (select count(*) from comments_private.comments c where c.user_key = v_author and c.status = 'visible'),
    'votes', (select coalesce(sum(greatest(c.vote_score, 0)), 0) from comments_private.comments c where c.user_key = v_author and c.status = 'visible'),
    'mine', v_author = v_uid,
    'blocked', exists (select 1 from comments_private.blocks b where b.blocker_key = v_uid and b.blocked_key = v_author))
  into r
  from (select 1) s
  left join sync_api.viewer_profiles vp on vp.user_key = v_author and vp.profile_id = 'default'
  left join comments_private.account_roles ar on ar.user_key = v_author
  left join comments_private.usernames un on un.user_key = v_author;
  return r;
end;
$$;

create or replace function sync_api.comments_unblock(p_id bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_author text;
begin
  select user_key into v_author from comments_private.comments where id = p_id;
  if v_author is null then perform comments_private.fail('PT404', 'NOT_FOUND'); end if;
  delete from comments_private.blocks where blocker_key = v_uid and blocked_key = v_author;
end;
$$;

revoke all on function sync_api.comments_profile(bigint), sync_api.comments_unblock(bigint) from public;
grant execute on function sync_api.comments_profile(bigint), sync_api.comments_unblock(bigint) to authenticated;
notify pgrst, 'reload schema';
