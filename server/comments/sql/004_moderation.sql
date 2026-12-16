-- Comments: moderation, roles and the kill switch. Needs 001 and 002.
-- Mods and admins are checked here on every call; the app only shows or hides the buttons.

create or replace function comments_private.require_mod(p_uid text)
returns void language plpgsql stable set search_path = '' as $$
begin
  if not comments_private.is_staff(p_uid) then
    perform comments_private.fail('PT403', 'NOT_ALLOWED');
  end if;
end;
$$;

create or replace function comments_private.require_admin(p_uid text)
returns void language plpgsql stable set search_path = '' as $$
begin
  if not exists (select 1 from comments_private.account_roles where user_key = p_uid and role = 'admin') then
    perform comments_private.fail('PT403', 'NOT_ALLOWED');
  end if;
end;
$$;

create or replace function comments_private.log_action(p_actor text, p_action text, p_target text, p_note text default null)
returns void language sql set search_path = '' as $$
  insert into comments_private.mod_log (actor_key, action, target, note)
  values (p_actor, p_action, p_target, left(p_note, 300));
$$;

-- ---------- mods ----------

-- p_kind: 'reports' (reported since the last restore), 'review' (soft word match), 'hidden'.
create or replace function sync_api.comments_mod_queue(
  p_kind text default 'reports', p_limit integer default 30, p_after bigint default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_limit integer := least(greatest(coalesce(p_limit, 30), 1), 100);
  v_ids bigint[];
  v_more boolean;
begin
  perform comments_private.require_mod(v_uid);
  if p_kind not in ('reports', 'review', 'hidden') then perform comments_private.fail('PT422', 'BAD_VALUE'); end if;
  v_ids := array(
    select c.id from comments_private.comments c
    where (p_after is null or c.id < p_after)
      and case p_kind
        when 'reports' then c.status in ('visible', 'hidden') and exists (
          select 1 from comments_private.reports r
          where r.comment_id = c.id and r.created_at > coalesce(c.restored_at, '-infinity'))
        when 'review' then c.needs_review and c.status = 'visible'
        else c.status = 'hidden' end
    order by c.id desc limit v_limit + 1);
  v_more := coalesce(array_length(v_ids, 1), 0) > v_limit;
  if v_more then v_ids := v_ids[1:v_limit]; end if;
  return jsonb_build_object(
    'items', coalesce((
      select jsonb_agg(r.item || jsonb_build_object(
        'status', c.status, 'report_count', c.report_count, 'needs_review', c.needs_review,
        'account_ref', c.user_key,
        'reasons', coalesce((select jsonb_object_agg(x.reason, x.n) from (
            select reason, count(*) n from comments_private.reports
            where comment_id = c.id group by reason) x), '{}'::jsonb)) order by r.ord)
      from jsonb_array_elements(comments_private.render(v_ids, v_uid)) with ordinality r(item, ord)
      join comments_private.comments c on c.id = (r.item->>'id')::bigint), '[]'::jsonb),
    'next', case when v_more then to_jsonb(v_ids[array_length(v_ids, 1)]) end);
end;
$$;

create or replace function sync_api.comments_mod_hide(p_id bigint, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  perform comments_private.require_mod(v_uid);
  update comments_private.comments set status = 'hidden' where id = p_id and status = 'visible';
  if not found then perform comments_private.fail('PT422', 'NOT_ALLOWED'); end if;
  perform comments_private.log_action(v_uid, 'hide', p_id::text, p_note);
end;
$$;

-- Brings a hidden comment back and wipes the reports before now, so the same reporters can't hide it again.
create or replace function sync_api.comments_mod_restore(p_id bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  perform comments_private.require_mod(v_uid);
  update comments_private.comments set status = 'visible', restored_at = now(), needs_review = false
    where id = p_id and status = 'hidden';
  if not found then perform comments_private.fail('PT422', 'NOT_ALLOWED'); end if;
  perform comments_private.log_action(v_uid, 'restore', p_id::text);
end;
$$;

-- "Looks fine": clears the reports and the word-filter flag on a visible comment.
create or replace function sync_api.comments_mod_dismiss(p_id bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  perform comments_private.require_mod(v_uid);
  update comments_private.comments set restored_at = now(), needs_review = false
    where id = p_id and status = 'visible';
  if not found then perform comments_private.fail('PT422', 'NOT_ALLOWED'); end if;
  perform comments_private.log_action(v_uid, 'dismiss', p_id::text);
end;
$$;

create or replace function sync_api.comments_mod_delete(p_id bigint, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  perform comments_private.require_mod(v_uid);
  update comments_private.comments set status = 'deleted' where id = p_id and status in ('visible', 'hidden');
  if not found then perform comments_private.fail('PT422', 'NOT_ALLOWED'); end if;
  perform comments_private.log_action(v_uid, 'delete', p_id::text, p_note);
end;
$$;

-- One pinned comment per thread: pinning a new one unpins the old one.
create or replace function sync_api.comments_mod_pin(p_id bigint, p_on boolean default true)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  c record;
begin
  perform comments_private.require_mod(v_uid);
  select subject_key, parent_id, status into c from comments_private.comments where id = p_id for update;
  if not found or c.parent_id is not null or c.status <> 'visible' then
    perform comments_private.fail('PT422', 'NOT_ALLOWED');
  end if;
  if p_on then
    update comments_private.comments set pinned = false where subject_key = c.subject_key and pinned and id <> p_id;
  end if;
  update comments_private.comments set pinned = p_on where id = p_id;
  perform comments_private.log_action(v_uid, case when p_on then 'pin' else 'unpin' end, p_id::text);
end;
$$;

-- Bans the account behind a comment. p_days null = permanent. Mods can't ban staff; nobody bans an admin.
create or replace function sync_api.comments_mod_ban(p_id bigint, p_days integer default null, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_target text;
  v_target_role text;
  v_caller_role text;
begin
  perform comments_private.require_mod(v_uid);
  select user_key into v_target from comments_private.comments where id = p_id;
  if v_target is null or v_target = v_uid then perform comments_private.fail('PT422', 'NOT_ALLOWED'); end if;
  if p_days is not null and p_days not between 1 and 3650 then perform comments_private.fail('PT422', 'BAD_VALUE'); end if;
  perform comments_private.touch_account(v_target);
  select role into v_target_role from comments_private.account_roles where user_key = v_target;
  select role into v_caller_role from comments_private.account_roles where user_key = v_uid;
  if v_target_role = 'admin' or (v_target_role = 'mod' and v_caller_role <> 'admin') then
    perform comments_private.fail('PT403', 'NOT_ALLOWED');
  end if;
  perform comments_private.set_ban(v_target, case when p_days is null then 'infinity'::timestamptz
                                                  else now() + make_interval(days => p_days) end);
  perform comments_private.log_action(v_uid, 'ban', v_target, coalesce(p_days::text || ' days', 'permanent') || coalesce(': ' || p_note, ''));
end;
$$;

create or replace function sync_api.comments_mod_unban(p_account_ref text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  perform comments_private.require_mod(v_uid);
  perform comments_private.set_ban(p_account_ref, null);
  perform comments_private.log_action(v_uid, 'unban', p_account_ref);
end;
$$;

create or replace function sync_api.comments_mod_banned()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.require_mod(comments_private.uid());
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'account_ref', a.user_key,
      'until', case when a.comment_banned_until = 'infinity' then null else a.comment_banned_until end,
      'permanent', a.comment_banned_until = 'infinity',
      'username', (select username from comments_private.usernames un where un.user_key = a.user_key))
      order by a.comment_banned_until)
    from (select * from comments_private.account_roles where comment_banned_until > now() limit 200) a), '[]'::jsonb);
end;
$$;

-- Who is behind a comment: only mods and admins can see this.
create or replace function sync_api.comments_mod_account(p_id bigint)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_target text;
begin
  perform comments_private.require_mod(comments_private.uid());
  select user_key into v_target from comments_private.comments where id = p_id;
  if v_target is null then perform comments_private.fail('PT422', 'NOT_ALLOWED'); end if;
  return jsonb_build_object(
    'account_ref', v_target,
    'role', coalesce((select role from comments_private.account_roles where user_key = v_target), 'user'),
    'banned_until', (select case when comment_banned_until > now() and comment_banned_until <> 'infinity' then comment_banned_until end
                     from comments_private.account_roles where user_key = v_target),
    'banned', coalesce((select comment_banned_until > now() from comments_private.account_roles where user_key = v_target), false),
    'username', (select username from comments_private.usernames where user_key = v_target),
    'profiles', (select coalesce(jsonb_agg(jsonb_build_object('id', profile_id, 'name', name)), '[]'::jsonb)
                 from sync_api.viewer_profiles where user_key = v_target),
    'identities', (select coalesce(jsonb_agg(provider), '[]'::jsonb) from comments_private.verified_identities where user_key = v_target),
    'comments', (select count(*) from comments_private.comments where user_key = v_target),
    'reports_against', (select coalesce(sum(report_count), 0) from comments_private.comments where user_key = v_target));
end;
$$;

-- The earlier versions of an edited comment.
create or replace function sync_api.comments_mod_edits(p_id bigint)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.require_mod(comments_private.uid());
  return coalesce((select jsonb_agg(jsonb_build_object('body', old_body, 'at', edited_at) order by edited_at)
                   from comments_private.comment_edits where comment_id = p_id), '[]'::jsonb);
end;
$$;

-- ---------- admins ----------

-- Find accounts by profile name, to pick a mod.
create or replace function sync_api.comments_admin_find(p_name text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.require_admin(comments_private.uid());
  if char_length(btrim(coalesce(p_name, ''))) < 2 then perform comments_private.fail('PT422', 'BAD_VALUE'); end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('account_ref', x.user_key, 'username', x.username, 'role', x.role))
    from (select un.user_key, un.username, coalesce(ar.role, 'user') as role
          from comments_private.usernames un
          left join comments_private.account_roles ar on ar.user_key = un.user_key
          where un.username ilike '%' || regexp_replace(btrim(p_name), '([\\%_])', '\\\1', 'g') || '%'
          order by un.username limit 20) x), '[]'::jsonb);
end;
$$;

-- Admins only make or remove mods. A new admin is a manual database change, so one hijacked admin can't hand out admin.
create or replace function sync_api.comments_admin_set_role(p_account_ref text, p_role text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_current text;
begin
  perform comments_private.require_admin(v_uid);
  if p_role not in ('user', 'mod') then perform comments_private.fail('PT422', 'BAD_VALUE'); end if;
  perform comments_private.touch_account(p_account_ref);
  select role into v_current from comments_private.account_roles where user_key = p_account_ref;
  if v_current = 'admin' then perform comments_private.fail('PT403', 'NOT_ALLOWED'); end if;
  update comments_private.account_roles set role = p_role where user_key = p_account_ref;
  perform comments_private.log_action(v_uid, 'set_role', p_account_ref, p_role);
end;
$$;

-- Kill switch. p_subject: one thread ('mal:1:ep:2'), a show ('mal:1' or 'tmdb:tv:5') or '*' for everything.
create or replace function sync_api.comments_admin_pause(p_subject text, p_on boolean default true)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  perform comments_private.require_admin(v_uid);
  if p_subject <> '*' and not comments_private.valid_subject(p_subject)
     and p_subject !~ '^(mal:[0-9]+|tmdb:tv:[0-9]+)$' then
    perform comments_private.fail('PT422', 'BAD_SUBJECT');
  end if;
  if p_on then
    insert into comments_private.comment_flags (subject_key, created_by) values (p_subject, v_uid) on conflict do nothing;
  else
    delete from comments_private.comment_flags where subject_key = p_subject;
  end if;
  perform comments_private.log_action(v_uid, case when p_on then 'pause' else 'resume' end, p_subject);
end;
$$;

create or replace function sync_api.comments_admin_paused()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.require_admin(comments_private.uid());
  return coalesce((select jsonb_agg(subject_key order by created_at) from comments_private.comment_flags), '[]'::jsonb);
end;
$$;

-- ---------- permissions ----------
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
