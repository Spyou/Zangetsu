#!/usr/bin/env python3
"""Links a Discord or Telegram identity to a comments account.

The app asks the database for a one-time code (sync_api.comments_start_link). The person then:
  * Discord: opens /comments-verify/discord/start?code=<code>, logs in with Discord, and Discord sends them back to
    /comments-verify/discord/callback. We swap Discord's code for their user id.
  * Telegram: taps a link to our bot carrying the code. Telegram posts the message to /comments-verify/telegram/webhook.
Either way we call comments_private.link_identity(code, provider, id) as the limited database role comments_verifier.
Standard library only. Listens on 127.0.0.1; Caddy forwards /comments-verify/* here.

Settings (environment, or systemd credentials for the secrets):
  PUBLIC_BASE            e.g. https://sync.zangetsu.online/comments-verify
  DISCORD_CLIENT_ID      and secret in credential discord_client_secret
  TELEGRAM_BOT_TOKEN     credential telegram_bot_token; webhook secret in credential telegram_webhook_secret
  PGHOST / PGDATABASE / PGUSER   how to reach the database (PGUSER=comments_verifier)
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hmac
import json
import os
import re
import subprocess
import time
from urllib.error import URLError
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen

CODE = re.compile(r'^[0-9a-f]{32}$')
SNOWFLAKE = re.compile(r'^[0-9]{5,25}$')
MAX_BODY = 64 * 1024
PAGE = ('<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
        '<title>Zangetsu</title><body style="font-family:sans-serif;text-align:center;margin-top:20vh">'
        '<h2>{title}</h2><p>{text}</p></body>')
MESSAGES = {
    'ok': ('Verified', 'You can go back to Zangetsu now.'),
    'LINK_CODE_INVALID': ('This link has expired', 'Go back to the app and start again.'),
    'IDENTITY_TAKEN': ('Already used', 'That account is already linked to another Zangetsu account.'),
    'cancelled': ('Cancelled', 'Nothing was linked. Go back to the app to try again.'),
    'error': ('Something went wrong', 'Please go back to the app and try again in a minute.'),
}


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


def link_identity(code, provider, provider_id):
    """Calls the database function. Returns 'ok' or a short error code. Values go in as psql variables, never into SQL text."""
    if not CODE.match(code or '') or not SNOWFLAKE.match(provider_id or '') and not re.match(r'^[0-9A-Za-z_.-]{1,64}$', provider_id or ''):
        return 'LINK_CODE_INVALID'
    sql = "select comments_private.link_identity(:'c', :'p', :'i');\n"
    run = subprocess.run(['psql', '-X', '-qAt', '-v', 'ON_ERROR_STOP=1', '-v', 'c=' + code, '-v', 'p=' + provider,
                          '-v', 'i=' + provider_id, '-f', '-'], input=sql, capture_output=True, text=True, timeout=15)
    if run.returncode == 0:
        return 'ok'
    for known in ('LINK_CODE_INVALID', 'IDENTITY_TAKEN'):
        if known in run.stderr.split('CONTEXT:')[0]:
            return known
    return 'error'


def discord_user_id(oauth_code, config):
    """Swaps Discord's one-time code for the person's Discord id. Returns None on any failure."""
    try:
        body = urlencode({'client_id': config['discord_id'], 'client_secret': config['discord_secret'],
                          'grant_type': 'authorization_code', 'code': oauth_code,
                          'redirect_uri': config['base'] + '/discord/callback'}).encode()
        with urlopen(Request('https://discord.com/api/oauth2/token', body,
                             {'Content-Type': 'application/x-www-form-urlencoded', 'User-Agent': 'zangetsu-comments'}), timeout=10) as r:
            token = json.loads(r.read(MAX_BODY))['access_token']
        with urlopen(Request('https://discord.com/api/users/@me',
                             headers={'Authorization': 'Bearer ' + token, 'User-Agent': 'zangetsu-comments'}), timeout=10) as r:
            found = str(json.loads(r.read(MAX_BODY)).get('id', ''))
        return found if SNOWFLAKE.match(found) else None
    except (URLError, OSError, ValueError, KeyError):
        return None


def telegram_reply(chat_id, text, config):
    try:
        body = json.dumps({'chat_id': chat_id, 'text': text}).encode()
        urlopen(Request('https://api.telegram.org/bot%s/sendMessage' % config['telegram_token'], body,
                        {'Content-Type': 'application/json'}), timeout=10).read(MAX_BODY)
    except (URLError, OSError, ValueError):
        pass


_hits = {}


def too_many(ip, limit=20, window=60, now=time.monotonic):
    """True when this address has made more than `limit` page requests in `window` seconds (so nobody can flood Discord through us)."""
    t = now()
    if len(_hits) > 5000:
        for k in [k for k, v in _hits.items() if not v or t - v[-1] > window]:
            _hits.pop(k, None)
    recent = [x for x in _hits.get(ip, []) if t - x < window]
    recent.append(t)
    _hits[ip] = recent
    return len(recent) > limit


def make_handler(config, link=link_identity, discord_id=discord_user_id, reply=telegram_reply):
    class Handler(BaseHTTPRequestHandler):
        server_version = 'comments-verify'

        def log_message(self, fmt, *args):      # never log URLs: they carry one-time codes
            pass

        def send(self, status, body, ctype='text/html; charset=utf-8', headers=None):
            data = body.encode()
            self.send_response(status)
            self.send_header('Content-Type', ctype)
            self.send_header('Content-Length', str(len(data)))
            self.send_header('Cache-Control', 'no-store')
            self.send_header('X-Content-Type-Options', 'nosniff')
            self.send_header('Referrer-Policy', 'no-referrer')
            for k, v in (headers or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(data)

        def page(self, key, status=200):
            title, text = MESSAGES[key]
            self.send(status, PAGE.format(title=title, text=text))

        def do_GET(self):
            url = urlsplit(self.path)
            query = {k: v[0] for k, v in parse_qs(url.query).items()}
            if url.path == '/healthz':
                return self.send(200, 'ok', 'text/plain')
            if url.path.startswith('/comments-verify/discord/') and too_many(
                    (self.headers.get('X-Forwarded-For') or self.client_address[0]).split(',')[0].strip()):
                return self.send(429, 'Too many requests', 'text/plain', {'Retry-After': '60'})
            if url.path == '/comments-verify/discord/start':
                if not CODE.match(query.get('code', '')) or not config['discord_id']:
                    return self.page('LINK_CODE_INVALID', 400)
                auth = 'https://discord.com/oauth2/authorize?' + urlencode({
                    'client_id': config['discord_id'], 'response_type': 'code', 'scope': 'identify',
                    'redirect_uri': config['base'] + '/discord/callback', 'state': query['code']})
                return self.send(302, '', headers={'Location': auth})
            if url.path == '/comments-verify/discord/callback':
                if 'error' in query:
                    return self.page('cancelled')
                if not CODE.match(query.get('state', '')) or not query.get('code'):
                    return self.page('LINK_CODE_INVALID', 400)
                found = discord_id(query['code'], config)
                if not found:
                    return self.page('error', 502)
                return self.page(link(query['state'], 'discord', found))
            return self.send(404, 'Not found', 'text/plain')

        def do_POST(self):
            if urlsplit(self.path).path != '/comments-verify/telegram/webhook':
                return self.send(404, 'Not found', 'text/plain')
            sent = self.headers.get('X-Telegram-Bot-Api-Secret-Token', '')
            if not config['telegram_secret'] or not hmac.compare_digest(sent, config['telegram_secret']):
                return self.send(403, 'Forbidden', 'text/plain')
            try:
                size = int(self.headers.get('Content-Length', '0'))
                update = json.loads(self.rfile.read(size)) if 0 < size <= MAX_BODY else {}
                message = update.get('message')
                sender, chat = message.get('from'), message.get('chat')
                text = message.get('text')
                if (isinstance(sender, dict) and isinstance(chat, dict) and isinstance(text, str)
                        and chat.get('type') == 'private' and not sender.get('is_bot') and text.startswith('/start ')):
                    result = link(text[7:].strip(), 'telegram', str(sender.get('id', '')))
                    title, body = MESSAGES.get(result, MESSAGES['error'])
                    reply(chat['id'], title + '. ' + body, config)
            except Exception:       # any junk Telegram (or anyone) sends: answer 200 below and move on
                pass
            self.send(200, '{}', 'application/json')       # always 200, so Telegram doesn't retry
    return Handler


def main():
    config = {'base': os.environ.get('PUBLIC_BASE', '').rstrip('/'),
              'discord_id': os.environ.get('DISCORD_CLIENT_ID', ''), 'discord_secret': secret('DISCORD_CLIENT_SECRET'),
              'telegram_token': secret('TELEGRAM_BOT_TOKEN'), 'telegram_secret': secret('TELEGRAM_WEBHOOK_SECRET')}
    port = int(os.environ.get('PORT', '3112'))
    ThreadingHTTPServer(('127.0.0.1', port), make_handler(config)).serve_forever()


if __name__ == '__main__':
    main()
