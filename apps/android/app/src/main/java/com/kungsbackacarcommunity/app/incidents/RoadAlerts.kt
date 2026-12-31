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
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.roundToInt
import kotlin.math.sin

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
) {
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
                if (driver != null && (abs(camera.latitude - driver.latitude) >= 0.02 ||
                        abs(camera.longitude - driver.longitude) >= 0.06)) continue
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

/** Tangent-plane metres. Null route means free driving, an empty route means guidance is still loading. */
internal class RoadCorridor(private val fix: AlertFix, route: List<LatLng>?) {
    private data class Vector(val east: Double, val north: Double) {
        val length get() = hypot(east, north)
        val heading get() = Math.toDegrees(atan2(east, north))
        fun dot(other: Vector) = east * other.east + north * other.north
        operator fun minus(other: Vector) = Vector(east - other.east, north - other.north)
    }

    private data class Segment(val start: Vector, val axis: Vector, val offset: Double) {
        fun project(point: Vector): Pair<Double, Double> {
            val delta = point - start
            val t = (delta.dot(axis) / axis.dot(axis)).coerceIn(0.0, 1.0)
            val gap = hypot(delta.east - t * axis.east, delta.north - t * axis.north)
            return (offset + t * axis.length) to gap
        }
    }

    private val eastScale = 111195 * cos(Math.toRadians(fix.point.latitude))
    private fun vector(point: LatLng) = Vector((point.longitude - fix.point.longitude) * eastScale,
        (point.latitude - fix.point.latitude) * 111195)
    private fun aligned(a: Double, b: Double) = cos(Math.toRadians(a - b)) > 0.5
    private val segments = route?.let { remaining(it) }

    private fun remaining(route: List<LatLng>): List<Segment> {
        val origin = Vector(0.0, 0.0)
        var closest = 45.0
        var index = -1
        var along = 0.0
        for (i in 1 until route.size) {
            val start = vector(route[i - 1])
            val axis = vector(route[i]) - start
            if (axis.length <= 0.1 || !aligned(axis.heading, fix.heading)) continue
            val (distance, gap) = Segment(start, axis, 0.0).project(origin)
            if (gap < closest) {
                closest = gap
                index = i
                along = distance
            }
        }
        if (index < 0) return emptyList()
        return buildList {
            var offset = -along
            for (i in index until route.size) {
                val start = vector(route[i - 1])
                val axis = vector(route[i]) - start
                if (axis.length <= 0.1) continue
                add(Segment(start, axis, offset))
                offset += axis.length
                if (offset > 2040) break
            }
        }
    }

    fun match(item: RoadAlert, active: Boolean = false): RoadAlert? {
        val point = vector(item.point)
        val range = if (active) 2000.0 else (fix.speed * 45).coerceIn(150.0, 2000.0)
        if (!point.length.isFinite() || point.length > range + 25) return null
        var distance: Double
        var course = fix.heading
        if (segments != null) {
            var gap = 22.0
            distance = -1.0
            for (segment in segments) {
                val (along, separation) = segment.project(point)
                if (separation < gap) {
                    gap = separation
                    distance = along
                    course = segment.axis.heading
                }
            }
        } else {
            val radians = Math.toRadians(course)
            distance = point.east * sin(radians) + point.north * cos(radians)
            val lateral = abs(point.east * cos(radians) - point.north * sin(radians))
            if (lateral > minOf(32.0, 12 + distance * 0.025)) return null
        }
        if (distance <= 0 || distance > range) return null
        // Trafikverket Bearing points from camera towards approaching traffic.
        if (item.bearing != null && !aligned(item.bearing, course + 180)) return null
        return item.copy(meters = distance.roundToInt().coerceAtLeast(1))
    }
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

    fun dismiss() { current = null }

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
        current = current?.let { active ->
            matches.firstOrNull { it.id == active.id && now - shownAt < 15_000 }
        }
        val next = matches.filter { it.priority < (current?.priority ?: Int.MAX_VALUE) && digest(it.id) !in seen }
            .minWithOrNull(compareBy({ it.priority }, { it.meters }, { it.id }))
        if (next != null) {
            current = next
            shownAt = now
            seen.add(digest(next.id))
            seen.addAll(next.pairedPinIds.map(::digest))
        }
        if (before != seen.size || lastMoving - saved > 60_000) {
            saved = lastMoving
            store?.edit()?.putStringSet(key, seen.toSet())?.putLong(key + ".moving", saved)?.apply()
        }
    }
}
