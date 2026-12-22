package com.spyou.watch_app

import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util

/** One audio track as the menu knows it. */
internal data class AudioName(val language: String?, val title: String?) {
    val lang: String get() = language?.trim()?.takeIf { it.isNotEmpty() && it != "und" }?.let(::normalLanguage).orEmpty()
    val name: String get() = title?.trim()?.lowercase().orEmpty()

    /** "language|title", the form the saved choice already has. Empty when it has neither. */
    val key: String get() = if (lang.isEmpty() && name.isEmpty()) "" else "$lang|$name"
}

@androidx.annotation.OptIn(UnstableApi::class)
private fun normalLanguage(code: String): String = Util.normalizeLanguageCode(code)

/**
 * Index of the track that fits the saved choice: same language and title, then the
 * language, then the title when a language is missing. Null when nothing fits, or
 * when [playing] fits just as well.
 */
internal fun pickAudio(tracks: List<AudioName>, playing: Int, saved: String): Int? {
    if (saved.isEmpty()) return null
    val want = AudioName(saved.substringBefore('|'), saved.substringAfter('|', ""))
    fun fit(t: AudioName) = when {
        want.lang.isNotEmpty() && t.lang == want.lang -> if (t.name == want.name) 3 else 2
        want.name.isNotEmpty() && t.name == want.name && (want.lang.isEmpty() || t.lang.isEmpty()) -> 1
        else -> 0
    }
    val best = tracks.indices.maxByOrNull { fit(tracks[it]) } ?: return null
    val score = fit(tracks[best])
    if (score == 0 || tracks.getOrNull(playing)?.let(::fit) == score) return null
    return best
}
