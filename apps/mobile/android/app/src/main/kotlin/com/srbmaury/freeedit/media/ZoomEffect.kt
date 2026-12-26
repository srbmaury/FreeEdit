package com.srbmaury.freeedit.media

import android.graphics.Matrix
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.MatrixTransformation

/** Moves closer to a part of the picture. [toProject] turns a frame's time into the project's. */
@OptIn(UnstableApi::class)
class ZoomEffect(private val zooms: List<PlanZoom>, private val toProject: (Long) -> Long) : MatrixTransformation {
    override fun getMatrix(presentationTimeUs: Long): Matrix {
        val matrix = Matrix()
        val us = toProject(presentationTimeUs)
        val zoom = zooms.firstOrNull { us >= it.startUs && us < it.endUs } ?: return matrix
        val scale = 1 + (zoom.scale - 1) * zoom.amount(us)
        val half = .5 / scale
        val x = zoom.x.coerceIn(half, 1 - half)
        val y = zoom.y.coerceIn(half, 1 - half)
        // The picture goes from -1 to 1 here, with up being positive.
        matrix.postTranslate((1 - 2 * x).toFloat(), (2 * y - 1).toFloat())
        matrix.postScale(scale.toFloat(), scale.toFloat())
        return matrix
    }

    private fun PlanZoom.amount(us: Long): Double {
        val entering = if (easeInUs > 0) (us - startUs).toDouble() / easeInUs else 1.0
        val leaving = if (easeOutUs > 0) (endUs - us).toDouble() / easeOutUs else 1.0
        val t = minOf(entering, leaving, 1.0)
        return t * t * (3 - 2 * t)
    }
}
