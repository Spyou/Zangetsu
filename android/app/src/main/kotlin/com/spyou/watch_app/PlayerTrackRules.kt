package com.spyou.watch_app

import androidx.media3.common.MimeTypes
import java.util.Locale

// Rules both native players follow, so the phone and the TV can't drift apart.

/** Whether a track's [language] is the one asked for: "en-US" and "English" both match "en". */
internal fun trackLanguageMatches(language: String?, preference: String): Boolean {
    val candidate = language?.replace('_', '-')?.lowercase() ?: return false
    val wanted = preference.replace('_', '-').lowercase()
    if (candidate == wanted || candidate.startsWith("$wanted-")) return true
    val wantedName = Locale.forLanguageTag(wanted).getDisplayLanguage(Locale.getDefault())
    val candidateName = Locale.forLanguageTag(candidate).getDisplayLanguage(Locale.getDefault())
    return wantedName.isNotEmpty() && candidateName.equals(wantedName, ignoreCase = true)
}

/** The type of a subtitle file: what the source says first, then the link. */
internal fun subtitleMimeType(format: String, url: String): String {
    val f = format.lowercase()
    val u = url.lowercase()
    return when {
        f == "vtt" || f == "webvtt" -> MimeTypes.TEXT_VTT
        f == "ass" || f == "ssa" -> MimeTypes.TEXT_SSA
        f == "ttml" || f == "dfxp" -> "application/ttml+xml"
        f == "srt" || f == "subrip" -> MimeTypes.APPLICATION_SUBRIP
        u.contains(".vtt") -> MimeTypes.TEXT_VTT
        u.contains(".ass") || u.contains(".ssa") -> MimeTypes.TEXT_SSA
        u.contains(".ttml") || u.contains(".dfxp") -> "application/ttml+xml"
        u.contains(".srt") -> MimeTypes.APPLICATION_SUBRIP
        else -> MimeTypes.TEXT_VTT
    }
}
