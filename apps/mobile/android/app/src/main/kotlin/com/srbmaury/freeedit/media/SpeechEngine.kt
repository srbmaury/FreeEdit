package com.srbmaury.freeedit.media

import android.content.Context
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.UUID
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** Makes narration with the voices installed on the phone. */
class SpeechEngine(private val context: Context) {
    private val mutex = Mutex()
    private var tts: TextToSpeech? = null
    private var ready: CompletableDeferred<Boolean>? = null

    private suspend fun engine(): TextToSpeech? {
        val waiting = ready ?: CompletableDeferred<Boolean>().also { result ->
            ready = result
            tts = TextToSpeech(context.applicationContext) { result.complete(it == TextToSpeech.SUCCESS) }
        }
        if (withTimeoutOrNull(15_000) { waiting.await() } == true) return tts
        // A speech app may be installed or turned on later.
        if (ready === waiting) release()
        return null
    }

    /** Voices that work offline, so the text is not sent anywhere, with the phone's default first. */
    suspend fun voices(): List<SpeechVoice> {
        val tts = engine() ?: return emptyList()
        return withContext(Dispatchers.IO) {
            val usable = usable(tts)
            val default = try {
                tts.defaultVoice
            } catch (e: RuntimeException) {
                null
            }
            val language = default?.locale ?: Locale.getDefault()
            usable.sortedWith(
                compareBy(
                    { it.locale != language },
                    { it.locale.language != language.language },
                    { it.locale.displayName },
                    { it.name != default?.name },
                    { -it.quality },
                    { it.name },
                )
            ).map { SpeechVoice(it.name, it.locale.toLanguageTag(), it.locale.displayName) }
        }
    }

    private fun usable(tts: TextToSpeech): List<Voice> {
        val offline = try {
            tts.voices.orEmpty()
        } catch (e: RuntimeException) {
            // Some engines fail here instead of returning nothing.
            emptySet()
        }.filter {
            !it.isNetworkConnectionRequired &&
                TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features.orEmpty()
        }
        // "en-US-language" is another name for one of that language's voices.
        val real = offline.filterNot { it.name.endsWith("-language") }
        val covered = real.map { it.locale }.toSet()
        return real + offline.filter { it.name.endsWith("-language") && it.locale !in covered }
    }

    suspend fun generate(text: String, voice: String, rate: Double, file: File) = mutex.withLock {
        val tts = engine() ?: throw IOException("This phone has no text-to-speech voices.")
        val chosen = withContext(Dispatchers.IO) { usable(tts).firstOrNull { it.name == voice } }
            ?: throw IOException("This voice is no longer on the phone. Choose another one.")
        try {
            withTimeoutOrNull(120_000) {
                suspendCancellableCoroutine<Unit> { result ->
                    val id = UUID.randomUUID().toString()
                    val completed = java.util.concurrent.atomic.AtomicBoolean(false)
                    fun fail() {
                        if (completed.compareAndSet(false, true) && result.isActive) result.resumeWithException(IOException("The speech could not be made. Please try again."))
                    }
                    tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {}
                        override fun onDone(utteranceId: String?) {
                            if (utteranceId == id && completed.compareAndSet(false, true) && result.isActive) result.resume(Unit)
                        }

                        @Deprecated("Deprecated in Java")
                        override fun onError(utteranceId: String?) {
                            if (utteranceId == id) fail()
                        }

                        override fun onError(utteranceId: String?, errorCode: Int) {
                            if (utteranceId == id) fail()
                        }

                        override fun onStop(utteranceId: String?, interrupted: Boolean) {
                            if (utteranceId == id && result.isActive) {
                                result.resumeWithException(IOException("Stopped."))
                            }
                        }
                    })
                    result.invokeOnCancellation { completed.set(true); tts.stop() }
                    tts.setSpeechRate(rate.toFloat())
                    if (tts.setVoice(chosen) != TextToSpeech.SUCCESS ||
                        tts.synthesizeToFile(text, Bundle(), file, id) != TextToSpeech.SUCCESS
                    ) fail()
                }
            } ?: throw IOException("The voice took too long. Please try again.")
        } catch (e: Throwable) {
            file.delete()
            throw e
        }
    }

    fun stop() {
        tts?.stop()
    }

    fun release() {
        tts?.shutdown()
        tts = null
        ready = null
    }
}
