package com.superxd.superxd

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import io.flutter.plugin.common.EventChannel

// 扫码页判断环境暗不暗（lib/page/qr_camera.dart，同 ZXing 安卓版按环境光判断）：扫码页开着相机时听手机的环境光传感器，把照度（勒克斯）发过去。
// 相机会自己加增益把暗处的画面拉亮，画面亮度看不出环境暗，所以安卓上按这个判断（iOS 用每帧的感光度、快门与光圈算）。
// 不需要权限，读数只在本机用来决定提不提示开手电筒，不保存、不上传。没有光线传感器时流直接结束，Dart 退回按画面亮度判断。
class AmbientLight(context: Context) : EventChannel.StreamHandler {
    private val sensors = context.getSystemService(SensorManager::class.java)
    private var listener: SensorEventListener? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val sensor = sensors?.getDefaultSensor(Sensor.TYPE_LIGHT)
        if (sensor == null) {
            events.endOfStream()
            return
        }
        close()
        // 光线传感器只在读数变了时报，Dart 记下最新一次。
        listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) = events.success(event.values[0].toDouble())
            override fun onAccuracyChanged(sensor: Sensor, accuracy: Int) = Unit
        }.also { sensors.registerListener(it, sensor, SensorManager.SENSOR_DELAY_NORMAL) }
    }

    override fun onCancel(arguments: Any?) = close()

    fun close() {
        listener?.let { sensors?.unregisterListener(it) }
        listener = null
    }
}
