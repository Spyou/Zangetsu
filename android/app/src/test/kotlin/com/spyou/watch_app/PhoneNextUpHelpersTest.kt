package com.spyou.watch_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PhoneNextUpHelpersTest {
    private val min = 60_000L

    @Test fun usesTheDetectedEndingWhenItIsValid() {
        assertEquals(21 * min + 30_000L,
            PhoneNextUpHelpers.resolveOutroTriggerMs(listOf(21 * min + 30_000L), 24 * min, 6))
    }

    @Test fun ignoresAnEndingThatStartsTooEarly() {
        // An "ending" 5 seconds in is a wrong match, not a real outro.
        assertEquals(24 * min - 12_000L,
            PhoneNextUpHelpers.resolveOutroTriggerMs(listOf(5_000L), 24 * min, 6))
    }

    @Test fun picksTheEarliestValidEnding() {
        assertEquals(20 * min,
            PhoneNextUpHelpers.resolveOutroTriggerMs(listOf(22 * min, 20 * min), 24 * min, 6))
    }

    @Test fun fallsBackToTheLastSecondsWithNoEnding() {
        assertEquals(24 * min - 12_000L, PhoneNextUpHelpers.resolveOutroTriggerMs(emptyList(), 24 * min, 6))
        // A longer countdown starts the card earlier, up to the 34 second cap.
        assertEquals(24 * min - 34_000L, PhoneNextUpHelpers.resolveOutroTriggerMs(emptyList(), 24 * min, 60))
    }

    @Test fun neverTriggersWithoutADuration() {
        assertNull(PhoneNextUpHelpers.resolveOutroTriggerMs(listOf(1_000L), 0L, 6))
        assertNull(PhoneNextUpHelpers.resolveOutroTriggerMs(emptyList(), 20_000L, 6))
    }

    @Test fun titleDropsTheEpisodeMarkerAndTheShowName() {
        assertEquals("Ep 4 · Liriope",
            PhoneNextUpHelpers.formatTitle(4, "Episode 4: Liriope", null, "Fool Night", "Ep 4"))
        assertEquals("Ep 4",
            PhoneNextUpHelpers.formatTitle(4, "Fool Night", null, "Fool Night", "Ep 4"))
        assertEquals("Ep 4",
            PhoneNextUpHelpers.formatTitle(4, "", "Episode 4", "Fool Night", "Ep 4"))
    }

    @Test fun titleDropsRepeatedParts() {
        assertEquals("Ep 2 · Sapphire Berry",
            PhoneNextUpHelpers.formatTitle(2, "Sapphire Berry · Sapphire Berry", null, "Fool Night", "Ep 2"))
    }
}
