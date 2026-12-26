package com.srbmaury.freeedit.media

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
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
import androidx.media3.common.OverlaySettings
import androidx.media3.common.SpeedParameters
import androidx.media3.common.VideoCompositorSettings
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.ChannelMixingAudioProcessor
import androidx.media3.common.audio.ChannelMixingMatrix
import androidx.media3.common.audio.DefaultGainProvider
import androidx.media3.common.audio.GainProcessor
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.audio.SpeedProvider
import androidx.media3.common.util.ExperimentalApi
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BitmapOverlay
import androidx.media3.effect.Crop
import androidx.media3.effect.OverlayEffect
import androidx.media3.effect.Presentation
import androidx.media3.effect.RgbMatrix
import androidx.media3.effect.StaticOverlaySettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sin

class ClipEnds(val composition: Composition, val fades: List<Fade>) {
    /** [offsetUs] is where this fade begins in [composition]. */
    class Fade(val startUs: Long, val lengthUs: Long, val offsetUs: Long)

    companion object {
        /** The project's time for a moment in the composition made of [fades]. */
        fun projectTime(fades: List<Fade>): (Long) -> Long = { us ->
            val fade = fades.lastOrNull { us >= it.offsetUs } ?: fades.first()
            fade.startUs + us - fade.offsetUs
        }
    }

    /** Where [composition] should be when the project is at [us]. */
    fun at(us: Long): Long {
        val fade = fades.firstOrNull { us < it.startUs + it.lengthUs } ?: fades.last()
        return fade.offsetUs + (us - fade.startUs).coerceIn(0, fade.lengthUs - 1)
    }
}

/** Turns an edit plan into the one Media3 composition used by both preview and export. */
@OptIn(UnstableApi::class, ExperimentalApi::class)
object PlanBuilder {
    /** With [preview], [FadePreview] shows the clips that are disappearing instead. */
    fun build(
        context: Context,
        plan: EditPlan,
        audioOnly: Boolean = false,
        maxFps: Int? = null,
        preview: Boolean = false,
    ): Composition {
        require(plan.clips.isNotEmpty()) { "Nothing to play" }
        val video = plan.hasVideo && !audioOnly
        val tracks = buildSet {
            if (video) add(C.TRACK_TYPE_VIDEO)
            if (plan.hasAudio || !video) add(C.TRACK_TYPE_AUDIO)
        }
        val sequences = if (plan.crossfades) {
            crossfaded(context, plan, video, C.TRACK_TYPE_AUDIO in tracks, maxFps, preview)
        } else {
            var start = 0L
            listOf(
                EditedMediaItemSequence.Builder(tracks)
                    .addItems(plan.clips.map { clip ->
                        item(context, clip, plan, video, C.TRACK_TYPE_AUDIO in tracks, maxFps, startUs = start)
                            .also { start += clip.lengthUs }
                    })
                    .build()
            )
        }
        val spoken = if (C.TRACK_TYPE_AUDIO in tracks) narrations(plan) else emptyList()
        val overlays = if (video) overlays(plan.texts, plan.marks, plan.zooms) else emptyList()
        return Composition.Builder(sequences + spoken)
            .setEffects(Effects(emptyList(), overlays))
            .apply {
                if (video) setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
                if (video && plan.crossfades && !preview) setVideoCompositorSettings(Blend(plan.clips))
            }
            .build()
    }

    val EditPlan.crossfades get() = clips.any { it.fadeUs > 0 }

    /**
     * Picture: the first track never stops, and the second only holds the end of
     * each clip that is fading out. Sound: whole clips alternate between two
     * tracks, so nothing is cut where a fade begins.
     */
    private fun crossfaded(
        context: Context,
        plan: EditPlan,
        video: Boolean,
        audio: Boolean,
        maxFps: Int?,
        preview: Boolean,
    ): List<EditedMediaItemSequence> {
        val result = mutableListOf<EditedMediaItemSequence>()
        val clips = plan.clips
        fun fadeOut(i: Int) = clips.getOrNull(i + 1)?.fadeUs ?: 0L
        if (video) {
            val main = Track(C.TRACK_TYPE_VIDEO)
            val tails = Track(C.TRACK_TYPE_VIDEO)
            var start = 0L
            clips.forEachIndexed { i, clip ->
                val end = start + clip.lengthUs - fadeOut(i)
                val split = clip.outUs - (fadeOut(i) * clip.speed).roundToLong()
                main.add(item(context, clip.copy(outUs = split), plan, true, false, maxFps), start, end)
                if (fadeOut(i) > 0) {
                    tails.add(item(context, clip.copy(inUs = split), plan, true, false, maxFps), end, end + fadeOut(i))
                }
                start = end
            }
            result += main.build(start)
            if (!preview) result += tails.build(start)
        }
        if (audio) {
            val tracks = List(2) { Track(C.TRACK_TYPE_AUDIO) }
            var start = 0L
            var on = 0
            clips.forEachIndexed { i, clip ->
                if (clip.fadeUs > 0) on = 1 - on
                val end = start + clip.lengthUs
                if (clip.hasAudio) {
                    tracks[on].add(item(context, clip, plan, false, true, maxFps, fadeOut(i), start), start, end)
                }
                start = end - fadeOut(i)
            }
            tracks.filter { it.used }.forEach { result += it.build(start) }
        }
        return result
    }

    /**
     * Hidden areas first, so shapes and text stay readable on top of them. Zooming
     * comes after both, so what is hidden stays hidden and shapes stay in place.
     */
    private fun overlays(
        texts: List<PlanText>,
        marks: List<PlanMark>,
        zooms: List<PlanZoom>,
        toProject: (Long) -> Long = { it },
    ): List<Effect> = buildList {
        val (hidden, shapes) = marks.partition { it.kind in MaskEffect.KINDS }
        if (hidden.isNotEmpty()) add(MaskEffect(hidden))
        if (zooms.isNotEmpty()) {
            if (shapes.isNotEmpty()) add(OverlayEffect(listOf(DrawingLayer(emptyList(), shapes))))
            add(ZoomEffect(zooms, toProject))
            if (texts.isNotEmpty()) add(OverlayEffect(listOf(DrawingLayer(texts, emptyList()))))
        } else if (texts.isNotEmpty() || shapes.isNotEmpty()) add(OverlayEffect(listOf(DrawingLayer(texts, shapes))))
    }

    /** Narration that overlaps needs a track each. */
    private fun narrations(plan: EditPlan): List<EditedMediaItemSequence> {
        val total = plan.clips.sumOf { it.lengthUs - it.fadeUs }
        val lanes = mutableListOf<Track>()
        plan.narrations.sortedBy { it.startUs }.forEach { n ->
            val lane = lanes.firstOrNull { it.at <= n.startUs }
                ?: Track(C.TRACK_TYPE_AUDIO).also { lanes += it }
            val media = MediaItem.Builder()
                .setUri(Uri.parse(n.uri))
                .setClippingConfiguration(
                    MediaItem.ClippingConfiguration.Builder().setEndPositionUs(n.durationUs).build()
                )
                .build()
            val sound = buildList<AudioProcessor> {
                if (n.volume != 1.0) add(gain(n.volume.toFloat()))
                // Cut off by the end of the project.
                if (n.durationUs < n.sourceDurationUs) {
                    add(GainProcessor(fades(0, min(50_000, n.durationUs), n.durationUs)))
                }
                ends(plan, n.startUs, n.durationUs)?.let(::add)
            }
            lane.add(
                EditedMediaItem.Builder(media)
                    .setDurationUs(n.sourceDurationUs)
                    .setRemoveVideo(true)
                    .setEffects(Effects(sound, emptyList()))
                    .build(),
                n.startUs,
                n.startUs + n.durationUs,
            )
        }
        return lanes.map { it.build(total) }
    }

    /** The end of every clip that fades into the next one, one after another. */
    fun clipEnds(context: Context, plan: EditPlan): ClipEnds? {
        if (!plan.hasVideo || !plan.crossfades) return null
        val fades = mutableListOf<ClipEnds.Fade>()
        val items = mutableListOf<EditedMediaItem>()
        val texts = mutableListOf<PlanText>()
        val marks = mutableListOf<PlanMark>()
        var end = 0L
        var offset = 0L
        plan.clips.forEachIndexed { i, clip ->
            end += clip.lengthUs - clip.fadeUs
            val fade = plan.clips.getOrNull(i + 1)?.fadeUs ?: 0L
            if (fade == 0L) return@forEachIndexed
            val start = end - fade
            val split = clip.outUs - (fade * clip.speed).roundToLong()
            items += item(context, clip.copy(inUs = split), plan, true, false, null)
            plan.texts.filter { it.startUs < end && it.endUs > start }.mapTo(texts) {
                it.copy(
                    startUs = maxOf(it.startUs, start) - start + offset,
                    endUs = minOf(it.endUs, end) - start + offset,
                )
            }
            // Masks cover the whole fade even if they only touch part of it.
            plan.marks.filter { it.startUs < end + MaskEffect.MARGIN_US && it.endUs > start - MaskEffect.MARGIN_US }
                .mapTo(marks) {
                    val hides = it.kind in MaskEffect.KINDS
                    it.copy(
                        startUs = (if (hides) start else maxOf(it.startUs, start)) - start + offset,
                        endUs = (if (hides) end else minOf(it.endUs, end)) - start + offset,
                    )
                }
            fades += ClipEnds.Fade(start, fade, offset)
            offset += fade
        }
        val sequence = EditedMediaItemSequence.Builder(setOf(C.TRACK_TYPE_VIDEO)).addItems(items).build()
        val composition = Composition.Builder(sequence)
            .setEffects(Effects(emptyList(), overlays(texts, marks, plan.zooms, ClipEnds.projectTime(fades))))
            .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
            .build()
        return ClipEnds(composition, fades)
    }

    private val PlanClip.lengthUs get() = ((outUs - inUs) / speed).roundToLong()

    /** A sequence that fills the time between its items. */
    private class Track(type: Int) {
        private val sequence = EditedMediaItemSequence.Builder(setOf(type))
        var at = 0L
            private set
        var used = false
            private set

        fun add(item: EditedMediaItem, start: Long, end: Long) {
            if (start > at) sequence.addGap(start - at)
            sequence.addItem(item)
            at = end
            used = true
        }

        fun build(until: Long): EditedMediaItemSequence {
            if (until > at) sequence.addGap(until - at)
            return sequence.build()
        }
    }

    /** Lets the end of a clip fade away over the start of the next one. */
    private class Blend(clips: List<PlanClip>) : VideoCompositorSettings {
        private val fades = buildList {
            var start = 0L
            clips.forEach { clip ->
                start -= clip.fadeUs
                if (clip.fadeUs > 0) add(start to clip.fadeUs)
                start += clip.lengthUs
            }
        }

        override fun getOutputSize(inputSizes: List<Size>) = inputSizes.first()

        override fun getOverlaySettings(inputId: Int, presentationTimeUs: Long): OverlaySettings {
            val fade = fades.lastOrNull { presentationTimeUs >= it.first }
            val appeared = if (fade == null) 1f
            else ((presentationTimeUs - fade.first).toFloat() / fade.second).coerceIn(0f, 1f)
            // The first input is drawn on top of the second.
            return StaticOverlaySettings.Builder().setAlphaScale(if (inputId == 0) appeared else 1f).build()
        }
    }

    private fun item(
        context: Context,
        clip: PlanClip,
        plan: EditPlan,
        video: Boolean,
        audio: Boolean,
        maxFps: Int?,
        fadeOutUs: Long = 0,
        startUs: Long = 0,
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
            if (audio && plan.levelSpeech) add(LevelProcessor())
            if (audio && clip.volume != 1.0) add(gain(clip.volume.toFloat()))
            if (audio && plan.crossfades && clip.fadeUs + fadeOutUs > 0) {
                add(GainProcessor(fades(clip.fadeUs, fadeOutUs, clip.lengthUs)))
            }
            if (audio) ends(plan, startUs, clip.lengthUs)?.let(::add)
        }
        val picture = buildList<Effect> {
            if (video) {
                if (clip.cropX > 0 || clip.cropY > 0 || clip.cropW < 1 || clip.cropH < 1) {
                    add(
                        Crop(
                            (2 * clip.cropX - 1).toFloat(),
                            (2 * (clip.cropX + clip.cropW) - 1).coerceAtMost(1.0).toFloat(),
                            (1 - 2 * (clip.cropY + clip.cropH)).coerceAtLeast(-1.0).toFloat(),
                            (1 - 2 * clip.cropY).toFloat(),
                        )
                    )
                }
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

    /** Fades the start and end of the project, for sound that plays from [startUs]. */
    private fun ends(plan: EditPlan, startUs: Long, lengthUs: Long): AudioProcessor? {
        val total = plan.clips.sumOf { it.lengthUs - it.fadeUs }
        val fadesIn = startUs < plan.fadeInUs
        val fadesOut = startUs + lengthUs > total - plan.fadeOutUs
        if (!fadesIn && !fadesOut) return null
        return GainProcessor(object : GainProcessor.GainProvider {
            override fun getGainFactorAtSamplePosition(samplePosition: Long, sampleRate: Int): Float {
                val us = startUs + samplePosition * 1_000_000.0 / sampleRate
                val appeared = if (fadesIn) us / plan.fadeInUs else 1.0
                val left = if (fadesOut) (total - us) / plan.fadeOutUs else 1.0
                return minOf(appeared, left, 1.0).coerceAtLeast(0.0).toFloat()
            }

            override fun isUnityUntil(samplePosition: Long, sampleRate: Int): Long {
                if (getGainFactorAtSamplePosition(samplePosition, sampleRate) != 1f) return C.TIME_UNSET
                if (!fadesOut) return C.TIME_END_OF_SOURCE
                val until = (total - plan.fadeOutUs - startUs) * sampleRate / 1_000_000
                return maxOf(until, samplePosition + 1)
            }
        })
    }

    private fun fades(inUs: Long, outUs: Long, lengthUs: Long) = DefaultGainProvider.Builder(1f).apply {
        if (inUs > 0) addFadeAt(0, inUs, DefaultGainProvider.FADE_IN_LINEAR)
        if (outUs > 0) addFadeAt(lengthUs - outUs, outUs, DefaultGainProvider.FADE_OUT_LINEAR)
    }.build()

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
 * Draws every visible shape and text on one canvas-sized bitmap, so any number of them
 * needs a single GPU texture. It is redrawn only when the visible set changes.
 */
@OptIn(UnstableApi::class)
private class DrawingLayer(private val texts: List<PlanText>, private val shapes: List<PlanMark>) : BitmapOverlay() {
    private var size = Size(1, 1)
    private var shown: Pair<List<PlanMark>, List<PlanText>>? = null
    private var bitmap: Bitmap? = null

    override fun configure(videoSize: Size) {
        super.configure(videoSize)
        if (videoSize != size) {
            size = videoSize
            shown = null
        }
    }

    override fun getBitmap(presentationTimeUs: Long): Bitmap {
        fun now(startUs: Long, endUs: Long) = presentationTimeUs in startUs until endUs
        val visible = shapes.filter { now(it.startUs, it.endUs) } to texts.filter { now(it.startUs, it.endUs) }
        val current = bitmap
        if (current != null && visible == shown) return current
        // BitmapOverlay re-uploads when it receives a different bitmap.
        val next = Bitmap.createBitmap(size.width, size.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(next)
        // Spotlights darken what is around them, so they go under the other shapes.
        visible.first.sortedBy { it.kind != "spotlight" }.forEach { draw(canvas, it) }
        visible.second.forEach { draw(canvas, it) }
        if (visible.first.isNotEmpty() || visible.second.isNotEmpty()) straighten(next)
        bitmap = next
        shown = visible
        return next
    }

    /**
     * Android multiplies colours by their opacity, and Media3 does it again when
     * blending. Undoing the first keeps see-through colours from going dark.
     */
    private fun straighten(bitmap: Bitmap) {
        val rows = min(64, bitmap.height)
        val pixels = IntArray(bitmap.width * rows)
        for (y in 0 until bitmap.height step rows) {
            val count = min(rows, bitmap.height - y)
            bitmap.isPremultiplied = true
            bitmap.getPixels(pixels, 0, bitmap.width, 0, y, bitmap.width, count)
            bitmap.isPremultiplied = false
            bitmap.setPixels(pixels, 0, bitmap.width, 0, y, bitmap.width, count)
        }
    }

    private fun draw(canvas: Canvas, m: PlanMark) {
        val w = (m.w * size.width).toFloat()
        val h = (m.h * size.height).toFloat()
        val cx = (m.x * size.width).toFloat()
        val cy = (m.y * size.height).toFloat()
        val box = RectF(cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2)
        val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = m.color.toInt()
            style = Paint.Style.STROKE
            strokeWidth = min(size.width, size.height) * .012f
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        when (m.kind) {
            "box" -> canvas.drawRect(box, line)
            "circle" -> canvas.drawOval(box, line)
            "highlight" -> canvas.drawRect(box, Paint().apply {
                color = m.color.toInt()
                alpha = 90
            })
            "spotlight" -> canvas.drawPath(
                Path().apply {
                    fillType = Path.FillType.EVEN_ODD
                    addRect(0f, 0f, size.width.toFloat(), size.height.toFloat(), Path.Direction.CW)
                    addOval(box, Path.Direction.CW)
                },
                Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(140, 0, 0, 0) },
            )
            "arrow" -> {
                val sx = if (m.left) -1 else 1
                val sy = if (m.down) 1 else -1
                val tipX = cx + sx * w / 2
                val tipY = cy + sy * h / 2
                val tailX = cx - sx * w / 2
                val tailY = cy - sy * h / 2
                val length = hypot(tipX - tailX, tipY - tailY)
                val head = min(length * .4f, line.strokeWidth * 5)
                val angle = atan2(tipY - tailY, tipX - tailX)
                val path = Path().apply {
                    moveTo(tailX, tailY)
                    lineTo(tipX, tipY)
                    for (side in listOf(-1, 1)) {
                        moveTo(tipX, tipY)
                        lineTo(tipX - head * cos(angle + side * .55f), tipY - head * sin(angle + side * .55f))
                    }
                }
                canvas.drawPath(path, line)
            }
            else -> error("Unknown shape ${m.kind}")
        }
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
