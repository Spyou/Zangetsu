-- Comments: the functions the app calls (sync_api.comments_*) and their helpers.
-- Every rule is checked here, in one transaction. The app only shows or hides buttons.
-- Errors use PostgREST custom codes: PT401 not signed in, PT403 not allowed,
-- PT422 bad input, PT429 too fast. The message is a short code the app maps to text.

-- ---------- helpers (comments_private) ----------

create or replace function comments_private.fail(p_state text, p_code text, p_detail text default null)
returns void language plpgsql set search_path = '' as $$
begin
  if p_detail is null then
    raise exception using errcode = p_state, message = p_code;
  end if;
  raise exception using errcode = p_state, message = p_code, detail = p_detail;
end;
$$;

create or replace function comments_private.uid()
returns text language plpgsql stable set search_path = '' as $$
declare v text := sync_private.jwt_user_key();
begin
  if v is null or v = '' then
    perform comments_private.fail('PT401', 'NOT_SIGNED_IN');
  end if;
  return v;
end;
$$;

create or replace function comments_private.setting(p_key text)
returns integer language sql stable set search_path = '' as $$
  select value from comments_private.settings where key = p_key;
$$;

-- lowercase, look-alikes mapped (0 1 3 4 5 7 @ $), everything but letters and digits dropped
create or replace function comments_private.norm(p_text text)
returns text language sql immutable set search_path = '' as $$
  select regexp_replace(translate(lower(p_text), '01345@$7', 'oieasast'), '[^a-z0-9]', '', 'g');
$$;

-- first call makes the account's row; later calls do nothing
create or replace function comments_private.touch_account(p_uid text)
returns void language sql set search_path = '' as $$
  insert into comments_private.account_roles (user_key) values (p_uid) on conflict do nothing;
$$;

-- "new" = we first saw this account less than new_account_hours ago.
-- Our own row, never viewer_profiles.created_at: the app can write that column, so it can be faked.
-- (003 gives accounts that already exist their real age.)
create or replace function comments_private.is_new_account(p_uid text)
returns boolean language sql stable set search_path = '' as $$
  select coalesce(
    (select created_at from comments_private.account_roles where user_key = p_uid), now()
  ) > now() - make_interval(hours => comments_private.setting('new_account_hours'));
$$;

create or replace function comments_private.is_staff(p_uid text)
returns boolean language sql stable set search_path = '' as $$
  select exists (select 1 from comments_private.account_roles
                 where user_key = p_uid and role in ('mod', 'admin'));
$$;

create or replace function comments_private.is_paused(p_subject text)
returns boolean language sql stable set search_path = '' as $$
  select exists (
    select 1 from comments_private.comment_flags f
    where f.subject_key = '*' or f.subject_key = p_subject
       or p_subject like f.subject_key || ':%'
  );
$$;

create or replace function comments_private.valid_subject(p_subject text)
returns boolean language sql immutable set search_path = '' as $$
  select p_subject ~ '^(mal:[0-9]+:(ep|ch):[0-9]+(\.[0-9]+)?|tmdb:tv:[0-9]+:s[0-9]+e[0-9]+|tmdb:movie:[0-9]+)$';
$$;

-- null = fine, 'hard' = reject, 'soft' = keep but queue for a mod
create or replace function comments_private.word_check(p_body text)
returns text language sql stable set search_path = '' as $$
  select min(r.kind) from comments_private.word_rules r
  where case when r.loose
          then comments_private.norm(p_body) like '%' || comments_private.norm(r.pattern) || '%'
          else lower(p_body) ~ ('\m' || regexp_replace(lower(r.pattern), '([^a-z0-9 ])', '\\\1', 'g') || '\M')
        end;
$$;

create or replace function comments_private.link_count(p_body text)
returns integer language sql immutable set search_path = '' as $$
  select count(*)::integer from regexp_matches(p_body, '(https?://|www\.)', 'gi');
$$;

-- Strips control, zero-width and direction-override characters and squashes blank lines,
-- so a comment can't hide text, flip the layout or be a tall wall of newlines.
create or replace function comments_private.clean_body(p_text text)
returns text language sql immutable set search_path = '' as $$
  select btrim(regexp_replace(regexp_replace(
    regexp_replace(p_text, '[\u0001-\u0008\u000b\u000c\u000e-\u001f\u007f\u200b-\u200f\u202a-\u202e\u2060-\u2064\u2066-\u2069\ufeff]', '', 'g'),
    '\r\n?', E'\n', 'g'), '\n{3,}', E'\n\n', 'g'));
$$;

-- the checks that apply to the author's profile name
create or replace function comments_private.name_allowed(p_name text, p_uid text)
returns boolean language sql stable set search_path = '' as $$
  select comments_private.is_staff(p_uid) or not exists (
    select 1 from comments_private.blocked_names b
    where case when b.exact then comments_private.norm(p_name) = comments_private.norm(b.name)
               else comments_private.norm(p_name) like '%' || comments_private.norm(b.name) || '%' end
  );
$$;

-- keeps reply_count equal to the number of visible replies
create or replace function comments_private.sync_reply_count()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.parent_id is not null and new.status = 'visible' then
      update comments_private.comments set reply_count = reply_count + 1 where id = new.parent_id;
    end if;
  elsif new.parent_id is not null and old.status is distinct from new.status then
    if old.status = 'visible' then
      update comments_private.comments set reply_count = reply_count - 1 where id = new.parent_id;
    elsif new.status = 'visible' then
      update comments_private.comments set reply_count = reply_count + 1 where id = new.parent_id;
    end if;
  end if;
  return null;
end;
$$;
-- keeps thread_counts equal to the number of visible comments per thread
create or replace function comments_private.sync_thread_count()
returns trigger language plpgsql set search_path = '' as $$
declare v_delta integer;
begin
  if tg_op = 'INSERT' then v_delta := (new.status = 'visible')::integer;
  else v_delta := (new.status = 'visible')::integer - (old.status = 'visible')::integer;
  end if;
  if v_delta <> 0 then
    insert into comments_private.thread_counts as t (subject_key, n) values (new.subject_key, v_delta)
      on conflict (subject_key) do update set n = t.n + v_delta;
  end if;
  return null;
end;
$$;
drop trigger if exists sync_thread_count on comments_private.comments;
create trigger sync_thread_count after insert or update of status on comments_private.comments
  for each row execute function comments_private.sync_thread_count();

drop trigger if exists sync_reply_count on comments_private.comments;
create trigger sync_reply_count after insert or update of status on comments_private.comments
  for each row execute function comments_private.sync_reply_count();

-- Raises unless this account may write a comment as this profile in this thread.
create or replace function comments_private.require_can_write(p_uid text, p_profile text, p_subject text)
returns void language plpgsql set search_path = '' as $$
declare
  v_acct comments_private.account_roles;
  v_prof record;
begin
  select * into v_acct from comments_private.account_roles where user_key = p_uid;
  if v_acct.email_verified_at is null then
    perform comments_private.fail('PT403', 'EMAIL_NOT_VERIFIED');
  end if;
  if v_acct.comment_banned_until is not null and v_acct.comment_banned_until > now() then
    perform comments_private.fail('PT403', 'BANNED',
      case when v_acct.comment_banned_until = 'infinity' then 'permanent'
           else v_acct.comment_banned_until::text end);
  end if;
  select name, is_kids into v_prof from sync_api.viewer_profiles
    where user_key = p_uid and profile_id = p_profile;
  if not found then perform comments_private.fail('PT422', 'NO_PROFILE'); end if;
  if v_prof.is_kids then perform comments_private.fail('PT403', 'KIDS_PROFILE'); end if;
  if not comments_private.name_allowed(v_prof.name, p_uid) then
    perform comments_private.fail('PT403', 'NAME_NOT_ALLOWED');
  end if;
  if v_acct.rules_accepted_at is null then
    perform comments_private.fail('PT403', 'RULES_NOT_ACCEPTED');
  end if;
  if p_subject is not null and comments_private.is_paused(p_subject) then
    perform comments_private.fail('PT403', 'COMMENTS_PAUSED');
  end if;
end;
$$;

-- Raises unless the account is verified (votes and reports need it, a ban does not stop them).
create or replace function comments_private.require_verified(p_uid text)
returns void language plpgsql set search_path = '' as $$
begin
  if not exists (select 1 from comments_private.account_roles
                 where user_key = p_uid and email_verified_at is not null) then
    perform comments_private.fail('PT403', 'EMAIL_NOT_VERIFIED');
  end if;
end;
$$;

-- Turns comment ids into the JSON the app shows, keeping the given order.
create or replace function comments_private.render(p_ids bigint[], p_uid text)
returns jsonb language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(x.item order by x.ord), '[]'::jsonb) from (
    select t.ord, jsonb_build_object(
      'id', c.id,
      'parent_id', c.parent_id,
      'subject_key', c.subject_key,
      'body', c.body,
      'is_spoiler', c.is_spoiler,
      'pinned', c.pinned,
      'score', c.vote_score,
      'reply_count', c.reply_count,
      'created_at', c.created_at,
      'edited_at', c.edited_at,
      'mine', c.user_key = p_uid,
      'my_vote', coalesce(v.value, 0),
      'author', jsonb_build_object(
        'name', case when vp.name is null then '[deleted user]'
                     when comments_private.name_allowed(vp.name, c.user_key) then vp.name
                     else 'Renamed user' end,
        'avatar', vp.avatar,
        'photo_url', vp.photo_url),
      'badge', case when c.profile_id = 'default' and ar.role in ('mod', 'admin') then ar.role end
    ) as item
    from unnest(p_ids) with ordinality as t(id, ord)
    join comments_private.comments c on c.id = t.id
    left join sync_api.viewer_profiles vp on vp.user_key = c.user_key and vp.profile_id = c.profile_id
    left join comments_private.account_roles ar on ar.user_key = c.user_key
    left join comments_private.votes v on v.comment_id = c.id and v.user_key = p_uid
  ) x;
$$;

-- ---------- what the app calls (sync_api) ----------

-- What can this account do right now? Drives the comment box states.
create or replace function sync_api.comments_me()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  a comments_private.account_roles;
begin
  perform comments_private.touch_account(v_uid);
  select * into a from comments_private.account_roles where user_key = v_uid;
  return jsonb_build_object(
    'role', a.role,
    'email_verified', a.email_verified_at is not null,
    'rules_accepted', a.rules_accepted_at is not null,
    'banned', a.comment_banned_until is not null and a.comment_banned_until > now(),
    'banned_until', case when a.comment_banned_until = 'infinity' then null else a.comment_banned_until end,
    'ban_permanent', a.comment_banned_until = 'infinity'
  );
end;
$$;

create or replace function sync_api.comments_accept_rules()
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  perform comments_private.touch_account(v_uid);
  update comments_private.account_roles set rules_accepted_at = coalesce(rules_accepted_at, now())
    where user_key = v_uid;
end;
$$;

-- One thread (p_parent null) or the replies of one comment. p_after is the 'next' value of the previous page.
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

-- Comment counts for every thread of one show, e.g. 'mal:123' or 'tmdb:tv:55'.
create or replace function sync_api.comments_counts(p_show text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.uid();
  if p_show !~ '^(mal:[0-9]+|tmdb:tv:[0-9]+)$' then
    perform comments_private.fail('PT422', 'BAD_SUBJECT');
  end if;
  return coalesce((
    select jsonb_object_agg(t.subject_key, t.n) from comments_private.thread_counts t
    where t.subject_key like p_show || ':%' and t.n > 0), '{}'::jsonb);
end;
$$;

create or replace function sync_api.comments_post(
  p_subject text, p_body text, p_profile_id text default 'default',
  p_spoiler boolean default false, p_parent bigint default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_body text := coalesce(p_body, '');
  v_new boolean;
  v_per_min integer;
  v_links integer;
  v_word text;
  v_root bigint;
  v_parent record;
  v_id bigint;
begin
  perform comments_private.touch_account(v_uid);
  perform pg_advisory_xact_lock(hashtext('comments:' || v_uid));
  if not comments_private.valid_subject(p_subject) then
    perform comments_private.fail('PT422', 'BAD_SUBJECT');
  end if;
  if char_length(v_body) <= 2000 then v_body := comments_private.clean_body(v_body); end if;
  if char_length(v_body) not between 1 and 500 then
    perform comments_private.fail('PT422', 'BODY_LENGTH');
  end if;
  perform comments_private.require_can_write(v_uid, p_profile_id, p_subject);

  v_new := comments_private.is_new_account(v_uid);
  v_per_min := case when v_new then comments_private.setting('new_per_minute')
                    else comments_private.setting('per_minute') end;
  if (select count(*) from comments_private.comments
      where user_key = v_uid and created_at > now() - interval '1 minute') >= v_per_min
     or (select count(*) from comments_private.comments
         where user_key = v_uid and created_at > now() - interval '1 day')
        >= comments_private.setting('per_day') then
    perform comments_private.fail('PT429', 'RATE_LIMIT');
  end if;
  if exists (select 1 from comments_private.comments
             where user_key = v_uid and lower(body) = lower(v_body)
               and created_at > now() - interval '1 day') then
    perform comments_private.fail('PT422', 'DUPLICATE');
  end if;
  v_links := case when v_new then 0 else comments_private.setting('max_links') end;
  if comments_private.link_count(v_body) > v_links then
    perform comments_private.fail('PT422', 'TOO_MANY_LINKS');
  end if;
  v_word := comments_private.word_check(v_body);
  if v_word = 'hard' then perform comments_private.fail('PT422', 'WORD_BLOCKED'); end if;

  if p_parent is not null then
    select id, parent_id, subject_key, status into v_parent
      from comments_private.comments where id = p_parent;
    if not found or v_parent.status <> 'visible' or v_parent.subject_key <> p_subject then
      perform comments_private.fail('PT422', 'BAD_PARENT');
    end if;
    v_root := coalesce(v_parent.parent_id, v_parent.id);   -- replies stay one level deep
  end if;

  insert into comments_private.comments
    (user_key, profile_id, subject_key, parent_id, body, is_spoiler, needs_review)
  values (v_uid, p_profile_id, p_subject, v_root, v_body, coalesce(p_spoiler, false), coalesce(v_word = 'soft', false))
  returning id into v_id;

  return comments_private.render(array[v_id], v_uid) -> 0;
end;
$$;

create or replace function sync_api.comments_edit(p_id bigint, p_body text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_body text := coalesce(p_body, '');
  c comments_private.comments;
  v_word text;
  v_links integer;
begin
  select * into c from comments_private.comments where id = p_id for update;
  if not found or c.user_key <> v_uid or c.status <> 'visible' then
    perform comments_private.fail('PT403', 'NOT_ALLOWED');
  end if;
  if now() > c.created_at + make_interval(mins => comments_private.setting('edit_minutes')) then
    perform comments_private.fail('PT403', 'EDIT_WINDOW_CLOSED');
  end if;
  if char_length(v_body) <= 2000 then v_body := comments_private.clean_body(v_body); end if;
  if char_length(v_body) not between 1 and 500 then
    perform comments_private.fail('PT422', 'BODY_LENGTH');
  end if;
  if (select count(*) from comments_private.comment_edits where comment_id = c.id) >= 5 then
    perform comments_private.fail('PT403', 'EDIT_LIMIT');
  end if;
  perform comments_private.require_can_write(v_uid, c.profile_id, c.subject_key);
  v_links := case when comments_private.is_new_account(v_uid) then 0 else comments_private.setting('max_links') end;
  if comments_private.link_count(v_body) > v_links then
    perform comments_private.fail('PT422', 'TOO_MANY_LINKS');
  end if;
  v_word := comments_private.word_check(v_body);
  if v_word = 'hard' then perform comments_private.fail('PT422', 'WORD_BLOCKED'); end if;

  insert into comments_private.comment_edits (comment_id, old_body) values (c.id, c.body);
  update comments_private.comments
    set body = v_body, edited_at = now(), needs_review = needs_review or coalesce(v_word = 'soft', false)
    where id = c.id;
  return comments_private.render(array[c.id], v_uid) -> 0;
end;
$$;

create or replace function sync_api.comments_delete(p_id bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  update comments_private.comments set status = 'deleted'
    where id = p_id and user_key = v_uid and status in ('visible', 'hidden');
  if not found then perform comments_private.fail('PT403', 'NOT_ALLOWED'); end if;
end;
$$;

-- p_value: 1 up, -1 down, 0 take the vote back
create or replace function sync_api.comments_vote(p_id bigint, p_value integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_old integer;
  c record;
  v_score integer;
begin
  if p_value not in (-1, 0, 1) then perform comments_private.fail('PT422', 'BAD_VALUE'); end if;
  perform comments_private.touch_account(v_uid);
  perform comments_private.require_verified(v_uid);
  select user_key, status into c from comments_private.comments where id = p_id for update;
  if not found or c.status <> 'visible' then perform comments_private.fail('PT403', 'NOT_ALLOWED'); end if;
  if c.user_key = v_uid then perform comments_private.fail('PT403', 'OWN_COMMENT'); end if;

  select value into v_old from comments_private.votes where comment_id = p_id and user_key = v_uid;
  v_old := coalesce(v_old, 0);
  if p_value = 0 then
    delete from comments_private.votes where comment_id = p_id and user_key = v_uid;
  else
    insert into comments_private.votes (comment_id, user_key, value) values (p_id, v_uid, p_value)
      on conflict (comment_id, user_key) do update set value = excluded.value;
  end if;
  update comments_private.comments set vote_score = vote_score + p_value - v_old
    where id = p_id returning vote_score into v_score;
  return jsonb_build_object('score', v_score, 'my_vote', p_value);
end;
$$;

create or replace function sync_api.comments_report(p_id bigint, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  c comments_private.comments;
  v_inserted integer;
begin
  perform comments_private.touch_account(v_uid);
  perform comments_private.require_verified(v_uid);
  if comments_private.is_new_account(v_uid) then
    perform comments_private.fail('PT403', 'ACCOUNT_TOO_NEW');
  end if;
  select * into c from comments_private.comments where id = p_id for update;
  if not found or c.status <> 'visible' then perform comments_private.fail('PT403', 'NOT_ALLOWED'); end if;
  if c.user_key = v_uid then perform comments_private.fail('PT403', 'OWN_COMMENT'); end if;

  insert into comments_private.reports (comment_id, reporter_key, reason) values (p_id, v_uid, p_reason)
    on conflict do nothing;
  get diagnostics v_inserted = row_count;
  if v_inserted = 0 then return; end if;

  update comments_private.comments set report_count = report_count + 1 where id = p_id;
  -- auto-hide: enough different reporters since the last restore, and never staff comments
  if not comments_private.is_staff(c.user_key)
     and (select count(*) from comments_private.reports r
          where r.comment_id = p_id and r.created_at > coalesce(c.restored_at, '-infinity'))
         >= comments_private.setting('report_hide_at') then
    update comments_private.comments set status = 'hidden' where id = p_id;
  end if;
end;
$$;

-- Blocks the account behind a comment. The app never learns who that account is.
create or replace function sync_api.comments_block(p_id bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_uid text := comments_private.uid();
  v_author text;
begin
  select user_key into v_author from comments_private.comments where id = p_id;
  if v_author is null or v_author = v_uid then perform comments_private.fail('PT403', 'NOT_ALLOWED'); end if;
  insert into comments_private.blocks values (v_uid, v_author) on conflict do nothing;
end;
$$;

-- Not callable by the app: our own verification step (email code or link) calls this.
create or replace function comments_private.mark_email_verified(p_uid text)
returns void language sql set search_path = '' as $$
  insert into comments_private.account_roles (user_key, email_verified_at) values (p_uid, now())
  on conflict (user_key) do update set email_verified_at = coalesce(comments_private.account_roles.email_verified_at, now());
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
alter default privileges in schema comments_private revoke execute on functions from public;
notify pgrst, 'reload schema';
