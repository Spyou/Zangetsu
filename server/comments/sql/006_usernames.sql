-- Comments: the public username. Needs 001, 002, 005.
-- One unique username per account (not per profile). It is what other people see on comments.
-- Setting it needs a verified account, so names can't be squatted in bulk.

insert into comments_private.settings (key, value) values ('username_change_days', 30) on conflict do nothing;

-- Unique after the same clean-up the word filter uses (case, dots, underscores and look-alike characters dropped),
-- so 'kira.', 'K1ra' and 'ki_ra' can't sit next to a staff member called 'Kira'.
create unique index if not exists usernames_unique_norm on comments_private.usernames (comments_private.norm(username));

create or replace function sync_api.comments_set_username(p_name text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_name text := btrim(coalesce(p_name, ''));
  v_old comments_private.usernames;
  v_other comments_private.usernames;
begin
  perform comments_private.touch_account(v_uid);
  perform comments_private.require_verified(v_uid);
  perform pg_advisory_xact_lock(hashtext('username'));   -- one rename at a time: uniqueness is checked below
  if v_name !~ '^[A-Za-z0-9][A-Za-z0-9_.]{1,18}[A-Za-z0-9]$' or v_name ~ '[_.]{2}' then
    perform comments_private.fail('PT422', 'USERNAME_INVALID');
  end if;
  if not comments_private.name_allowed(v_name, v_uid) or comments_private.word_check(v_name) is not null
     or comments_private.word_check(regexp_replace(v_name, '[_.]', ' ', 'g')) is not null then      -- '_' counts as a letter to the word rule
    perform comments_private.fail('PT403', 'USERNAME_NOT_ALLOWED');
  end if;

  select * into v_old from comments_private.usernames where user_key = v_uid;
  if found and lower(v_old.username) <> lower(v_name)
     and v_old.changed_at > now() - make_interval(days => comments_private.setting('username_change_days')) then
    perform comments_private.fail('PT403', 'USERNAME_CHANGE_LOCKED', v_old.changed_at::text);
  end if;

  select * into v_other from comments_private.usernames
    where comments_private.norm(username) = comments_private.norm(v_name) and user_key <> v_uid;
  if found then
    if comments_private.account_exists(v_other.user_key) then
      perform comments_private.fail('PT409', 'USERNAME_TAKEN');
    end if;
    delete from comments_private.usernames where user_key = v_other.user_key;      -- that account is gone: free the name
  end if;

  insert into comments_private.usernames (user_key, username) values (v_uid, v_name)
  on conflict (user_key) do update set username = excluded.username,
    changed_at = case when lower(comments_private.usernames.username) = lower(excluded.username)
                      then comments_private.usernames.changed_at else now() end;
  return jsonb_build_object('username', v_name);
end;
$$;

create or replace function sync_api.comments_username_free(p_name text)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.uid();
  return not exists (
    select 1 from comments_private.usernames un
    where comments_private.norm(un.username) = comments_private.norm(btrim(coalesce(p_name, '')))
      and un.user_key <> comments_private.uid() and comments_private.account_exists(un.user_key));
end;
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
