package com.example.ride_sensor_capture

import java.util.UUID
import kotlin.math.*

/** GPS estimates only: these encounters never assert that a hazard was verified. */
data class PhotoHazard(val id: Long, val type: String, val latitude: Double, val longitude: Double, val validUntilMs: Long = Long.MAX_VALUE)
data class PhotoFix(val latitude: Double, val longitude: Double, val speed: Double,
    val bearing: Double, val accuracy: Double, val elapsedMs: Long)
data class PhotoTarget(val encounter: PhotoEncounter, val phase: String, val index: Int)
class PhotoEncounter(val hazard: PhotoHazard, val bearing: Double, val startedMs: Long,
    val key: String = UUID.randomUUID().toString()) {
    var before = 0
    var after = 0
    var lastPhotoMs = Long.MIN_VALUE / 2
    var crossed = false
    var finished = false
    var outcome = "capturing"
}

/** Independent of Flutter timers: advances on the Android camera service's worker. */
class HazardPhotoPlanner {
    var hazards: List<PhotoHazard> = emptyList()
    val encounters = mutableListOf<PhotoEncounter>()
    private var fix: PhotoFix? = null
    private val lastEncounter = mutableMapOf<Long, Long>()

    fun updateFix(value: PhotoFix) { fix = value }

    fun tick(nowMs: Long): List<PhotoTarget> {
        val current = fix
        val valid = current != null && nowMs - current.elapsedMs in 0..2000 &&
            current.accuracy.isFinite() && current.accuracy in 0.0..20.0 &&
            current.speed.isFinite() && current.speed in 1.5..60.0 && current.bearing.isFinite()
        for (event in encounters.filter { !it.finished }) {
            val active = hazards.firstOrNull { it.id == event.hazard.id }
            if (active == null || nowMs > active.validUntilMs) {
                finish(event, "incomplete: hazard removed or expired")
                continue
            }
            if (nowMs - event.startedMs > 20000) finish(event, "incomplete: crossing not captured")
        }
        if (!valid) return emptyList()
        val f = current!!
        for (hazard in hazards) {
            if (nowMs > hazard.validUntilMs) continue
            if (encounters.any { !it.finished && it.hazard.id == hazard.id }) continue
            if (nowMs - (lastEncounter[hazard.id] ?: -120000L) < 120000L) continue
            val (along, across) = offsets(f, hazard, f.bearing)
            val eta = along / f.speed
            // Reject hazards behind the rider and off the projected road corridor.
            if (eta in 0.2..6.0 && abs(across) <= 12.0) {
                encounters.add(PhotoEncounter(hazard, f.bearing, nowMs))
                lastEncounter[hazard.id] = nowMs
            }
        }
        val result = mutableListOf<PhotoTarget>()
        for (event in encounters.filter { !it.finished }) {
            val headingDelta = abs((f.bearing - event.bearing + 540) % 360 - 180)
            val (alongAtFix, across) = offsets(f, event.hazard, event.bearing)
            if (abs(across) > 25 || headingDelta > 65) {
                finish(event, "incomplete: route changed")
                continue
            }
            val along = alongAtFix - f.speed * (nowMs - f.elapsedMs) / 1000.0
            val seconds = along / f.speed
            // Require a real GPS fix beyond the crossing before labeling any photo After.
            if (alongAtFix <= 0) event.crossed = true
            if (seconds < -4) {
                finish(event, if (event.before == 4 && event.after == 4) "complete" else "incomplete: missed frames")
                continue
            }
            if (nowMs - event.lastPhotoMs < 500) continue
            if (!event.crossed && seconds in 0.15..3.0 && event.before < 4) {
                result.add(PhotoTarget(event, "before", ++event.before))
                event.lastPhotoMs = nowMs
            } else if (event.crossed && seconds <= -0.15 && event.after < 4) {
                result.add(PhotoTarget(event, "after", ++event.after))
                event.lastPhotoMs = nowMs
            }
        }
        return result
    }

    fun phaseAt(event: PhotoEncounter, exposureMs: Long): String {
        val f = fix ?: return "uncertain"
        val age = exposureMs - f.elapsedMs
        if (age !in 0..2000 || event.finished || !f.accuracy.isFinite()) return "uncertain"
        val (alongAtFix, across) = offsets(f, event.hazard, event.bearing)
        if (abs(across) > 25) return "uncertain"
        val along = alongAtFix - f.speed * age / 1000.0
        return if (along > f.accuracy) "before"
            else if (alongAtFix < -f.accuracy && along < -f.accuracy) "after"
            else "uncertain"
    }

    fun stop() { encounters.filter { !it.finished }.forEach { finish(it, "incomplete: camera stopped") } }
    fun finish(event: PhotoEncounter, reason: String) { event.finished = true; event.outcome = reason }

    private fun offsets(f: PhotoFix, h: PhotoHazard, bearing: Double): Pair<Double, Double> {
        val north = Math.toRadians(h.latitude - f.latitude) * 6371008.8
        val east = Math.toRadians(h.longitude - f.longitude) * 6371008.8 * cos(Math.toRadians(f.latitude))
        val angle = Math.toRadians(bearing)
        return Pair(north * cos(angle) + east * sin(angle), east * cos(angle) - north * sin(angle))
    }
}
