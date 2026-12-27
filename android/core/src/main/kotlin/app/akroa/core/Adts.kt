// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import java.io.BufferedInputStream
import java.io.File
import java.io.RandomAccessFile

/**
 * AAC in ADTS: a flat sequence of self-describing frames, each with a 7-byte
 * header. There is no index and no trailer, so a file that stops mid-write is
 * still valid up to its last whole frame. That property is what makes
 * recordings survive a crash, and what makes "cut the last ten minutes" a
 * plain truncate.
 */
object Adts {
    const val HEADER_SIZE = 7
    const val SAMPLES_PER_FRAME = 1024
    private const val MAX_FRAME = 8191

    private val SAMPLE_RATES = intArrayOf(
        96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350,
    )

    fun sampleRateIndex(sampleRate: Int): Int {
        val i = SAMPLE_RATES.indexOf(sampleRate)
        require(i >= 0) { "Unsupported AAC sample rate $sampleRate" }
        return i
    }

    /** Writes an AAC-LC header for one frame whose payload is [payloadSize] bytes. */
    fun writeHeader(dst: ByteArray, offset: Int, payloadSize: Int, sampleRate: Int, channels: Int) {
        val frameLength = payloadSize + HEADER_SIZE
        require(frameLength <= MAX_FRAME) { "AAC frame too large: $frameLength" }
        val freq = sampleRateIndex(sampleRate)
        val profile = 2 // AAC-LC
        dst[offset] = 0xFF.toByte()
        dst[offset + 1] = 0xF1.toByte() // MPEG-4, layer 0, no CRC
        dst[offset + 2] = (((profile - 1) shl 6) or (freq shl 2) or (channels shr 2)).toByte()
        dst[offset + 3] = (((channels and 3) shl 6) or (frameLength shr 11)).toByte()
        dst[offset + 4] = ((frameLength shr 3) and 0xFF).toByte()
        dst[offset + 5] = (((frameLength and 7) shl 5) or 0x1F).toByte()
        dst[offset + 6] = 0xFC.toByte()
    }

    class Header(val frameLength: Int, val headerLength: Int, val sampleRate: Int, val channels: Int)

    /** Returns null when the bytes at [offset] are not the start of a frame. */
    fun parseHeader(buf: ByteArray, offset: Int = 0): Header? {
        val b0 = buf[offset].toInt() and 0xFF
        val b1 = buf[offset + 1].toInt() and 0xFF
        if (b0 != 0xFF || (b1 and 0xF6) != 0xF0) return null
        val b2 = buf[offset + 2].toInt() and 0xFF
        val b3 = buf[offset + 3].toInt() and 0xFF
        val b4 = buf[offset + 4].toInt() and 0xFF
        val b5 = buf[offset + 5].toInt() and 0xFF
        val headerLength = if ((b1 and 1) == 1) 7 else 9
        val freq = (b2 shr 2) and 0xF
        if (freq >= SAMPLE_RATES.size) return null
        val channels = ((b2 and 1) shl 2) or (b3 shr 6)
        val frameLength = ((b3 and 3) shl 11) or (b4 shl 3) or (b5 shr 5)
        if (frameLength < headerLength) return null
        return Header(frameLength, headerLength, SAMPLE_RATES[freq], channels)
    }

    /** What a file holds, counted in whole frames only. */
    data class Scan(val frames: Int, val validBytes: Long, val sampleRate: Int, val channels: Int) {
        val durationMs: Long
            get() = if (sampleRate == 0) 0 else frames.toLong() * SAMPLES_PER_FRAME * 1000 / sampleRate
    }

    fun framesForMs(ms: Long, sampleRate: Int): Int =
        (ms * sampleRate / (SAMPLES_PER_FRAME * 1000L)).coerceIn(0, Int.MAX_VALUE.toLong()).toInt()

    /**
     * Walks the headers and stops at the first byte that is not a whole frame,
     * or after [maxFrames]. A torn last frame is simply not counted.
     */
    fun scan(file: File, maxFrames: Int = Int.MAX_VALUE): Scan {
        if (!file.exists()) return Scan(0, 0, 0, 0)
        val length = file.length()
        var frames = 0
        var pos = 0L
        var rate = 0
        var channels = 0
        val head = ByteArray(HEADER_SIZE)
        BufferedInputStream(file.inputStream(), 64 * 1024).use { input ->
            while (frames < maxFrames && pos + HEADER_SIZE <= length) {
                if (input.readNBytes(head, 0, HEADER_SIZE) < HEADER_SIZE) break
                val h = parseHeader(head) ?: break
                if (pos + h.frameLength > length) break
                if (rate == 0) {
                    rate = h.sampleRate
                    channels = h.channels
                }
                var toSkip = (h.frameLength - HEADER_SIZE).toLong()
                while (toSkip > 0) {
                    val skipped = input.skip(toSkip)
                    if (skipped <= 0) break
                    toSkip -= skipped
                }
                if (toSkip > 0) break
                pos += h.frameLength
                frames++
            }
        }
        return Scan(frames, pos, rate, channels)
    }

    /** Cuts the file down to its whole frames, optionally to at most [maxFrames]. */
    fun trim(file: File, maxFrames: Int = Int.MAX_VALUE): Scan {
        val s = scan(file, maxFrames)
        if (file.exists() && file.length() != s.validBytes) {
            RandomAccessFile(file, "rw").use {
                it.setLength(s.validBytes)
                it.fd.sync()
            }
        }
        return s
    }
}
