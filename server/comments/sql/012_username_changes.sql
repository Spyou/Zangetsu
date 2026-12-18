-- Existing accounts get the same three immediate changes as newly named accounts.
alter table comments_private.usernames
  add column if not exists immediate_changes_used smallint not null default 0
  check (immediate_changes_used between 0 and 3);

insert into comments_private.settings (key, value) values ('username_change_days', 14)
on conflict (key) do update set value = excluded.value;

create or replace function sync_api.comments_set_username(p_name text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_name text := btrim(coalesce(p_name, ''));
  v_normalized text;
  v_available_at timestamptz;
  v_old comments_private.usernames;
  v_other comments_private.usernames;
begin
  perform comments_private.touch_account(v_uid);
  perform comments_private.require_verified(v_uid);
  if v_name !~ '^[A-Za-z0-9][A-Za-z0-9_.]{1,18}[A-Za-z0-9]$' or v_name ~ '[_.]{2}' then
    perform comments_private.fail('PT422', 'USERNAME_INVALID');
  end if;
  if not comments_private.name_allowed(v_name, v_uid) or comments_private.word_check(v_name) is not null
     or comments_private.word_check(regexp_replace(v_name, '[_.]', ' ', 'g')) is not null then      -- '_' counts as a letter to the word rule
    perform comments_private.fail('PT403', 'USERNAME_NOT_ALLOWED');
  end if;

  perform pg_advisory_xact_lock(hashtext('comments-username-account'), hashtext(v_uid));
  select * into v_old from comments_private.usernames where user_key = v_uid;
  if found then
    if v_old.username = v_name then
      return jsonb_build_object('username', v_name);
    end if;
    v_available_at := v_old.changed_at + make_interval(days => comments_private.setting('username_change_days'));
    if v_old.immediate_changes_used = 3 and v_available_at > now() then
      perform comments_private.fail('PT403', 'USERNAME_CHANGE_LOCKED', v_available_at::text);
    end if;
  end if;

  v_normalized := comments_private.norm(v_name);
  perform pg_advisory_xact_lock(hashtext('comments-username-name'), hashtext(v_normalized));
  select * into v_other from comments_private.usernames
    where comments_private.norm(username) = v_normalized and user_key <> v_uid;
  if found then
    if comments_private.account_exists(v_other.user_key) then
      perform comments_private.fail('PT409', 'USERNAME_TAKEN');
    end if;
    delete from comments_private.usernames where user_key = v_other.user_key;      -- that account is gone: free the name
  end if;

  insert into comments_private.usernames (user_key, username) values (v_uid, v_name)
  on conflict (user_key) do update set username = excluded.username, changed_at = now(),
    immediate_changes_used = least(comments_private.usernames.immediate_changes_used + 1, 3);
  return jsonb_build_object('username', v_name);
end;
$$;

create or replace function sync_api.comments_me()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  a comments_private.account_roles;
  u comments_private.usernames;
begin
  perform comments_private.touch_account(v_uid);
  select * into a from comments_private.account_roles where user_key = v_uid;
  select * into u from comments_private.usernames where user_key = v_uid;
  return jsonb_build_object(
    'role', a.role,
    'verified', a.verified_at is not null,
    'username', u.username,
    'username_changes_remaining', 3 - coalesce(u.immediate_changes_used, 0),
    'username_change_available_at', case when u.immediate_changes_used = 3 then
      u.changed_at + make_interval(days => comments_private.setting('username_change_days')) end,
    'rules_accepted', a.rules_accepted_at is not null,
    'banned', a.comment_banned_until is not null and a.comment_banned_until > now(),
    'banned_until', case when a.comment_banned_until = 'infinity' then null else a.comment_banned_until end,
    'ban_permanent', a.comment_banned_until = 'infinity'
  );
end;
$$;

notify pgrst, 'reload schema';
