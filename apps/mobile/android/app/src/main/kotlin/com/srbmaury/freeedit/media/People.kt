package com.srbmaury.freeedit.media

import android.content.Context
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.opengl.Matrix
import androidx.annotation.OptIn
import androidx.media3.common.util.GlProgram
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.UnstableApi
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Finds people in pictures. Run by person.cpp. */
object PersonModel {
    const val SIDE = 256
    private var ready = false

    @Synchronized
    fun prepare(context: Context) {
        if (ready) return
        System.loadLibrary("freeedit")
        check(load(context.assets.open("person.bin").use { it.readBytes() })) { "Person model" }
        ready = true
    }

    private external fun load(data: ByteArray): Boolean
    external fun create(): Long
    external fun free(handle: Long)
    external fun find(handle: Long, rgba: ByteBuffer, mask: ByteBuffer, fresh: Boolean)
}

/** A texture that can be drawn on. */
@OptIn(UnstableApi::class)
internal class Target(val width: Int, val height: Int) {
    val texture = GlUtil.createTexture(width, height, false)
    private val frame = GlUtil.createFboForTexture(texture)

    fun <T> draw(action: () -> T): T {
        val before = IntArray(5)
        GLES20.glGetIntegerv(GLES20.GL_FRAMEBUFFER_BINDING, before, 0)
        GLES20.glGetIntegerv(GLES20.GL_VIEWPORT, before, 1)
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, frame)
        GLES20.glViewport(0, 0, width, height)
        try {
            return action()
        } finally {
            GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, before[0])
            GLES20.glViewport(before[1], before[2], before[3], before[4])
        }
    }

    fun release() {
        GlUtil.deleteFbo(frame)
        GlUtil.deleteTexture(texture)
    }
}

/** Draws a picture smaller, averaging what falls on each pixel. */
@OptIn(UnstableApi::class)
internal class Shrink(private val external: Boolean) {
    private val program = GlProgram(
        SCREEN,
        (if (external) "#extension GL_OES_EGL_image_external : require\n" else "") + """
            precision highp float;
            uniform ${if (external) "samplerExternalOES" else "sampler2D"} uPicture;
            uniform mat4 uMatrix;
            uniform vec2 uPixel;
            varying highp vec2 vTex;
            void main() {
              vec3 sum = vec3(0.0);
              for (int i = 0; i < 4; i++) {
                for (int j = 0; j < 4; j++) {
                  vec2 at = vTex + (vec2(float(i), float(j)) - 1.5) * 0.25 * uPixel;
                  sum += texture2D(uPicture, (uMatrix * vec4(clamp(at, 0.0, 1.0), 0.0, 1.0)).xy).rgb;
                }
              }
              gl_FragColor = vec4(sum / 16.0, 1.0);
            }
        """,
    ).apply { screen() }

    /** [matrix] turns places in the picture, counted from the bottom left, into the texture's. */
    fun draw(texture: Int, matrix: FloatArray, to: Target) = to.draw { drawHere(texture, matrix, to.width, to.height) }

    fun drawHere(texture: Int, matrix: FloatArray, width: Int, height: Int) {
        program.use()
        program.setSamplerTexIdUniform("uPicture", texture, 0)
        program.setFloatsUniform("uMatrix", matrix)
        program.setFloatsUniform("uPixel", floatArrayOf(1f / width, 1f / height))
        program.bindAttributesAndUniforms()
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GlUtil.checkGlError()
    }

    fun release() = program.delete()
}

/** Tells people from what is behind them, for one video. */
@OptIn(UnstableApi::class)
internal class PersonMask(context: Context, external: Boolean) {
    private val shrink = Shrink(external)
    private val small = Target(PersonModel.SIDE, PersonModel.SIDE)
    private val pixels = buffer(4)
    private val found = buffer(1)
    private var handle = 0L
    private var lastUs = 0L

    /** Counted from the top, unlike other textures. */
    val texture: Int

    init {
        PersonModel.prepare(context)
        handle = PersonModel.create()
        val id = IntArray(1)
        GLES20.glGenTextures(1, id, 0)
        texture = id[0]
        GlUtil.bindTexture(GLES20.GL_TEXTURE_2D, texture, GLES20.GL_LINEAR)
    }

    fun update(picture: Int, matrix: FloatArray, us: Long) {
        // The model reads from the top.
        val turned = FloatArray(16)
        Matrix.multiplyMM(turned, 0, matrix, 0, UPSIDE_DOWN, 0)
        small.draw {
            shrink.drawHere(picture, turned, small.width, small.height)
            GLES20.glPixelStorei(GLES20.GL_PACK_ALIGNMENT, 1)
            GLES20.glReadPixels(0, 0, small.width, small.height, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, pixels)
        }
        PersonModel.find(handle, pixels, found, us <= lastUs || us - lastUs > 200_000)
        lastUs = us
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture)
        GLES20.glPixelStorei(GLES20.GL_UNPACK_ALIGNMENT, 1)
        GLES20.glTexImage2D(
            GLES20.GL_TEXTURE_2D, 0, GLES20.GL_LUMINANCE, PersonModel.SIDE, PersonModel.SIDE, 0,
            GLES20.GL_LUMINANCE, GLES20.GL_UNSIGNED_BYTE, found,
        )
        GLES20.glPixelStorei(GLES20.GL_UNPACK_ALIGNMENT, 4)
        GlUtil.checkGlError()
    }

    fun release() {
        if (handle != 0L) PersonModel.free(handle)
        handle = 0
        GlUtil.deleteTexture(texture)
        small.release()
        shrink.release()
    }

    private fun buffer(channels: Int) =
        ByteBuffer.allocateDirect(PersonModel.SIDE * PersonModel.SIDE * channels).order(ByteOrder.nativeOrder())

    private companion object {
        val UPSIDE_DOWN = floatArrayOf(1f, 0f, 0f, 0f, 0f, -1f, 0f, 0f, 0f, 0f, 1f, 0f, 0f, 1f, 0f, 1f)
    }
}

/** Blurs a picture of [width] by [height] by a [share] of its short side. */
@OptIn(UnstableApi::class)
internal class Blurred(external: Boolean, width: Int, height: Int, share: Float) {
    private val shrink = Shrink(external)
    // Small enough for a blur of a few pixels to do.
    private val scale = min(1f, SIGMA / (share * min(width, height)))
    private val w = max(2, (width * scale).roundToInt())
    private val h = max(2, (height * scale).roundToInt())
    private val first = Target(w, h)
    private val second = Target(w, h)
    private val sigma = share * min(w, h)
    private val program = GlProgram(
        SCREEN,
        """
            precision highp float;
            uniform sampler2D uPicture;
            uniform vec2 uStep;
            uniform float uSigma;
            varying highp vec2 vTex;
            void main() {
              vec3 sum = vec3(0.0);
              float total = 0.0;
              for (int i = -10; i <= 10; i++) {
                float at = float(i);
                float weight = exp(-at * at / (2.0 * uSigma * uSigma));
                sum += texture2D(uPicture, vTex + at * uStep).rgb * weight;
                total += weight;
              }
              gl_FragColor = vec4(sum / total, 1.0);
            }
        """,
    ).apply { screen() }

    val texture get() = first.texture

    fun update(picture: Int, matrix: FloatArray) {
        shrink.draw(picture, matrix, first)
        pass(first, second, 1f / w, 0f)
        pass(second, first, 0f, 1f / h)
    }

    private fun pass(from: Target, to: Target, x: Float, y: Float) = to.draw {
        program.use()
        program.setSamplerTexIdUniform("uPicture", from.texture, 0)
        program.setFloatsUniform("uStep", floatArrayOf(x, y))
        program.setFloatUniform("uSigma", max(sigma, .3f))
        program.bindAttributesAndUniforms()
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GlUtil.checkGlError()
    }

    fun release() {
        first.release()
        second.release()
        shrink.release()
        program.delete()
    }

    private companion object {
        const val SIGMA = 4f
    }
}

internal val STRAIGHT = FloatArray(16).also { Matrix.setIdentityM(it, 0) }

internal const val SCREEN = """
    attribute vec4 aPosition;
    varying highp vec2 vTex;
    void main() {
      gl_Position = aPosition;
      vTex = aPosition.xy * 0.5 + 0.5;
    }
"""

@OptIn(UnstableApi::class)
internal fun GlProgram.screen() = setBufferAttribute(
    "aPosition",
    GlUtil.getNormalizedCoordinateBounds(),
    GlUtil.HOMOGENEOUS_COORDINATE_VECTOR_SIZE,
)

internal const val VIDEO_TEXTURE = GLES11Ext.GL_TEXTURE_EXTERNAL_OES
