import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { createContext, runInContext } from 'node:vm';

const harness = new URL('../assets/js/nuvio_harness.js', import.meta.url);

test('installs the plugin API in an otherwise empty context', () => {
  const context = createContext({ __cheerio: {}, CryptoJS: {} });
  runInContext(readFileSync(harness, 'utf8'), context);
  for (const key of [
    'fetch', 'Headers', 'URL', 'URLSearchParams', 'atob', 'btoa', 'setTimeout',
    'clearTimeout', 'setInterval', 'AbortController', 'TextEncoder',
    'TextDecoder', 'require',
  ]) assert.equal(typeof context[key], 'function', key);
  for (const name of ['cheerio', 'cheerio-without-node-native', 'react-native-cheerio']) {
    assert.equal(context.require(name), context.__cheerio);
  }
  assert.equal(context.require('crypto-js'), context.CryptoJS);
  assert.throws(() => context.require('left-pad'), /not available/);
  assert.equal(runInContext("new URL('../other?x=a+b', 'https://example.test/a/b').searchParams.get('x')", context), 'a b');
  assert.equal(runInContext("new TextDecoder().decode(new TextEncoder().encode(' café 🌙 '))", context), ' café 🌙 ');
  assert.equal(context.atob(context.btoa('abc\xff')), 'abc\xff');
});

test('bridges binary fetch payloads and uses host entropy for random values', async () => {
  const context = createContext({ __nuvioEntropy: '/wABAg==' });
  runInContext(readFileSync(harness, 'utf8'), context);
  assert.equal(runInContext('Array.from(crypto.getRandomValues(new Uint8Array(4))).join()', context), '255,0,1,2');

  const pending = runInContext(
    "fetch('https://example.test/data', { method: 'POST', body: Uint8Array.of(255, 0, 1) })",
    context,
  );
  const [request] = JSON.parse(context.__nuvioPoll());
  assert.equal(request.body, null);
  assert.equal(request.bodyBase64, '/wAB');
  context.__nuvioReply(request.id, { status: 200, body: '', bodyBase64: '/wAB' });
  assert.deepEqual(Array.from(new Uint8Array(await (await pending).arrayBuffer())), [255, 0, 1]);
});
