package com.srbmaury.freeedit.media

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.opengl.GLES20
import androidx.annotation.OptIn
import androidx.media3.common.VideoFrameProcessingException
import androidx.media3.common.util.GlProgram
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BaseGlShaderProgram
import androidx.media3.effect.GlEffect
import androidx.media3.effect.GlShaderProgram
import kotlin.math.max
import kotlin.math.min

/** Puts the finished picture, with rounded corners and a shadow, on a color or a picture. */
@OptIn(UnstableApi::class)
class BackdropEffect(private val plan: PlanBackdrop) : GlEffect {
    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram =
        BackdropProgram(context, plan, useHdr)
}

@OptIn(UnstableApi::class)
private class BackdropProgram(
    private val context: Context,
    private val plan: PlanBackdrop,
    useHdr: Boolean,
) : BaseGlShaderProgram(useHdr, 1) {
    private val program = GlProgram(VERTEX, FRAGMENT)
    private val size = Size(plan.width.toInt(), plan.height.toInt())
    private val w = (plan.insetW * plan.width).toFloat()
    private val h = (plan.insetH * plan.height).toFloat()
    private val radius = (plan.radius * min(w, h)).toFloat()
    private var behind = 0

    init {
        program.setBufferAttribute(
            "aPosition",
            GlUtil.getNormalizedCoordinateBounds(),
            GlUtil.HOMOGENEOUS_COORDINATE_VECTOR_SIZE,
        )
    }

    override fun configure(inputWidth: Int, inputHeight: Int): Size {
        if (behind == 0) {
            val bitmap = try {
                paint()
            } catch (e: Exception) {
                throw VideoFrameProcessingException(e)
            }
            behind = GlUtil.createTexture(bitmap)
            bitmap.recycle()
        }
        return size
    }

    private fun paint(): Bitmap {
        val bitmap = Bitmap.createBitmap(size.width, size.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawColor(plan.color.toInt())
        if (plan.uri.isNotEmpty()) {
            val picture = Pictures.get(context, plan.uri)
            val k = max(size.width.toFloat() / picture.width, size.height.toFloat() / picture.height)
            val pw = picture.width * k / 2
            val ph = picture.height * k / 2
            val x = size.width / 2f
            val y = size.height / 2f
            canvas.drawBitmap(picture, null, RectF(x - pw, y - ph, x + pw, y + ph), Paint(Paint.FILTER_BITMAP_FLAG))
        }
        val blur = (plan.shadow * min(size.width, size.height)).toFloat()
        if (blur >= 1) {
            val left = (size.width - w) / 2
            val top = (size.height - h) / 2 + blur / 2
            canvas.drawRoundRect(
                RectF(left, top, left + w, top + h), radius, radius,
                Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    color = Color.argb(115, 0, 0, 0)
                    maskFilter = BlurMaskFilter(blur * .87f, BlurMaskFilter.Blur.NORMAL)
                },
            )
        }
        return bitmap
    }

    override fun drawFrame(inputTexId: Int, presentationTimeUs: Long) {
        try {
            program.use()
            program.setSamplerTexIdUniform("uPicture", inputTexId, 0)
            program.setSamplerTexIdUniform("uBehind", behind, 1)
            program.setFloatsUniform("uSize", floatArrayOf(size.width.toFloat(), size.height.toFloat()))
            program.setFloatsUniform("uInset", floatArrayOf(w, h))
            program.setFloatUniform("uRadius", radius)
            program.bindAttributesAndUniforms()
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
            GlUtil.checkGlError()
        } catch (e: GlUtil.GlException) {
            throw VideoFrameProcessingException(e, presentationTimeUs)
        }
    }

    override fun release() {
        super.release()
        try {
            if (behind != 0) GlUtil.deleteTexture(behind)
            program.delete()
        } catch (e: GlUtil.GlException) {
            throw VideoFrameProcessingException(e)
        }
    }

    private companion object {
        const val VERTEX = """
            attribute vec4 aPosition;
            varying highp vec2 vTex;
            void main() {
              gl_Position = aPosition;
              vTex = aPosition.xy * 0.5 + 0.5;
            }
        """

        /** The backdrop's texture is upside down, as bitmaps are. */
        const val FRAGMENT = """
            precision highp float;
            uniform sampler2D uPicture;
            uniform sampler2D uBehind;
            uniform vec2 uSize;
            uniform vec2 uInset;
            uniform float uRadius;
            varying highp vec2 vTex;
            void main() {
              vec4 behind = texture2D(uBehind, vec2(vTex.x, 1.0 - vTex.y));
              vec2 at = (vTex - 0.5) * uSize;
              vec2 q = abs(at) - uInset * 0.5 + uRadius;
              float outside = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - uRadius;
              vec4 picture = texture2D(uPicture, clamp(at / uInset + 0.5, 0.0, 1.0));
              gl_FragColor = vec4(mix(picture.rgb, behind.rgb, clamp(outside + 0.5, 0.0, 1.0)), 1.0);
            }
        """
    }
}
