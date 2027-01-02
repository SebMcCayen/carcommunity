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
    private val straight = Street(LatLng(12.07, 57.479), LatLng(12.07, 57.491), ref = "E6")
    private val crash = RoadAlert("a", IncidentType.ACCIDENT, ahead)
    private val camera = RoadAlert("camera", null, ahead, 180.0)

    @Test fun matchesDirectionAndWarningTime() {
        val road = RoadCorridor(fix, null, listOf(straight))
        assertEquals(445, road.match(crash)?.meters)
        assertNull(road.match(crash.copy(point = LatLng(12.07, 57.479))))
        assertNull(road.match(crash.copy(point = LatLng(12.071, 57.484))))
        assertNull(road.match(camera.copy(bearing = 0.0)))
        assertNotNull(road.match(camera))
        val slow = RoadCorridor(fix.copy(speed = 8.0), null, listOf(straight))
        assertNotNull(slow.match(crash))
        assertNull(slow.match(camera))
        assertFalse(fix.valid(now + 11_000))
        assertFalse(fix.copy(speed = 0.0).valid(now))
        assertFalse(fix.copy(accuracy = 100.0).valid(now))
    }

    @Test fun warningDistancesAndSoloDurationsByType() {
        val cases = listOf(
            Triple(IncidentType.ACCIDENT, 2250, 20_000L),
            Triple(IncidentType.ROAD_CLOSED, 2250, 20_000L),
            Triple(IncidentType.HAZARD, 1500, 15_000L),
            Triple(IncidentType.ROADWORK, 1875, 15_000L),
            Triple(IncidentType.POLICE, 1125, 15_000L),
            Triple(null, 1125, 15_000L),
        )
        for ((type, meters, duration) in cases) {
            checkBoundary(type, 25.0, meters)
            val queue = RoadAlertQueue()
            queue.update(listOf(crash.copy(type = type)), now)
            assertEquals(duration, queue.durationMs)
        }
        checkBoundary(IncidentType.ACCIDENT, 110 / 3.6, 2750)
        checkBoundary(IncidentType.ACCIDENT, 120 / 3.6, 3000)
        checkBoundary(IncidentType.ROAD_CLOSED, 40.0, 3000)
        checkBoundary(null, 2.0, 150)
    }

    private fun checkBoundary(type: IncidentType?, speed: Double, meters: Int) {
        fun point(m: Int) = LatLng(12.07, 57.48 + m / 111195.0)
        val route = listOf(0, 2050, 2200, 2400, 2700, 3200).map(::point)
        val roads = route.zipWithNext { a, b -> Street(a, b) }
        val driver = fix.copy(speed = speed)
        val inside = RoadAlert("alert", type, point(meters - 1))
        val outside = inside.copy(point = point(meters + 1))
        for (guidance in listOf(null, route)) {
            val corridor = RoadCorridor(driver, guidance, roads)
            assertEquals(meters - 1, corridor.match(inside)?.meters)
            assertNull(corridor.match(outside))
        }
        assertTrue(StreetTile.at(inside.point) in StreetTile.needed(driver, listOf(inside)))
        val distant = inside.copy(point = point(meters + 50))
        assertTrue(StreetTile.needed(driver, listOf(distant)).isEmpty())
    }

    @Test fun guidedRouteFollowsBendAndRejectsOtherRoad() {
        val bend = LatLng(12.07, 57.482)
        val end = LatLng(12.074, 57.482)
        val roads = listOf(Street(fix.point, bend), Street(bend, end), Street(bend, ahead))
        val guidance = RoadCorridor(fix, listOf(fix.point, bend, bend, end), roads)
        assertNotNull(guidance.match(crash.copy(point = end)))
        assertNull(guidance.match(crash))
        assertNull(RoadCorridor(fix, emptyList(), roads).match(crash))
    }

    @Test fun rejectsParallelRoadBridgeWrongDirectionAndMissingData() {
        val parallel = Street(LatLng(12.0702,57.479), LatLng(12.0702,57.491))
        val bridge = Street(LatLng(12.065,57.484), LatLng(12.075,57.484), level = "bridge")
        val roads = listOf(straight, parallel, bridge)
        for (route in listOf(null, listOf(straight.a,straight.b))) {
            val path = RoadCorridor(fix, route, roads)
            assertNull(path.match(crash.copy(point = LatLng(12.0702,57.483))))
            assertNull(path.match(crash))
            assertNull(path.match(crash.copy(point = LatLng(12.07,57.483), road = "E20")))
            assertNotNull(path.match(crash.copy(point = LatLng(12.07,57.483))))
        }
        assertNull(RoadCorridor(fix, null, emptyList()).match(crash))
        assertNull(RoadCorridor(fix, null, listOf(Street(straight.b, straight.a, oneWay = true))).match(crash))
    }

    @Test fun followsCurveAndOnlyTakesExitWithGuidance() {
        val fork = LatLng(12.07,57.482)
        val end = LatLng(12.074,57.484)
        val exit = LatLng(12.07,57.485)
        val roads = listOf(Street(fix.point,fork,ref="E6"), Street(fork,end,ref="E6"),
            Street(fork,exit,kind="motorway_link"))
        val free = RoadCorridor(fix, null, roads)
        val matched = requireNotNull(free.match(crash.copy(point = end)))
        assertTrue(matched.meters in 545..552)
        assertEquals(matched.meters / fix.speed, matched.seconds, 0.05)
        assertNull(free.match(crash.copy(point = exit)))
        assertNotNull(RoadCorridor(fix, listOf(fix.point,fork,exit), roads).match(crash.copy(point = exit)))
        val split = roads.take(2) + Street(fork,LatLng(12.066,57.484),ref="E6")
        assertNull(RoadCorridor(fix, null, split).match(crash.copy(point = end)))
    }

    @Test fun vectorTileClipsBuffersAndJoinsRoadAcrossBoundary() {
        // MVT road layers containing the two buffered halves of a one-way E6 bridge.
        val west = StreetTile(8740,5000).decode(java.util.Base64.getDecoder().decode("Gmd4AgoEcm9hZBIXEggAAAEBAgIDAxgCIgkJ6DmAIAqEBwAaBWNsYXNzGgNyZWYaBm9uZXdheRoJc3RydWN0dXJlIgoKCG1vdG9yd2F5IgQKAkU2IgYKBHRydWUiCAoGYnJpZGdlKIAg")).single()
        val east = StreetTile(8741,5000).decode(java.util.Base64.getDecoder().decode("GmZ4AgoEcm9hZBIWEggAAAEBAgIDAxgCIggJY4AgCrwFABoFY2xhc3MaA3JlZhoGb25ld2F5GglzdHJ1Y3R1cmUiCgoIbW90b3J3YXkiBAoCRTYiBgoEdHJ1ZSIICgZicmlkZ2UogCA=")).single()
        assertEquals(west.b, east.a)
        assertTrue(east.oneWay)
        assertEquals("E6", east.ref)
        assertEquals("bridge", east.level)
        val path = RoadCorridor(fix.copy(point = west.a, heading = 90.0), null, listOf(west, east))
        assertNotNull(path.match(crash.copy(point = east.b)))
        assertTrue(runCatching { StreetTile(0,0).decode(byteArrayOf(26,99)) }.isFailure)
        assertTrue(StreetTile.needed(fix, emptyList()).isEmpty())
        val slow = fix.copy(speed = 3.0)
        assertTrue(StreetTile.needed(slow, listOf(crash)).isEmpty())
        assertTrue(StreetTile.needed(slow, listOf(crash), crash.id).isNotEmpty())
    }

    @Test fun deadlinesRotateThreeAlertsBeforePassingAtNinetyKph() {
        val queue = RoadAlertQueue()
        val police = RoadAlert("p", IncidentType.POLICE, ahead)
        fun tick(t: Int) {
            queue.update(listOf(crash.copy(seconds = 36.0-t), camera.copy(seconds = 20.0-t),
                police.copy(seconds = 8.0-t)).filter { it.seconds > 0 }, now + t * 1000)
        }
        tick(0)
        assertEquals("p", queue.current?.id)
        assertEquals(2, queue.pending)
        assertEquals(5000L, queue.durationMs)
        tick(1)
        assertEquals("p", queue.current?.id)
        tick(5)
        assertEquals(camera.id, queue.current?.id)
        assertEquals(1, queue.pending)
        assertEquals(8000L, queue.durationMs)
        tick(13)
        assertEquals(crash.id, queue.current?.id)
        assertEquals(0, queue.pending)
        assertEquals(20_000L, queue.durationMs)
        tick(32)
        assertEquals(crash.id, queue.current?.id)
        tick(33)
        assertNull(queue.current)
    }

    @Test fun newDeadlineShortensExistingSignAndStaleReportsLeaveTheCount() {
        val queue = RoadAlertQueue()
        queue.update(listOf(camera), now)
        val nearby = crash.copy(id = "p", type = IncidentType.POLICE, seconds = 9.0)
        queue.update(listOf(camera,nearby,nearby), now + 1000)
        assertEquals(1, queue.pending)
        assertEquals(5000L, queue.durationMs)
        queue.update(listOf(camera), now + 2000)
        assertEquals(0, queue.pending)
        queue.update(listOf(camera,nearby), now + 6000)
        assertEquals("p", queue.current?.id)
        queue.update(listOf(nearby,crash), now + 7000)
        assertEquals(crash.id,queue.current?.id)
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
        queue.update(listOf(camera, another), now + 7_000)
        assertEquals(now, queue.shownAt)
        queue.update(listOf(camera, another), now + 8_000)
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
