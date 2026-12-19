-- The Moderation screen: tab counts, the action log, and what the AI said about a queued comment.
-- Nothing here changes who may do what.

-- How many are waiting in each tab (for the badges). Same conditions as the lists.
create or replace function sync_api.comments_mod_counts()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.require_mod(comments_private.uid());
  return jsonb_build_object(
    'reports', (select count(*) from comments_private.comments c
                where c.status in ('visible', 'hidden') and exists (
                  select 1 from comments_private.reports r
                  where r.comment_id = c.id and r.created_at > coalesce(c.restored_at, '-infinity')
                  offset (comments_private.setting('report_queue_at') - 1))),
    'review',  (select count(*) from comments_private.comments c where c.needs_review and c.status = 'visible'),
    'hidden',  (select count(*) from comments_private.comments c where c.status = 'hidden'),
    'banned',  (select count(*) from comments_private.account_roles where comment_banned_until > now()));
end;
$$;

-- The queue items now say what the AI found (category and score), when it flagged the comment.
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
          where r.comment_id = c.id and r.created_at > coalesce(c.restored_at, '-infinity')
          offset (comments_private.setting('report_queue_at') - 1))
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
        'ai', (select jsonb_build_object('category', a.category, 'score', a.score)
               from comments_private.ai_checks a where a.comment_id = c.id and a.flagged),
        'reasons', coalesce((select jsonb_object_agg(x.reason, x.n) from (
            select reason, count(*) n from comments_private.reports
            where comment_id = c.id group by reason) x), '{}'::jsonb)) order by r.ord)
      from jsonb_array_elements(comments_private.render(v_ids, v_uid)) with ordinality r(item, ord)
      join comments_private.comments c on c.id = (r.item->>'id')::bigint), '[]'::jsonb),
    'next', case when v_more then to_jsonb(v_ids[array_length(v_ids, 1)]) end);
end;
$$;

-- The action log, newest first, admins only. Names and the comment's first words are joined in so a row reads
-- as a sentence ("svoer deleted a comment by SunGodNika").
create or replace function sync_api.comments_mod_log(p_limit integer default 40, p_after bigint default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 40), 1), 100);
  v_rows record;
  v_items jsonb := '[]'::jsonb;
  v_last bigint;
  v_n integer := 0;
  v_more boolean := false;
begin
  perform comments_private.require_admin(comments_private.uid());
  for v_rows in
    select l.id, l.created_at, l.action, l.target, l.note,
           case when l.actor_key = 'ai' then 'AI' else (select username from comments_private.usernames where user_key = l.actor_key) end as actor,
           c.id as comment_id, left(c.body, 80) as body,
           (select username from comments_private.usernames where user_key = c.user_key) as comment_author,
           (select username from comments_private.usernames where user_key = l.target) as account_name
    from comments_private.mod_log l
    left join comments_private.comments c on l.action in ('hide', 'restore', 'dismiss', 'delete', 'pin', 'unpin')
                                          and c.id = case when l.target ~ '^[0-9]{1,18}$' then l.target::bigint end
    where p_after is null or l.id < p_after
    order by l.id desc limit v_limit + 1
  loop
    v_n := v_n + 1;
    if v_n > v_limit then v_more := true; exit; end if;
    v_last := v_rows.id;
    v_items := v_items || jsonb_build_object(
      'id', v_rows.id, 'at', v_rows.created_at, 'action', v_rows.action,
      'actor', coalesce(v_rows.actor, 'someone'),
      'comment_author', v_rows.comment_author, 'body', v_rows.body,
      'account', v_rows.account_name,
      'note', case when v_rows.action in ('set_role', 'ban', 'hide', 'delete') then v_rows.note end,
      'target', case when v_rows.action in ('pause', 'resume') then v_rows.target end);
  end loop;
  return jsonb_build_object('items', v_items, 'next', case when v_more then to_jsonb(v_last) end);
end;
$$;

-- The AI hiding a comment now leaves a row in the log too.
create or replace function comments_private.ai_record(p_id bigint, p_flagged boolean, p_category text, p_score real,
                                                       p_seen timestamptz, p_hide boolean default false)
returns void language plpgsql security definer set search_path = '' as $$
declare v_user text; v_rows integer;
begin
  if p_id is null then return; end if;
  insert into comments_private.ai_checks (comment_id, checked_at, flagged, category, score)
  values (p_id, coalesce(p_seen, now()), coalesce(p_flagged, false) or coalesce(p_hide, false), left(p_category, 40), p_score)
  on conflict (comment_id) do update
    set checked_at = excluded.checked_at, flagged = excluded.flagged, category = excluded.category, score = excluded.score;
  if coalesce(p_flagged, false) or coalesce(p_hide, false) then
    select user_key into v_user from comments_private.comments where id = p_id;
    if coalesce(p_hide, false) and not comments_private.is_staff(v_user) then
      update comments_private.comments set status = 'hidden', needs_review = true where id = p_id and status = 'visible';
      get diagnostics v_rows = row_count;
      if v_rows > 0 then
        perform comments_private.log_action('ai', 'hide', p_id::text, left(p_category, 40) || ' ' || round((p_score * 100)::numeric) || '%');
      end if;
    else
      update comments_private.comments set needs_review = true where id = p_id and status = 'visible';
    end if;
  end if;
exception when foreign_key_violation then
  null;       -- the comment was deleted while it was being checked
end;
$$;

revoke all on function comments_private.ai_record(bigint, boolean, text, real, timestamptz, boolean) from public;
grant execute on function comments_private.ai_record(bigint, boolean, text, real, timestamptz, boolean) to comments_ai;

do $$
declare f text;
begin
  for f in select p.oid::regprocedure::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'sync_api' and p.proname in ('comments_mod_counts', 'comments_mod_log', 'comments_mod_queue')
  loop
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end;
$$;

notify pgrst, 'reload schema';
