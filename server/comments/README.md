# Comments server

SQL for the Zangetsu comments. Runs on the same database as `server/sync/`, after its migrations.
The app never touches tables; it calls `sync_api.comments_*` through the existing PostgREST.
Every rule (verified email, ban, limits, kids, names, word filter, auto-hide) is checked in these functions.

Apply in order: `sql/001` to `sql/017` (`003_backfill_accounts.sql` is run once when going live: it gives existing accounts their real age
and fills the per-thread counts).
Test: `COMMENTS_TEST_DB=comments_test_1 python3 -m unittest test_comments_sql test_comments_moderation_sql test_comments_identity_sql test_comments_gif_sql test_comments_admin_sql test_comments_hardening_sql test_comments_mangabaka_sql test_comments_profile_sql test_verify_service` (an isolated DB with the sync migrations applied).

## Calls
| Function | Who | What |
|---|---|---|
| `comments_me()` | signed in | role, verified, username, rules accepted, ban state (drives the comment box) |
| `comments_accept_rules()` | signed in | records that the rules were accepted |
| `comments_start_link('discord'/'telegram')` | signed in | a one-time code for the Discord/Telegram verification (5 an hour) |
| `comments_set_username(name)` / `comments_username_free(name)` | verified | pick the public username (3–20 letters, digits, dots or underscores), with 3 immediate changes and then a 14-day cooldown |
| `comments_list(subject, sort 'top'/'new', parent, limit, after)` | signed in | one thread, or the replies of one comment; `pinned` on page 1; `next` = cursor |
| `comments_counts(show)` | signed in | comment count per thread for `mal:<id>`, `mb:<id>` or `tmdb:tv:<id>` |
| `comments_post(subject, body, profile_id, spoiler, parent)` | verified | post or reply (replies stay one level deep) |
| `comments_edit(id, body)` / `comments_delete(id)` | author | edit within 15 min / soft delete |
| `comments_vote(id, 1/-1/0)` | verified | vote; not on your own comment |
| `comments_report(id, reason)` | verified, account over 24h | spam / spoiler / abuse / other; 3 distinct reports reach the queue and 5 auto-hide regular members’ comments |
| `comments_block(id)` | signed in | hides that comment's account for you |

### Moderation (mods and admins only, checked on the server)
| Function | Who | What |
|---|---|---|
| `comments_mod_queue(kind 'reports'/'review'/'hidden', limit, after)` | mod | the queue, with report reasons and the account ref |
| `comments_mod_hide(id)` / `_restore(id)` / `_dismiss(id)` / `_delete(id)` | mod | restore and dismiss wipe earlier reports, so the same reporters can't re-hide it |
| `comments_mod_pin(id, on)` | mod | one pinned root comment per thread |
| `comments_mod_ban(id, days)` / `_unban(ref)` / `_banned()` | mod | ban the account behind a comment (days null = permanent); mods can't ban staff, nobody bans an admin |
| `comments_mod_account(id)` / `_edits(id)` | mod | profiles behind a comment; earlier versions of an edited comment |
| `comments_admin_staff()` / `comments_mod_find(name)` | mod | staff directory and username search with current ban status |
| `comments_mod_set_member_ban(ref, on, days)` | mod | ban or unban regular members from the directory |
| `comments_admin_find(name)` / `_set_role(ref, 'user'/'mod')` | admin | pick mods; a new admin is a manual database change |
| `comments_admin_pause(subject, on)` / `_paused()` | admin | kill switch for a thread, a show (`mal:1`, `mb:1`, `tmdb:tv:5`) or `*` |

Every staff action is written to `mod_log`.

Thread keys: `mal:<id>:ep:<n>`, `mal:<id>:ch:<n>`, `mb:<id>:ch:<n>` (MangaBaka id, only for manga/novels with no MAL page), `tmdb:tv:<id>:s<S>e<E>`, `tmdb:movie:<id>`.

Errors: HTTP 401/403/422/429, with a short code as the message (`NOT_VERIFIED`, `BANNED` (detail = end date or `permanent`),
`KIDS_PROFILE`, `USERNAME_REQUIRED`, `USERNAME_INVALID`, `USERNAME_NOT_ALLOWED`, `USERNAME_TAKEN`, `USERNAME_CHANGE_LOCKED`, `RULES_NOT_ACCEPTED`, `COMMENTS_PAUSED`, `RATE_LIMIT`, `DUPLICATE`, `TOO_MANY_LINKS`, `WORD_BLOCKED`, `BODY_LENGTH`, `BAD_SUBJECT`, `BAD_PARENT`, `NOT_ALLOWED`, `OWN_COMMENT`, `ACCOUNT_TOO_NEW`, `EDIT_WINDOW_CLOSED`, `EDIT_LIMIT`, `LINK_CODE_INVALID`, `IDENTITY_TAKEN`).

## Verification with Discord or Telegram, and ban memory
Free, no mail service. The app never sees the proof; a small service does (`verify_service.py`, standard library only).
1. App: `comments_start_link('discord' | 'telegram')` returns a one-time code tied to the signed-in account (valid 10 minutes).
2. Discord: the app opens `<PUBLIC_BASE>/discord/start?code=<code>`; the person logs in with Discord; the service swaps Discord's
   code for their Discord id. Telegram: the app opens `https://t.me/<bot>?start=<code>`; the person taps Start; Telegram posts the
   message to `<PUBLIC_BASE>/telegram/webhook` (checked with a secret header).
3. The service calls `comments_private.link_identity(code, provider, id)` as the limited database role `comments_verifier`
   (it can run that one function and read nothing). The account is marked verified.
4. The app polls `comments_me()` until `verified` is true, then asks for a username (`comments_set_username`).
One Discord or Telegram id verifies one live account only (an id of a deleted account can be used again). A ban is remembered against a
hash of provider + id, so a new account with the same Discord/Telegram is banned at once; an unban clears it.

Known limits: someone can make extra Discord/Telegram accounts (Telegram needs a phone number, which makes that harder);
a person tricked into opening an attacker's Discord link would burn their own Discord id for that attacker's account.

## Going live (changes production, needs an OK first)
1. Apply sql 001-020 to the sync database (then 003 once).
2. Create a Discord app (redirect `<PUBLIC_BASE>/discord/callback`, scope `identify`) and a Telegram bot (BotFather); set the Telegram
   webhook to `<PUBLIC_BASE>/telegram/webhook` with a secret token.
3. Copy `verify_service.py` to `/opt/zangetsu-comments/`, create the OS user and database login `comments_verifier`, put the three secrets in
   `/etc/zangetsu-comments/`, install `zangetsu-comments-verify.service`.
4. Add the two routes in `../sync/Caddyfile` (`/rpc/comments_*` to PostgREST, `/comments-verify/*` to the service) and reload Caddy.

## Second opinion on new comments (optional)
`ai_review_service.py` sends each new comment's text (nothing else) to an outside text-safety service and FLAGS the ones it
dislikes: they stay visible and wait in the mod queue, exactly like a soft word. It never hides or blocks anything.
Needs sql/020, an OS user and database login `comments_ai` (same recipe as `comments_verifier`), the API key in
`/etc/zangetsu-comments/openai_api_key`, and `zangetsu-comments-ai.service`. Tests: `python3 -m unittest test_ai_review_service`
and `COMMENTS_TEST_DB=... python3 -m unittest test_comments_ai_sql`. Costs nothing on the free tier (5,000 a day; the worker stops
at 4,000), and the comment text does leave our server, so the privacy text must say so.

## Notifications (sql/027, push_service.py)

A reply lands in the inbox of the comment it answers (the reply it answers, else the top comment), through a trigger on
`comments`, so `comments_post` is untouched and a failure there never blocks a post. Skipped: your own reply, someone you
blocked, replies switched off. Spoiler comments and "Show the comment text: off" carry no preview. More than 20 pushes an
hour go to the inbox only. App calls: `comments_register_push_token`, `comments_unregister_push_token`,
`comments_notifications`, `comments_notifications_read`, `comments_notif_prefs_get/set`.

`push_service.py` (run by `zangetsu-comments-push.service` as the limited role `comments_push`) sends the waiting pushes
through Firebase Cloud Messaging, one push per person per thread per burst, and deletes device tokens Firebase says are
gone. It needs the Firebase service-account key as the systemd credential `fcm_service_account`
(`/etc/zangetsu-comments/fcm_service_account.json`, never in git) and the `cryptography` package.
Going live: back up, apply 027, `useradd` + `alter role comments_push login`, copy the script and key, enable the unit.

### Upvote milestones and moderation notices (sql/028)

Two more triggers feed the same inbox and worker. A comment whose score goes **up** past 5, 10, 25, 50 or 100, then every
100, tells its author once per milestone (downvotes never do; a score that wobbles around a milestone does not repeat it).
Every moderator hide or delete, AI hide, ban, unban and "made a moderator" is read off `mod_log` and tells the account with
a fixed sentence, never the moderator's name. Each has its own switch in `comments_notif_prefs_set` (`p_votes`,
`p_moderation`), both on by default. Moderation notices ignore the hourly cap. A reply or milestone for a comment that is
no longer visible shows no text and is not pushed.
Going live: back up, apply 028, copy the new `push_service.py`, restart the unit.

### Clean-up and opening the exact reply (sql/029)

The worker calls `comments_private.prune_notifications(90)` once a day (and at start): inbox rows older than 90 days go
(never less than 30, whatever is asked). `sync_api.comments_get(id)` gives one comment plus the top comment of its thread, so
a tap on a notification can open the exact reply; it returns null when the comment is hidden, deleted or by someone you blocked.
Going live: apply 029, copy `push_service.py`, restart the unit.

### Mute a thread (sql/030)

`comments_mute_thread(id, muted)` stops reply notifications from one thread (any comment of it will do; the server finds
the top one) and marks that thread's waiting notifications read; `comments_muted_threads()` lists them for the
"Muted threads" screen. The reply trigger skips a muted thread. Milestones and moderator notices are not about a thread, so
a mute never silences them. At most 200 mutes per account.
Going live: back up, apply 030.

### Report auto-hide notice (sql/031)

A comment that enough reports hide automatically now tells its author too (`moderation`, detail `reported`, "Your comment
is hidden after reports"), once per hide; a restored comment that is hidden again tells again. The moderation switch applies.
A reply that was hidden at once and restored later is still pushed (its notification row is made when it is posted).
Going live: apply 031, copy `push_service.py`, restart the unit.

## Not built yet
The app side (comment screens, verify and username screens), the default-profile delete guard, and the admin push.
Top sort is plain votes for now (time decay later).

## Security notes
- The app can write its own profile's name, kids flag and created_at, so none of those is trusted for safety:
  account age comes from our own `account_roles` row, and comments show the account's username, never a profile name.
- Comment text is cleaned (control, zero-width and direction-override characters removed, blank lines squashed) before any check.
- Known limits: look-alike letters from other alphabets can slip past the word filter; a brand-new email is a brand-new account.
