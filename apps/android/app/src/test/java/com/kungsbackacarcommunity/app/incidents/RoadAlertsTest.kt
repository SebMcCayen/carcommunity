package com.kungsbackacarcommunity.app.incidents

import com.kungsbackacarcommunity.app.navigation.LatLng
import com.kungsbackacarcommunity.app.police.PoliceReport
import com.kungsbackacarcommunity.app.roadcameras.RoadCamera
import com.kungsbackacarcommunity.app.roadcameras.RoadCameraType
import org.junit.Assert.*
import org.junit.Test

class RoadAlertsTest {
    private val now = 1_800_000_000_000L
    private val fix = AlertFix(LatLng(12.07, 57.48), 0.0, 20.0, 5.0, now)
    private val ahead = LatLng(12.07, 57.484)
    private val crash = RoadAlert("a", IncidentType.ACCIDENT, ahead)
    private val camera = RoadAlert("camera", null, ahead, 180.0)

    @Test fun matchesDirectionAndWarningTime() {
        val road = RoadCorridor(fix, null)
        assertEquals(445, road.match(crash)?.meters)
        assertNull(road.match(crash.copy(point = LatLng(12.07, 57.479))))
        assertNull(road.match(crash.copy(point = LatLng(12.071, 57.484))))
        assertNull(road.match(camera.copy(bearing = 0.0)))
        assertNotNull(road.match(camera))
        assertNull(RoadCorridor(fix.copy(speed = 8.0), null).match(crash))
        assertFalse(fix.valid(now + 11_000))
        assertFalse(fix.copy(speed = 0.0).valid(now))
        assertFalse(fix.copy(accuracy = 100.0).valid(now))
    }

    @Test fun guidedRouteFollowsBendAndRejectsOtherRoad() {
        val bend = LatLng(12.07, 57.482)
        val end = LatLng(12.074, 57.482)
        val guidance = RoadCorridor(fix, listOf(fix.point, bend, end))
        assertNotNull(guidance.match(crash.copy(point = end)))
        assertNull(guidance.match(crash))
        assertNull(RoadCorridor(fix, emptyList()).match(crash))
    }

    @Test fun layerGatesAndExactMarkerIds() {
        val accident = Incident("accident", IncidentType.ACCIDENT, 12.07, 57.482, "E 6 norrut")
        val pin = PoliceReport("police", 57.481, 12.07, "convoy", "2030-01-01T00:00:00Z")
        val cameras = RoadCameraType.entries.map { RoadCamera(it.wire, it, "E6", 57.484, 12.07, 180.0) }
        val sources = AlertSources("me", true, listOf(accident,
            accident.copy(id = "mine", reporterUid = "me"), accident.copy(id = "cleared", reportedCleared = true)),
            listOf(pin, pin.copy(id = "mine", mine = true), pin.copy(id = "expired", expiresAtIso = null)), cameras, true)
        val items = sources.candidates(now)
        assertEquals(listOf("accident", "police:police", "road-camera:speed"), items.map { it.id })
        assertEquals("E6", items.first().road)
        assertEquals(listOf(items.last()), sources.copy(trafficEnabled = false).candidates(now))
        assertEquals(items.take(2), sources.copy(speedEnabled = false).candidates(now))
        assertNull(sources.copy(incidents = emptyList()).resolve(items.first(), now))
        val twin = accident.copy(type = IncidentType.POLICE, latitude = pin.latitude)
        assertEquals(1, sources.copy(incidents = listOf(twin), speedEnabled = false).candidates(now).size)
    }

    @Test fun policePinAndIncidentArrivingOnDifferentPollsWarnOnce() {
        val pin = PoliceReport("pin", 57.484, 12.07, "manual", "2030-01-01T00:00:00Z")
        val sources = AlertSources("me", true, emptyList(), listOf(pin), emptyList(), false)
        val incident = Incident("report", IncidentType.POLICE, 12.07, 57.484)
        val both = sources.copy(incidents = listOf(incident))
        val queue = RoadAlertQueue()
        queue.update(sources.candidates(now), now)
        assertEquals("police:pin", queue.current?.id)
        queue.dismiss()
        queue.update(both.candidates(now), now + 1000)
        assertNull(queue.current)
        queue.update(both.copy(police = emptyList()).candidates(now), now + 2000)
        assertNull(queue.current)
        queue.update(sources.copy(police = listOf(pin.copy(id = "new"))).candidates(now), now + 3000)
        assertEquals("police:new", queue.current?.id)
    }

    @Test fun queueExpiresPreemptsAndSuppressesDetours() {
        val queue = RoadAlertQueue()
        val another = camera.copy(id = "z")
        queue.update(listOf(camera, another), now)
        assertEquals(camera, queue.current)
        queue.update(listOf(camera, another), now + 14_000)
        assertEquals(now, queue.shownAt)
        queue.update(listOf(camera, another), now + 15_000)
        assertEquals(another, queue.current)
        queue.update(listOf(another, crash), now + 16_000)
        assertEquals(crash, queue.current)
        queue.update(emptyList(), now + 17_000)
        queue.update(listOf(camera, another, crash), now + 90_000)
        assertNull(queue.current)
        queue.update(listOf(camera), now + 1_900_000)
        assertEquals(camera, queue.current)
    }
}
