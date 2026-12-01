package com.example.ride_sensor_capture

import android.content.Context
import android.content.Intent
import android.graphics.SurfaceTexture
import android.graphics.Matrix
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraCharacteristics
import android.view.WindowManager
import android.os.Build
import android.view.Surface
import android.view.TextureView
import android.view.View
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONObject
import java.io.File

class PhoneEvidenceBridge(private val activity: FlutterActivity, engine: FlutterEngine) {
    init {
        engine.platformViewsController.registry.registerViewFactory("ride_sensor_capture/phone_preview", PreviewFactory())
        MethodChannel(engine.dartExecutor.binaryMessenger, "ride_sensor_capture/phone_evidence")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "start" -> {
                            check(PhoneEvidenceService.instance == null) { "Camera is already active" }
                            val intent = Intent(activity, PhoneEvidenceService::class.java)
                                .putExtra("tripId", call.argument<Number>("tripId")!!.toLong())
                                .putExtra("lens", call.argument<String>("lens"))
                                .putExtra("hazards", call.argument<String>("hazards"))
                            if (Build.VERSION.SDK_INT >= 26) activity.startForegroundService(intent) else activity.startService(intent)
                            result.success(null)
                        }
                        "stop" -> {
                            activity.stopService(Intent(activity, PhoneEvidenceService::class.java))
                            result.success(null)
                        }
                        "hazards" -> { PhoneEvidenceService.instance?.setHazards(call.arguments as String); result.success(null) }
                        "status" -> result.success(mapOf("running" to (PhoneEvidenceService.instance != null), "message" to PhoneEvidenceService.status, "tripId" to PhoneEvidenceService.instance?.tripId, "lens" to PhoneEvidenceService.instance?.lens))
                        "pending" -> {
                            val rows = mutableListOf<String>()
                            PhoneEvidenceService.spool(activity).listFiles()?.filter { it.isDirectory }?.take(100)?.forEach { folder ->
                                val file = File(folder, "manifest.json")
                                if (file.exists()) {
                                    val data = JSONObject(file.readText())
                                    if (!data.optBoolean("finished") && PhoneEvidenceService.instance == null) {
                                        data.put("finished", true).put("outcome", "incomplete: app interrupted")
                                        PhoneEvidenceService.atomicWrite(file, data.toString().toByteArray())
                                    }
                                    if (data.optBoolean("finished")) rows.add(data.put("directory", folder.absolutePath).toString())
                                }
                            }
                            result.success(rows)
                        }
                        "acknowledge" -> {
                            val key = call.arguments as String
                            require(key.matches(Regex("[a-zA-Z0-9-]+")))
                            val folder = File(PhoneEvidenceService.spool(activity), key)
                            check(!PhoneEvidenceService.activeKeys.contains(key))
                            val file = File(folder, "manifest.json")
                            if (file.exists() && JSONObject(file.readText()).optBoolean("finished")) folder.deleteRecursively()
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) { result.error("phone_evidence", e.message, null) }
            }
    }

    companion object { var previewSurface: Surface? = null }
    private class PreviewFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView = Preview(context)
    }
    private class Preview(private val context: Context) : PlatformView, TextureView.SurfaceTextureListener {
        private val texture = TextureView(context).apply { surfaceTextureListener = this@Preview }
        private var surface: Surface? = null
        override fun getView(): View = texture
        override fun onSurfaceTextureAvailable(value: SurfaceTexture, width: Int, height: Int) {
            value.setDefaultBufferSize(640, 480)
            surface = Surface(value)
            previewSurface = surface
            PhoneEvidenceService.instance?.attachPreview(surface)
            transform()
        }
        override fun onSurfaceTextureSizeChanged(value: SurfaceTexture, width: Int, height: Int) { transform() }
        override fun onSurfaceTextureUpdated(value: SurfaceTexture) {}
        override fun onSurfaceTextureDestroyed(value: SurfaceTexture): Boolean {
            detach(); return true
        }
        private fun transform() {
            val manager = context.getSystemService(CameraManager::class.java)
            val front = PhoneEvidenceService.instance?.lens == "front"
            val facing = if (front) CameraCharacteristics.LENS_FACING_FRONT else CameraCharacteristics.LENS_FACING_BACK
            val id = manager.cameraIdList.firstOrNull { manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) == facing } ?: return
            val sensor = manager.getCameraCharacteristics(id).get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 0
            @Suppress("DEPRECATION")
            val rotation = context.getSystemService(WindowManager::class.java).defaultDisplay.rotation * 90
            val degrees = (sensor - rotation + 360) % 360
            val w = texture.width.toFloat(); val h = texture.height.toFloat()
            if (w <= 0 || h <= 0) return
            val matrix = Matrix()
            if (degrees == 90 || degrees == 270) matrix.setScale(h / w, w / h, w / 2, h / 2)
            matrix.postRotate(degrees.toFloat(), w / 2, h / 2)
            if (front) matrix.postScale(-1f, 1f, w / 2, h / 2)
            texture.setTransform(matrix)
        }
        private fun detach() {
            if (previewSurface === surface) {
                previewSurface = null
                PhoneEvidenceService.instance?.attachPreview(null)
            }
            surface?.release(); surface = null
        }
        override fun dispose() { detach() }
    }
}
