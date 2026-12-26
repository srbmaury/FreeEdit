package com.srbmaury.freeedit.media

import android.content.Context
import android.graphics.SurfaceTexture
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.opengl.GLES20
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.view.Surface
import androidx.annotation.OptIn
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.UnstableApi
import java.io.IOException
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit

/**
 * The pictures of a video, at any time asked for. It must be used on one thread
 * with an OpenGL context, and waits there until the picture is ready.
 */
@OptIn(UnstableApi::class)
internal class VideoFrames(context: Context, uri: String) {
    private val extractor = MediaExtractor()
    private val arrivals = HandlerThread("presenter").apply { start() }
    private val arrived = Semaphore(0)
    private var codec: MediaCodec? = null
    private var surface: Surface? = null
    private var pictures: SurfaceTexture? = null
    private val info = MediaCodec.BufferInfo()

    /** A decoded picture that isn't due yet. */
    private var next = -1
    private var nextUs = 0L
    private var shownUs = NOTHING
    private var used = false
    private var fed = false
    private var ended = false

    val texture: Int = GlUtil.createExternalTexture()
    val matrix: FloatArray = STRAIGHT.copyOf()

    /** The right way up. */
    val width: Int
    val height: Int

    init {
        try {
            extractor.setDataSource(context, Uri.parse(uri), null)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME).orEmpty().startsWith("video/")
            } ?: throw IOException("The presenter’s video has no picture.")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val turned = format.getInteger(MediaFormat.KEY_ROTATION, 0) % 180 != 0
            val w = format.getInteger(MediaFormat.KEY_WIDTH)
            val h = format.getInteger(MediaFormat.KEY_HEIGHT)
            width = if (turned) h else w
            height = if (turned) w else h
            val transfer = format.getInteger(MediaFormat.KEY_COLOR_TRANSFER, 0)
            val hdr = transfer == MediaFormat.COLOR_TRANSFER_HLG || transfer == MediaFormat.COLOR_TRANSFER_ST2084
            if (hdr && Build.VERSION.SDK_INT >= 31) {
                // Converted to ordinary colors, where the phone can. Asking this for
                // other recordings makes some decoders stop after a second.
                format.setInteger(MediaFormat.KEY_COLOR_TRANSFER_REQUEST, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
            }
            val texture = SurfaceTexture(texture).also { pictures = it }
            texture.setOnFrameAvailableListener({ arrived.release() }, Handler(arrivals.looper))
            val target = Surface(texture).also { surface = it }
            codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!).apply {
                configure(format, target, null, 0)
                start()
            }
        } catch (e: Exception) {
            release()
            throw e
        }
    }

    /** Puts the picture for [us], in the recording's time, on [texture]. */
    fun show(us: Long) {
        val codec = codec ?: return
        if (us < shownUs || (us > shownUs + FAR_US && (next < 0 || us > nextUs + FAR_US))) {
            // Before its first picture, a decoder would lose the video's settings.
            if (used) codec.flush()
            extractor.seekTo(us, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            next = -1
            shownUs = NOTHING
            fed = false
            ended = false
        }
        var due = -1
        var dueUs = 0L
        val deadline = SystemClock.elapsedRealtime() + WAIT_MS
        while (true) {
            if (next < 0) {
                if (ended) break
                decode(codec)
                if (next < 0) {
                    if (SystemClock.elapsedRealtime() > deadline) throw IOException("The presenter’s video stopped.")
                    continue
                }
            }
            // Recordings can start a little late, so the first picture is always shown.
            if (nextUs > us + SLACK_US && (due >= 0 || shownUs != NOTHING)) break
            if (due >= 0) codec.releaseOutputBuffer(due, false)
            due = next
            dueUs = nextUs
            next = -1
            if (dueUs > us + SLACK_US) break
        }
        if (due < 0) return
        arrived.drainPermits()
        codec.releaseOutputBuffer(due, true)
        if (!arrived.tryAcquire(WAIT_MS, TimeUnit.MILLISECONDS)) throw IOException("The presenter’s video stopped.")
        pictures?.apply {
            updateTexImage()
            getTransformMatrix(matrix)
        }
        GLES20.glBindTexture(VIDEO_TEXTURE, 0)
        shownUs = minOf(dueUs, us)
    }

    /** Moves the decoder along, until [next] is set or nothing more can be done for now. */
    private fun decode(codec: MediaCodec) {
        while (!fed) {
            val at = codec.dequeueInputBuffer(0)
            if (at < 0) break
            val size = extractor.readSampleData(codec.getInputBuffer(at)!!, 0)
            if (size < 0) {
                codec.queueInputBuffer(at, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                fed = true
            } else {
                codec.queueInputBuffer(at, 0, size, extractor.sampleTime, 0)
                extractor.advance()
            }
        }
        val at = codec.dequeueOutputBuffer(info, 5_000)
        if (at < 0) return
        val last = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
        if (last) ended = true
        if (last && info.size == 0) {
            codec.releaseOutputBuffer(at, false)
        } else {
            next = at
            used = true
            nextUs = info.presentationTimeUs
        }
    }

    fun release() {
        codec?.release()
        codec = null
        surface?.release()
        pictures?.release()
        extractor.release()
        arrivals.quitSafely()
        GlUtil.deleteTexture(texture)
    }

    private companion object {
        const val NOTHING = Long.MIN_VALUE / 2
        const val SLACK_US = 1_000L

        /** Going further than this is quicker by jumping to the nearest key frame. */
        const val FAR_US = 1_500_000L
        const val WAIT_MS = 4_000L
    }
}
