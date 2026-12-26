package com.spyou.watch_app

import com.spyou.watch_app.download.TsRemuxer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TsRemuxerTest {
    @Test
    fun `languages become the three letters an MP4 stores`() {
        assertEquals("hin", TsRemuxer.iso3("hi"))
        assertEquals("hin", TsRemuxer.iso3("Hindi"))
        assertEquals("jpn", TsRemuxer.iso3("jpn"))
        assertNull(TsRemuxer.iso3("Audio"))
        assertNull(TsRemuxer.iso3(""))
    }
}
