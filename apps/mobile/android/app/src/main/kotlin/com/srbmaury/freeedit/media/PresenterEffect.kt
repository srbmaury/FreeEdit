package com.srbmaury.freeedit.media

import android.content.Context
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

/**
 * Puts a second video in a part of the picture. It decodes that video itself, so
 * the preview and the export work in the same way and what comes after it, such
 * as hidden areas and zooms, applies to both. [toProject] turns a frame's time
 * into the project's.
 */
@OptIn(UnstableApi::class)
class PresenterEffect(private val plan: PlanPresenter, private val toProject: (Long) -> Long) : GlEffect {
    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram =
        PresenterProgram(context, plan, toProject, useHdr)
}

@OptIn(UnstableApi::class)
private class PresenterProgram(
    private val context: Context,
    private val plan: PlanPresenter,
    private val toProject: (Long) -> Long,
    useHdr: Boolean,
) : BaseGlShaderProgram(useHdr, 1) {
    private val program = GlProgram(SCREEN, FRAGMENT).apply { screen() }
    // Every sampler needs a texture, also while it isn't used.
    private val empty = GlUtil.createTexture(1, 1, false)
    private val noVideo = GlUtil.createExternalTexture()
    private var size = Size(1, 1)
    private var warm = false
    private var video: VideoFrames? = null
    private var person: PersonMask? = null
    private var blurred: Blurred? = null

    override fun configure(inputWidth: Int, inputHeight: Int): Size {
        size = Size(inputWidth, inputHeight)
        blurred?.release()
        blurred = null
        return size
    }

    override fun drawFrame(inputTexId: Int, presentationTimeUs: Long) {
        try {
            val us = toProject(presentationTimeUs) - plan.startUs
            val shown = us >= 0 && us < plan.outUs - plan.inUs
            val video = if (shown) video ?: VideoFrames(context, plan.uri).also { video = it } else video
            if (shown) video!!.show(plan.inUs + us)
            val along = (us.toDouble() / max(1, plan.outUs - plan.inUs)).coerceIn(0.0, 1.0)
            val zoom = plan.zoomFrom + (plan.zoomTo - plan.zoomFrom) * along
            val w = (plan.w * zoom * size.width).toFloat()
            val h = (plan.h * zoom * size.height).toFloat()
            var coverW = 1f
            var coverH = 1f
            if (video != null) {
                val k = max(w / video.width, h / video.height)
                coverW = video.width * k
                coverH = video.height * k
                if (shown && plan.effect != "original") {
                    (person ?: PersonMask(context, external = true).also { person = it })
                        .update(video.texture, video.matrix, us)
                }
                if (shown && plan.effect == "blur") {
                    (blurred ?: Blurred(true, coverW.toInt(), coverH.toInt(), BLUR).also { blurred = it })
                        .update(video.texture, video.matrix)
                }
            }
            program.use()
            program.setSamplerTexIdUniform("uPicture", inputTexId, 0)
            program.setSamplerTexIdUniform("uVideo", video?.texture ?: noVideo, 1)
            program.setSamplerTexIdUniform("uMask", person?.texture ?: empty, 2)
            program.setSamplerTexIdUniform("uBlurred", blurred?.texture ?: empty, 3)
            program.setFloatsUniform("uMatrix", video?.matrix ?: STRAIGHT)
            program.setFloatsUniform("uSize", floatArrayOf(size.width.toFloat(), size.height.toFloat()))
            program.setFloatsUniform("uPlace", floatArrayOf((plan.x + plan.moveX * along).toFloat(), (1 - plan.y - plan.moveY * along).toFloat()))
            program.setFloatsUniform("uBox", floatArrayOf(w, h))
            program.setFloatsUniform("uCover", floatArrayOf(coverW, coverH))
            program.setFloatUniform("uRadius", (plan.radius * min(w, h)).toFloat())
            program.setFloatUniform("uShown", if (shown) 1f else 0f)
            program.setFloatUniform("uEffect", when (plan.effect) { "remove" -> 2f; "blur" -> 1f; else -> 0f })
            val outline = plan.outline
            program.setFloatUniform("uThickness", if (outline == null) 0f else min(w, h) * OUTLINE)
            val color = (outline ?: 0).toInt()
            program.setFloatsUniform(
                "uOutline",
                floatArrayOf((color shr 16 and 255) / 255f, (color shr 8 and 255) / 255f, (color and 255) / 255f),
            )
            if (!warm) {
                // The first video a program reads can come out black, so let that be an empty one.
                warm = true
                program.setSamplerTexIdUniform("uVideo", noVideo, 1)
                program.bindAttributesAndUniforms()
                GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
                program.setSamplerTexIdUniform("uVideo", video?.texture ?: noVideo, 1)
            }
            program.bindAttributesAndUniforms()
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
            GlUtil.checkGlError()
        } catch (e: VideoFrameProcessingException) {
            throw e
        } catch (e: Exception) {
            throw VideoFrameProcessingException(e, presentationTimeUs)
        }
    }

    override fun release() {
        super.release()
        try {
            video?.release()
            person?.release()
            blurred?.release()
            GlUtil.deleteTexture(empty)
            GlUtil.deleteTexture(noVideo)
            program.delete()
        } catch (e: GlUtil.GlException) {
            throw VideoFrameProcessingException(e)
        }
    }

    private companion object {
        /** Shares of the short side, the same on iPhones. */
        const val BLUR = .04f
        const val OUTLINE = .03f

        const val FRAGMENT = """#extension GL_OES_EGL_image_external : require
            precision highp float;
            uniform sampler2D uPicture;
            uniform samplerExternalOES uVideo;
            uniform sampler2D uMask;
            uniform sampler2D uBlurred;
            uniform mat4 uMatrix;
            uniform vec2 uSize;
            uniform vec2 uPlace;
            uniform vec2 uBox;
            uniform vec2 uCover;
            uniform float uRadius;
            uniform float uShown;
            uniform float uEffect;
            uniform float uThickness;
            uniform vec3 uOutline;
            varying highp vec2 vTex;
            void main() {
              vec3 picture = texture2D(uPicture, vTex).rgb;
              vec2 at = (vTex - uPlace) * uSize;
              vec2 q = abs(at) - uBox * 0.5 + uRadius;
              float outside = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - uRadius;
              if (uShown < 0.5 || outside > 1.0) {
                gl_FragColor = vec4(picture, 1.0);
                return;
              }
              // Every pixel is the average of what falls on it, so details don't flicker.
              vec3 video = vec3(0.0);
              for (int i = 0; i < 4; i++) {
                for (int j = 0; j < 4; j++) {
                  vec2 uv = (at + (vec2(float(i), float(j)) - 1.5) * 0.25) / uCover + 0.5;
                  video += texture2D(uVideo, (uMatrix * vec4(clamp(uv, 0.0, 1.0), 0.0, 1.0)).xy).rgb;
                }
              }
              video /= 16.0;
              vec2 middle = clamp(at / uCover + 0.5, 0.0, 1.0);
              float person = texture2D(uMask, vec2(middle.x, 1.0 - middle.y)).r;
              if (uEffect > 1.5) video = mix(picture, video, person);
              else if (uEffect > 0.5) video = mix(texture2D(uBlurred, middle).rgb, video, person);
              if (uThickness > 0.0) video = mix(video, uOutline, clamp(outside + uThickness + 0.5, 0.0, 1.0));
              gl_FragColor = vec4(mix(video, picture, clamp(outside + 0.5, 0.0, 1.0)), 1.0);
            }
        """
    }
}
