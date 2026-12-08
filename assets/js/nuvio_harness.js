// Nuvio plugin runtime harness executed inside an isolated QuickJS/JSC runtime.
// Loaded after assets/js/lnreader_cheerio.js (which sets globalThis.__cheerio,
// Buffer, URL, URLSearchParams, TextEncoder, TextDecoder, atob, btoa, etc.).
// Uses an outbox-polling bridge so HTTP calls and timers work identically on
// Android, iOS, Windows, and headless flutter test without flutter_js sendMessage.
(function (global) {
  'use strict';

  var __nextReqId = 1;
  var __outbox = [];
  var __pendingHttp = Object.create(null);
  var __pendingTimers = Object.create(null);
  var __logs = [];
  var __maxLogs = 400;
  var __loadedExports = null;
  var __runState = {
    done: false,
    ok: false,
    streamsJson: '[]',
    error: null,
    stack: null,
  };

  function __safeFormatArg(v) {
    if (v === undefined) return 'undefined';
    if (v === null) return 'null';
    if (typeof v === 'string') return v;
    if (typeof v === 'number' || typeof v === 'boolean' || typeof v === 'bigint') {
      return String(v);
    }
    if (v instanceof Error) {
      return v.stack ? String(v.stack) : String(v.message || v);
    }
    try {
      var seen = [];
      return JSON.stringify(v, function (_k, val) {
        if (typeof val === 'object' && val !== null) {
          if (seen.indexOf(val) !== -1) return '[Circular]';
          seen.push(val);
        }
        if (val instanceof Error) {
          return { name: val.name, message: val.message, stack: val.stack };
        }
        return val;
      });
    } catch (_e) {
      return String(v);
    }
  }

  function __pushLog(level, args) {
    var parts = [];
    for (var i = 0; i < args.length; i++) {
      parts.push(__safeFormatArg(args[i]));
    }
    if (__logs.length >= __maxLogs) {
      __logs.shift();
    }
    __logs.push({
      level: level,
      ts: Date.now(),
      message: parts.join(' '),
    });
  }

  var __capturedConsole = {
    log: function () { __pushLog('log', arguments); },
    info: function () { __pushLog('info', arguments); },
    warn: function () { __pushLog('warn', arguments); },
    error: function () { __pushLog('error', arguments); },
    debug: function () { __pushLog('debug', arguments); },
  };
  global.console = __capturedConsole;
  if (typeof global.self === 'undefined') {
    global.self = global;
  }

  // Base64 / UTF-8 fallback if host lacks btoa/atob
  var _b64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
  if (typeof global.btoa !== 'function') {
    global.btoa = function (input) {
      var str = String(input);
      var out = '';
      for (var i = 0; i < str.length; ) {
        var a = str.charCodeAt(i++);
        var b = i < str.length ? str.charCodeAt(i++) : NaN;
        var c = i < str.length ? str.charCodeAt(i++) : NaN;
        if (a > 255 || (!isNaN(b) && b > 255) || (!isNaN(c) && c > 255)) {
          throw new Error('The string to be encoded contains characters outside of the Latin1 range.');
        }
        var enc1 = a >> 2;
        var enc2 = ((a & 3) << 4) | (isNaN(b) ? 0 : b >> 4);
        var enc3 = isNaN(b) ? 64 : (((b & 15) << 2) | (isNaN(c) ? 0 : c >> 6));
        var enc4 = isNaN(c) ? 64 : (c & 63);
        out += _b64.charAt(enc1) + _b64.charAt(enc2) + _b64.charAt(enc3) + _b64.charAt(enc4);
      }
      return out;
    };
  }
  if (typeof global.atob !== 'function') {
    global.atob = function (input) {
      var str = String(input).replace(/[\t\n\f\r ]+/g, '');
      if (str.length % 4 === 1) throw new Error('Invalid base64 string');
      str += '===='.slice(0, (4 - (str.length % 4)) % 4);
      var out = '';
      for (var i = 0; i < str.length; i += 4) {
        var e1 = _b64.indexOf(str.charAt(i));
        var e2 = _b64.indexOf(str.charAt(i + 1));
        var e3 = _b64.indexOf(str.charAt(i + 2));
        var e4 = _b64.indexOf(str.charAt(i + 3));
        if (e1 < 0 || e2 < 0 || e3 < 0 || e4 < 0) throw new Error('Invalid base64 character');
        var c1 = (e1 << 2) | (e2 >> 4);
        var c2 = ((e2 & 15) << 4) | (e3 >> 2);
        var c3 = ((e3 & 3) << 6) | e4;
        out += String.fromCharCode(c1);
        if (e3 !== 64) out += String.fromCharCode(c2);
        if (e4 !== 64) out += String.fromCharCode(c3);
      }
      return out;
    };
  }

  // Timers through outbox
  function __setTimeout(fn, delay) {
    if (typeof fn !== 'function') {
      throw new TypeError('setTimeout requires a function');
    }
    var args = Array.prototype.slice.call(arguments, 2);
    var id = __nextReqId++;
    var ms = typeof delay === 'number' && delay > 0 ? Math.min(Math.floor(delay), 30000) : 0;
    __pendingTimers[id] = { fn: fn, args: args };
    __outbox.push({ kind: 'timer', id: id, delayMs: ms });
    return id;
  }

  function __clearTimeout(id) {
    delete __pendingTimers[id];
  }

  global.setTimeout = __setTimeout;
  global.clearTimeout = __clearTimeout;

  // Headers polyfill
  function __Headers(init) {
    this._map = Object.create(null);
    if (!init) return;
    if (init instanceof __Headers) {
      var keys = Object.keys(init._map);
      for (var i = 0; i < keys.length; i++) {
        this._map[keys[i]] = init._map[keys[i]];
      }
    } else if (Array.isArray(init)) {
      for (var j = 0; j < init.length; j++) {
        var pair = init[j];
        if (pair && pair.length >= 2) this.append(pair[0], pair[1]);
      }
    } else if (typeof init === 'object') {
      var oKeys = Object.keys(init);
      for (var k = 0; k < oKeys.length; k++) {
        this.set(oKeys[k], init[oKeys[k]]);
      }
    }
  }
  __Headers.prototype.append = function (name, value) {
    var k = String(name).toLowerCase();
    var v = String(value);
    this._map[k] = this._map[k] ? this._map[k] + ', ' + v : v;
  };
  __Headers.prototype.delete = function (name) {
    delete this._map[String(name).toLowerCase()];
  };
  __Headers.prototype.get = function (name) {
    var k = String(name).toLowerCase();
    return Object.prototype.hasOwnProperty.call(this._map, k) ? this._map[k] : null;
  };
  __Headers.prototype.has = function (name) {
    return Object.prototype.hasOwnProperty.call(this._map, String(name).toLowerCase());
  };
  __Headers.prototype.set = function (name, value) {
    this._map[String(name).toLowerCase()] = String(value);
  };
  __Headers.prototype.forEach = function (cb, thisArg) {
    var keys = Object.keys(this._map);
    for (var i = 0; i < keys.length; i++) {
      cb.call(thisArg, this._map[keys[i]], keys[i], this);
    }
  };
  __Headers.prototype.entries = function () {
    var keys = Object.keys(this._map);
    var idx = 0;
    var map = this._map;
    return {
      next: function () {
        if (idx >= keys.length) return { done: true, value: undefined };
        var k = keys[idx++];
        return { done: false, value: [k, map[k]] };
      },
      [Symbol.iterator]: function () { return this; },
    };
  };
  __Headers.prototype.keys = function () {
    return Object.keys(this._map)[Symbol.iterator]();
  };
  __Headers.prototype.values = function () {
    var map = this._map;
    return Object.keys(map).map(function (k) { return map[k]; })[Symbol.iterator]();
  };
  __Headers.prototype[Symbol.iterator] = __Headers.prototype.entries;
  __Headers.prototype.__toPlainObject = function () {
    var out = {};
    var keys = Object.keys(this._map);
    for (var i = 0; i < keys.length; i++) out[keys[i]] = this._map[keys[i]];
    return out;
  };
  Object.defineProperty(__Headers.prototype, 'map', {
    get: function () { return this._map; },
  });
  global.Headers = __Headers;

  // AbortSignal / AbortController polyfill
  function __AbortSignal() {
    this.aborted = false;
    this.reason = undefined;
    this._listeners = [];
  }
  __AbortSignal.prototype.addEventListener = function (type, cb) {
    if (type === 'abort' && typeof cb === 'function') this._listeners.push(cb);
  };
  __AbortSignal.prototype.removeEventListener = function (type, cb) {
    if (type !== 'abort') return;
    this._listeners = this._listeners.filter(function (f) { return f !== cb; });
  };
  __AbortSignal.prototype._fire = function (reason) {
    if (this.aborted) return;
    this.aborted = true;
    this.reason = reason || new Error('Aborted');
    for (var i = 0; i < this._listeners.length; i++) {
      try { this._listeners[i]({ type: 'abort' }); } catch (_e) {}
    }
  };
  __AbortSignal.abort = function (reason) {
    var s = new __AbortSignal();
    s.aborted = true;
    s.reason = reason || new Error('Aborted');
    return s;
  };
  __AbortSignal.timeout = function (ms) {
    var s = new __AbortSignal();
    __setTimeout(function () { s._fire(new Error('TimeoutError')); }, ms);
    return s;
  };
  function __AbortController() {
    this.signal = new __AbortSignal();
  }
  __AbortController.prototype.abort = function (reason) {
    this.signal._fire(reason);
  };
  if (typeof global.AbortSignal === 'undefined') global.AbortSignal = __AbortSignal;
  if (typeof global.AbortController === 'undefined') global.AbortController = __AbortController;

  function __Response(payload) {
    this.status = typeof payload.status === 'number' ? payload.status : 0;
    this.statusText = payload.statusText ? String(payload.statusText) : '';
    this.ok = this.status >= 200 && this.status < 300;
    this.url = payload.url ? String(payload.url) : '';
    this.redirected = !!payload.redirected;
    this.headers = new __Headers(payload.headers || {});
    this._bodyText = payload.body != null ? String(payload.body) : '';
    this.bodyUsed = false;
  }
  __Response.prototype.text = function () {
    this.bodyUsed = true;
    return Promise.resolve(this._bodyText);
  };
  __Response.prototype.json = function () {
    this.bodyUsed = true;
    try {
      return Promise.resolve(JSON.parse(this._bodyText));
    } catch (e) {
      return Promise.reject(e);
    }
  };
  __Response.prototype.arrayBuffer = function () {
    this.bodyUsed = true;
    if (typeof TextEncoder === 'function') {
      return Promise.resolve(new TextEncoder().encode(this._bodyText).buffer);
    }
    var buf = new Uint8Array(this._bodyText.length);
    for (var i = 0; i < this._bodyText.length; i++) {
      buf[i] = this._bodyText.charCodeAt(i) & 0xff;
    }
    return Promise.resolve(buf.buffer);
  };
  __Response.prototype.clone = function () {
    return new __Response({
      status: this.status,
      statusText: this.statusText,
      url: this.url,
      redirected: this.redirected,
      headers: this.headers.__toPlainObject(),
      body: this._bodyText,
    });
  };
  global.Response = __Response;

  function __normalizeHeaders(input) {
    if (!input) return {};
    if (input instanceof __Headers || typeof input.__toPlainObject === 'function') {
      return input.__toPlainObject();
    }
    if (typeof Headers !== 'undefined' && input instanceof Headers && typeof input.forEach === 'function') {
      var hObj = {};
      input.forEach(function (v, k) { hObj[String(k)] = String(v); });
      return hObj;
    }
    if (Array.isArray(input)) {
      var arrObj = {};
      for (var i = 0; i < input.length; i++) {
        if (input[i] && input[i].length >= 2) arrObj[String(input[i][0])] = String(input[i][1]);
      }
      return arrObj;
    }
    if (typeof input === 'object') {
      var out = {};
      var keys = Object.keys(input);
      for (var j = 0; j < keys.length; j++) {
        var val = input[keys[j]];
        if (val !== undefined && val !== null) out[String(keys[j])] = String(val);
      }
      return out;
    }
    return {};
  }

  function __fetch(input, init) {
    init = init || {};
    var url = typeof input === 'string'
      ? input
      : (input && typeof input.url === 'string' ? input.url : String(input));
    var method = String(init.method || (input && input.method) || 'GET').toUpperCase();
    var headers = Object.assign(
      __normalizeHeaders(input && input.headers),
      __normalizeHeaders(init.headers)
    );
    var body = init.body !== undefined ? init.body : (input && input.body);
    if (body !== undefined && body !== null && typeof body !== 'string') {
      if (typeof URLSearchParams !== 'undefined' && body instanceof URLSearchParams) {
        body = body.toString();
      } else {
        body = String(body);
      }
    }
    var signal = init.signal;
    if (signal && signal.aborted) {
      var err = new Error('The operation was aborted.');
      err.name = 'AbortError';
      return Promise.reject(err);
    }
    var redirectMode = init.redirect ? String(init.redirect).toLowerCase() : 'follow';
    var followRedirects = redirectMode !== 'manual';
    var id = __nextReqId++;
    return new Promise(function (resolve, reject) {
      __pendingHttp[id] = { resolve: resolve, reject: reject };
      if (signal && typeof signal.addEventListener === 'function') {
        signal.addEventListener('abort', function () {
          if (__pendingHttp[id]) {
            delete __pendingHttp[id];
            var abortErr = new Error('The operation was aborted.');
            abortErr.name = 'AbortError';
            reject(abortErr);
          }
        });
      }
      __outbox.push({
        kind: 'http',
        id: id,
        url: url,
        method: method,
        headers: headers,
        body: body == null ? null : String(body),
        followRedirects: followRedirects,
      });
    });
  }
  global.fetch = __fetch;

  // Compact axios shim over __fetch
  function __buildAxiosUrl(url, params) {
    if (!params || typeof params !== 'object') return url;
    var parts = [];
    var keys = Object.keys(params);
    for (var i = 0; i < keys.length; i++) {
      var v = params[keys[i]];
      if (v === undefined || v === null) continue;
      parts.push(encodeURIComponent(keys[i]) + '=' + encodeURIComponent(String(v)));
    }
    if (!parts.length) return url;
    return url + (url.indexOf('?') >= 0 ? '&' : '?') + parts.join('&');
  }

  function __makeAxios(defaults) {
    defaults = defaults || {};
    function axiosInstance(urlOrConfig, maybeConfig) {
      var cfg = typeof urlOrConfig === 'string'
        ? Object.assign({}, defaults, maybeConfig || {}, { url: urlOrConfig })
        : Object.assign({}, defaults, urlOrConfig || {});
      var targetUrl = cfg.url || '';
      if (cfg.baseURL && targetUrl.indexOf('://') === -1) {
        targetUrl = String(cfg.baseURL).replace(/\/+$/, '') + '/' + String(targetUrl).replace(/^\/+/, '');
      }
      targetUrl = __buildAxiosUrl(targetUrl, cfg.params);
      var method = String(cfg.method || 'GET').toUpperCase();
      var headers = Object.assign({}, __normalizeHeaders(defaults.headers), __normalizeHeaders(cfg.headers));
      var data = cfg.data;
      if (data !== undefined && data !== null && typeof data === 'object' && !(typeof URLSearchParams !== 'undefined' && data instanceof URLSearchParams)) {
        data = JSON.stringify(data);
        if (!headers['content-type'] && !headers['Content-Type']) {
          headers['Content-Type'] = 'application/json';
        }
      }
      var maxRedir = typeof cfg.maxRedirects === 'number' ? cfg.maxRedirects : 5;
      var fetchInit = {
        method: method,
        headers: headers,
        redirect: maxRedir <= 0 ? 'manual' : 'follow',
      };
      if (data !== undefined && data !== null && method !== 'GET' && method !== 'HEAD') {
        fetchInit.body = data;
      }
      return __fetch(targetUrl, fetchInit).then(function (resp) {
        return resp.text().then(function (txt) {
          var parsedData = txt;
          var responseType = cfg.responseType ? String(cfg.responseType).toLowerCase() : '';
          if (responseType !== 'text') {
            var trimmed = txt.trim();
            if (responseType === 'json' || (trimmed.length > 0 && (trimmed[0] === '{' || trimmed[0] === '['))) {
              try {
                parsedData = JSON.parse(txt);
              } catch (_e) {
                if (responseType === 'json') parsedData = null;
              }
            }
          }
          var plainHeaders = resp.headers.__toPlainObject();
          var axResp = {
            data: parsedData,
            status: resp.status,
            statusText: resp.statusText,
            headers: plainHeaders,
            config: cfg,
            request: { responseURL: resp.url },
          };
          var validate = typeof cfg.validateStatus === 'function'
            ? cfg.validateStatus
            : function (s) { return s >= 200 && s < 300; };
          if (!validate(resp.status)) {
            var err = new Error('Request failed with status code ' + resp.status);
            err.isAxiosError = true;
            err.response = axResp;
            err.status = resp.status;
            err.config = cfg;
            throw err;
          }
          return axResp;
        });
      });
    }
    axiosInstance.request = function (cfg) { return axiosInstance(cfg); };
    axiosInstance.get = function (url, cfg) { return axiosInstance(url, Object.assign({}, cfg, { method: 'GET' })); };
    axiosInstance.head = function (url, cfg) { return axiosInstance(url, Object.assign({}, cfg, { method: 'HEAD' })); };
    axiosInstance.delete = function (url, cfg) { return axiosInstance(url, Object.assign({}, cfg, { method: 'DELETE' })); };
    axiosInstance.post = function (url, data, cfg) { return axiosInstance(url, Object.assign({}, cfg, { method: 'POST', data: data })); };
    axiosInstance.put = function (url, data, cfg) { return axiosInstance(url, Object.assign({}, cfg, { method: 'PUT', data: data })); };
    axiosInstance.patch = function (url, data, cfg) { return axiosInstance(url, Object.assign({}, cfg, { method: 'PATCH', data: data })); };
    axiosInstance.create = function (nextDefaults) {
      return __makeAxios(Object.assign({}, defaults, nextDefaults || {}));
    };
    axiosInstance.default = axiosInstance;
    return axiosInstance;
  }
  var __axios = __makeAxios({});

  // Compact pure-JS CryptoJS implementation (enc + MD5/SHA1/SHA256 + HMAC + AES)
  var __CryptoJS = (function () {
    function WordArray(words, sigBytes) {
      this.words = words || [];
      this.sigBytes = sigBytes !== undefined ? sigBytes : this.words.length * 4;
    }
    WordArray.prototype.toString = function (encoder) {
      return (encoder || Hex).stringify(this);
    };
    WordArray.prototype.concat = function (wa) {
      var a = this.words, b = wa.words, aSig = this.sigBytes, bSig = wa.sigBytes;
      this.clamp();
      if (aSig % 4) {
        for (var i = 0; i < bSig; i++) {
          var byte = (b[i >>> 2] >>> (24 - (i % 4) * 8)) & 0xff;
          a[(aSig + i) >>> 2] |= byte << (24 - ((aSig + i) % 4) * 8);
        }
      } else {
        for (var j = 0; j < bSig; j += 4) a[(aSig + j) >>> 2] = b[j >>> 2];
      }
      this.sigBytes += bSig;
      return this;
    };
    WordArray.prototype.clamp = function () {
      var words = this.words, sigBytes = this.sigBytes;
      words[sigBytes >>> 2] &= 0xffffffff << (32 - (sigBytes % 4) * 8);
      words.length = Math.ceil(sigBytes / 4);
    };
    WordArray.prototype.clone = function () {
      return new WordArray(this.words.slice(0), this.sigBytes);
    };
    WordArray.random = function (nBytes) {
      var words = [];
      for (var i = 0; i < nBytes; i += 4) {
        words.push((Math.random() * 0x100000000) | 0);
      }
      return new WordArray(words, nBytes);
    };

    var Hex = {
      stringify: function (wa) {
        var words = wa.words, sigBytes = wa.sigBytes, chars = [];
        for (var i = 0; i < sigBytes; i++) {
          var b = (words[i >>> 2] >>> (24 - (i % 4) * 8)) & 0xff;
          chars.push((b >>> 4).toString(16), (b & 0x0f).toString(16));
        }
        return chars.join('');
      },
      parse: function (hex) {
        var words = [], len = hex.length;
        for (var i = 0; i < len; i += 2) {
          words[i >>> 3] |= parseInt(hex.substr(i, 2), 16) << (24 - (i % 8) * 4);
        }
        return new WordArray(words, len / 2);
      },
    };
    var Latin1 = {
      stringify: function (wa) {
        var words = wa.words, sigBytes = wa.sigBytes, chars = [];
        for (var i = 0; i < sigBytes; i++) {
          chars.push(String.fromCharCode((words[i >>> 2] >>> (24 - (i % 4) * 8)) & 0xff));
        }
        return chars.join('');
      },
      parse: function (str) {
        var words = [], len = str.length;
        for (var i = 0; i < len; i++) {
          words[i >>> 2] |= (str.charCodeAt(i) & 0xff) << (24 - (i % 4) * 8);
        }
        return new WordArray(words, len);
      },
    };
    var Utf8 = {
      stringify: function (wa) {
        return decodeURIComponent(escape(Latin1.stringify(wa)));
      },
      parse: function (str) {
        return Latin1.parse(unescape(encodeURIComponent(str)));
      },
    };
    var Base64 = {
      stringify: function (wa) {
        wa.clamp();
        return global.btoa(Latin1.stringify(wa));
      },
      parse: function (b64) {
        return Latin1.parse(global.atob(b64));
      },
    };

    function toWordArray(input) {
      return typeof input === 'string' ? Utf8.parse(input) : input.clone();
    }
    function wordArrayToBytes(wa) {
      var out = new Uint8Array(wa.sigBytes);
      for (var i = 0; i < wa.sigBytes; i++) {
        out[i] = (wa.words[i >>> 2] >>> (24 - (i % 4) * 8)) & 0xff;
      }
      return out;
    }
    function bytesToWordArray(bytes) {
      var words = [];
      for (var i = 0; i < bytes.length; i++) {
        words[i >>> 2] |= (bytes[i] & 0xff) << (24 - (i % 4) * 8);
      }
      return new WordArray(words, bytes.length);
    }

    // MD5
    var md5K = [];
    for (var mk = 0; mk < 64; mk++) md5K[mk] = (Math.abs(Math.sin(mk + 1)) * 0x100000000) | 0;
    function md5Raw(bytes) {
      var len = bytes.length;
      var words = [];
      for (var i = 0; i < len; i++) {
        words[i >>> 2] |= bytes[i] << ((i % 4) * 8);
      }
      words[len >>> 2] |= 0x80 << ((len % 4) * 8);
      var nWords = (((len + 8) >>> 6) + 1) << 4;
      while (words.length < nWords) words.push(0);
      var bitLen = len * 8;
      words[nWords - 2] = bitLen | 0;
      words[nWords - 1] = (len / 0x20000000) | 0;
      var a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
      var S = [7,12,17,22,5,9,14,20,4,11,16,23,6,10,15,21];
      for (var j = 0; j < words.length; j += 16) {
        var a = a0, b = b0, c = c0, d = d0;
        for (var r = 0; r < 64; r++) {
          var f, g;
          if (r < 16) { f = (b & c) | ((~b) & d); g = r; }
          else if (r < 32) { f = (d & b) | ((~d) & c); g = (5 * r + 1) % 16; }
          else if (r < 48) { f = b ^ c ^ d; g = (3 * r + 5) % 16; }
          else { f = c ^ (b | (~d)); g = (7 * r) % 16; }
          var tmp = d;
          d = c; c = b;
          var sum = (a + f + md5K[r] + (words[j + g] | 0)) | 0;
          var shift = S[((r >>> 4) * 4) + (r % 4)];
          b = (b + ((sum << shift) | (sum >>> (32 - shift)))) | 0;
          a = tmp;
        }
        a0 = (a0 + a) | 0; b0 = (b0 + b) | 0; c0 = (c0 + c) | 0; d0 = (d0 + d) | 0;
      }
      var res = new Uint8Array(16);
      var hs = [a0, b0, c0, d0];
      for (var x = 0; x < 4; x++) {
        res[x * 4] = hs[x] & 0xff;
        res[x * 4 + 1] = (hs[x] >>> 8) & 0xff;
        res[x * 4 + 2] = (hs[x] >>> 16) & 0xff;
        res[x * 4 + 3] = (hs[x] >>> 24) & 0xff;
      }
      return bytesToWordArray(res);
    }
    function MD5(msg) { return md5Raw(wordArrayToBytes(toWordArray(msg))); }

    // SHA1
    function sha1Raw(bytes) {
      var words = [];
      for (var i = 0; i < bytes.length; i++) {
        words[i >>> 2] |= bytes[i] << (24 - (i % 4) * 8);
      }
      words[bytes.length >>> 2] |= 0x80 << (24 - (bytes.length % 4) * 8);
      words[(((bytes.length + 8) >> 6) + 1) * 16 - 1] = bytes.length * 8;
      var h0 = 0x67452301, h1 = 0xefcdab89, h2 = 0x98badcfe, h3 = 0x10325476, h4 = 0xc3d2e1f0;
      var W = new Array(80);
      for (var j = 0; j < words.length; j += 16) {
        var a = h0, b = h1, c = h2, d = h3, e = h4;
        for (var t = 0; t < 80; t++) {
          if (t < 16) W[t] = words[j + t] | 0;
          else {
            var n = W[t - 3] ^ W[t - 8] ^ W[t - 14] ^ W[t - 16];
            W[t] = (n << 1) | (n >>> 31);
          }
          var f, k;
          if (t < 20) { f = (b & c) | ((~b) & d); k = 0x5a827999; }
          else if (t < 40) { f = b ^ c ^ d; k = 0x6ed9eba1; }
          else if (t < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8f1bbcdc; }
          else { f = b ^ c ^ d; k = 0xca62c1d6; }
          var temp = (((a << 5) | (a >>> 27)) + f + e + k + W[t]) | 0;
          e = d; d = c; c = (b << 30) | (b >>> 2); b = a; a = temp;
        }
        h0 = (h0 + a) | 0; h1 = (h1 + b) | 0; h2 = (h2 + c) | 0; h3 = (h3 + d) | 0; h4 = (h4 + e) | 0;
      }
      return new WordArray([h0, h1, h2, h3, h4], 20);
    }
    function SHA1(msg) { return sha1Raw(wordArrayToBytes(toWordArray(msg))); }

    // SHA256
    var sha256K = [
      0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
      0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
      0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
      0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
      0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
      0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
      0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
      0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,
    ];
    function rotr(x, n) { return (x >>> n) | (x << (32 - n)); }
    function sha256Raw(bytes) {
      var words = [];
      for (var i = 0; i < bytes.length; i++) {
        words[i >>> 2] |= bytes[i] << (24 - (i % 4) * 8);
      }
      words[bytes.length >>> 2] |= 0x80 << (24 - (bytes.length % 4) * 8);
      words[(((bytes.length + 8) >> 6) + 1) * 16 - 1] = bytes.length * 8;
      var H = [0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19];
      var W = new Array(64);
      for (var j = 0; j < words.length; j += 16) {
        for (var t = 0; t < 16; t++) W[t] = words[j + t] | 0;
        for (var t2 = 16; t2 < 64; t2++) {
          var s0 = rotr(W[t2 - 15], 7) ^ rotr(W[t2 - 15], 18) ^ (W[t2 - 15] >>> 3);
          var s1 = rotr(W[t2 - 2], 17) ^ rotr(W[t2 - 2], 19) ^ (W[t2 - 2] >>> 10);
          W[t2] = (W[t2 - 16] + s0 + W[t2 - 7] + s1) | 0;
        }
        var a=H[0],b=H[1],c=H[2],d=H[3],e=H[4],f=H[5],g=H[6],h=H[7];
        for (var r = 0; r < 64; r++) {
          var S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
          var ch = (e & f) ^ ((~e) & g);
          var temp1 = (h + S1 + ch + sha256K[r] + W[r]) | 0;
          var S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
          var maj = (a & b) ^ (a & c) ^ (b & c);
          var temp2 = (S0 + maj) | 0;
          h = g; g = f; f = e; e = (d + temp1) | 0; d = c; c = b; b = a; a = (temp1 + temp2) | 0;
        }
        H[0]=(H[0]+a)|0; H[1]=(H[1]+b)|0; H[2]=(H[2]+c)|0; H[3]=(H[3]+d)|0;
        H[4]=(H[4]+e)|0; H[5]=(H[5]+f)|0; H[6]=(H[6]+g)|0; H[7]=(H[7]+h)|0;
      }
      return new WordArray(H, 32);
    }
    function SHA256(msg) { return sha256Raw(wordArrayToBytes(toWordArray(msg))); }

    function makeHmac(hasherFn) {
      return function (msg, key) {
        var kBytes = wordArrayToBytes(toWordArray(key));
        if (kBytes.length > 64) kBytes = wordArrayToBytes(hasherFn(bytesToWordArray(kBytes)));
        var ipad = new Uint8Array(64), opad = new Uint8Array(64);
        for (var i = 0; i < 64; i++) {
          var kb = i < kBytes.length ? kBytes[i] : 0;
          ipad[i] = kb ^ 0x36;
          opad[i] = kb ^ 0x5c;
        }
        var mBytes = wordArrayToBytes(toWordArray(msg));
        var inner = new Uint8Array(64 + mBytes.length);
        inner.set(ipad, 0); inner.set(mBytes, 64);
        var iHash = wordArrayToBytes(hasherFn(bytesToWordArray(inner)));
        var outer = new Uint8Array(64 + iHash.length);
        outer.set(opad, 0); outer.set(iHash, 64);
        return hasherFn(bytesToWordArray(outer));
      };
    }

    // AES-128/192/256 (ECB/CBC + PKCS7/NoPadding + OpenSSL EVP_BytesToKey)
    var SBOX = [
      0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
      0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
      0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
      0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
      0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
      0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
      0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
      0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
      0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
      0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
      0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
      0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
      0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
      0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
      0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
      0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16,
    ];
    var INV_SBOX = new Array(256);
    for (var sb = 0; sb < 256; sb++) INV_SBOX[SBOX[sb]] = sb;
    var RCON = [0x00,0x01,0x02,0x04,0x08,0x10,0x20,0x40,0x80,0x1b,0x36];
    function xtime(a) { return ((a << 1) ^ ((a & 0x80) ? 0x1b : 0)) & 0xff; }
    function gmul(a, b) {
      var p = 0;
      for (var i = 0; i < 8; i++) {
        if (b & 1) p ^= a;
        a = xtime(a); b >>>= 1;
      }
      return p;
    }
    function expandKey(keyBytes) {
      var nk = keyBytes.length >>> 2;
      if (nk !== 4 && nk !== 6 && nk !== 8) {
        var padded = new Uint8Array(32);
        padded.set(keyBytes.subarray(0, 32));
        keyBytes = padded;
        nk = 8;
      }
      var nr = nk + 6;
      var w = new Uint8Array((nr + 1) * 16);
      w.set(keyBytes);
      var temp = new Uint8Array(4);
      for (var i = nk; i < (nr + 1) * 4; i++) {
        var off = (i - 1) * 4;
        temp[0] = w[off]; temp[1] = w[off + 1]; temp[2] = w[off + 2]; temp[3] = w[off + 3];
        if (i % nk === 0) {
          var t0 = temp[0];
          temp[0] = SBOX[temp[1]] ^ RCON[i / nk];
          temp[1] = SBOX[temp[2]];
          temp[2] = SBOX[temp[3]];
          temp[3] = SBOX[t0];
        } else if (nk > 6 && i % nk === 4) {
          temp[0] = SBOX[temp[0]]; temp[1] = SBOX[temp[1]];
          temp[2] = SBOX[temp[2]]; temp[3] = SBOX[temp[3]];
        }
        var prev = (i - nk) * 4;
        var cur = i * 4;
        w[cur] = w[prev] ^ temp[0];
        w[cur + 1] = w[prev + 1] ^ temp[1];
        w[cur + 2] = w[prev + 2] ^ temp[2];
        w[cur + 3] = w[prev + 3] ^ temp[3];
      }
      return { w: w, nr: nr };
    }
    function aesEncryptBlock(block, exp) {
      var s = new Uint8Array(block);
      var w = exp.w, nr = exp.nr;
      for (var i = 0; i < 16; i++) s[i] ^= w[i];
      for (var r = 1; r <= nr; r++) {
        for (var j = 0; j < 16; j++) s[j] = SBOX[s[j]];
        var t1=s[1]; s[1]=s[5]; s[5]=s[9]; s[9]=s[13]; s[13]=t1;
        var t2=s[2], t6=s[6]; s[2]=s[10]; s[6]=s[14]; s[10]=t2; s[14]=t6;
        var t15=s[15]; s[15]=s[11]; s[11]=s[7]; s[7]=s[3]; s[3]=t15;
        if (r < nr) {
          for (var c = 0; c < 16; c += 4) {
            var a0=s[c],a1=s[c+1],a2=s[c+2],a3=s[c+3];
            s[c]   = gmul(a0,2)^gmul(a1,3)^a2^a3;
            s[c+1] = a0^gmul(a1,2)^gmul(a2,3)^a3;
            s[c+2] = a0^a1^gmul(a2,2)^gmul(a3,3);
            s[c+3] = gmul(a0,3)^a1^a2^gmul(a3,2);
          }
        }
        var rk = r * 16;
        for (var k = 0; k < 16; k++) s[k] ^= w[rk + k];
      }
      return s;
    }
    function aesDecryptBlock(block, exp) {
      var s = new Uint8Array(block);
      var w = exp.w, nr = exp.nr;
      var rk = nr * 16;
      for (var i = 0; i < 16; i++) s[i] ^= w[rk + i];
      for (var r = nr - 1; r >= 0; r--) {
        var t13=s[13]; s[13]=s[9]; s[9]=s[5]; s[5]=s[1]; s[1]=t13;
        var t2=s[2], t6=s[6]; s[2]=s[10]; s[6]=s[14]; s[10]=t2; s[14]=t6;
        var t3=s[3]; s[3]=s[7]; s[7]=s[11]; s[11]=s[15]; s[15]=t3;
        for (var j = 0; j < 16; j++) s[j] = INV_SBOX[s[j]];
        rk = r * 16;
        for (var k = 0; k < 16; k++) s[k] ^= w[rk + k];
        if (r > 0) {
          for (var c = 0; c < 16; c += 4) {
            var a0=s[c],a1=s[c+1],a2=s[c+2],a3=s[c+3];
            s[c]   = gmul(a0,14)^gmul(a1,11)^gmul(a2,13)^gmul(a3,9);
            s[c+1] = gmul(a0,9)^gmul(a1,14)^gmul(a2,11)^gmul(a3,13);
            s[c+2] = gmul(a0,13)^gmul(a1,9)^gmul(a2,14)^gmul(a3,11);
            s[c+3] = gmul(a0,11)^gmul(a1,13)^gmul(a2,9)^gmul(a3,14);
          }
        }
      }
      return s;
    }
    function evpKdf(passwordBytes, saltBytes) {
      var total = new Uint8Array(48);
      var offset = 0;
      var prev = null;
      while (offset < 48) {
        var inLen = (prev ? prev.length : 0) + passwordBytes.length + (saltBytes ? saltBytes.length : 0);
        var buf = new Uint8Array(inLen);
        var p = 0;
        if (prev) { buf.set(prev, p); p += prev.length; }
        buf.set(passwordBytes, p); p += passwordBytes.length;
        if (saltBytes) buf.set(saltBytes, p);
        prev = wordArrayToBytes(md5Raw(buf));
        var take = Math.min(prev.length, 48 - offset);
        total.set(prev.subarray(0, take), offset);
        offset += take;
      }
      return { key: total.subarray(0, 32), iv: total.subarray(32, 48) };
    }
    var modes = { CBC: 'cbc', ECB: 'ecb' };
    var pads = { Pkcs7: 'pkcs7', NoPadding: 'nopad', ZeroPadding: 'zero' };
    var AES = {
      encrypt: function (message, key, cfg) {
        cfg = cfg || {};
        var msgBytes = wordArrayToBytes(toWordArray(message));
        var keyBytes, ivBytes, saltWA = null;
        if (typeof key === 'string') {
          saltWA = WordArray.random(8);
          var derived = evpKdf(wordArrayToBytes(Utf8.parse(key)), wordArrayToBytes(saltWA));
          keyBytes = derived.key; ivBytes = derived.iv;
        } else {
          keyBytes = wordArrayToBytes(key);
          ivBytes = cfg.iv ? wordArrayToBytes(cfg.iv) : new Uint8Array(16);
        }
        var pad = cfg.padding || pads.Pkcs7;
        var mode = cfg.mode || modes.CBC;
        var padded;
        if (pad === pads.Pkcs7) {
          var pLen = 16 - (msgBytes.length % 16);
          padded = new Uint8Array(msgBytes.length + pLen);
          padded.set(msgBytes);
          for (var i = msgBytes.length; i < padded.length; i++) padded[i] = pLen;
        } else {
          var zLen = Math.ceil(msgBytes.length / 16) * 16;
          padded = new Uint8Array(zLen);
          padded.set(msgBytes);
        }
        var exp = expandKey(keyBytes);
        var out = new Uint8Array(padded.length);
        var prev = ivBytes;
        for (var b = 0; b < padded.length; b += 16) {
          var blk = new Uint8Array(padded.subarray(b, b + 16));
          if (mode === modes.CBC) {
            for (var x = 0; x < 16; x++) blk[x] ^= prev[x];
          }
          var enc = aesEncryptBlock(blk, exp);
          out.set(enc, b);
          prev = enc;
        }
        var cipherWA = bytesToWordArray(out);
        var ivWA = bytesToWordArray(ivBytes);
        var keyWA = bytesToWordArray(keyBytes);
        return {
          ciphertext: cipherWA,
          iv: ivWA,
          key: keyWA,
          salt: saltWA,
          toString: function (formatter) {
            if (formatter && typeof formatter.stringify === 'function') {
              return formatter.stringify(this);
            }
            if (saltWA) {
              var full = Utf8.parse('Salted__').concat(saltWA).concat(cipherWA);
              return Base64.stringify(full);
            }
            return Base64.stringify(cipherWA);
          },
        };
      },
      decrypt: function (cipherInput, key, cfg) {
        cfg = cfg || {};
        var cipherBytes, saltBytes = null;
        if (typeof cipherInput === 'string') {
          var raw = wordArrayToBytes(Base64.parse(cipherInput));
          if (raw.length >= 16 && raw[0] === 0x53 && raw[1] === 0x61 && raw[2] === 0x6c &&
              raw[3] === 0x74 && raw[4] === 0x65 && raw[5] === 0x64 && raw[6] === 0x5f && raw[7] === 0x5f) {
            saltBytes = raw.subarray(8, 16);
            cipherBytes = raw.subarray(16);
          } else {
            cipherBytes = raw;
          }
        } else if (cipherInput && cipherInput.ciphertext) {
          cipherBytes = wordArrayToBytes(cipherInput.ciphertext);
          if (cipherInput.salt) saltBytes = wordArrayToBytes(cipherInput.salt);
        } else {
          cipherBytes = wordArrayToBytes(cipherInput);
        }
        var keyBytes, ivBytes;
        if (typeof key === 'string') {
          var derived = evpKdf(wordArrayToBytes(Utf8.parse(key)), saltBytes);
          keyBytes = derived.key;
          ivBytes = cfg.iv ? wordArrayToBytes(cfg.iv) : derived.iv;
        } else {
          keyBytes = wordArrayToBytes(key);
          ivBytes = cfg.iv ? wordArrayToBytes(cfg.iv) : new Uint8Array(16);
        }
        var mode = cfg.mode || modes.CBC;
        var pad = cfg.padding || pads.Pkcs7;
        var exp = expandKey(keyBytes);
        var out = new Uint8Array(cipherBytes.length);
        var prev = ivBytes;
        for (var b = 0; b < cipherBytes.length; b += 16) {
          var blk = cipherBytes.subarray(b, b + 16);
          var dec = aesDecryptBlock(blk, exp);
          if (mode === modes.CBC) {
            for (var x = 0; x < 16; x++) dec[x] ^= prev[x];
          }
          out.set(dec, b);
          prev = blk;
        }
        var outLen = out.length;
        if (pad === pads.Pkcs7 && outLen > 0) {
          var pVal = out[outLen - 1];
          if (pVal >= 1 && pVal <= 16) outLen -= pVal;
        }
        return bytesToWordArray(out.subarray(0, outLen));
      },
    };
    return {
      lib: { WordArray: WordArray },
      enc: { Hex: Hex, Latin1: Latin1, Utf8: Utf8, Base64: Base64 },
      mode: modes,
      pad: pads,
      MD5: MD5,
      SHA1: SHA1,
      SHA256: SHA256,
      HmacMD5: makeHmac(MD5),
      HmacSHA1: makeHmac(SHA1),
      HmacSHA256: makeHmac(SHA256),
      AES: AES,
    };
  })();

  function __require(name) {
    switch (String(name)) {
      case 'cheerio':
      case 'cheerio-without-node-native':
        if (global.__cheerio) return global.__cheerio;
        throw new Error('cheerio runtime bundle is not loaded');
      case 'axios':
        return __axios;
      case 'crypto-js':
        return __CryptoJS;
      case 'url':
        return { URL: global.URL, URLSearchParams: global.URLSearchParams };
      case 'buffer':
        return { Buffer: global.Buffer };
      case 'dayjs':
        return global.__dayjs;
      default:
        throw new Error('Cannot find module: ' + name);
    }
  }

  global.__nuvioDrainOutbox = function () {
    return JSON.stringify(__outbox.splice(0));
  };

  global.__nuvioDrainLogs = function () {
    return JSON.stringify(__logs.splice(0));
  };

  global.__nuvioResolveHttp = function (id, payloadJson) {
    var entry = __pendingHttp[id];
    if (!entry) return;
    delete __pendingHttp[id];
    try {
      var payload = JSON.parse(payloadJson);
      entry.resolve(new __Response(payload));
    } catch (e) {
      entry.reject(e);
    }
  };

  global.__nuvioRejectHttp = function (id, errorMessage) {
    var entry = __pendingHttp[id];
    if (!entry) return;
    delete __pendingHttp[id];
    entry.reject(new Error(errorMessage || 'Network request failed'));
  };

  global.__nuvioResolveTimer = function (id) {
    var entry = __pendingTimers[id];
    if (!entry) return;
    delete __pendingTimers[id];
    entry.fn.apply(global, entry.args);
  };

  global.__nuvioLoadModule = function (code, userConfig, tmdbApiKey) {
    global.SCRAPER_SETTINGS = userConfig || {};
    global.TMDB_API_KEY = tmdbApiKey || '';
    delete global.getStreams;
    delete global.onSettings;
    __loadedExports = null;
    __logs = [];
    __outbox = [];
    __pendingHttp = Object.create(null);
    __pendingTimers = Object.create(null);
    var mod = { exports: {} };
    var wrapper = new Function(
      'exports',
      'require',
      'module',
      '__filename',
      '__dirname',
      'setTimeout',
      'clearTimeout',
      'console',
      'fetch',
      String(code) +
        '\n;if (typeof module.exports !== "function" && (!module.exports || typeof module.exports.getStreams !== "function")) {' +
        '  if (typeof getStreams === "function") {' +
        '    module.exports = Object.assign(module.exports || {}, { getStreams: getStreams });' +
        '  } else if (typeof globalThis.getStreams === "function") {' +
        '    module.exports = Object.assign(module.exports || {}, { getStreams: globalThis.getStreams });' +
        '  }' +
        '}'
    );
    wrapper(
      mod.exports,
      __require,
      mod,
      'scraper.js',
      '/',
      __setTimeout,
      __clearTimeout,
      __capturedConsole,
      __fetch
    );
    __loadedExports = mod.exports;
    return 'ok';
  };

  global.__nuvioGetSettings = function () {
    __runState = { done: false, ok: false, streamsJson: '[]', error: null };
    return Promise.resolve().then(function () {
      var owner = [__loadedExports, __loadedExports && __loadedExports.default, global]
        .find(function (candidate) {
          return candidate && typeof candidate.onSettings === 'function';
        });
      return owner ? owner.onSettings() : [];
    }).then(function (layout) {
      var json = JSON.stringify(Array.isArray(layout) ? layout : []);
      __runState = { done: true, ok: true, streamsJson: json, error: null };
      return json;
    }).catch(function (err) {
      __runState = {
        done: true,
        ok: false,
        streamsJson: '[]',
        error: err && err.message ? String(err.message) : String(err),
      };
    });
  };

  global.__nuvioInvoke = function (tmdbId, mediaType, season, episode, userConfig, tmdbApiKey) {
    global.SCRAPER_SETTINGS = userConfig || {};
    global.TMDB_API_KEY = tmdbApiKey || '';
    __runState = {
      done: false,
      ok: false,
      streamsJson: '[]',
      error: null,
      stack: null,
    };
    var fn = null;
    if (typeof __loadedExports === 'function') {
      fn = __loadedExports;
    } else if (__loadedExports && typeof __loadedExports.getStreams === 'function') {
      fn = __loadedExports.getStreams;
    } else if (__loadedExports && __loadedExports.default && typeof __loadedExports.default.getStreams === 'function') {
      fn = __loadedExports.default.getStreams;
    } else if (typeof global.getStreams === 'function') {
      fn = global.getStreams;
    }
    if (typeof fn !== 'function') {
      __runState = {
        done: true,
        ok: false,
        streamsJson: '[]',
        error: 'Scraper does not export getStreams(tmdbId, mediaType, season, episode)',
        stack: null,
      };
      return 'done';
    }
    try {
      Promise.resolve(fn(tmdbId, mediaType, season, episode, userConfig || {}))
        .then(function (raw) {
          var list = [];
          if (Array.isArray(raw)) {
            list = raw;
          } else if (raw && Array.isArray(raw.streams)) {
            list = raw.streams;
          } else if (raw && typeof raw === 'object' && typeof raw.url === 'string') {
            list = [raw];
          }
          __runState = {
            done: true,
            ok: true,
            streamsJson: JSON.stringify(list),
            error: null,
            stack: null,
          };
        })
        .catch(function (err) {
          __runState = {
            done: true,
            ok: false,
            streamsJson: '[]',
            error: err && err.message ? String(err.message) : String(err),
            stack: err && err.stack ? String(err.stack) : null,
          };
        });
    } catch (syncErr) {
      __runState = {
        done: true,
        ok: false,
        streamsJson: '[]',
        error: syncErr && syncErr.message ? String(syncErr.message) : String(syncErr),
        stack: syncErr && syncErr.stack ? String(syncErr.stack) : null,
      };
      return 'done';
    }
    return 'started';
  };

  global.__nuvioPollResult = function () {
    return JSON.stringify(__runState);
  };
})(globalThis);
