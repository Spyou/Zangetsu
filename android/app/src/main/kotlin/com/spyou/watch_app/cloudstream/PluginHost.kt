package com.spyou.watch_app.cloudstream

import android.content.Context
import android.util.Log
import com.lagradost.cloudstream3.AnimeLoadResponse
import com.lagradost.cloudstream3.APIHolder
import com.lagradost.cloudstream3.DubStatus
import com.lagradost.cloudstream3.Episode
import com.lagradost.cloudstream3.LiveStreamLoadResponse
import com.lagradost.cloudstream3.LoadResponse
import com.lagradost.cloudstream3.MainAPI
import com.lagradost.cloudstream3.MainPageRequest
import com.lagradost.cloudstream3.MovieLoadResponse
import com.lagradost.cloudstream3.AnimeSearchResponse
import com.lagradost.cloudstream3.SearchResponse
import com.lagradost.cloudstream3.SubtitleFile
import com.lagradost.cloudstream3.TvSeriesLoadResponse
import com.lagradost.cloudstream3.plugins.BasePlugin
import com.lagradost.cloudstream3.plugins.Plugin
import com.lagradost.cloudstream3.utils.ExtractorLink
import dalvik.system.PathClassLoader
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import java.util.Collections
import org.json.JSONObject
import java.io.File
import okhttp3.Interceptor

/**
 * Loads `.cs3` plugins via [PathClassLoader] against the bundled CloudStream
 * library and exposes their `MainAPI`s (search / load / loadLinks) as plain
 * JSON-able maps for the Flutter bridge. Every plugin load and every call is
 * isolated in try/catch — a bad plugin must never crash the host app.
 *
 * Registered APIs land in [APIHolder.allProviders] (CloudStream's global
 * registry, where `BasePlugin.registerMainAPI` adds them); we look them up by
 * `name`.
 */
class PluginHost(private val context: Context) {

    // Background workers build a PluginHost without the app UI; they must still
    // honour the user's source proxy.
    init { SourceHttpProxy.load(context) }

    // Absolute paths already loaded. Thread-safe: installs run on csExecutor
    // while read ops run on csReadPool, so both may touch this concurrently.
    private val loaded = Collections.synchronizedSet(HashSet<String>())

    // file id ("Name@version") -> the Plugin instance that registered it.
    // Kept so we can reach a source's plugin to invoke its openSettings (the
    // plugin's own settings UI). Only Plugin (not bare BasePlugin) instances.
    private val pluginsByFile =
        Collections.synchronizedMap(HashMap<String, Plugin>())

    // File ids whose plugin registered its MainAPI but threw during load() while
    // binding a settings UI against our (Application) context — e.g. plugins that
    // hard-cast the load context to an Activity (MovieBox). Their `openSettings`
    // is null right now, but re-loading against a real activity (freshOpener)
    // yields it, so we still advertise settings for them (show the gear) and bind
    // the sheet on demand when the user taps it.
    private val settingsDeferred =
        Collections.synchronizedSet(HashSet<String>())

    // The pristine NiceHttp client, captured ONCE before we touch it, so every
    // re-apply (cookie jar + CF interceptor + DoH) rebuilds from clean instead
    // of stacking interceptors again when the DNS choice changes.
    //
    // Has to stay ABOVE init. Kotlin runs initialisers in declaration order,
    // and while this sat below, the delegate was still null when init called
    // applyBaseClient(), so it threw an NPE straight into the runCatching
    // below. Every launch came up with no cookie jar, no Cloudflare
    // interceptors and no DNS, and nothing said so. Changing the DNS setting
    // called the same function later, when the field existed, which is why
    // that appeared to fix it until the next start.
    private val pristineClient by lazy { com.lagradost.cloudstream3.app.baseClient }

    // Both of these are read by applyBaseClient() below, which init calls, so
    // they have to be declared before it — see the note on pristineClient.
    // The CS apiName whose call is in flight on the current thread — set by
    // [search] for the duration of its (synchronous, this-thread) network
    // work. Read by [cfChallengeInterceptor] to attribute a challenge to a
    // source id. Best-effort: null on any thread the bracket wasn't set on
    // (e.g. a provider's own background coroutine), same as everywhere else
    // in this file that hands Dart a nullable sourceId.
    private val currentApiName = ThreadLocal<String?>()

    /** Recognises a Cloudflare challenge response on the shared CS client and
     *  reports it to Dart's `CfSolveNeeded` latch via [onCfChallenge] — the
     *  CloudStream counterpart of `_looksLikeCfChallenge` in
     *  provider_manager.dart (JS providers). SAME predicate, so the two can't
     *  drift: 403/503 AND (server: cloudflare, or a challenge marker in the
     *  body). A network interceptor so it sees the real per-hop response.
     *
     *  Only ever PEEKS the body ([okhttp3.Response.peekBody], capped) — this
     *  runs on every CS request (search/load/loadLinks for every installed
     *  source), so consuming the real body here would hand plugins an empty
     *  response and break CloudStream outright. Wrapped in [runCatching]
     *  end-to-end: any failure here (a bad peek, a thrown callback) must
     *  never stop [response] reaching the plugin that asked for it.
     */
    private val cfChallengeInterceptor = Interceptor { chain ->
        val response = chain.proceed(chain.request())
        runCatching {
            val code = response.code
            if (code == 403 || code == 503) {
                val server = response.header("server")?.lowercase(java.util.Locale.ROOT) ?: ""
                val bodyPeek = runCatching {
                    response.peekBody(CF_PEEK_BYTES).string().lowercase(java.util.Locale.ROOT)
                }.getOrDefault("")
                val looksLikeCf = server.contains("cloudflare") ||
                    bodyPeek.contains("just a moment") ||
                    bodyPeek.contains("challenge-platform") ||
                    bodyPeek.contains("cf-chl") ||
                    bodyPeek.contains("enable javascript and cookies")
                if (looksLikeCf) {
                    val reqUrl = chain.request().url
                    onCfChallenge?.invoke(reqUrl.host, reqUrl.toString(), currentApiName.get())
                }
            }
        }
        response
    }

    init {
        INSTANCE = this
        // Plugins reach for the global app context via CloudStreamApp; set it
        // before any plugin loads so requiresResources/settings plugins work.
        com.lagradost.cloudstream3.CloudStreamApp.setContext(context)
        // Also feed the library's ContextHelper (com.lagradost.api.getContext),
        // which WebViewResolver reads. Without it, WebView-based extractors
        // (FaselHD, …) throw "No base context in WebViewResolver" and resolve no
        // links. Additive: it was unset (null) before, so this only enables a
        // path that previously crashed — never changes a working one.
        com.lagradost.api.setContext(java.lang.ref.WeakReference<Any>(context))

        // Tell plugins what kind of device this actually is. They gate real work
        // on it, not just cosmetics: CNC Verse's openInExternalBrowser (the
        // net22.cc/verify2 session step its Netflix/Disney/Hotstar sources need)
        // checks isLayout first, because a TV has nowhere to open a browser.
        // While we claimed to be a TV that verification silently never ran, and
        // the source served a placeholder video instead of the episode.
        com.lagradost.cloudstream3.ui.settings.Globals.resolveFrom(context)

        // NiceHttp's shared client (com.lagradost.cloudstream3.app) ships with NO
        // cookie jar, so cookies never persist between requests. Give it a
        // CookieManager-backed jar: the WebView CF solver writes cf_clearance to
        // CookieManager, and this lets EVERY app.get() (incl. provider requests
        // made without the CloudflareKiller interceptor, e.g. AnimePahe's episode
        // fetch) send it. Additive + best-effort — never throws.
        applyBaseClient()
    }

    private fun csPrefs() =
        context.getSharedPreferences("zangetsu_cs", Context.MODE_PRIVATE)

    /** Current opt-in DNS-over-HTTPS choice (see [Doh]); [Doh.OFF] by default. */
    fun dnsChoice(): Int = csPrefs().getInt("dns_choice", Doh.OFF)

    /** (Re)build the shared CS OkHttp client = cookie jar + CF interceptors +
     *  the selected DoH. Always rebuilds from [pristineClient] so it's
     *  idempotent. Additive + best-effort — never throws (OFF leaves DNS
     *  untouched). */
    private fun applyBaseClient() {
        runCatching {
            val app = com.lagradost.cloudstream3.app
            val b = pristineClient.newBuilder()
                .cookieJar(WebkitCookieJar())
                // cf_clearance is User-Agent-bound; this network interceptor
                // realigns the UA to the WebView solver's on requests that carry
                // the clearance cookie (incl. redirected hops).
                .addNetworkInterceptor(CfClearance.interceptor)
                // Flags a challenge so the UI can offer a solve — see above.
                .addNetworkInterceptor(cfChallengeInterceptor)
                .addInterceptor(CloudStreamHlsFilter.responseCacheInterceptor)
            app.baseClient = SourceHttpProxy.apply(Doh.apply(b, dnsChoice())).build()
            android.util.Log.i("PluginHost", "cs client ready, dns=${dnsChoice()}")
        }.onFailure {
            // Never silently: when this throws, the client keeps NONE of the
            // above, and that is invisible from the outside.
            android.util.Log.w("PluginHost", "applyBaseClient failed", it)
        }
    }

    /** Set the DoH provider (see [Doh]) and re-apply the client immediately. */
    fun setDns(choice: Int) {
        csPrefs().edit().putInt("dns_choice", choice).apply()
        applyBaseClient()
    }

    /** PathClassLoader → manifest.json → instantiate → load(). Returns success. */
    // Files that hard-failed load ONLY because the plugin cast the load context to
    // an AppCompatActivity (our host is a FlutterActivity). They can be retried
    // against a real AppCompatActivity via CsPluginLoaderActivity — see
    // [pendingActivityLoads]. Additive: the normal load path is unchanged.
    private val needsActivityLoad =
        java.util.Collections.synchronizedSet(mutableSetOf<String>())

    /** Paths that failed on the AppCompatActivity cast and can be retried against
     *  a real activity. Returned + cleared (the caller drives the retry). */
    fun pendingActivityLoads(): List<String> = synchronized(needsActivityLoad) {
        needsActivityLoad.toList().also { needsActivityLoad.clear() }
    }

    /** True once [file]'s plugin has loaded (registered its source) — used to
     *  confirm an activity-context retry actually took. */
    fun isLoaded(file: File): Boolean = loaded.contains(file.absolutePath)

    // Some plugins subscribe to MainActivity.afterPluginsLoadedEvent in load() and
    // do their registerMainAPI in the callback (e.g. the Vietnamese repo). Real
    // CloudStream fires these once after loading — so we must too, or those sources
    // never register. Fired once per session (re-firing would re-run callbacks and
    // duplicate sources).
    @Volatile
    private var pluginsLoadedFired = false

    fun firePluginsLoaded() {
        if (pluginsLoadedFired) return
        pluginsLoadedFired = true
        runCatching {
            com.lagradost.cloudstream3.MainActivity.mainPluginsLoadedEvent(true)
            com.lagradost.cloudstream3.MainActivity.afterPluginsLoadedEvent(true)
            com.lagradost.cloudstream3.MainActivity.afterRepositoryLoadedEvent(true)
        }
    }

    /**
     * @param loadCtx the Context handed to the plugin's `load()`. Defaults to the
     *   application context (the long-standing behaviour). CsPluginLoaderActivity
     *   passes itself (an AppCompatActivity) to satisfy plugins that cast the load
     *   context — the classloader parent stays the app either way.
     */
    /** The Context a plugin is loaded with — the live foreground Activity when
     *  there is one, else the application context.
     *
     *  This matters long after loading: a plugin keeps whatever it is handed in
     *  `load()` and shows its own dialogs on it later (CNC Verse's Cloudflare
     *  screen, its subscription and Telegram popups). The application context
     *  cannot host a dialog at all, and the throwaway AppCompatActivity we used
     *  to fall back to had already finished by then — either way the dialog died
     *  on BadTokenException, the plugin swallowed it, and the source quietly
     *  served a placeholder stream instead of the real one.
     *
     *  Background loads (SubscriptionWorker) have no activity and fall back to
     *  the application context, exactly as before — nothing can show UI there. */
    private fun loadContext(): Context =
        com.spyou.watch_app.MainActivity.current?.get() ?: context

    fun loadPlugin(file: File, loadCtx: Context = loadContext()): Boolean {
        if (loaded.contains(file.absolutePath)) return true
        return try {
            // Android 8+ refuses to load a dex/.cs3 the app can WRITE to (W^X
            // security). Mark it read-only first — exactly what CloudStream does.
            if (file.canWrite()) file.setReadOnly()
            val loader = PathClassLoader(file.absolutePath, context.classLoader)
            val manifestText = loader.getResourceAsStream("manifest.json")
                ?.bufferedReader()?.use { it.readText() }
                ?: return false
            val manifest = JSONObject(manifestText)
            val className = manifest.optString("pluginClassName")
            if (className.isEmpty()) return false
            // A CloudStream plugin that WRAPS Aniyomi (e.g. "AniyomiProvider",
            // class recloudstream.AniyomiPlugin) boots Aniyomi's own DI on load,
            // which collides with this app's native Aniyomi bridge and crashes the
            // WHOLE app (NoSuchMethodError NetworkHelper.<init>). We already support
            // Aniyomi natively, so these are redundant AND fatal — refuse them.
            if (className.contains("aniyomi", ignoreCase = true) ||
                manifest.optString("name").contains("aniyomi", ignoreCase = true)
            ) {
                Log.w(TAG, "Refusing Aniyomi-wrapper plugin '$className' — conflicts with the native Aniyomi bridge")
                return false
            }
            val instance = loader.loadClass(className)
                .getDeclaredConstructor().newInstance() as BasePlugin
            // Stamp the plugin file id so every MainAPI it registers carries
            // `sourcePlugin` = this file's name (registerMainAPI copies it).
            // That's how we attribute a source back to its repo + delete it.
            instance.filename = file.nameWithoutExtension
            // Plugins with their own settings UI bundle Android resources and
            // declare requiresResources; build a Resources backed by the .cs3
            // (it's an APK with resources.arsc + res/) and hand it to the plugin
            // BEFORE load(), exactly like CloudStream — otherwise these plugins
            // throw on load and never install (e.g. AnimePahe).
            if (instance is Plugin && manifest.optBoolean("requiresResources")) {
                instance.resources = buildPluginResources(file)
            }
            // Run the plugin's own load(). Some plugins (e.g. MovieBox) hard-cast
            // the load context to an Activity to wire up their settings UI. We load
            // with the Application context (there's no activity at startup), so that
            // cast throws — but only AFTER the plugin has already registered its
            // MainAPI(s). Treat that as a SOFT success: the source itself works, and
            // its settings bind later against a real activity (see [openSettings] /
            // [freshOpener]). A throw BEFORE any API registers is still a hard fail
            // (e.g. TorraStream, which throws on class resolution before load).
            val fileId = file.nameWithoutExtension
            val loadError = runCatching {
                if (instance is Plugin) instance.load(loadCtx) else instance.load()
            }.exceptionOrNull()
            val registeredCount = APIHolder.allProviders.count { it.sourcePlugin == fileId }
            val registered = registeredCount > 0
            if (loadError != null && !registered) throw loadError
            apisAtLoad[fileId] = registeredCount
            loaded.add(file.absolutePath)
            dormant.remove(fileId)
            dormantApis.remove(fileId)
            // Remember Plugin instances so we can surface/invoke their own
            // settings UI (openSettings, set during load()) later.
            if (instance is Plugin) {
                pluginsByFile[fileId] = instance
                // Threw while binding settings against the non-activity context →
                // remember it so the gear still shows; tapping it re-binds against a
                // real activity via freshOpener.
                if (loadError != null &&
                    loadError.message?.contains("Activity") == true
                ) {
                    settingsDeferred.add(fileId)
                }
            }
            if (loadError != null) {
                Log.w(
                    TAG,
                    "loadPlugin: $fileId registered but load() threw " +
                        "(${loadError.message}); settings deferred to activity bind",
                )
            }
            true
        } catch (t: Throwable) {
            // Plugin cast the load context to an AppCompatActivity (we passed the
            // Application). Flag it for a retry against a real activity — but only
            // when THIS was the default app-context load, so the retry itself (which
            // passes an activity) doesn't re-flag on some later failure.
            if (loadCtx === context && t.message?.contains("AppCompatActivity") == true) {
                needsActivityLoad.add(file.absolutePath)
                neededActivity.add(file.nameWithoutExtension)
            }
            Log.w(TAG, "loadPlugin failed for ${file.name}: ${t.message}")
            false
        }
    }

    /** Build a [Resources] backed by the plugin's `.cs3` (an APK carrying
     * resources.arsc + res/). Mirrors CloudStream's PluginManager so plugins
     * that declare `requiresResources` can inflate their own settings UI. */
    private fun buildPluginResources(file: File): android.content.res.Resources {
        val assets = android.content.res.AssetManager::class.java
            .getDeclaredConstructor().newInstance()
        android.content.res.AssetManager::class.java
            .getMethod("addAssetPath", String::class.java)
            .invoke(assets, file.absolutePath)
        return android.content.res.Resources(
            assets,
            context.resources.displayMetrics,
            context.resources.configuration,
        )
    }

    fun loadAll(files: List<File>): Int = files.count { loadPlugin(it) }

    // ── Lazy loading ────────────────────────────────────────────────────────
    // Loading every installed plugin at launch opens and verifies ~100 dex files
    // on every start. On a 1.5 GB Android TV that filled RAM and swap within a
    // minute, froze the UI and got the app killed while on screen. Instead, the
    // sources each plugin registered are remembered in [apiCacheFile]; at launch
    // a plugin with a valid cache entry stays "dormant" (listed from the cache,
    // not loaded) and is loaded the first time one of its sources is used.

    /** Lazy loading is a TV-only memory fix; phones load every plugin eagerly. */
    private val lazyEnabled: Boolean by lazy { com.spyou.watch_app.isTelevision(context) }

    private val apiCacheFile: File by lazy { File(context.filesDir, "cs3_api_cache.json") }

    /** Serializes on-demand loads: reads run on several threads at once. */
    private val lazyLock = Any()

    /** fileId -> plugin file, for plugins listed from the cache but not loaded. */
    private val dormant = java.util.concurrent.ConcurrentHashMap<String, File>()

    /** fileId -> the source maps (same shape as [installedApis]) a dormant plugin registers. */
    private val dormantApis =
        java.util.concurrent.ConcurrentHashMap<String, List<Map<String, Any?>>>()

    /** fileId -> how many sources the plugin registered straight from load().
     *  0 means it registers later from afterPluginsLoadedEvent, which fires once
     *  per session, so such a plugin must always load eagerly. */
    private val apisAtLoad = java.util.concurrent.ConcurrentHashMap<String, Int>()

    /** File ids that ever needed an activity-context retry; kept eager too. */
    private val neededActivity =
        java.util.Collections.synchronizedSet(mutableSetOf<String>())

    /**
     * Startup replacement for [loadAll]: plugins with a valid cache entry stay
     * dormant, the rest (new, updated, or eager-only) load now. The caller then
     * runs the activity retries and [firePluginsLoaded], and finally
     * [saveApiCache] so the next launch can skip what loaded here.
     */
    fun prepareSources(files: List<File>): Int {
        // Phones keep the original behaviour: load everything at launch.
        if (!lazyEnabled) return loadAll(files)
        val cache = readApiCache()
        var loadedNow = 0
        for (file in files) {
            val id = file.nameWithoutExtension
            if (loaded.contains(file.absolutePath)) continue
            val entry = cache.optJSONObject(id)
            val apis = entry?.optJSONArray("apis")
            val valid = entry != null && apis != null && apis.length() > 0 &&
                !entry.optBoolean("eager") &&
                entry.optLong("size") == file.length() &&
                entry.optLong("mtime") == file.lastModified()
            if (valid) {
                dormant[id] = file
                dormantApis[id] = (0 until apis!!.length()).map { i ->
                    val o = apis.getJSONObject(i)
                    val types = o.optJSONArray("types")
                    mapOf(
                        "name" to o.optString("name"),
                        "lang" to o.optString("lang"),
                        "hasMainPage" to o.optBoolean("hasMainPage"),
                        "types" to (0 until (types?.length() ?: 0)).map { types!!.getString(it) },
                        "sourcePlugin" to id,
                        "mainUrl" to o.optString("mainUrl"),
                    )
                }
            } else if (loadPlugin(file)) {
                loadedNow++
                // Save as we go: if the system kills the app part-way through a
                // big first load, the next launch still skips what got cached.
                if (loadedNow % 10 == 0) saveApiCache(files)
            }
        }
        Log.i(TAG, "prepareSources: ${files.size} plugins, $loadedNow loaded now, ${dormant.size} dormant")
        return loadedNow
    }

    /** Writes the source list of every loaded plugin in [files] to the cache,
     *  keeps entries of still-dormant plugins and drops files that are gone. */
    fun saveApiCache(files: List<File>) {
        if (!lazyEnabled) return
        runCatching {
            val old = readApiCache()
            val out = JSONObject()
            val byFile = APIHolder.allProviders.groupBy { it.sourcePlugin }
            for (file in files) {
                val id = file.nameWithoutExtension
                if (dormant.containsKey(id)) {
                    old.optJSONObject(id)?.let { out.put(id, it) }
                    continue
                }
                if (!loaded.contains(file.absolutePath)) continue
                val apis = org.json.JSONArray()
                for (api in byFile[id].orEmpty()) {
                    apis.put(
                        JSONObject()
                            .put("name", api.name)
                            .put("lang", api.lang)
                            .put("hasMainPage", api.hasMainPage)
                            .put("types", org.json.JSONArray(api.supportedTypes.map { it.name }))
                            .put("mainUrl", api.mainUrl),
                    )
                }
                out.put(
                    id,
                    JSONObject()
                        .put("size", file.length())
                        .put("mtime", file.lastModified())
                        .put("eager", (apisAtLoad[id] ?: 0) == 0 || neededActivity.contains(id))
                        .put("apis", apis),
                )
            }
            apiCacheFile.writeText(out.toString())
        }.onFailure { Log.w(TAG, "saveApiCache failed: ${it.message}") }
    }

    /** The cache file as JSON, or an empty object when missing or unreadable. */
    private fun readApiCache(): JSONObject =
        runCatching { JSONObject(apiCacheFile.readText()) }.getOrElse { JSONObject() }

    /** Loads the dormant plugin that owns [key] (any key shape [apiByName]
     *  accepts). True when a plugin was loaded, so the lookup is worth retrying. */
    private fun wakeFor(key: String): Boolean {
        if (dormant.isEmpty()) return false
        val sep = key.indexOf('\u0001')
        val id = if (sep >= 0) {
            key.substring(0, sep).takeIf { dormant.containsKey(it) }
                ?: dormantIdByName(key.substring(sep + 1))
        } else {
            key.takeIf { dormant.containsKey(it) } ?: dormantIdByName(key)
        } ?: return false
        synchronized(lazyLock) {
            val file = dormant[id] ?: return true // another thread just loaded it
            val t0 = android.os.SystemClock.elapsedRealtime()
            val ok = loadPlugin(file)
            if (!ok) {
                // Couldn't load on demand: forget it for this session so every
                // call doesn't retry; the next launch loads it eagerly.
                dormant.remove(id)
                dormantApis.remove(id)
            }
            Log.i(TAG, "lazy-loaded $id ok=$ok in ${android.os.SystemClock.elapsedRealtime() - t0} ms")
            return ok
        }
    }

    /** The dormant plugin id whose cached sources include one named [name]. */
    private fun dormantIdByName(name: String): String? =
        dormantApis.entries.firstOrNull { (_, apis) -> apis.any { it["name"] == name } }?.key

    /** Deletes dormant plugin files whose id matches, and forgets them. */
    private fun dropDormant(matches: (String) -> Boolean) {
        for (id in dormant.keys.filter(matches)) {
            dormant.remove(id)?.let { runCatching { it.delete() } }
            dormantApis.remove(id)
        }
    }

    // Resolve a source from the key Dart sends. Three key shapes are handled:
    //   1. "<fileId>\u0001<name>" — the bundle-safe key. One `.cs3` can register
    //      MANY sources under ONE file id (e.g. CNC Verse → Netflix, Disney, …),
    //      so the file id alone is ambiguous; match BOTH to land on the exact
    //      source. Falls back to name-only, then file-id-only.
    //   2. bare "<fileId>" — a unique file id (disambiguated same-named forks).
    //   3. bare "<name>" — legacy callers; name match.
    private fun apiByName(key: String): MainAPI? {
        // An exact "<fileId>\u0001<name>" key whose plugin is still dormant must
        // wake THAT plugin, not fall through to a same-named loaded source.
        val sep0 = key.indexOf('\u0001')
        if (sep0 >= 0 && dormant.containsKey(key.substring(0, sep0))) wakeFor(key)
        return loadedApiByName(key) ?: if (wakeFor(key)) loadedApiByName(key) else null
    }

    /** [apiByName] over the plugins that are loaded right now. */
    private fun loadedApiByName(key: String): MainAPI? {
        val sep = key.indexOf('\u0001')
        if (sep >= 0) {
            val sp = key.substring(0, sep)
            val nm = key.substring(sep + 1)
            return APIHolder.allProviders.firstOrNull {
                it.sourcePlugin == sp && it.name == nm
            }
                ?: APIHolder.allProviders.firstOrNull { it.name == nm }
                ?: APIHolder.allProviders.firstOrNull { it.sourcePlugin == sp }
        }
        return APIHolder.allProviders.firstOrNull { it.sourcePlugin == key }
            ?: APIHolder.allProviders.firstOrNull { it.name == key }
    }

    /** The plugin that registered the source [apiName], if it's one we track. */
    private fun pluginFor(apiName: String): Plugin? {
        val fileId = apiByName(apiName)?.sourcePlugin ?: return null
        return pluginsByFile[fileId]
    }

    /** True when [apiName]'s plugin exposes its own settings UI — either its
     *  `openSettings` is already bound, or the plugin registered but deferred its
     *  settings binding to an activity (see [loadPlugin] / [settingsDeferred]).
     *  Gated by a live registration, so a deleted source never advertises a gear. */
    fun hasSettings(apiName: String): Boolean {
        val fileId = apiByName(apiName)?.sourcePlugin ?: return false
        if (pluginsByFile[fileId]?.openSettings != null) return true
        return settingsDeferred.contains(fileId)
    }

    /** The plugin's settings opener for [apiName] — call with an AppCompatActivity
     * (plugins cast the Context to one). Null when the source has no settings. */
    fun settingsInvokerFor(apiName: String): ((android.content.Context) -> Unit)? =
        pluginFor(apiName)?.openSettings

    /**
     * Open [apiName]'s own settings UI against [activity].
     *
     * Some plugins (e.g. StremioX) capture `context as? AppCompatActivity` at
     * LOAD time and reuse it in openSettings. Real CloudStream loads plugins
     * from its AppCompatActivity, but we load them with the application context
     * (our host is a FlutterActivity), so that captured activity is null and the
     * sheet never shows. To fix it we re-instantiate the plugin with [activity]
     * as its load context — so its openSettings captures a real activity — then
     * immediately undo the duplicate MainAPI registration that re-loading causes
     * (we only want the freshly-bound openSettings). Falls back to the already
     * loaded plugin's opener for plugins that bind the activity at call time.
     *
     * @return true if an openSettings was invoked.
     */
    fun openSettings(apiName: String, activity: Context): Boolean {
        val fileId = apiByName(apiName)?.sourcePlugin ?: return false
        val path = synchronized(loaded) {
            loaded.firstOrNull { File(it).nameWithoutExtension == fileId }
        }
        if (path != null) {
            val opener = runCatching { freshOpener(File(path), fileId, activity) }
                .getOrNull()
            if (opener != null) {
                return runCatching { opener(activity); true }.getOrDefault(false)
            }
        }
        // Fallback: the already-loaded instance (works when it binds at call time).
        val opener = pluginsByFile[fileId]?.openSettings ?: return false
        return runCatching { opener(activity); true }.getOrDefault(false)
    }

    /**
     * Clears [apiName]'s own stored state — its DataStore-backed settings and
     * any cookies set for its site — WITHOUT touching any other plugin or the
     * shared cookie jar. For a source whose own login/session/preferences
     * have gone stale, this is the narrow alternative to clearing the app's
     * data entirely.
     *
     * Settings: CloudStream plugins persist through [DataStore], keyed
     * `"<folder>/<path>"` — folder is the provider's own name (the same
     * `MainAPI.name` [apiByName] resolves sources by; see DataStore.kt's
     * "StremioX" example). Only keys under that folder are removed.
     * ponytail: an older plugin that inlines CloudStream's original
     * (folder-less) `getKey`/`setKey` stores a bare key we can't attribute to
     * it, so this can't be a guarantee for every plugin ever loaded — just
     * the modern, documented convention. No broader sweep exists without a
     * "clear every plugin's prefs" call, which is exactly what this is meant
     * to avoid.
     *
     * Cookies: expires every cookie WebView's [android.webkit.CookieManager]
     * holds for [MainAPI.mainUrl] — that source's own site only.
     *
     * @return true if something was actually cleared.
     */
    fun resetPluginData(apiName: String): Boolean {
        val api = apiByName(apiName) ?: return false
        var cleared = false

        runCatching {
            val prefix = "${api.name}/"
            val prefs = com.lagradost.cloudstream3.utils.DataStore.getSharedPrefs(context)
            val keys = prefs.all.keys.filter { it.startsWith(prefix) }
            if (keys.isNotEmpty()) {
                val editor = prefs.edit()
                keys.forEach { editor.remove(it) }
                editor.apply()
                cleared = true
            }
        }

        runCatching {
            val url = api.mainUrl
            if (url.isBlank()) return@runCatching
            val cm = android.webkit.CookieManager.getInstance()
            val existing = cm.getCookie(url) ?: return@runCatching
            var any = false
            existing.split(";").forEach { pair ->
                val cookieName = pair.substringBefore('=').trim()
                if (cookieName.isNotEmpty()) {
                    cm.setCookie(url, "$cookieName=; Max-Age=0; Path=/")
                    any = true
                }
            }
            if (any) {
                cm.flush()
                cleared = true
            }
        }

        return cleared
    }

    /**
     * [apiName]'s CURRENT `MainAPI.mainUrl`, read fresh off the loaded native
     * provider — NOT the snapshot [installedApis] captured at list time.
     * `mainUrl` is a `var` a plugin rewrites in place once it resolves its
     * live domain (e.g. a source that fetches a redirect list at runtime, as
     * opposed to the domain compiled into the plugin); reading it here, at
     * solve time, is what lets the Cloudflare-solve action target the domain
     * the source ACTUALLY uses right now instead of a stale listing value.
     *
     * @return the live url, or null when the source isn't loaded or declares
     *   none — the Dart caller falls back to its own cached listing value.
     */
    fun liveMainUrl(apiName: String): String? = apiByName(apiName)?.mainUrl?.ifBlank { null }

    /** Re-instantiate the plugin in [file] with [activity] as its load context and
     *  return its freshly-bound openSettings, undoing the duplicate registration. */
    private fun freshOpener(
        file: File,
        fileId: String,
        activity: Context,
    ): ((Context) -> Unit)? {
        val loader = PathClassLoader(file.absolutePath, context.classLoader)
        val manifest = JSONObject(
            loader.getResourceAsStream("manifest.json")?.bufferedReader()
                ?.use { it.readText() } ?: return null,
        )
        val className = manifest.optString("pluginClassName")
        if (className.isEmpty()) return null
        val instance = loader.loadClass(className)
            .getDeclaredConstructor().newInstance() as? Plugin ?: return null
        instance.filename = fileId
        if (manifest.optBoolean("requiresResources")) {
            instance.resources = buildPluginResources(file)
        }
        val providers = APIHolder.allProviders
        val before = synchronized(providers) { providers.toList() }
        instance.load(activity) // binds openSettings against the real activity
        synchronized(providers) {
            providers.filter { it !in before }.forEach { dup ->
                providers.remove(dup)
                runCatching { APIHolder.removePluginMapping(dup) }
            }
        }
        return instance.openSettings
    }

    /** Every currently-registered source. `sourcePlugin` = the .cs3 file id that
     * registered it, used by Dart to group sources under their repo. `mainUrl` is
     * the plugin's own site (same field [resetPluginData] already trusts for its
     * cookie clear) — lets Dart offer "Solve Cloudflare" / "Open in browser" for
     * CS sources the same way it already does for Mihon/Aniyomi/LNReader. */
    fun installedApis(): List<Map<String, Any?>> =
        APIHolder.allProviders.map { api ->
            mapOf(
                "name" to api.name,
                "lang" to api.lang,
                "hasMainPage" to api.hasMainPage,
                "types" to api.supportedTypes.map { it.name },
                "sourcePlugin" to api.sourcePlugin,
                "mainUrl" to api.mainUrl,
            )
        } + dormantApis.values.flatten()

    /** The file ids ("internalName@version") of every installed plugin, loaded
     *  or still dormant. */
    fun installedFileIds(): Set<String> =
        APIHolder.allProviders.mapNotNull { it.sourcePlugin }.toSet() + dormant.keys

    /** Unregister + delete the cached `.cs3`s for a repo (by their file ids,
     * e.g. "VegaMovies@80"). Returns how many MainAPIs were removed. */
    fun deleteByFiles(fileNames: Set<String>): Int {
        var removed = 0
        val providers = APIHolder.allProviders
        synchronized(providers) {
            val gone = providers.filter { it.sourcePlugin != null && fileNames.contains(it.sourcePlugin) }
            for (api in gone) {
                providers.remove(api)
                try { APIHolder.removePluginMapping(api) } catch (_: Exception) {}
                removed++
            }
        }
        // Delete the cached files + forget them so they don't reload next launch.
        val paths = loaded.filter { p -> fileNames.contains(File(p).nameWithoutExtension) }
        for (p in paths) {
            try { File(p).delete() } catch (_: Exception) {}
            loaded.remove(p)
        }
        fileNames.forEach { pluginsByFile.remove(it) }
        dropDormant { fileNames.contains(it) }
        return removed
    }

    /** Like [deleteByFiles] but matches by the part before '@' (the plugin's
     * internalName), so it clears ALL cached versions of a plugin — used by the
     * update flow to drop the old version before downloading the new one. */
    fun deleteByInternalNames(internalNames: Set<String>): Int {
        fun internalOf(fileId: String) = fileId.substringBefore('@')
        var removed = 0
        val providers = APIHolder.allProviders
        synchronized(providers) {
            val gone = providers.filter {
                it.sourcePlugin != null && internalNames.contains(internalOf(it.sourcePlugin!!))
            }
            for (api in gone) {
                providers.remove(api)
                try { APIHolder.removePluginMapping(api) } catch (_: Exception) {}
                removed++
            }
        }
        val paths = loaded.filter { p ->
            internalNames.contains(internalOf(File(p).nameWithoutExtension))
        }
        for (p in paths) {
            try { File(p).delete() } catch (_: Exception) {}
            loaded.remove(p)
        }
        synchronized(pluginsByFile) {
            pluginsByFile.keys.filter { internalNames.contains(internalOf(it)) }
                .forEach { pluginsByFile.remove(it) }
        }
        dropDormant { internalNames.contains(internalOf(it)) }
        return removed
    }

    private fun isRepoPlugin(fileId: String, tag: String, internalName: String): Boolean {
        if (fileId.substringBefore('@') != internalName) return false
        // 1 '@' = legacy "name@version"; tagged is "name@version@tag".
        return fileId.count { it == '@' } == 1 || fileId.endsWith("@$tag")
    }

    /** Swap a repo's installed plugin for [newFile], which is already downloaded.
     *  If the new one won't [load], the old one goes back, so a bad update never
     *  costs the viewer a source. Returns whether the new one is in place. */
    fun replacePlugin(
        tag: String,
        internalName: String,
        newFile: File,
        load: (File) -> Boolean,
    ): Boolean {
        val newId = newFile.nameWithoutExtension
        if (loaded.contains(newFile.absolutePath) || dormant.containsKey(newId)) return true
        val old = (synchronized(loaded) { loaded.map { File(it) } } + dormant.values)
            .filter { isRepoPlugin(it.nameWithoutExtension, tag, internalName) && it.exists() }
        val copies = mutableMapOf<File, File>()
        try {
            try {
                for (f in old) copies[f] = f.copyTo(File(context.cacheDir, "${f.name}.old"), overwrite = true)
            } catch (e: Exception) {
                newFile.delete() // nothing swapped yet; don't leave both versions
                throw e
            }
            deleteByRepoPlugin(tag, internalName)
            if (load(newFile)) return true
            newFile.delete()
            for ((f, copy) in copies) {
                copy.copyTo(f, overwrite = true)
                load(f)
            }
            return false
        } finally {
            copies.values.forEach { it.delete() }
        }
    }

    /** Unregister + delete ONE plugin's cached `.cs3`(s) for a SPECIFIC repo:
     *  its `<internalName>@<version>@<tag>` files, plus any legacy un-tagged
     *  `<internalName>@<version>` file (so a pre-namespacing shared cache is
     *  cleaned up on uninstall). Repo-scoped — removing one repo's "MovieBox"
     *  leaves a different repo's "MovieBox" (a different tag) untouched. */
    fun deleteByRepoPlugin(tag: String, internalName: String): Int {
        fun matches(fileId: String) = isRepoPlugin(fileId, tag, internalName)
        var removed = 0
        val providers = APIHolder.allProviders
        synchronized(providers) {
            val gone = providers.filter { it.sourcePlugin != null && matches(it.sourcePlugin!!) }
            for (api in gone) {
                providers.remove(api)
                try { APIHolder.removePluginMapping(api) } catch (_: Exception) {}
                removed++
            }
        }
        val paths = loaded.filter { p -> matches(File(p).nameWithoutExtension) }
        for (p in paths) {
            try { File(p).delete() } catch (_: Exception) {}
            loaded.remove(p)
        }
        synchronized(pluginsByFile) {
            pluginsByFile.keys.filter { matches(it) }.toList().forEach { pluginsByFile.remove(it) }
        }
        dropDormant { matches(it) }
        return removed
    }

    /** Every one of the source's home rows (its `mainPage` categories). */
    fun getHome(apiName: String): List<Map<String, Any?>> {
        val api = apiByName(apiName) ?: return emptyList()
        if (!api.hasMainPage) return emptyList()
        val rows = mutableListOf<Map<String, Any?>>()
        runBlocking {
            // Fetch the home rows CONCURRENTLY (each getMainPage is a network
            // call) instead of sequentially, with a per-row deadline so one
            // stuck/dead category can't hold up the whole home — awaitAll waits
            // for the slowest row.
            //
            // ALL of them, not the first six. The old take(6) was there for
            // latency, but the fetch is already concurrent and already deadline
            // bounded, so six rows and twelve cost the same wall clock — the cap
            // only ever hid categories. A source declaring seven showed six and
            // said nothing about the seventh.
            val responses = api.mainPage.map { mp ->
                async(Dispatchers.IO) {
                    withTimeoutOrNull(HOME_ROW_TIMEOUT_MS) {
                        runCatching {
                            api.getMainPage(1, MainPageRequest(mp.name, mp.data, false))
                        }.onFailure {
                            android.util.Log.w(
                                "PluginHost",
                                "getMainPage '${mp.name}' failed for $apiName: $it",
                                it,
                            )
                        }.getOrNull()
                    }
                }
            }.awaitAll()
            // Zip each response back to the mainPage entry it came from so every
            // row can carry the category identifiers (name + data) needed to
            // re-fetch further pages. Same list, so the indices line up.
            val cats = api.mainPage
            for ((idx, resp) in responses.withIndex()) {
                if (resp == null) continue
                val mp = cats.getOrNull(idx)
                for (hpl in resp.items) {
                    val items = hpl.list.map { it.toMap(apiName) }
                    if (items.isNotEmpty()) {
                        // Existing keys ("title","items") are unchanged; the two
                        // "category*" keys are purely additive — an older Dart
                        // build just ignores them.
                        rows.add(
                            mapOf(
                                "title" to hpl.name,
                                "items" to items,
                                "categoryName" to (mp?.name ?: hpl.name),
                                "categoryData" to (mp?.data?.toString() ?: ""),
                            ),
                        )
                    }
                }
            }
        }
        return rows
    }

    /**
     * One further page of a single `mainPage` category, for the "See all"
     * browse grid's infinite scroll. Finds the mainPage entry matching [name]
     * (preferring an exact [data] match), re-runs [MainAPI.getMainPage] for
     * [page], and returns the item rows flattened across the response — mapped
     * with the same [toMap] as [getHome]. Guarded like [getHome]; any failure
     * (missing api/category, timeout, throw) degrades to an empty list.
     */
    fun getMainPagePaged(
        apiName: String,
        name: String,
        data: String,
        page: Int,
    ): List<Map<String, Any?>> {
        val api = apiByName(apiName) ?: return emptyList()
        if (!api.hasMainPage) return emptyList()
        // Prefer a category whose name AND data both match; fall back to a
        // name-only match so a source that reports empty/rewritten data still
        // paginates.
        val mp = api.mainPage.firstOrNull { it.name == name && it.data == data }
            ?: api.mainPage.firstOrNull { it.name == name }
            ?: return emptyList()
        val out = mutableListOf<Map<String, Any?>>()
        runBlocking {
            withTimeoutOrNull(HOME_ROW_TIMEOUT_MS) {
                runCatching {
                    api.getMainPage(page, MainPageRequest(mp.name, mp.data, true))
                }.onFailure {
                    android.util.Log.w(
                        "PluginHost",
                        "getMainPagePaged '$name' p$page failed for $apiName: $it",
                        it,
                    )
                }.getOrNull()
            }?.let { resp ->
                for (hpl in resp.items) {
                    out.addAll(hpl.list.map { it.toMap(apiName) })
                }
            }
        }
        return out
    }

    fun search(apiName: String, query: String): List<Map<String, Any?>> {
        val api = apiByName(apiName) ?: return emptyList()
        // Cap each search: with many installed sources, search fans out across
        // all of them on a shared pool — a dead/slow source must not hold a
        // worker thread (which would starve the others). Returns empty on timeout.
        //
        // Providers target different CloudStream search APIs and only override
        // ONE of them — calling the wrong overload hits MainAPI's default, which
        // throws NotImplementedError (that's why MovieBox/VegaMovies/HDHub4U/…
        // returned nothing). So try each form, newest-tolerant:
        //  1. legacy search(query): List<SearchResponse>        (older providers)
        //  2. paginated search(query, page): SearchResponseList (newer providers)
        //  3. quickSearch(query)                                (search-bar variant)
        // Mark a search in progress so the CF WebView solver stays SILENT for any
        // CF-gated source hit during the fan-out (no "verifying" popup in search).
        CfClearance.searchDepth.incrementAndGet()
        // Tag this thread with the source in flight so [cfChallengeInterceptor]
        // can attribute a challenge hit during this call back to a source id —
        // best-effort: only reaches network calls made synchronously on this
        // same thread, same caveat as searchDepth above.
        currentApiName.set(apiName)
        val res = try {
            runBlocking {
                withTimeoutOrNull(SEARCH_TIMEOUT_MS) {
                    runCatching { api.search(query) }.getOrNull()
                        ?: runCatching { api.search(query, 1)?.items }.getOrNull()
                        ?: runCatching { api.quickSearch(query) }.getOrNull()
                }
            }
        } finally {
            CfClearance.searchDepth.decrementAndGet()
            currentApiName.remove()
        }
        return (res ?: emptyList()).map { it.toMap(apiName) }
    }

    /**
     * Search for the source-health probe / health-aware search. Unlike [search]
     * (which swallows everything to a list), this REPORTS the outcome so callers
     * can tell an honest empty result from a broken source:
     *
     *  - `{ items: [...] }`                  — responded (even with 0 hits)
     *  - `{ items: [], error: "timeout" }`   — exceeded [SEARCH_TIMEOUT_MS]
     *  - `{ items: [], error: "<msg>" }`     — every search overload threw
     *
     * The CF WebView solver is suppressed (via [CfClearance.searchDepth]) exactly
     * like [search], so a probe never pops a "verifying" overlay.
     */
    fun searchWithStatus(apiName: String, query: String): Map<String, Any?> {
        val api = apiByName(apiName)
            ?: return mapOf("items" to emptyList<Any?>(), "error" to "missing")
        CfClearance.searchDepth.incrementAndGet()
        var lastError: Throwable? = null
        val res = try {
            runBlocking {
                withTimeoutOrNull(SEARCH_TIMEOUT_MS) {
                    // Try each overload; remember the last failure so an
                    // all-failed run surfaces the real error, not just empty.
                    runCatching { api.search(query) }
                        .onFailure { lastError = it }.getOrNull()
                        ?: runCatching { api.search(query, 1)?.items }
                            .onFailure { lastError = it }.getOrNull()
                        ?: runCatching { api.quickSearch(query) }
                            .onFailure { lastError = it }.getOrNull()
                }
            }
        } finally {
            CfClearance.searchDepth.decrementAndGet()
        }
        return when {
            res != null -> mapOf("items" to res.map { it.toMap(apiName) })
            // withTimeoutOrNull returned null. If an overload actually threw we
            // surface that; otherwise the cap fired → timeout. (Note: when an
            // overload throws AND a later one returns empty-list, res is the
            // empty list and we report success — an honest empty.)
            lastError != null -> mapOf(
                "items" to emptyList<Any?>(),
                "error" to (lastError?.message ?: "error"),
            )
            else -> mapOf("items" to emptyList<Any?>(), "error" to "timeout")
        }
    }

    fun load(apiName: String, url: String, category: String = "sub"): Map<String, Any?>? {
        val api = apiByName(apiName) ?: return null
        // Capped like search/home: a dead source's load() never answers, and
        // without this the pool thread — and Dart's await — wait forever.
        // Null (timeout or throw) degrades to an empty detail upstream.
        val lr = runBlocking {
            withTimeoutOrNull(LOAD_TIMEOUT_MS) { runCatching { api.load(url) }.getOrNull() }
        } ?: return null
        return lr.toDetailMap(apiName, category)
    }

    /** One episode's link resolution, kept alive after the caller has its answer.
     *
     *  The resolve emits links over a callback and finishes long after the first
     *  usable ones arrive — measured on 4khdhub/HDHub4u, every link lands within
     *  0.3-1.9s while the call itself was still running after 70s. The fast path
     *  therefore has to return early, and it used to CANCEL the rest, which is
     *  why the Sources sheet was missing whole quality tiers. Keeping the work
     *  in a session lets it finish in the background instead of being thrown
     *  away — the same shape CloudStream uses, where links land in a per-episode
     *  cache as they resolve rather than being returned in one batch. */
    private class LinkSession {
        val links: MutableList<ExtractorLink> =
            Collections.synchronizedList(mutableListOf())
        val subs: MutableList<SubtitleFile> =
            Collections.synchronizedList(mutableListOf())

        @Volatile
        var job: kotlinx.coroutines.Job? = null

        val startedAt: Long = android.os.SystemClock.elapsedRealtime()

        /** Proxy URL per link, so every poll hands back the same one. */
        val proxied: MutableMap<ExtractorLink, String> =
            Collections.synchronizedMap(java.util.IdentityHashMap())

        /** The resolve stopped (finished, capped or cancelled) — no more links. */
        @Volatile
        var done = false
    }

    /** Live sessions keyed by `apiName|data`, newest-used last. Bounded: a stale
     *  session's job is cancelled when it's evicted so background work can never
     *  pile up across a browsing session. */
    private val linkSessions = object :
        LinkedHashMap<String, LinkSession>(8, 0.75f, true) {
        override fun removeEldestEntry(
            eldest: MutableMap.MutableEntry<String, LinkSession>,
        ): Boolean {
            val over = size > LINK_SESSIONS_MAX
            if (over) eldest.value.job?.cancel()
            return over
        }
    }

    /** Own scope so a resolve OUTLIVES the call that started it. It can't live
     *  inside the `runBlocking` below: that waits for its children, so returning
     *  early there is only possible by cancelling — which is the very thing that
     *  loses the mirrors. */
    private val linkScope =
        kotlinx.coroutines.CoroutineScope(
            kotlinx.coroutines.SupervisorJob() + Dispatchers.IO,
        )

    /** Links gathered so far for an episode, plus whether more may still arrive.
     *  Read-only: it never starts a resolve, so calling it is always cheap. */
    fun polledLinks(apiName: String, data: String): Map<String, Any?> {
        val session = synchronized(linkSessions) { linkSessions["$apiName|$data"] }
            ?: return mapOf(
                "sources" to emptyList<Any?>(),
                "subtitles" to emptyList<Any?>(),
                "done" to true,
            )
        return sessionResult(session, apiByName(apiName), done = session.done)
    }

    /** Stops a resolve the viewer walked away from (back during "Finding…").
     *  The session is dropped so its pollers read done, and its job is
     *  cancelled so dead servers stop holding a pool thread to their cap.
     *  Idempotent: unknown/already-finished keys are a no-op. */
    fun cancelSession(apiName: String, data: String) {
        val session =
            synchronized(linkSessions) { linkSessions.remove("$apiName|$data") }
        session?.job?.cancel()
        if (session != null) session.done = true
    }

    fun loadLinks(apiName: String, data: String, fast: Boolean = false): Map<String, Any?> {
        val empty = mapOf("sources" to emptyList<Any?>(), "subtitles" to emptyList<Any?>())
        val api = apiByName(apiName) ?: return empty
        val key = "$apiName|$data"
        // A second call for the same episode while the first is still resolving
        // (a prefetch then the real play, or a quick retry) used to REPLACE it and
        // cancel its job. That tore down requests mid-flight and started them all
        // again, doubling the load on the source — which is how a rate-limited
        // site (XD Movies: HTTP 429 on every session) never got to answer. Share
        // the running resolve instead; only a finished, failed or old one is replaced.
        //
        // Check, replace and launch happen under ONE lock so two simultaneous
        // callers can't both start a resolve, and no caller can see a session
        // whose job hasn't been set yet.
        //
        // The job runs on [linkScope], NOT inside the runBlocking below:
        // runBlocking waits for its own children, so the early return the fast
        // path needs would force a cancel — throwing away mirrors that were
        // seconds away. Here the resolve simply carries on filling the session
        // afterwards. Capped so a call that never finishes (the normal case for
        // these plugins) can't run forever.
        val session = synchronized(linkSessions) {
            val existing = linkSessions[key]
            if (existing != null && !existing.done && existing.job?.isActive == true &&
                android.os.SystemClock.elapsedRealtime() - existing.startedAt < LINK_SESSION_REUSE_MS
            ) {
                existing
            } else {
                val fresh = LinkSession()
                linkSessions.put(key, fresh)?.job?.cancel()
                fresh.job = linkScope.launch {
                    withTimeoutOrNull(LINK_SESSION_CAP_MS) {
                        runCatching {
                            api.loadLinks(data, false, { sf -> fresh.subs.add(sf) }, { el -> fresh.links.add(el) })
                        }.onFailure {
                            android.util.Log.w("PluginHost", "loadLinks failed for $apiName: $it", it)
                        }
                    }
                    fresh.done = true
                }
                fresh
            }
        }
        val links = session.links

        runBlocking {
            val job = session.job
            if (fast) {
                // Playback: return as soon as the first link(s) land (+ a short
                // grace to gather a couple of alternatives) instead of waiting for
                // EVERY mirror — that's the bulk of the "tap → playing" delay.
                // Timing here is deliberately UNCHANGED, so "tap → playing" is
                // exactly as quick as before; the difference is only that the
                // remaining mirrors keep resolving instead of being killed.
                withTimeoutOrNull(LOADLINKS_FAST_CAP_MS) {
                    while (links.isEmpty() && job?.isActive == true) delay(50)
                    if (links.isNotEmpty()) delay(LOADLINKS_FAST_GRACE_MS)
                }
            } else {
                job?.join() // wait for ALL servers (now bounded by the cap above)
            }
        }
        return sessionResult(session, api, done = session.done)
    }

    /**
     * A plugin can ship its own request hook (`getVideoInterceptor`) that CloudStream's
     * player runs on every stream request — Re:ANIME uses it to unscramble segments that
     * are disguised as .png/.webp. Our players fetch on their own and never ran it, so
     * such streams had no usable audio/video. For those links only, play through the
     * on-device proxy with the hook attached. Plugins without a hook are untouched.
     */
    private fun playbackUrl(
        session: LinkSession,
        api: MainAPI?,
        el: ExtractorLink,
        headers: Map<String, String>,
    ): Pair<String, Boolean> {
        session.proxied[el]?.let { cached ->
            val cachedIsHls = el.isM3u8 ||
                (!el.isDash && el.audioTracks.isNotEmpty() && cached.endsWith(".m3u8", ignoreCase = true))
            return cached to cachedIsHls
        }
        val hook = api?.let { runCatching { it.getVideoInterceptor(el) }.getOrNull() }
        val videoUrl = if (hook != null) {
            com.spyou.watch_app.ExternalStreamProxy.proxyUrl(el.url, headers, hook, onDevice = true)
        } else {
            el.url
        }
        val finalUrl = if (!el.isDash && el.audioTracks.isNotEmpty()) {
            val audioPairs = el.audioTracks.mapIndexed { i, af ->
                val audioHdrs = af.headers?.takeIf { it.isNotEmpty() }
                    ?.let { enrichLinkHeaders(af.url, el.referer, it) }
                val audioUrl = if (hook != null || audioHdrs != null) {
                    com.spyou.watch_app.ExternalStreamProxy.proxyUrl(
                        af.url,
                        audioHdrs ?: headers,
                        hook,
                        onDevice = true,
                    )
                } else {
                    af.url
                }
                audioUrl to "Audio ${i + 1}"
            }
            com.spyou.watch_app.HlsAudioMaster.build(videoUrl, audioPairs)
                ?.let { com.spyou.watch_app.ExternalStreamProxy.staticPlaylistUrl(it, onDevice = true) }
                ?: videoUrl
        } else {
            videoUrl
        }
        if (finalUrl != el.url) {
            session.proxied[el] = finalUrl
        }
        val isHls = el.isM3u8 || finalUrl != videoUrl
        return finalUrl to isHls
    }

    private fun probeMasterPlaylist(
        url: String,
        headers: Map<String, String>,
    ): CloudStreamHlsFilter.MasterInfo? = runCatching {
        val hb = okhttp3.Headers.Builder()
        headers.forEach { (k, v) -> hb.add(k, v) }
        val req = okhttp3.Request.Builder().url(url).headers(hb.build()).build()
        val client = com.lagradost.cloudstream3.app.baseClient.newBuilder()
            .callTimeout(5, java.util.concurrent.TimeUnit.SECONDS)
            .build()
        client.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) return@runCatching null
            val body = resp.body?.string() ?: return@runCatching null
            CloudStreamHlsFilter.parseMaster(body, resp.request.url.toString())
        }
    }.getOrNull()

    /** Serialises a session's links + subtitles for the Flutter bridge. Shared by
     *  [loadLinks] and [polledLinks] so the two can never drift apart. */
    private fun sessionResult(session: LinkSession, api: MainAPI?, done: Boolean): Map<String, Any?> {
        val collapsed = CloudStreamHlsFilter.collapseLinks(session.links.toList()) { candidate ->
            val hdrs = enrichLinkHeaders(candidate.url, candidate.referer, candidate.headers)
            probeMasterPlaylist(candidate.url, hdrs)
        }
        return mapOf(
            "sources" to collapsed.map { el ->
                // ClearKey-DRM sources (DrmExtractorLink — e.g. CNC/PlayzTV live
                // channels' CENC/DASH streams) carry a key id + key. mpv can't
                // decrypt DRM, so pass them through and let Dart route the source
                // to the native ExoPlayer player (which does clearkey natively).
                val drm = el as? com.lagradost.cloudstream3.utils.DrmExtractorLink
                val hdrs = enrichLinkHeaders(el.url, el.referer, el.headers)
                val (url, isHls) = playbackUrl(session, api, el, hdrs)
                mapOf(
                    "url" to url,
                    "name" to el.name,
                    "referer" to el.referer,
                    "quality" to el.quality,
                    "headers" to hdrs,
                    "isM3u8" to isHls,
                    "drmKid" to drm?.kid,
                    "drmKey" to drm?.key,
                )
            },
            "subtitles" to session.subs.toList()
                .map { sf -> mapOf("lang" to sf.lang, "url" to sf.url) },
            // Whether more links may still arrive. Callers that only want the
            // batch (today's behaviour) simply ignore it.
            "done" to done,
        )
    }

    // A real browser UA for mpv, matching what CloudStream's OkHttp already sends.
    // mpv would otherwise fetch with ffmpeg's default UA, which anti-leech CDNs 403.
    private val DEFAULT_BROWSER_UA =
        "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Chrome/125.0.0.0 Mobile Safari/537.36"

    /**
     * mpv fetches the stream itself (NOT through CloudStream's OkHttp), so it never
     * inherits the Cloudflare clearance + matching User-Agent the OkHttp side solved,
     * and it sends no Origin. Anti-leech / CF-gated CDNs (AnimeSalt-style) reject
     * those raw fetches → intermittent 403s. Fold the missing bits into each link's
     * headers so mpv's manifest + segment requests look like the ones CloudStream
     * already made. Purely ADDITIVE: never overwrites a header the extractor set,
     * and the cf_clearance cookie is only attached for hosts that actually have one
     * — non-Cloudflare streams are untouched.
     */
    private fun enrichLinkHeaders(
        url: String,
        referer: String?,
        headers: Map<String, String>?,
    ): Map<String, String> {
        val h = HashMap(headers ?: emptyMap())
        fun has(k: String) = h.keys.any { it.equals(k, ignoreCase = true) }

        // Origin, synthesized from the Referer (many WAFs check it alongside Referer).
        if (!has("Origin") && !referer.isNullOrBlank()) {
            runCatching {
                val u = java.net.URI(referer)
                if (!u.scheme.isNullOrBlank() && !u.host.isNullOrBlank()) {
                    val port = if (u.port > 0) ":${u.port}" else ""
                    h["Origin"] = "${u.scheme}://${u.host}$port"
                }
            }
        }

        // Cloudflare clearance cookie for THIS host — null/absent for non-CF hosts,
        // so nothing is added there.
        val cf = runCatching {
            android.webkit.CookieManager.getInstance().getCookie(url)
        }.getOrNull()
        val hasCf = cf != null && cf.contains("cf_clearance")
        if (hasCf) {
            val existing = h.entries.firstOrNull { it.key.equals("Cookie", ignoreCase = true) }
            if (existing == null) {
                h["Cookie"] = cf!!
            } else if (!existing.value.contains("cf_clearance")) {
                h[existing.key] = existing.value.trimEnd(';', ' ') + "; " + cf
            }
        }

        // A browser User-Agent for mpv (only if the extractor set none). When we
        // carry cf_clearance it MUST equal the UA that solved the challenge.
        if (!has("User-Agent")) {
            h["User-Agent"] = if (hasCf) (CfClearance.userAgent ?: DEFAULT_BROWSER_UA)
            else DEFAULT_BROWSER_UA
        }
        return h
    }

    // ── mappers ──────────────────────────────────────────────────────────────

    private fun SearchResponse.toMap(apiName: String): Map<String, Any?> = mapOf(
        "name" to name,
        "url" to url,
        "posterUrl" to posterUrl,
        "posterHeaders" to posterHeaders,
        "type" to type?.name,
        "apiName" to apiName,
        // What the provider scraped off the listing — Cam / HD / FourK and so
        // on. Sent as the raw enum name; Dart turns it into a badge label.
        // Null for the many providers that never set it.
        "quality" to quality?.name,
        // Whether a listing is subbed, dubbed or both. Lives on
        // AnimeSearchResponse only — every other type has no such notion, so
        // this is null for movies/TV and for anime sources that don't set it.
        // The one thing on a poster you'd otherwise have to open the title to
        // learn, which is why it earns a badge when year/score didn't.
        "dubStatus" to (this as? AnimeSearchResponse)
            ?.dubStatus?.map { it.name }?.sorted(),
    )

    private fun LoadResponse.toDetailMap(apiName: String, category: String = "sub"): Map<String, Any?> {
        // Anime sources key episodes by DubStatus (Subbed/Dubbed). Report both
        // counts so the app can offer a Sub/Dub toggle, and return the episode
        // list for the REQUESTED category (the toggle re-fetches with the other).
        var subCount = 0
        var dubCount = 0
        val episodes: List<Map<String, Any?>> = when (this) {
            is TvSeriesLoadResponse -> this.episodes.map { it.toMap() }
            is AnimeLoadResponse -> {
                val byStatus = this.episodes
                subCount = byStatus[DubStatus.Subbed]?.size ?: 0
                dubCount = byStatus[DubStatus.Dubbed]?.size ?: 0
                val wantDub = category.equals("dub", ignoreCase = true)
                val chosen = if (wantDub) {
                    byStatus[DubStatus.Dubbed] ?: byStatus[DubStatus.Subbed]
                } else {
                    byStatus[DubStatus.Subbed] ?: byStatus[DubStatus.Dubbed]
                } ?: byStatus.values.flatten() // sources keyed under None, etc.
                chosen.map { it.toMap() }
            }
            is MovieLoadResponse -> listOf(
                mapOf(
                    "data" to this.dataUrl, "name" to name,
                    "season" to 1, "episode" to 1, "posterUrl" to posterUrl,
                ),
            )
            // Live TV (PlayzTV etc.) — a LiveStreamLoadResponse is a single
            // live HLS behind dataUrl, structurally identical to a movie, so
            // surface it as one playable item down the same loadLinks path.
            is LiveStreamLoadResponse -> listOf(
                mapOf(
                    "data" to this.dataUrl, "name" to name,
                    "season" to 1, "episode" to 1, "posterUrl" to posterUrl,
                ),
            )
            else -> emptyList()
        }
        // Ids the provider exposed (mal/anilist/imdb/tmdb/simkl) — used app-side
        // for tracker sync + Cast/Relations enrichment. Plus the provider's own
        // cast (actors) and related titles (recommendations), so those tabs work
        // even when the provider sets no ids. All best-effort.
        val sync = runCatching { this.syncData }.getOrNull() ?: emptyMap<String, String>()
        val actors = runCatching {
            this.actors?.map { ad ->
                mapOf(
                    "name" to ad.actor.name,
                    "image" to ad.actor.image,
                    "role" to (ad.roleString ?: ad.role?.name),
                )
            }
        }.getOrNull() ?: emptyList<Map<String, Any?>>()
        val recommendations = runCatching {
            this.recommendations?.map { it.toMap(apiName) }
        }.getOrNull() ?: emptyList<Map<String, Any?>>()
        return mapOf(
            "name" to name,
            "url" to url,
            "posterUrl" to posterUrl,
            "plot" to plot,
            "year" to year,
            "type" to type?.name,
            // Live channels play in the native player (DRM + live controls).
            "live" to (this is LiveStreamLoadResponse || type == com.lagradost.cloudstream3.TvType.Live),
            "apiName" to apiName,
            "episodes" to episodes,
            "subCount" to subCount,
            "dubCount" to dubCount,
            "syncData" to sync,
            "actors" to actors,
            "recommendations" to recommendations,
        )
    }

    private fun Episode.toMap(): Map<String, Any?> = mapOf(
        "data" to data,
        "name" to name,
        "season" to season,
        "episode" to episode,
        "posterUrl" to posterUrl,
    )

    companion object {
        const val TAG = "CloudStream"

        /** The live host, so the settings Activity (a separate AppCompatActivity)
         * can reach the plugin registry to invoke a source's openSettings. */
        @Volatile
        var INSTANCE: PluginHost? = null
            private set

        /** Fired by [cfChallengeInterceptor] when the shared CS client hits a
         *  Cloudflare challenge. host/url are the challenged request's;
         *  sourceId is the apiName [search] tagged the calling thread with, or
         *  null if unreachable. Wired once by MainActivity to forward all three
         *  to Dart's `CfSolveNeeded` latch — a static (companion) callback, not
         *  an instance one, so wiring it doesn't force the lazy [PluginHost] to
         *  construct before anything actually needs CloudStream. */
        var onCfChallenge: ((host: String, url: String, sourceId: String?) -> Unit)? = null

        /** Bytes peeked from a 403/503 body when checking for a challenge
         *  marker — small on purpose (see [cfChallengeInterceptor]); a
         *  Cloudflare interstitial page carries its tells well within this. */
        private const val CF_PEEK_BYTES = 8192L

        /** Per-row deadline for [getHome] so one slow category can't stall it. */
        private const val HOME_ROW_TIMEOUT_MS = 8000L

        /** Per-source deadline for [search] so a dead source can't hold a worker. */
        private const val SEARCH_TIMEOUT_MS = 10000L

        /** Deadline for [load] so a dead source can't hold a worker (and Dart's
         *  await) forever. Generous on purpose: detail is a one-shot wait, and
         *  a healthy source answers in seconds. */
        private const val LOAD_TIMEOUT_MS = 60_000L

        /** Fast (playback) loadLinks: grace window after the first link to gather a
         * few alternatives before returning, and a hard cap if no link arrives. */
        private const val LOADLINKS_FAST_GRACE_MS = 700L
        private const val LOADLINKS_FAST_CAP_MS = 15000L

        /** How long a resolve may keep running in the background after the caller
         *  has its answer, and how many episodes' sessions are kept. These
         *  plugins routinely never finish on their own (measured: still running
         *  after 70s), so the cap is what stops one browsing session leaving work
         *  running indefinitely. */
        private const val LINK_SESSION_CAP_MS = 60_000L
        /** A resolve younger than this is shared by a repeat call, not restarted. */
        private const val LINK_SESSION_REUSE_MS = 30_000L
        private const val LINK_SESSIONS_MAX = 4
    }
}
