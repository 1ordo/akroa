// SPDX-License-Identifier: LicenseRef-Akroa
package app.akroa.rec

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioRecordingConfiguration
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Build
import android.os.Process
import android.util.Log
import app.akroa.core.Adts
import app.akroa.core.EndReason
import app.akroa.core.Forget
import app.akroa.core.KeepRules
import app.akroa.core.Levels
import app.akroa.core.Mode
import app.akroa.core.Modes
import app.akroa.core.RecordingMeta
import app.akroa.core.RecordingStore
import app.akroa.core.ServerOps
import app.akroa.core.SilenceSplitter
import app.akroa.core.ZeroGuard
import java.io.FileOutputStream
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/**
 * Microphone to file.
 *
 * One thread reads the microphone a tenth of a second at a time, encodes it to
 * AAC and appends each frame to the current file in ADTS form. Every frame is
 * on its way to disk within that tenth of a second, and nothing has to be
 * "closed" for the file to be playable, so a kill loses at most a moment.
 *
 * The encoder runs for the whole session. What changes is where its frames go:
 * into the current file, or, while the room is quiet, into a half-second buffer
 * that becomes the opening of the next recording.
 */
class RecorderEngine(
    private val context: Context,
    private val store: RecordingStore,
    private val ops: ServerOps,
    private val audioSource: Int,
    @Volatile private var mode: Mode,
    private val listener: Listener,
    /** What is kept when a recording ends. Read once, so a change applies from the next recording. */
    private val rules: KeepRules = KeepRules(),
    /** Test builds only: keep going when the microphone gives pure zeros. See [TestFlags]. */
    private val keepZeros: Boolean = false,
    silenceMs: Long? = null,
) {
    interface Listener {
        fun onWaitingChanged(waiting: Boolean)
        fun onPartFinished(meta: RecordingMeta?)
        /** A recording was shorter than the shortest length and was removed. */
        fun onDropped(durationMs: Long)
        fun onForgot(result: Forget.Result)
        fun onEnded(reason: EndReason)
    }

    private sealed interface Command {
        data class Stop(val reason: EndReason) : Command
        data object ForgetLastTen : Command
        data class SetMode(val mode: Mode) : Command
    }

    private val commands = ConcurrentLinkedQueue<Command>()
    private val audioManager = context.getSystemService(AudioManager::class.java)
    private val callbackExecutor: Executor = Executors.newSingleThreadExecutor()

    private var record: AudioRecord? = null
    private var codec: MediaCodec? = null
    private var sampleRate = 48_000
    private var thread: Thread? = null

    // Everything below belongs to the recorder thread.
    private val splitter = if (silenceMs != null) SilenceSplitter(silenceMs = silenceMs) else SilenceSplitter()
    private val zeroGuard = ZeroGuard()
    private val preroll = ArrayDeque<ByteArray>()
    private val bufferInfo = MediaCodec.BufferInfo()
    private var out: FileOutputStream? = null
    private var partId: String? = null
    private var lastKeptId: String? = null
    private var partFrames = 0L
    private var trailingZeroMs = 0L
    private var totalSamples = 0L
    private var lastSyncAt = 0L

    private val recordingCallback = object : AudioManager.AudioRecordingCallback() {
        override fun onRecordingConfigChanged(configs: MutableList<AudioRecordingConfiguration>) {
            val session = record?.audioSessionId ?: return
            val mine = configs.firstOrNull { it.clientAudioSessionId == session } ?: return
            // Android is handing this app silence: a call, or another app, has the microphone.
            if (mine.isClientSilenced) stop(if (inCall(audioManager)) EndReason.CALL else EndReason.MIC_TAKEN)
        }
    }

    private val modeListener: Any? = if (Build.VERSION.SDK_INT >= 31) {
        AudioManager.OnModeChangedListener { m -> if (isCallMode(m)) stop(EndReason.CALL) }
    } else {
        null
    }

    /** Opens the microphone and the encoder. False when either refuses. */
    @SuppressLint("MissingPermission") // The service checks RECORD_AUDIO before it gets here.
    fun start(): Boolean {
        val rec = openRecord() ?: return false
        val enc = try {
            MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC).apply {
                val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, sampleRate, 1).apply {
                    setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                    setInteger(MediaFormat.KEY_BIT_RATE, BIT_RATE)
                    setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16 * 1024)
                }
                configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                start()
            }
        } catch (e: Exception) {
            Log.w(TAG, "encoder refused", e)
            rec.release()
            return false
        }
        // Per Android's docs the callback must be registered before capture starts.
        rec.registerAudioRecordingCallback(callbackExecutor, recordingCallback)
        if (Build.VERSION.SDK_INT >= 31) {
            audioManager.addOnModeChangedListener(callbackExecutor, modeListener as AudioManager.OnModeChangedListener)
        }
        try {
            rec.startRecording()
        } catch (e: Exception) {
            Log.w(TAG, "microphone refused to start", e)
        }
        if (rec.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            release(rec, enc)
            return false
        }
        record = rec
        codec = enc
        thread = Thread(::run, "recorder").also { it.start() }
        return true
    }

    fun stop(reason: EndReason) { commands += Command.Stop(reason) }
    fun forgetLastTen() { commands += Command.ForgetLastTen }
    fun setMode(mode: Mode) { commands += Command.SetMode(mode) }

    @SuppressLint("MissingPermission")
    private fun openRecord(): AudioRecord? {
        for (rate in intArrayOf(48_000, 44_100, 16_000)) {
            val min = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            if (min <= 0) continue
            val rec = try {
                AudioRecord.Builder()
                    .setAudioSource(audioSource)
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setSampleRate(rate)
                            .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .build(),
                    )
                    // Two seconds of room, so a slow moment on disk never drops sound.
                    .setBufferSizeInBytes(maxOf(min, rate * 2 * 2))
                    .build()
            } catch (e: Exception) {
                Log.w(TAG, "AudioRecord at $rate Hz refused", e)
                null
            }
            if (rec != null && rec.state == AudioRecord.STATE_INITIALIZED) {
                sampleRate = rate
                return rec
            }
            rec?.release()
        }
        return null
    }

    private fun run() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        val rec = record!!
        val block = ShortArray(sampleRate / 10)
        var end: EndReason? = null
        var blocks = 0
        val startedNs = System.nanoTime()
        var readNs = 0L
        var samplesRead = 0L
        try {
            splitter.startPart()
            openPart(prerollFrames = false)
            while (end == null) {
                while (true) {
                    when (val c = commands.poll() ?: break) {
                        is Command.Stop -> if (end == null) end = c.reason
                        Command.ForgetLastTen -> forget()
                        is Command.SetMode -> {
                            mode = c.mode
                            partId?.let { Modes.change(store, it, c.mode) }
                        }
                    }
                }
                if (end != null) break

                val readFrom = System.nanoTime()
                val n = rec.read(block, 0, block.size)
                readNs += System.nanoTime() - readFrom
                if (n <= 0) {
                    Log.w(TAG, "microphone read returned $n")
                    end = EndReason.ERROR
                    break
                }
                samplesRead += n
                val db = Levels.rmsDb(block, 0, n)
                RecorderBus.level.value = ((db + 60.0) / 55.0).coerceIn(0.0, 1.0).toFloat()
                encode(block, n)

                val blockMs = n * 1000L / sampleRate
                val zero = Levels.allZero(block, 0, n)
                trailingZeroMs = if (zero) trailingZeroMs + blockMs else 0
                if (zeroGuard.onBlock(zero, blockMs) != null && !keepZeros) {
                    end = if (inCall(audioManager)) EndReason.CALL else EndReason.MIC_SILENT
                    break
                }
                // Before Android 12 there is no listener for the audio mode, so look once a second.
                if (Build.VERSION.SDK_INT < 31 && ++blocks % 10 == 0 && inCall(audioManager)) {
                    end = EndReason.CALL
                    break
                }

                when (val e = splitter.onWindow(db)) {
                    is SilenceSplitter.Event.Split -> {
                        closePart(EndReason.SILENCE, keepMs = if (e.hadSound) e.keepMs + prerollMs() else 0)
                        listener.onWaitingChanged(true)
                    }
                    SilenceSplitter.Event.Resume -> {
                        openPart(prerollFrames = true)
                        listener.onWaitingChanged(false)
                    }
                    SilenceSplitter.Event.None -> Unit
                }

                val now = System.nanoTime()
                if (now - lastSyncAt > SYNC_EVERY_NS) {
                    lastSyncAt = now
                    out?.fd?.sync()
                }
            }
        } catch (t: Throwable) {
            Log.e(TAG, "recorder thread failed", t)
            end = EndReason.ERROR
        } finally {
            val reason = end ?: EndReason.ERROR
            // If "sound" falls behind "wall", the microphone gave less than real time. If "busy" is
            // large, this loop was the slow part. Neither number says anything about what was said.
            val wallMs = (System.nanoTime() - startedNs) / 1_000_000
            Log.i(TAG, "ended $reason: sound ${samplesRead * 1000 / sampleRate} ms, wall $wallMs ms, busy ${wallMs - readNs / 1_000_000} ms")
            try {
                finishEncoder()
                // Silence at the very end was never part of the talk.
                val keep = if (trailingZeroMs > 0 && !keepZeros) partMs() - trailingZeroMs else null
                closePart(reason, keep)
            } catch (t: Throwable) {
                Log.e(TAG, "closing the last part failed", t)
            }
            release(rec, codec)
            RecorderBus.level.value = 0f
            listener.onEnded(reason)
        }
    }

    private var encoderDone = false

    private fun partMs(): Long = partFrames * Adts.SAMPLES_PER_FRAME * 1000 / sampleRate
    private fun prerollMs(): Long = PREROLL_FRAMES.toLong() * Adts.SAMPLES_PER_FRAME * 1000 / sampleRate

    private fun openPart(prerollFrames: Boolean) {
        val lead = if (prerollFrames) preroll.toList() else emptyList()
        val leadMs = lead.size.toLong() * Adts.SAMPLES_PER_FRAME * 1000 / sampleRate
        val meta = store.create(mode, lastKeptId, sampleRate, store.now().minusNanos(leadMs * 1_000_000))
        partId = meta.clientId
        partFrames = 0
        out = FileOutputStream(store.audioFile(meta.clientId), true).also { stream ->
            for (frame in lead) {
                stream.write(frame)
                partFrames++
            }
        }
        preroll.clear()
    }

    private fun closePart(reason: EndReason, keepMs: Long?) {
        val id = partId ?: return
        out?.let {
            quietly { it.fd.sync() }
            quietly { it.close() }
        }
        out = null
        partId = null
        when (val closed = store.close(id, reason, rules, keepMs = keepMs)) {
            is RecordingStore.Closed.Kept -> {
                lastKeptId = closed.meta.clientId
                listener.onPartFinished(closed.meta)
            }
            is RecordingStore.Closed.TooShort -> {
                listener.onDropped(closed.durationMs)
                listener.onPartFinished(null)
            }
            RecordingStore.Closed.Empty -> listener.onPartFinished(null)
        }
    }

    private fun forget() {
        val wasWriting = partId != null
        val before = lastKeptId
        closePart(EndReason.FORGET, null)
        val result = Forget.apply(store, ops)
        lastKeptId = result.survivor(lastKeptId) ?: result.survivor(before)
        preroll.clear()
        zeroGuard.reset()
        trailingZeroMs = 0
        if (wasWriting) {
            splitter.startPart()
            openPart(prerollFrames = false)
        }
        listener.onForgot(result)
    }

    private fun encode(pcm: ShortArray, count: Int) {
        val enc = codec ?: return
        var offset = 0
        while (offset < count) {
            val index = enc.dequeueInputBuffer(10_000)
            if (index >= 0) {
                val buf = enc.getInputBuffer(index)!!
                buf.clear()
                val n = minOf(count - offset, buf.remaining() / 2)
                buf.order(ByteOrder.nativeOrder()).asShortBuffer().put(pcm, offset, n)
                enc.queueInputBuffer(index, 0, n * 2, totalSamples * 1_000_000 / sampleRate, 0)
                totalSamples += n
                offset += n
            }
            drain(enc)
        }
        drain(enc)
    }

    /** Hands the encoder an end mark and writes out the frames it was still holding. */
    private fun finishEncoder() {
        val enc = codec ?: return
        val index = enc.dequeueInputBuffer(100_000)
        if (index < 0) return
        enc.queueInputBuffer(index, 0, 0, totalSamples * 1_000_000 / sampleRate, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
        val deadline = System.nanoTime() + 500_000_000
        while (!encoderDone && System.nanoTime() < deadline) {
            drain(enc)
            if (!encoderDone) Thread.sleep(5)
        }
    }

    private fun drain(enc: MediaCodec) {
        while (true) {
            val index = enc.dequeueOutputBuffer(bufferInfo, 0)
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) continue
            if (index < 0) return
            val isConfig = bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
            if (!isConfig && bufferInfo.size > 0) {
                val frame = ByteArray(bufferInfo.size + Adts.HEADER_SIZE)
                Adts.writeHeader(frame, 0, bufferInfo.size, sampleRate, 1)
                val payload = enc.getOutputBuffer(index)!!
                payload.position(bufferInfo.offset)
                payload.get(frame, Adts.HEADER_SIZE, bufferInfo.size)
                sink(frame)
            }
            if (bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) encoderDone = true
            enc.releaseOutputBuffer(index, false)
            if (encoderDone) return
        }
    }

    private fun sink(frame: ByteArray) {
        val stream = out
        if (stream != null) {
            stream.write(frame)
            partFrames++
        } else {
            preroll.addLast(frame)
            if (preroll.size > PREROLL_FRAMES) preroll.removeFirst()
        }
    }

    private fun release(rec: AudioRecord, enc: MediaCodec?) {
        quietly { rec.unregisterAudioRecordingCallback(recordingCallback) }
        if (Build.VERSION.SDK_INT >= 31) {
            quietly { audioManager.removeOnModeChangedListener(modeListener as AudioManager.OnModeChangedListener) }
        }
        quietly { rec.stop() }
        quietly { rec.release() }
        quietly { enc?.stop() }
        quietly { enc?.release() }
        record = null
        codec = null
    }

    /** For clean-up steps where a failure changes nothing about what happens next. */
    private inline fun quietly(block: () -> Unit) {
        try {
            block()
        } catch (_: Throwable) {
        }
    }

    companion object {
        private const val TAG = "Akroa"
        const val BIT_RATE = 64_000
        /** About half a second of sound kept from before a recording resumes. */
        private const val PREROLL_FRAMES = 24
        private const val SYNC_EVERY_NS = 2_000_000_000L

        fun isCallMode(mode: Int): Boolean =
            mode == AudioManager.MODE_IN_CALL || mode == AudioManager.MODE_IN_COMMUNICATION

        /** Android's own definition of "a call is active", phone or WhatsApp, Slack, Zoom alike. */
        fun inCall(am: AudioManager): Boolean = isCallMode(am.mode)
    }
}
