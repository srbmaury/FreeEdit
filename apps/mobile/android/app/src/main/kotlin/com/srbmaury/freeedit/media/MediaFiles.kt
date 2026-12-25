package com.srbmaury.freeedit.media

import android.content.Context
import android.graphics.Bitmap
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.OpenableColumns
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.nio.ByteOrder
import java.security.MessageDigest
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.max

/** Read-only access to the user's media. Every call blocks; use a background thread. */
object MediaFiles {
    private const val SILENT_DB = -120.0
    private const val MAX_WINDOWS = 2_000_000

    fun name(context: Context, uri: Uri): String {
        if (uri.scheme == "content") {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0)?.let { name -> return name }
            }
        }
        return uri.lastPathSegment ?: "Media"
    }

    private fun size(context: Context, uri: Uri): Long =
        context.contentResolver.openAssetFileDescriptor(uri, "r")?.use { max(0, it.length) } ?: 0

    fun probe(context: Context, uri: Uri): ProbeResult {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(context, uri)
            fun long(key: Int) = retriever.extractMetadata(key)?.toLongOrNull() ?: 0
            val hasVideo = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO) == "yes"
            val hasAudio = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes"
            val durationMs = long(MediaMetadataRetriever.METADATA_KEY_DURATION)
            if ((!hasVideo && !hasAudio) || durationMs <= 0) throw IOException("No playable video or audio")
            val turned = long(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION) % 180 != 0L
            val w = long(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
            val h = long(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
            return ProbeResult(
                name = name(context, uri), durationUs = durationMs * 1000,
                width = if (turned) h else w, height = if (turned) w else h,
                hasVideo = hasVideo, hasAudio = hasAudio, sizeBytes = size(context, uri),
            )
        } finally {
            retriever.release()
        }
    }

    private fun key(text: String) = MessageDigest.getInstance("SHA-256").digest(text.toByteArray())
        .take(12).joinToString("") { "%02x".format(it) }

    fun thumbnails(context: Context, uri: Uri, timesUs: List<Long>, height: Int): List<String> {
        require(height in 1..1280 && timesUs.size <= 512 && timesUs.all { it >= 0 })
        val revision = revision(context, uri)
        val dir = File(context.cacheDir, "thumbs").apply { mkdirs() }
        val files = timesUs.map { File(dir, "${key("$uri|$revision|$it|$height")}.jpg") }
        if (files.all { it.exists() }) return files.map { it.path }
        val retriever = MediaMetadataRetriever()
        var last: Bitmap? = null
        try {
            retriever.setDataSource(context, uri)
            files.forEachIndexed { i, file ->
                if (file.exists()) return@forEachIndexed
                val frame = retriever.getScaledFrameAtTime(
                    timesUs[i], MediaMetadataRetriever.OPTION_CLOSEST_SYNC, height * 4, height,
                ) ?: last ?: return@forEachIndexed
                if (last !== frame) last?.recycle()
                last = frame
                val part = File(dir, "${file.name}.${Thread.currentThread().id}.part")
                part.outputStream().use { frame.compress(Bitmap.CompressFormat.JPEG, 80, it) }
                part.renameTo(file)
            }
        } finally {
            last?.recycle()
            retriever.release()
        }
        return files.map { if (it.exists()) it.path else "" }
    }

    /** Changes when the file does, so nothing outdated is taken from the cache. */
    private fun revision(context: Context, uri: Uri): String {
        if (uri.scheme == "file") {
            val file = File(uri.path ?: throw IOException("Missing path"))
            return "${file.length()}|${file.lastModified()}"
        }
        val modified = runCatching {
            context.contentResolver.query(uri, arrayOf("last_modified"), null, null, null)?.use {
                if (it.moveToFirst()) it.getLong(0) else 0L
            }
        }.getOrNull() ?: 0L
        // The photo picker gives no date. The size still tells most changes.
        return "${size(context, uri)}|$modified"
    }

    /** Peak level per window in dBFS, cached because decoding a long recording takes a while. */
    fun loudness(context: Context, uri: Uri, windowUs: Long): DoubleArray {
        require(windowUs > 0)
        val dir = File(context.cacheDir, "loudness").apply { mkdirs() }
        val cached = File(dir, key("$uri|${revision(context, uri)}|$windowUs"))
        if (cached.exists() && cached.length() in 4L..(MAX_WINDOWS * 4L) && cached.length() % 4 == 0L) {
            DataInputStream(cached.inputStream().buffered()).use { s ->
                return DoubleArray((cached.length() / 4).toInt()) { s.readFloat().toDouble() }
            }
        }
        val peaks = decodePeaks(context, uri, windowUs)
        val result = DoubleArray(peaks.size) { if (peaks[it] <= 0f) SILENT_DB else max(SILENT_DB, 20 * log10(peaks[it].toDouble())) }
        val part = File(dir, "${cached.name}.${Thread.currentThread().id}.part")
        DataOutputStream(part.outputStream().buffered()).use { s -> result.forEach { s.writeFloat(it.toFloat()) } }
        part.renameTo(cached)
        return result
    }

    private fun decodePeaks(context: Context, uri: Uri, windowUs: Long): FloatArray {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(context, uri, null)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw IOException("This recording has no sound.")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val decoder = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            codec = decoder
            decoder.configure(format, null, null, 0)
            decoder.start()
            var peaks = FloatArray(4096)
            var used = 0
            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var isFloat = false
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var lastProgress = android.os.SystemClock.elapsedRealtime()
            while (true) {
                if (Thread.currentThread().isInterrupted || android.os.SystemClock.elapsedRealtime() - lastProgress > 10_000) {
                    throw IOException("Audio decoding stopped making progress.")
                }
                if (!inputDone) {
                    val i = decoder.dequeueInputBuffer(5000)
                    if (i >= 0) {
                        lastProgress = android.os.SystemClock.elapsedRealtime()
                        val n = extractor.readSampleData(decoder.getInputBuffer(i)!!, 0)
                        if (n < 0) {
                            decoder.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            decoder.queueInputBuffer(i, 0, n, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val o = decoder.dequeueOutputBuffer(info, 5000)
                if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val f = decoder.outputFormat
                    rate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    isFloat = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                        f.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                } else if (o >= 0) {
                    lastProgress = android.os.SystemClock.elapsedRealtime()
                    if (rate <= 0 || channels <= 0) throw IOException("Invalid audio format")
                    val buffer = decoder.getOutputBuffer(o)!!.order(ByteOrder.nativeOrder())
                    buffer.position(info.offset).limit(info.offset + info.size)
                    val shorts = if (isFloat) null else buffer.asShortBuffer()
                    val floats = if (isFloat) buffer.asFloatBuffer() else null
                    val frames = (shorts?.remaining() ?: floats!!.remaining()) / channels
                    for (f in 0 until frames) {
                        val t = info.presentationTimeUs + f * 1_000_000L / rate
                        if (t < 0) continue
                        val index = t / windowUs
                        if (index >= MAX_WINDOWS) throw IOException("Audio analysis exceeds supported length")
                        val w = index.toInt()
                        if (w >= peaks.size) peaks = peaks.copyOf(minOf(MAX_WINDOWS, max(w + 1, peaks.size * 2)))
                        used = max(used, w + 1)
                        for (c in 0 until channels) {
                            val v = if (shorts != null) abs(shorts.get(f * channels + c).toInt()) / 32768f
                            else abs(floats!!.get(f * channels + c))
                            if (v > peaks[w]) peaks[w] = v
                        }
                    }
                    decoder.releaseOutputBuffer(o, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                }
            }
            decoder.stop()
            return peaks.copyOf(used)
        } finally {
            codec?.release()
            extractor.release()
        }
    }
}
