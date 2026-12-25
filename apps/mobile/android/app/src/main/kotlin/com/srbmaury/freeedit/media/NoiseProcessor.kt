package com.srbmaury.freeedit.media

import android.content.Context
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** DeepFilterNet3, run by denoiser.cpp. */
object NoiseModel {
    const val SAMPLE_RATE = 48_000

    /** Samples per channel handled at a time, and how far the output lags behind. */
    const val HOP = 480
    const val DELAY = 3 * HOP

    private var ready = false

    @Synchronized
    fun prepare(context: Context) {
        if (ready) return
        System.loadLibrary("freeedit")
        check(load(context.assets.open("deepfilternet3.bin").use { it.readBytes() })) { "Noise model" }
        ready = true
    }

    private external fun load(data: ByteArray): Boolean
    external fun create(channels: Int): Long
    external fun free(handle: Long)
    external fun process(handle: Long, input: ByteBuffer, output: ByteBuffer, keep: Float)
}

/**
 * Removes background noise from 48 kHz sound without changing its length or timing.
 * [keep] is the share of the original left in, from 0 (removes the most noise) to 1.
 */
@OptIn(UnstableApi::class)
class NoiseProcessor(private val context: Context, private val keep: Float) : BaseAudioProcessor() {
    private var handle = 0L
    private var input = AudioProcessor.EMPTY_BUFFER
    private var output = AudioProcessor.EMPTY_BUFFER

    /** Output bytes to drop because of the model's delay. */
    private var skip = 0

    /** Bytes received but not yet returned. */
    private var owed = 0L
    private var tail: ByteBuffer? = null

    override fun onConfigure(format: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        if (format.encoding != C.ENCODING_PCM_16BIT || format.sampleRate != NoiseModel.SAMPLE_RATE) {
            throw AudioProcessor.UnhandledAudioFormatException(format)
        }
        return format
    }

    override fun onFlush(metadata: AudioProcessor.StreamMetadata) {
        release()
        if (!isActive) return
        NoiseModel.prepare(context)
        val frame = inputAudioFormat.bytesPerFrame
        handle = NoiseModel.create(inputAudioFormat.channelCount)
        input = buffer(NoiseModel.HOP * frame)
        output = buffer(NoiseModel.HOP * frame)
        skip = NoiseModel.DELAY * frame
    }

    override fun queueInput(source: ByteBuffer) {
        if (!source.hasRemaining()) return
        owed += source.remaining()
        val hops = (input.position() + source.remaining()) / input.capacity()
        val out = replaceOutputBuffer(hops * input.capacity())
        while (source.hasRemaining()) {
            val end = source.limit()
            source.limit(source.position() + minOf(source.remaining(), input.remaining()))
            input.put(source)
            source.limit(end)
            if (!input.hasRemaining()) run(out)
        }
        out.flip()
        owed -= out.remaining()
    }

    private fun run(out: ByteBuffer) {
        input.clear()
        NoiseModel.process(handle, input, output, keep)
        output.clear()
        val drop = minOf(skip, output.capacity())
        skip -= drop
        output.position(drop)
        out.put(output)
    }

    /** Pushes the last samples out of the model with silence. */
    override fun onQueueEndOfStream() {
        if (handle == 0L || owed == 0L) return
        val rest = buffer(owed.toInt() + input.capacity())
        while (rest.position() < owed) {
            while (input.hasRemaining()) input.put(0)
            run(rest)
        }
        rest.flip()
        rest.limit(owed.toInt())
        owed = 0
        tail = rest
    }

    override fun getOutput(): ByteBuffer {
        val rest = tail
        if (rest != null && !hasPendingOutput()) {
            tail = null
            replaceOutputBuffer(rest.remaining()).put(rest).flip()
        }
        return super.getOutput()
    }

    override fun isEnded() = super.isEnded() && tail == null

    override fun onReset() = release()

    private fun release() {
        if (handle != 0L) NoiseModel.free(handle)
        handle = 0
        input = AudioProcessor.EMPTY_BUFFER
        output = AudioProcessor.EMPTY_BUFFER
        skip = 0
        owed = 0
        tail = null
    }

    private fun buffer(bytes: Int) = ByteBuffer.allocateDirect(bytes).order(ByteOrder.nativeOrder())
}
