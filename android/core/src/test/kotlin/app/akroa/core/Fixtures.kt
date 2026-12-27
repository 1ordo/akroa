// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.core

import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.time.Clock
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import kotlin.random.Random

const val RATE = 48_000

/** A clock the test moves by hand. Cairo's offset, to prove offsets are carried. */
class TestClock(var at: Instant = Instant.parse("2026-12-22T10:00:00Z")) : Clock() {
    private val zone: ZoneId = ZoneOffset.ofHours(2)
    override fun instant(): Instant = at
    override fun getZone(): ZoneId = zone
    override fun withZone(zone: ZoneId): Clock = this
    fun now(): OffsetDateTime = OffsetDateTime.now(this)
    fun advanceMs(ms: Long) { at = at.plusMillis(ms) }
}

private val tempDirs = ArrayList<File>().also { made ->
    // Tests leave nothing behind in the system's temp folder.
    Runtime.getRuntime().addShutdownHook(Thread { synchronized(made) { made.forEach { it.deleteRecursively() } } })
}

fun tempDir(): File = Files.createTempDirectory("akroa-test").toFile().also { synchronized(tempDirs) { tempDirs += it } }

/** Valid ADTS frames with meaningless payload. Only the headers matter to the code under test. */
fun adtsFrames(count: Int, payload: Int = 16, seed: Int = 7): ByteArray {
    val rnd = Random(seed)
    val frame = Adts.HEADER_SIZE + payload
    val out = ByteArray(count * frame)
    for (i in 0 until count) {
        Adts.writeHeader(out, i * frame, payload, RATE, 1)
        rnd.nextBytes(out, i * frame + Adts.HEADER_SIZE, (i + 1) * frame)
    }
    return out
}

fun framesForMs(ms: Long): Int = ((ms * RATE + 1_023_999) / 1_024_000).toInt()

fun File.append(bytes: ByteArray) = FileOutputStream(this, true).use { it.write(bytes) }

/** A finished recording of roughly [durationMs] that began at [startedAt]. */
fun finished(
    store: RecordingStore,
    startedAt: OffsetDateTime,
    durationMs: Long,
    mode: Mode = Mode.PRIVATE,
    previous: String? = null,
    seed: Int = 7,
): RecordingMeta {
    val meta = store.create(mode, previous, RATE, startedAt)
    store.audioFile(meta.clientId).append(adtsFrames(framesForMs(durationMs), seed = seed))
    return store.finalize(meta.clientId, EndReason.USER)!!
}
