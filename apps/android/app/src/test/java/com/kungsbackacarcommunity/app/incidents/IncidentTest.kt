package com.kungsbackacarcommunity.app.incidents

import com.kungsbackacarcommunity.app.navigation.LatLng
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** A recording fake [IncidentRepository] for controller tests. */
private class FakeIncidentRepository(
    private val nearby: List<Incident> = emptyList(),
    private val reportError: Throwable? = null,
    private val confirmError: Throwable? = null,
    private val confirmResult: IncidentConfirmResult = IncidentConfirmResult(1, false),
    private val clearError: Throwable? = null,
    private val clearResult: IncidentClearResult =
        IncidentClearResult(1, 0, reportedCleared = true, removed = false, alreadyVoted = false),
) : IncidentRepository {
    val reported = mutableListOf<Triple<IncidentType, LatLng, String?>>()
    val confirmed = mutableListOf<String>()
    val clearVotes = mutableListOf<Pair<String, IncidentClearFix>>()
    var listNearbyCalls = 0
        private set

    /** The centre of the most recent [listNearby], so tests can pin WHERE the poll queried. */
    var lastCenter: LatLng? = null
        private set

    /** The radius of the most recent [listNearby], so tests can pin HOW WIDE the poll queried. */
    var lastRadius: Double? = null
        private set

    override suspend fun report(type: IncidentType, location: LatLng, note: String?): Incident {
        reportError?.let { throw it }
        reported += Triple(type, location, note)
        // Mirrors the real callable, which answers with the created incident.
        return Incident(
            id = "reported-${reported.size}",
            type = type,
            longitude = location.longitude,
            latitude = location.latitude,
            note = note,
            source = "user",
        )
    }

    override suspend fun listNearby(center: LatLng, radiusMeters: Double): List<Incident> {
        listNearbyCalls += 1
        lastCenter = center
        lastRadius = radiusMeters
        return nearby
    }

    override suspend fun remove(incidentId: String) = Unit

    override suspend fun confirm(incidentId: String): IncidentConfirmResult {
        confirmed += incidentId
        confirmError?.let { throw it }
        return confirmResult
    }

    override suspend fun reportCleared(
        incidentId: String,
        fix: IncidentClearFix,
    ): IncidentClearResult {
        clearVotes += incidentId to fix
        clearError?.let { throw it }
        return clearResult
    }
}

class IncidentTypeTest {
    @Test
    fun `wire values match the backend enum`() {
        assertEquals("accident", IncidentType.ACCIDENT.wire)
        assertEquals("roadwork", IncidentType.ROADWORK.wire)
        assertEquals("hazard", IncidentType.HAZARD.wire)
        assertEquals("police", IncidentType.POLICE.wire)
        assertEquals("road_closed", IncidentType.ROAD_CLOSED.wire)
    }

    @Test
    fun `fromWire round-trips and rejects unknowns`() {
        for (type in IncidentType.entries) {
            assertEquals(type, IncidentType.fromWire(type.wire))
        }
        assertNull(IncidentType.fromWire("nope"))
        assertNull(IncidentType.fromWire(null))
    }
}

class IncidentResponseParserTest {
    @Test
    fun `parses well-formed rows and drops malformed ones`() {
        val data =
            mapOf(
                "incidents" to
                    listOf(
                        mapOf(
                            "id" to "a",
                            "type" to "roadwork",
                            "latitude" to 57.5,
                            "longitude" to 12.0,
                            "note" to "Vägarbete",
                            "source" to "user",
                        ),
                        // Unknown type → dropped.
                        mapOf("id" to "b", "type" to "meteor", "latitude" to 1.0, "longitude" to 2.0),
                        // Missing coordinate → dropped.
                        mapOf("id" to "c", "type" to "police", "latitude" to 1.0),
                        // Trafikverket source preserved.
                        mapOf(
                            "id" to "d",
                            "type" to "accident",
                            "latitude" to 59.3,
                            "longitude" to 18.0,
                            "source" to "trafikverket",
                        ),
                    ),
            )
        val incidents = IncidentResponseParser.parseListNearby(data)
        assertEquals(2, incidents.size)
        assertEquals(IncidentType.ROADWORK, incidents[0].type)
        assertEquals("Vägarbete", incidents[0].note)
        assertEquals("trafikverket", incidents[1].source)
    }

    @Test
    fun `returns empty for null or shapeless payloads`() {
        assertTrue(IncidentResponseParser.parseListNearby(null).isEmpty())
        assertTrue(IncidentResponseParser.parseListNearby(mapOf("incidents" to "nope")).isEmpty())
        assertTrue(IncidentResponseParser.parseListNearby(emptyMap()).isEmpty())
    }

    /**
     * `incidents-report` answers with the created incident view itself (an
     * unwrapped row), which the reporter's own marker is drawn from.
     */
    @Test
    fun `parses the report payload into the created incident`() {
        val data: Map<String, Any?> =
            mapOf(
                "id" to "new1",
                "type" to "police",
                "latitude" to 57.4874,
                "longitude" to 12.0757,
                "note" to "Kontroll",
                "source" to "user",
            )
        val incident = IncidentResponseParser.parseIncident(data)
        assertEquals("new1", incident?.id)
        assertEquals(IncidentType.POLICE, incident?.type)
        assertEquals(57.4874, incident?.latitude ?: 0.0, 1e-9)
        assertEquals(12.0757, incident?.longitude ?: 0.0, 1e-9)
        assertEquals("Kontroll", incident?.note)
    }

    @Test
    fun `report payload that is null or malformed parses to null`() {
        assertNull(IncidentResponseParser.parseIncident(null))
        assertNull(IncidentResponseParser.parseIncident(emptyMap()))
        // Missing coordinate.
        assertNull(IncidentResponseParser.parseIncident(mapOf("id" to "x", "type" to "police")))
        // Unknown type.
        assertNull(
            IncidentResponseParser.parseIncident(
                mapOf("id" to "x", "type" to "meteor", "latitude" to 1.0, "longitude" to 2.0),
            ),
        )
    }
}

class IncidentPaletteTest {
    @Test
    fun `every type has a distinct opaque colour`() {
        val colors = IncidentType.entries.map { IncidentPalette.colorArgb(it) }
        assertEquals(colors.size, colors.toSet().size) // all distinct
        colors.forEach { assertEquals(0xFF, (it ushr 24) and 0xFF) } // fully opaque
    }
}

class IncidentReportControllerTest {
    private val here = LatLng(longitude = 12.0757, latitude = 57.4874)

    @Test
    fun `a signal wakes the map immediately and bursts have just one trailing refresh`() = runTest {
        val updates = kotlinx.coroutines.flow.MutableSharedFlow<Unit>(extraBufferCapacity = 8)
        val fake = object : IncidentRepository by FakeIncidentRepository() {
            override fun changes() = updates
        }
        val controller = IncidentReportController(fake) { here }
        var pulses = 0
        backgroundScope.launch { controller.listenForChanges { pulses++ } }
        runCurrent()
        updates.emit(Unit)
        runCurrent()
        assertEquals(1, pulses)
        repeat(5) { updates.emit(Unit) }
        advanceTimeBy(2_001)
        assertEquals(2, pulses)
        advanceTimeBy(5_000)
        assertEquals(2, pulses)
    }

    @Test
    fun `report publishes before a slow follow-up and rejects an older refresh`() = runTest {
        val gate = CompletableDeferred<Unit>()
        val fake = object : IncidentRepository by FakeIncidentRepository() {
            override suspend fun listNearby(center: LatLng, radiusMeters: Double): List<Incident> {
                gate.await()
                return emptyList()
            }
        }
        val controller = IncidentReportController(fake) { here }
        launch { controller.refresh(here) }
        runCurrent()
        launch { controller.report(IncidentType.ACCIDENT) }
        runCurrent()
        assertEquals(IncidentType.ACCIDENT, controller.nearbyIncidents.value.single().type)
        gate.complete(Unit)
        runCurrent()
        assertEquals(1, controller.nearbyIncidents.value.size)
    }

    @Test
    fun `report sends at the current location and refreshes the nearby list`() = runTest {
        val fake =
            FakeIncidentRepository(
                nearby = listOf(Incident("x", IncidentType.HAZARD, 12.0, 57.5)),
            )
        val controller = IncidentReportController(fake) { here }

        val outcome = controller.report(IncidentType.ACCIDENT, note = "krock")

        assertEquals(ReportOutcome.Success(here), outcome)
        assertEquals(1, fake.reported.size)
        assertEquals(IncidentType.ACCIDENT, fake.reported[0].first)
        assertEquals(here, fake.reported[0].second)
        assertEquals("krock", fake.reported[0].third)
        // On success it refreshed, publishing the nearby list...
        assertTrue(controller.nearbyIncidents.value.any { it.id == "x" })
        // ...AND the reporter's own incident is on it (see the promise test below).
        assertEquals(2, controller.nearbyIncidents.value.size)
    }

    @Test
    fun `police report returns the original position when GPS moves during refresh`() = runTest {
        val fake = FakeIncidentRepository()
        var currentPosition = here
        val repo = object : IncidentRepository by fake {
            override suspend fun listNearby(center: LatLng, radiusMeters: Double): List<Incident> {
                currentPosition = here.copy(latitude = here.latitude + 0.00025)
                return fake.listNearby(center, radiusMeters)
            }
        }
        val controller = IncidentReportController(repo) { currentPosition }

        val outcome = controller.report(IncidentType.POLICE)

        assertEquals(ReportOutcome.Success(here), outcome)
        assertEquals(here, fake.reported.single().second)
    }

    /**
     * The promise the success message makes — "Thanks, your report is on the map"
     * — must be kept by the code that returns Success.
     *
     * This is the shape of the bug: the write succeeds (no index, no extra read
     * permission needed), the follow-up `listNearby` that used to be the ONLY
     * thing putting the pin there fails, `refresh` swallows that failure by
     * design, and the user is told their report is on a map that never shows it.
     * Success must mean the marker is present, whatever the fetch did.
     */
    @Test
    fun `report puts the reporters own incident on the map even when the nearby fetch fails`() =
        runTest {
            val repo =
                object : IncidentRepository {
                    override suspend fun report(
                        type: IncidentType,
                        location: LatLng,
                        note: String?,
                    ) = Incident("mine", type, location.longitude, location.latitude)

                    // Every way listNearby can fail on a real device (missing
                    // composite index, permission, network) looks like this.
                    override suspend fun listNearby(
                        center: LatLng,
                        radiusMeters: Double,
                    ): List<Incident> = throw IllegalStateException("FAILED_PRECONDITION: index")

                    override suspend fun remove(incidentId: String) = Unit

                    override suspend fun confirm(incidentId: String) =
                        IncidentConfirmResult(0, false)

                    override suspend fun reportCleared(
                        incidentId: String,
                        fix: IncidentClearFix,
                    ) = IncidentClearResult(0, 0, false, removed = false, alreadyVoted = false)
                }
            val controller = IncidentReportController(repo) { here }

            val outcome = controller.report(IncidentType.ACCIDENT)

            assertEquals(ReportOutcome.Success(here), outcome)
            val markers = controller.nearbyIncidents.value
            assertEquals("the reported incident must be on the map", 1, markers.size)
            assertEquals("mine", markers[0].id)
            assertEquals(IncidentType.ACCIDENT, markers[0].type)
            assertEquals(here.latitude, markers[0].latitude, 1e-9)
            assertEquals(here.longitude, markers[0].longitude, 1e-9)
        }

    /**
     * The optimistic add is id-keyed, so a refresh that ALSO returns the fresh
     * report (the usual case — the write is committed by the time it runs) must
     * not leave two markers stacked on the same spot.
     */
    @Test
    fun `report does not duplicate its own incident when the fetch already returns it`() = runTest {
        val mine = Incident("mine", IncidentType.POLICE, here.longitude, here.latitude)
        val repo =
            object : IncidentRepository {
                override suspend fun report(type: IncidentType, location: LatLng, note: String?) =
                    mine

                override suspend fun listNearby(
                    center: LatLng,
                    radiusMeters: Double,
                ): List<Incident> = listOf(mine, Incident("other", IncidentType.HAZARD, 12.1, 57.6))

                override suspend fun remove(incidentId: String) = Unit

                override suspend fun confirm(incidentId: String) = IncidentConfirmResult(0, false)

                override suspend fun reportCleared(
                    incidentId: String,
                    fix: IncidentClearFix,
                ) = IncidentClearResult(0, 0, false, removed = false, alreadyVoted = false)
            }
        val controller = IncidentReportController(repo) { here }

        controller.report(IncidentType.POLICE)

        val markers = controller.nearbyIncidents.value
        assertEquals(2, markers.size)
        assertEquals(1, markers.count { it.id == "mine" })
    }

    @Test
    fun `report returns NoLocation and sends nothing when there is no fix`() = runTest {
        val fake = FakeIncidentRepository()
        val controller = IncidentReportController(fake) { null }

        val outcome = controller.report(IncidentType.POLICE)

        assertSame(ReportOutcome.NoLocation, outcome)
        assertTrue(fake.reported.isEmpty())
        assertEquals(0, fake.listNearbyCalls)
    }

    @Test
    fun `report surfaces a backend failure`() = runTest {
        val fake = FakeIncidentRepository(reportError = IllegalStateException("boom"))
        val controller = IncidentReportController(fake) { here }

        val outcome = controller.report(IncidentType.ROADWORK)

        assertTrue(outcome is ReportOutcome.Failed)
        assertTrue(controller.nearbyIncidents.value.isEmpty())
    }

    @Test
    fun `refresh keeps the previous list when the fetch fails`() = runTest {
        val seeded = listOf(Incident("seed", IncidentType.ROADWORK, 12.0, 57.5))
        val repo =
            object : IncidentRepository {
                var fail = false
                override suspend fun report(type: IncidentType, location: LatLng, note: String?) =
                    Incident("reported", type, location.longitude, location.latitude)
                override suspend fun listNearby(center: LatLng, radiusMeters: Double): List<Incident> {
                    if (fail) throw IllegalStateException("network")
                    return seeded
                }
                override suspend fun remove(incidentId: String) = Unit
                override suspend fun confirm(incidentId: String) = IncidentConfirmResult(0, false)

                override suspend fun reportCleared(
                    incidentId: String,
                    fix: IncidentClearFix,
                ) = IncidentClearResult(0, 0, false, removed = false, alreadyVoted = false)
            }
        val controller = IncidentReportController(repo) { here }

        // 1) A successful refresh publishes the seeded list.
        controller.refresh(here)
        assertEquals(seeded, controller.nearbyIncidents.value)

        // 2) The next fetch fails...
        repo.fail = true
        controller.refresh(here)

        // 3) ...and the previously-loaded list is retained, not cleared/emptied.
        assertEquals(seeded, controller.nearbyIncidents.value)
        assertEquals(1, controller.nearbyIncidents.value.size)
    }

    @Test
    fun `report propagates cancellation from the location provider instead of NoLocation`() = runTest {
        val fake = FakeIncidentRepository()
        val controller = IncidentReportController(fake) { throw CancellationException("cancelled") }

        val thrown = catchCancellation { controller.report(IncidentType.HAZARD) }
        assertTrue("cancellation must propagate, not become NoLocation", thrown is CancellationException)
        assertTrue(fake.reported.isEmpty())
    }

    @Test
    fun `report propagates cancellation from the backend instead of failing`() = runTest {
        val fake = FakeIncidentRepository(reportError = CancellationException("cancelled"))
        val controller = IncidentReportController(fake) { here }

        val thrown = catchCancellation { controller.report(IncidentType.HAZARD) }
        assertTrue("cancellation must propagate, not become Failed", thrown is CancellationException)
    }

    @Test
    fun `refresh propagates cancellation instead of retaining the previous list`() = runTest {
        val repo =
            object : IncidentRepository {
                override suspend fun report(type: IncidentType, location: LatLng, note: String?) =
                    Incident("reported", type, location.longitude, location.latitude)
                override suspend fun listNearby(center: LatLng, radiusMeters: Double): List<Incident> =
                    throw CancellationException("cancelled")
                override suspend fun remove(incidentId: String) = Unit
                override suspend fun confirm(incidentId: String) = IncidentConfirmResult(0, false)

                override suspend fun reportCleared(
                    incidentId: String,
                    fix: IncidentClearFix,
                ) = IncidentClearResult(0, 0, false, removed = false, alreadyVoted = false)
            }
        val controller = IncidentReportController(repo) { here }

        val thrown = catchCancellation { controller.refresh(here) }
        assertTrue("cancellation must propagate", thrown is CancellationException)
    }

    /** Runs [block], returning the thrown [Throwable] (or null) without letting it cancel the test. */
    private suspend fun catchCancellation(block: suspend () -> Unit): Throwable? =
        try {
            block()
            null
        } catch (t: Throwable) {
            t
        }

    @Test
    fun `refreshAroundCurrent is a no-op and returns false without a fix`() = runTest {
        val fake = FakeIncidentRepository(nearby = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0)))
        val controller = IncidentReportController(fake) { null }
        // false signals "no fix yet" so the shell retry loop keeps trying.
        assertFalse(controller.refreshAroundCurrent())
        assertEquals(0, fake.listNearbyCalls)
        assertTrue(controller.nearbyIncidents.value.isEmpty())
    }

    @Test
    fun `refreshAroundCurrent refreshes and returns true with a fix`() = runTest {
        val seeded = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0))
        val fake = FakeIncidentRepository(nearby = seeded)
        val controller = IncidentReportController(fake) { here }
        // true signals a fix was available, so the shell retry loop stops even
        // when the fetched list is empty (an area with no active incidents).
        assertTrue(controller.refreshAroundCurrent())
        assertEquals(1, fake.listNearbyCalls)
        assertEquals(seeded, controller.nearbyIncidents.value)
    }

    /**
     * THE FIX for "an incident someone else reports isn't visible to me": the
     * shared layer must keep refreshing, not fetch once and go stale. Every user
     * but the reporter learns of a report only through listNearby, so a report
     * made while they are already on the map must still surface. Here the fix is
     * available from the first pass, so after the immediate acquisition the poll
     * must fire again on each interval.
     */
    @Test
    fun `pollNearby keeps refreshing on a cadence so later reports surface`() = runTest {
        val fake = FakeIncidentRepository(nearby = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0)))
        val controller = IncidentReportController(fake) { here }

        backgroundScope.launch {
            controller.pollNearby(
                pollIntervalMs = 30_000L,
                initialRetryMs = 3_000L,
                initialAttempts = 5,
            )
        }

        // Phase 1 acquires the fix on the first pass (no backoff consumed).
        runCurrent()
        assertEquals(1, fake.listNearbyCalls)

        // Steady state: one more fetch per interval — the map stays live.
        advanceTimeBy(30_000L)
        runCurrent()
        assertEquals(2, fake.listNearbyCalls)

        advanceTimeBy(30_000L)
        runCurrent()
        assertEquals(3, fake.listNearbyCalls)
    }

    /**
     * On a cold open the fused last-known location is frequently null, so the
     * first passes no-op; the poll must retry on a short backoff until a fix
     * arrives (no listNearby yet), THEN settle into the live cadence — rather
     * than firing the callable blindly or giving up.
     */
    @Test
    fun `pollNearby retries until a fix arrives, then polls live`() = runTest {
        val fake = FakeIncidentRepository(nearby = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0)))
        // No fix for the first two passes, then a real fix.
        var fixCalls = 0
        val controller =
            IncidentReportController(fake) {
                fixCalls += 1
                if (fixCalls <= 2) null else here
            }

        backgroundScope.launch {
            controller.pollNearby(
                pollIntervalMs = 30_000L,
                initialRetryMs = 3_000L,
                initialAttempts = 5,
            )
        }

        // Pass 1: no fix → no fetch, waiting on the short retry backoff.
        runCurrent()
        assertEquals(0, fake.listNearbyCalls)

        // Pass 2: still no fix.
        advanceTimeBy(3_000L)
        runCurrent()
        assertEquals(0, fake.listNearbyCalls)

        // Pass 3: fix arrives → the layer finally populates.
        advanceTimeBy(3_000L)
        runCurrent()
        assertEquals(1, fake.listNearbyCalls)

        // ...and now it is on the live cadence, not the short retry one.
        advanceTimeBy(30_000L)
        runCurrent()
        assertEquals(2, fake.listNearbyCalls)
    }

    /**
     * THE FIX for "I see no incidents at all": the live poll queries around the
     * centre [pollNearby]'s [centerProvider] yields — the map wires it to the
     * CAMERA centre — NOT only around a GPS fix. So even when the GPS provider
     * never yields a fix (permission denied, indoors, emulator), the shared
     * layer still populates around the visible map area, and it queries at
     * exactly that centre.
     */
    @Test
    fun `pollNearby queries the provided centre even when the GPS provider never yields`() = runTest {
        val fake = FakeIncidentRepository(nearby = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0)))
        // GPS never resolves — the OLD behaviour would have polled nothing at all.
        val controller = IncidentReportController(fake) { null }
        // The map camera centre (here: the Kungsbacka default the map opens on).
        val cameraCentre = LatLng(longitude = 12.0757, latitude = 57.4874)

        backgroundScope.launch {
            controller.pollNearby(
                pollIntervalMs = 30_000L,
                initialRetryMs = 3_000L,
                initialAttempts = 5,
                centerProvider = { cameraCentre },
            )
        }

        // Phase 1 acquires the camera centre immediately — a fetch happens
        // despite the absent GPS fix — and it queries AT that centre.
        runCurrent()
        assertEquals(1, fake.listNearbyCalls)
        assertEquals(cameraCentre, fake.lastCenter)

        // Steady state keeps the layer live around the camera.
        advanceTimeBy(30_000L)
        runCurrent()
        assertEquals(2, fake.listNearbyCalls)
        assertEquals(cameraCentre, fake.lastCenter)
    }

    /**
     * The map wires [pollNearby]'s centre to "camera, else GPS", so the query
     * follows the camera as the user pans — a pan to a new area re-queries
     * around the new centre on the next tick, not the old one.
     */
    @Test
    fun `pollNearby follows the provided centre as it moves`() = runTest {
        val fake = FakeIncidentRepository(nearby = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0)))
        val controller = IncidentReportController(fake) { null }
        val kungsbacka = LatLng(longitude = 12.0757, latitude = 57.4874)
        val goteborg = LatLng(longitude = 11.9746, latitude = 57.7089)
        var centre = kungsbacka

        backgroundScope.launch {
            controller.pollNearby(
                pollIntervalMs = 30_000L,
                initialRetryMs = 3_000L,
                initialAttempts = 5,
                centerProvider = { centre },
            )
        }

        runCurrent()
        assertEquals(kungsbacka, fake.lastCenter)

        // User pans north; the next tick queries around the NEW centre.
        centre = goteborg
        advanceTimeBy(30_000L)
        runCurrent()
        assertEquals(goteborg, fake.lastCenter)
    }

    /**
     * The keep-alive cadence — what surfaces OTHER members' new reports while the
     * user sits still — was lowered from 30 s to 15 s. Pinned as a constant so a
     * silent drift back is caught in the blocking job.
     */
    @Test
    fun `the keep-alive interval is 15 seconds`() {
        assertEquals(15_000L, IncidentReportController.DEFAULT_POLL_INTERVAL_MS)
    }

    /**
     * The keep-alive default actually drives the loop at 15 s: a stationary map
     * still refetches every interval so newly-reported incidents surface.
     */
    @Test
    fun `pollNearby keep-alive fires on the 15 second default cadence`() = runTest {
        val fake = FakeIncidentRepository(nearby = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0)))
        val controller = IncidentReportController(fake) { here }

        backgroundScope.launch { controller.pollNearby() }

        runCurrent()
        assertEquals(1, fake.listNearbyCalls)
        // Nothing at 14 s...
        advanceTimeBy(14_000L)
        runCurrent()
        assertEquals(1, fake.listNearbyCalls)
        // ...the keep-alive lands at 15 s.
        advanceTimeBy(1_000L)
        runCurrent()
        assertEquals(2, fake.listNearbyCalls)
    }

    /**
     * The layer queries the VISIBLE-VIEWPORT radius the provider yields (the map
     * wires it to the camera's visible radius), not a fixed 15 km — and an absurd
     * value is clamped to the server's accepted bounds before it reaches the
     * callable.
     */
    @Test
    fun `pollNearby queries the provided viewport radius, clamped to the server bounds`() = runTest {
        val fake = FakeIncidentRepository(nearby = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0)))
        val controller = IncidentReportController(fake) { here }
        var radius = 2_500.0

        backgroundScope.launch {
            controller.pollNearby(radiusProvider = { radius })
        }

        // A zoomed-in view queries the small precise radius it asked for.
        runCurrent()
        assertEquals(2_500.0, fake.lastRadius!!, 0.0)

        // A radius above the server ceiling is clamped down to 50 km.
        radius = 999_999.0
        advanceTimeBy(15_000L)
        runCurrent()
        assertEquals(ViewportRadius.MAX_RADIUS_METERS, fake.lastRadius!!, 0.0)

        // Below the floor is clamped up to 100 m.
        radius = 1.0
        advanceTimeBy(15_000L)
        runCurrent()
        assertEquals(ViewportRadius.MIN_RADIUS_METERS, fake.lastRadius!!, 0.0)
    }

    /** A null radius (no live camera) falls back to the default, still clamped-sane. */
    @Test
    fun `pollNearby falls back to the default radius when the provider yields null`() = runTest {
        val fake = FakeIncidentRepository(nearby = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0)))
        val controller = IncidentReportController(fake) { here }

        backgroundScope.launch {
            controller.pollNearby(radiusProvider = { null })
        }

        runCurrent()
        assertEquals(IncidentRepository.DEFAULT_RADIUS_METERS, fake.lastRadius!!, 0.0)
    }

    /**
     * A non-finite radius (NaN or ±Infinity) falls back to the default — coerceIn
     * would pass NaN straight through, so the callable must never see it.
     */
    @Test
    fun `pollNearby falls back to the default radius when the provider yields a non-finite value`() = runTest {
        val fake = FakeIncidentRepository(nearby = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0)))
        val controller = IncidentReportController(fake) { here }
        var radius = Double.NaN

        backgroundScope.launch {
            controller.pollNearby(radiusProvider = { radius })
        }

        // NaN would survive coerceIn unchanged; it must fall back to the default.
        runCurrent()
        assertEquals(IncidentRepository.DEFAULT_RADIUS_METERS, fake.lastRadius!!, 0.0)

        // +Infinity likewise falls back rather than clamping to the ceiling.
        radius = Double.POSITIVE_INFINITY
        advanceTimeBy(15_000L)
        runCurrent()
        assertEquals(IncidentRepository.DEFAULT_RADIUS_METERS, fake.lastRadius!!, 0.0)

        // -Infinity too.
        radius = Double.NEGATIVE_INFINITY
        advanceTimeBy(15_000L)
        runCurrent()
        assertEquals(IncidentRepository.DEFAULT_RADIUS_METERS, fake.lastRadius!!, 0.0)
    }

    /**
     * A camera-idle tick re-queries PROMPTLY instead of waiting out the keep-alive
     * — and it RESETS the keep-alive timer, so an idle refresh and the scheduled
     * one never fire back-to-back. The conflated channel is the coalescing seam.
     */
    @Test
    fun `pollNearby re-queries on a camera-idle tick and resets the keep-alive`() = runTest {
        val fake = FakeIncidentRepository(nearby = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0)))
        val controller = IncidentReportController(fake) { here }
        val ticks = Channel<Unit>(Channel.CONFLATED)

        backgroundScope.launch {
            controller.pollNearby(requeryTicks = ticks)
        }

        // Cold-open fetch.
        runCurrent()
        assertEquals(1, fake.listNearbyCalls)

        // A camera settles at 5 s → an immediate re-query, well before the 15 s tick.
        advanceTimeBy(5_000L)
        ticks.trySend(Unit)
        runCurrent()
        assertEquals(2, fake.listNearbyCalls)

        // The keep-alive timer restarted from the idle refresh: nothing at what
        // WOULD have been the original 15 s boundary (10 s after the idle refresh)...
        advanceTimeBy(10_000L)
        runCurrent()
        assertEquals(2, fake.listNearbyCalls)

        // ...it lands a full 15 s after the idle refresh instead.
        advanceTimeBy(5_000L)
        runCurrent()
        assertEquals(3, fake.listNearbyCalls)
    }

    /**
     * Closing [requeryTicks] is a normal caller-side teardown. The loop must END
     * cleanly on it: receiveCatching hands back a closed result instead of throwing
     * ClosedReceiveChannelException, so the coroutine COMPLETES (not cancelled with
     * an error) and does not busy-loop on the dead channel.
     */
    @Test
    fun `pollNearby ends cleanly when the requery channel is closed`() = runTest {
        val fake = FakeIncidentRepository(nearby = listOf(Incident("x", IncidentType.HAZARD, 1.0, 2.0)))
        val controller = IncidentReportController(fake) { here }
        val ticks = Channel<Unit>(Channel.CONFLATED)

        val job =
            backgroundScope.launch {
                controller.pollNearby(requeryTicks = ticks)
            }

        // Cold-open fetch; the loop is now parked on the channel wait.
        runCurrent()
        assertEquals(1, fake.listNearbyCalls)
        assertTrue("the poll loop should still be running", job.isActive)

        // The caller tears the channel down: the loop must exit, not throw or spin.
        ticks.close()
        runCurrent()
        assertTrue("closing the channel must end the loop", job.isCompleted)
        assertFalse("the loop must complete normally, not fail", job.isCancelled)

        // And it must NOT busy-loop: no further queries even after a keep-alive span.
        advanceTimeBy(60_000L)
        runCurrent()
        assertEquals("a closed channel must not busy-loop", 1, fake.listNearbyCalls)
    }

    /**
     * A zero/negative interval would make the poll a `delay(0)` busy loop that
     * hammers the backend and drains the battery, so misuse must fail fast
     * rather than ship a hot loop.
     */
    @Test
    fun `pollNearby rejects a non-positive poll interval`() = runTest {
        val controller = IncidentReportController(FakeIncidentRepository()) { here }
        val zero = catchCancellation { controller.pollNearby(pollIntervalMs = 0L) }
        assertTrue("zero interval must be rejected", zero is IllegalArgumentException)
        val negative = catchCancellation { controller.pollNearby(pollIntervalMs = -1L) }
        assertTrue("negative interval must be rejected", negative is IllegalArgumentException)
    }

    @Test
    fun `pollNearby rejects a non-positive initial retry`() = runTest {
        val controller = IncidentReportController(FakeIncidentRepository()) { here }
        val thrown = catchCancellation { controller.pollNearby(initialRetryMs = 0L) }
        assertTrue("zero retry must be rejected", thrown is IllegalArgumentException)
    }

    /**
     * A transient fetch failure mid-poll must NOT blank the shared map or kill
     * the loop: the previous markers stay, and the next tick recovers.
     */
    @Test
    fun `pollNearby survives a fetch failure and keeps the previous markers`() = runTest {
        val seeded = listOf(Incident("seed", IncidentType.ROADWORK, 12.0, 57.5))
        val repo =
            object : IncidentRepository {
                var calls = 0
                override suspend fun report(type: IncidentType, location: LatLng, note: String?) =
                    Incident("reported", type, location.longitude, location.latitude)
                override suspend fun listNearby(center: LatLng, radiusMeters: Double): List<Incident> {
                    calls += 1
                    if (calls == 2) throw IllegalStateException("network")
                    return seeded
                }
                override suspend fun remove(incidentId: String) = Unit
                override suspend fun confirm(incidentId: String) = IncidentConfirmResult(0, false)

                override suspend fun reportCleared(
                    incidentId: String,
                    fix: IncidentClearFix,
                ) = IncidentClearResult(0, 0, false, removed = false, alreadyVoted = false)
            }
        val controller = IncidentReportController(repo) { here }

        backgroundScope.launch {
            controller.pollNearby(
                pollIntervalMs = 30_000L,
                initialRetryMs = 3_000L,
                initialAttempts = 5,
            )
        }

        // Pass 1 populates the layer.
        runCurrent()
        assertEquals(seeded, controller.nearbyIncidents.value)

        // Pass 2 throws — the layer must keep the previous markers, not blank.
        advanceTimeBy(30_000L)
        runCurrent()
        assertEquals(seeded, controller.nearbyIncidents.value)

        // Pass 3 proves the loop survived the throw and is still polling.
        advanceTimeBy(30_000L)
        runCurrent()
        assertEquals(3, repo.calls)
        assertEquals(seeded, controller.nearbyIncidents.value)
    }

    /**
     * Pins the WIRE value, which is a cross-language contract: the importer in
     * `functions/src/incidents/trafikverket.ts` writes the string `trafikverket`
     * into Firestore, and nothing links the two languages at compile time. This
     * has to stay a literal — asserting the constant against itself would prove
     * nothing — so it is pinned once here and the constant is used everywhere
     * else, including the assertions below.
     */
    @Test
    fun `Trafikverket source constant matches the value the importer writes`() {
        assertEquals("trafikverket", INCIDENT_SOURCE_TRAFIKVERKET)
    }

    @Test
    fun `Trafikverket attribution shows only when imported data is loaded`() {
        // Member reports rely on Incident.source's default rather than repeating
        // the literal, so this test cannot drift from the model.
        val userReport = Incident("u1", IncidentType.HAZARD, 12.07, 57.48)
        val imported =
            Incident(
                "t1",
                IncidentType.ROADWORK,
                12.07,
                57.48,
                source = INCIDENT_SOURCE_TRAFIKVERKET,
            )
        // Sweden with imported roadwork on the map: we owe the credit.
        assertTrue(hasTrafikverketData(listOf(userReport, imported)))
        // Abroad (or a quiet Swedish area): the Sweden-only importer contributes
        // nothing, so no Trafikverket data is on screen and no credit is shown.
        assertFalse(hasTrafikverketData(emptyList()))
        assertFalse(hasTrafikverketData(listOf(userReport)))
    }

    // ---- confirm ----------------------------------------------------------

    @Test
    fun `confirm bumps the shared count for the confirmed incident only`() = runTest {
        val seeded =
            listOf(
                Incident("theirs", IncidentType.HAZARD, 12.0, 57.5, confirmationCount = 0),
                Incident("other", IncidentType.POLICE, 12.1, 57.6, confirmationCount = 2),
            )
        val fake =
            FakeIncidentRepository(
                nearby = seeded,
                confirmResult = IncidentConfirmResult(1, false),
            )
        val controller = IncidentReportController(fake) { here }
        controller.refresh(here)

        val outcome = controller.confirm("theirs")

        assertTrue(outcome is ConfirmOutcome.Success)
        outcome as ConfirmOutcome.Success
        assertEquals(1, outcome.confirmationCount)
        assertFalse(outcome.alreadyConfirmed)
        assertEquals(listOf("theirs"), fake.confirmed)
        // Only the confirmed incident's count moved on the shared layer.
        assertEquals(
            1,
            controller.nearbyIncidents.value.first { it.id == "theirs" }.confirmationCount,
        )
        assertEquals(
            2,
            controller.nearbyIncidents.value.first { it.id == "other" }.confirmationCount,
        )
    }

    @Test
    fun `a repeat confirm reads as alreadyConfirmed with the unchanged count`() = runTest {
        val seeded = listOf(Incident("theirs", IncidentType.HAZARD, 12.0, 57.5, confirmationCount = 3))
        val fake =
            FakeIncidentRepository(
                nearby = seeded,
                confirmResult = IncidentConfirmResult(3, true),
            )
        val controller = IncidentReportController(fake) { here }
        controller.refresh(here)

        val outcome = controller.confirm("theirs")

        assertTrue(outcome is ConfirmOutcome.Success)
        outcome as ConfirmOutcome.Success
        assertTrue(outcome.alreadyConfirmed)
        assertEquals(3, outcome.confirmationCount)
    }

    @Test
    fun `a rejected confirm leaves the count untouched`() = runTest {
        // The backend rejects e.g. confirming your own report; the local count
        // must not move on a call the server refused.
        val seeded = listOf(Incident("mine", IncidentType.HAZARD, 12.0, 57.5, confirmationCount = 0))
        val fake =
            FakeIncidentRepository(
                nearby = seeded,
                confirmError = IllegalStateException("permission-denied"),
            )
        val controller = IncidentReportController(fake) { here }
        controller.refresh(here)

        val outcome = controller.confirm("mine")

        assertTrue(outcome is ConfirmOutcome.Failed)
        assertEquals(
            0,
            controller.nearbyIncidents.value.first { it.id == "mine" }.confirmationCount,
        )
    }

    @Test
    fun `confirm propagates cancellation instead of reporting Failed`() = runTest {
        val fake = FakeIncidentRepository(confirmError = CancellationException("cancelled"))
        val controller = IncidentReportController(fake) { here }

        val thrown = catchCancellation { controller.confirm("x") }
        assertTrue("cancellation must propagate, not become Failed", thrown is CancellationException)
    }

    @Test
    fun `confirm bumps the marker OPTIMISTICALLY before the backend answers, then reconciles`() =
        runTest {
            // The whole point of the optimistic path: the tally moves the instant
            // the vote is cast, not after the round-trip — and then settles to the
            // AUTHORITATIVE count from the response (which may differ, because other
            // members confirmed too), never staying on the local guess.
            val gate = CompletableDeferred<Unit>()
            val seeded =
                listOf(Incident("theirs", IncidentType.HAZARD, 12.0, 57.5, confirmationCount = 4))
            val repository =
                object : IncidentRepository {
                    override suspend fun report(type: IncidentType, location: LatLng, note: String?) =
                        error("unused")

                    override suspend fun listNearby(center: LatLng, radiusMeters: Double) = seeded

                    override suspend fun remove(incidentId: String) = Unit

                    override suspend fun confirm(incidentId: String): IncidentConfirmResult {
                        gate.await()
                        return IncidentConfirmResult(9, false)
                    }

                    override suspend fun reportCleared(incidentId: String, fix: IncidentClearFix) =
                        IncidentClearResult(0, 0, false, removed = false, alreadyVoted = false)
                }
            val controller = IncidentReportController(repository) { here }
            controller.refresh(here)

            val call = launch { controller.confirm("theirs") }
            runCurrent()

            // Optimistic: +1 on the local count while the callable is parked on the gate.
            assertEquals(
                5,
                controller.nearbyIncidents.value.first { it.id == "theirs" }.confirmationCount,
            )

            gate.complete(Unit)
            call.join()

            // Reconciled to the authoritative count, overwriting the optimistic guess.
            assertEquals(
                9,
                controller.nearbyIncidents.value.first { it.id == "theirs" }.confirmationCount,
            )
        }

    @Test
    fun `a rolled-back confirm reverses only its delta and keeps concurrent updates`() = runTest {
        // Rollback must be SURGICAL — reverse the +1 against the CURRENT marker, not
        // restore a pre-vote snapshot — so a refresh that landed during the in-flight
        // window (here: an edited note) survives instead of being clobbered back to
        // the stale copy.
        val gate = CompletableDeferred<Unit>()
        var note: String? = "old"
        val repository =
            object : IncidentRepository {
                override suspend fun report(type: IncidentType, location: LatLng, note: String?) =
                    error("unused")

                override suspend fun listNearby(center: LatLng, radiusMeters: Double) =
                    listOf(
                        Incident("a", IncidentType.HAZARD, 12.0, 57.5, note = note, confirmationCount = 2),
                    )

                override suspend fun remove(incidentId: String) = Unit

                override suspend fun confirm(incidentId: String): IncidentConfirmResult {
                    gate.await()
                    throw IllegalStateException("permission-denied")
                }

                override suspend fun reportCleared(incidentId: String, fix: IncidentClearFix) =
                    IncidentClearResult(0, 0, false, removed = false, alreadyVoted = false)
            }
        val controller = IncidentReportController(repository) { here }
        controller.refresh(here) // seeds a(count=2, note="old")

        val call = launch { controller.confirm("a") }
        runCurrent()
        assertEquals(3, controller.nearbyIncidents.value.first().confirmationCount) // optimistic +1

        // A concurrent poll lands during the in-flight window, bringing a NEW note
        // (and, being authoritative, no phantom vote). It replaces the whole list.
        note = "new"
        controller.refresh(here) // -> a(count=2, note="new")

        gate.complete(Unit) // now the confirm fails and must roll its delta back
        call.join()

        val marker = controller.nearbyIncidents.value.first()
        // Delta reversed against the CURRENT count (2 -> 1) — NOT the whole snapshot
        // restored — so the concurrently-refreshed note is preserved. A snapshot
        // revert would read "old" here and count 2. (The 1 is a transient
        // under-count the next poll reconciles; the point is the note is intact.)
        assertEquals("new", marker.note)
        assertEquals(1, marker.confirmationCount)
    }
}

/**
 * Covers [IncidentReportController.reportCleared] — the "Nej, den är borta" vote.
 *
 * Two things must hold, and both are about the map telling the truth:
 *
 *  - the local list is only touched AFTER the backend accepts, so a vote that
 *    did not count never dims or hides a marker that is still live for everyone
 *    else, and
 *  - the new state is taken FROM THE RESPONSE rather than inferred. The
 *    threshold and tie-breaking rules live on the backend; a second copy of them
 *    here would be one more place for them to drift, with "live hazard drawn as
 *    stale" as the failure mode.
 */
class IncidentClearVoteTest {

    private val fix =
        IncidentClearFix(
            latitude = 57.0,
            longitude = 12.0,
            capturedAtIso = "2026-07-28T10:00:00Z",
            accuracyMeters = 11.0,
        )

    private fun incidentAt(id: String) =
        Incident(id = id, type = IncidentType.HAZARD, longitude = 12.0, latitude = 57.0)

    private suspend fun controllerSeededWith(
        repository: IncidentRepository,
        seeded: List<Incident>,
    ): IncidentReportController {
        val controller =
            IncidentReportController(
                repository = repository,
                locationProvider = { LatLng(57.0, 12.0) },
            )
        controller.refresh(LatLng(57.0, 12.0))
        assertEquals(seeded.map { it.id }, controller.nearbyIncidents.value.map { it.id })
        return controller
    }

    @Test
    fun `a vote that only fades the incident keeps it on the map, marked`() = runTest {
        val seeded = listOf(incidentAt("gone-maybe"), incidentAt("other"))
        val repository =
            FakeIncidentRepository(
                nearby = seeded,
                clearResult =
                    IncidentClearResult(
                        clearedCount = 1,
                        confirmationCount = 0,
                        reportedCleared = true,
                        removed = false,
                        alreadyVoted = false,
                    ),
            )
        val controller = controllerSeededWith(repository, seeded)

        val outcome = controller.reportCleared("gone-maybe") { fix }

        assertTrue(outcome is ClearOutcome.Success)
        assertFalse((outcome as ClearOutcome.Success).removed)
        // STILL THERE — one member's vote must not erase a real hazard.
        val markers = controller.nearbyIncidents.value
        assertEquals(listOf("gone-maybe", "other"), markers.map { it.id })
        val voted = markers.first { it.id == "gone-maybe" }
        assertEquals(1, voted.clearedCount)
        assertTrue(voted.reportedCleared)
        // ...and the untouched one is untouched.
        assertFalse(markers.first { it.id == "other" }.reportedCleared)
    }

    @Test
    fun `a vote that removes the incident drops it from the map`() = runTest {
        val seeded = listOf(incidentAt("gone"), incidentAt("other"))
        val repository =
            FakeIncidentRepository(
                nearby = seeded,
                clearResult =
                    IncidentClearResult(
                        clearedCount = 2,
                        confirmationCount = 0,
                        reportedCleared = false,
                        removed = true,
                        alreadyVoted = false,
                    ),
            )
        val controller = controllerSeededWith(repository, seeded)

        val outcome = controller.reportCleared("gone") { fix }

        assertTrue((outcome as ClearOutcome.Success).removed)
        assertEquals(listOf("other"), controller.nearbyIncidents.value.map { it.id })
    }

    @Test
    fun `the fade state is taken from the response, never inferred locally`() = runTest {
        // The backend says NOT faded even though clears (1) exceed confirms (0)
        // in the response — a deliberately contradictory answer. The client must
        // report what it was told: the threshold rules live on the server, and a
        // second copy here is exactly the drift this pins against.
        val seeded = listOf(incidentAt("i1"))
        val repository =
            FakeIncidentRepository(
                nearby = seeded,
                clearResult =
                    IncidentClearResult(
                        clearedCount = 1,
                        confirmationCount = 0,
                        reportedCleared = false,
                        removed = false,
                        alreadyVoted = false,
                    ),
            )
        val controller = controllerSeededWith(repository, seeded)

        controller.reportCleared("i1") { fix }

        assertFalse(controller.nearbyIncidents.value.first().reportedCleared)
    }

    @Test
    fun `an idempotent repeat is a success, not a failure`() = runTest {
        val seeded = listOf(incidentAt("i1"))
        val repository =
            FakeIncidentRepository(
                nearby = seeded,
                clearResult =
                    IncidentClearResult(
                        clearedCount = 1,
                        confirmationCount = 0,
                        reportedCleared = true,
                        removed = false,
                        alreadyVoted = true,
                    ),
            )
        val controller = controllerSeededWith(repository, seeded)

        val outcome = controller.reportCleared("i1") { fix }

        assertTrue((outcome as ClearOutcome.Success).alreadyVoted)
        assertEquals(1, controller.nearbyIncidents.value.first().clearedCount)
    }

    @Test
    fun `a rejected vote leaves the map completely untouched`() = runTest {
        // Out of range, imported, declined by anti-fraud — whichever, the marker
        // is still live for everyone else and must not be dimmed or hidden here.
        for (rejection in IncidentClearRejection.entries) {
            val seeded = listOf(incidentAt("i1"))
            val repository =
                FakeIncidentRepository(
                    nearby = seeded,
                    clearError = IncidentClearRejectedException(rejection),
                )
            val controller = controllerSeededWith(repository, seeded)

            val outcome = controller.reportCleared("i1") { fix }

            assertEquals(rejection, (outcome as ClearOutcome.Rejected).rejection)
            val marker = controller.nearbyIncidents.value.single()
            assertEquals(0, marker.clearedCount)
            assertFalse(marker.reportedCleared)
        }
    }

    @Test
    fun `an unrecognised failure is Failed, not a silent success`() = runTest {
        val seeded = listOf(incidentAt("i1"))
        val repository =
            FakeIncidentRepository(nearby = seeded, clearError = IllegalStateException("boom"))
        val controller = controllerSeededWith(repository, seeded)

        val outcome = controller.reportCleared("i1") { fix }

        assertTrue(outcome is ClearOutcome.Failed)
        assertFalse(controller.nearbyIncidents.value.single().reportedCleared)
    }

    @Test
    fun `no position means nothing is sent at all`() = runTest {
        // A vote without a position is not a weaker vote, it is not a vote — the
        // backend would reject it, and there is nothing useful to ask.
        val seeded = listOf(incidentAt("i1"))
        val repository = FakeIncidentRepository(nearby = seeded)
        val controller = controllerSeededWith(repository, seeded)

        val outcome = controller.reportCleared("i1") { null }

        assertSame(ClearOutcome.NoLocation, outcome)
        assertTrue(repository.clearVotes.isEmpty())
    }

    @Test
    fun `a failing position provider degrades to NoLocation rather than throwing`() = runTest {
        val seeded = listOf(incidentAt("i1"))
        val repository = FakeIncidentRepository(nearby = seeded)
        val controller = controllerSeededWith(repository, seeded)

        val outcome = controller.reportCleared("i1") { error("no GPS") }

        assertSame(ClearOutcome.NoLocation, outcome)
        assertTrue(repository.clearVotes.isEmpty())
    }

    @Test
    fun `cancellation propagates instead of becoming a quiet failure`() = runTest {
        val seeded = listOf(incidentAt("i1"))
        val repository =
            FakeIncidentRepository(nearby = seeded, clearError = CancellationException("cancelled"))
        val controller = controllerSeededWith(repository, seeded)

        var propagated = false
        try {
            controller.reportCleared("i1") { fix }
        } catch (_: CancellationException) {
            propagated = true
        }
        assertTrue("structured concurrency must be honoured", propagated)
    }

    @Test
    fun `the exact fix is passed through to the backend, unmodified`() = runTest {
        // The position IS the evidence. Anything the client quietly substitutes
        // here — a rounded coordinate, a "now" timestamp — is the client lying
        // about where its user was.
        val seeded = listOf(incidentAt("i1"))
        val repository = FakeIncidentRepository(nearby = seeded)
        val controller = controllerSeededWith(repository, seeded)

        controller.reportCleared("i1") { fix }

        assertEquals(listOf("i1" to fix), repository.clearVotes)
    }

    @Test
    fun `a confirmation carries the clear-vote state back too, un-fading the marker`() = runTest {
        // A confirmation can SWITCH the caller's earlier "it's gone" vote. If the
        // client only patched the confirmation count, a re-corroborated hazard
        // would stay drawn as questioned until the next poll — stale in the one
        // direction that matters.
        val seeded = listOf(incidentAt("i1").copy(clearedCount = 1, reportedCleared = true))
        val repository =
            FakeIncidentRepository(
                nearby = seeded,
                confirmResult =
                    IncidentConfirmResult(
                        confirmationCount = 1,
                        alreadyConfirmed = false,
                        clearedCount = 0,
                        reportedCleared = false,
                    ),
            )
        val controller = controllerSeededWith(repository, seeded)

        controller.confirm("i1")

        val marker = controller.nearbyIncidents.value.single()
        assertEquals(1, marker.confirmationCount)
        assertEquals(0, marker.clearedCount)
        assertFalse(marker.reportedCleared)
    }

    @Test
    fun `a vote fades the marker OPTIMISTICALLY before the fix and round-trip, then reconciles`() =
        runTest {
            // The reason the tap feels instant: the fade + tally land the moment the
            // vote is cast — ahead of BOTH the GPS fix and the callable — and then
            // settle to the authoritative tally from the response.
            val gate = CompletableDeferred<Unit>()
            val seeded = listOf(incidentAt("gone-maybe"))
            val repository =
                object : IncidentRepository {
                    override suspend fun report(type: IncidentType, location: LatLng, note: String?) =
                        error("unused")

                    override suspend fun listNearby(center: LatLng, radiusMeters: Double) = seeded

                    override suspend fun remove(incidentId: String) = Unit

                    override suspend fun confirm(incidentId: String) = IncidentConfirmResult(0, false)

                    override suspend fun reportCleared(
                        incidentId: String,
                        fix: IncidentClearFix,
                    ): IncidentClearResult {
                        gate.await()
                        return IncidentClearResult(
                            clearedCount = 3,
                            confirmationCount = 0,
                            reportedCleared = true,
                            removed = false,
                            alreadyVoted = false,
                        )
                    }
                }
            val controller = controllerSeededWith(repository, seeded)

            val call = launch { controller.reportCleared("gone-maybe") { fix } }
            runCurrent()

            // Optimistic: faded and tallied while the callable is parked on the gate.
            val mid = controller.nearbyIncidents.value.single()
            assertTrue("marker should be faded optimistically", mid.reportedCleared)
            assertEquals(1, mid.clearedCount)

            gate.complete(Unit)
            call.join()

            // Reconciled to the authoritative tally from the response.
            val done = controller.nearbyIncidents.value.single()
            assertTrue(done.reportedCleared)
            assertEquals(3, done.clearedCount)
        }

    @Test
    fun `no fix rolls the optimistic fade back off the marker`() = runTest {
        // The fade is applied before the fix is even requested, so a vote that
        // cannot get a position must leave the marker exactly as it was — not dimmed
        // for a vote that was never sent.
        val seeded = listOf(incidentAt("i1"))
        val repository = FakeIncidentRepository(nearby = seeded)
        val controller = controllerSeededWith(repository, seeded)

        val outcome = controller.reportCleared("i1") { null }

        assertSame(ClearOutcome.NoLocation, outcome)
        val marker = controller.nearbyIncidents.value.single()
        assertEquals("optimistic tally must be rolled back", 0, marker.clearedCount)
        assertFalse("optimistic fade must be rolled back", marker.reportedCleared)
    }
}

/**
 * Covers [IncidentVoteGuard] — the one-vote-per-incident-in-flight guard that lets
 * the optimistic UI dismiss the sheet on tap without opening a double-fire window.
 */
class IncidentVoteGuardTest {

    @Test
    fun `the first vote begins and a second on the same incident is blocked until it ends`() {
        val guard = IncidentVoteGuard()

        assertTrue("first vote must proceed", guard.tryBegin("a"))
        assertTrue("its id is now in flight", guard.isInFlight("a"))
        // The whole point: a second vote on the SAME incident, mid-flight, is refused
        // — this is what the sheet-scoped boolean flag could not do once the sheet was
        // dismissed on tap.
        assertFalse("a second vote while one is in flight must be blocked", guard.tryBegin("a"))

        guard.end("a")
        assertFalse(guard.isInFlight("a"))
        // Once finished (success OR rollback), the same incident can be voted again.
        assertTrue("after completion the incident can be voted again", guard.tryBegin("a"))
    }

    @Test
    fun `votes on different incidents are independent`() {
        val guard = IncidentVoteGuard()

        assertTrue(guard.tryBegin("a"))
        // A different incident is unaffected by a's in-flight vote.
        assertTrue(guard.tryBegin("b"))
        assertTrue(guard.isInFlight("a"))
        assertTrue(guard.isInFlight("b"))

        guard.end("a")
        assertFalse(guard.isInFlight("a"))
        assertTrue("ending one vote must not clear another", guard.isInFlight("b"))
    }
}
