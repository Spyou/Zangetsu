package com.spyou.watch_app

/**
 * The Intent contract between Dart and [PhonePlayerActivity].
 *
 * Deliberately its own file with its own keys. The TV player carries an
 * equivalent block inside its own companion object; keeping them separate is
 * what lets either player change its payload without breaking the other.
 *
 * Headers travel as a flat `String[]` of k,v,k,v rather than a Map extra: a
 * Map needs Serializable and is dropped silently by some OEM ROMs.
 */
object PhonePlayerIntent {
    const val EXTRA_CONTROLS = "controlLayout"
    const val EXTRA_URL = "url"
    const val EXTRA_HEADERS = "headers"          // flat String[]: k,v,k,v
    const val EXTRA_MIME = "mimeType"
    const val EXTRA_DRM_KID = "drmKid"           // clearkey id/key (base64url)
    const val EXTRA_DRM_KEY = "drmKey"
    const val EXTRA_POSITION = "positionMs"      // start (resume) position
    const val EXTRA_TITLE = "title"
    const val EXTRA_EP_LABEL = "episodeLabel"
    const val EXTRA_EP_LABELS = "episodeLabels"
    const val EXTRA_SHOW_NEXT_POPUP = "showNextEpisodePopup"
    const val EXTRA_NEXT_COUNTDOWN_SECS = "nextEpisodeCountdownSeconds"
    const val EXTRA_EP_THUMBS = "episodeThumbs"
    const val EXTRA_EP_NUMBERS = "episodeNumbers"
    const val EXTRA_EP_CLEAN_TITLES = "episodeCleanTitles"
    const val EXTRA_NEXT_UP_COLORS = "nextUpColors"
    const val EXTRA_NEXT_UP_STRINGS = "nextUpStrings"
    const val EXTRA_EP_COUNT = "episodeCount"
    const val EXTRA_IS_MOVIE = "isMovie"
    const val EXTRA_START_INDEX = "startIndex"
    const val EXTRA_STREMIO_SUBTITLES = "stremioSubtitles"
    const val EXTRA_SUB_URLS = "subUrls"
    const val EXTRA_SUB_LANGS = "subLangs"
    const val EXTRA_SUB_LABELS = "subLabels"
    const val EXTRA_SUB_FORMATS = "subFormats"
    const val EXTRA_SUB_DEFAULTS = "subDefaults"
    const val EXTRA_ACCENT = "accentColor"
    const val EXTRA_SW_DECODE = "softwareDecoding"
    const val EXTRA_DECODER_MODE = "decoderMode"
    const val EXTRA_NATIVE_CACHE = "nativeCacheEnabled"
    const val EXTRA_NATIVE_CACHE_MB = "nativeCacheMb"
    const val EXTRA_DISK_CACHE = "diskCacheEnabled"
    const val EXTRA_DISK_CACHE_GB = "diskCacheGb"
    const val EXTRA_SPEED = "defaultSpeed"
    const val EXTRA_HOLD_SPEED = "holdSpeed"
    const val EXTRA_GESTURE_CONTROLS = "gestureControls" // brightness / volume swipes
    const val EXTRA_SWIPE_SEEK = "swipeSeek"
    const val EXTRA_NEXT_EPISODES = "nextEpisodes" // per episode: the index Next opens
    const val EXTRA_CLOSE_CONFIRMATION = "closeConfirmation" // direct, double_back, confirm
    const val EXTRA_CLOSE_STRINGS = "closeStrings"
    const val EXTRA_SHOW_QUALITY = "showQuality"
    const val EXTRA_AUTO_TRANSLATE_TO = "autoTranslateTo" // language code, or empty for off
    const val EXTRA_SUB_SCALE = "subtitleScale"
    const val EXTRA_SUB_FG = "subtitleFgColor"
    const val EXTRA_SUB_BG_COLOR = "subtitleBgColor"
    const val EXTRA_SUB_OUTLINE_TYPE = "subtitleOutlineType"
    const val EXTRA_SUB_OUTLINE_WIDTH = "subtitleOutlineWidth"
    const val EXTRA_SUB_EDGE_COLOR = "subtitleEdgeColor"
    const val EXTRA_SUB_PREFERENCE = "subtitlePreference"
    const val EXTRA_AUDIO_PREFERENCE = "audioPreference" // "language|title", or empty
    const val EXTRA_PREFERRED_QUALITY = "preferredQuality" // height, or QUALITY_AUTO / QUALITY_HIGHEST
    const val EXTRA_SUB_POSITION = "subtitlePosition"
    const val EXTRA_SUB_FONT = "subtitleFontPath"
    const val EXTRA_AUTO_RESUME = "autoResume"
    const val EXTRA_AUTO_PIP = "autoPip"
    const val EXTRA_IN_APP_MINI_PLAYER = "inAppMiniPlayer"
    const val EXTRA_KEEP_SCREEN_ON = "keepScreenOn"
    const val EXTRA_AUTOPLAY_NEXT = "autoplayNext"
    const val EXTRA_MEGA_SKIP = "megaSkip"
    const val EXTRA_MEGA_SKIP_SECONDS = "megaSkipSeconds"
    const val EXTRA_SEEK_SECONDS = "seekSeconds"
    const val EXTRA_BUF_MIN_MS = "minBufferMs"
    const val EXTRA_BUF_MAX_MS = "maxBufferMs"
    const val EXTRA_BUF_BYTES = "targetBufferBytes"
    const val EXTRA_BUF_BACK_MS = "backBufferMs"
    const val EXTRA_BUF_START_MS = "startBufferMs"
    const val EXTRA_BUF_REBUFFER_MS = "rebufferMs"
    const val EXTRA_COVER = "cover"
    const val EXTRA_COVER_HEADERS = "coverHeaders" // flat String[]: k,v,k,v

    // Phone orientation preference; TV uses its own Activity and extras.
    const val EXTRA_ORIENTATION = "playerOrientation" // landscape, portrait, system
    const val EXTRA_PORTRAIT_VIDEO_EDGE_TO_EDGE = "portraitVideoEdgeToEdge"
    const val EXTRA_SHOW_DESC = "showDescription"
    const val EXTRA_CATEGORIES = "availableCategories" // e.g. ["sub","dub"]
    const val EXTRA_CATEGORY = "category" // launch version (sub/dub)
    const val EXTRA_SESSION = "sessionId" // Dart session; guards late updates
    const val EXTRA_AUTO_ENGINE_FALLBACK = "autoPlayerFallback"
    const val EXTRA_AMBIENT_ENABLED = "ambientPlayer"
    const val EXTRA_SERVER_FAIL_TOAST = "serverFailToast"
    const val EXTRA_AMBIENT_LANDSCAPE = "ambientLandscape"
    const val EXTRA_DEFAULT_ASPECT = "defaultAspect"
    const val EXTRA_SEEKBAR_STYLE = "seekbarStyle"

    const val EXTRA_PLAYER_UI_STYLE = "playerUiStyle"
    const val EXTRA_PLAYER_RESPECT_NOTCH = "playerRespectNotch"
    const val EXTRA_PLAYER_GLASS_BLUR = "playerGlassBlur"
    const val EXTRA_PLAYER_SHEET_SIDE = "playerSheetSide"   // bottom | left | right (landscape)
    const val EXTRA_GLASS_TITLE_LOGO = "glassTitleLogo"
    const val EXTRA_GLASS_LOGO_HEADERS = "glassLogoHeaders"
    const val EXTRA_GLASS_EPISODE_LABELS = "glassEpisodeLabels"
    const val EXTRA_GLASS_STRINGS = "glassStrings"

    fun normalizePlayerUiStyle(value: Any?): String =
        if (value == "glass_dock") "glass_dock" else "classic"

    fun normalizePlayerGlassBlur(value: Any?): String = when (value) {
        "off" -> "off"
        "live" -> "live"
        else -> "auto"
    }

    // Reported over the channel on close, not via setResult — the phone player
    // is started with startActivity, so there is no onActivityResult to hook.
    const val RESULT_POSITION = "positionMs"
    const val RESULT_DURATION = "durationMs"
    const val RESULT_EP_INDEX = "episodeIndex"
    const val RESULT_PLAYBACK_ERROR = "playbackError"

    fun headersToArray(m: Map<String, String>?): Array<String> {
        if (m.isNullOrEmpty()) return emptyArray()
        val out = ArrayList<String>(m.size * 2)
        for ((k, v) in m) { out.add(k); out.add(v) }
        return out.toTypedArray()
    }

    fun headersFromArray(a: Array<String>?): Map<String, String> {
        if (a == null || a.size < 2) return emptyMap()
        val out = LinkedHashMap<String, String>(a.size / 2)
        var i = 0
        // size - 1 so a truncated tail is dropped rather than thrown on.
        while (i < a.size - 1) { out[a[i]] = a[i + 1]; i += 2 }
        return out
    }
}
