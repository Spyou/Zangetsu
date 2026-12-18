#!/usr/bin/env python3
"""Sends new comments to an outside text-safety service. A comment it dislikes is FLAGGED for the moderators (it stays
visible, in the review queue); one it is very sure about is HIDDEN, the same way a pile of reports hides it, and a
moderator can restore it. It never deletes or blocks anyone, and never hides staff. Only the comment text is sent,
with no user, thread or profile information. Standard library only, like verify_service.py.

Settings (environment, or systemd credentials for the secret):
  OPENAI_API_KEY         credential openai_api_key
  PGHOST / PGDATABASE / PGUSER   how to reach the database (PGUSER=comments_ai)
  DAILY_LIMIT            most comments checked per day (default 4000; the free tier allows 5000)
"""
import json
import os
import subprocess
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

URL = 'https://api.openai.com/v1/moderations'
MODEL = 'omni-moderation-latest'
BATCH = 20
# Only the kinds that matter for a comment section. "violence" is left out on purpose: people talk about fights in
# anime all day ("Gojo is going to kill him" scores 0.85 there, but 0.01 as a threat). A score at or above its
# category's number flags the comment. Threats get a lower bar: real ones scored 0.40 to 0.80, anime talk under 0.25.
THRESHOLDS = {'harassment': 0.5, 'hate': 0.5, 'harassment/threatening': 0.35, 'hate/threatening': 0.35,
              'self-harm/intent': 0.5, 'self-harm/instructions': 0.5, 'sexual/minors': 0.5}
# Very sure: the comment is hidden, not just flagged. Higher bars than THRESHOLDS on purpose, because a wrong guess hides
# a good comment. Anime fight talk scores under 0.25 on the threat categories; real threats 0.4 to 0.8.
HIDE_AT = {'harassment': 0.9, 'hate': 0.9, 'harassment/threatening': 0.6, 'hate/threatening': 0.6,
           'self-harm/intent': 0.9, 'self-harm/instructions': 0.9, 'sexual/minors': 0.5}
MAX_TEXT = 2000


def secret(name):
    """An environment value, or a systemd credential file with the lower-case name."""
    if os.environ.get(name):
        return os.environ[name]
    folder = os.environ.get('CREDENTIALS_DIRECTORY')
    if folder:
        try:
            with open(os.path.join(folder, name.lower()), encoding='utf-8') as f:
                return f.read().strip()
        except OSError:
            pass
    return ''


def decide(result):
    """(flagged, category, score) for one moderation result: the category that is furthest over its own bar."""
    scores = result.get('category_scores') or {}
    category = max(THRESHOLDS, key=lambda c: float(scores.get(c) or 0) / THRESHOLDS[c])
    score = float(scores.get(category) or 0)
    return score >= THRESHOLDS[category], category, score


def hides(result):
    """True when ANY category is over its (higher) hiding bar."""
    scores = result.get('category_scores') or {}
    return any(float(scores.get(c) or 0) >= bar for c, bar in HIDE_AT.items())


def psql(sql, **variables):
    args = ['psql', '-X', '-qAt', '-v', 'ON_ERROR_STOP=1']
    for k, v in variables.items():
        args += ['-v', '%s=%s' % (k, v)]
    # SQL goes in on stdin: psql only fills in :'name' variables there, not with -c
    run = subprocess.run(args + ['-f', '-'], input=sql + '\n', capture_output=True, text=True, timeout=30)
    if run.returncode != 0:
        raise RuntimeError(run.stderr.strip()[:300])
    return run.stdout.strip()


def pending():
    out = psql("select coalesce(json_agg(json_build_object('id', id, 'body', body, 'seen', seen)), '[]') "
               "from comments_private.ai_pending(%d)" % BATCH)
    return json.loads(out or '[]')


def record(comment_id, flagged, category, score, seen=None, hide=False):
    psql("select comments_private.ai_record(:'i'::bigint, :'f'::boolean, :'c', :'s'::real, nullif(:'t', '')::timestamptz, :'h'::boolean)",
         i=comment_id, f='true' if flagged else 'false', c=category, s='%.4f' % score, t=seen or '', h='true' if hide else 'false')


def moderate(texts, key):
    """One call for a batch. Returns the list of results, or raises. 4xx/5xx are mapped by the caller."""
    body = json.dumps({'model': MODEL, 'input': [t[:MAX_TEXT] for t in texts]}).encode()
    req = Request(URL, data=body, headers={'Content-Type': 'application/json', 'Authorization': 'Bearer ' + key})
    with urlopen(req, timeout=30) as r:
        results = json.load(r).get('results', [])
    if len(results) != len(texts):
        raise ValueError('wrong number of results')
    return results


def refused(err):
    """True when the service itself rejected THIS input (so retrying the same text can never work)."""
    return isinstance(err, ValueError) or (isinstance(err, HTTPError) and err.code in (400, 413, 422))


def work_once(key, fetch=pending, ask=moderate, save=record, log=print):
    """Checks one batch. Returns how many comments were handled (0 = nothing waiting).

    If the service rejects the batch, each comment is tried alone, and one it will not take is recorded as unchecked
    instead of being retried forever (a single bad comment must not block every comment behind it).
    Other failures (rate limit, outage, no network) are raised so the caller waits and retries."""
    rows = fetch()
    if not rows:
        return 0
    try:
        results = ask([r['body'] for r in rows], key)
    except (HTTPError, ValueError) as e:
        if not refused(e):
            raise
        results = []
        for row in rows:
            try:
                results.append(ask([row['body']], key)[0])
            except (HTTPError, ValueError, IndexError) as e2:
                if not (refused(e2) or isinstance(e2, IndexError)):
                    raise
                results.append(None)
    for row, res in zip(rows, results):
        if res is None:
            save(row['id'], False, 'unchecked', 0.0, row.get('seen'), False)
            log('comment %s was refused by the service, marked unchecked' % row['id'])
            continue
        flagged, category, score = decide(res)
        hide = hides(res)
        save(row['id'], flagged, category, score, row.get('seen'), hide)
        if hide:
            log('hid comment %s (%s %.2f)' % (row['id'], category, score))          # never the text itself
        elif flagged:
            log('flagged comment %s (%s %.2f)' % (row['id'], category, score))
    return len(rows)


def main():
    key = secret('OPENAI_API_KEY')
    if not key:
        sys.exit('no OPENAI_API_KEY')
    limit = int(os.environ.get('DAILY_LIMIT', '4000'))
    day, used = time.strftime('%Y-%m-%d'), 0
    print('ai review started', flush=True)
    while True:
        if time.strftime('%Y-%m-%d') != day:
            day, used = time.strftime('%Y-%m-%d'), 0
        pause = 10
        try:
            if used >= limit:
                pause = 600
            else:
                n = work_once(key, log=lambda m: print(m, flush=True))
                used += n
                pause = 1 if n >= BATCH else 10
        except HTTPError as e:
            print('openai http %s' % e.code, flush=True)
            pause = 300 if e.code in (401, 403) else 60        # a rejected key or a rate limit: wait, don't spin
        except Exception as e:      # anything else (a dropped connection, an odd reply): wait and retry, never die
            print('retry later: %s' % type(e).__name__, flush=True)
            pause = 30
        time.sleep(pause)


if __name__ == '__main__':
    main()
