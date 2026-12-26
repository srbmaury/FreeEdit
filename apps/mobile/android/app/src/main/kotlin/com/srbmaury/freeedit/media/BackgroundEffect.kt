package com.srbmaury.freeedit.media

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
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

/** Blurs or replaces what is behind people. */
@OptIn(UnstableApi::class)
class BackgroundEffect(private val plan: PlanBackground) : GlEffect {
    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram =
        BackgroundProgram(context, plan, useHdr)
}

/** Fills a canvas with a picture, cutting its edges. */
internal fun Canvas.cover(picture: Bitmap) {
    val k = max(width.toFloat() / picture.width, height.toFloat() / picture.height)
    val w = picture.width * k / 2
    val h = picture.height * k / 2
    val x = width / 2f
    val y = height / 2f
    drawBitmap(picture, null, RectF(x - w, y - h, x + w, y + h), Paint(Paint.FILTER_BITMAP_FLAG))
}

@OptIn(UnstableApi::class)
private class BackgroundProgram(
    private val context: Context,
    private val plan: PlanBackground,
    useHdr: Boolean,
) : BaseGlShaderProgram(useHdr, 1) {
    private val program = GlProgram(SCREEN, FRAGMENT).apply { screen() }
    private val person = PersonMask(context, external = false)
    private var blurred: Blurred? = null
    private var behind = 0

    override fun configure(inputWidth: Int, inputHeight: Int): Size {
        clear()
        try {
            if (plan.mode == "blur") {
                blurred = Blurred(false, inputWidth, inputHeight, plan.blur.toFloat())
            } else {
                val bitmap = Bitmap.createBitmap(inputWidth, inputHeight, Bitmap.Config.ARGB_8888)
                Canvas(bitmap).apply {
                    drawColor(plan.color.toInt())
                    if (plan.mode == "image") cover(Pictures.get(context, plan.uri))
                }
                behind = GlUtil.createTexture(bitmap)
                bitmap.recycle()
            }
        } catch (e: Exception) {
            throw VideoFrameProcessingException(e)
        }
        return Size(inputWidth, inputHeight)
    }

    override fun drawFrame(inputTexId: Int, presentationTimeUs: Long) {
        try {
            person.update(inputTexId, STRAIGHT, presentationTimeUs)
            blurred?.update(inputTexId, STRAIGHT)
            program.use()
            program.setSamplerTexIdUniform("uPicture", inputTexId, 0)
            program.setSamplerTexIdUniform("uBehind", blurred?.texture ?: behind, 1)
            program.setSamplerTexIdUniform("uMask", person.texture, 2)
            // Pictures are stored from the top.
            program.setFloatUniform("uTurned", if (blurred == null) 1f else 0f)
            program.bindAttributesAndUniforms()
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
            GlUtil.checkGlError()
        } catch (e: GlUtil.GlException) {
            throw VideoFrameProcessingException(e, presentationTimeUs)
        }
    }

    private fun clear() {
        blurred?.release()
        blurred = null
        if (behind != 0) GlUtil.deleteTexture(behind)
        behind = 0
    }

    override fun release() {
        super.release()
        try {
            clear()
            person.release()
            program.delete()
        } catch (e: GlUtil.GlException) {
            throw VideoFrameProcessingException(e)
        }
    }

    private companion object {
        const val FRAGMENT = """
            precision highp float;
            uniform sampler2D uPicture;
            uniform sampler2D uBehind;
            uniform sampler2D uMask;
            uniform float uTurned;
            varying highp vec2 vTex;
            void main() {
              vec2 down = vec2(vTex.x, 1.0 - vTex.y);
              vec3 behind = texture2D(uBehind, mix(vTex, down, uTurned)).rgb;
              vec3 picture = texture2D(uPicture, vTex).rgb;
              gl_FragColor = vec4(mix(behind, picture, texture2D(uMask, down).r), 1.0);
            }
        """
    }
}
