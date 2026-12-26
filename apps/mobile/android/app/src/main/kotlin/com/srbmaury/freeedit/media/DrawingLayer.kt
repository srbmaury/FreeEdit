package com.srbmaury.freeedit.media

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.net.Uri
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.util.LruCache
import androidx.annotation.OptIn
import androidx.media3.common.Effect
import androidx.media3.common.OverlaySettings
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BitmapOverlay
import androidx.media3.effect.OverlayEffect
import androidx.media3.effect.StaticOverlaySettings
import java.io.FileNotFoundException
import java.io.IOException
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/** Pictures put on videos, upright and no larger than needed. */
object Pictures {
    private const val LARGEST = 2048
    private val recent = LruCache<String, Bitmap>(4)

    fun get(context: Context, uri: String): Bitmap =
        recent[uri] ?: decode(context, Uri.parse(uri)).also { recent.put(uri, it) }

    fun decode(context: Context, uri: Uri): Bitmap = try {
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val k = LARGEST.toDouble() / max(info.size.width, info.size.height)
            if (k < 1) {
                decoder.setTargetSize(
                    max(1, (info.size.width * k).roundToInt()), max(1, (info.size.height * k).roundToInt())
                )
            }
        }
    } catch (e: FileNotFoundException) {
        throw e
    } catch (e: IOException) {
        throw IOException("This picture can’t be opened. Try a PNG or JPEG file.")
    }
}

/** Draws on one canvas-sized bitmap. It is drawn again only when what is visible changes. */
@OptIn(UnstableApi::class)
abstract class CanvasLayer(private val context: Context) : BitmapOverlay() {
    protected var size = Size(1, 1)
        private set
    private var shown: Any? = null
    private var bitmap: Bitmap? = null
    private val nothing by lazy { Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888) }

    override fun configure(videoSize: Size) {
        super.configure(videoSize)
        if (videoSize != size) {
            size = videoSize
            bitmap = null
        }
    }

    /** What [paint] shows then, or null for nothing. */
    protected abstract fun visible(us: Long): Any?

    protected abstract fun paint(canvas: Canvas, us: Long)

    override fun getBitmap(presentationTimeUs: Long): Bitmap {
        val visible = visible(presentationTimeUs)
        val current = bitmap
        if (current != null && visible == shown) return current
        shown = visible
        // BitmapOverlay re-uploads when it receives a different bitmap.
        val next = if (visible == null) nothing
        else Bitmap.createBitmap(size.width, size.height, Bitmap.Config.ARGB_8888).also {
            paint(Canvas(it), presentationTimeUs)
            straighten(it)
        }
        bitmap = next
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

    private fun fill(argb: Long) = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = argb.toInt() }

    private fun strokes(canvas: Canvas, m: PlanMark, box: RectF) = m.strokes.forEach { stroke ->
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = stroke.color.toInt()
            style = Paint.Style.STROKE
            strokeWidth = (stroke.width * box.width()).toFloat()
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        val p = stroke.points
        fun x(i: Int) = box.left + (p[i * 2] * box.width()).toFloat()
        fun y(i: Int) = box.top + (p[i * 2 + 1] * box.height()).toFloat()
        val path = Path()
        path.moveTo(x(0), y(0))
        // A dot needs a little length to be drawn.
        if (p.size == 2) path.lineTo(x(0) + .01f, y(0))
        for (i in 1 until p.size / 2) path.lineTo(x(i), y(i))
        canvas.drawPath(path, paint)
    }

    /** A bubble with as large a text as fits. */
    private fun callout(canvas: Canvas, m: PlanMark, box: RectF) {
        val body = RectF(box.left, box.top, box.right, box.bottom - box.height() * .15f)
        val r = min(body.width(), body.height()) * .2f
        val paint = fill(m.color)
        canvas.drawRoundRect(body, r, r, paint)
        canvas.drawPath(
            Path().apply {
                moveTo(box.left + box.width() * .2f, body.bottom - 1)
                lineTo(box.left + box.width() * .28f, box.bottom)
                lineTo(box.left + box.width() * .38f, body.bottom - 1)
                close()
            },
            paint,
        )
        if (m.text.isBlank()) return
        val width = max(1, (body.width() * .88f).toInt())
        val ink = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = m.ink.toInt()
            typeface = Typeface.DEFAULT_BOLD
            textSize = body.height() * .42f
        }
        fun layout() = StaticLayout.Builder.obtain(m.text, 0, m.text.length, ink, width)
            .setAlignment(Layout.Alignment.ALIGN_CENTER)
            .build()
        val longest = m.text.split(' ', '\n').maxBy { it.length }
        var text = layout()
        while (ink.textSize > 4 && (text.height > body.height() * .86f || ink.measureText(longest) > width)) {
            ink.textSize *= .92f
            text = layout()
        }
        canvas.save()
        canvas.translate(body.centerX() - width / 2f, body.centerY() - text.height / 2f)
        text.draw(canvas)
        canvas.restore()
    }

    protected fun draw(canvas: Canvas, m: PlanMark) {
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
            "click" -> {
                canvas.drawOval(box, Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    color = m.color.toInt()
                    alpha = 46
                })
                canvas.drawOval(box, line)
                canvas.drawCircle(cx, cy, min(w, h) * .08f, fill(m.color))
            }
            "icon" -> {
                val r = min(w, h) / 2
                canvas.drawCircle(cx, cy, r, fill(m.color))
                strokes(canvas, m, RectF(cx - r, cy - r, cx + r, cy + r))
            }
            "drawing" -> strokes(canvas, m, box)
            "image" -> {
                val picture = Pictures.get(context, m.uri)
                val k = min(w / picture.width, h / picture.height)
                val halfW = picture.width * k / 2
                val halfH = picture.height * k / 2
                canvas.drawBitmap(
                    picture, null, RectF(cx - halfW, cy - halfH, cx + halfW, cy + halfH), Paint(Paint.FILTER_BITMAP_FLAG)
                )
            }
            "callout" -> callout(canvas, m, box)
            else -> error("Unknown shape ${m.kind}")
        }
    }

    protected fun draw(canvas: Canvas, item: PlanText) {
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

/** Every text and shape that stays in place, so any number of them needs one GPU texture. */
@OptIn(UnstableApi::class)
private class StillLayer(
    context: Context,
    private val texts: List<PlanText>,
    private val shapes: List<PlanMark>,
    private val toProject: (Long) -> Long,
) : CanvasLayer(context) {
    // Spotlights darken what is around them, so they go under the other shapes.
    private fun shapes(us: Long) =
        shapes.filter { us in it.startUs until it.endUs }.sortedBy { it.kind != "spotlight" }

    private fun texts(us: Long) = texts.filter { us in it.startUs until it.endUs }

    override fun visible(us: Long): Any? {
        val at = toProject(us)
        return (shapes(at) to texts(at)).takeIf { it.first.isNotEmpty() || it.second.isNotEmpty() }
    }

    override fun paint(canvas: Canvas, us: Long) {
        val at = toProject(us)
        shapes(at).forEach { draw(canvas, it) }
        texts(at).forEach { draw(canvas, it) }
    }
}

/** A shape that fades or moves. It is drawn once, and the GPU does the rest. */
@OptIn(UnstableApi::class)
private class MovingLayer(
    context: Context,
    private val mark: PlanMark,
    private val toProject: (Long) -> Long,
) : CanvasLayer(context) {
    override fun visible(us: Long): Any? = mark.takeIf { toProject(us) in it.startUs until it.endUs }

    override fun paint(canvas: Canvas, us: Long) = draw(canvas, mark)

    override fun getOverlaySettings(presentationTimeUs: Long): OverlaySettings {
        val us = toProject(presentationTimeUs).coerceIn(mark.startUs, mark.endUs)
        val there = if (mark.easeUs > 0) min(1.0, min(us - mark.startUs, mark.endUs - us).toDouble() / mark.easeUs) else 1.0
        val along = (us - mark.startUs).toDouble() / max(1, mark.endUs - mark.startUs)
        // The picture goes from -1 to 1 here, with up being positive.
        val x = (2 * (mark.slideX * (1 - there) + mark.moveX * along)).toFloat()
        val y = (-2 * mark.moveY * along).toFloat()
        val nearX = x.coerceIn(-1f, 1f)
        val nearY = y.coerceIn(-1f, 1f)
        return StaticOverlaySettings.Builder()
            .setAlphaScale(if (mark.fades) there.toFloat() else 1f)
            .setBackgroundFrameAnchor(nearX, nearY)
            .setOverlayFrameAnchor((nearX - x).coerceIn(-1f, 1f), (nearY - y).coerceIn(-1f, 1f))
            .build()
    }
}

/** Effects that draw [texts] and [shapes]. [toProject] turns a frame's time into the project's. */
@OptIn(UnstableApi::class)
fun drawings(
    context: Context,
    texts: List<PlanText>,
    shapes: List<PlanMark>,
    toProject: (Long) -> Long,
): List<Effect> {
    val (moving, still) = shapes.partition { it.fades || it.slideX != 0.0 || it.moveX != 0.0 || it.moveY != 0.0 }
    val (under, over) = moving.partition { it.kind == "spotlight" }
    fun layers(marks: List<PlanMark>) = marks.map { MovingLayer(context, it, toProject) }
    val all = layers(under) +
        (if (still.isEmpty()) emptyList() else listOf(StillLayer(context, emptyList(), still, toProject))) +
        layers(over) +
        (if (texts.isEmpty()) emptyList() else listOf(StillLayer(context, texts, emptyList(), toProject)))
    // A phone can read only so many textures at a time.
    return all.chunked(8).map { OverlayEffect(it) }
}
