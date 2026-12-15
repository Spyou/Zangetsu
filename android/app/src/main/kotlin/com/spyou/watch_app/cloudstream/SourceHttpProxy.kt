package com.spyou.watch_app.cloudstream

import android.content.Context
import android.webkit.HttpAuthHandler
import androidx.webkit.ProxyConfig
import androidx.webkit.ProxyController
import androidx.webkit.WebViewFeature
import java.io.IOException
import java.net.Authenticator
import java.net.InetSocketAddress
import java.net.PasswordAuthentication
import java.net.Proxy
import java.net.ProxySelector
import java.net.SocketAddress
import java.net.URI
import okhttp3.Credentials
import okhttp3.OkHttpClient

/**
 * The user's "Source proxy" (HTTP or SOCKS5), shared by every native source
 * client (CloudStream, Aniyomi/Mihon, novels). Clients are wired once with
 * [apply]; the selector reads [current] on every connection, so changing the
 * proxy needs no client rebuild.
 */
object SourceHttpProxy {
    class Config(
        val socks: Boolean,
        host: String,
        port: Int,
        val username: String,
        val password: String,
    ) {
        init {
            require(port in 1..65535)
            require(host.isNotBlank() && host.all { it.isLetterOrDigit() || it in ".:-" })
            require(username.isEmpty() == password.isEmpty())
        }

        val proxy = Proxy(
            if (socks) Proxy.Type.SOCKS else Proxy.Type.HTTP,
            InetSocketAddress.createUnresolved(host, port),
        )
    }

    @Volatile
    var current: Config? = null

    /** Set when the user's proxy could not be applied: source traffic must FAIL,
     *  never quietly go out direct and expose the real IP. */
    @Volatile
    private var blocked = false

    private const val PREFS = "zangetsu_source_proxy"
    @Volatile private var loaded = false

    /** Restore the saved proxy. Needed because background work (new-episode
     *  worker) runs without Dart ever starting. Safe to call repeatedly. */
    @Synchronized
    fun load(context: Context) {
        if (loaded) return
        loaded = true
        val p = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val host = p.getString("host", null) ?: return
        set(host, p.getBoolean("socks", false), p.getInt("port", 0),
            p.getString("user", "") ?: "", p.getString("pass", "") ?: "")
        syncWebView()
    }

    /** Apply (and persist) a proxy; a null host clears it. Invalid values block
     *  source traffic instead of falling back to direct. */
    fun save(context: Context, host: String?, socks: Boolean, port: Int, user: String, pass: String) {
        loaded = true
        val e = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        if (host == null) e.clear()
        else e.putString("host", host).putBoolean("socks", socks).putInt("port", port)
            .putString("user", user).putString("pass", pass)
        e.apply()
        set(host, socks, port, user, pass)
        syncWebView()
    }

    /** The Cloudflare solver WebViews live in this process and would otherwise
     *  connect directly. This override is process-wide, so every WebView in the
     *  app follows the proxy too. WebView can't do SOCKS5 login, so a SOCKS5
     *  proxy with credentials makes solves fail (never leak). */
    private fun syncWebView() {
        runCatching {
            if (!WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE)) return
            val c = current
            when {
                blocked -> override("http://proxy.invalid:9")
                c == null -> ProxyController.getInstance().clearProxyOverride({ it.run() }, {})
                else -> {
                    val a = c.proxy.address() as InetSocketAddress
                    val host = if (':' in a.hostString) "[${a.hostString}]" else a.hostString
                    override("${if (c.socks) "socks5" else "http"}://$host:${a.port}")
                }
            }
        }
    }

    private fun override(rule: String) = ProxyController.getInstance().setProxyOverride(
        ProxyConfig.Builder().addProxyRule(rule).build(), { it.run() }, {},
    )

    /** WebView asks for proxy login through the normal HTTP-auth callback.
     *  Answers it when [host] is our HTTP proxy; false = not ours, use default. */
    fun answerProxyAuth(handler: HttpAuthHandler, host: String?): Boolean {
        val c = current ?: return false
        val a = c.proxy.address() as InetSocketAddress
        if (c.socks || c.username.isEmpty() || host == null || !host.startsWith(a.hostString)) return false
        handler.proceed(c.username, c.password)
        return true
    }

    private fun set(host: String?, socks: Boolean, port: Int, user: String, pass: String) {
        blocked = false
        current = null
        if (host == null) return
        try {
            current = Config(socks, host, port, user, pass)
        } catch (_: IllegalArgumentException) {
            blocked = true
        }
    }

    private val selector = object : ProxySelector() {
        // ".invalid" never resolves, so a blocked request fails at the proxy hop.
        private val dead = Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved("proxy.invalid", 9))

        override fun select(uri: URI?): List<Proxy> =
            if (blocked) listOf(dead) else current?.let { listOf(it.proxy) }
                ?: ProxySelector.getDefault()?.select(uri)
                ?: listOf(Proxy.NO_PROXY)

        override fun connectFailed(uri: URI?, sa: SocketAddress?, ioe: IOException?) {}
    }

    init {
        // SOCKS5 credentials are asked for through the JVM-wide authenticator.
        Authenticator.setDefault(object : Authenticator() {
            override fun getPasswordAuthentication(): PasswordAuthentication? {
                val c = current ?: return null
                return if (requestorType == RequestorType.PROXY && c.socks && c.username.isNotEmpty())
                    PasswordAuthentication(c.username, c.password.toCharArray())
                else null
            }
        })
    }

    fun apply(builder: OkHttpClient.Builder): OkHttpClient.Builder = builder
        .proxySelector(selector)
        .proxyAuthenticator { _, response ->
            val c = current
            val request = response.request
            if (c == null || c.socks || c.username.isEmpty() ||
                request.header("Proxy-Authorization") != null ||
                response.challenges().none { it.scheme.equals("Basic", ignoreCase = true) }
            ) null
            else request.newBuilder()
                .header("Proxy-Authorization", Credentials.basic(c.username, c.password, Charsets.UTF_8))
                .build()
        }
}
