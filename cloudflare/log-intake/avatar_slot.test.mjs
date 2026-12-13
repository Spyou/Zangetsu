import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import worker from './src/index.js';

const jwksUrl =
  'https://eogwzrlfoercfwcfwlmv.supabase.co/auth/v1/.well-known/jwks.json';
const issuer = 'https://eogwzrlfoercfwcfwlmv.supabase.co/auth/v1';
const userId = '12000000-0000-4000-8000-000000000001';
const maxBytes = 1024 * 1024;
const encoder = new TextEncoder();
const originalFetch = globalThis.fetch;
const keys = await crypto.subtle.generateKey(
  { name: 'ECDSA', namedCurve: 'P-256' },
  true,
  ['sign', 'verify'],
);
const publicJwk = await crypto.subtle.exportKey('jwk', keys.publicKey);
publicJwk.kid = 'avatar-test-key';
publicJwk.alg = 'ES256';

const vpsIssuer = 'https://sb.zangetsu.online/auth/v1';
const vpsKeys = await crypto.subtle.generateKey(
  { name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify'],
);
const vpsJwk = {
  ...await crypto.subtle.exportKey('jwk', vpsKeys.publicKey),
  kid: publicJwk.kid,
  alg: 'ES256',
};

before(() => {
  globalThis.fetch = async (input, init) => {
    if ([jwksUrl, `${vpsIssuer}/.well-known/jwks.json`].includes(String(input))) {
      assert.equal(init.redirect, 'manual');
      const key = String(input) === jwksUrl ? publicJwk : vpsJwk;
      return new Response(JSON.stringify({ keys: [key] }), {
        headers: { 'content-type': 'application/json' },
      });
    }
    if (String(input).startsWith('https://sync.example/')) {
      assert.equal(init.redirect, 'manual');
      assert.equal(JSON.parse(init.body).p_action, 'asset_delete_access');
      return new Response(JSON.stringify({ok: true}), {status: 200});
    }
    if (String(input).startsWith('https://locked.example/')) {
      return new Response('{}', {status: 403});
    }
    if (String(input).startsWith('https://offline.example/')) throw new Error('offline');
    return originalFetch(input, init);
  };
});

after(() => {
  globalThis.fetch = originalFetch;
});

function base64url(value) {
  return Buffer.from(value).toString('base64url');
}

async function token({ header = {}, claims = {}, signingKey = keys.privateKey } = {}) {
  const tokenHeader = {
    alg: 'ES256',
    kid: publicJwk.kid,
    typ: 'JWT',
    ...header,
  };
  const payload = {
    iss: issuer,
    aud: 'authenticated',
    sub: userId,
    role: 'authenticated',
    exp: Math.floor(Date.now() / 1000) + 3600,
    ...claims,
  };
  const head = base64url(JSON.stringify(tokenHeader));
  const body = base64url(JSON.stringify(payload));
  const data = `${head}.${body}`;
  const signature = await crypto.subtle.sign(
    { name: 'ECDSA', hash: 'SHA-256' },
    signingKey,
    encoder.encode(data),
  );
  return `${data}.${base64url(signature)}`;
}

function environment() {
  const writes = [];
  const deletes = [];
  return {
    writes,
    deletes,
    PROFILE_LOCK_API_BASE: 'https://sync.example',
    AVATAR_PUBLIC_BASE: 'https://avatars.example',
    AVATAR_LEGACY_PUBLIC_BASE: 'https://legacy.example',
    AVATARS: {
      async put(...args) {
        writes.push(args);
      },
      async delete(key) {
        deletes.push(key);
      },
    },
  };
}

function deleteRequest(jwt, url) {
  return new Request('https://intake.example/v1/avatar-slot', {
    method: 'DELETE',
    headers: {
      authorization: `Bearer ${jwt}`,
      'content-type': 'application/json',
    },
    body: JSON.stringify({ url }),
  });
}

function requestFor(jwt, body, extraHeaders = {}, extra = {}) {
  return new Request('https://intake.example/v1/avatar-slot', {
    method: 'POST',
    headers: {
      authorization: `Bearer ${jwt}`,
      'content-type': 'image/jpeg',
      ...extraHeaders,
    },
    body,
    ...extra,
  });
}

function jpegBytes(length = 3) {
  const bytes = new Uint8Array(length);
  bytes.set([0xff, 0xd8, 0xff]);
  return bytes;
}

function gifBytes({ width = 1, height = 1, frames = 2 } = {}) {
  const bytes = [
    ...encoder.encode('GIF89a'),
    width & 0xff,
    width >> 8,
    height & 0xff,
    height >> 8,
    0x80,
    0,
    0,
    0, 0, 0,
    255, 255, 255,
    0x21, 0xff, 0x0b,
    ...encoder.encode('NETSCAPE2.0'),
    0x03, 0x01, 0, 0, 0,
  ];
  for (let i = 0; i < frames; i++) {
    bytes.push(
      0x2c,
      0, 0, 0, 0,
      width & 0xff, width >> 8,
      height & 0xff, height >> 8,
      0,
      2,
      2, 0x44, 0x01,
      0,
    );
  }
  bytes.push(0x3b);
  return new Uint8Array(bytes);
}

test('accepts a valid Supabase ES256 user token and stores a small image', async () => {
  const env = environment();
  const response = await worker.fetch(
    requestFor(await token(), jpegBytes()),
    env,
  );

  assert.equal(response.status, 200);
  assert.equal(env.writes.length, 1);
  assert.match(env.writes[0][0], new RegExp(`^avatars/${userId}/`));
  assert.equal(env.writes[0][1].byteLength, 3);
});

test('deletes only an authenticated user’s avatar object', async () => {
  const env = environment();
  const id = '11111111-1111-4111-8111-111111111111';
  const response = await worker.fetch(
    deleteRequest(
      await token(),
      `${env.AVATAR_PUBLIC_BASE}/avatars/${userId}/${id}.jpg`,
    ),
    env,
  );

  assert.equal(response.status, 200);
  assert.deepEqual(env.deletes, [`avatars/${userId}/${id}.jpg`]);
});

test('deletes a saved avatar URL from before the domain change', async () => {
  const env = environment();
  const id = '11111111-1111-4111-8111-111111111111';
  const response = await worker.fetch(
    deleteRequest(
      await token(),
      `${env.AVATAR_LEGACY_PUBLIC_BASE}/avatars/${userId}/${id}.jpg`,
    ),
    env,
  );

  assert.equal(response.status, 200);
  assert.deepEqual(env.deletes, [`avatars/${userId}/${id}.jpg`]);
});

test('cannot delete another user’s photo or profile-picker artwork', async () => {
  const env = environment();
  const jwt = await token();
  const id = '11111111-1111-4111-8111-111111111111';
  for (const url of [
    `${env.AVATAR_PUBLIC_BASE}/avatars/other-user/${id}.jpg`,
    `${env.AVATAR_LEGACY_PUBLIC_BASE}/avatars/other-user/${id}.jpg`,
    `${env.AVATAR_PUBLIC_BASE}/profile-picker/zangetsu-sword.webp`,
  ]) {
    const response = await worker.fetch(deleteRequest(jwt, url), env);
    assert.equal(response.status, 400);
  }
  assert.deepEqual(env.deletes, []);
});

test('rejects unsigned deletion and URL lookalikes', async () => {
  const env = environment();
  const id = '11111111-1111-4111-8111-111111111111';
  const url = `${env.AVATAR_PUBLIC_BASE}/avatars/${userId}/${id}.jpg`;
  const anonymous = await worker.fetch(
    new Request('https://intake.example/v1/avatar-slot', {
      method: 'DELETE',
      body: JSON.stringify({ url }),
    }),
    env,
  );
  assert.equal(anonymous.status, 401);
  for (const lookalike of [`${url}?other=1`, `${url}/extra`, `${url}.bak`]) {
    const response = await worker.fetch(
      deleteRequest(await token(), lookalike),
      env,
    );
    assert.equal(response.status, 400);
  }
  assert.deepEqual(env.deletes, []);
});

test('accepts a photo exactly at the 1 MiB limit', async () => {
  const env = environment();
  const response = await worker.fetch(
    requestFor(await token(), jpegBytes(maxBytes)),
    env,
  );

  assert.equal(response.status, 200);
  assert.equal(env.writes[0][1].byteLength, maxBytes);
});

test('rejects an avatar one byte over the 1 MiB limit', async () => {
  const env = environment();
  const response = await worker.fetch(
    requestFor(await token(), jpegBytes(maxBytes + 1)),
    env,
  );

  assert.equal(response.status, 413);
  assert.equal(env.writes.length, 0);
});

for (const [type, bytes] of [
  ['image/png', new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])],
  ['image/webp', encoder.encode('RIFF\0\0\0\0WEBP')],
]) {
  test(`accepts matching ${type} data`, async () => {
    const env = environment();
    const response = await worker.fetch(
      requestFor(await token(), bytes, { 'content-type': type }),
      env,
    );

    assert.equal(response.status, 200);
    assert.equal(env.writes.length, 1);
  });
}

test('stores a validated animated GIF with GIF metadata and extension', async () => {
  const env = environment();
  const response = await worker.fetch(
    requestFor(await token(), gifBytes(), { 'content-type': 'image/gif' }),
    env,
  );

  assert.equal(response.status, 200);
  assert.match(env.writes[0][0], /\.gif$/);
  assert.equal(env.writes[0][2].httpMetadata.contentType, 'image/gif');
});

test('rejects animated GIFs with oversized dimensions or frame counts', async () => {
  for (const gif of [gifBytes({ width: 513 }), gifBytes({ frames: 61 })]) {
    const env = environment();
    const response = await worker.fetch(
      requestFor(await token(), gif, { 'content-type': 'image/gif' }),
      env,
    );

    assert.equal(response.status, 400);
    assert.equal(env.writes.length, 0);
  }
});

test('deletes GIF avatar objects without changing old JPEG URLs', async () => {
  const env = environment();
  const jwt = await token();
  const gifId = '11111111-1111-4111-8111-111111111111';
  const jpgId = '22222222-2222-4222-8222-222222222222';

  for (const extension of ['gif', 'jpg']) {
    const id = extension === 'gif' ? gifId : jpgId;
    const response = await worker.fetch(
      deleteRequest(
        jwt,
        `${env.AVATAR_PUBLIC_BASE}/avatars/${userId}/${id}.${extension}`,
      ),
      env,
    );
    assert.equal(response.status, 200);
  }

  assert.deepEqual(env.deletes, [
    `avatars/${userId}/${gifId}.gif`,
    `avatars/${userId}/${jpgId}.jpg`,
  ]);
});

test('accepts an audience array containing authenticated', async () => {
  const env = environment();
  const response = await worker.fetch(
    requestFor(
      await token({ claims: { aud: ['authenticated', 'profile-api'] } }),
      jpegBytes(),
    ),
    env,
  );

  assert.equal(response.status, 200);
  assert.equal(env.writes.length, 1);
});

test('rejects declared image sizes above 1 MiB before writing to R2', async () => {
  const env = environment();
  const response = await worker.fetch(
    requestFor(await token(), new Uint8Array([1]), {
      'content-length': String(maxBytes + 1),
    }),
    env,
  );

  assert.equal(response.status, 413);
  assert.equal(env.writes.length, 0);
});

test('rejects an oversized streamed body even without a length header', async () => {
  const env = environment();
  const body = new ReadableStream({
    start(controller) {
      controller.enqueue(new Uint8Array(maxBytes));
      controller.enqueue(new Uint8Array(1));
      controller.close();
    },
  });
  const response = await worker.fetch(
    requestFor(await token(), body, {}, { duplex: 'half' }),
    env,
  );

  assert.equal(response.status, 413);
  assert.equal(env.writes.length, 0);
});

test('rejects non-image content types', async () => {
  const env = environment();
  const response = await worker.fetch(
    requestFor(await token(), new Uint8Array([1]), {
      'content-type': 'image/svg+xml',
    }),
    env,
  );

  assert.equal(response.status, 400);
  assert.equal(env.writes.length, 0);
});

test('rejects image bytes that do not match the declared image type', async () => {
  const env = environment();
  const response = await worker.fetch(
    requestFor(await token(), new Uint8Array([1, 2, 3])),
    env,
  );

  assert.equal(response.status, 400);
  assert.equal(env.writes.length, 0);
});

for (const [name, options] of [
  ['a non-ES256 header', { header: { alg: 'HS256' } }],
  ['a missing expiry', { claims: { exp: undefined } }],
  ['an expired token', { claims: { exp: Math.floor(Date.now() / 1000) - 1 } }],
  ['the wrong issuer', { claims: { iss: 'https://elsewhere.example/auth/v1' } }],
  ['the wrong audience', { claims: { aud: 'anon' } }],
  ['a future not-before time', { claims: { nbf: Math.floor(Date.now() / 1000) + 60 } }],
  ['a non-user role', { claims: { role: 'service_role' } }],
]) {
  test(`rejects ${name}`, async () => {
    const env = environment();
    const response = await worker.fetch(
      requestFor(await token(options), new Uint8Array([1])),
      env,
    );

    assert.equal(response.status, 401);
    assert.equal(env.writes.length, 0);
  });
}

for (const [host, status] of [['locked', 403], ['offline', 503]]) {
  test(`avatar deletion fails closed when profile authorization is ${host}`, async () => {
    const env = environment();
    env.PROFILE_LOCK_API_BASE = `https://${host}.example`;
    const response = await worker.fetch(deleteRequest(await token(),
      `https://avatars.example/avatars/${userId}/12345678-1234-4123-8123-123456789012.jpg`), env);
    assert.equal(response.status, status);
    assert.equal(env.deletes.length, 0);
  });
}

test('avatar requests use only the claimed issuer’s signing keys', async () => {
  const env = environment();
  const url = `https://avatars.example/avatars/${userId}/12000000-0000-4000-8000-000000000002.jpg`;
  const vpsClaims = { iss: vpsIssuer };
  const good = await token({ claims: vpsClaims, signingKey: vpsKeys.privateKey });
  const wrong = await token({ claims: vpsClaims });
  const unknown = await token({ claims: { iss: 'https://untrusted.example/auth/v1' } });
  const anonymous = await token({ claims: { ...vpsClaims, is_anonymous: true }, signingKey: vpsKeys.privateKey });
  assert.equal((await worker.fetch(deleteRequest(good, url), env)).status, 200);
  for (const jwt of [wrong, unknown, anonymous]) {
    assert.equal((await worker.fetch(deleteRequest(jwt, url), env)).status, 401);
  }
  assert.deepEqual(env.deletes, [`avatars/${userId}/12000000-0000-4000-8000-000000000002.jpg`]);
});
