package com.srbmaury.freeedit.media

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Writes the sound that passes through it to a WAV file. */
@OptIn(UnstableApi::class)
class WavRecorder(private val file: File) : BaseAudioProcessor() {
    private var out: RandomAccessFile? = null
    private var written = 0L
    private var failure: IOException? = null
    private val copy = ByteArray(1 shl 15)
    private var format = AudioProcessor.AudioFormat.NOT_SET

    override fun onConfigure(format: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        if (format.encoding != C.ENCODING_PCM_16BIT) throw AudioProcessor.UnhandledAudioFormatException(format)
        return format
    }

    override fun queueInput(source: ByteBuffer) {
        if (!source.hasRemaining()) return
        val passed = replaceOutputBuffer(source.remaining())
        val sound = source.duplicate()
        passed.put(source).flip()
        if (failure != null) return
        try {
            val out = out ?: RandomAccessFile(file, "rw").also {
                out = it
                format = inputAudioFormat
                it.setLength(0)
                it.write(ByteArray(HEADER))
            }
            while (sound.hasRemaining()) {
                val n = minOf(sound.remaining(), copy.size)
                sound.get(copy, 0, n)
                out.write(copy, 0, n)
                written += n
            }
        } catch (e: IOException) {
            failure = e
        }
    }

    /** Completes the file, once all sound has passed. */
    fun finish() {
        val out = out
        try {
            failure?.let { throw it }
            if (out == null || written == 0L) throw IOException("No sound")
            if (written > 0xFFFFFFFFL - HEADER) throw IOException("Too long for a WAV file")
            val header = ByteBuffer.allocate(HEADER).order(ByteOrder.LITTLE_ENDIAN)
                .put("RIFF".toByteArray()).putInt((written + HEADER - 8).toInt())
                .put("WAVEfmt ".toByteArray()).putInt(16).putShort(1).putShort(format.channelCount.toShort())
                .putInt(format.sampleRate).putInt(format.sampleRate * format.bytesPerFrame)
                .putShort(format.bytesPerFrame.toShort()).putShort(16)
                .put("data".toByteArray()).putInt(written.toInt())
            out.seek(0)
            out.write(header.array())
        } finally {
            close()
        }
    }

    fun close() {
        try {
            out?.close()
        } catch (_: IOException) {
        }
        out = null
    }

    private companion object {
        const val HEADER = 44
    }
}
