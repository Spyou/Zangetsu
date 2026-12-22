package com.spyou.watch_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = android.app.Application::class)
class PhoneAudioTest {
    private val tracks = listOf(
        AudioName("ja", "Stereo"), AudioName("en", "Stereo"), AudioName("en", "Commentary"), AudioName(null, "Hindi"),
    )

    @Test fun languageAndTitleBeatLanguageAlone() {
        assertEquals(2, pickAudio(tracks, 0, "en|commentary"))
        assertEquals(1, pickAudio(tracks, 0, "en|surround"))
        assertEquals(1, pickAudio(tracks, 0, "en|stereo"))
    }

    @Test fun olderSavedCodesStillMatch() = assertEquals(1, pickAudio(tracks, 0, "eng"))

    @Test fun titleDecidesOnlyWithoutALanguage() {
        assertEquals(3, pickAudio(tracks, 0, "|hindi"))
        assertNull(pickAudio(tracks, 1, "fr|stereo"))
    }

    @Test fun leavesTheSoundAloneWhenItFitsOrNothingDoes() {
        assertNull(pickAudio(tracks, 1, "en|"))
        assertNull(pickAudio(tracks, 0, ""))
        assertNull(pickAudio(emptyList(), -1, "en|"))
        assertEquals(1, pickAudio(tracks, -1, "en|stereo"))
    }

    @Test fun keyIsEmptyOnlyWithNothingToGoBy() {
        assertEquals("en|dub", AudioName("eng", " Dub ").key)
        assertEquals("", AudioName("und", null).key)
    }
}
