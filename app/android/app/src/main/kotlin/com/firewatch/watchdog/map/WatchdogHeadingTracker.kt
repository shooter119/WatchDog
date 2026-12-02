package com.firewatch.watchdog.map

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.SystemClock
import android.view.Surface
import android.view.WindowManager

/**
 * Android 原生低功耗手机实时朝向（方位角）追踪器。
 *
 * 传感器策略：
 * 1. 优先使用 [Sensor.TYPE_ROTATION_VECTOR]（陀螺仪+加速度+磁力计融合，稳且快）；
 * 2. 若设备不支持，自动降级为 [Sensor.TYPE_ACCELEROMETER] + [Sensor.TYPE_MAGNETIC_FIELD]；
 * 3. 结合屏幕旋转角与手持竖立迟滞检测调用 [SensorManager.remapCoordinateSystem]，避免横屏偏移与仰俯过垂直线时的 180° 翻转；
 * 4. 通过 [HeadingSmoother] 做最短圆弧低通滤波与节流（默认 ≥50ms 且变化 ≥1.5°）；
 * 5. 无传感器或注册失败时静默降级，不抛异常。
 */
class WatchdogHeadingTracker(
    private val context: Context,
    private val onHeadingChanged: (Double) -> Unit,
    private val smoother: HeadingSmoother = HeadingSmoother(),
) : SensorEventListener {

    private val sensorManager: SensorManager? = runCatching {
        context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
    }.getOrNull()

    private val rotationVectorSensor: Sensor? =
        sensorManager?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
    private val accelerometerSensor: Sensor? =
        sensorManager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
    private val magneticSensor: Sensor? =
        sensorManager?.getDefaultSensor(Sensor.TYPE_MAGNETIC_FIELD)

    private var active = false
    private var usingRotationVector = false
    private var uprightMode = false

    private val rotationMatrix = FloatArray(9)
    private val remappedMatrix = FloatArray(9)
    private val orientationAngles = FloatArray(3)
    private val accelValues = FloatArray(3)
    private val magValues = FloatArray(3)
    private var hasAccel = false
    private var hasMag = false

    val isAvailable: Boolean
        get() = sensorManager != null &&
            (rotationVectorSensor != null || (accelerometerSensor != null && magneticSensor != null))

    val isActive: Boolean
        get() = active

    fun start(): Boolean {
        if (active) return true
        val sm = sensorManager ?: return false
        smoother.reset()
        hasAccel = false
        hasMag = false
        uprightMode = false

        val rv = rotationVectorSensor
        if (rv != null) {
            val ok = runCatching {
                sm.registerListener(this, rv, SensorManager.SENSOR_DELAY_UI)
            }.getOrDefault(false)
            if (ok) {
                usingRotationVector = true
                active = true
                return true
            }
        }

        val acc = accelerometerSensor
        val mag = magneticSensor
        if (acc != null && mag != null) {
            val accOk = runCatching {
                sm.registerListener(this, acc, SensorManager.SENSOR_DELAY_UI)
            }.getOrDefault(false)
            val magOk = if (accOk) {
                runCatching {
                    sm.registerListener(this, mag, SensorManager.SENSOR_DELAY_UI)
                }.getOrDefault(false)
            } else {
                false
            }
            if (accOk && magOk) {
                usingRotationVector = false
                active = true
                return true
            }
            runCatching { sm.unregisterListener(this) }
        }
        return false
    }

    fun stop() {
        if (!active) return
        active = false
        runCatching { sensorManager?.unregisterListener(this) }
        smoother.reset()
        hasAccel = false
        hasMag = false
    }

    override fun onSensorChanged(event: SensorEvent?) {
        if (!active || event == null) return
        val matrixReady = when (event.sensor.type) {
            Sensor.TYPE_ROTATION_VECTOR -> {
                if (!usingRotationVector) return
                runCatching {
                    SensorManager.getRotationMatrixFromVector(rotationMatrix, event.values)
                    true
                }.getOrDefault(false)
            }
            Sensor.TYPE_ACCELEROMETER -> {
                if (usingRotationVector || event.values.size < 3) return
                lowPassCopy(event.values, accelValues, hasAccel)
                hasAccel = true
                if (!hasMag) return
                SensorManager.getRotationMatrix(rotationMatrix, null, accelValues, magValues)
            }
            Sensor.TYPE_MAGNETIC_FIELD -> {
                if (usingRotationVector || event.values.size < 3) return
                lowPassCopy(event.values, magValues, hasMag)
                hasMag = true
                if (!hasAccel) return
                SensorManager.getRotationMatrix(rotationMatrix, null, accelValues, magValues)
            }
            else -> false
        }
        if (!matrixReady) return

        val rawHeading = computeAzimuthDegrees(rotationMatrix) ?: return
        val nowMs = SystemClock.elapsedRealtime()
        val smoothed = smoother.update(rawHeading, nowMs) ?: return
        onHeadingChanged(smoothed)
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {
        // 磁力计精度变化无需中断监听，由融合滤波器自动吸收
    }

    private fun computeAzimuthDegrees(rotMatrix: FloatArray): Double? {
        uprightMode = HeadingSmoother.resolveUprightMode(rotMatrix[8], uprightMode)
        val rotation = currentDisplayRotation()
        val (axisX, axisY) = if (uprightMode) {
            when (rotation) {
                Surface.ROTATION_90 -> SensorManager.AXIS_Y to SensorManager.AXIS_MINUS_Z
                Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Z
                Surface.ROTATION_270 -> SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_MINUS_Z
                else -> SensorManager.AXIS_X to SensorManager.AXIS_MINUS_Z
            }
        } else {
            when (rotation) {
                Surface.ROTATION_90 -> SensorManager.AXIS_Y to SensorManager.AXIS_MINUS_X
                Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Y
                Surface.ROTATION_270 -> SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_X
                else -> SensorManager.AXIS_X to SensorManager.AXIS_Y
            }
        }

        val targetMatrix = if (axisX == SensorManager.AXIS_X && axisY == SensorManager.AXIS_Y) {
            rotMatrix
        } else if (SensorManager.remapCoordinateSystem(rotMatrix, axisX, axisY, remappedMatrix)) {
            remappedMatrix
        } else {
            rotMatrix
        }

        SensorManager.getOrientation(targetMatrix, orientationAngles)
        val azimuthRad = orientationAngles[0].toDouble()
        if (!azimuthRad.isFinite()) return null
        return HeadingSmoother.normalizeDegrees(Math.toDegrees(azimuthRad))
    }

    private fun currentDisplayRotation(): Int {
        return runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                context.display?.rotation ?: Surface.ROTATION_0
            } else {
                val wm = context.getSystemService(Context.WINDOW_SERVICE) as? WindowManager
                @Suppress("DEPRECATION")
                wm?.defaultDisplay?.rotation ?: Surface.ROTATION_0
            }
        }.getOrDefault(Surface.ROTATION_0)
    }

    private fun lowPassCopy(input: FloatArray, output: FloatArray, initialized: Boolean) {
        if (!initialized) {
            output[0] = input[0]
            output[1] = input[1]
            output[2] = input[2]
            return
        }
        constAlphaFilter(input, output)
    }

    private fun constAlphaFilter(input: FloatArray, output: FloatArray) {
        val alpha = 0.25f
        output[0] += alpha * (input[0] - output[0])
        output[1] += alpha * (input[1] - output[1])
        output[2] += alpha * (input[2] - output[2])
    }
}
