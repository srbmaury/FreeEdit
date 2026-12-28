package com.srbmaury.freeedit.media

import android.content.Context
import android.net.Uri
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
import androidx.media3.effect.Crop
import androidx.media3.effect.Presentation
import androidx.media3.effect.RgbMatrix
import androidx.media3.effect.StaticOverlaySettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import kotlin.math.min
import kotlin.math.roundToLong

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
        listener: AudioProcessor? = null,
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
        val spoken = if (C.TRACK_TYPE_AUDIO in tracks) narrations(plan) + listOfNotNull(presenterSound(plan)) else emptyList()
        val overlays = if (video) overlays(context, plan, plan.marks.filter { it.kind in MaskEffect.KINDS }) else emptyList()
        return Composition.Builder(sequences + spoken)
            .setEffects(Effects(listOfNotNull(listener), overlays))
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
     * What the picture is made of, then hidden areas, so shapes and text stay readable on top of them. Zooming
     * comes after both, so what is hidden stays hidden and shapes stay in place.
     * [hidden] has the times of the frames; the rest has the project's.
     */
    private fun overlays(
        context: Context,
        plan: EditPlan,
        hidden: List<PlanMark>,
        toProject: (Long) -> Long = { it },
    ): List<Effect> = buildList {
        val shapes = plan.marks.filter { it.kind !in MaskEffect.KINDS }
        plan.background?.let { add(BackgroundEffect(it)) }
        plan.presenter?.let { add(PresenterEffect(it, toProject)) }
        if (hidden.isNotEmpty()) add(MaskEffect(hidden))
        if (plan.zooms.isEmpty()) {
            addAll(drawings(context, plan.texts, shapes, toProject))
        } else {
            addAll(drawings(context, emptyList(), shapes, toProject))
            add(ZoomEffect(plan.zooms, toProject))
            addAll(drawings(context, plan.texts, emptyList(), toProject))
        }
        plan.backdrop?.let { add(BackdropEffect(it)) }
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

    private fun presenterSound(plan: EditPlan): EditedMediaItemSequence? {
        val p = plan.presenter ?: return null
        if (!p.hasAudio) return null
        val media = MediaItem.Builder()
            .setUri(Uri.parse(p.uri))
            .setClippingConfiguration(
                MediaItem.ClippingConfiguration.Builder().setStartPositionUs(p.inUs).setEndPositionUs(p.outUs).build()
            )
            .build()
        val length = p.outUs - p.inUs
        val sound = buildList<AudioProcessor> {
            if (p.volume != 1.0) add(gain(p.volume.toFloat()))
            ends(plan, p.startUs, length)?.let(::add)
        }
        return Track(C.TRACK_TYPE_AUDIO).apply {
            add(
                EditedMediaItem.Builder(media)
                    .setDurationUs(p.sourceDurationUs)
                    .setRemoveVideo(true)
                    .setEffects(Effects(sound, emptyList()))
                    .build(),
                p.startUs,
                p.startUs + length,
            )
        }.build(plan.clips.sumOf { it.lengthUs - it.fadeUs })
    }

    /** The end of every clip that fades into the next one, one after another. */
    fun clipEnds(context: Context, plan: EditPlan): ClipEnds? {
        if (!plan.hasVideo || !plan.crossfades) return null
        val fades = mutableListOf<ClipEnds.Fade>()
        val items = mutableListOf<EditedMediaItem>()
        val hidden = mutableListOf<PlanMark>()
        var end = 0L
        var offset = 0L
        plan.clips.forEachIndexed { i, clip ->
            end += clip.lengthUs - clip.fadeUs
            val fade = plan.clips.getOrNull(i + 1)?.fadeUs ?: 0L
            if (fade == 0L) return@forEachIndexed
            val start = end - fade
            val split = clip.outUs - (fade * clip.speed).roundToLong()
            items += item(context, clip.copy(inUs = split), plan, true, false, null)
            // Masks cover the whole fade even if they only touch part of it.
            plan.marks.filter {
                it.kind in MaskEffect.KINDS &&
                    it.startUs < end + MaskEffect.MARGIN_US && it.endUs > start - MaskEffect.MARGIN_US
            }.mapTo(hidden) { it.copy(startUs = offset, endUs = offset + fade) }
            fades += ClipEnds.Fade(start, fade, offset)
            offset += fade
        }
        val sequence = EditedMediaItemSequence.Builder(setOf(C.TRACK_TYPE_VIDEO)).addItems(items).build()
        val composition = Composition.Builder(sequence)
            .setEffects(Effects(emptyList(), overlays(context, plan, hidden, ClipEnds.projectTime(fades))))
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
            if (audio && clip.envelope.isNotEmpty()) add(GainProcessor(Envelope(clip.envelope)))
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

    /** Follows [points], which hold a time and a volume in turn. */
    private class Envelope(private val points: DoubleArray) : GainProcessor.GainProvider {
        private var near = 0

        override fun getGainFactorAtSamplePosition(samplePosition: Long, sampleRate: Int): Float {
            val us = samplePosition * 1_000_000.0 / sampleRate
            val last = points.size / 2 - 1
            if (us < points[near * 2]) near = 0
            while (near < last && us >= points[near * 2 + 2]) near++
            val from = points[near * 2 + 1]
            if (near == last) return from.toFloat()
            val length = points[near * 2 + 2] - points[near * 2]
            val to = points[near * 2 + 3]
            return (from + (to - from) * (us - points[near * 2]) / length).toFloat()
        }

        override fun isUnityUntil(samplePosition: Long, sampleRate: Int): Long {
            if (getGainFactorAtSamplePosition(samplePosition, sampleRate) != 1f) return C.TIME_UNSET
            // Until the next point, if the volume stays the same up to there.
            val last = near == points.size / 2 - 1
            if (last) return C.TIME_END_OF_SOURCE
            val until = (points[near * 2 + 2] * sampleRate / 1_000_000).toLong()
            return if (points[near * 2 + 3] == 1.0) maxOf(until, samplePosition + 1) else samplePosition + 1
        }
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
