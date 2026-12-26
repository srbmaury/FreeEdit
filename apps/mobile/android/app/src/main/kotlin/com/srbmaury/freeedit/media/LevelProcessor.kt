package com.srbmaury.freeedit.media

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import java.nio.ByteBuffer

/** Brings quiet and loud speech closer together with leveler.h, without changing the length. */
@OptIn(UnstableApi::class)
class LevelProcessor : BaseAudioProcessor() {
    private var handle = 0L

    override fun onConfigure(format: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        if (format.encoding != C.ENCODING_PCM_16BIT) throw AudioProcessor.UnhandledAudioFormatException(format)
        return format
    }

    override fun onFlush(metadata: AudioProcessor.StreamMetadata) {
        release()
        if (isActive) handle = create(inputAudioFormat.sampleRate, inputAudioFormat.channelCount)
    }

    override fun queueInput(source: ByteBuffer) {
        if (!source.hasRemaining()) return
        val frames = source.remaining() / inputAudioFormat.bytesPerFrame
        val out = replaceOutputBuffer(source.remaining())
        out.put(source).flip()
        process(handle, out, frames)
    }

    override fun onReset() = release()

    private fun release() {
        if (handle != 0L) free(handle)
        handle = 0
    }

    private external fun create(rate: Int, channels: Int): Long
    private external fun free(handle: Long)
    private external fun process(handle: Long, samples: ByteBuffer, frames: Int)

    private companion object {
        init {
            System.loadLibrary("freeedit")
        }
    }
}
