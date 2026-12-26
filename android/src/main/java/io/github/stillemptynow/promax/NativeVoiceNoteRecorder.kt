package io.github.stillemptynow.promax

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaMetadataRetriever
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import java.io.File
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean

/**
 * One-shot, local-only voice recording. Invoke only after a visible user's
 * explicit press and permission. UI must call cancel on pause/lock/switch and
 * close at disposal. No service, upload, auto start or transcript.
 */
internal class NativeVoiceNoteRecorder(private val context: Context) : AutoCloseable {
    enum class Codec { OGG_OPUS, LOCAL_AAC }
    data class Clip(val file: File, val durationMs: Long, val waveform: List<Float>, val codec: Codec)
    private val thread = HandlerThread("ProMax voice recording").apply { start() }
    private val worker = Handler(thread.looper)
    private val main = Handler(Looper.getMainLooper())
    private var recorder: MediaRecorder? = null
    private var file: File? = null
    private var codec = Codec.LOCAL_AAC
    private var peak = RecordingWaveform()
    private var result: ((Result<Clip>) -> Unit)? = null
    private var meter: ((Long, List<Float>) -> Unit)? = null
    private var started = 0L
    private var state = 0 // 0 fresh, 1 active, 2 terminal
    private val cancelled = AtomicBoolean(false)
    private val tick = object : Runnable {
        override fun run() {
            if (state != 1) return
            val elapsed = SystemClock.elapsedRealtime() - started
            try {
                peak.add(recorder?.maxAmplitude ?: 0)
                val cb = meter; val bars = peak.bars()
                main.post { cb?.invoke(elapsed, bars) }
                if (elapsed >= 120_000L) finish() else worker.postDelayed(this, 100)
            } catch (e: Exception) { abort(e) }
        }
    }

    /** Caller owns activity permission request and exclusive microphone/audio focus. */
    fun start(onMeter: (Long, List<Float>) -> Unit, onResult: (Result<Clip>) -> Unit) {
        worker.post {
            if (state != 0) { main.post { onResult(Result.failure(IllegalStateException("Recording already used"))) }; return@post }
            result = onResult; meter = onMeter; state = 1
            try {
                check(!cancelled.get() && context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
                val ogg = Build.VERSION.SDK_INT >= 29
                codec = if (ogg) Codec.OGG_OPUS else Codec.LOCAL_AAC
                val folder = context.cacheDir.resolve("voice-review")
                check(folder.isDirectory || folder.mkdirs())
                val target = File(folder, UUID.randomUUID().toString() + if (ogg) ".ogg" else ".m4a")
                file = target
                @Suppress("DEPRECATION")
                val rec = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(context) else MediaRecorder()
                recorder = rec
                rec.setAudioSource(MediaRecorder.AudioSource.MIC)
                rec.setOutputFormat(if (ogg) MediaRecorder.OutputFormat.OGG else MediaRecorder.OutputFormat.MPEG_4)
                rec.setAudioEncoder(if (ogg) MediaRecorder.AudioEncoder.OPUS else MediaRecorder.AudioEncoder.AAC)
                rec.setAudioChannels(1); rec.setAudioSamplingRate(48_000); rec.setAudioEncodingBitRate(64_000)
                rec.setOutputFile(target.absolutePath)
                rec.setMaxDuration(121_000); rec.setMaxFileSize(2L * 1024 * 1024)
                rec.setOnErrorListener { _, _, _ -> worker.post { abort(IllegalStateException("Recorder failed")) } }
                rec.setOnInfoListener { _, what, _ ->
                    if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED ||
                        what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_FILESIZE_REACHED) worker.post { finish() }
                }
                check(!cancelled.get()); rec.prepare(); check(!cancelled.get()); rec.start(); check(!cancelled.get())
                started = SystemClock.elapsedRealtime()
                worker.post(tick)
            } catch (failure: Exception) { abort(failure) }
        }
    }

    fun stopForReview() { worker.post { finish() } }
    fun cancel() { cancelled.set(true); worker.post {
        if (state == 0) { state = 2; return@post }
        abort(IllegalStateException("Recording interrupted"))
    } }
    private fun finish() {
        if (state != 1) return
        state = 2; worker.removeCallbacks(tick)
        try {
            check(SystemClock.elapsedRealtime() - started >= 350)
            val rec = checkNotNull(recorder); recorder = null
            try { rec.stop() } finally { rec.release() }
            val target = checkNotNull(file)
            val metadata = MediaMetadataRetriever()
            val duration = try {
                metadata.setDataSource(target.absolutePath)
                metadata.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0
            } finally { metadata.release() }
            check(duration in 350L..121_000L && target.length() in 1L..(2L*1024*1024))
            file = null
            complete(Result.success(Clip(target, duration, peak.bars(), codec)))
        } catch (e: Exception) {
            recorder?.release(); recorder = null; file?.delete(); file = null
            complete(Result.failure(e))
        }
    }
    private fun abort(error: Exception) {
        if (state != 1) return
        state = 2; worker.removeCallbacks(tick)
        try { recorder?.release() } catch (_: Exception) { } finally {
            recorder = null; file?.delete(); file = null; complete(Result.failure(error))
        }
    }
    private fun complete(value: Result<Clip>) {
        val cb = result; result = null; meter = null
        main.post { cb?.invoke(value) }
    }
    override fun close() { cancelled.set(true); worker.post { if (state == 1) abort(IllegalStateException("Disposed")); state = 2; thread.quitSafely() } }
}
