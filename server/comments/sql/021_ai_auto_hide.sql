-- The second-opinion check may now HIDE a comment, not only flag it, when the outside service is very sure (see
-- HIDE_AT in ai_review_service.py). It hides the same way a pile of reports does: status 'hidden', so it shows in
-- the moderators' "hidden" list and "restore" puts it back. Like the report auto-hide, it never hides staff.
drop function if exists comments_private.ai_record(bigint, boolean, text, real, timestamptz);

create or replace function comments_private.ai_record(p_id bigint, p_flagged boolean, p_category text, p_score real,
                                                       p_seen timestamptz, p_hide boolean default false)
returns void language plpgsql security definer set search_path = '' as $$
declare v_user text;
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
