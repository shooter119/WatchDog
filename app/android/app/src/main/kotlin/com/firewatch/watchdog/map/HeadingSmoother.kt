package com.firewatch.watchdog.map

import kotlin.math.abs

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
    }
}
