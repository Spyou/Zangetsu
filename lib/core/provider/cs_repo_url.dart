import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Cleans up a repository link the user pasted before it is fetched.
///
/// People paste from browsers, Discord, Telegram and GitHub, and what arrives
/// is often not a bare URL: it comes wrapped in quotes or angle brackets, with
/// a trailing full stop from a sentence, or missing its scheme entirely. Our
/// fetch hands the string straight to `java.net.URL`, which rejects anything
/// without a scheme outright, so those pastes fail with an error that looks
/// like the repo is broken.
///
/// Modelled on CloudStream's own `RepositoryManager.parseRepoUrl`, which
/// accepts `http(s)://` as-is and rewrites its `cloudstreamrepo://` and
/// `https://cs.repo/?` link formats to https. Two deliberate differences:
///
///  * CloudStream REJECTS a scheme-less link (its short-code pattern allows no
///    dots or slashes, so `github.com/u/r.json` matches nothing and returns
///    null). We prepend `https://` instead — it's the single most common paste
///    and there's no ambiguity about what was meant.
///  * Short codes are resolved by [resolveCsRepoUrl], not here, because that
///    needs a network round-trip. Keeping this function synchronous means the
///    paste hygiene stays trivially testable and never touches the network.
///
/// NEVER rejects. Anything it can't improve is returned trimmed and unchanged,
/// so every link that worked before still works and the caller's own error
/// handling is untouched.
String normalizeCsRepoUrl(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return s;

  // Zero-width characters ride along on copies from chat clients and web pages
  // and are invisible in the field, so a "correct-looking" URL fails.
  s = s.replaceAll(RegExp(r'[​-‍﻿]'), '').trim();

  // Markdown/Discord wrap links in <> to suppress previews; chat and docs wrap
  // them in quotes. Strip a matched pair, repeatedly (quoted angle brackets).
  var stripped = true;
  while (stripped && s.length > 1) {
    stripped = false;
    for (final pair in const [
      ['<', '>'],
      ['"', '"'],
      ["'", "'"],
      ['`', '`'],
      ['“', '”'], // smart double quotes
      ['‘', '’'], // smart single quotes
    ]) {
      if (s.startsWith(pair[0]) && s.endsWith(pair[1])) {
        s = s.substring(1, s.length - 1).trim();
        stripped = true;
        break;
      }
    }
  }

  // Sentence punctuation dragged in from prose. A closing bracket is only
  // dropped when nothing opened it, since it can legitimately end a URL.
  while (s.isNotEmpty) {
    final last = s[s.length - 1];
    final isStray =
        last == '.' ||
        last == ',' ||
        last == ';' ||
        last == '!' ||
        ((last == ')' || last == ']') && !s.contains(last == ')' ? '(' : '['));
    if (!isStray) break;
    s = s.substring(0, s.length - 1).trim();
  }

  if (s.isEmpty) return s;

  // CloudStream's own link formats: `cloudstreamrepo://host/...` (the scheme
  // its "add repo" buttons use) and `https://cs.repo/?host/...`.
  final csPrefix = RegExp(
    r'^(cloudstreamrepo://)|^(https?://cs\.repo/\??)',
    caseSensitive: false,
  );
  if (csPrefix.hasMatch(s)) {
    s = s.replaceFirst(csPrefix, '').trim();
    if (s.isEmpty) return s;
    return _hasScheme(s) ? s : 'https://$s';
  }

  if (_hasScheme(s)) return s;

  // Scheme-less: only add one when it actually looks like a host, so a typo or
  // a stray word isn't turned into a plausible-looking URL that then 404s.
  if (_looksLikeHost(s)) return 'https://$s';

  return s;
}

/// Turns the cleaned-up input into a URL that can actually be fetched.
///
/// This is the async half of CloudStream's `parseRepoUrl`: direct URLs pass
/// through, `cloudstreamrepo://` / `https://cs.repo/?` are normalized, and a
/// bare short code (`examplecode`, `othercode`, …) is resolved through
/// `https://cutt.ly/<code>` with redirects disabled. CloudStream's `!code`
/// form goes through `https://py.md/<code>` instead.
///
/// The redirect target is read from the `Location` header, exactly like
/// CloudStream, so a code that points at a 404 page, at cutt.ly itself, or at
/// nothing at all is rejected with a [CsRepoShortcodeException] instead of
/// being handed to the repo fetcher.
Future<String> resolveCsRepoUrl(String raw, {CsShortcodeProbe? probe}) async {
  final normalized = normalizeCsRepoUrl(raw);
  if (normalized.isEmpty) {
    throw const CsRepoShortcodeException(
      '',
      'enter a repository URL or shortcode',
    );
  }

  if (_isHttpUrl(normalized)) return normalized;

  if (!_shortcodePattern.hasMatch(normalized)) {
    throw CsRepoShortcodeException(
      normalized,
      'that is not a repository URL or shortcode',
    );
  }

  String? location;
  try {
    location = await (probe ?? _probeShortcode)(normalized);
  } on TimeoutException {
    throw CsRepoShortcodeException(normalized, 'the lookup timed out');
  } on SocketException {
    throw CsRepoShortcodeException(normalized, 'network error');
  } on Exception {
    throw CsRepoShortcodeException(normalized, 'the lookup failed');
  }

  final resolved = _validShortcodeTarget(location);
  if (resolved == null) {
    throw CsRepoShortcodeException(
      normalized,
      'the code did not lead to a repository URL',
    );
  }
  return resolved;
}

/// Whether [url] is already one of the persisted CloudStream repos.
///
/// Kept next to the resolver so a short code is compared in its RESOLVED form:
/// adding `examplecode` when `https://example.com/repo.json` is installed must be
/// caught as a duplicate, not recorded as a second repo.
bool csRepoUrlIsInstalled(Iterable<Map<dynamic, dynamic>> repos, String url) =>
    repos.any((repo) => (repo['url'] ?? '').toString() == url);

/// Performs the no-redirect lookup for [shortcode] and returns its `Location`.
///
/// Injectable so tests can pin the header handling without a network call.
typedef CsShortcodeProbe = Future<String?> Function(String shortcode);

/// Raised when the add-repo input cannot be turned into a fetchable URL.
/// [toString] is deliberately a user-facing sentence: the add-repo screen shows
/// it in a snackbar verbatim.
class CsRepoShortcodeException implements Exception {
  const CsRepoShortcodeException(this.input, this.reason);

  final String input;
  final String reason;

  @override
  String toString() {
    if (input.isEmpty) return 'Enter a repository URL or shortcode.';
    return "Couldn't resolve '$input' — $reason.";
  }
}

final RegExp _httpScheme = RegExp(r'^https?://', caseSensitive: false);

/// CloudStream's short-code alphabet: letters, digits, `_`, `-` and the `!`
/// prefix used for py.md. Dots and slashes mean it was meant as a URL.
final RegExp _shortcodePattern = RegExp(r'^[a-zA-Z0-9!_-]+$');

/// Any `scheme://`, used by [normalizeCsRepoUrl] to leave custom schemes be.
bool _hasScheme(String s) => RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(s);

bool _isHttpUrl(String s) => _httpScheme.hasMatch(s);

/// `raw.githubusercontent.com/u/r/repo.json`, `example.com`, `1.2.3.4:8080/x`.
/// Requires a dot before the first slash so `justawordwithslash/x` is left be.
bool _looksLikeHost(String s) {
  final firstSlash = s.indexOf('/');
  final authority = firstSlash == -1 ? s : s.substring(0, firstSlash);
  if (authority.isEmpty || !authority.contains('.')) return false;
  if (authority.startsWith('.') || authority.endsWith('.')) return false;
  return RegExp(r'^[A-Za-z0-9.-]+(:[0-9]+)?$').hasMatch(authority);
}

/// Returns [location] when it is a usable repo URL, else null.
///
/// Mirrors CloudStream's rejections: `https://cutt.ly/404*`, the bare
/// `https://cutt.ly` host (with or without a trailing slash), and an empty or
/// missing header. A non-http(s) target is rejected too — the native fetcher
/// only understands those.
String? _validShortcodeTarget(String? location) {
  if (location == null) return null;
  final target = location.trim();
  if (target.isEmpty || !_isHttpUrl(target)) return null;
  if (target.startsWith('https://cutt.ly/404') ||
      target.startsWith('https://py.md/404')) {
    return null;
  }
  final withoutSlash = target.replaceFirst(RegExp(r'/+$'), '');
  if (withoutSlash == 'https://cutt.ly' || withoutSlash == 'https://py.md') {
    return null;
  }
  return target;
}

const Duration _lookupTimeout = Duration(seconds: 15);
const String _lookupUserAgent = 'Mozilla/5.0 (Android) Zangetsu';

/// Default probe: a no-redirect GET, then a Cloudflare DoH retry if cutt.ly's
/// DNS lookup is blocked (CloudStream PR #3257's fallback).
Future<String?> _probeShortcode(String shortcode) async {
  final isPy = shortcode.startsWith('!');
  final host = isPy ? 'py.md' : 'cutt.ly';
  final code = isPy ? shortcode.substring(1) : shortcode;
  final uri = Uri.https(host, '/$code');

  try {
    return await _requestLocation(uri);
  } on Exception catch (error) {
    // py.md has no fallback in CloudStream; only cutt.ly gets the DoH retry.
    if (isPy) rethrow;

    final address = await _cloudflareLookup(host);
    if (address == null) throw error;
    try {
      return await _requestLocation(uri, address: address);
    } on Exception {
      // Report the original failure (the blocked DNS lookup), not the retry.
      throw error;
    }
  }
}

/// GET [uri] without following redirects and return its `Location` header.
///
/// [address] pins the TCP connection to a DoH-resolved IP. The TLS handshake
/// still uses [uri]'s host, so SNI and certificate validation are unchanged.
Future<String?> _requestLocation(Uri uri, {String? address}) async {
  final client = HttpClient()
    ..connectionTimeout = _lookupTimeout
    ..userAgent = _lookupUserAgent;

  if (address != null) {
    client.connectionFactory = (url, proxyHost, proxyPort) async {
      final raw = await Socket.connect(
        address,
        url.port,
        timeout: _lookupTimeout,
      );
      // connectionFactory bypasses HttpClient's own TLS setup, so the socket
      // handed back must already be secure. [url.host] keeps SNI and
      // certificate validation pointed at cutt.ly, not the DoH-resolved IP.
      final SecureSocket secure;
      try {
        secure = await SecureSocket.secure(
          raw,
          host: url.host,
          context: SecurityContext.defaultContext,
        );
      } catch (_) {
        raw.destroy();
        rethrow;
      }
      return ConnectionTask.fromSocket(
        Future<Socket>.value(secure),
        () => secure.destroy(),
      );
    };
  }

  try {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, '*/*');
    final response = await request.close().timeout(_lookupTimeout);
    final location = response.headers.value(HttpHeaders.locationHeader);
    await response.drain<void>();
    return location;
  } finally {
    client.close(force: true);
  }
}

/// Resolve [host] through Cloudflare's DNS-over-HTTPS JSON API.
Future<String?> _cloudflareLookup(String host) async {
  final client = HttpClient()..connectionTimeout = _lookupTimeout;
  try {
    final request = await client.getUrl(
      Uri.https('cloudflare-dns.com', '/dns-query', {
        'name': host,
        'type': 'A',
      }),
    );
    request.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
    final response = await request.close().timeout(_lookupTimeout);
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      return null;
    }
    final body = await utf8.decoder.bind(response).join();
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final answers = decoded['Answer'];
    if (answers is! List) return null;
    for (final answer in answers) {
      if (answer is Map && answer['type'] == 1) {
        final data = answer['data'];
        if (data is String && data.isNotEmpty) return data;
      }
    }
  } on Exception {
    return null;
  } finally {
    client.close(force: true);
  }
  return null;
}
