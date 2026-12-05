package com.spyou.watch_app

import android.content.Intent
import android.graphics.Color
import android.os.Bundle

internal data class PhoneNextUpTheme(
    val primary: Int,
    val surfaceContainerHigh: Int,
    val surfaceContainerHighest: Int,
    val outlineVariant: Int,
    val onSurface: Int,
    val onSurfaceVariant: Int,
) {
    companion object {
        fun fromIntent(intent: Intent, fallbackAccent: Int): PhoneNextUpTheme {
            val b: Bundle? = intent.getBundleExtra(PhonePlayerIntent.EXTRA_NEXT_UP_COLORS)
            return PhoneNextUpTheme(
                primary = b?.getInt("nextUpPrimaryColor", fallbackAccent) ?: fallbackAccent,
                surfaceContainerHigh = b?.getInt("nextUpSurfaceColor", 0xFF20212A.toInt()) ?: 0xFF20212A.toInt(),
                surfaceContainerHighest = b?.getInt("nextUpSurfaceHighestColor", 0xFF33343E.toInt()) ?: 0xFF33343E.toInt(),
                outlineVariant = b?.getInt("nextUpOutlineColor", 0xFF2C2C36.toInt()) ?: 0xFF2C2C36.toInt(),
                onSurface = b?.getInt("nextUpOnSurfaceColor", Color.WHITE) ?: Color.WHITE,
                onSurfaceVariant = b?.getInt("nextUpOnSurfaceVariantColor", 0xFFA7A7B2.toInt()) ?: 0xFFA7A7B2.toInt(),
            )
        }
    }
}

internal data class PhoneNextUpStrings(
    val headerTemplate: String = "UP NEXT · {seconds}s",
    val headerWaiting: String = "UP NEXT",
    val finding: String = "Finding link...",
    val bufferingTemplate: String = "Buffering · __SRC__",
    val buffering: String = "Buffering...",
    val stillBufferingTemplate: String = "Still buffering · __SRC__",
    val stillBuffering: String = "Still buffering...",
    val readyTemplate: String = "Ready · __SRC__",
    val ready: String = "Ready",
    val epPrefixTemplate: String = "Ep __NUM__",
) {
    fun header(seconds: Int): String = headerTemplate.replace("{seconds}", seconds.coerceAtLeast(0).toString())

    fun statusFinding(): String = "● $finding"

    fun statusBuffering(source: String?): String {
        val clean = source?.trim().orEmpty()
        val text = if (clean.isEmpty()) buffering else bufferingTemplate.replace("__SRC__", clean)
        return "● $text"
    }

    fun statusStillBuffering(source: String?): String {
        val clean = source?.trim().orEmpty()
        val text = if (clean.isEmpty()) stillBuffering else stillBufferingTemplate.replace("__SRC__", clean)
        return "● $text"
    }

    fun statusReady(source: String?): String {
        val clean = source?.trim().orEmpty()
        val text = if (clean.isEmpty()) ready else readyTemplate.replace("__SRC__", clean)
        return "● $text"
    }

    fun epPrefix(number: Int): String = epPrefixTemplate.replace("__NUM__", number.toString())

    companion object {
        fun fromIntent(intent: Intent): PhoneNextUpStrings {
            val b: Bundle? = intent.getBundleExtra(PhonePlayerIntent.EXTRA_NEXT_UP_STRINGS)
            if (b == null) return PhoneNextUpStrings()
            return PhoneNextUpStrings(
                headerTemplate = b.getString("headerTemplate") ?: "UP NEXT · {seconds}s",
                headerWaiting = b.getString("headerWaiting") ?: "UP NEXT",
                finding = b.getString("finding") ?: "Finding link...",
                bufferingTemplate = b.getString("bufferingTemplate") ?: "Buffering · __SRC__",
                buffering = b.getString("buffering") ?: "Buffering...",
                stillBufferingTemplate = b.getString("stillBufferingTemplate") ?: "Still buffering · __SRC__",
                stillBuffering = b.getString("stillBuffering") ?: "Still buffering...",
                readyTemplate = b.getString("readyTemplate") ?: "Ready · __SRC__",
                ready = b.getString("ready") ?: "Ready",
                epPrefixTemplate = b.getString("epPrefixTemplate") ?: "Ep __NUM__",
            )
        }
    }
}

internal object PhoneNextUpHelpers {
    private val seasonPrefixRegex = Regex("""^S\d+\s+E\d+\s*[-–—]?\s*""", RegexOption.IGNORE_CASE)

    fun formatTitle(
        epNumber: Int,
        cleanTitle: String?,
        fallbackLabel: String?,
        showTitle: String?,
        epPrefix: String,
    ): String {
        var title = cleanTitle?.trim().orEmpty()
        if (title.isEmpty() && !fallbackLabel.isNullOrBlank()) {
            title = fallbackLabel.trim()
        }
        title = title.replace(seasonPrefixRegex, "").trim()
        val epRegex = Regex("""^(?:episode|ep\.?|e)\s*0*$epNumber(?![0-9])\s*[:\-–—.)\]]*\s*""", RegexOption.IGNORE_CASE)
        title = title.replace(epRegex, "").trim()

        val parts = title.split(Regex("""\s*[·|]\s*"""))
            .map { it.trim() }
            .filter { it.isNotEmpty() }
        if (parts.size > 1) {
            val seen = HashSet<String>()
            val out = ArrayList<String>(parts.size)
            for (p in parts) {
                val low = p.lowercase()
                if (low == epPrefix.lowercase() || low == "episode $epNumber" || low == "ep $epNumber") continue
                if (seen.add(low)) out.add(p)
            }
            title = out.joinToString(" · ")
        }
        val low = title.lowercase()
        val showLow = showTitle?.trim()?.lowercase().orEmpty()
        if (title.isEmpty() ||
            low == epPrefix.lowercase() ||
            low == "episode $epNumber" ||
            low == "ep $epNumber" ||
            (showLow.isNotEmpty() && low == showLow)
        ) {
            return epPrefix
        }
        return "$epPrefix · $title"
    }

    fun resolveOutroTriggerMs(
        endingStartsMs: List<Long>,
        durationMs: Long,
        countdownSeconds: Int,
    ): Long? {
        if (durationMs <= 0L) return null
        val minValid = if (durationMs >= 120_000L) (durationMs * 0.45).toLong()
        else if (durationMs > 30_000L) 30_000L else 1L
        val validOutro = endingStartsMs
            .filter { it in minValid until durationMs }
            .minOrNull()
        if (validOutro != null) return validOutro
        if (durationMs <= 30_000L) return null
        val leadSeconds = (countdownSeconds + 4).coerceIn(12, 34)
        return (durationMs - leadSeconds * 1000L).coerceIn(1L, durationMs - 1000L)
    }
}
