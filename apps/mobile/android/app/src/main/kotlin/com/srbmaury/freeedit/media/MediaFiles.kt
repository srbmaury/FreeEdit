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
        val dir = File(context.cacheDir, "thumbs").apply { mkdirs() }
        val files = timesUs.map { File(dir, "${key("$uri|$it|$height")}.jpg") }
        if (files.all { it.exists() }) return files.map { it.path }
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(context, uri)
            var last: Bitmap? = null
            files.forEachIndexed { i, file ->
                if (file.exists()) return@forEachIndexed
                val frame = retriever.getScaledFrameAtTime(
                    timesUs[i], MediaMetadataRetriever.OPTION_CLOSEST_SYNC, height * 4, height,
                ) ?: last ?: return@forEachIndexed
                last = frame
                val part = File(dir, "${file.name}.${Thread.currentThread().id}.part")
                part.outputStream().use { frame.compress(Bitmap.CompressFormat.JPEG, 80, it) }
                part.renameTo(file)
            }
        } finally {
            retriever.release()
        }
        return files.map { if (it.exists()) it.path else "" }
    }

    /** Peak level per window in dBFS, cached because decoding a long recording takes a while. */
    fun loudness(context: Context, uri: Uri, windowUs: Long): DoubleArray {
        val dir = File(context.cacheDir, "loudness").apply { mkdirs() }
        val cached = File(dir, key("$uri|${size(context, uri)}|$windowUs"))
        if (cached.exists()) {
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
            var idle = 0
            while (true) {
                if (!inputDone) {
                    val i = decoder.dequeueInputBuffer(5000)
                    if (i >= 0) {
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
                    idle = 0
                    val buffer = decoder.getOutputBuffer(o)!!.order(ByteOrder.nativeOrder())
                    buffer.position(info.offset).limit(info.offset + info.size)
                    val shorts = if (isFloat) null else buffer.asShortBuffer()
                    val floats = if (isFloat) buffer.asFloatBuffer() else null
                    val frames = (shorts?.remaining() ?: floats!!.remaining()) / channels
                    for (f in 0 until frames) {
                        val t = info.presentationTimeUs + f * 1_000_000L / rate
                        if (t < 0) continue
                        val w = (t / windowUs).toInt()
                        if (w >= peaks.size) peaks = peaks.copyOf(max(w + 1, peaks.size * 2))
                        used = max(used, w + 1)
                        for (c in 0 until channels) {
                            val v = if (shorts != null) abs(shorts.get(f * channels + c).toInt()) / 32768f
                            else abs(floats!!.get(f * channels + c))
                            if (v > peaks[w]) peaks[w] = v
                        }
                    }
                    decoder.releaseOutputBuffer(o, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                } else if (inputDone && ++idle > 600) {
                    throw IOException("The sound in this recording could not be read.")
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
