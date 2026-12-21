-- A signed-in app user can never delete their default profile (the app already refuses; this is the server's own lock).
-- Admin and cleanup deletes (not the 'authenticated' role) are untouched.
create or replace function sync_private.guard_default_profile_delete()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if old.profile_id = 'default' and current_setting('role', true) = 'authenticated' then
    raise exception 'the default profile cannot be deleted' using errcode = '42501';
  end if;
  return old;
end;
$$;
revoke all on function sync_private.guard_default_profile_delete() from public;
drop trigger if exists guard_default_profile_delete on sync_api.viewer_profiles;
create trigger guard_default_profile_delete before delete on sync_api.viewer_profiles
  for each row execute function sync_private.guard_default_profile_delete();
