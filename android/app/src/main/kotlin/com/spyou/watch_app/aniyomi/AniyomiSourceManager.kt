/*
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * Adapted from the Aniyomi project (https://github.com/aniyomiorg/aniyomi)
 * for host-side source management in the Zangetsu app.
 */
package com.spyou.watch_app.aniyomi

import eu.kanade.tachiyomi.animesource.AnimeSource

/**
 * Thread-safe registry of all loaded Aniyomi [AnimeSource] instances.
 *
 * Sources are indexed by their [AnimeSource.id] for O(1) lookup. The
 * originating [LoadedExtension] list is kept alongside so callers can
 * enumerate installed extensions (e.g. to display them in the UI or to
 * re-register them after a restart).
 *
 * Re-registering an extension with the same package name replaces the
 * previous entry — sources from the old extension are evicted and the
 * new extension's sources replace them.
 */
object AniyomiSourceManager {

    private val sources = LinkedHashMap<Long, AnimeSource>()
    private val extensions = ArrayList<LoadedExtension>()

    // ── Dormant (not yet loaded) extensions ──────────────────────────────────
    // Loading every installed extension APK at launch opened ~80 dex files each
    // start and, together with CloudStream, got the TV app killed for memory.
    // An extension whose source list is cached is registered here as dormant
    // and only loaded the first time [get] asks for one of its sources.

    /** Source id -> APK of a dormant extension. */
    private val dormant = HashMap<Long, java.io.File>()

    /** APK path -> the cached `listSources` entries of that dormant extension. */
    private val dormantJson = LinkedHashMap<String, org.json.JSONArray>()

    /** Context for on-demand loads (the application context). */
    @Volatile
    private var appContext: android.content.Context? = null

    /** Serializes on-demand loads; held without the registry lock. */
    private val wakeLock = Any()

    /** Registers [apk] as dormant with its cached source [entries]. */
    @Synchronized
    fun addDormant(context: android.content.Context, apk: java.io.File, entries: org.json.JSONArray) {
        appContext = context.applicationContext
        dormantJson[apk.path] = entries
        for (i in 0 until entries.length()) {
            dormant[entries.getJSONObject(i).getLong("id")] = apk
        }
    }

    /** The cached `listSources` entries of every dormant extension. */
    @Synchronized
    fun dormantEntries(): List<org.json.JSONObject> =
        dormantJson.values.flatMap { arr -> (0 until arr.length()).map { arr.getJSONObject(it) } }

    /** Forgets the dormant extension at [apkPath] (it was loaded or replaced). */
    private fun dropDormantLocked(apkPath: String) {
        dormantJson.remove(apkPath)
        dormant.entries.removeAll { it.value.path == apkPath }
    }

    /** Forgets dormant extensions of package [pkg] (an install replaced them). */
    private fun dropDormantPkgLocked(pkg: String) {
        val paths = dormantJson.filter { (_, arr) ->
            (0 until arr.length()).any { arr.getJSONObject(it).optString("pkg") == pkg }
        }.keys.toList()
        paths.forEach(::dropDormantLocked)
    }

    /**
     * Loads the dormant extension that provides source [id], or returns null.
     * Uses the same crash-loop guard as the boot load ("aniyomi_boot" →
     * "loading"): if ART aborts the process inside the load, the next launch
     * sees the flag and drops the compiled dex instead of crash-looping.
     */
    private fun wake(id: Long): AnimeSource? {
        synchronized(wakeLock) {
            val apk = synchronized(this) {
                sources[id]?.let { return it }
                dormant[id]
            } ?: return null
            val ctx = appContext ?: return null
            val prefs = ctx.getSharedPreferences("aniyomi_boot", android.content.Context.MODE_PRIVATE)
            prefs.edit().putBoolean("loading", true).commit()
            val t0 = android.os.SystemClock.elapsedRealtime()
            val ext = try {
                AniyomiExtensionLoader.load(ctx, apk).getOrNull()
            } finally {
                prefs.edit().putBoolean("loading", false).apply()
            }
            android.util.Log.i(
                "AniyomiLoad",
                "lazy-loaded ${apk.name} ok=${ext != null} in ${android.os.SystemClock.elapsedRealtime() - t0} ms",
            )
            return synchronized(this) {
                dropDormantLocked(apk.path)
                ext?.let { registerLocked(it) }
                sources[id]
            }
        }
    }

    /**
     * Registers [ext] and indexes its sources by [AnimeSource.id].
     *
     * If an extension with the same [LoadedExtension.pkg] is already registered,
     * its sources are removed from the index before the new sources are added.
     */
    @Synchronized
    fun register(ext: LoadedExtension) {
        dropDormantPkgLocked(ext.pkg)
        registerLocked(ext)
    }

    /** [register] body; the caller holds the registry lock. */
    private fun registerLocked(ext: LoadedExtension) {
        // Remove any existing sources from this package before re-indexing.
        val previous = extensions.find { it.pkg == ext.pkg }
        if (previous != null) {
            previous.sources.forEach { sources.remove(it.id) }
            extensions.remove(previous)
        }
        extensions.add(ext)
        ext.sources.forEach { sources[it.id] = it }
    }

    /**
     * Returns the [AnimeSource] with the given [id], loading its extension
     * first if it is still dormant. Null if no installed extension provides it.
     */
    fun get(id: Long): AnimeSource? {
        synchronized(this) {
            sources[id]?.let { return it }
            if (!dormant.containsKey(id)) return null
        }
        return wake(id)
    }

    /** Whether source [id] belongs to an extension that is not loaded yet. */
    @Synchronized
    fun isDormant(id: Long): Boolean = !sources.containsKey(id) && dormant.containsKey(id)

    /**
     * Returns a snapshot of all currently installed [LoadedExtension]s.
     */
    @Synchronized
    fun installed(): List<LoadedExtension> = extensions.toList()

    /**
     * Returns a snapshot of all registered [AnimeSource] instances in insertion order.
     */
    @Synchronized
    fun all(): List<AnimeSource> = sources.values.toList()
}
