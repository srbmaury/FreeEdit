package com.srbmaury.freeedit.media

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.net.Uri
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.SpeedParameters
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.ChannelMixingAudioProcessor
import androidx.media3.common.audio.ChannelMixingMatrix
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.audio.SpeedProvider
import androidx.media3.common.util.ExperimentalApi
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BitmapOverlay
import androidx.media3.effect.OverlayEffect
import androidx.media3.effect.Presentation
import androidx.media3.effect.RgbMatrix
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import kotlin.math.min
import kotlin.math.roundToInt

/** Turns an edit plan into the one Media3 composition used by both preview and export. */
@OptIn(UnstableApi::class, ExperimentalApi::class)
object PlanBuilder {
    fun build(context: Context, plan: EditPlan, audioOnly: Boolean = false, maxFps: Int? = null): Composition {
        require(plan.clips.isNotEmpty()) { "Nothing to play" }
        val video = plan.hasVideo && !audioOnly
        val tracks = buildSet {
            if (video) add(C.TRACK_TYPE_VIDEO)
            if (plan.hasAudio || !video) add(C.TRACK_TYPE_AUDIO)
        }
        val sequence = EditedMediaItemSequence.Builder(tracks)
            .addItems(plan.clips.map { item(context, it, plan, video, C.TRACK_TYPE_AUDIO in tracks, maxFps) })
            .build()
        val overlays: List<Effect> =
            if (video && plan.texts.isNotEmpty()) listOf(OverlayEffect(listOf(TextLayer(plan.texts))))
            else emptyList()
        return Composition.Builder(sequence)
            .setEffects(Effects(emptyList(), overlays))
            .apply { if (video) setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL) }
            .build()
    }

    private fun item(
        context: Context,
        clip: PlanClip,
        plan: EditPlan,
        video: Boolean,
        audio: Boolean,
        maxFps: Int?,
    ): EditedMediaItem {
        val media = MediaItem.Builder()
            .setUri(Uri.parse(clip.uri))
            .setClippingConfiguration(
                MediaItem.ClippingConfiguration.Builder()
                    .setStartPositionUs(clip.inUs)
                    .setEndPositionUs(clip.outUs)
                    .build()
            )
            .build()
        val sound = buildList<AudioProcessor> {
            val noise = clip.noiseKept
            if (audio && noise != null) {
                add(SonicAudioProcessor().apply { setOutputSampleRateHz(NoiseModel.SAMPLE_RATE) })
                add(NoiseProcessor(context.applicationContext, noise.toFloat()))
            }
            if (audio && clip.volume != 1.0) add(gain(clip.volume.toFloat()))
        }
        val picture = buildList<Effect> {
            if (video) {
                look(clip.look, clip.lookIntensity.toFloat())?.let(::add)
                add(
                    Presentation.createForWidthAndHeight(
                        plan.width.toInt(),
                        plan.height.toInt(),
                        if (plan.fill) Presentation.LAYOUT_SCALE_TO_FIT_WITH_CROP
                        else Presentation.LAYOUT_SCALE_TO_FIT,
                    )
                )
            }
        }
        return EditedMediaItem.Builder(media)
            .setDurationUs(clip.sourceDurationUs)
            .setRemoveVideo(!video)
            .setRemoveAudio(!audio)
            .setEffects(Effects(sound, picture))
            .apply {
                if (clip.speed != 1.0) setSpeed(SpeedParameters(ConstantSpeed(clip.speed.toFloat()), true))
                if (video && maxFps != null) setFrameRate(maxFps)
            }
            .build()
    }

    private class ConstantSpeed(private val value: Float) : SpeedProvider {
        override fun getSpeed(timeUs: Long) = value
        override fun getNextSpeedChangeTimeUs(timeUs: Long) = C.TIME_UNSET
    }

    private fun gain(volume: Float) = ChannelMixingAudioProcessor().apply {
        for (n in 1..8) {
            val m = FloatArray(n * n)
            for (i in 0 until n) m[i * n + i] = volume
            putChannelMixingMatrix(ChannelMixingMatrix(n, n, m))
        }
    }

    /** Column-major 4x4 colour matrices. */
    private fun look(name: String, k: Float): Effect? {
        val m = when (name) {
            "warm" -> diagonal(1 + .24f * k, 1 + .04f * k, 1 - .28f * k)
            "cool" -> diagonal(1 - .24f * k, 1 + .02f * k, 1 + .24f * k)
            "mono" -> {
                val r = .2126f * k
                val g = .7152f * k
                val b = .0722f * k
                val keep = 1 - k
                floatArrayOf(
                    r + keep, r, r, 0f,
                    g, g + keep, g, 0f,
                    b, b, b + keep, 0f,
                    0f, 0f, 0f, 1f,
                )
            }
            else -> return null
        }
        return RgbMatrix { _, _ -> m }
    }

    private fun diagonal(r: Float, g: Float, b: Float) =
        floatArrayOf(r, 0f, 0f, 0f, 0f, g, 0f, 0f, 0f, 0f, b, 0f, 0f, 0f, 0f, 1f)
}

/**
 * Draws every visible text on one canvas-sized bitmap, so any number of captions
 * needs a single GPU texture. It is redrawn only when the visible set changes.
 */
@OptIn(UnstableApi::class)
private class TextLayer(private val texts: List<PlanText>) : BitmapOverlay() {
    private var size = Size(1, 1)
    private var shown: List<PlanText>? = null
    private var bitmap: Bitmap? = null

    override fun configure(videoSize: Size) {
        super.configure(videoSize)
        if (videoSize != size) {
            size = videoSize
            shown = null
        }
    }

    override fun getBitmap(presentationTimeUs: Long): Bitmap {
        val visible = texts.filter { presentationTimeUs >= it.startUs && presentationTimeUs < it.endUs }
        val current = bitmap
        if (current != null && visible == shown) return current
        // BitmapOverlay re-uploads when it receives a different bitmap.
        val next = Bitmap.createBitmap(size.width, size.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(next)
        visible.forEach { draw(canvas, it) }
        bitmap = next
        shown = visible
        return next
    }

    private fun draw(canvas: Canvas, item: PlanText) {
        val short = min(size.width, size.height)
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = item.color.toInt()
            textSize = (item.size * short).toFloat()
            typeface = if (item.bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
            if (!item.background) setShadowLayer(textSize * .08f, 0f, textSize * .04f, 0xB0000000.toInt())
        }
        val maxWidth = (size.width * .9f).roundToInt().coerceAtLeast(1)
        val measured = StaticLayout.Builder.obtain(item.text, 0, item.text.length, paint, maxWidth)
            .setAlignment(Layout.Alignment.ALIGN_CENTER)
            .build()
        val textWidth = (0 until measured.lineCount).maxOf { measured.getLineWidth(it) }
        val pad = paint.textSize * .35f
        val halfW = textWidth / 2 + pad
        val halfH = measured.height / 2f + pad / 2
        // Keep the text on the canvas wherever its anchor is.
        val cx = keep((item.x * size.width).toFloat(), halfW, size.width.toFloat())
        val cy = keep((item.y * size.height).toFloat(), halfH, size.height.toFloat())
        if (item.background) {
            val box = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(178, 0, 0, 0) }
            val r = paint.textSize * .15f
            canvas.drawRoundRect(RectF(cx - halfW, cy - halfH, cx + halfW, cy + halfH), r, r, box)
        }
        canvas.save()
        canvas.translate(cx - maxWidth / 2f, cy - measured.height / 2f)
        measured.draw(canvas)
        canvas.restore()
    }

    private fun keep(center: Float, half: Float, total: Float) =
        if (half * 2 >= total) total / 2 else center.coerceIn(half, total - half)
}
