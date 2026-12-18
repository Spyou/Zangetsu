-- Manga, manhwa, manhua and novels that have no MAL page hang their comments on a MangaBaka id:
-- 'mb:ID:ch:N' for a chapter, 'mb:ID' for the whole series (counts, pause). MAL stays the first choice.

create or replace function comments_private.valid_subject(p_subject text)
returns boolean language sql immutable set search_path = '' as $$
  select p_subject ~ '^(mal:[0-9]{1,9}:(ep|ch):[0-9]{1,6}(\.[0-9]{1,3})?|mb:[0-9]{1,9}:ch:[0-9]{1,6}(\.[0-9]{1,3})?|tmdb:tv:[0-9]{1,9}:s[0-9]{1,4}e[0-9]{1,5}|tmdb:movie:[0-9]{1,9})$';
$$;

create or replace function sync_api.comments_counts(p_show text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform comments_private.uid();
  if p_show !~ '^(mal:[0-9]{1,9}|mb:[0-9]{1,9}|tmdb:tv:[0-9]{1,9})$' then
    perform comments_private.fail('PT422', 'BAD_SUBJECT');
  end if;
  return coalesce((
    select jsonb_object_agg(t.subject_key, t.n) from comments_private.thread_counts t
    where t.subject_key like p_show || ':%' and t.n > 0), '{}'::jsonb);
end;
$$;

create or replace function sync_api.comments_admin_pause(p_subject text, p_on boolean default true)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid text := comments_private.uid();
begin
  perform comments_private.require_admin(v_uid);
  if p_subject <> '*' and not comments_private.valid_subject(p_subject)
     and p_subject !~ '^(mal:[0-9]{1,9}|mb:[0-9]{1,9}|tmdb:tv:[0-9]{1,9})$' then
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

notify pgrst, 'reload schema';
