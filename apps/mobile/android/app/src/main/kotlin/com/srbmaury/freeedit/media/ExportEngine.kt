package com.srbmaury.freeedit.media

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.util.Log
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.annotation.OptIn
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.InAppMp4Muxer
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import java.io.File
import java.io.IOException
import java.util.concurrent.ExecutorService
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.abs
import kotlin.math.max

/** Runs one export at a time. State changes happen on the main thread. */
@OptIn(UnstableApi::class)
class ExportEngine(
    private val context: Context,
    private val io: ExecutorService,
    private val emit: (ExportEvent) -> Unit,
) {
    private class Job(val request: ExportRequest, dir: File) {
        /** What Media3 makes. For a WAV file, only [recorder] is kept. */
        val made = File(dir, "${request.jobId}.mp4")
        val recorder = if (request.wav) WavRecorder(File(dir, "${request.jobId}.wav")) else null
        val file = if (request.wav) File(dir, "${request.jobId}.wav") else made
        var transformer: Transformer? = null
        // 0 = cancellable, 1 = cancelled, 2 = publication committed.
        private val publication = AtomicInteger(0)
        val cancelled get() = publication.get() == 1
        fun cancel() = publication.compareAndSet(0, 1)
        fun commitPublication() = publication.compareAndSet(0, 2)

        /** Reported instead of a cancellation when the app stopped the export itself. */
        var abortEvent: ExportEvent? = null
    }

    private val main = Handler(Looper.getMainLooper())
    private var job: Job? = null
    val busy get() = job != null

    fun start(request: ExportRequest) {
        if (job != null) {
            fail(request.jobId, "busy", "Another export is still running.")
            return
        }
        val dir = File(context.cacheDir, "exports")
        val current = Job(request, dir)
        job = current
        io.execute {
            val error = try {
                dir.deleteRecursively() // Leftovers of an export that was killed.
                if (!dir.mkdirs() && !dir.isDirectory) throw IOException("mkdir")
                // The file briefly exists twice while it is copied to the gallery.
                val sound = if (request.wav) 1_728_000 else 192_000
                val bytes = (request.videoBitrate + sound) / 8 * request.expectedDurationUs / 1_000_000
                if (dir.usableSpace < bytes * 2 + 50_000_000) {
                    failure(request.jobId, "storage", "There isn’t enough free storage for this export.")
                } else null
            } catch (e: Exception) {
                failure(request.jobId, "storage", "Export storage could not be prepared.")
            }
            main.post {
                if (job === current) {
                    if (current.cancelled || error != null) {
                        finish(current)
                        emit(current.abortEvent ?: if (current.cancelled)
                            ExportEvent(jobId = request.jobId, phase = ExportPhase.CANCELLED)
                        else error!!)
                    } else startTransformer(current)
                }
            }
        }
    }

    private fun startTransformer(current: Job) {
        val request = current.request
        try {
            val transformer = Transformer.Builder(context)
                .setAudioMimeType(MimeTypes.AUDIO_AAC)
                .apply {
                    if (request.audioOnly) {
                        // Otherwise 400 KB is kept free at the start, often more than the sound itself.
                        setMuxerFactory(InAppMp4Muxer.Factory().setAttemptStreamableOutputEnabled(false))
                    } else {
                        setVideoMimeType(MimeTypes.VIDEO_H264)
                    }
                }
                .setEncoderFactory(
                    DefaultEncoderFactory.Builder(context)
                        .setRequestedVideoEncoderSettings(
                            VideoEncoderSettings.Builder().setBitrate(request.videoBitrate.toInt()).build()
                        )
                        .build()
                )
                .addListener(object : Transformer.Listener {
                    override fun onCompleted(composition: Composition, result: ExportResult) = save(current)

                    override fun onError(composition: Composition, result: ExportResult, e: ExportException) {
                        Log.w("FreeEdit", "Export failed", e)
                        if (job !== current || current.cancelled) return
                        finish(current)
                        val (code, message) = describe(e)
                        fail(request.jobId, code, message)
                    }
                })
                .build()
            current.transformer = transformer
            transformer.start(
                PlanBuilder.build(
                    context, request.plan, request.audioOnly, request.maxFps.toInt(), listener = current.recorder,
                ),
                current.made.path,
            )
            poll(current)
        } catch (e: RuntimeException) {
            finish(current)
            fail(request.jobId, "invalid", "This edit can’t be exported. ${e.message ?: ""}".trim())
        }
    }

    private fun poll(current: Job) {
        if (job !== current || current.transformer == null) return
        val holder = ProgressHolder()
        val state = current.transformer!!.getProgress(holder)
        emit(
            ExportEvent(
                jobId = current.request.jobId,
                phase = ExportPhase.ENCODING,
                progress = if (state == Transformer.PROGRESS_STATE_AVAILABLE) holder.progress / 100.0 else null,
            )
        )
        main.postDelayed({ poll(current) }, 250)
    }

    private fun save(current: Job) {
        if (job !== current || current.cancelled) return
        current.transformer = null
        val request = current.request
        emit(ExportEvent(jobId = request.jobId, phase = ExportPhase.SAVING))
        io.execute {
            val event = try {
                current.recorder?.finish()
                val info = MediaFiles.probe(context, Uri.fromFile(current.file))
                // Never report success for a file that isn't the edit that was asked for.
                val tolerance = max(500_000L, request.expectedDurationUs / 50)
                if (abs(info.durationUs - request.expectedDurationUs) > tolerance ||
                    info.hasVideo == request.audioOnly
                ) {
                    failure(
                        request.jobId, "verify",
                        "The exported file didn’t match your edit, so it was discarded.",
                    )
                } else {
                    val uri = publish(current)
                    if (uri == null) ExportEvent(jobId = request.jobId, phase = ExportPhase.CANCELLED)
                    else ExportEvent(
                        jobId = request.jobId, phase = ExportPhase.DONE, progress = 1.0,
                        outputUri = uri.toString(), width = info.width, height = info.height,
                        sizeBytes = current.file.length(), durationUs = info.durationUs,
                    )
                }
            } catch (e: Exception) {
                failure(request.jobId, "save", "The video could not be saved to your device.")
            }
            main.post {
                finish(current)
                emit(current.abortEvent ?: if (current.cancelled)
                    ExportEvent(jobId = request.jobId, phase = ExportPhase.CANCELLED)
                else event)
            }
        }
    }

    private fun publish(current: Job): Uri? {
        val audio = current.request.audioOnly
        return save(
            context,
            current.file,
            current.request.fileName,
            if (current.recorder != null) "audio/x-wav" else if (audio) "audio/mp4" else "video/mp4",
            audio,
            commitPublication = current::commitPublication,
            cancelled = { current.cancelled },
        )
    }

    companion object {
        /** Copies [file] to Music or Movies. Returns null if it was [cancelled]. */
        fun save(
            context: Context,
            file: File,
            name: String,
            mime: String,
            audio: Boolean,
            commitPublication: () -> Boolean = { true },
            cancelled: () -> Boolean = { false },
        ): Uri? {
            val resolver = context.contentResolver
            val volume = MediaStore.VOLUME_EXTERNAL_PRIMARY
            val table = if (audio) MediaStore.Audio.Media.getContentUri(volume)
            else MediaStore.Video.Media.getContentUri(volume)
            val folder = if (audio) Environment.DIRECTORY_MUSIC else Environment.DIRECTORY_MOVIES
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, mime)
                put(MediaStore.MediaColumns.RELATIVE_PATH, "$folder/FreeEdit")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = resolver.insert(table, values) ?: throw IOException("insert")
            try {
                resolver.openOutputStream(uri)!!.use { out ->
                    file.inputStream().use { input ->
                        val buffer = ByteArray(1 shl 16)
                        while (true) {
                            if (cancelled()) {
                                resolver.delete(uri, null, null)
                                return null
                            }
                            val n = input.read(buffer)
                            if (n < 0) break
                            out.write(buffer, 0, n)
                        }
                    }
                }
                if (cancelled() || !commitPublication()) {
                    resolver.delete(uri, null, null)
                    return null
                }
                resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
                return uri
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                throw e
            }
        }
    }

    fun cancel(jobId: String) {
        val current = job ?: return
        if (current.request.jobId != jobId) return
        if (!current.cancel()) return
        val transformer = current.transformer ?: return // Preparation or saving will acknowledge cancellation.
        transformer.cancel()
        finish(current)
        emit(ExportEvent(jobId = jobId, phase = ExportPhase.CANCELLED))
    }

    private fun finish(current: Job) {
        io.execute {
            current.recorder?.close()
            current.file.delete()
            current.made.delete()
        }
        if (job === current) job = null
    }

    /** Stops the running export and reports it as failed. */
    fun abort(code: String, message: String) {
        val current = job ?: return
        if (!current.cancel()) return
        val event = failure(current.request.jobId, code, message)
        current.abortEvent = event
        val transformer = current.transformer ?: return // Preparation or saving stops soon, and reports it.
        transformer.cancel()
        finish(current)
        emit(event)
    }

    private fun failure(jobId: String, code: String, message: String) =
        ExportEvent(jobId = jobId, phase = ExportPhase.FAILED, errorCode = code, message = message)

    private fun fail(jobId: String, code: String, message: String) = emit(failure(jobId, code, message))

    private fun describe(e: ExportException): Pair<String, String> = when (e.errorCode) {
        ExportException.ERROR_CODE_IO_FILE_NOT_FOUND, ExportException.ERROR_CODE_IO_NO_PERMISSION ->
            "missing" to "FreeEdit can no longer open one of the original files."
        ExportException.ERROR_CODE_DECODER_INIT_FAILED, ExportException.ERROR_CODE_DECODING_FAILED,
        ExportException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED ->
            "decode" to "This phone can’t decode one of the clips."
        ExportException.ERROR_CODE_ENCODER_INIT_FAILED, ExportException.ERROR_CODE_ENCODING_FAILED,
        ExportException.ERROR_CODE_ENCODING_FORMAT_UNSUPPORTED ->
            "encode" to "This phone can’t encode at these settings. Try a lower resolution."
        else -> if (context.cacheDir.usableSpace < 20_000_000) "storage" to "Your device ran out of storage."
        else "unknown" to "The export stopped unexpectedly (${e.errorCodeName})."
    }
}
