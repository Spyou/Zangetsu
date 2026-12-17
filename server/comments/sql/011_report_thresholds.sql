-- Queue a comment at three distinct reports and auto-hide regular members at five.
insert into comments_private.settings (key, value) values
  ('report_queue_at', 3), ('report_hide_at', 5)
on conflict (key) do update set value = excluded.value;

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
        'reasons', coalesce((select jsonb_object_agg(x.reason, x.n) from (
            select reason, count(*) n from comments_private.reports
            where comment_id = c.id group by reason) x), '{}'::jsonb)) order by r.ord)
      from jsonb_array_elements(comments_private.render(v_ids, v_uid)) with ordinality r(item, ord)
      join comments_private.comments c on c.id = (r.item->>'id')::bigint), '[]'::jsonb),
    'next', case when v_more then to_jsonb(v_ids[array_length(v_ids, 1)]) end);
end;
$$;

notify pgrst, 'reload schema';
