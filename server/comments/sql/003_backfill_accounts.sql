-- Run once when comments go live. Accounts that already exist get their real age
-- (their oldest profile, written before comments existed), so they are not treated as new.
-- After this, a new account's age starts the first time it touches comments and can't be faked.
insert into comments_private.account_roles (user_key, created_at)
select user_key, min(created_at) from sync_api.viewer_profiles group by user_key
on conflict do nothing;

-- Same for the per-thread counts (a no-op on a fresh install).
insert into comments_private.thread_counts (subject_key, n)
select subject_key, count(*) from comments_private.comments where status = 'visible' group by subject_key
on conflict (subject_key) do update set n = excluded.n;
