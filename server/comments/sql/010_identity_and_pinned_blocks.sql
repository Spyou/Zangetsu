-- Keep identity ownership and the block filter consistent for existing deployments.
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

  -- Different link codes for the same provider identity share one lock.
  perform pg_advisory_xact_lock(hashtext('comments-identity:' || p_provider || ':' || p_id));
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
  if not found and not exists (
    select 1 from comments_private.verified_identities
    where provider = p_provider and provider_id = p_id and user_key = l.user_key
  ) then
    perform comments_private.fail('PT403', 'IDENTITY_TAKEN');
  end if;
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

create or replace function sync_api.comments_list(
  p_subject text, p_sort text default 'top', p_parent bigint default null,
  p_limit integer default 20, p_after jsonb default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_limit integer := least(greatest(coalesce(p_limit, 20), 1), 50);
  v_ids bigint[];
  v_more boolean;
  v_last record;
  v_pinned jsonb := '[]'::jsonb;
begin
  if not comments_private.valid_subject(p_subject) then
    perform comments_private.fail('PT422', 'BAD_SUBJECT');
  end if;

  if p_parent is not null then
    v_ids := array(
      select c.id from comments_private.comments c
      where c.subject_key = p_subject and c.parent_id = p_parent and c.status = 'visible'
        and not exists (select 1 from comments_private.blocks b
                        where b.blocker_key = v_uid and b.blocked_key = c.user_key)
        and (p_after is null or (c.created_at, c.id) >
             ((p_after->>'t')::timestamptz, (p_after->>'id')::bigint))
      order by c.created_at, c.id limit v_limit + 1);
  elsif p_sort = 'new' then
    v_ids := array(
      select c.id from comments_private.comments c
      where c.subject_key = p_subject and c.parent_id is null and c.status = 'visible' and not c.pinned
        and not exists (select 1 from comments_private.blocks b
                        where b.blocker_key = v_uid and b.blocked_key = c.user_key)
        and (p_after is null or (c.created_at, c.id) <
             ((p_after->>'t')::timestamptz, (p_after->>'id')::bigint))
      order by c.created_at desc, c.id desc limit v_limit + 1);
  else
    v_ids := array(
      select c.id from comments_private.comments c
      where c.subject_key = p_subject and c.parent_id is null and c.status = 'visible' and not c.pinned
        and not exists (select 1 from comments_private.blocks b
                        where b.blocker_key = v_uid and b.blocked_key = c.user_key)
        and (p_after is null or (c.vote_score, c.id) <
             ((p_after->>'s')::integer, (p_after->>'id')::bigint))
      order by c.vote_score desc, c.id desc limit v_limit + 1);
  end if;

  v_more := coalesce(array_length(v_ids, 1), 0) > v_limit;
  if v_more then v_ids := v_ids[1:v_limit]; end if;

  if p_parent is null and p_after is null then
    v_pinned := comments_private.render(array(
      select c.id from comments_private.comments c
      where c.subject_key = p_subject and c.parent_id is null and c.status = 'visible' and c.pinned
        and not exists (select 1 from comments_private.blocks b
                        where b.blocker_key = v_uid and b.blocked_key = c.user_key)
      order by c.created_at desc), v_uid);
  end if;

  select c.created_at, c.vote_score, c.id into v_last
    from comments_private.comments c where c.id = v_ids[array_length(v_ids, 1)];

  return jsonb_build_object(
    'paused', comments_private.is_paused(p_subject),
    'pinned', v_pinned,
    'items', comments_private.render(v_ids, v_uid),
    'next', case when v_more then
      jsonb_build_object('t', v_last.created_at, 's', v_last.vote_score, 'id', v_last.id) end);
end;
$$;

notify pgrst, 'reload schema';
