package com.srbmaury.freeedit.media

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.fonts.Font
import android.graphics.fonts.FontFamily
import android.graphics.fonts.FontStyle
import android.net.Uri
import android.util.Pair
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
import java.io.File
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

    fun get(context: Context, uri: String): Bitmap = recent[uri] ?: (
        if (uri.startsWith(OWN)) paint(uri.removePrefix(OWN)) else decode(context, Uri.parse(uri))
        ).also { recent.put(uri, it) }

    private const val OWN = "freeedit-asset:"

    /** The app's own backgrounds, the same as in the web editor. */
    private fun paint(name: String): Bitmap {
        val (from, to) = when (name) {
            "studio" -> 0xFFDDE5ED to 0xFF9DAEC2
            "twilight" -> 0xFF29274B to 0xFF9E679D
            "forest" -> 0xFFC2D6C9 to 0xFF43695D
            else -> throw FileNotFoundException(name)
        }
        val bitmap = Bitmap.createBitmap(960, 540, Bitmap.Config.ARGB_8888)
        Canvas(bitmap).drawPaint(Paint().apply {
            isDither = true
            shader = LinearGradient(0f, 0f, 960f, 540f, from.toInt(), to.toInt(), Shader.TileMode.CLAMP)
        })
        return bitmap
    }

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

/** Draws on one bitmap, as large as the canvas unless [area] says otherwise. It is drawn again only when what is visible changes. */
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

    /** The part of the canvas that is drawn, in pixels, and how much larger than it shows. */
    protected open fun area(): kotlin.Pair<RectF, Float> =
        RectF(0f, 0f, size.width.toFloat(), size.height.toFloat()) to 1f

    override fun getBitmap(presentationTimeUs: Long): Bitmap {
        val visible = visible(presentationTimeUs)
        val current = bitmap
        if (current != null && visible == shown) return current
        shown = visible
        // BitmapOverlay re-uploads when it receives a different bitmap.
        val next = if (visible == null) nothing
        else {
            val (area, scale) = area()
            Bitmap.createBitmap(
                max(1, (area.width() * scale).roundToInt()), max(1, (area.height() * scale).roundToInt()),
                Bitmap.Config.ARGB_8888,
            ).also {
                val canvas = Canvas(it)
                canvas.scale(it.width / area.width(), it.height / area.height())
                canvas.translate(-area.left, -area.top)
                paint(canvas, presentationTimeUs)
                straighten(it)
            }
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

    /** Colours the inside of [path], or puts a picture there that is as large as [box]. */
    private fun fill(canvas: Canvas, m: PlanMark, path: Path, box: RectF) {
        m.fill?.let { canvas.drawPath(path, fill(it)) }
        if (m.fillUri.isEmpty() || box.isEmpty) return
        val picture = Pictures.get(context, m.fillUri)
        val k = max(box.width() / picture.width, box.height() / picture.height)
        val shader = BitmapShader(picture, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
        shader.setLocalMatrix(Matrix().apply {
            setScale(k, k)
            postTranslate(box.centerX() - picture.width * k / 2, box.centerY() - picture.height * k / 2)
        })
        // Unlike clipping, this keeps the edges smooth.
        canvas.drawPath(path, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply { this.shader = shader })
    }

    private fun line(stroke: PlanStroke, box: RectF): Path {
        val p = stroke.points
        fun x(i: Int) = box.left + (p[i * 2] * box.width()).toFloat()
        fun y(i: Int) = box.top + (p[i * 2 + 1] * box.height()).toFloat()
        val path = Path()
        path.moveTo(x(0), y(0))
        // A dot needs a little length to be drawn.
        if (p.size == 2) path.lineTo(x(0) + .01f, y(0))
        for (i in 1 until p.size / 2) path.lineTo(x(i), y(i))
        return path
    }

    private fun strokes(canvas: Canvas, m: PlanMark, box: RectF) = m.strokes.forEach { stroke ->
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = stroke.color.toInt()
            style = Paint.Style.STROKE
            strokeWidth = (stroke.width * box.width()).toFloat()
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        canvas.drawPath(line(stroke, box), paint)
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

    /** The part of the canvas that [m] is drawn on, with its line and turned. */
    protected fun around(m: PlanMark): RectF {
        val w = (m.w * size.width).toFloat()
        val h = (m.h * size.height).toFloat()
        val line = max(
            min(size.width, size.height) * .012f * (if (m.kind == "arrow") 6 else 1),
            m.strokes.maxOfOrNull { (it.width * w).toFloat() } ?: 0f,
        )
        val box = RectF(-w / 2, -h / 2, w / 2, h / 2)
        m.strokes.takeIf { m.kind == "drawing" }?.forEach { stroke ->
            for (i in stroke.points.indices step 2) {
                box.union((stroke.points[i] * w).toFloat() - w / 2, (stroke.points[i + 1] * h).toFloat() - h / 2)
            }
        }
        box.inset(-line - 2, -line - 2)
        Matrix().apply { setRotate(m.rotation.toFloat()) }.mapRect(box)
        box.offset((m.x * size.width).toFloat(), (m.y * size.height).toFloat())
        return box
    }

    protected fun draw(canvas: Canvas, m: PlanMark) {
        val spotlight = m.kind == "spotlight"
        if (spotlight || m.opacity >= 1 && m.rotation == 0.0) return shape(canvas, m)
        val saved = canvas.save()
        canvas.rotate(m.rotation.toFloat(), (m.x * size.width).toFloat(), (m.y * size.height).toFloat())
        // Lines that cross don't show through each other.
        if (m.opacity < 1) canvas.saveLayerAlpha(null, (m.opacity * 255).roundToInt())
        shape(canvas, m)
        canvas.restoreToCount(saved)
    }

    private fun shape(canvas: Canvas, m: PlanMark) {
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
            "box" -> {
                fill(canvas, m, Path().apply { addRect(box, Path.Direction.CW) }, box)
                canvas.drawRect(box, line)
            }
            "circle" -> {
                fill(canvas, m, Path().apply { addOval(box, Path.Direction.CW) }, box)
                canvas.drawOval(box, line)
            }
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
                Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb((m.opacity * 255).roundToInt(), 0, 0, 0) },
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
            "drawing" -> {
                val inside = Path()
                m.strokes.filter { it.closed }.forEach { inside.op(line(it, box).apply { close() }, Path.Op.UNION) }
                if (!inside.isEmpty) {
                    val bounds = RectF()
                    @Suppress("DEPRECATION") inside.computeBounds(bounds, true)
                    fill(canvas, m, inside, bounds)
                }
                strokes(canvas, m, box)
            }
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

    private class Placed(val text: StaticLayout, val paint: TextPaint, val box: RectF)

    protected fun around(item: PlanText) = place(item).box.apply { inset(-2f, -2f) }

    private fun place(item: PlanText): Placed {
        val short = min(size.width, size.height)
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = item.color.toInt()
            textSize = (item.size * short).toFloat()
            typeface = Fonts.of(item.font, item.bold)
            if (item.box == "none") setShadowLayer(textSize * .08f, 0f, textSize * .04f, 0xB0000000.toInt())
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
        return Placed(measured, paint, RectF(cx - halfW, cy - halfH, cx + halfW, cy + halfH))
    }

    protected fun draw(canvas: Canvas, item: PlanText) {
        val placed = place(item)
        val box = placed.box
        if (item.box != "none") {
            val behind = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = if (item.box == "light") Color.argb(217, 255, 255, 255) else Color.argb(178, 0, 0, 0)
            }
            val r = placed.paint.textSize * .15f
            canvas.drawRoundRect(box, r, r, behind)
        }
        canvas.save()
        canvas.translate(box.centerX() - placed.text.width / 2f, box.centerY() - placed.text.height / 2f)
        placed.text.draw(canvas)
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

/** The dark around a spotlight, which can only fade. */
@OptIn(UnstableApi::class)
private class FadingLayer(
    context: Context,
    private val mark: PlanMark,
    private val toProject: (Long) -> Long,
) : CanvasLayer(context) {
    override fun visible(us: Long): Any? = mark.takeIf { toProject(us) in it.startUs until it.endUs }

    override fun paint(canvas: Canvas, us: Long) = draw(canvas, mark)

    override fun getOverlaySettings(presentationTimeUs: Long): OverlaySettings =
        StaticOverlaySettings.Builder().setAlphaScale(mark.there(toProject(presentationTimeUs)).toFloat()).build()
}

/** How far a shape has appeared, from 0 to 1. */
private fun PlanMark.there(us: Long) =
    if (easeUs > 0) (min(us - startUs, endUs - us).toDouble() / easeUs).coerceIn(0.0, 1.0) else 1.0

/** How far from the start to the end of something [us] is. */
private fun along(us: Long, startUs: Long, endUs: Long) =
    ((us - startUs).toDouble() / max(1, endUs - startUs)).coerceIn(0.0, 1.0)

/**
 * One text or shape that fades, moves or changes its size. It is drawn once, as
 * large as it gets, and the GPU does the rest.
 */
@OptIn(UnstableApi::class)
private class MovingLayer(
    context: Context,
    private val mark: PlanMark?,
    private val text: PlanText?,
    private val toProject: (Long) -> Long,
) : CanvasLayer(context) {
    private val startUs = mark?.startUs ?: text!!.startUs
    private val endUs = mark?.endUs ?: text!!.endUs
    private val from = mark?.zoomFrom ?: text!!.zoomFrom
    private val to = mark?.zoomTo ?: text!!.zoomTo
    private val moveX = mark?.moveX ?: text!!.moveX
    private val moveY = mark?.moveY ?: text!!.moveY
    private var area = RectF()
    private var scale = 1f

    override fun configure(videoSize: Size) {
        super.configure(videoSize)
        area = if (mark != null) around(mark) else around(text!!)
        scale = min(max(from, to).toFloat(), LARGEST / max(1f, max(area.width(), area.height())))
    }

    override fun area() = area to scale

    override fun visible(us: Long): Any? = (mark ?: text).takeIf { toProject(us) in startUs until endUs }

    override fun paint(canvas: Canvas, us: Long) = if (mark != null) draw(canvas, mark) else draw(canvas, text!!)

    override fun getOverlaySettings(presentationTimeUs: Long): OverlaySettings {
        val us = toProject(presentationTimeUs)
        val along = along(us, startUs, endUs)
        val there = mark?.there(us) ?: 1.0
        val zoom = from + (to - from) * along
        // Things grow around their own middle, also when more is drawn on one side.
        val cx = if (mark != null) mark.x * size.width else area.centerX().toDouble()
        val cy = if (mark != null) mark.y * size.height else area.centerY().toDouble()
        val x = cx + (area.centerX() - cx) * zoom + ((mark?.slideX ?: 0.0) * (1 - there) + moveX * along) * size.width
        val y = cy + (area.centerY() - cy) * zoom + moveY * along * size.height
        return Place(
            alpha = if (mark?.fades == true) there.toFloat() else 1f,
            // The picture goes from -1 to 1 here, with up being positive.
            x = (2 * x / size.width - 1).toFloat(),
            y = (1 - 2 * y / size.height).toFloat(),
            scale = (zoom / scale).toFloat(),
        )
    }

    /** Unlike Media3's own, this can lie outside the picture. */
    private class Place(
        private val alpha: Float,
        private val x: Float,
        private val y: Float,
        private val scale: Float,
    ) : OverlaySettings {
        override fun getAlphaScale() = alpha
        override fun getBackgroundFrameAnchor(): Pair<Float, Float> = Pair.create(x, y)
        override fun getScale(): Pair<Float, Float> = Pair.create(scale, scale)
    }

    private companion object {
        const val LARGEST = 3000f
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
    val (moving, still) = shapes.partition {
        it.fades || it.slideX != 0.0 || it.moveX != 0.0 || it.moveY != 0.0 || it.zoomFrom != 1.0 || it.zoomTo != 1.0
    }
    val (under, over) = moving.partition { it.kind == "spotlight" }
    val (movingTexts, stillTexts) = texts.partition {
        it.moveX != 0.0 || it.moveY != 0.0 || it.zoomFrom != 1.0 || it.zoomTo != 1.0
    }
    val all = under.map { FadingLayer(context, it, toProject) } +
        (if (still.isEmpty()) emptyList() else listOf(StillLayer(context, emptyList(), still, toProject))) +
        over.map { MovingLayer(context, it, null, toProject) } +
        (if (stillTexts.isEmpty()) emptyList() else listOf(StillLayer(context, stillTexts, emptyList(), toProject))) +
        movingTexts.map { MovingLayer(context, null, it, toProject) }
    // A phone can read only so many textures at a time.
    return all.chunked(8).map { OverlayEffect(it) }
}

/**
 * The fonts for texts. Some phones (OPPO's, for one) draw every named system font
 * in their own style, so serif and typewriter come straight from their files.
 */
private object Fonts {
    private val made = mutableMapOf<String, Typeface>()

    @Synchronized
    fun of(font: String, bold: Boolean): Typeface = made.getOrPut("$font $bold") {
        val style = if (bold) Typeface.BOLD else Typeface.NORMAL
        when (font) {
            "serif" -> load(bold, if (bold) "NotoSerif-Bold.ttf" else "NotoSerif-Regular.ttf")
                ?: Typeface.create(Typeface.SERIF, style)
            "mono" -> load(bold, "DroidSansMono.ttf") ?: Typeface.create(Typeface.MONOSPACE, style)
            else -> Typeface.create(Typeface.DEFAULT, style)
        }
    }

    private fun load(bold: Boolean, name: String): Typeface? = try {
        val font = Font.Builder(File("/system/fonts", name)).build()
        val weight = if (bold) FontStyle.FONT_WEIGHT_BOLD else FontStyle.FONT_WEIGHT_NORMAL
        Typeface.CustomFallbackBuilder(FontFamily.Builder(font).build())
            .setStyle(FontStyle(weight, FontStyle.FONT_SLANT_UPRIGHT))
            // Letters and emoji that the file doesn't have.
            .setSystemFallback("sans-serif")
            .build()
    } catch (_: IOException) {
        null
    }
}
