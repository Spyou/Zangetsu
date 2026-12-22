package com.spyou.watch_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = android.app.Application::class)
class PhoneQualityTest {
    private val ladder = listOf(
        VideoRung(640, 360, 800_000), VideoRung(1280, 720, 2_500_000), VideoRung(1920, 1080, 5_000_000),
    )

    @Test fun picksTheWantedQuality() = assertEquals(1, pickVideoRung(ladder, 720))

    @Test fun missingQualityFallsBackToTheClosest() {
        assertEquals(1, pickVideoRung(ladder.take(2), 1080))
        assertEquals(0, pickVideoRung(ladder, 480))
    }

    @Test fun aTieGoesToTheHigherOne() =
        assertEquals(1, pickVideoRung(listOf(VideoRung(0, 360, 0), VideoRung(0, 600, 0)), 480))

    @Test fun highestPicksTheTop() = assertEquals(2, pickVideoRung(ladder, QUALITY_HIGHEST))

    @Test fun autoAndSingleQualityLeaveThePlayerAlone() {
        assertNull(pickVideoRung(ladder, QUALITY_AUTO))
        assertNull(pickVideoRung(ladder.take(1), 1080))
        assertNull(pickVideoRung(emptyList(), 1080))
        assertNull(pickVideoRung(listOf(VideoRung(0, 0, 1), VideoRung(-1, -1, 2)), 1080))
    }

    // A 2.40:1 film is 1920x800 at "1080p": height alone would call it 800p.
    @Test fun wideFilmsAreMatchedByTheirRealQuality() =
        assertEquals(0, pickVideoRung(listOf(VideoRung(1280, 534, 0), VideoRung(1920, 800, 0)), 720))

    @Test fun sameQualityTakesTheBetterBitrate() =
        assertEquals(1, pickVideoRung(listOf(VideoRung(1920, 1080, 3), VideoRung(1920, 1080, 6), VideoRung(1280, 720, 9)), 1080))

    @Test fun readsTheQualitiesMpvReports() {
        fun edition(id: Int, meta: String, title: String) = """{"id":$id,"title":"$title","metadata":{$meta}}"""
        val hls = listOf(
            edition(0, "\"variant_bitrate\":\"664016\"", "Bitrate: 664 kbps (h264 [Constrained Baseline] 640x360 24 fps) (aac 44100 Hz)"),
            edition(1, "\"variant_bitrate\":\"4402960\"", "Bitrate: 4.403 Mbps (h264 1920x1080 24 fps)"),
        )
        assertEquals(
            listOf("e0" to VideoRung(640, 360, 664016), "e1" to VideoRung(1920, 1080, 4402960)),
            hlsLadder(hls.toString()),
        )
        assertEquals(emptyList<Any>(), hlsLadder(hls.take(1).toString()))
        assertEquals(emptyList<Any>(), hlsLadder(listOf(edition(0, "", "Director's cut"), edition(1, "", "Theatrical")).toString()))
        assertEquals(emptyList<Any>(), hlsLadder("[]"))
    }
}
