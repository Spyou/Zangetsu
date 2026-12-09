(function (host) {
  'use strict';

  const pending = new Map();
  const timers = new Map();
  let outbox = [];
  let sequence = 0;
  let result = 'pending';
  const maxBytes = 2 * 1024 * 1024;

  class Headers {
    constructor(init) {
      this.values = new Map();
      const entries = init instanceof Headers ? init : Array.isArray(init)
        ? init : Object.entries(init || {});
      for (const [key, value] of entries) this.append(key, value);
    }
    set(key, value) { this.values.set(String(key).toLowerCase(), String(value).trim()); }
    get(key) { return this.values.get(String(key).toLowerCase()) ?? null; }
    has(key) { return this.get(key) !== null; }
    delete(key) { this.values.delete(String(key).toLowerCase()); }
    append(key, value) {
      const old = this.get(key);
      this.set(key, old === null ? value : old + ', ' + value);
    }
    entries() { return this.values.entries(); }
    keys() { return this.values.keys(); }
    forEach(cb, self) {
      this.values.forEach((value, key) => cb.call(self, value, key, this));
    }
    [Symbol.iterator]() { return this.entries(); }
  }

  const formEncode = value => encodeURIComponent(String(value))
    .replace(/[!'()~]/g, c => '%' + c.charCodeAt(0).toString(16).toUpperCase())
    .replace(/%20/g, '+');
  const formDecode = value => decodeURIComponent(value.replace(/\+/g, ' '));

  class URLSearchParams {
    constructor(init = '') {
      if (typeof init === 'string') {
        const query = init.replace(/^\?/, '');
        this.pairs = query.split('&').filter(Boolean).map(part => {
          const index = part.indexOf('=');
          return index < 0 ? [formDecode(part), '']
            : [formDecode(part.slice(0, index)), formDecode(part.slice(index + 1))];
        });
      } else {
        const entries = init[Symbol.iterator] ? init : Object.entries(init);
        this.pairs = Array.from(entries, ([key, value]) => [String(key), String(value)]);
      }
    }
    append(key, value) { this.pairs.push([String(key), String(value)]); }
    delete(key) { this.pairs = this.pairs.filter(pair => pair[0] !== String(key)); }
    get(key) { return this.getAll(key)[0] ?? null; }
    getAll(key) { return this.pairs.filter(pair => pair[0] === String(key)).map(pair => pair[1]); }
    has(key) { return this.get(key) !== null; }
    set(key, value) {
      const index = this.pairs.findIndex(pair => pair[0] === String(key));
      this.delete(key);
      this.pairs.splice(index < 0 ? this.pairs.length : index, 0, [String(key), String(value)]);
    }
    entries() { return this.pairs[Symbol.iterator](); }
    keys() { return this.pairs.map(pair => pair[0])[Symbol.iterator](); }
    values() { return this.pairs.map(pair => pair[1])[Symbol.iterator](); }
    forEach(cb, self) { for (const [key, value] of this) cb.call(self, value, key, this); }
    [Symbol.iterator]() { return this.entries(); }
    toString() { return this.pairs.map(([key, value]) => formEncode(key) + '=' + formEncode(value)).join('&'); }
  }

  // shortcut: HTTP(S) URLs cover fetch and stream references; extend if plugins need other schemes.
  class URL {
    constructor(input, base) {
      let raw = String(input).trim();
      if (!/^https?:\/\//i.test(raw) && base !== undefined) {
        const root = new URL(base);
        if (raw.startsWith('//')) raw = root.protocol + raw;
        else if (raw.startsWith('/')) raw = root.origin + raw;
        else if (raw.startsWith('?')) raw = root.origin + root.pathname + raw;
        else if (raw.startsWith('#')) raw = root.origin + root.pathname + root.search + raw;
        else if (!raw) raw = root.origin + root.pathname + root.search;
        else raw = root.origin + root.pathname.replace(/[^/]*$/, '') + raw;
      }
      const match = /^(https?:)\/\/([^/?#\s]+)([^?#]*)(\?[^#]*)?(#.*)?$/i.exec(raw);
      if (!match) throw new TypeError('Invalid URL');
      this.protocol = match[1].toLowerCase();
      this.host = match[2].toLowerCase();
      this.hostname = this.host.replace(/:\d+$/, '');
      this.port = this.host.slice(this.hostname.length + 1);
      this.origin = this.protocol + '//' + this.host;
      const path = [];
      for (const part of (match[3] || '/').split('/').slice(1)) {
        if (part === '..') path.pop();
        else if (part !== '.') path.push(part);
      }
      this.pathname = '/' + path.join('/');
      if (/\/(?:\.|\.\.)$/.test(match[3]) && !this.pathname.endsWith('/')) this.pathname += '/';
      this.search = match[4] || '';
      this.hash = match[5] || '';
    }
    get search() {
      const current = this.searchParams.toString();
      return current === this.originalParams ? this.originalSearch : current ? '?' + current : '';
    }
    set search(value) {
      this.originalSearch = value && !value.startsWith('?') ? '?' + value : value;
      this.searchParams = new URLSearchParams(value);
      this.originalParams = this.searchParams.toString();
    }
    get href() { return this.origin + this.pathname + this.search + this.hash; }
    toString() { return this.href; }
    toJSON() { return this.href; }
  }

  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  function btoa(value) {
    const input = String(value);
    let output = '';
    for (let i = 0; i < input.length; i += 3) {
      const a = input.charCodeAt(i);
      const b = input.charCodeAt(i + 1);
      const c = input.charCodeAt(i + 2);
      if (a > 255 || b > 255 || c > 255) throw new TypeError('Expected byte string');
      output += alphabet[a >> 2] + alphabet[((a & 3) << 4) | (b >> 4)]
        + (isNaN(b) ? '=' : alphabet[((b & 15) << 2) | (c >> 6)])
        + (isNaN(c) ? '=' : alphabet[c & 63]);
    }
    return output;
  }

  function atob(value) {
    const input = String(value).replace(/[\t\n\f\r ]/g, '');
    const clean = input.length % 4 === 0 ? input.replace(/={1,2}$/, '') : input;
    if (clean.length % 4 === 1 || /[^A-Za-z0-9+/]/.test(clean)) throw new TypeError('Invalid base64');
    let output = '';
    let bits = 0;
    let width = 0;
    for (const ch of clean) {
      bits = (bits << 6) | alphabet.indexOf(ch);
      width += 6;
      if (width >= 8) {
        width -= 8;
        output += String.fromCharCode((bits >> width) & 255);
      }
    }
    return output;
  }

  class TextEncoder {
    encode(value = '') {
      const bytes = [];
      for (const char of String(value)) {
        let point = char.codePointAt(0);
        if (point >= 0xd800 && point <= 0xdfff) point = 0xfffd;
        for (const ch of unescape(encodeURIComponent(String.fromCodePoint(point)))) bytes.push(ch.charCodeAt(0));
      }
      return Uint8Array.from(bytes);
    }
  }

  class TextDecoder {
    decode(input = new Uint8Array()) {
      const view = input instanceof ArrayBuffer ? new Uint8Array(input)
        : new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
      let output = '';
      for (let index = 0; index < view.length;) {
        const first = view[index++];
        if (first < 128) {
          output += String.fromCharCode(first);
          continue;
        }
        const tail = first >= 0xc2 && first <= 0xdf ? 1
          : first >= 0xe0 && first <= 0xef ? 2
          : first >= 0xf0 && first <= 0xf4 ? 3 : 0;
        let point = first & (127 >> (tail + 1));
        let count = 0;
        while (count < tail && index < view.length) {
          const next = view[index];
          if ((next & 192) !== 128 ||
              (count === 0 && ((first === 0xe0 && next < 0xa0) ||
                (first === 0xed && next >= 0xa0) || (first === 0xf0 && next < 0x90) ||
                (first === 0xf4 && next >= 0x90)))) break;
          point = (point << 6) | (next & 63);
          index++;
          count++;
        }
        output += tail && count === tail ? String.fromCodePoint(point) : '\ufffd';
      }
      return output.replace(/^\ufeff/, '');
    }
  }

  class AbortSignal {
    constructor() { this.aborted = false; this.listeners = new Set(); }
    addEventListener(type, callback) { if (type === 'abort') this.listeners.add(callback); }
    removeEventListener(type, callback) { if (type === 'abort') this.listeners.delete(callback); }
    throwIfAborted() { if (this.aborted) throw this.reason; }
  }

  class AbortController {
    constructor() { this.signal = new AbortSignal(); }
    abort(reason = new Error('Aborted')) {
      if (this.signal.aborted) return;
      this.signal.aborted = true;
      this.signal.reason = reason;
      const event = { type: 'abort', target: this.signal };
      this.signal.onabort?.(event);
      for (const callback of this.signal.listeners) callback(event);
      this.signal.listeners.clear();
    }
  }

  function fetch(url, init = {}) {
    const signal = init.signal;
    if (signal?.aborted) return Promise.reject(signal.reason);
    const body = init.body;
    const bytes = body instanceof ArrayBuffer ? new Uint8Array(body)
      : ArrayBuffer.isView(body) ? new Uint8Array(body.buffer, body.byteOffset, body.byteLength) : null;
    if (bytes && bytes.length > maxBytes) return Promise.reject(new Error('Request is too large'));
    let binary = '';
    if (bytes) for (const byte of bytes) binary += String.fromCharCode(byte);
    return new Promise((resolve, reject) => {
      const id = ++sequence;
      const onAbort = () => {
        pending.delete(id);
        reject(signal.reason);
      };
      signal?.addEventListener('abort', onAbort);
      pending.set(id, reply => {
        signal?.removeEventListener('abort', onAbort);
        if (!reply) {
          reject(new Error('Fetch failed'));
          return;
        }
        const text = () => Promise.resolve(reply.body);
        resolve({
          ok: reply.status >= 200 && reply.status < 300,
          status: reply.status,
          statusText: reply.statusText,
          url: reply.url,
          headers: new Headers(reply.headers),
          text,
          json: async () => JSON.parse(await text()),
          arrayBuffer: async () => reply.bodyBase64 == null
            ? new TextEncoder().encode(await text()).buffer
            : Uint8Array.from(atob(reply.bodyBase64), ch => ch.charCodeAt(0)).buffer,
        });
      });
      outbox.push({
        id,
        url: String(url),
        method: String(init.method || 'GET'),
        headers: Object.fromEntries(new Headers(init.headers)),
        body: body == null || bytes ? null : String(body),
        bodyBase64: bytes ? btoa(binary) : null,
        followRedirects: init.redirect !== 'manual' && init.redirect !== 'error',
      });
    });
  }

  function schedule(callback, wait, args, repeat) {
    const id = ++sequence;
    const delay = Math.max(0, Number(wait) || 0);
    timers.set(id, { callback, args, delay, repeat, due: Date.now() + delay });
    return id;
  }

  Object.assign(host, {
    global: host, window: host, self: host,
    Headers, fetch, URL, URLSearchParams, TextEncoder, TextDecoder,
    AbortController, AbortSignal, atob, btoa,
    setTimeout: (fn, delay, ...args) => schedule(fn, delay, args, false),
    setInterval: (fn, delay, ...args) => schedule(fn, delay, args, true),
    clearTimeout: id => timers.delete(id),
    clearInterval: id => timers.delete(id),
    require(name) {
      switch (name) {
        case 'cheerio':
        case 'cheerio-without-node-native':
        case 'react-native-cheerio':
          return host.__cheerio;
        case 'crypto-js':
          return host.CryptoJS;
        default:
          throw new Error("Module '" + name + "' is not available");
      }
    },
    __nuvioStart(callback) {
      Promise.resolve().then(callback).then(values => {
        const encoded = Array.isArray(values) ? JSON.stringify(values) : '[]';
        result = encoded && encoded.length <= maxBytes ? encoded : '[]';
      }).catch(() => { result = 'null'; });
    },
    __nuvioResult: () => result,
    __nuvioPoll() {
      const now = Date.now();
      for (const [id, timer] of [...timers]) {
        if (timer.due > now || !timers.has(id)) continue;
        if (timer.repeat) timer.due = now + timer.delay;
        else timers.delete(id);
        try { timer.callback(...timer.args); } catch (_) {}
      }
      const requests = outbox.filter(request => pending.has(request.id));
      outbox = [];
      return JSON.stringify(requests);
    },
    __nuvioReply(id, reply) {
      const complete = pending.get(id);
      pending.delete(id);
      complete?.(reply);
    },
  });
  // shortcut: each run has a bounded pool of host-generated bytes; use a host bridge if plugins need more.
  const entropy = atob(host.__nuvioEntropy || '');
  delete host.__nuvioEntropy;
  let randomOffset = 0;
  host.crypto ??= {
    getRandomValues(array) {
      if (!ArrayBuffer.isView(array) || array instanceof DataView ||
          array instanceof Float32Array || array instanceof Float64Array) {
        throw new TypeError('Expected an integer typed array');
      }
      const bytes = new Uint8Array(array.buffer, array.byteOffset, array.byteLength);
      if (bytes.length > entropy.length - randomOffset) throw new RangeError('Random byte limit exceeded');
      for (let i = 0; i < bytes.length; i++) bytes[i] = entropy.charCodeAt(randomOffset++);
      return array;
    },
  };
  host.console = {log() {}, info() {}, warn() {}, error() {}, debug() {}};
  host.WebAssembly ??= { instantiate: async () => { throw new Error('WebAssembly is unavailable'); } };
})(globalThis);
