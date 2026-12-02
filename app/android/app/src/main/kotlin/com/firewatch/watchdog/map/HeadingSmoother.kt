package com.firewatch.watchdog.map

import kotlin.math.abs
import kotlin.math.atan2

/**
 * 手机朝向方位角归一化、最短圆弧低通滤波与节流器。
 *
 * 约定：
 * - 方位角范围为 `[0.0, 360.0)`，正北为 `0°`，顺时针递增（东 `90°`、南 `180°`、西 `270°`）；
 * - 跨零度（如 `355° -> 5°` 或 `5° -> 355°`）严格走最短圆弧，禁止反向绕圈 350°；
 * - 首次有效样本立即下发，后续仅在时间间隔 ≥ [minIntervalMs] 且相对上次下发角差 ≥ [minDeltaDegrees] 时触发更新。
 */
class HeadingSmoother(
    private val alpha: Double = DEFAULT_ALPHA,
    private val minIntervalMs: Long = DEFAULT_MIN_INTERVAL_MS,
    private val minDeltaDegrees: Double = DEFAULT_MIN_DELTA_DEGREES,
) {
    private var smoothedHeading: Double? = null
    private var lastEmittedHeading: Double? = null
    private var lastEmittedAtMs: Long? = null

    val currentSmoothedHeading: Double?
        get() = smoothedHeading

    /**
     * 输入新的原始方位角（度）与单调时间戳（毫秒）。
     * 若通过节流与变化阈值则返回应推送的平滑方位角，否则返回 `null`。
     */
    fun update(rawDegrees: Double, nowMs: Long): Double? {
        if (!rawDegrees.isFinite()) return null
        val normalized = normalizeDegrees(rawDegrees)

        val prevSmoothed = smoothedHeading
        if (prevSmoothed == null) {
            smoothedHeading = normalized
            lastEmittedHeading = normalized
            lastEmittedAtMs = nowMs
            return normalized
        }

        val delta = shortestAngleDelta(prevSmoothed, normalized)
        val nextSmoothed = normalizeDegrees(prevSmoothed + alpha * delta)
        smoothedHeading = nextSmoothed

        val lastHeading = lastEmittedHeading
        val lastAt = lastEmittedAtMs
        if (lastHeading == null || lastAt == null) {
            lastEmittedHeading = nextSmoothed
            lastEmittedAtMs = nowMs
            return nextSmoothed
        }

        val elapsed = nowMs - lastAt
        val diffFromEmitted = abs(shortestAngleDelta(lastHeading, nextSmoothed))
        if (elapsed >= minIntervalMs && diffFromEmitted >= minDeltaDegrees) {
            lastEmittedHeading = nextSmoothed
            lastEmittedAtMs = nowMs
            return nextSmoothed
        }
        return null
    }

    /** 清空内部状态，供页面暂停/重启监听后立即响应新朝向。 */
    fun reset() {
        smoothedHeading = null
        lastEmittedHeading = null
        lastEmittedAtMs = null
    }

    companion object {
        const val DEFAULT_ALPHA = 0.22
        const val DEFAULT_MIN_INTERVAL_MS = 50L
        const val DEFAULT_MIN_DELTA_DEGREES = 1.5

        /** 将任意有限角度归一化到 `[0.0, 360.0)`。 */
        fun normalizeDegrees(degrees: Double): Double {
            if (!degrees.isFinite()) return 0.0
            val mod = ((degrees % 360.0) + 360.0) % 360.0
            return if (mod == 0.0 || mod >= 360.0) 0.0 else mod
        }

        /**
         * 计算从 [fromDeg] 到 [toDeg] 的最短有符号圆弧差值，范围 `(-180.0, 180.0]`。
         * 正值表示顺时针，负值表示逆时针。
         */
        fun shortestAngleDelta(fromDeg: Double, toDeg: Double): Double {
            if (!fromDeg.isFinite() || !toDeg.isFinite()) return 0.0
            var diff = normalizeDegrees(toDeg) - normalizeDegrees(fromDeg)
            if (diff > 180.0) diff -= 360.0
            if (diff <= -180.0) diff += 360.0
            return if (diff == 0.0) 0.0 else diff
        }

        /**
         * 判断手持俯仰状态是否进入竖立模式（带迟滞防抖）：
         * - `zWorldComponent` 为旋转矩阵 `R[8]`（设备 Z 轴在世界竖直轴上的投影，`1.0` 为平放，`0.0` 为完全竖直）。
         * - 平放态下 `|R[8]| < 0.40` 切入竖立态；竖立态下 `|R[8]| > 0.55` 切回平放态。
         */
        fun resolveUprightMode(zWorldComponent: Float, wasUpright: Boolean): Boolean {
            if (!zWorldComponent.isFinite()) return wasUpright
            val absZ = abs(zWorldComponent)
            return if (wasUpright) {
                absZ <= 0.55f
            } else {
                absZ < 0.40f
            }
        }

        // 与 android.hardware.SensorManager.AXIS_* 及 android.view.Surface.ROTATION_* 数值严格一致，
        // 便于在纯 JVM 单测中复用同一份映射表与重映射算法。
        const val AXIS_X = 1
        const val AXIS_Y = 2
        const val AXIS_Z = 3
        const val AXIS_MINUS_X = AXIS_X or 0x80
        const val AXIS_MINUS_Y = AXIS_Y or 0x80
        const val AXIS_MINUS_Z = AXIS_Z or 0x80

        const val ROTATION_0 = 0
        const val ROTATION_90 = 1
        const val ROTATION_180 = 2
        const val ROTATION_270 = 3

        /**
         * 根据屏幕旋转角与手持模式返回 `SensorManager.remapCoordinateSystem` 所需的 `(axisX, axisY)`。
         *
         * 语义（与 AOSP SensorManager 一致）：
         * - `axisX` 指定设备 X 轴映射到的新坐标系轴；
         * - `axisY` 指定设备 Y 轴映射到的新坐标系轴；
         * - 竖立模式下将屏幕竖直向上方向映射到新 `+Z`，从而新 `+Y` 自动指向设备背面 `-Z`（用户正前方），避免过垂直线 180° 翻转。
         */
        fun remappedAxes(displayRotation: Int, uprightMode: Boolean): Pair<Int, Int> {
            return if (uprightMode) {
                when (displayRotation) {
                    ROTATION_90 -> AXIS_Z to AXIS_MINUS_X
                    ROTATION_180 -> AXIS_MINUS_X to AXIS_MINUS_Z
                    ROTATION_270 -> AXIS_MINUS_Z to AXIS_X
                    else -> AXIS_X to AXIS_Z
                }
            } else {
                when (displayRotation) {
                    ROTATION_90 -> AXIS_Y to AXIS_MINUS_X
                    ROTATION_180 -> AXIS_MINUS_X to AXIS_MINUS_Y
                    ROTATION_270 -> AXIS_MINUS_Y to AXIS_X
                    else -> AXIS_X to AXIS_Y
                }
            }
        }

        /**
         * 纯 Kotlin 实现的 3x3 旋转矩阵坐标重映射（与 AOSP `SensorManager.remapCoordinateSystem` 等价）。
         */
        fun remapCoordinateSystem(
            inR: FloatArray,
            axisX: Int,
            axisY: Int,
            outR: FloatArray,
        ): Boolean {
            if (inR.size < 9 || outR.size < 9) return false
            if ((axisX and 0x7C) != 0 || (axisY and 0x7C) != 0) return false
            val xAxis = axisX and 0x7F
            val yAxis = axisY and 0x7F
            if (xAxis == 0 || yAxis == 0 || xAxis == yAxis) return false

            var zAxis = xAxis xor yAxis
            val xIdx = xAxis - 1
            val yIdx = yAxis - 1
            val zIdx = zAxis - 1

            // 按右手系检查 Z 轴符号
            val axisSwap = ((zIdx + 1) % 3) != xIdx
            var zSpec = zAxis
            if ((axisX and 0x80) != 0) zSpec = zSpec xor 0x80
            if ((axisY and 0x80) != 0) zSpec = zSpec xor 0x80
            if (axisSwap) zSpec = zSpec xor 0x80

            val xNeg = (axisX and 0x80) != 0
            val yNeg = (axisY and 0x80) != 0
            val zNeg = (zSpec and 0x80) != 0

            val src = if (inR === outR) inR.copyOf(9) else inR
            for (row in 0 until 3) {
                val offset = row * 3
                for (col in 0 until 3) {
                    outR[offset + col] = when (col) {
                        xIdx -> if (xNeg) -src[offset + 0] else src[offset + 0]
                        yIdx -> if (yNeg) -src[offset + 1] else src[offset + 1]
                        zIdx -> if (zNeg) -src[offset + 2] else src[offset + 2]
                        else -> 0f
                    }
                }
            }
            return true
        }

        /**
         * 由世界坐标系 3x3 旋转矩阵计算方位角（`[0.0, 360.0)`，正北为 `0°`，顺时针递增）。
         */
        fun computeAzimuthDegrees(
            rotMatrix: FloatArray,
            displayRotation: Int,
            uprightMode: Boolean,
        ): Double? {
            if (rotMatrix.size < 9) return null
            val (axisX, axisY) = remappedAxes(displayRotation, uprightMode)
            val target = if (axisX == AXIS_X && axisY == AXIS_Y) {
                rotMatrix
            } else {
                val remapped = FloatArray(9)
                if (remapCoordinateSystem(rotMatrix, axisX, axisY, remapped)) remapped else rotMatrix
            }
            val azimuthRad = atan2(target[1].toDouble(), target[4].toDouble())
            if (!azimuthRad.isFinite()) return null
            return normalizeDegrees(Math.toDegrees(azimuthRad))
        }
    }
}
