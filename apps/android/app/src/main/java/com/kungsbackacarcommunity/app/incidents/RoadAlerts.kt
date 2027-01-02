package com.kungsbackacarcommunity.app.incidents

import android.content.SharedPreferences
import com.kungsbackacarcommunity.app.navigation.LatLng
import com.kungsbackacarcommunity.app.police.PoliceMapMarkers
import com.kungsbackacarcommunity.app.police.PoliceReport
import com.kungsbackacarcommunity.app.roadcameras.ROAD_CAMERA_MARKER_PREFIX
import com.kungsbackacarcommunity.app.roadcameras.RoadCamera
import com.kungsbackacarcommunity.app.roadcameras.RoadCameraType
import com.kungsbackacarcommunity.app.shell.MapPoint
import com.kungsbackacarcommunity.app.shell.MapSurface
import java.security.MessageDigest
import kotlin.math.abs

private val routeNumber = Regex("""\b(E\s?[0-9]{1,3}|(?:väg|road|rv)\s+[0-9]{1,4})\b""", RegexOption.IGNORE_CASE)
private fun roadNumber(text: String?) = text?.let { routeNumber.find(it)?.value?.uppercase()?.replace("E ", "E") }

data class RoadAlert(
    val id: String,
    val type: IncidentType?, // null is a fixed speed camera
    val point: LatLng,
    val bearing: Double? = null,
    val road: String? = null,
    val meters: Int = 0,
    val pairedPinIds: List<String> = emptyList(),
    val seconds: Double = Double.POSITIVE_INFINITY,
) {
    companion object {
        const val MAX_DISTANCE_METERS = 3000.0
        // Allow for travel between 15-second feed refreshes at motorway speeds.
        const val MIN_FETCH_RADIUS_METERS = MAX_DISTANCE_METERS + 600.0
    }

    private val leadSeconds get() = when (type) {
        IncidentType.ACCIDENT, IncidentType.ROAD_CLOSED -> 90
        IncidentType.HAZARD -> 60
        IncidentType.ROADWORK -> 75
        IncidentType.POLICE, null -> 45
    }

    // Slowing down should not hide a sign already on screen.
    fun rangeMeters(speed: Double, active: Boolean) =
        if (active) MAX_DISTANCE_METERS else (speed * leadSeconds).coerceIn(150.0, MAX_DISTANCE_METERS)

    val priority get() = when (type) {
        IncidentType.ACCIDENT, IncidentType.ROAD_CLOSED -> 0
        IncidentType.HAZARD -> 1
        IncidentType.ROADWORK -> 2
        IncidentType.POLICE, null -> 3
    }

    fun showOnMap(surface: MapSurface) {
        surface.centerOn(MapPoint(point.longitude, point.latitude))
        surface.emitIncidentTap(id)
    }
}

internal data class AlertSources(
    val uid: String,
    val trafficEnabled: Boolean,
    val incidents: List<Incident>,
    val police: List<PoliceReport>,
    val cameras: List<RoadCamera>,
    val speedEnabled: Boolean,
) {
    fun candidates(now: Long, driver: LatLng? = null): List<RoadAlert> = buildList {
        if (trafficEnabled) {
            val live = police.filter { !it.mine && it.isLiveAt(now) }
            val paired = mutableSetOf<String>()
            for (incident in incidents) {
                val pinIds = if (incident.type == IncidentType.POLICE) {
                    val epsilon = PoliceMapMarkers.INCIDENT_COINCIDENCE_EPSILON_DEG
                    live.filter { abs(incident.latitude - it.latitude) <= epsilon &&
                        abs(incident.longitude - it.longitude) <= epsilon }
                        .map { PoliceMapMarkers.POLICE_MARKER_ID_PREFIX + it.id }
                } else emptyList()
                paired.addAll(pinIds)
                if (incident.reportedCleared || incident.reporterUid == uid) continue
                add(RoadAlert(incident.id, incident.type, LatLng(incident.longitude, incident.latitude),
                    road = roadNumber(incident.note), pairedPinIds = pinIds))
            }
            for (pin in live) {
                val id = PoliceMapMarkers.POLICE_MARKER_ID_PREFIX + pin.id
                if (id !in paired) add(RoadAlert(id, IncidentType.POLICE, LatLng(pin.longitude, pin.latitude)))
            }
        }
        if (speedEnabled) {
            for (camera in cameras) {
                if (camera.type != RoadCameraType.Speed) continue
                if (driver != null && (abs(camera.latitude - driver.latitude) >= 0.03 ||
                        abs(camera.longitude - driver.longitude) >= 0.10)) continue
                add(RoadAlert(ROAD_CAMERA_MARKER_PREFIX + camera.id, null,
                    LatLng(camera.longitude, camera.latitude), camera.direction, roadNumber(camera.name)))
            }
        }
    }

    fun resolve(alert: RoadAlert, now: Long) =
        candidates(now, alert.point).firstOrNull { it.id == alert.id && it.point == alert.point }
}

internal data class AlertFix(val point: LatLng, val heading: Double, val speed: Double, val accuracy: Double, val time: Long) {
    fun valid(now: Long) = now - time in -2000L..10000L && accuracy in 0.0..35.0 &&
        speed in 2.0..100.0 && heading in 0.0..360.0 &&
        point.latitude in -90.0..90.0 && point.longitude in -180.0..180.0
}

/** Per-account display history. Never persist positions, bearings or route geometry. */
internal class RoadAlertQueue(private val store: SharedPreferences? = null, uid: String = "") {
    private fun digest(value: String) = MessageDigest.getInstance("SHA-256")
        .digest(value.toByteArray()).joinToString("") { (it.toInt() and 255).toString(16).padStart(2, '0') }
    private val key = digest(uid)
    private val seen = store?.getStringSet(key, null)?.toMutableSet() ?: mutableSetOf()
    private var lastMoving = store?.getLong(key + ".moving", 0) ?: 0L
    private var saved = lastMoving
    var current: RoadAlert? = null
        private set
    var shownAt = 0L
        private set

    var durationMs = 15_000L
        private set
    var pending = 0
        private set
    private var waiting = emptySet<String>()
    fun dismiss() { current = null; pending = 0; waiting = emptySet() }

    // Seconds of advance for severity. A close deadline always wins over a distant one.
    private val order = compareBy<RoadAlert>(
        { if (it.seconds <= 10) 0 else 1 },
        { if (it.seconds <= 10) it.seconds else it.seconds - (3 - it.priority) * 3 },
        { it.priority }, { it.meters }, { it.id },
    )

    fun update(matches: List<RoadAlert>, now: Long) {
        if (now - lastMoving !in 0L until 1_800_000L) {
            seen.clear()
            current = null
        }
        lastMoving = now
        // The two feeds refresh independently. Remember both IDs even if a pin came first.
        val before = seen.size
        for (item in matches) {
            if (item.pairedPinIds.isEmpty()) continue
            val keys = (item.pairedPinIds + item.id).map(::digest)
            if (keys.any { it in seen }) seen.addAll(keys)
        }
        val available = matches.distinctBy { it.id }.filter { digest(it.id) !in seen }.sortedWith(order)
        val active = current?.let { previous ->
            matches.firstOrNull { it.id == previous.id && now - shownAt < durationMs }
        }
        // Only a newly arriving emergency interrupts. Already queued emergencies
        // must not steal the short slot deliberately given to a closer warning.
        val next = if (active == null) available.firstOrNull() else available.firstOrNull {
            it.priority == 0 && active.priority > 0 && it.id !in waiting
        }
        current = next ?: active
        if (next != null) {
            shownAt = now
            durationMs = if (next.priority == 0) 20_000L else 15_000L
            seen.add(digest(next.id))
            seen.addAll(next.pairedPinIds.map(::digest))
        }
        val remaining = available.filter { digest(it.id) !in seen }
        waiting = remaining.mapTo(mutableSetOf()) { it.id }
        pending = waiting.size
        if (pending > 0) {
            val deadline = remaining.minOf { it.seconds }
            val slot = (deadline - 5).coerceIn(5.0, if (pending > 1) 5.0 else 8.0)
            durationMs = minOf(durationMs, (slot * 1000).toLong())
            if (next == null && now - shownAt >= durationMs) {
                current = null
                update(matches, now)
                return
            }
        }
        if (before != seen.size || lastMoving - saved > 60_000) {
            saved = lastMoving
            store?.edit()?.putStringSet(key, seen.toSet())?.putLong(key + ".moving", saved)?.apply()
        }
    }
}
