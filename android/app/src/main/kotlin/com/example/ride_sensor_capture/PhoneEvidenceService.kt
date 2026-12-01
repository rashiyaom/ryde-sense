package com.example.ride_sensor_capture

import android.Manifest
import android.app.*
import android.content.*
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.ImageFormat
import android.hardware.camera2.*
import android.location.*
import android.media.ImageReader
import android.os.*
import android.view.Surface
import android.view.OrientationEventListener
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.ConcurrentHashMap

/** Owns camera, GPS, burst timing and durable spool even when Flutter is not drawing. */
class PhoneEvidenceService : Service(), LocationListener {
    private val worker = HandlerThread("RidePhotoEvidence")
    private lateinit var handler: Handler
    private lateinit var locationManager: LocationManager
    private var camera: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var jpeg: ImageReader? = null
    private var analysis: ImageReader? = null
    private var preview: Surface? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val planner = HazardPhotoPlanner()
    private val manifests = mutableMapOf<String, JSONObject>()
    private val published = mutableSetOf<String>()
    private var inFlight: List<PhotoTarget>? = null
    private var captureAt = 0L
    private var realtimeSensorClock = false
    private var captureWallOffsetMs = 0L
    private var captureDeadline = 0L
    var tripId = 0L
        private set
    var lens = "rear"
        private set
    private var autofocusMode = CaptureRequest.CONTROL_AF_MODE_OFF
    private var orientation = 0
    private var deviceOrientation = 0
    private var orientationListener: OrientationEventListener? = null
    private var width = 0
    private var height = 0
    private var stopping = false
    private var ready = false
    private var generation = 0
    private var lastGpsMs = 0L

    override fun onCreate() {
        super.onCreate()
        worker.start()
        handler = Handler(worker.looper)
        locationManager = getSystemService(LocationManager::class.java)
        instance = this
        orientationListener = object : OrientationEventListener(this) {
            override fun onOrientationChanged(degrees: Int) {
                if (degrees != ORIENTATION_UNKNOWN) deviceOrientation = ((degrees + 45) / 90 * 90) % 360
            }
        }.also { if (it.canDetectOrientation()) it.enable() }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) { handler.post { shutdown() }; return START_NOT_STICKY }
        if (intent == null) { stopSelf(); return START_NOT_STICKY }
        if (tripId != 0L) return START_NOT_STICKY
        tripId = intent.getLongExtra("tripId", 0L)
        lens = intent.getStringExtra("lens") ?: "rear"
        if (tripId <= 0 || checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED ||
            checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            fail("Camera and precise location permission are required.")
            return START_NOT_STICKY
        }
        try {
            val manager = getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "Ride camera", NotificationManager.IMPORTANCE_LOW))
            val notification = notification("$lens camera enabled. Photos may continue while the screen is locked.")
            if (Build.VERSION.SDK_INT >= 30) startForeground(ID, notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            else if (Build.VERSION.SDK_INT >= 29) startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            else startForeground(ID, notification)
            wakeLock = getSystemService(PowerManager::class.java).newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK, "$packageName:PhotoEvidence").apply { acquire() }
            status = "Starting camera"
            handler.post {
                try {
                    if (!locationManager.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                        fail("Turn on GPS, then enable ride photos again."); return@post
                    }
                    locationManager.requestLocationUpdates(LocationManager.GPS_PROVIDER, 500, 0f, this, worker.looper)
                    setHazards(intent.getStringExtra("hazards") ?: "[]")
                    openCamera()
                    handler.post(tick)
                } catch (e: Exception) { fail("Camera startup failed: ${e.message}") }
            }
        } catch (e: Exception) { fail("Could not start camera service: ${e.message}") }
        return START_NOT_STICKY
    }

    fun setHazards(json: String) {
        handler.post {
            try {
                val array = JSONArray(json)
                planner.hazards = (0 until array.length()).mapNotNull { i ->
                    val h = array.getJSONObject(i)
                    val lat = h.getDouble("latitude"); val lon = h.getDouble("longitude")
                    if (!lat.isFinite() || !lon.isFinite() || lat !in -90.0..90.0 || lon !in -180.0..180.0) null
                    else PhotoHazard(h.getLong("id"), h.getString("type"), lat, lon, if (h.has("validUntil")) SystemClock.elapsedRealtime() + h.getLong("validUntil") - System.currentTimeMillis() else Long.MAX_VALUE)
                }
            } catch (e: Exception) { status = "Hazard update failed: ${e.message}" }
        }
    }

    override fun onLocationChanged(location: Location) {
        lastGpsMs = location.elapsedRealtimeNanos / 1000000
        if (!location.hasSpeed() || !location.hasBearing() || !location.hasAccuracy()) {
            planner.updateFix(PhotoFix(location.latitude, location.longitude, 0.0, 0.0, 1000.0, lastGpsMs))
            status = "Waiting for GPS speed and heading"; return
        }
        planner.updateFix(PhotoFix(location.latitude, location.longitude, location.speed.toDouble(),
            location.bearing.toDouble(), location.accuracy.toDouble(), lastGpsMs))
        status = if (location.accuracy > 20) "GPS accuracy too low; photos paused" else "Armed • ${planner.hazards.size} mapped hazards"
    }
    override fun onProviderDisabled(provider: String) { status = "GPS disabled; photos paused" }
    override fun onProviderEnabled(provider: String) {}
    @Deprecated("Legacy location callback")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}

    private val tick = object : Runnable {
        override fun run() {
            if (stopping) return
            try {
                val now = SystemClock.elapsedRealtime()
                if (lastGpsMs == 0L || now - lastGpsMs > 2000) status = "Waiting for a fresh GPS fix"
                if (inFlight != null && now > captureDeadline) {
                    fail("Camera stopped responding. Reopen the app to enable photos again."); return
                }
                // Do not advance slots until the previous JPEG has been received.
                if (ready && inFlight == null) {
                    val targets = planner.tick(now)
                    planner.encounters.forEach { ensureManifest(it) }
                    if (targets.isNotEmpty()) capture(targets)
                }
                planner.encounters.filter { it.finished && !published.contains(it.key) }.forEach { finishManifest(it) }
            } catch (e: Exception) { fail("Photo capture failed: ${e.message}"); return }
            handler.postDelayed(this, 100)
        }
    }

    private fun openCamera() {
        val manager = getSystemService(CameraManager::class.java)
        val facing = if (lens == "front") CameraCharacteristics.LENS_FACING_FRONT else CameraCharacteristics.LENS_FACING_BACK
        val id = manager.cameraIdList.firstOrNull {
            manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) == facing
        } ?: throw IllegalStateException("No $lens camera is available")
        val characteristics = manager.getCameraCharacteristics(id)
        realtimeSensorClock = characteristics.get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE) ==
            CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME
        orientation = characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 0
        val afModes = characteristics.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES) ?: intArrayOf()
        autofocusMode = if (afModes.contains(CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE))
            CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE else CaptureRequest.CONTROL_AF_MODE_OFF
        val config = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)!!
        val sizes = config.getOutputSizes(ImageFormat.JPEG).sortedBy { it.width.toLong() * it.height }
        val size = sizes.firstOrNull { it.width >= 1280 && it.width <= 1920 } ?: sizes.first()
        width = size.width; height = size.height
        jpeg = ImageReader.newInstance(width, height, ImageFormat.JPEG, 2).apply {
            setOnImageAvailableListener({ reader ->
                val image = reader.acquireNextImage() ?: return@setOnImageAvailableListener
                try {
                    val targets = inFlight ?: return@setOnImageAvailableListener
                    val exposureMs = if (realtimeSensorClock) image.timestamp / 1000000 else null
                    val actualCaptureAt = exposureMs?.plus(captureWallOffsetMs) ?: captureAt
                    val buffer = image.planes[0].buffer
                    val bytes = ByteArray(buffer.remaining()); buffer.get(bytes)
                    for (target in targets) {
                        val actualPhase = exposureMs?.let { planner.phaseAt(target.encounter, it) } ?: "uncertain"
                        val manifest = ensureManifest(target.encounter)
                        val folder = File(spool(this@PhoneEvidenceService), target.encounter.key).apply { mkdirs() }
                        val filename = "${target.phase}_${target.index}.jpg"
                        atomicWrite(File(folder, filename), bytes)
                        manifest.getJSONArray("photos").put(JSONObject().put("file", filename)
                            .put("phase", actualPhase).put("plannedPhase", target.phase)
                            .put("sensorTimestampNs", image.timestamp)
                            .put("timingSource", if (realtimeSensorClock) "sensor_realtime" else "callback_estimate")
                            .put("index", target.index).put("capturedAt", actualCaptureAt)
                            .put("width", width).put("height", height))
                        persist(target.encounter.key, manifest)
                        if (manifest.getJSONArray("photos").length() == 8) planner.finish(target.encounter, "captured 8 frames; inspect phase and timing quality")
                    }
                } catch (e: Exception) { fail("Could not save photo: ${e.message}") }
                finally { image.close(); inFlight = null }
            }, handler)
        }
        val yuvSize = config.getOutputSizes(ImageFormat.YUV_420_888).minByOrNull { kotlin.math.abs(it.width - 640) }!!
        analysis = ImageReader.newInstance(yuvSize.width, yuvSize.height, ImageFormat.YUV_420_888, 2).apply {
            setOnImageAvailableListener({ it.acquireLatestImage()?.close() }, handler)
        }
        manager.openCamera(id, object : CameraDevice.StateCallback() {
            override fun onOpened(value: CameraDevice) {
                if (stopping) { value.close(); return }
                camera = value; preview = PhoneEvidenceBridge.previewSurface; configureSession()
            }
            override fun onDisconnected(value: CameraDevice) { value.close(); fail("Camera disconnected; photos stopped") }
            override fun onError(value: CameraDevice, error: Int) { value.close(); fail("Camera unavailable ($error); photos stopped") }
        }, handler)
    }

    fun attachPreview(surface: Surface?) {
        handler.post {
            preview = surface
            if (!stopping && camera != null && inFlight == null) configureSession()
            else if (!stopping && camera != null) handler.postDelayed({ attachPreview(preview) }, 100)
        }
    }

    @Suppress("DEPRECATION")
    private fun configureSession() {
        try {
        val device = camera ?: return
        val reader = jpeg ?: return
        val stream = analysis ?: return
        val currentGeneration = ++generation
        ready = false
        session?.close(); session = null
        val output = mutableListOf(stream.surface, reader.surface)
        val visible = preview?.takeIf { it.isValid }
        if (visible != null) output.add(visible)
        device.createCaptureSession(output, object : CameraCaptureSession.StateCallback() {
            override fun onConfigured(value: CameraCaptureSession) {
                if (stopping || currentGeneration != generation) { value.close(); return }
                session = value
                try {
                    val request = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                        addTarget(stream.surface)
                        if (visible != null) addTarget(visible)
                        set(CaptureRequest.CONTROL_AF_MODE, autofocusMode)
                    }
                    value.setRepeatingRequest(request.build(), null, handler)
                    ready = true; status = "Camera ready; waiting for GPS"
                } catch (e: Exception) { fail("Camera preview failed: ${e.message}") }
            }
            override fun onConfigureFailed(value: CameraCaptureSession) {
                value.close()
                if (currentGeneration != generation || stopping) return
                fail("Camera stream configuration is unsupported on this phone")
            }
        }, handler)
        } catch (e: Exception) { fail("Could not configure camera: ${e.message}") }
    }

    private fun capture(targets: List<PhotoTarget>) {
        val device = camera ?: return
        val current = session ?: return
        val output = jpeg ?: return
        inFlight = targets
        captureAt = System.currentTimeMillis()
        captureWallOffsetMs = captureAt - SystemClock.elapsedRealtime()
        captureDeadline = SystemClock.elapsedRealtime() + 3000
        val request = device.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
            addTarget(output.surface)
            set(CaptureRequest.JPEG_QUALITY, 85.toByte())
            set(CaptureRequest.JPEG_ORIENTATION, (orientation + (if (lens == "front") -deviceOrientation else deviceOrientation) + 360) % 360)
            set(CaptureRequest.CONTROL_AF_MODE, autofocusMode)
        }
        current.capture(request.build(), object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureStarted(s: CameraCaptureSession, r: CaptureRequest, timestamp: Long, frameNumber: Long) {
                captureAt = System.currentTimeMillis()
            }
            override fun onCaptureFailed(s: CameraCaptureSession, r: CaptureRequest, failure: CaptureFailure) {
                fail("A camera frame failed; photo capture stopped")
            }
        }, handler)
    }

    private fun ensureManifest(event: PhotoEncounter): JSONObject = manifests.getOrPut(event.key) {
        activeKeys.add(event.key)
        JSONObject().put("key", event.key).put("tripId", tripId).put("roadEventId", event.hazard.id)
            .put("type", event.hazard.type).put("latitude", event.hazard.latitude).put("longitude", event.hazard.longitude)
            .put("startedAt", System.currentTimeMillis()).put("lens", lens).put("photos", JSONArray())
            .put("finished", false).put("outcome", "capturing").also { persist(event.key, it) }
    }
    private fun finishManifest(event: PhotoEncounter) {
        val manifest = ensureManifest(event)
        val count = manifest.getJSONArray("photos").length()
        val outcome = if (count != 8 && event.outcome == "complete") "incomplete: missing photos" else event.outcome
        manifest.put("finished", true).put("outcome", outcome).put("endedAt", System.currentTimeMillis())
        persist(event.key, manifest)
        published.add(event.key); activeKeys.remove(event.key)
    }
    private fun persist(key: String, manifest: JSONObject) {
        val folder = File(spool(this), key).apply { mkdirs() }
        atomicWrite(File(folder, "manifest.json"), manifest.toString().toByteArray())
    }
    private fun fail(message: String) {
        status = message
        if (::handler.isInitialized) handler.post { shutdown() } else stopSelf()
    }
    private fun shutdown() {
        if (stopping) return
        stopping = true; ready = false
        if (status.startsWith("Armed") || status.startsWith("Waiting") || status.startsWith("Starting") ||
            status.startsWith("Camera ready") || status.startsWith("GPS")) status = "Camera off"
        handler.removeCallbacks(tick)
        planner.stop()
        planner.encounters.filter { !published.contains(it.key) }.forEach {
            try { finishManifest(it) } catch (_: Exception) { /* Recover incomplete manifests on next launch. */ }
        }
        session?.close(); session = null
        camera?.close(); camera = null
        jpeg?.close(); jpeg = null
        analysis?.close(); analysis = null
        inFlight = null
        locationManager.removeUpdates(this)
        orientationListener?.disable()
        wakeLock?.let { if (it.isHeld) it.release() }; wakeLock = null
        @Suppress("DEPRECATION")
        stopForeground(true)
        stopSelf()
    }
    override fun onDestroy() {
        handler.post {
            shutdown()
            if (instance === this) instance = null
            worker.quitSafely()
        }
        super.onDestroy()
    }
    override fun onBind(intent: Intent?): IBinder? = null

    private fun notification(message: String): Notification {
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val stop = PendingIntent.getService(this, 1, Intent(this, PhoneEvidenceService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL) else @Suppress("DEPRECATION") Notification.Builder(this)
        return builder.setSmallIcon(R.mipmap.ic_launcher).setContentTitle("RideSense camera active")
            .setContentText(message).setOngoing(true).setContentIntent(open)
            .addAction(Notification.Action.Builder(null, "Stop photos", stop).build()).build()
    }

    companion object {
        const val ACTION_STOP = "com.example.ride_sensor_capture.STOP_PHOTOS"
        private const val CHANNEL = "ride_photo_evidence"
        private const val ID = 4202
        @Volatile var instance: PhoneEvidenceService? = null
        @Volatile var status = "Camera off"
        val activeKeys: MutableSet<String> = ConcurrentHashMap.newKeySet()
        fun spool(context: Context) = File(context.filesDir, "phone_evidence_spool").apply { mkdirs() }
        fun atomicWrite(file: File, bytes: ByteArray) {
            val temp = File(file.parentFile, "${file.name}.partial")
            java.io.FileOutputStream(temp).use { it.write(bytes); it.fd.sync() }
            if (!temp.renameTo(file)) throw java.io.IOException("Could not commit ${file.name}")
        }
    }
}
