-- Second opinion on new comments from an outside text-safety service. It only ever FLAGS: a comment it dislikes keeps
-- its place and waits in the moderators' review queue (needs_review), exactly like a "soft" word. Nothing is hidden
-- or blocked by it. The worker (ai_review_service.py) runs as the limited role comments_ai and can do two things:
-- list comments that still need checking, and record a result.
create table if not exists comments_private.ai_checks (
  comment_id bigint primary key references comments_private.comments (id) on delete cascade,
  checked_at timestamptz not null default now(),   -- the version of the text that was checked (see ai_pending.seen)
  flagged boolean not null,
  category text,
  score real
);
revoke all on comments_private.ai_checks from public;

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'comments_ai') then
    create role comments_ai nologin;
  end if;
end;
$$;

-- (Re-runnable while this is still being built: drop the older shapes first. Nothing depends on them.)
drop function if exists comments_private.ai_pending(integer);
drop function if exists comments_private.ai_record(bigint, boolean, text, real);

-- Visible comments never checked, or edited since the last check (so an edit can't smuggle text past it).
-- Recent only: a backlog older than 2 days is not worth sending anywhere.
create or replace function comments_private.ai_pending(p_limit integer)
returns table (id bigint, body text, seen timestamptz) language sql stable security definer set search_path = '' as $$
  -- seen = which version of the text is being sent (its last edit, or its creation). The worker hands it back to
  -- ai_record, so an edit made while the check is in flight is still newer than what was checked.
  select c.id, c.body, coalesce(c.edited_at, c.created_at)
  from comments_private.comments c
  left join comments_private.ai_checks a on a.comment_id = c.id
  where c.status = 'visible'
    and c.created_at > now() - interval '2 days'
    and char_length(c.body) >= 3
    and (a.comment_id is null or (c.edited_at is not null and c.edited_at > a.checked_at))
  order by c.id
  limit least(greatest(coalesce(p_limit, 20), 1), 50);
$$;

create or replace function comments_private.ai_record(p_id bigint, p_flagged boolean, p_category text, p_score real,
                                                       p_seen timestamptz)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_id is null then return; end if;
  insert into comments_private.ai_checks (comment_id, checked_at, flagged, category, score)
  values (p_id, coalesce(p_seen, now()), coalesce(p_flagged, false), left(p_category, 40), p_score)
  on conflict (comment_id) do update
    set checked_at = excluded.checked_at, flagged = excluded.flagged, category = excluded.category, score = excluded.score;
  if p_flagged then
    update comments_private.comments set needs_review = true where id = p_id and status = 'visible';
  end if;
exception when foreign_key_violation then
  null;       -- the comment was deleted while it was being checked
end;
$$;

revoke all on function comments_private.ai_pending(integer) from public;
revoke all on function comments_private.ai_record(bigint, boolean, text, real, timestamptz) from public;
grant usage on schema comments_private to comments_ai;
grant execute on function comments_private.ai_pending(integer) to comments_ai;
grant execute on function comments_private.ai_record(bigint, boolean, text, real, timestamptz) to comments_ai;
