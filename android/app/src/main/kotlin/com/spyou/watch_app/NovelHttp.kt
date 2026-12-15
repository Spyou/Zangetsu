package com.spyou.watch_app

import android.os.SystemClock
import android.util.Log
import android.webkit.CookieManager
import com.spyou.watch_app.mihon.WebViewVisits
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/**
 * In-memory cookie jar keyed by host, so a Cloudflare clearance cookie set on
 * one request is re-sent on the next within this process. Not persisted
 * across app restarts — ponytail: fine for now, a CF cookie is short-lived
 * and the plugin re-issues requests every session anyway.
 */
internal class InMemoryCookieJar : CookieJar {
    private val store = ConcurrentHashMap<String, List<Cookie>>()
    private val storedAtMs = ConcurrentHashMap<String, Long>()

    override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) {
        if (cookies.isNotEmpty()) {
            store[url.host] = cookies
            // Monotonic, not wall clock: this is only ever compared against
            // the WebView visit stamp, and an NTP correction landing between
            // the two would otherwise order them backwards.
            storedAtMs[url.host] = SystemClock.elapsedRealtime()
        }
    }

    override fun loadForRequest(url: HttpUrl): List<Cookie> {
        // Expiry is an absolute epoch time, so that one comparison stays on
        // the wall clock.
        val now = System.currentTimeMillis()
        val own = store[url.host]?.filter { it.expiresAt > now } ?: emptyList()
        return mergeCookies(
            own = own,
            fromWebView = webViewCookies(url),
            webViewIsNewer = WebViewVisits.isNewerThan(url.host, storedAtMs[url.host] ?: 0L),
        )
    }

    /**
     * Cookies the WebView holds for this host, merged in READ-ONLY.
     *
     * This is what carries a `cf_clearance` earned in the visible solver into
     * the novel client. It only works alongside [NovelHttp.deviceUserAgent]:
     * a clearance is bound to the User-Agent that earned it, so the WebView's
     * cookie is rejected unless our requests present the same UA. Removing
     * either half puts the source straight back to blocked — verified by
     * removing this and watching Novel Updates fail again.
     *
     * Deliberately one-way: nothing received here is written back to the
     * WebView jar, so the novel lane still cannot disturb CloudStream or Mihon
     * cookie state. Which copy wins when both hold a name is [mergeCookies].
     */
    private fun webViewCookies(url: HttpUrl): List<Cookie> {
        val raw = runCatching {
            CookieManager.getInstance().getCookie(url.toString())
        }.getOrNull() ?: return emptyList()
        if (raw.isBlank()) return emptyList()
        return raw.split(';').mapNotNull { pair ->
            val t = pair.trim()
            val eq = t.indexOf('=')
            if (eq <= 0) return@mapNotNull null
            runCatching {
                Cookie.Builder().name(t.substring(0, eq)).value(t.substring(eq + 1))
                    .domain(url.host).build()
            }.getOrNull()
        }
    }
}

/**
 * Merges the jar's own cookies with the WebView's, deciding by AGE which copy
 * of a shared name is sent.
 *
 * Normally the locally-held one wins: it came off a response to one of our own
 * requests, so a fresh response cookie is never shadowed by a stale WebView
 * one. That is what carries a `cf_clearance` correctly and it stays the
 * default.
 *
 * It is backwards the moment the user signs in. A logged-out session cookie is
 * stamped by okhttp with no expiry, so it never ages out and would shadow the
 * logged-in one for the rest of the process. [webViewIsNewer] is the tiebreak:
 * the user has been in the visible WebView on THIS host since this host's
 * cookies were stored, so the WebView's copy is the more recent truth. A
 * response that arrives after that visit stores again and takes precedence
 * straight back.
 *
 * Both halves of that comparison are per host (see WebViewVisits), so a visit
 * to one source can never hand the WebView's copy the win on another.
 */
internal fun mergeCookies(
    own: List<Cookie>,
    fromWebView: List<Cookie>,
    webViewIsNewer: Boolean,
): List<Cookie> {
    if (webViewIsNewer) {
        val shadowed = fromWebView.map { it.name }.toSet()
        return own.filterNot { it.name in shadowed } + fromWebView
    }
    val have = own.map { it.name }.toSet()
    return own + fromWebView.filterNot { it.name in have }
}

/**
 * Dedicated OkHttp fetch used ONLY for the LNReader novel-plugin path.
 * The reason this exists at all: a plain OkHttpClient on Android rides the
 * platform TLS stack (Conscrypt/BoringSSL), which produces a Chrome-like
 * JA3/TLS fingerprint — the same one the real LNReader app (React Native ->
 * OkHttp) presents. dart:io/Dio's fingerprint is what gets 403'd by
 * Cloudflare's bot-fight on sources like webnovel.com, no header block fixes
 * that. So do NOT install a custom SSLSocketFactory/TrustManager here — a
 * bespoke one would throw away the exact stack this file exists to use.
 */
object NovelHttp {
    /**
     * The device's real WebView User-Agent, set once from MainActivity.
     *
     * Dart sends a fixed desktop-Chrome string, and Cloudflare cross-checks the
     * UA against the TLS fingerprint and client hints — a Windows Chrome UA
     * arriving on an Android BoringSSL handshake is an obvious mismatch, and
     * novelupdates.com answers it with `cf-mitigated: challenge`. The real
     * LNReader app sends the device's own UA (its persisted getUserAgent), so
     * its UA and its TLS agree. NetworkHelper already does exactly this for the
     * Mihon lane, for the same reason.
     *
     * Null until set (tests, or before MainActivity runs) — the caller's own
     * header is used then, which is the behaviour that existed before.
     */
    @Volatile
    var deviceUserAgent: String? = null

    /**
     * Application context for reading the WebView UA on first use. Reading it
     * starts the whole Chromium engine (about 1.5 s on an Android TV), so it is
     * no longer done on the main thread at app start; MainActivity only sets
     * this context and [resolvedUserAgent] fills [deviceUserAgent] lazily, on
     * the IO thread of the first novel request.
     */
    @Volatile
    var appContext: android.content.Context? = null

    /** [deviceUserAgent], reading it from WebView the first time it's needed.
     *  Null when it can't be read (WebView updating, tests). */
    private fun resolvedUserAgent(): String? {
        deviceUserAgent?.let { return it }
        val ctx = appContext ?: return null
        return runCatching {
            android.webkit.WebSettings.getDefaultUserAgent(ctx)
                .replace("; wv", "")
                .takeIf { it.isNotBlank() }
        }.getOrNull()?.also { deviceUserAgent = it }
    }
    // Built on first use, not at app boot — stays dormant unless a novel
    // source actually needs it.
    private val client: OkHttpClient by lazy {
        com.spyou.watch_app.cloudstream.SourceHttpProxy.apply(OkHttpClient.Builder())
            .followRedirects(true)
            .followSslRedirects(true)
            .cookieJar(InMemoryCookieJar())
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(30, TimeUnit.SECONDS)
            .callTimeout(30, TimeUnit.SECONDS)
            .build()
    }

    /** What a novel fetch answers with. Response headers are carried because
     *  some plugins read a page count / content-type / token off them and
     *  throw without it. */
    data class Response(
        val status: Int,
        val body: String,
        val url: String,
        val headers: Map<String, String>,
        /** Cloudflare wants a human to pass a challenge. Dart surfaces this as
         *  the "Solve Cloudflare" prompt — without it a fresh install can never
         *  mint the cf_clearance that [InMemoryCookieJar.webViewCookies] then
         *  carries, and the source stays blocked forever. */
        val cloudflare: Boolean,
    )

    /** `cf-mitigated: challenge` is Cloudflare saying so outright; 403/503 from
     *  a cloudflare server is the older signal. The cloudflare server header is
     *  required either way, so a plain 403 from the site is never mistaken. */
    private fun looksLikeChallenge(status: Int, headers: okhttp3.Headers): Boolean {
        val server = headers["server"]?.lowercase().orEmpty()
        if (!server.contains("cloudflare")) return false
        if (headers["cf-mitigated"]?.lowercase() == "challenge") return true
        return status == 403 || status == 503
    }


    /** Runs the call off the calling thread. */
    suspend fun request(
        url: String,
        method: String,
        headers: Map<String, String>,
        body: String?,
    ): Response = withContext(Dispatchers.IO) {
        val verb = method.uppercase()
        val reqBody = when {
            body != null -> body.toRequestBody(null)
            // POST/PUT/PATCH require a body per OkHttp; GET/HEAD/DELETE must not.
            verb == "POST" || verb == "PUT" || verb == "PATCH" -> "".toRequestBody(null)
            else -> null
        }
        val requestBuilder = Request.Builder().url(url).method(verb, reqBody)
        headers.forEach { (k, v) -> requestBuilder.header(k, v) }
        // Override the caller's UA with the device's own, so it matches the TLS
        // stack this client rides. A plugin that deliberately sets its own UA is
        // left alone — only the generic default is replaced.
        resolvedUserAgent()?.let { ua ->
            val sent = headers.entries
                .firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }?.value
            if (sent == null) {
                requestBuilder.header("User-Agent", ua)
            }
        }

        val built = requestBuilder.build()
        val sentUa = built.header("User-Agent").orEmpty()
        val hadClearance = (CookieManager.getInstance().getCookie(url) ?: "").contains("cf_clearance")
        val res = try { client.newCall(built).execute().use { response ->
            val respBody = response.body?.string() ?: ""
            // A header can legitimately repeat (Set-Cookie); join the way HTTP
            // itself does so nothing is silently dropped.
            val respHeaders = response.headers.names().associateWith { name ->
                response.headers.values(name).joinToString(", ")
            }
            Response(
                response.code,
                respBody,
                response.request.url.toString(),
                respHeaders,
                looksLikeChallenge(response.code, response.headers),
            ).also {
                Log.i("NovelHttp", "${built.method} ${built.url.host}${built.url.encodedPath} -> ${response.code} " +
                    "server=${response.headers["server"]} cfMitigated=${response.headers["cf-mitigated"]} " +
                    "cfClearance=$hadClearance bytes=${respBody.length} ua=${sentUa.take(60)} q=${built.url.encodedQuery} " +
                    "title=${Regex("<title>([^<]*)").find(respBody)?.groupValues?.get(1)?.take(80)} " +
                    "list=${respBody.contains("j_category_wrapper")} head=${respBody.take(200).replace(Regex("\\s+"), " ")}")
            }
        } } catch (e: Exception) {
            Log.w("NovelHttp", "${built.method} ${built.url.host}${built.url.encodedPath} FAILED $e")
            throw e
        }
        res
    }
}
