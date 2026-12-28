package com.spyou.watch_app

import androidx.media3.common.MimeTypes
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PlayerTrackRulesTest {
    @Test fun languageMatchesCodeRegionAndName() {
        for (track in listOf("en", "en-US", "en_GB", "eng", "English")) {
            assertTrue(track, trackLanguageMatches(track, "en"))
        }
        assertFalse(trackLanguageMatches("es", "en"))
        assertFalse(trackLanguageMatches(null, "en"))
    }

    @Test fun subtitleTypeTrustsTheSourceThenTheLink() {
        assertEquals(MimeTypes.APPLICATION_SUBRIP, subtitleMimeType("srt", "https://h/file"))
        assertEquals(MimeTypes.TEXT_SSA, subtitleMimeType("", "https://h/a.ass?x=1"))
        assertEquals(MimeTypes.TEXT_VTT, subtitleMimeType("", "https://h/file"))
    }
}
