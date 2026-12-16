-- Comments: tables. Run after the sync migrations, on the same database.
-- Nothing here is exposed to the app directly. The app only calls the
-- sync_api.comments_* functions (002), which do every check in one transaction.

create schema if not exists comments_private;
revoke all on schema comments_private from public;

-- One row per account, created the first time the account touches comments.
-- The role lives here, never in the login token's editable user data.
create table if not exists comments_private.account_roles (
  user_key text primary key,
  role text not null default 'user' check (role in ('user', 'mod', 'admin')),
  comment_banned_until timestamptz,          -- 'infinity' = permanent
  rules_accepted_at timestamptz,
  verified_at timestamptz,                   -- set when a Discord or Telegram identity is linked (link_identity in 005)
  created_at timestamptz not null default now()
);

create table if not exists comments_private.comments (
  id bigint generated always as identity primary key,
  user_key text not null,
  profile_id text not null,
  app_id text not null default 'zangetsu',
  subject_key text not null check (char_length(subject_key) <= 120),
  parent_id bigint references comments_private.comments (id),
  body text not null check (char_length(body) between 1 and 500),
  status text not null default 'visible' check (status in ('visible', 'hidden', 'deleted')),
  is_spoiler boolean not null default false,
  pinned boolean not null default false,
  needs_review boolean not null default false,   -- soft word match: stays visible, waits in the mod queue
  vote_score integer not null default 0,
  reply_count integer not null default 0,
  report_count integer not null default 0,
  restored_at timestamptz,                       -- reports before this no longer count towards auto-hide
  created_at timestamptz not null default now(),
  edited_at timestamptz
);
create index if not exists comments_by_subject_new on comments_private.comments
  (subject_key, created_at desc, id desc) where parent_id is null and status = 'visible';
create index if not exists comments_by_subject_top on comments_private.comments
  (subject_key, vote_score desc, id desc) where parent_id is null and status = 'visible';
create index if not exists comments_by_parent on comments_private.comments
  (parent_id, created_at, id) where parent_id is not null;
create index if not exists comments_by_show on comments_private.comments
  (subject_key text_pattern_ops) where status = 'visible';
create index if not exists comments_pinned on comments_private.comments (subject_key) where pinned;
create index if not exists comments_by_user on comments_private.comments (user_key, created_at desc);

-- Visible comments per thread, kept up to date by a trigger, so a show's counts are a tiny read.
create table if not exists comments_private.thread_counts (
  subject_key text primary key,
  n integer not null default 0
);
create index if not exists thread_counts_prefix on comments_private.thread_counts (subject_key text_pattern_ops);

create table if not exists comments_private.comment_edits (
  comment_id bigint not null references comments_private.comments (id),
  old_body text not null,
  edited_at timestamptz not null default now()
);

create table if not exists comments_private.votes (
  comment_id bigint not null references comments_private.comments (id),
  user_key text not null,
  value smallint not null check (value in (1, -1)),
  primary key (comment_id, user_key)
);

create table if not exists comments_private.reports (
  comment_id bigint not null references comments_private.comments (id),
  reporter_key text not null,
  reason text not null check (reason in ('spam', 'spoiler', 'abuse', 'other')),
  created_at timestamptz not null default now(),
  primary key (comment_id, reporter_key)
);

-- Blocking hides that whole account, so the person can't come back under another profile.
create table if not exists comments_private.blocks (
  blocker_key text not null,
  blocked_key text not null,
  primary key (blocker_key, blocked_key)
);

-- A ban remembered by identity (a hash of provider + id), so it survives the account being deleted.
create table if not exists comments_private.ban_records (
  identity_hash text primary key,
  comment_banned_until timestamptz not null
);

-- One Discord or Telegram identity can verify one account only.
create table if not exists comments_private.verified_identities (
  provider text not null check (provider in ('discord', 'telegram')),
  provider_id text not null,
  user_key text not null,
  created_at timestamptz not null default now(),
  primary key (provider, provider_id)
);
create index if not exists verified_identities_by_user on comments_private.verified_identities (user_key);

-- One-time codes that tie a Discord/Telegram login back to the app account that asked for it.
create table if not exists comments_private.link_codes (
  code_hash text primary key,
  user_key text not null,
  provider text not null check (provider in ('discord', 'telegram')),
  created_at timestamptz not null default now(),
  used_at timestamptz
);
create index if not exists link_codes_by_user on comments_private.link_codes (user_key, created_at desc);

-- The public name on comments: one per account. Uniqueness (ignoring case and look-alikes) is added in 006.
create table if not exists comments_private.usernames (
  user_key text primary key,
  username text not null,
  changed_at timestamptz not null default now()
);

create table if not exists comments_private.mod_log (
  id bigint generated always as identity primary key,
  actor_key text not null,
  action text not null,
  target text,
  note text,
  created_at timestamptz not null default now()
);

-- Kill switch: a show prefix ('mal:123'), one thread ('mal:123:ep:5') or '*' for everything.
create table if not exists comments_private.comment_flags (
  subject_key text primary key,
  created_by text not null,
  created_at timestamptz not null default now()
);

-- Tunable numbers, changeable on the server without an app release.
create table if not exists comments_private.settings (
  key text primary key,
  value integer not null
);
insert into comments_private.settings (key, value) values
  ('per_minute', 5), ('per_day', 30),
  ('new_per_minute', 2), ('new_account_hours', 24),
  ('edit_minutes', 15), ('report_hide_at', 3), ('max_links', 1)
on conflict do nothing;

-- Word filter. 'hard' rejects the comment; 'soft' keeps it visible and queues it for a mod.
-- loose = match inside a word after stripping spaces and look-alike characters.
-- The list itself is data, filled on the server, never kept in the repo.
create table if not exists comments_private.word_rules (
  id bigint generated always as identity primary key,
  pattern text not null,
  kind text not null check (kind in ('hard', 'soft')),
  loose boolean not null default false
);

-- Profile names that look official. exact = whole name only, otherwise "contains".
create table if not exists comments_private.blocked_names (
  name text primary key,
  exact boolean not null default false
);
insert into comments_private.blocked_names (name, exact) values
  ('admin', false), ('moderator', false), ('staff', false), ('zangetsu', false),
  ('support', false), ('owner', false), ('mod', true), ('captain', true), ('home', true)
on conflict do nothing;

-- No grants on purpose: only the security-definer functions in 002 can touch these.
