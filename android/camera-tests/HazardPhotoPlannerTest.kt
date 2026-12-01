package com.example.ride_sensor_capture

fun main() {
    val hazard = PhotoHazard(1, "bump", 0.0, 0.0)
    fun fix(secondsBefore: Double, time: Long, accuracy: Double = 3.0, bearing: Double = 0.0) =
        PhotoFix(-secondsBefore * 10 / 111195.08, 0.0, 10.0, bearing, accuracy, time)
    fun planner() = HazardPhotoPlanner().apply { hazards = listOf(hazard) }
    var checks = 0
    fun verify(value: Boolean, message: String) { check(value) { message }; checks++ }
    run {
        val p = planner(); val shots = mutableListOf<PhotoTarget>()
        for (i in 0..120) {
            val t = i * 100L
            if (i % 5 == 0) p.updateFix(fix(6 - t / 1000.0, t))
            shots.addAll(p.tick(t))
        }
        verify(shots.count { it.phase == "before" } == 4, "four before frames")
        verify(shots.count { it.phase == "after" } == 4, "four after frames")
        verify(shots.map { it.encounter.key }.toSet().size == 1, "stable encounter identity")
        verify(p.encounters.single().outcome == "complete", "complete encounter")
    }
    run {
        val p = planner(); p.updateFix(fix(2.0, 0, accuracy = 40.0))
        verify(p.tick(0).isEmpty() && p.encounters.isEmpty(), "bad GPS rejected")
        p.updateFix(fix(2.0, 0)); verify(p.tick(3000).isEmpty(), "stale GPS rejected")
    }
    run {
        val p = planner(); p.updateFix(fix(2.0, 0, bearing = 180.0))
        verify(p.tick(0).isEmpty(), "behind rider rejected")
        p.updateFix(PhotoFix(-0.0002, 0.001, 10.0, 0.0, 3.0, 0))
        verify(p.tick(0).isEmpty(), "parallel road rejected")
    }
    run {
        val p = planner(); p.updateFix(fix(1.0, 0)); p.tick(0)
        verify(p.tick(1500).none { it.phase == "after" }, "extrapolation alone must not mark crossing")
        p.tick(21000)
        verify(p.encounters.single().outcome.startsWith("incomplete"), "GPS loss reports incomplete")
    }
    run {
        val p = planner(); p.updateFix(fix(2.0, 0)); p.tick(0)
        p.updateFix(fix(1.5, 500, bearing = 90.0)); p.tick(500)
        verify(p.encounters.single().outcome.contains("route changed"), "turn-away cancels capture")
    }
    run {
        val p = planner(); p.hazards = listOf(hazard, hazard.copy(id = 2))
        p.updateFix(fix(2.0, 0)); val photos = p.tick(0)
        verify(photos.size == 2 && photos.map { it.encounter.key }.toSet().size == 2, "overlapping events have distinct IDs")
        p.stop(); verify(p.encounters.all { it.finished }, "ride stop finalizes encounters")
        verify(p.tick(500).isEmpty(), "cooldown suppresses duplicates")
    }
    run {
        val p = planner(); p.hazards = listOf(hazard.copy(validUntilMs = 100))
        p.updateFix(fix(2.0, 200)); verify(p.tick(200).isEmpty(), "expired remote hazards cannot arm camera")
    }
    run {
        val p = planner(); p.updateFix(fix(2.0, 0)); p.tick(0)
        p.hazards = emptyList()
        verify(p.tick(500).isEmpty(), "withdrawn hazard stops armed encounter")
        verify(p.encounters.single().finished, "withdrawal finalizes encounter")
    }
    run {
        val p = planner(); p.hazards = listOf(hazard.copy(validUntilMs = 100))
        p.updateFix(fix(2.0, 0)); p.tick(0)
        verify(p.tick(500).isEmpty(), "expiry stops armed encounter")
        verify(p.encounters.single().finished, "expiry finalizes encounter")
    }
    run {
        val p = planner(); p.updateFix(fix(1.0, 0)); val e = p.tick(0).single().encounter
        verify(p.phaseAt(e, 0) == "before", "exposure before crossing")
        verify(p.phaseAt(e, 900) == "uncertain", "GPS uncertainty overlaps crossing")
        p.updateFix(fix(-1.0, 2000))
        verify(p.phaseAt(e, 2000) == "after", "delayed exposure reclassified after")
        verify(p.phaseAt(e, 5000) == "uncertain", "stale exposure fix is uncertain")
    }
    println("$checks planner assertions passed")
}
