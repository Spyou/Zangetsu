-- Comments: proof of a real person with a Discord or Telegram identity. Needs 001, 002, 004.
--
-- How it works:
--  1. The app calls sync_api.comments_start_link('discord' | 'telegram') and gets a one-time code tied to the signed-in account.
--  2. The person goes through Discord (login page) or Telegram (a bot link carrying the code). Our small service
--     (verify_service.py) learns their Discord/Telegram id and calls comments_private.link_identity(code, provider, id).
--  3. The account is marked verified. One Discord/Telegram id can verify one account only, and a ban is remembered
--     against that id, so a new account with the same Discord/Telegram is banned too.
-- Only the service's database role can call link_identity. The app can't.

create or replace function comments_private.identity_hash(p_provider text, p_id text)
returns text language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(p_provider || ':' || p_id, 'UTF8')), 'hex');
$$;

-- An account is gone when none of its profiles are left (the app can't delete the default profile).
create or replace function comments_private.account_exists(p_uid text)
returns boolean language sql stable set search_path = '' as $$
  select exists (select 1 from sync_api.viewer_profiles where user_key = p_uid);
$$;

-- Sets or clears an account's comment ban and keeps ban_records in step, so the ban follows its identities.
create or replace function comments_private.set_ban(p_uid text, p_until timestamptz)
returns void language plpgsql set search_path = '' as $$
begin
  perform comments_private.touch_account(p_uid);
  update comments_private.account_roles set comment_banned_until = p_until where user_key = p_uid;
  if p_until is not null and p_until > now() then
    insert into comments_private.ban_records (identity_hash, comment_banned_until)
    select comments_private.identity_hash(provider, provider_id), p_until
    from comments_private.verified_identities where user_key = p_uid
    on conflict (identity_hash) do update set comment_banned_until = excluded.comment_banned_until;
  else
    delete from comments_private.ban_records where identity_hash in (
      select comments_private.identity_hash(provider, provider_id)
      from comments_private.verified_identities where user_key = p_uid);
  end if;
end;
$$;

create or replace function sync_api.comments_start_link(p_provider text)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_code text;
begin
  if p_provider not in ('discord', 'telegram') then perform comments_private.fail('PT422', 'BAD_VALUE'); end if;
  perform comments_private.touch_account(v_uid);
  perform pg_advisory_xact_lock(hashtext('link:' || v_uid));
  delete from comments_private.link_codes where created_at < now() - interval '1 day';
  if (select count(*) from comments_private.link_codes
      where user_key = v_uid and created_at > now() - interval '1 hour') >= 5 then
    perform comments_private.fail('PT429', 'RATE_LIMIT');
  end if;
  v_code := replace(gen_random_uuid()::text, '-', '');
  insert into comments_private.link_codes (code_hash, user_key, provider)
  values (encode(sha256(convert_to(v_code, 'UTF8')), 'hex'), v_uid, p_provider);
  return v_code;
end;
$$;

-- Called by the verify service only (its own database role), never by the app.
create or replace function comments_private.link_identity(p_code text, p_provider text, p_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_hash text := encode(sha256(convert_to(coalesce(p_code, ''), 'UTF8')), 'hex');
  l comments_private.link_codes;
  v_owner text;
  v_ban timestamptz;
begin
  if p_provider not in ('discord', 'telegram') or coalesce(p_id, '') !~ '^[0-9A-Za-z_.-]{1,64}$' then
    perform comments_private.fail('PT422', 'BAD_VALUE');
  end if;
  select * into l from comments_private.link_codes where code_hash = v_hash for update;
  if not found or l.used_at is not null or l.provider <> p_provider
     or l.created_at < now() - interval '10 minutes' then
    perform comments_private.fail('PT403', 'LINK_CODE_INVALID');
  end if;

  select user_key into v_owner from comments_private.verified_identities
    where provider = p_provider and provider_id = p_id;
  if v_owner is not null and v_owner <> l.user_key then
    if comments_private.account_exists(v_owner) then
      perform comments_private.fail('PT403', 'IDENTITY_TAKEN');
    end if;
    delete from comments_private.verified_identities where provider = p_provider and provider_id = p_id;  -- its account is gone
  end if;

  insert into comments_private.verified_identities (provider, provider_id, user_key)
  values (p_provider, p_id, l.user_key) on conflict do nothing;
  update comments_private.link_codes set used_at = now() where code_hash = v_hash;

  select comment_banned_until into v_ban from comments_private.ban_records
    where identity_hash = comments_private.identity_hash(p_provider, p_id) and comment_banned_until > now();
  perform comments_private.touch_account(l.user_key);
  update comments_private.account_roles
    set verified_at = coalesce(verified_at, now()),
        comment_banned_until = case when v_ban is null then comment_banned_until
                                    else greatest(v_ban, coalesce(comment_banned_until, v_ban)) end
    where user_key = l.user_key;
  -- an account that is banned right now carries the ban to every identity it links, so a second Discord/Telegram
  -- can't be used later to start a clean account
  select comment_banned_until into v_ban from comments_private.account_roles
    where user_key = l.user_key and comment_banned_until > now();
  if v_ban is not null then perform comments_private.set_ban(l.user_key, v_ban); end if;
end;
$$;

-- The verify service connects as this role. Give it a login (password or socket mapping) when deploying.
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'comments_verifier') then
    create role comments_verifier nologin;
  end if;
end;
$$;
revoke all on all functions in schema comments_private from public;
revoke all on function sync_api.comments_start_link(text) from public;
grant execute on function sync_api.comments_start_link(text) to authenticated;
grant usage on schema comments_private to comments_verifier;
grant execute on function comments_private.link_identity(text, text, text) to comments_verifier;
notify pgrst, 'reload schema';
