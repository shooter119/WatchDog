package com.firewatch.watchdog.map

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

class HeadingSmootherTest {

    @Test
    fun `normalizeDegrees maps negative, over-360, and non-finite angles safely`() {
        assertEquals(0.0, HeadingSmoother.normalizeDegrees(0.0), 1e-6)
        assertEquals(0.0, HeadingSmoother.normalizeDegrees(-0.0), 1e-6)
        assertEquals(0.0, HeadingSmoother.normalizeDegrees(360.0), 1e-6)
        assertEquals(0.0, HeadingSmoother.normalizeDegrees(-360.0), 1e-6)
        assertEquals(315.0, HeadingSmoother.normalizeDegrees(-45.0), 1e-6)
        assertEquals(355.0, HeadingSmoother.normalizeDegrees(-725.0), 1e-6)
        assertEquals(45.0, HeadingSmoother.normalizeDegrees(405.0), 1e-6)
        assertEquals(0.0, HeadingSmoother.normalizeDegrees(Double.NaN), 1e-6)
        assertEquals(0.0, HeadingSmoother.normalizeDegrees(Double.POSITIVE_INFINITY), 1e-6)
    }

    @Test
    fun `shortestAngleDelta takes shortest arc across 0 and 360 boundary`() {
        assertEquals(10.0, HeadingSmoother.shortestAngleDelta(355.0, 5.0), 1e-6)
        assertEquals(-10.0, HeadingSmoother.shortestAngleDelta(5.0, 355.0), 1e-6)
        assertEquals(2.0, HeadingSmoother.shortestAngleDelta(359.0, 1.0), 1e-6)
        assertEquals(-2.0, HeadingSmoother.shortestAngleDelta(1.0, 359.0), 1e-6)
        assertEquals(180.0, HeadingSmoother.shortestAngleDelta(0.0, 180.0), 1e-6)
        assertEquals(180.0, HeadingSmoother.shortestAngleDelta(180.0, 0.0), 1e-6)
    }

    @Test
    fun `smoothing from 355 to 5 moves clockwise across 0 instead of reversing 350 degrees`() {
        val smoother = HeadingSmoother(alpha = 0.25, minIntervalMs = 50L, minDeltaDegrees = 1.5)
        val first = smoother.update(355.0, 1000L)
        assertNotNull(first)
        assertEquals(355.0, first!!, 1e-6)

        // 355 + 0.25 * (+10) = 357.5 (diff 2.5 >= 1.5, elapsed 60 >= 50)
        val second = smoother.update(5.0, 1060L)
        assertNotNull(second)
        assertEquals(357.5, second!!, 1e-6)

        // 357.5 + 0.25 * (+7.5) = 359.375 (diff 1.875 >= 1.5)
        val third = smoother.update(5.0, 1120L)
        assertNotNull(third)
        assertEquals(359.375, third!!, 1e-6)

        // Continue converging across 0° into (0, 5]
        var latest: Double = third
        var t = 1120L
        repeat(6) {
            t += 60L
            smoother.update(5.0, t)?.let { latest = it }
        }
        assertTrue("Expected smoothed heading in [0, 5], got $latest", latest in 0.0..5.0)
    }

    @Test
    fun `smoothing from 5 to 355 moves counter-clockwise across 0`() {
        val smoother = HeadingSmoother(alpha = 0.25, minIntervalMs = 50L, minDeltaDegrees = 1.5)
        assertEquals(5.0, smoother.update(5.0, 1000L)!!, 1e-6)

        // 5 + 0.25 * (-10) = 2.5
        val second = smoother.update(355.0, 1060L)
        assertNotNull(second)
        assertEquals(2.5, second!!, 1e-6)

        // 2.5 + 0.25 * (-7.5) = 0.625
        val third = smoother.update(355.0, 1120L)
        assertNotNull(third)
        assertEquals(0.625, third!!, 1e-6)

        // Next steps wrap below 0 into [355, 360)
        val fourth = smoother.update(355.0, 1180L)
        val fifth = smoother.update(355.0, 1240L)
        val latest = fifth ?: fourth
        assertNotNull(latest)
        assertTrue("Expected heading in [355, 360), got $latest", latest!! in 355.0..360.0)
    }

    @Test
    fun `throttles updates below minIntervalMs or minDeltaDegrees`() {
        val smoother = HeadingSmoother(alpha = 0.5, minIntervalMs = 50L, minDeltaDegrees = 2.0)
        assertEquals(90.0, smoother.update(90.0, 1000L)!!, 1e-6)

        // Too soon (20ms < 50ms) even with large angle change
        assertNull(smoother.update(120.0, 1020L))

        // After 50ms, accumulated smoothed heading differs by >= 2.0 -> emits
        val emitted = smoother.update(120.0, 1060L)
        assertNotNull(emitted)
        assertTrue(emitted!! > 105.0)

        // Small jitter (< 2.0°) even after 100ms is suppressed
        assertNull(smoother.update(emitted + 1.0, 1200L))
    }

    @Test
    fun `ignores non-finite inputs and resets cleanly`() {
        val smoother = HeadingSmoother()
        assertNull(smoother.update(Double.NaN, 1000L))
        assertNull(smoother.update(Double.NEGATIVE_INFINITY, 1050L))
        assertEquals(180.0, smoother.update(180.0, 1100L)!!, 1e-6)
        assertNull(smoother.update(Double.NaN, 1200L))
        assertEquals(180.0, smoother.currentSmoothedHeading!!, 1e-6)

        smoother.reset()
        assertNull(smoother.currentSmoothedHeading)
        // After reset, next sample emits immediately without throttle delay
        assertEquals(270.0, smoother.update(270.0, 1210L)!!, 1e-6)
    }

    @Test
    fun `upright mode hysteresis prevents chattering near tilt threshold`() {
        assertFalse(HeadingSmoother.resolveUprightMode(0.8f, wasUpright = false))
        assertFalse(HeadingSmoother.resolveUprightMode(0.45f, wasUpright = false))
        assertTrue(HeadingSmoother.resolveUprightMode(0.35f, wasUpright = false))
        // Hysteresis band [0.40, 0.55] keeps previous upright state
        assertTrue(HeadingSmoother.resolveUprightMode(0.45f, wasUpright = true))
        assertTrue(HeadingSmoother.resolveUprightMode(0.55f, wasUpright = true))
        assertFalse(HeadingSmoother.resolveUprightMode(0.60f, wasUpright = true))
        // Non-finite preserves previous state
        assertTrue(HeadingSmoother.resolveUprightMode(Float.NaN, wasUpright = true))
    }

    @Test
    fun `full 32-case matrix of flat and upright across all 4 rotations and 4 cardinal headings`() {
        val rotations = listOf(
            HeadingSmoother.ROTATION_0,
            HeadingSmoother.ROTATION_90,
            HeadingSmoother.ROTATION_180,
            HeadingSmoother.ROTATION_270,
        )
        val headings = listOf(0.0, 90.0, 180.0, 270.0)
        val modes = listOf(
            false to 0.0,   // flat (0° tilt, R[8] = 1.0)
            true to 90.0,   // upright (90° tilt, R[8] = 0.0)
        )

        for ((upright, tiltDeg) in modes) {
            for (rotation in rotations) {
                for (expectedHeading in headings) {
                    val rotMatrix = buildPhysicalRotationMatrix(
                        headingDeg = expectedHeading,
                        tiltDeg = tiltDeg,
                        displayRotation = rotation,
                    )
                    val computed = HeadingSmoother.computeAzimuthDegrees(
                        rotMatrix = rotMatrix,
                        displayRotation = rotation,
                        uprightMode = upright,
                    )
                    assertNotNull(computed)
                    val err = abs(HeadingSmoother.shortestAngleDelta(expectedHeading, computed!!))
                    assertTrue(
                        "Mismatch for upright=$upright, rotation=$rotation, expected=$expectedHeading, actual=$computed (err=$err)",
                        err < 1e-3,
                    )
                }
            }
        }
    }

    @Test
    fun `tilting continuously from flat to past-vertical upright never flips 180 degrees`() {
        val rotations = listOf(
            HeadingSmoother.ROTATION_0,
            HeadingSmoother.ROTATION_90,
            HeadingSmoother.ROTATION_180,
            HeadingSmoother.ROTATION_270,
        )
        val testHeadings = listOf(0.0, 45.0, 135.0, 225.0, 315.0)
        val tilts = listOf(0.0, 30.0, 55.0, 65.0, 75.0, 90.0, 105.0)

        for (rotation in rotations) {
            for (expectedHeading in testHeadings) {
                var uprightMode = false
                for (tiltDeg in tilts) {
                    val rotMatrix = buildPhysicalRotationMatrix(
                        headingDeg = expectedHeading,
                        tiltDeg = tiltDeg,
                        displayRotation = rotation,
                    )
                    uprightMode = HeadingSmoother.resolveUprightMode(rotMatrix[8], uprightMode)
                    val computed = HeadingSmoother.computeAzimuthDegrees(
                        rotMatrix = rotMatrix,
                        displayRotation = rotation,
                        uprightMode = uprightMode,
                    )!!
                    val err = abs(HeadingSmoother.shortestAngleDelta(expectedHeading, computed))
                    assertTrue(
                        "Flip/drift at rotation=$rotation, heading=$expectedHeading, tilt=$tiltDeg, upright=$uprightMode -> $computed",
                        err < 1e-3,
                    )
                }
            }
        }
    }

    /**
     * 构造严格满足物理刚体几何的 3x3 设备->世界旋转矩阵（行主序）：
     * 世界系 X=东、Y=北、Z=天；用户面向 [headingDeg]（顺时针自正北），屏幕自平放向用户抬起 [tiltDeg]。
     */
    private fun buildPhysicalRotationMatrix(
        headingDeg: Double,
        tiltDeg: Double,
        displayRotation: Int,
    ): FloatArray {
        val yaw = Math.toRadians(headingDeg)
        val tilt = Math.toRadians(tiltDeg)

        fun rotateYaw(v: DoubleArray): DoubleArray {
            val c = cos(yaw)
            val s = sin(yaw)
            return doubleArrayOf(
                v[0] * c + v[1] * s,
                -v[0] * s + v[1] * c,
                v[2],
            )
        }

        val screenRight = rotateYaw(doubleArrayOf(1.0, 0.0, 0.0))
        val screenUp = rotateYaw(doubleArrayOf(0.0, cos(tilt), sin(tilt)))
        val screenOut = rotateYaw(doubleArrayOf(0.0, -sin(tilt), cos(tilt)))

        fun neg(v: DoubleArray) = doubleArrayOf(-v[0], -v[1], -v[2])

        val (devX, devY, devZ) = when (displayRotation) {
            HeadingSmoother.ROTATION_90 -> Triple(screenUp, neg(screenRight), screenOut)
            HeadingSmoother.ROTATION_180 -> Triple(neg(screenRight), neg(screenUp), screenOut)
            HeadingSmoother.ROTATION_270 -> Triple(neg(screenUp), screenRight, screenOut)
            else -> Triple(screenRight, screenUp, screenOut)
        }

        return floatArrayOf(
            devX[0].toFloat(), devY[0].toFloat(), devZ[0].toFloat(),
            devX[1].toFloat(), devY[1].toFloat(), devZ[1].toFloat(),
            devX[2].toFloat(), devY[2].toFloat(), devZ[2].toFloat(),
        )
    }
}
