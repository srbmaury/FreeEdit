package com.srbmaury.freeedit.media

import android.content.Context
import androidx.annotation.OptIn
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.ExperimentalApi
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.CompositionPlayer
import io.flutter.view.TextureRegistry
import kotlin.math.abs

/**
 * Plays the clip that is disappearing in a crossfade, without sound, on a texture
 * the app fades out over the main preview. Media3 1.11 can blend two pictures in
 * one player, which export uses, but there the picture freezes after a few seeks.
 */
@OptIn(UnstableApi::class, ExperimentalApi::class)
class FadePreview(private val context: Context, private val producer: TextureRegistry.SurfaceProducer) {
    private var player: CompositionPlayer? = null
    private var ends: ClipEnds? = null
    private var size = Size(2, 2)

    init {
        producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceAvailable() = attachSurface()
            override fun onSurfaceCleanup() {
                player?.clearVideoSurface()
            }
        })
    }

    fun set(plan: EditPlan, size: Size, atUs: Long) {
        val next = PlanBuilder.clipEnds(context, plan)
        ends = next
        if (next == null) return release()
        this.size = size
        producer.setSize(size.width, size.height)
        try {
            val p = player ?: CompositionPlayer.Builder(context).build().also {
                player = it
                it.addListener(object : Player.Listener {
                    // The preview then shows a cut. Export is not affected.
                    override fun onPlayerError(error: PlaybackException) = release()
                })
            }
            attachSurface()
            p.setComposition(next.composition, next.at(atUs) / 1000)
            p.prepare()
            p.playWhenReady = false
        } catch (_: RuntimeException) {
            release()
        }
    }

    /**
     * Keeps in step with the main preview at [us].
     * Returns how much of this picture to show, from 0 to 1.
     */
    fun follow(us: Long, playing: Boolean, seeked: Boolean = false): Double {
        val p = player ?: return 0.0
        val ends = ends ?: return 0.0
        val fade = ends.fades.firstOrNull { us >= it.startUs && us < it.startUs + it.lengthUs }
        val wanted = ends.at(us) / 1000
        // Between fades, wait on the first frame of the next one.
        val off = abs(p.currentPosition - wanted)
        if (seeked || off > if (fade != null && playing) 120 else 0) {
            if (p.playbackState != Player.STATE_BUFFERING || seeked) p.seekTo(wanted)
        }
        p.playWhenReady = playing && fade != null
        return if (fade == null) 0.0 else 1 - (us - fade.startUs).toDouble() / fade.lengthUs
    }

    private fun attachSurface() {
        player?.setVideoSurface(producer.surface, size)
    }

    fun release() {
        player?.release()
        player = null
    }
}
