-- Comments: remember a ban against the verified email, so deleting the account and signing up again
-- with the same email brings the ban back. Needs 001, 002 and 004.
-- Only a hash is kept. The hash is of the email in a normal form: lowercase, no +tag, no dots for gmail.
-- (A plain hash can be guessed for common emails, but this table is not reachable by the app.)

alter table comments_private.account_roles add column if not exists email_hash text;
create index if not exists account_roles_email_hash on comments_private.account_roles (email_hash) where email_hash is not null;

create or replace function comments_private.email_hash(p_email text)
returns text language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(
    case when split_part(lower(btrim(p_email)), '@', 2) in ('gmail.com', 'googlemail.com')
         then replace(split_part(split_part(lower(btrim(p_email)), '@', 1), '+', 1), '.', '') || '@gmail.com'
         else split_part(split_part(lower(btrim(p_email)), '@', 1), '+', 1) || '@' || split_part(lower(btrim(p_email)), '@', 2)
    end, 'UTF8')), 'hex');
$$;

-- Called by our own verification step once the person has proven they own the email. Never by the app.
drop function if exists comments_private.mark_email_verified(text);
create or replace function comments_private.mark_email_verified(p_uid text, p_email text)
returns void language plpgsql set search_path = '' as $$
declare
  v_hash text := comments_private.email_hash(p_email);
  v_ban timestamptz;
begin
  if p_email is null or position('@' in p_email) < 2 then
    perform comments_private.fail('PT422', 'BAD_VALUE');
  end if;
  select comment_banned_until into v_ban from comments_private.ban_records
    where email_hash = v_hash and comment_banned_until > now();
  insert into comments_private.account_roles (user_key, email_verified_at, email_hash, comment_banned_until)
  values (p_uid, now(), v_hash, v_ban)
  on conflict (user_key) do update set
    email_verified_at = coalesce(comments_private.account_roles.email_verified_at, now()),
    email_hash = v_hash,
    comment_banned_until = case
      when v_ban is null then comments_private.account_roles.comment_banned_until
      else greatest(v_ban, coalesce(comments_private.account_roles.comment_banned_until, v_ban)) end;
end;
$$;

-- Keeps ban_records in step with the account: a ban/unban of a verified account is remembered by email.
create or replace function comments_private.remember_ban()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.email_hash is null then return null; end if;
  if new.comment_banned_until is not null and new.comment_banned_until > now() then
    insert into comments_private.ban_records (email_hash, comment_banned_until)
    values (new.email_hash, new.comment_banned_until)
    on conflict (email_hash) do update set comment_banned_until = excluded.comment_banned_until;
  else
    delete from comments_private.ban_records where email_hash = new.email_hash;
  end if;
  return null;
end;
$$;
drop trigger if exists remember_ban on comments_private.account_roles;
create trigger remember_ban after insert or update of comment_banned_until, email_hash on comments_private.account_roles
  for each row execute function comments_private.remember_ban();

revoke all on all functions in schema comments_private from public;
