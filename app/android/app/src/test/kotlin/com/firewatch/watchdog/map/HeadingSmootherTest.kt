package com.firewatch.watchdog.map

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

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
}
