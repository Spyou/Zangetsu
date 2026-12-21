-- A comment that enough reports hide automatically now tells its author ("moderation" notice, detail 'reported'),
-- like the moderator and AI hides do. Same function as sql/002 plus one call; nothing else changes.
-- One notice per hide: the key includes the last restore, so a restored comment that is hidden again tells again.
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
    begin
      perform comments_private.enqueue_note(c.user_key, 'moderation', p_id, p_id, c.subject_key, null, 'reported',
                                            'mod:reported:' || p_id || ':' || coalesce(c.restored_at::text, '-'));
    exception when others then null;     -- a notice that fails must never undo the hide
    end;
  end if;
end;
$$;

revoke all on function sync_api.comments_report(bigint, text) from public;
grant execute on function sync_api.comments_report(bigint, text) to authenticated;
notify pgrst, 'reload schema';
