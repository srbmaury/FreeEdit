package com.srbmaury.freeedit.media

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.ExperimentalApi
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.CompositionPlayer
import io.flutter.view.TextureRegistry
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Plays the edit plan into a Flutter texture. Main thread only. */
@OptIn(UnstableApi::class, ExperimentalApi::class)
class PreviewEngine(
    private val context: Context,
    textures: TextureRegistry,
    private val emit: (PreviewState) -> Unit,
) {
    private val handler = Handler(Looper.getMainLooper())
    private val producer = textures.createSurfaceProducer()
    private val fadeProducer = textures.createSurfaceProducer()
    private val fading = FadePreview(context, fadeProducer)
    private var player: CompositionPlayer? = null
    private var plan: EditPlan? = null
    private var positionUs = 0L
    private var error: String? = null
    private var surfaceSize = Size(2, 2)

    val textures get() = PreviewTextures(producer.id(), fadeProducer.id())

    init {
        producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceAvailable() = attachSurface()
            override fun onSurfaceCleanup() {
                player?.clearVideoSurface()
            }
        })
    }

    private val tick = object : Runnable {
        override fun run() {
            report()
            if (player?.isPlaying == true) handler.postDelayed(this, 33)
        }
    }

    private val listener = object : Player.Listener {
        override fun onEvents(p: Player, events: Player.Events) {
            handler.removeCallbacks(tick)
            handler.post(tick)
        }

        override fun onPlayerError(e: PlaybackException) {
            error = "This media can’t be previewed on this phone (${e.errorCodeName})."
            // A failed CompositionPlayer can't be reused.
            player?.release()
            player = null
            report()
        }
    }

    fun set(next: EditPlan, atUs: Long) {
        plan = next
        error = null
        positionUs = atUs
        val playing = player?.playWhenReady == true && player?.playbackState != Player.STATE_ENDED
        load(playing)
    }

    private fun load(play: Boolean) {
        val next = plan ?: return
        // The texture never needs more pixels than a phone screen shows.
        val width = next.backdrop?.width ?: next.width
        val height = next.backdrop?.height ?: next.height
        val scale = min(1.0, 1080.0 / max(1, min(width, height)))
        val w = max(2, (width * scale).roundToInt())
        val h = max(2, (height * scale).roundToInt())
        try {
            val p = player ?: CompositionPlayer.Builder(context)
                .setAudioAttributes(
                    AudioAttributes.Builder().setUsage(C.USAGE_MEDIA)
                        .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(),
                    true,
                )
                .build().also {
                    player = it
                    it.addListener(listener)
                }
            if (next.hasVideo) {
                surfaceSize = Size(w, h)
                producer.setSize(w, h)
                attachSurface()
            }
            p.setComposition(PlanBuilder.build(context, next, preview = true), positionUs / 1000)
            fading.set(next, Size(w, h), positionUs)
            p.prepare()
            p.playWhenReady = play
        } catch (e: RuntimeException) {
            error = "The preview could not start. ${e.message ?: ""}".trim()
            player?.release()
            player = null
            report()
        }
    }

    private fun attachSurface() {
        if (plan?.hasVideo == true) player?.setVideoSurface(producer.surface, surfaceSize)
    }

    fun play() {
        if (player == null) load(true)
        player?.let {
            if (it.playbackState == Player.STATE_ENDED) it.seekTo(0)
            it.play()
        }
    }

    fun pause() {
        player?.pause()
    }

    fun seek(us: Long) {
        positionUs = us
        player?.seekTo(us / 1000)
        fading.follow(us, playing = false, seeked = true)
    }

    private fun report() {
        val p = player
        if (p != null) positionUs = p.currentPosition * 1000
        emit(
            PreviewState(
                positionUs = positionUs,
                playing = p?.isPlaying == true,
                buffering = p?.playbackState == Player.STATE_BUFFERING,
                ended = p?.playbackState == Player.STATE_ENDED,
                error = error,
                fade = fading.follow(positionUs, p?.isPlaying == true),
            )
        )
    }

    fun release() {
        handler.removeCallbacksAndMessages(null)
        player?.release()
        player = null
        producer.release()
        fading.release()
        fadeProducer.release()
    }

    /** Frees the decoders so an export can use them. */
    fun suspend() {
        player?.let {
            positionUs = it.currentPosition * 1000
            it.release()
        }
        player = null
        fading.release()
        report()
    }
}
