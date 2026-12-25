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
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** Hides areas of the picture. Any failure stops the export instead of leaving them bare. */
@OptIn(UnstableApi::class)
class MaskEffect(private val masks: List<PlanMark>) : GlEffect {
    init {
        require(masks.size <= MAX) { "Too many hidden areas" }
    }

    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram = MaskProgram(masks, useHdr)

    companion object {
        const val MAX = 16
        val KINDS = setOf("blur", "pixels", "black")

        /** Speed changes can move a frame by a few milliseconds, so masks start early and end late. */
        const val MARGIN_US = 20_000L
    }
}

@OptIn(UnstableApi::class)
private class MaskProgram(private val masks: List<PlanMark>, useHdr: Boolean) : BaseGlShaderProgram(useHdr, 1) {
    private val program = GlProgram(VERTEX, FRAGMENT)
    private var size = Size(1, 1)
    private val rects = FloatArray(MaskEffect.MAX * 4)
    private val cells = FloatArray(MaskEffect.MAX * 3)

    init {
        program.setBufferAttribute(
            "aPosition",
            GlUtil.getNormalizedCoordinateBounds(),
            GlUtil.HOMOGENEOUS_COORDINATE_VECTOR_SIZE,
        )
    }

    override fun configure(inputWidth: Int, inputHeight: Int): Size {
        size = Size(inputWidth, inputHeight)
        return size
    }

    override fun drawFrame(inputTexId: Int, presentationTimeUs: Long) {
        try {
            var n = 0
            val w = size.width.toDouble()
            val h = size.height.toDouble()
            for (m in masks) {
                if (presentationTimeUs < m.startUs - MaskEffect.MARGIN_US ||
                    presentationTimeUs >= m.endUs + MaskEffect.MARGIN_US
                ) continue
                // Whole pixels, rounded outwards. The texture's origin is at the bottom.
                val left = floor((m.x - m.w / 2) * w)
                val right = ceil((m.x + m.w / 2) * w)
                val bottom = floor((1 - m.y - m.h / 2) * h)
                val top = ceil((1 - m.y + m.h / 2) * h)
                rects[n * 4] = (left / w).toFloat()
                rects[n * 4 + 1] = (bottom / h).toFloat()
                rects[n * 4 + 2] = (right / w).toFloat()
                rects[n * 4 + 3] = (top / h).toFloat()
                // The short side is split into about twelve cells, as on the web.
                val cell = max(4.0, min(right - left, top - bottom) / if (m.kind == "blur") 6 else 12)
                cells[n * 3] = max(1.0, floor((right - left) / cell)).toFloat()
                cells[n * 3 + 1] = max(1.0, floor((top - bottom) / cell)).toFloat()
                cells[n * 3 + 2] = when (m.kind) {
                    "blur" -> 2f
                    "pixels" -> 1f
                    else -> 0f
                }
                n++
            }
            program.use()
            program.setSamplerTexIdUniform("uTexture", inputTexId, 0)
            program.setIntUniform("uCount", n)
            program.bindAttributesAndUniforms()
            // GlProgram only sets the first value of an array.
            val id = IntArray(1)
            GLES20.glGetIntegerv(GLES20.GL_CURRENT_PROGRAM, id, 0)
            if (n > 0) {
                GLES20.glUniform4fv(GLES20.glGetUniformLocation(id[0], "uRects"), n, rects, 0)
                GLES20.glUniform3fv(GLES20.glGetUniformLocation(id[0], "uCells"), n, cells, 0)
            }
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
            GlUtil.checkGlError()
        } catch (e: GlUtil.GlException) {
            throw VideoFrameProcessingException(e, presentationTimeUs)
        }
    }

    override fun release() {
        super.release()
        try {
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

        /**
         * Pixels show the average of their cell. Blur mixes the averages of the four
         * nearest cells smoothly, which hides as much as large pixels do.
         */
        const val FRAGMENT = """
            precision highp float;
            uniform sampler2D uTexture;
            uniform int uCount;
            uniform vec4 uRects[16];
            uniform vec3 uCells[16];
            varying highp vec2 vTex;

            vec3 cellColor(vec4 rect, vec2 cells, vec2 cell) {
              cell = clamp(cell, vec2(0.0), cells - 1.0);
              vec2 cellSize = (rect.zw - rect.xy) / cells;
              vec3 sum = vec3(0.0);
              for (int i = 0; i < 4; i++) {
                for (int j = 0; j < 4; j++) {
                  vec2 at = (cell + (vec2(float(i), float(j)) + 0.5) / 4.0) * cellSize + rect.xy;
                  sum += texture2D(uTexture, clamp(at, 0.0, 1.0)).rgb;
                }
              }
              return sum / 16.0;
            }

            void main() {
              vec4 color = texture2D(uTexture, vTex);
              for (int i = 0; i < 16; i++) {
                if (i >= uCount) break;
                vec4 rect = uRects[i];
                if (vTex.x < rect.x || vTex.y < rect.y || vTex.x > rect.z || vTex.y > rect.w) continue;
                vec2 cells = uCells[i].xy;
                vec2 at = (vTex - rect.xy) / (rect.zw - rect.xy) * cells;
                if (uCells[i].z < 0.5) {
                  color = vec4(0.0, 0.0, 0.0, 1.0);
                  break;
                } else if (uCells[i].z < 1.5) {
                  color.rgb = cellColor(rect, cells, floor(at));
                } else {
                  vec2 base = floor(at - 0.5);
                  vec2 mixing = smoothstep(0.0, 1.0, at - 0.5 - base);
                  color.rgb = mix(
                    mix(cellColor(rect, cells, base), cellColor(rect, cells, base + vec2(1.0, 0.0)), mixing.x),
                    mix(cellColor(rect, cells, base + vec2(0.0, 1.0)), cellColor(rect, cells, base + 1.0), mixing.x),
                    mixing.y);
                }
              }
              gl_FragColor = color;
            }
        """
    }
}
