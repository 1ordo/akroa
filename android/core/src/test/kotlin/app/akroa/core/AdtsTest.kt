// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

class AdtsTest {
    @Test fun headerRoundTrip() {
        val buf = ByteArray(Adts.HEADER_SIZE)
        Adts.writeHeader(buf, 0, payloadSize = 200, sampleRate = RATE, channels = 1)
        val h = assertNotNull(Adts.parseHeader(buf))
        assertEquals(207, h.frameLength)
        assertEquals(RATE, h.sampleRate)
        assertEquals(1, h.channels)
        assertEquals(7, h.headerLength)
    }

    @Test fun garbageIsNotAHeader() {
        assertNull(Adts.parseHeader(ByteArray(7)))
        assertNull(Adts.parseHeader(byteArrayOf(0xFF.toByte(), 0x00, 0, 0, 0, 0, 0)))
    }

    @Test fun scanCountsWholeFramesOnly() {
        val f = tempDir().resolve("a.aac")
        val whole = adtsFrames(100)
        f.append(whole)
        f.append(adtsFrames(1).copyOf(10)) // a frame cut off mid-write
        val s = Adts.scan(f)
        assertEquals(100, s.frames)
        assertEquals(whole.size.toLong(), s.validBytes)
        assertEquals(100L * 1024 * 1000 / RATE, s.durationMs)
    }

    @Test fun trimDropsTheTornTail() {
        val f = tempDir().resolve("a.aac")
        f.append(adtsFrames(50))
        f.append(byteArrayOf(0xFF.toByte(), 0xF1.toByte(), 0x4C))
        Adts.trim(f)
        assertEquals(50L * 23, f.length())
    }

    @Test fun trimCutsToAFrameCount() {
        val f = tempDir().resolve("a.aac")
        f.append(adtsFrames(500))
        val s = Adts.trim(f, maxFrames = Adts.framesForMs(2000, RATE))
        assertEquals(93, s.frames) // 2000 ms at 48 kHz is 93.75 frames, rounded down
        assertEquals(93L * 23, f.length())
    }

    @Test fun scanStopsAtCorruption() {
        val f = tempDir().resolve("a.aac")
        f.append(adtsFrames(10))
        f.append(ByteArray(40))
        f.append(adtsFrames(10))
        assertEquals(10, Adts.scan(f).frames)
    }
}
