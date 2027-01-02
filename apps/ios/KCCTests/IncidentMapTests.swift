import XCTest

@testable import KCC

final class IncidentMapTests: XCTestCase {
    func testAndroidMarkerGlyphsAndClearedSlashStayLegibleOnEveryCategory() {
        for type in IncidentType.allCases {
            for cleared in [false, true] {
                let disc = IncidentMarkerStyle.discColor(type.markerColorArgb, reportedCleared: cleared)
                XCTAssertGreaterThanOrEqual(IncidentMarkerStyle.contrast(IncidentMarkerStyle.glyphColor(on: disc), disc), 4.5, "\(type) cleared=\(cleared)")
                if cleared {
                    XCTAssertGreaterThanOrEqual(IncidentMarkerStyle.contrast(IncidentMarkerStyle.dark, disc), 3)
                }
            }
        }
        // Opaque complementary rings preserve the same edge on day/night tiles.
        for basemap: UInt32 in [0xFFE8E6E1, 0xFF1B1D22] {
            XCTAssertGreaterThanOrEqual(max(IncidentMarkerStyle.contrast(IncidentMarkerStyle.light, basemap),
                IncidentMarkerStyle.contrast(IncidentMarkerStyle.dark, basemap)), 3)
        }
    }

    func testWireDropsMalformedRowsAndDefaultsOptionalFields() {
        XCTAssertNil(IncidentWire.incident(["id": "bad", "type": "unknown"]))
        let parsed = IncidentWire.incident([
            "id": "i1", "type": "hazard", "latitude": 57.48, "longitude": 12.07
        ])
        XCTAssertEqual(parsed?.id, "i1")
        XCTAssertEqual(parsed?.type, .hazard)
        XCTAssertEqual(parsed?.confirmationCount, 0)
        XCTAssertFalse(parsed?.reportedCleared ?? true)
    }

    func testViewportRadiusIsDefensivelyClamped() {
        XCTAssertEqual(IncidentViewport.radius(nil), 15_000)
        XCTAssertEqual(IncidentViewport.radius(.nan), 15_000)
        XCTAssertEqual(IncidentViewport.radius(1), 100)
        XCTAssertEqual(IncidentViewport.radius(75_000), 50_000)
    }

    func testPoliceMarkersSuppressCoincidentIncident() {
        let incident = Self.incident(id: "incident", type: .police)
        let same = Self.police(id: "same", latitude: incident.latitude, longitude: incident.longitude)
        let other = Self.police(id: "other", latitude: incident.latitude + 0.01, longitude: incident.longitude)
        let markers = PoliceMapMarker.markers(pins: [same, other], incidents: [incident])
        XCTAssertEqual(markers.map(\.id), ["police:other"])
    }

    private var straight: Street {
        Street(a: MapPoint(longitude: 12.07, latitude: 57.479),
               b: MapPoint(longitude: 12.07, latitude: 57.491), ref: "E6")
    }

    func testRoadCorridorDirectionSpeedAndRoute() throws {
        let now = Date()
        let fix = Self.drivingFix(now)
        let free = try XCTUnwrap(RoadCorridor(fix: fix, now: now, route: nil, streets: [straight]))
        var camera = RoadAlert(id: "camera:speed", type: nil, point: MapPoint(longitude: 12.07, latitude: 57.484),
                               bearing: 180)
        XCTAssertEqual(free.match(camera, active: false)?.meters, 445)
        camera.bearing = 0
        XCTAssertNil(free.match(camera, active: false))
        XCTAssertNil(free.match(RoadAlert(id: "past", type: .police,
            point: MapPoint(longitude: 12.07, latitude: 57.479)), active: false))
        XCTAssertNotNil(free.match(RoadAlert(id: "danger", type: .hazard,
            point: MapPoint(longitude: 12.07, latitude: 57.49)), active: false))
        XCTAssertNil(free.match(RoadAlert(id: "late", type: .police,
            point: MapPoint(longitude: 12.07, latitude: 57.49)), active: false))
        let bend = RoadAlert(id: "bend", type: .accident, point: MapPoint(longitude: 12.074, latitude: 57.482))
        XCTAssertNil(free.match(bend, active: false))
        let route = [MapPoint(longitude: 12.07, latitude: 57.48),
                     MapPoint(longitude: 12.07, latitude: 57.482), bend.point]
        let roads = [Street(a: route[0], b: route[1]), Street(a: route[1], b: route[2]),
                     Street(a: route[1], b: camera.point)]
        let guided = try XCTUnwrap(RoadCorridor(fix: fix, now: now, route: route, streets: roads))
        XCTAssertNotNil(guided.match(bend, active: false))
        XCTAssertNil(guided.match(camera, active: false))
        XCTAssertNil(RoadCorridor(fix: fix, now: now.addingTimeInterval(11), route: nil, streets: [straight]))
        XCTAssertNil(RoadCorridor(fix: Self.fix(timestamp: now), now: now, route: nil, streets: [straight]))
        XCTAssertEqual(RoadAlert.roadNumber("E 6 norrut"), "E6")
    }

    func testRoadAlertWarningDistancesAndSoloDurationsByType() throws {
        let cases: [(IncidentType?, Int, TimeInterval)] = [
            (.accident, 2250, 20), (.roadClosed, 2250, 20),
            (.hazard, 1500, 15), (.roadwork, 1875, 15),
            (.police, 1125, 15), (nil, 1125, 15)
        ]
        for (type, meters, duration) in cases {
            try checkBoundary(type, speed: 25, meters: meters)
            var queue = RoadAlertQueue(uid: nil)
            queue.update([RoadAlert(id: "alert", type: type, point: straight.b)], now: Date(), moving: true)
            XCTAssertEqual(queue.duration, duration)
        }
        try checkBoundary(.accident, speed: 110 / 3.6, meters: 2750)
        try checkBoundary(.accident, speed: 120 / 3.6, meters: 3000)
        try checkBoundary(.roadClosed, speed: 40, meters: 3000)
        try checkBoundary(nil, speed: 2, meters: 150)
    }

    private func checkBoundary(_ type: IncidentType?, speed: Double, meters: Int) throws {
        func point(_ m: Int) -> MapPoint {
            MapPoint(longitude: 12.07, latitude: 57.48 + Double(m) / 111195)
        }
        let route = [0, 2050, 2200, 2400, 2700, 3200].map(point)
        let roads = zip(route, route.dropFirst()).map { Street(a: $0.0, b: $0.1) }
        let now = Date()
        let driver = Self.drivingFix(now, speed: speed)
        let inside = RoadAlert(id: "alert", type: type, point: point(meters - 1))
        let outside = RoadAlert(id: "alert", type: type, point: point(meters + 1))
        for guidance in [nil, route] {
            let corridor = try XCTUnwrap(RoadCorridor(fix: driver, now: now, route: guidance, streets: roads))
            XCTAssertEqual(corridor.match(inside, active: false)?.meters, meters - 1)
            XCTAssertNil(corridor.match(outside, active: false))
        }
        XCTAssertTrue(StreetTile.needed(fix: driver, alerts: [inside]).contains(StreetTile.at(inside.point)))
        let distant = RoadAlert(id: "alert", type: type, point: point(meters + 50))
        XCTAssertTrue(StreetTile.needed(fix: driver, alerts: [distant]).isEmpty)
    }

    func testRoadAlertsRejectParallelRoadBridgeWrongDirectionAndMissingData() throws {
        let now = Date()
        let fix = Self.drivingFix(now)
        let parallel = Street(a: MapPoint(longitude: 12.0702,latitude: 57.479),
                              b: MapPoint(longitude: 12.0702,latitude: 57.491))
        let bridge = Street(a: MapPoint(longitude: 12.065,latitude: 57.484),
                            b: MapPoint(longitude: 12.075,latitude: 57.484), level: "bridge")
        let roads = [straight, parallel, bridge]
        let routes: [[MapPoint]?] = [nil, [straight.a,straight.b]]
        for route in routes {
            let path = try XCTUnwrap(RoadCorridor(fix: fix, now: now, route: route, streets: roads))
            func match(_ lng: Double, _ lat: Double, road: String? = nil) -> RoadAlert? {
                let item = RoadAlert(id: "a", type: .accident,
                    point: MapPoint(longitude: lng, latitude: lat), road: road)
                return path.match(item, active: false)
            }
            XCTAssertNil(match(12.0702,57.483))
            XCTAssertNil(match(12.07,57.484))
            XCTAssertNil(match(12.07,57.483,road: "E20"))
            XCTAssertNotNil(match(12.07,57.483))
        }
        XCTAssertNil(RoadCorridor(fix: fix, now: now, route: nil, streets: []))
        let wrongWay = Street(a: straight.b,b: straight.a,oneWay: true)
        XCTAssertNil(RoadCorridor(fix: fix, now: now, route: nil, streets: [wrongWay]))
    }

    func testRoadAlertsFollowCurveAndOnlyTakeExitWithGuidance() throws {
        let now = Date()
        let fix = Self.drivingFix(now)
        let start = MapPoint(longitude: 12.07, latitude: 57.48)
        let fork = MapPoint(longitude: 12.07, latitude: 57.482)
        let end = MapPoint(longitude: 12.074, latitude: 57.484)
        let exit = MapPoint(longitude: 12.07, latitude: 57.485)
        let roads = [Street(a: start,b: fork,ref: "E6"), Street(a: fork,b: end,ref: "E6"),
                     Street(a: fork,b: exit,kind: "motorway_link")]
        let free = try XCTUnwrap(RoadCorridor(fix: fix, now: now, route: nil, streets: roads))
        let crash = RoadAlert(id: "a", type: .accident, point: end)
        let matched = try XCTUnwrap(free.match(crash, active: false))
        XCTAssertTrue((545...552).contains(matched.meters))
        XCTAssertEqual(Double(matched.meters) / 20, matched.seconds, accuracy: 0.05)
        let ramp = RoadAlert(id: "b", type: .hazard, point: exit)
        XCTAssertNil(free.match(ramp, active: false))
        let guided = RoadCorridor(fix: fix, now: now, route: [start,fork,fork,exit], streets: roads)
        XCTAssertNotNil(guided?.match(ramp, active: false))
        let other = Street(a: fork,b: MapPoint(longitude: 12.066,latitude: 57.484),ref: "E6")
        let split = RoadCorridor(fix: fix, now: now, route: nil, streets: [roads[0],roads[1],other])
        XCTAssertNil(split?.match(crash, active: false))
    }

    func testVectorTileClipsBuffersAndJoinsRoadAcrossBoundary() throws {
        // MVT road layers containing the two buffered halves of a one-way E6 bridge.
        let left = try XCTUnwrap(Data(base64Encoded: "Gmd4AgoEcm9hZBIXEggAAAEBAgIDAxgCIgkJ6DmAIAqEBwAaBWNsYXNzGgNyZWYaBm9uZXdheRoJc3RydWN0dXJlIgoKCG1vdG9yd2F5IgQKAkU2IgYKBHRydWUiCAoGYnJpZGdlKIAg"))
        let right = try XCTUnwrap(Data(base64Encoded: "GmZ4AgoEcm9hZBIWEggAAAEBAgIDAxgCIggJY4AgCrwFABoFY2xhc3MaA3JlZhoGb25ld2F5GglzdHJ1Y3R1cmUiCgoIbW90b3J3YXkiBAoCRTYiBgoEdHJ1ZSIICgZicmlkZ2UogCA="))
        let west = try XCTUnwrap(StreetTile(x: 8740,y: 5000).decode(left).first)
        let east = try XCTUnwrap(StreetTile(x: 8741,y: 5000).decode(right).first)
        XCTAssertEqual(west.b, east.a)
        XCTAssertTrue(east.oneWay)
        XCTAssertEqual(east.ref, "E6")
        XCTAssertEqual(east.level, "bridge")
        let date = Date()
        let fix = try XCTUnwrap(LocationFix.of(latitude: west.a.latitude, longitude: west.a.longitude,
            timestamp: date, accuracyMeters: 5, headingDegrees: 90, speedMetersPerSecond: 20))
        let path = RoadCorridor(fix: fix, now: date, route: nil, streets: [west,east])
        XCTAssertNotNil(path?.match(RoadAlert(id: "a", type: .accident, point: east.b), active: false))
        XCTAssertThrowsError(try StreetTile(x: 0,y: 0).decode(Data([26,99])))
        XCTAssertTrue(StreetTile.needed(fix: fix, alerts: []).isEmpty)
    }

    func testRoadAlertDeadlinesAtNinetyKph() {
        let now = Date()
        var queue = RoadAlertQueue(uid: nil)
        let target = straight.b
        func tick(_ t: Double) {
            let alerts = [RoadAlert(id: "a", type: .accident, point: target, seconds: 36 - t),
                          RoadAlert(id: "camera", type: nil, point: target, seconds: 20 - t),
                          RoadAlert(id: "p", type: .police, point: target, seconds: 8 - t)]
            queue.update(alerts.filter { $0.seconds > 0 }, now: now.addingTimeInterval(t), moving: true)
        }
        tick(0)
        XCTAssertEqual(queue.current?.id, "p")
        XCTAssertEqual(queue.pending, 2)
        XCTAssertEqual(queue.duration, 5)
        tick(1)
        XCTAssertEqual(queue.current?.id, "p")
        tick(5)
        XCTAssertEqual(queue.current?.id, "camera")
        XCTAssertEqual(queue.pending, 1)
        XCTAssertEqual(queue.duration, 8)
        tick(13)
        XCTAssertEqual(queue.current?.id, "a")
        XCTAssertEqual(queue.pending, 0)
        XCTAssertEqual(queue.duration, 20)
        tick(32)
        XCTAssertEqual(queue.current?.id, "a")
        tick(33)
        XCTAssertNil(queue.current)
    }

    func testRoadAlertLateArrivalShortensDisplayAndUpdatesCount() {
        let now = Date()
        var queue = RoadAlertQueue(uid: nil)
        let a = RoadAlert(id: "camera", type: nil, point: straight.b)
        let b = RoadAlert(id: "pin", type: .police, point: straight.b, seconds: 9)
        queue.update([a], now: now, moving: true)
        queue.update([a,b,b], now: now.addingTimeInterval(1), moving: true)
        XCTAssertEqual(queue.pending, 1)
        XCTAssertEqual(queue.duration, 5)
        queue.update([a], now: now.addingTimeInterval(2), moving: true)
        XCTAssertEqual(queue.pending, 0)
        queue.update([a,b], now: now.addingTimeInterval(6), moving: true)
        XCTAssertEqual(queue.current?.id, "pin")
    }

    private static func drivingFix(_ now: Date, speed: Double = 20) -> LocationFix {
        LocationFix.of(latitude: 57.48, longitude: 12.07, timestamp: now,
                       accuracyMeters: 5, headingDegrees: 0, speedMetersPerSecond: speed)!
    }

    func testPolicePinAndIncidentArrivingOnDifferentPollsWarnOnce() {
        let now = Date()
        let point = MapPoint(longitude: 12.07, latitude: 57.484)
        let pin = RoadAlert(id: "police:pin", type: .police, point: point)
        var report = RoadAlert(id: "incident", type: .police, point: point)
        var queue = RoadAlertQueue(uid: nil)
        queue.update([pin], now: now, moving: true)
        XCTAssertEqual(queue.current?.id, pin.id)
        queue.dismiss()
        report.pairedPinIDs = [pin.id]
        queue.update([report], now: now.addingTimeInterval(1), moving: true)
        XCTAssertNil(queue.current)
        report.pairedPinIDs = []
        queue.update([report], now: now.addingTimeInterval(2), moving: true)
        XCTAssertNil(queue.current)
    }

    func testQueueExpiryPriorityDetourAndRestart() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let now = Date()
        let point = MapPoint(longitude: 12.07, latitude: 57.484)
        let a = RoadAlert(id: "a", type: .police, point: point)
        let b = RoadAlert(id: "b", type: .police, point: point)
        let crash = RoadAlert(id: "c", type: .accident, point: point)
        var queue = RoadAlertQueue(uid: "test", defaults: defaults)
        queue.update([a, b], now: now, moving: true)
        XCTAssertEqual(queue.current?.id, "a")
        queue.update([a, b], now: now.addingTimeInterval(7), moving: true)
        XCTAssertEqual(queue.current?.id, "a")
        queue.update([a, b], now: now.addingTimeInterval(8), moving: true)
        XCTAssertEqual(queue.current?.id, "b")
        queue.update([a, b, crash], now: now.addingTimeInterval(16), moving: true)
        XCTAssertEqual(queue.current?.id, "c")
        queue.update([], now: now.addingTimeInterval(17), moving: true)
        XCTAssertNil(queue.current)
        queue = RoadAlertQueue(uid: "test", defaults: defaults)
        queue.update([a, b, crash], now: now.addingTimeInterval(90), moving: true)
        XCTAssertNil(queue.current)
        queue.update([a], now: now.addingTimeInterval(1900), moving: true)
        XCTAssertEqual(queue.current, a)
    }

    func testIncidentAgeUsesMemberCreatedAtAndImportedPostedAt() {
        let now = Date(timeIntervalSince1970: 100_000)
        let member = Self.incident(
            id: "member", type: .hazard,
            createdAt: now.addingTimeInterval(-5 * 60),
            postedAt: now.addingTimeInterval(-2 * 3_600)
        )
        let imported = Self.incident(
            id: "imported", type: .roadwork, source: "trafikverket",
            createdAt: now.addingTimeInterval(-5 * 60),
            postedAt: now.addingTimeInterval(-2 * 3_600)
        )

        XCTAssertEqual(member.reportedAt, member.createdAt)
        XCTAssertEqual(imported.reportedAt, imported.postedAt)
        XCTAssertEqual(
            IncidentAge.localizedDescription(for: member, now: now),
            String.localizedStringWithFormat(
                NSLocalizedString("incidents.ageMinutes", comment: ""), 5
            )
        )
        XCTAssertEqual(
            IncidentAge.localizedDescription(for: imported, now: now),
            String.localizedStringWithFormat(
                NSLocalizedString("incidents.ageHours", comment: ""), 2
            )
        )
    }

    func testAgeFilterMatchesAndroidBoundariesAndNeverHidesMemberOrUnknownAgeReports() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        for option in IncidentAgeOption.allCases {
            guard let limit = option.maxAge else { continue }
            let boundary = Self.incident(id: "boundary", type: .roadwork, source: "trafikverket",
                                         postedAt: now.addingTimeInterval(-limit))
            let stale = Self.incident(id: "stale", type: .roadwork, source: "trafikverket",
                                      createdAt: now, postedAt: now.addingTimeInterval(-limit - 1))
            XCTAssertTrue(option.isVisible(boundary, now: now))
            XCTAssertFalse(option.isVisible(stale, now: now))
            XCTAssertTrue(IncidentAgeOption.all.isVisible(stale, now: now))
            XCTAssertTrue(option.isVisible(Self.incident(id: "unknown", type: .roadwork,
                                                         source: "trafikverket"), now: now))
            XCTAssertTrue(option.isVisible(Self.incident(id: "member", type: .hazard,
                                                         postedAt: now.addingTimeInterval(-limit - 1)), now: now))
            XCTAssertTrue(option.isVisible(Self.incident(id: "future", type: .roadwork,
                                                         source: "trafikverket", postedAt: now.addingTimeInterval(1)), now: now))
        }
        XCTAssertEqual(IncidentAgeOption.week1.maxAge, 7 * 86_400)
        XCTAssertEqual(IncidentAgeOption.fromStoredName(nil), .all)
        XCTAssertEqual(IncidentAgeOption.fromStoredName("unknown"), .all)
        for option in IncidentAgeOption.allCases {
            XCTAssertEqual(IncidentAgeOption.fromStoredName(option.rawValue), option)
        }
    }

    @MainActor
    func testAgeChangesImmediatelyUpdateNativeAndOverlayMarkersWithoutDiscardingReports() async {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let repository = FakeIncidentRepository()
        repository.nearby = [
            Self.incident(id: "stale", type: .roadwork, source: "trafikverket",
                          postedAt: now.addingTimeInterval(-8 * 86_400)),
            Self.incident(id: "boundary", type: .roadwork, source: "trafikverket",
                          postedAt: now.addingTimeInterval(-7 * 86_400)),
            Self.incident(id: "unknown", type: .roadwork, source: "trafikverket"),
            Self.incident(id: "member", type: .hazard, createdAt: now.addingTimeInterval(-30 * 86_400)),
        ]
        let coordinator = IncidentMapCoordinator(
            incidentRepository: repository, policeRepository: nil, currentUid: "me",
            now: { now }, pollInterval: .seconds(60)
        )
        let surface = Self.surface()
        coordinator.start(surface: surface, provider: StubLocationProvider())
        defer { coordinator.stop() }
        await waitUntil { surface.incidentMarkers.count == 4 }
        coordinator.selectMarker(id: "stale")
        XCTAssertNotNil(coordinator.selectedIncident)

        coordinator.setIncidentMaxAge(.week1)
        XCTAssertNil(coordinator.selectedIncident)
        XCTAssertEqual(surface.incidentMarkers.map(\.id), ["boundary", "unknown", "member"])
        let overlay = IncidentLayerPresentation.markers(
            enabled: true, incidents: coordinator.visibleIncidents, policeReports: coordinator.policeReports
        )
        XCTAssertEqual(overlay.map(\.id), surface.incidentMarkers.map(\.id))
        coordinator.selectMarker(id: "stale")
        XCTAssertNil(coordinator.selectedIncident)
        XCTAssertEqual(coordinator.incidents.count, 4)

        coordinator.setIncidentMaxAge(.all)
        XCTAssertEqual(surface.incidentMarkers.count, 4)
        coordinator.setIncidentMaxAge(.week1)

        coordinator.setTrafficAlertsEnabled(false)
        XCTAssertEqual(coordinator.incidentMaxAge, .week1)
        XCTAssertTrue(surface.incidentMarkers.isEmpty)
    }

    func testMarkerAccessibilityLabelsDescribeTypePoliceAndClearedState() {
        let hazard = Self.incident(id: "hazard", type: .hazard)
        let cleared = Self.incident(
            id: "cleared", type: .roadwork, reportedCleared: true
        )
        let police = Self.police(id: "pin")

        XCTAssertEqual(
            IncidentAccessibility.markerLabel(
                id: hazard.id, incidents: [hazard, cleared], policeReports: [police]
            ),
            NSLocalizedString("incidents.typeHazard", comment: "")
        )
        XCTAssertTrue(IncidentAccessibility.markerLabel(
            id: cleared.id, incidents: [hazard, cleared], policeReports: [police]
        ).contains(NSLocalizedString("incidents.typeRoadwork", comment: "")))
        XCTAssertEqual(
            IncidentAccessibility.markerLabel(
                id: "police:pin", incidents: [], policeReports: [police]
            ),
            NSLocalizedString("police.markerLabel", comment: "")
        )
    }

    func testClearVotePayloadCarriesKnownSimulationSignal() {
        let fix = LocationFix.of(
            latitude: 57.48, longitude: 12.07,
            timestamp: Date(timeIntervalSince1970: 123),
            isSimulatedBySoftware: true
        )!
        let payload = FirebaseIncidentRepository.reportClearedPayload(
            incidentId: "incident", fix: fix
        )
        XCTAssertEqual(payload["mockLocationReported"] as? Bool, true)

        let unknown = FirebaseIncidentRepository.reportClearedPayload(
            incidentId: "incident", fix: Self.fix()
        )
        XCTAssertNil(unknown["mockLocationReported"])
    }

    @MainActor
    func testPoliceIncidentReportCreatesBothRecordsAndOneVisibleMarker() async {
        let incidentRepository = FakeIncidentRepository()
        let policeRepository = FakePoliceRepository()
        let coordinator = IncidentMapCoordinator(
            incidentRepository: incidentRepository,
            policeRepository: policeRepository,
            currentUid: "me"
        )
        let surface = StubMapSurface(initialState: .loaded, autoLoad: false)
        coordinator.start(surface: surface, provider: StubLocationProvider())
        defer { coordinator.stop() }

        await coordinator.report(.police, at: MapPoint(longitude: 12.07, latitude: 57.48))

        XCTAssertEqual(incidentRepository.reportCalls, 1)
        XCTAssertEqual(policeRepository.reportSources, ["manual"])
        XCTAssertEqual(coordinator.incidents.count, 1)
        XCTAssertEqual(coordinator.policeReports.count, 1)
        XCTAssertEqual(surface.incidentMarkers.count, 1, "coincident police layers must de-duplicate")
        XCTAssertEqual(coordinator.feedback, .success("incidents.reportSuccess"))
    }

    @MainActor
    func testConfirmPatchesCountsAndClearWithoutFixDoesNotCallBackend() async {
        let repository = FakeIncidentRepository()
        let coordinator = IncidentMapCoordinator(
            incidentRepository: repository,
            policeRepository: nil,
            currentUid: "viewer"
        )
        let surface = StubMapSurface(initialState: .loaded, autoLoad: false)
        await coordinator.report(.hazard, at: MapPoint(longitude: 12.07, latitude: 57.48))
        coordinator.selectMarker(id: "incident")

        await coordinator.confirmSelectedIncident()
        XCTAssertEqual(coordinator.selectedIncident?.confirmationCount, 3)

        await coordinator.clearSelectedIncident()
        XCTAssertEqual(repository.clearCalls, 0)
        XCTAssertEqual(coordinator.feedback, .error("incidents.clearedNoLocation"))
        _ = surface
    }

    @MainActor
    func testCurrentLocationReportWaitsForFirstAuthorizedFixWithoutPrompting() async {
        let repository = FakeIncidentRepository()
        let provider = StubLocationProvider(authorization: .whileInUse)
        let coordinator = IncidentMapCoordinator(
            incidentRepository: repository, policeRepository: nil, currentUid: "me",
            fixWaitTimeout: .seconds(1)
        )
        coordinator.start(
            surface: StubMapSurface(initialState: .loaded, autoLoad: false),
            provider: provider
        )
        defer { coordinator.stop() }

        let reporting = Task { await coordinator.report(.hazard, at: nil) }
        try? await Task.sleep(for: .milliseconds(100))
        provider.emitFix(Self.fix())
        await reporting.value

        XCTAssertEqual(repository.reportCalls, 1)
        XCTAssertEqual(provider.whenInUseRequestCount, 0)
    }

    @MainActor
    func testRevocationClearsCachedFixAndBlocksCurrentLocationUploads() async {
        let incidentRepository = FakeIncidentRepository()
        let policeRepository = FakePoliceRepository()
        let provider = StubLocationProvider(authorization: .whileInUse)
        let coordinator = IncidentMapCoordinator(
            incidentRepository: incidentRepository,
            policeRepository: policeRepository,
            currentUid: "me",
            fixWaitTimeout: .milliseconds(50)
        )
        coordinator.start(
            surface: StubMapSurface(initialState: .loaded, autoLoad: false),
            provider: provider
        )
        defer { coordinator.stop() }
        provider.emitFix(Self.fix())
        await waitUntil { coordinator.latestFix != nil }
        provider.setAuthorization(.denied)

        await coordinator.report(.hazard, at: nil)
        let convoyReported = await coordinator.reportPoliceAtCurrentLocation()

        XCTAssertNil(coordinator.latestFix)
        XCTAssertEqual(incidentRepository.reportCalls, 0)
        XCTAssertFalse(convoyReported)
        XCTAssertTrue(policeRepository.reportSources.isEmpty)
        XCTAssertEqual(provider.whenInUseRequestCount, 0)
    }

    @MainActor
    func testClearVoteRejectsStaleFix() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let repository = FakeIncidentRepository()
        let provider = StubLocationProvider(authorization: .whileInUse)
        let coordinator = IncidentMapCoordinator(
            incidentRepository: repository, policeRepository: nil, currentUid: "viewer",
            now: { now }, maximumFixAge: 30, fixWaitTimeout: .milliseconds(50)
        )
        coordinator.start(
            surface: StubMapSurface(initialState: .loaded, autoLoad: false),
            provider: provider
        )
        defer { coordinator.stop() }
        await coordinator.report(.hazard, at: MapPoint(longitude: 12.07, latitude: 57.48))
        coordinator.selectMarker(id: "incident")
        provider.emitFix(Self.fix(timestamp: now))
        await waitUntil { coordinator.latestFix != nil }
        provider.emitFix(Self.fix(timestamp: now.addingTimeInterval(-31)))
        await waitUntil { coordinator.latestFix == nil }

        await coordinator.clearSelectedIncident()

        XCTAssertEqual(repository.clearCalls, 0)
        XCTAssertEqual(coordinator.feedback, .error("incidents.clearedNoLocation"))
    }

    @MainActor
    func testShowPlaceResolvesLiveReportsAndDoesNotRedirectGuidance() async {
        let now = Date()
        let repository = FakeIncidentRepository()
        repository.nearby = [Self.incident(id: "a", type: .accident, latitude: 57.484),
                             Self.incident(id: "gone", type: .hazard, latitude: 57.483, reportedCleared: true)]
        let police = FakePoliceRepository()
        police.nearby = [
            Self.police(id: "expired", latitude: 57.481, expiresAt: now),
            Self.police(id: "mine", latitude: 57.481, expiresAt: now.addingTimeInterval(60), mine: true),
            Self.police(id: "pin", latitude: 57.4832, expiresAt: now.addingTimeInterval(60))
        ]
        let provider = StubLocationProvider(authorization: .whileInUse)
        let coordinator = IncidentMapCoordinator(incidentRepository: repository, policeRepository: police,
            currentUid: "me", now: { now })
        let surface = Self.surface()
        coordinator.start(surface: surface, provider: provider)
        defer { coordinator.stop() }
        provider.emitFix(Self.drivingFix(now))
        await waitUntil { coordinator.latestFix != nil && !coordinator.policeReports.isEmpty }
        coordinator.evaluateAlerts(cameras: nil, route: nil, streets: [straight])
        XCTAssertEqual(coordinator.alerts.current?.id, "a")
        let opened = coordinator.showPlace("a", cameras: nil, previewOnly: false)
        XCTAssertEqual(opened?.point, MapPoint(longitude: 12.07, latitude: 57.484))
        XCTAssertEqual(coordinator.selectedIncident?.id, "a")
        XCTAssertNil(coordinator.alerts.current)
        coordinator.selectedIncident = nil
        coordinator.evaluateAlerts(cameras: nil, route: nil, streets: [straight])
        XCTAssertEqual(coordinator.alerts.current?.id, "police:pin")
        let preview = coordinator.showPlace("police:pin", cameras: nil, previewOnly: true)
        XCTAssertEqual(preview?.point, MapPoint(longitude: 12.07, latitude: 57.4832))
        XCTAssertNil(coordinator.selectedPolice)
        XCTAssertNil(surface.placeRequest)
        coordinator.evaluateAlerts(cameras: nil, route: nil, streets: [straight])
        XCTAssertNil(coordinator.alerts.current)
        repository.nearby = [Self.incident(id: "new", type: .hazard, latitude: 57.485)]
        await coordinator.refresh()
        coordinator.evaluateAlerts(cameras: nil, route: nil, streets: [straight])
        XCTAssertEqual(coordinator.alerts.current?.id, "new")
        repository.nearby = []
        await coordinator.refresh()
        XCTAssertNil(coordinator.showPlace("new", cameras: nil, previewOnly: false))
        XCTAssertNil(coordinator.selectedIncident)
        provider.setAuthorization(.denied)
        await waitUntil { coordinator.latestFix == nil }
        XCTAssertNil(coordinator.alerts.current)
    }

    @MainActor
    func testOlderRefreshCannotOverwriteNewerReportMutation() async {
        let repository = FakeIncidentRepository()
        repository.nearby = [Self.incident(id: "stale", type: .roadwork)]
        repository.listDelay = .milliseconds(150)
        let coordinator = IncidentMapCoordinator(
            incidentRepository: repository, policeRepository: nil, currentUid: "me"
        )
        let surface = Self.surface()

        let refresh = Task { await coordinator.refresh(surface: surface) }
        try? await Task.sleep(for: .milliseconds(30))
        await coordinator.report(.hazard, at: MapPoint(longitude: 12.07, latitude: 57.48))
        await refresh.value

        XCTAssertEqual(coordinator.incidents.map(\.id), ["incident"])
    }

    @MainActor
    func testRefreshDuringHazardUploadCannotRemoveCommittedMarker() async {
        let reportGate = AsyncGate()
        let listGate = AsyncGate()
        let repository = FakeIncidentRepository(reportGate: reportGate, listGate: listGate)
        let coordinator = IncidentMapCoordinator(
            incidentRepository: repository, policeRepository: nil, currentUid: "me"
        )
        let surface = Self.surface()
        let report = Task { await coordinator.report(.hazard, at: MapPoint(longitude: 12.07, latitude: 57.48)) }
        await reportGate.waitUntilEntered()
        let refresh = Task { await coordinator.refresh(surface: surface) }
        await listGate.waitUntilEntered()
        await reportGate.open()
        await report.value
        await listGate.open()
        await refresh.value
        XCTAssertEqual(coordinator.incidents.map(\.id), ["incident"])
    }

    @MainActor
    func testRefreshStartedDuringPoliceReportCannotDropReturnedPin() async {
        let reportGate = AsyncGate()
        let listGate = AsyncGate()
        let police = FakePoliceRepository(reportGate: reportGate, listGate: listGate)
        let provider = StubLocationProvider(authorization: .whileInUse)
        let coordinator = IncidentMapCoordinator(
            incidentRepository: FakeIncidentRepository(), policeRepository: police,
            currentUid: "me", pollInterval: .seconds(60), fixWaitTimeout: .seconds(1)
        )
        // Let the initial polling pass observe no camera/fix and return before
        // providing the location used by this explicitly controlled refresh.
        let surface = StubMapSurface(initialState: .loaded, autoLoad: false)
        coordinator.start(surface: surface, provider: provider)
        defer { coordinator.stop() }
        await Task.yield()
        provider.emitFix(Self.fix())
        await waitUntil { coordinator.latestFix != nil }

        let reporting = Task { await coordinator.reportPoliceAtCurrentLocation() }
        await reportGate.waitUntilEntered()

        // The refresh snapshots the empty server response after the mutation
        // has begun, then remains suspended until the report has committed.
        let refresh = Task { await coordinator.refresh(surface: surface) }
        await listGate.waitUntilEntered()
        await reportGate.open()
        let reported = await reporting.value
        XCTAssertTrue(reported)
        XCTAssertEqual(coordinator.policeReports.map(\.id), ["police"])

        await listGate.open()
        await refresh.value

        XCTAssertEqual(coordinator.policeReports.map(\.id), ["police"])
        XCTAssertEqual(surface.incidentMarkers.map(\.id), ["police:police"])
    }

    @MainActor
    func testDisabledLayerUploadsReportsWithoutPresentingThem() async {
        let incident = FakeIncidentRepository()
        let police = FakePoliceRepository()
        let provider = StubLocationProvider(authorization: .whileInUse)
        let coordinator = IncidentMapCoordinator(
            incidentRepository: incident, policeRepository: police, currentUid: "me",
            fixWaitTimeout: .seconds(1)
        )
        coordinator.setTrafficAlertsEnabled(false)
        let surface = StubMapSurface(initialState: .loaded, autoLoad: false)
        coordinator.start(surface: surface, provider: provider)
        defer { coordinator.stop() }
        provider.emitFix(Self.fix())
        await waitUntil { coordinator.latestFix != nil }

        await coordinator.report(.hazard, at: MapPoint(longitude: 12.07, latitude: 57.48))
        let policeReported = await coordinator.reportPoliceAtCurrentLocation()

        XCTAssertEqual(incident.reportCalls, 1)
        XCTAssertEqual(police.reportSources, ["convoy"])
        XCTAssertTrue(policeReported)
        XCTAssertEqual(coordinator.incidents.map(\.id), ["incident"])
        XCTAssertEqual(coordinator.policeReports.map(\.id), ["police"])
        XCTAssertTrue(surface.incidentMarkers.isEmpty)
    }

    @MainActor
    func testLayerToggleRoundTripPreservesInFlightIncidentReport() async {
        let reportGate = AsyncGate()
        let repository = FakeIncidentRepository(reportGate: reportGate)
        let coordinator = IncidentMapCoordinator(
            incidentRepository: repository, policeRepository: nil, currentUid: "me"
        )

        let reporting = Task {
            await coordinator.report(
                .hazard, at: MapPoint(longitude: 12.07, latitude: 57.48)
            )
        }
        await reportGate.waitUntilEntered()
        coordinator.setTrafficAlertsEnabled(false)
        coordinator.setTrafficAlertsEnabled(true)
        await reportGate.open()
        await reporting.value

        XCTAssertEqual(repository.reportCalls, 1)
        XCTAssertEqual(coordinator.incidents.map(\.id), ["incident"])
        XCTAssertEqual(coordinator.feedback, .success("incidents.reportSuccess"))
    }

    @MainActor
    func testDisablingLayerHidesButPreservesInFlightPoliceReport() async {
        let reportGate = AsyncGate()
        let police = FakePoliceRepository(reportGate: reportGate)
        let provider = StubLocationProvider(authorization: .whileInUse)
        let coordinator = IncidentMapCoordinator(
            incidentRepository: FakeIncidentRepository(), policeRepository: police,
            currentUid: "me", pollInterval: .seconds(60), fixWaitTimeout: .seconds(1)
        )
        let surface = StubMapSurface(initialState: .loaded, autoLoad: false)
        coordinator.start(surface: surface, provider: provider)
        defer { coordinator.stop() }
        await Task.yield()
        provider.emitFix(Self.fix())
        await waitUntil { coordinator.latestFix != nil }

        let reporting = Task { await coordinator.reportPoliceAtCurrentLocation() }
        await reportGate.waitUntilEntered()
        coordinator.setTrafficAlertsEnabled(false)
        await reportGate.open()
        let reported = await reporting.value

        XCTAssertTrue(reported)
        XCTAssertEqual(police.reportSources, ["convoy"])
        XCTAssertEqual(coordinator.policeReports.map(\.id), ["police"])
        XCTAssertTrue(surface.incidentMarkers.isEmpty)
        XCTAssertNil(coordinator.feedback)
    }

    @MainActor
    func testServerSignalRefreshesBeforeNextPoll() async {
        let repository = FakeIncidentRepository()
        let coordinator = IncidentMapCoordinator(
            incidentRepository: repository, policeRepository: nil, currentUid: "me", pollInterval: .seconds(60)
        )
        let surface = Self.surface()
        coordinator.start(surface: surface, provider: StubLocationProvider(authorization: .whileInUse))
        defer { coordinator.stop() }
        await waitUntil { repository.listCalls > 0 }
        repository.nearby = [Self.incident(id: "crash", type: .accident)]
        repository.wake?.yield(())
        await waitUntil { !surface.incidentMarkers.isEmpty }
        XCTAssertEqual(coordinator.incidents.first?.id, "crash")
    }

    @MainActor
    func testDisablingTrafficAlertsClearsMarkersAndSuppressesPolling() async {
        let repository = FakeIncidentRepository()
        repository.nearby = [Self.incident(id: "imported", type: .roadwork, source: "trafikverket")]
        let coordinator = IncidentMapCoordinator(
            incidentRepository: repository, policeRepository: nil, currentUid: "me",
            pollInterval: .seconds(60)
        )
        let surface = Self.surface()
        coordinator.start(surface: surface, provider: StubLocationProvider(authorization: .whileInUse))
        defer { coordinator.stop() }
        // start() owns the initial refresh. Launching a second refresh here
        // races the latest-refresh-wins generation guard: the explicit call
        // can correctly return after being superseded but before the polling
        // refresh publishes its markers. Wait for that owned poll instead.
        await waitUntil { !surface.incidentMarkers.isEmpty }
        let callsBeforeDisable = repository.listCalls

        coordinator.setTrafficAlertsEnabled(false)
        await coordinator.refresh(surface: surface)

        XCTAssertTrue(surface.incidentMarkers.isEmpty)
        XCTAssertTrue(coordinator.incidents.isEmpty)
        XCTAssertEqual(repository.listCalls, callsBeforeDisable)
    }

    @MainActor
    func testDisabledTrafficLayerSuppressesPolice() async {
        let now = Date(timeIntervalSince1970: 10_000)
        let police = FakePoliceRepository()
        police.nearby = [Self.police(id: "near", expiresAt: now.addingTimeInterval(60))]
        let provider = StubLocationProvider(authorization: .whileInUse)
        let coordinator = IncidentMapCoordinator(
            incidentRepository: FakeIncidentRepository(), policeRepository: police,
            currentUid: "me", now: { now }, pollInterval: .seconds(60)
        )
        let surface = Self.surface()
        coordinator.start(surface: surface, provider: provider)
        defer { coordinator.stop() }
        coordinator.setTrafficAlertsEnabled(false)
        provider.emitFix(Self.fix(timestamp: now))
        await waitUntil { coordinator.latestFix != nil }

        await coordinator.refresh(surface: surface)

        XCTAssertEqual(police.listCalls, 0)
        coordinator.evaluateAlerts(cameras: nil, route: nil, streets: [straight])
        XCTAssertNil(coordinator.alerts.current)
        XCTAssertTrue(surface.incidentMarkers.isEmpty)
    }

    func testTrafikverketRowsAreIdentifiedForVisibleAttribution() {
        XCTAssertTrue(Self.incident(id: "tv", type: .roadwork, source: "trafikverket").isImported)
        XCTAssertFalse(Self.incident(id: "member", type: .roadwork).isImported)
        XCTAssertTrue(IncidentAttribution.markerIsVisible(
            MapScreenPoint(x: 50, y: 75, trustworthy: true), width: 100, height: 100
        ))
        XCTAssertFalse(IncidentAttribution.markerIsVisible(
            MapScreenPoint(x: 50, y: 75, trustworthy: false), width: 100, height: 100
        ))
        XCTAssertFalse(IncidentAttribution.markerIsVisible(
            MapScreenPoint(x: 150, y: 75, trustworthy: true), width: 100, height: 100
        ))
    }

    func testDisabledLayerPresentationHidesMarkersAndAttributionDefensively() {
        let imported = Self.incident(
            id: "tv", type: .roadwork, source: "trafikverket"
        )
        let police = Self.police(id: "police")

        XCTAssertTrue(IncidentLayerPresentation.markers(
            enabled: false, incidents: [imported], policeReports: [police]
        ).isEmpty)
        XCTAssertTrue(IncidentLayerPresentation.importedIncidents(
            enabled: false, incidents: [imported]
        ).isEmpty)
        XCTAssertEqual(IncidentLayerPresentation.markers(
            enabled: true, incidents: [imported], policeReports: [police]
        ).map(\.id), ["tv", "police:police"])
        XCTAssertEqual(IncidentLayerPresentation.importedIncidents(
            enabled: true, incidents: [imported]
        ).map(\.id), ["tv"])
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: @escaping @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("Condition was not met", file: file, line: line)
    }

    private static func incident(
        id: String,
        type: IncidentType,
        latitude: Double = 57.48,
        longitude: Double = 12.07,
        source: String = "user",
        createdAt: Date? = nil,
        postedAt: Date? = nil,
        reportedCleared: Bool = false
    ) -> RoadIncident {
        RoadIncident(
            id: id, type: type, longitude: longitude, latitude: latitude,
            note: nil, source: source, reporterUid: "reporter",
            createdAt: createdAt, postedAt: postedAt, confirmationCount: 0,
            clearedCount: 0, reportedCleared: reportedCleared
        )
    }

    private static func fix(
        timestamp: Date = Date(), latitude: Double = 57.48, longitude: Double = 12.07
    ) -> LocationFix {
        LocationFix.of(latitude: latitude, longitude: longitude, timestamp: timestamp)!
    }

    @MainActor
    private static func surface() -> StubMapSurface {
        let surface = StubMapSurface(initialState: .loaded, autoLoad: false)
        surface.setCameraSnapshotForTest(MapCameraSnapshot(
            latitude: 57.48, longitude: 12.07, zoom: 15, bearing: 0, pitch: 0
        ))
        return surface
    }

    private static func police(
        id: String,
        latitude: Double = 57.48,
        longitude: Double = 12.07,
        expiresAt: Date = Date().addingTimeInterval(60),
        mine: Bool = false
    ) -> PoliceReport {
        PoliceReport(
            id: id, latitude: latitude, longitude: longitude, source: "manual",
            expiresAt: expiresAt, mine: mine, confirmationCount: 0, disputeCount: 0
        )
    }

    private final class FakeIncidentRepository: IncidentRepository, @unchecked Sendable {
        private let lock = NSLock()
        var wake: AsyncStream<Void>.Continuation?
        func changes() -> AsyncStream<Void> { AsyncStream { wake = $0 } }
        private(set) var reportCalls = 0
        private(set) var clearCalls = 0
        private(set) var listCalls = 0
        var nearby: [RoadIncident] = []
        var listDelay: Duration?
        private let reportGate: AsyncGate?

        private let listGate: AsyncGate?

        init(reportGate: AsyncGate? = nil, listGate: AsyncGate? = nil) {
            self.reportGate = reportGate
            self.listGate = listGate
        }

        func report(type: IncidentType, at point: MapPoint, note: String?) async throws -> RoadIncident {
            lock.withLock { reportCalls += 1 }
            if let reportGate { await reportGate.wait() }
            return IncidentMapTests.incident(
                id: "incident", type: type, latitude: point.latitude, longitude: point.longitude
            )
        }

        func listNearby(center: MapPoint, radiusMeters: Double) async throws -> [RoadIncident] {
            lock.withLock { listCalls += 1 }
            let snapshot = nearby
            if let listGate { await listGate.wait() }
            if let listDelay { try await Task.sleep(for: listDelay) }
            return snapshot
        }
        func remove(incidentId: String) async throws {}
        func confirm(incidentId: String) async throws -> IncidentConfirmation {
            IncidentConfirmation(
                confirmationCount: 3, clearedCount: 1,
                reportedCleared: false, alreadyConfirmed: false
            )
        }
        func reportCleared(incidentId: String, fix: LocationFix) async throws -> IncidentClearResult {
            lock.withLock { clearCalls += 1 }
            return IncidentClearResult(
                clearedCount: 1, confirmationCount: 3, reportedCleared: false,
                removed: false, alreadyVoted: false
            )
        }
    }

    private final class FakePoliceRepository: PoliceRepository, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var reportSources: [String] = []
        private(set) var listCalls = 0
        var nearby: [PoliceReport] = []
        private let reportGate: AsyncGate?
        private let listGate: AsyncGate?

        init(reportGate: AsyncGate? = nil, listGate: AsyncGate? = nil) {
            self.reportGate = reportGate
            self.listGate = listGate
        }

        func report(at point: MapPoint, source: String) async throws -> PoliceReport {
            lock.withLock { reportSources.append(source) }
            if let reportGate { await reportGate.wait() }
            return IncidentMapTests.police(
                id: "police", latitude: point.latitude, longitude: point.longitude
            )
        }
        func listNearby(center: MapPoint, radiusMeters: Double) async throws -> [PoliceReport] {
            lock.withLock { listCalls += 1 }
            let snapshot = nearby
            if let listGate { await listGate.wait() }
            return snapshot
        }
        func remove(policeReportId: String) async throws -> Bool { true }
        func confirm(policeReportId: String) async throws -> PoliceVerification {
            PoliceVerification(
                policeReportId: policeReportId, confirmationCount: 1,
                disputeCount: 0, alreadyVoted: false, switched: false
            )
        }
        func dispute(policeReportId: String) async throws -> PoliceVerification {
            PoliceVerification(
                policeReportId: policeReportId, confirmationCount: 0,
                disputeCount: 1, alreadyVoted: false, switched: false
            )
        }
    }

    private actor AsyncGate {
        private var entered = false
        private var isOpen = false
        private var gateContinuations: [CheckedContinuation<Void, Never>] = []
        private var entryContinuations: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            entered = true
            let entryContinuations = self.entryContinuations
            self.entryContinuations.removeAll()
            entryContinuations.forEach { $0.resume() }
            guard !isOpen else { return }
            await withCheckedContinuation { gateContinuations.append($0) }
        }

        func waitUntilEntered() async {
            guard !entered else { return }
            await withCheckedContinuation { entryContinuations.append($0) }
        }

        func open() {
            isOpen = true
            let gateContinuations = self.gateContinuations
            self.gateContinuations.removeAll()
            gateContinuations.forEach { $0.resume() }
        }
    }
}
