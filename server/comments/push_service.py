#!/usr/bin/env python3
"""Sends comment notifications (a reply to your comment) to the person's phone through Firebase Cloud Messaging.

Reads the waiting pushes from the database (comments_private.push_pending), sends each to that person's devices,
and marks it sent. A burst of replies in the same thread becomes one push ("3 new replies"). A device token that
Firebase says is gone is deleted. A temporary failure (rate limit, outage, no network) leaves the push waiting.
Nothing sent to a phone carries a user key: only the replier's username, a short preview and where to open.

Settings (environment, or a systemd credential for the secret):
  FCM_SERVICE_ACCOUNT    credential fcm_service_account: the Firebase service-account JSON file
  PGHOST / PGDATABASE / PGUSER   how to reach the database (PGUSER=comments_push)
Needs the `cryptography` package (already on the server) to sign Google's token request.
"""
import base64
import json
import os
import subprocess
import sys
import time
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

SCOPE = 'https://www.googleapis.com/auth/firebase.messaging'
CHANNEL = 'comments'
BATCH = 100


def credential(name):
    """The text of a systemd credential file (or the file an environment variable points at)."""
    path = os.environ.get(name.upper())
    if not path and os.environ.get('CREDENTIALS_DIRECTORY'):
        path = os.path.join(os.environ['CREDENTIALS_DIRECTORY'], name)
    if not path:
        return ''
    with open(path, encoding='utf-8') as f:
        return f.read()


def psql(sql, **variables):
    args = ['psql', '-X', '-qAt', '-v', 'ON_ERROR_STOP=1']
    for k, v in variables.items():
        args += ['-v', '%s=%s' % (k, v)]
    run = subprocess.run(args + ['-f', '-'], input=sql + '\n', capture_output=True, text=True, timeout=30)
    if run.returncode != 0:
        raise RuntimeError(run.stderr.strip()[:300])
    return run.stdout.strip()


def pending():
    out = psql("select coalesce(json_agg(p), '[]') from comments_private.push_pending(%d) p" % BATCH)
    return json.loads(out or '[]')


def mark_done(ids):
    psql("select comments_private.push_done(array[%s]::bigint[])" % ','.join(str(int(i)) for i in ids))


def drop_token(token):
    psql("select comments_private.push_drop_token(:'t')", t=token)


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b'=')


class Fcm:
    """A tiny FCM HTTP v1 client: signs a service-account token request, caches the access token."""

    def __init__(self, account):
        self.account = account
        self.token, self.expires = '', 0

    def _jwt(self):
        from cryptography.hazmat.primitives import hashes, serialization
        from cryptography.hazmat.primitives.asymmetric import padding
        now = int(time.time())
        head = b64(json.dumps({'alg': 'RS256', 'typ': 'JWT'}).encode())
        claims = b64(json.dumps({'iss': self.account['client_email'], 'scope': SCOPE, 'aud': self.account['token_uri'],
                                 'iat': now, 'exp': now + 3600}).encode())
        key = serialization.load_pem_private_key(self.account['private_key'].encode(), password=None)
        sig = key.sign(head + b'.' + claims, padding.PKCS1v15(), hashes.SHA256())
        return (head + b'.' + claims + b'.' + b64(sig)).decode()

    def access_token(self):
        if self.token and time.time() < self.expires - 300:
            return self.token
        body = urlencode({'grant_type': 'urn:ietf:params:oauth:grant-type:jwt-bearer', 'assertion': self._jwt()}).encode()
        with urlopen(Request(self.account['token_uri'], data=body), timeout=20) as r:
            got = json.load(r)
        self.token, self.expires = got['access_token'], time.time() + int(got.get('expires_in', 3600))
        return self.token

    def send(self, message):
        """Sends one message. Returns 'ok', 'gone' (the device token is dead), 'rejected' (permanent, skip it) or raises for a temporary failure."""
        url = 'https://fcm.googleapis.com/v1/projects/%s/messages:send' % self.account['project_id']
        req = Request(url, data=json.dumps({'message': message}).encode(),
                      headers={'Authorization': 'Bearer ' + self.access_token(), 'Content-Type': 'application/json'})
        try:
            with urlopen(req, timeout=20):
                return 'ok'
        except HTTPError as e:
            detail = e.read().decode('utf-8', 'replace')
            if e.code == 404 or (e.code == 400 and 'registration token' in detail.lower()) or 'UNREGISTERED' in detail:
                return 'gone'
            if e.code == 401:
                self.token = ''
            elif 400 <= e.code < 500 and e.code not in (408, 429):
                return 'rejected'       # this message will never be accepted: don't retry it forever
            raise


# One fixed sentence per moderation notice: (title, body). `detail` says which. Never a moderator's name.
MODERATION = {
    'removed': ('A moderator removed your comment', 'It broke the comment rules.'),
    'hidden': ('A moderator hid your comment', 'It is hidden for now.'),
    'ai_hidden': ('Your comment is hidden', 'It is waiting for a review.'),
    'reported': ('Your comment is hidden', 'Enough people reported it. A moderator will review it.'),
    'banned': ('Commenting is turned off for you', 'Open Zangetsu for details.'),
    'unbanned': ('You can comment again', 'Your restriction was lifted.'),
    'promoted': ('You are now a moderator', 'Thanks for helping out.'),
}


def compose(group):
    """(title, body, data) for one push. Replies from one person's burst in one thread arrive as a group, oldest
    first; a milestone or a moderation notice is always on its own."""
    last = group[-1]
    kind = last['kind']
    if kind == 'votes':
        title = 'Your comment reached %s upvotes' % last['detail']
        body = last['preview'] or 'Tap to see it'
    elif kind == 'moderation':
        title, body = MODERATION.get(last['detail'], ('Update on your comments', 'Open Zangetsu for details.'))
    elif len(group) == 1:
        title = '%s replied to you' % last['actor_name']
        body = last['preview'] or 'Tap to read it'
    else:
        names = []
        for r in group:
            if r['actor_name'] not in names:
                names.append(r['actor_name'])
        title = '%d new replies' % len(group)
        body = 'From ' + ', '.join(names[:3]) + (' and others' if len(names) > 3 else '')
    data = {'kind': kind, 'subject_key': last['subject_key'] or '', 'thread_id': str(last['thread_id'] or ''),
            'comment_id': str(last['comment_id'] or ''), 'notification_id': str(last['id'])}
    return title, body, data


def message(token, title, body, data):
    return {'token': token, 'notification': {'title': title, 'body': body}, 'data': data,
            'android': {'priority': 'HIGH', 'notification': {'channel_id': CHANNEL}},
            'apns': {'payload': {'aps': {'sound': 'default'}}}}


def work_once(send, fetch=pending, done=mark_done, drop=drop_token, log=print):
    """Sends everything waiting. Returns how many pushes were handled (0 = nothing waiting).

    Rows for people with no device are just marked sent. If a send fails for a temporary reason the group is left
    waiting (so it is retried) and the error is raised after the others were tried."""
    rows = fetch()
    if not rows:
        return 0
    groups = {}
    for r in rows:
        # only replies are batched; anything else is its own push
        groups.setdefault((r['user_key'], r['kind'], r['thread_id'] if r['kind'] == 'reply' else r['id']), []).append(r)
    failure = None
    for group in groups.values():
        title, body, data = compose(group)
        tokens = group[-1]['tokens'] or []
        try:
            for token in tokens:
                if send(message(token, title, body, data)) == 'gone':
                    drop(token)
                    log('dropped a dead device token')
        except Exception as e:          # leave this group waiting, carry on with the rest
            failure = failure or e
            continue
        done([r['id'] for r in group])
    if failure:
        raise failure
    return len(rows)


def main():
    raw = credential('fcm_service_account')
    if not raw:
        sys.exit('no fcm_service_account')
    fcm = Fcm(json.loads(raw))
    print('push worker started', flush=True)
    last_prune = 0
    while True:
        pause = 5
        try:
            if time.time() - last_prune > 86400:      # once a day: drop inbox rows older than 90 days
                last_prune = time.time()          # a failure waits for tomorrow and never holds up the pushes
                try:
                    gone = psql("select comments_private.prune_notifications(90)")
                    if gone != '0':
                        print('pruned %s old notifications' % gone, flush=True)
                except Exception as e:
                    print('prune failed: %s' % type(e).__name__, flush=True)
            pause = 1 if work_once(fcm.send, log=lambda m: print(m, flush=True)) >= BATCH else 5
        except HTTPError as e:
            print('fcm http %s' % e.code, flush=True)
            pause = 60
        except Exception as e:      # a dropped connection, an odd reply: wait and retry, never die
            print('retry later: %s' % type(e).__name__, flush=True)
            pause = 30
        time.sleep(pause)


if __name__ == '__main__':
    main()
