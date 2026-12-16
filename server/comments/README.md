# Comments server

SQL for the Zangetsu comments. Runs on the same database as `server/sync/`, after its migrations.
The app never touches tables; it calls `sync_api.comments_*` through the existing PostgREST.
Every rule (verified email, ban, limits, kids, names, word filter, auto-hide) is checked in these functions.

Apply in order: `sql/001_tables.sql`, `sql/002_functions.sql`, then `sql/003_backfill_accounts.sql` once when going live
(gives existing accounts their real age and fills the per-thread counts).
Test: `COMMENTS_TEST_DB=comments_test_1 python3 -m unittest test_comments_sql` (an isolated DB with the sync migrations applied).

## Calls
| Function | Who | What |
|---|---|---|
| `comments_me()` | signed in | role, verified, rules accepted, ban state (drives the comment box) |
| `comments_accept_rules()` | signed in | records that the rules were accepted |
| `comments_list(subject, sort 'top'/'new', parent, limit, after)` | signed in | one thread, or the replies of one comment; `pinned` on page 1; `next` = cursor |
| `comments_counts(show)` | signed in | comment count per thread for `mal:<id>` or `tmdb:tv:<id>` |
| `comments_post(subject, body, profile_id, spoiler, parent)` | verified | post or reply (replies stay one level deep) |
| `comments_edit(id, body)` / `comments_delete(id)` | author | edit within 15 min / soft delete |
| `comments_vote(id, 1/-1/0)` | verified | vote; not on your own comment |
| `comments_report(id, reason)` | verified, account over 24h | spam / spoiler / abuse / other; 3 reporters auto-hide |
| `comments_block(id)` | signed in | hides that comment's account for you |

Thread keys: `mal:<id>:ep:<n>`, `mal:<id>:ch:<n>`, `tmdb:tv:<id>:s<S>e<E>`, `tmdb:movie:<id>`.

Errors: HTTP 401/403/422/429, with a short code as the message (`EMAIL_NOT_VERIFIED`, `BANNED` (detail = end date or `permanent`),
`KIDS_PROFILE`, `NAME_NOT_ALLOWED`, `RULES_NOT_ACCEPTED`, `COMMENTS_PAUSED`, `RATE_LIMIT`, `DUPLICATE`, `TOO_MANY_LINKS`, `WORD_BLOCKED`, `BODY_LENGTH`, `BAD_SUBJECT`, `BAD_PARENT`, `NOT_ALLOWED`, `OWN_COMMENT`, `ACCOUNT_TOO_NEW`, `EDIT_WINDOW_CLOSED`, `EDIT_LIMIT`).

## Not built yet
Moderation functions (hide, restore, pin, ban, roles, kill switch), the email verification step that calls
`comments_private.mark_email_verified`, the default-profile delete guard, the rename limit, and the admin push.
Top sort is plain votes for now (time decay later).

## Security notes
- The app can write its own profile's name, kids flag and created_at, so none of those is trusted for safety:
  account age comes from our own `account_roles` row, and a profile renamed to an official-looking name shows as "Renamed user".
- Comment text is cleaned (control, zero-width and direction-override characters removed, blank lines squashed) before any check.
- Known limits: look-alike letters from other alphabets can slip past the word filter; a brand-new email is a brand-new account.
