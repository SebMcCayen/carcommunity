import Foundation
import Observation

enum IncidentFeedback: Equatable, Sendable {
    case success(String)
    case error(String)
}

@MainActor
@Observable
final class IncidentMapCoordinator {
    private let incidentRepository: IncidentRepository?
    private let policeRepository: PoliceRepository?
    private let currentUid: String?
    private let now: @Sendable () -> Date
    private let pollInterval: Duration
    private let maximumFixAge: TimeInterval
    private let fixWaitTimeout: Duration
    private(set) var alerts: RoadAlertQueue

    private(set) var incidents: [RoadIncident] = []
    private(set) var policeReports: [PoliceReport] = []
    private(set) var latestFix: LocationFix?
    private(set) var busy = false
    private(set) var feedback: IncidentFeedback?
    private(set) var trafficAlertsEnabled = true
    private(set) var incidentMaxAge: IncidentAgeOption = .all
    var selectedIncident: RoadIncident?
    var selectedPolice: PoliceReport?
    var reportSheetPresented = false
    var pendingMapReportType: IncidentType?

    var available: Bool { incidentRepository != nil }
    var selectedIncidentOwned: Bool { selectedIncident?.isOwned(by: currentUid) == true }
    var feedbackKey: String? {
        switch feedback {
        case .success(let key), .error(let key): key
        case nil: nil
        }
    }

    @ObservationIgnored private weak var surface: (any MapSurface)?
    @ObservationIgnored private weak var locationProvider: (any LocationProvider)?
    @ObservationIgnored nonisolated(unsafe) private var fixTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var authorizationTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var signalTask: Task<Void, Never>?
    @ObservationIgnored private var incidentGeneration = 0
    @ObservationIgnored nonisolated(unsafe) private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var mutationGeneration = 0
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var contextGeneration = 0

    init(
        incidentRepository: IncidentRepository?,
        policeRepository: PoliceRepository?,
        currentUid: String?,
        now: @escaping @Sendable () -> Date = { Date() },
        pollInterval: Duration = .seconds(15),
        maximumFixAge: TimeInterval = 30,
        fixWaitTimeout: Duration = .seconds(3),
        alertDefaults: UserDefaults? = nil
    ) {
        self.incidentRepository = incidentRepository
        self.policeRepository = policeRepository
        self.currentUid = currentUid
        self.now = now
        self.pollInterval = pollInterval
        self.maximumFixAge = maximumFixAge
        self.fixWaitTimeout = fixWaitTimeout
        alerts = RoadAlertQueue(uid: currentUid, defaults: alertDefaults)
    }

    deinit {
        fixTask?.cancel()
        authorizationTask?.cancel()
        signalTask?.cancel()
        pollTask?.cancel()
    }

    func start(surface: any MapSurface, provider: any LocationProvider) {
        stop(clearMarkers: false)
        self.surface = surface
        locationProvider = provider
        let fixes = provider.fixes()
        fixTask = Task { [weak self] in
            for await fix in fixes {
                guard !Task.isCancelled, let self else { return }
                guard provider.authorization.isAuthorized else {
                    clearLocation()
                    continue
                }
                latestFix = isFresh(fix) ? fix : nil
            }
        }
        let authorizations = provider.authorizationUpdates()
        authorizationTask = Task { [weak self] in
            for await authorization in authorizations {
                guard !Task.isCancelled, let self else { return }
                if !authorization.isAuthorized {
                    clearLocation()
                }
            }
        }
        startPollingIfNeeded()
    }

    func setIncidentMaxAge(_ option: IncidentAgeOption) {
        guard option != incidentMaxAge else { return }
        incidentMaxAge = option
        reconcileSelections()
        updateMarkers()
    }

    var visibleIncidents: [RoadIncident] {
        let date = now()
        return incidents.filter { incidentMaxAge.isVisible($0, now: date) }
    }

    func setTrafficAlertsEnabled(_ enabled: Bool) {
        guard enabled != trafficAlertsEnabled else { return }
        trafficAlertsEnabled = enabled
        incidentGeneration &+= 1
        refreshGeneration &+= 1
        if !enabled {
            if alerts.current?.type != nil { alerts.dismiss() }
            policeReports = []
            incidents = []
            selectedIncident = nil
            selectedPolice = nil
        }
        updateMarkers()
        // Both police and incident requests belong to Traffic alerts.
        signalTask?.cancel()
        pollTask?.cancel()
        pollTask = nil
        startPollingIfNeeded()
    }

    private func startPollingIfNeeded() {
        guard trafficAlertsEnabled, (available || policeRepository != nil), surface != nil, pollTask == nil else { return }
        if trafficAlertsEnabled, let incidentRepository {
            let stream = incidentRepository.changes()
            signalTask = Task { [weak self] in
                for await _ in stream {
                    guard !Task.isCancelled else { return }
                    await self?.refreshAlerts()
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
            }
        }
        pollTask = Task { [weak self, weak surface] in
            guard let self else { return }
            while !Task.isCancelled {
                await refresh(surface: surface)
                do { try await Task.sleep(for: pollInterval) } catch { return }
            }
        }
    }

    func stop(clearMarkers: Bool = true) {
        invalidateContext()
        fixTask?.cancel()
        authorizationTask?.cancel()
        signalTask?.cancel()
        pollTask?.cancel()
        fixTask = nil
        authorizationTask = nil
        pollTask = nil
        clearLocation()
        if clearMarkers { surface?.setIncidentMarkers([]) }
        surface = nil
        locationProvider = nil
    }

    // A signal should not restart the independent police proximity request.
    private func refreshAlerts() async {
        guard trafficAlertsEnabled, let surface else { return }
        let center = movingCenter ?? surface.cameraSnapshot.map { MapPoint(longitude: $0.longitude, latitude: $0.latitude) }
        if let center {
            await loadAlerts(center, radius: max(RoadAlert.minFetchRadiusMeters, IncidentViewport.radius(surface.visibleRadiusMeters())))
        } else {
            await refresh(surface: surface)
        }
    }

    private func loadAlerts(_ center: MapPoint, radius: Double) async {
        incidentGeneration &+= 1
        let request = incidentGeneration
        let mutations = mutationGeneration
        let rows = await fetchIncidents(center: center, radius: radius)
        guard !Task.isCancelled, request == incidentGeneration, mutations == mutationGeneration,
              trafficAlertsEnabled, let rows else { return }
        incidents = rows
        reconcileSelections()
        updateMarkers()
    }

    func refresh(surface: (any MapSurface)? = nil) async {
        guard trafficAlertsEnabled, available || policeRepository != nil else { return }
        refreshGeneration += 1
        let refresh = refreshGeneration
        let mutations = mutationGeneration
        let targetSurface = surface ?? self.surface
        let cameraCenter = targetSurface?.cameraSnapshot.map {
            MapPoint(longitude: $0.longitude, latitude: $0.latitude)
        }
        let driverCenter: MapPoint? = {
            guard locationProvider?.authorization.isAuthorized == true,
                  let latestFix, isFresh(latestFix) else { return nil }
            return MapPoint(longitude: latestFix.longitude, latitude: latestFix.latitude)
        }()
        let incidentCenter = movingCenter ?? cameraCenter ?? driverCenter
        let policeCenter = driverCenter ?? cameraCenter
        guard incidentCenter != nil || policeCenter != nil else { return }
        let radius = max(RoadAlert.minFetchRadiusMeters, IncidentViewport.radius(targetSurface?.visibleRadiusMeters()))

        async let police = fetchPolice(center: policeCenter, radius: radius)
        if let incidentCenter { await loadAlerts(incidentCenter, radius: radius) }
        let newPolice = await police
        guard !Task.isCancelled, refresh == refreshGeneration,
              mutations == mutationGeneration else { return }
        if let newPolice { policeReports = newPolice.filter { $0.isLive(at: now()) } }
        reconcileSelections()
        updateMarkers()
    }

    func report(_ type: IncidentType, at point: MapPoint?) async {
        guard !busy, let incidentRepository else { return }
        let context = contextGeneration
        busy = true
        defer { busy = false }
        let location: MapPoint?
        if let point {
            location = point
        } else if let fix = await authorizedFreshFix(waitForFirst: true) {
            location = MapPoint(longitude: fix.longitude, latitude: fix.latitude)
        } else {
            location = nil
        }
        guard let location, Self.valid(location) else {
            if contextIsCurrent(context) {
                feedback = .error("incidents.locationUnavailable")
            }
            return
        }
        beginMutation()
        do {
            let reported = try await incidentRepository.report(type: type, at: location, note: nil)
            if contextIsCurrent(context) {
                // A nearby read can start while the upload is in flight.
                // Fence that older snapshot again when the write commits.
                incidentGeneration &+= 1
                upsert(reported)
                updateMarkers()
            }
            if type == .police {
                _ = await reportPolice(
                    at: location,
                    source: "manual",
                    surfaceError: false,
                    presentationContext: context
                )
            }
            if contextIsCurrent(context) {
                feedback = .success("incidents.reportSuccess")
            }
        } catch is CancellationError {
            return
        } catch {
            if contextIsCurrent(context) { feedback = .error("incidents.reportError") }
        }
    }

    /// Uploads an already-authorized location selected by another coordinator
    /// path. Current-location callers must go through
    /// ``reportPoliceAtCurrentLocation(source:surfaceError:)`` so permission
    /// and freshness are checked immediately before the upload.
    @discardableResult
    private func reportPolice(
        at point: MapPoint,
        source: String = "convoy",
        surfaceError: Bool = true,
        presentationContext: Int? = nil
    ) async -> Bool {
        guard Self.valid(point), let policeRepository else { return false }
        let context = presentationContext ?? contextGeneration
        beginMutation()
        do {
            let pin = try await policeRepository.report(at: point, source: source)
            guard contextIsCurrent(context) else { return true }
            // Police reports deliberately do not claim the coordinator-wide
            // busy state: convoy reactions must not block unrelated incident
            // actions while their upload is in flight. Advance the generation
            // again at commit time so a refresh that started after the upload
            // began cannot replace this returned pin with its older snapshot.
            beginMutation()
            upsert(pin)
            updateMarkers()
            return true
        } catch is CancellationError {
            return false
        } catch {
            if surfaceError, contextIsCurrent(context) {
                feedback = .error("incidents.reportError")
            }
            return false
        }
    }

    @discardableResult
    func reportPoliceAtCurrentLocation(
        source: String = "convoy",
        surfaceError: Bool = true
    ) async -> Bool {
        let context = contextGeneration
        guard let fix = await authorizedFreshFix(waitForFirst: true) else {
            if surfaceError, contextIsCurrent(context) {
                feedback = .error("incidents.locationUnavailable")
            }
            return false
        }
        return await reportPolice(
            at: MapPoint(longitude: fix.longitude, latitude: fix.latitude),
            source: source,
            surfaceError: surfaceError,
            presentationContext: context
        )
    }

    func selectMarker(id: String) {
        guard trafficAlertsEnabled else { return }
        if id.hasPrefix(PoliceMapMarker.prefix) {
            let pinId = String(id.dropFirst(PoliceMapMarker.prefix.count))
            selectedPolice = policeReports.first { $0.id == pinId }
            selectedIncident = nil
        } else {
            selectedIncident = visibleIncidents.first { $0.id == id }
            selectedPolice = nil
        }
    }

    func confirmSelectedIncident() async {
        guard trafficAlertsEnabled, !busy,
              let repository = incidentRepository, let selectedIncident else { return }
        let context = contextGeneration
        busy = true
        beginMutation()
        defer { busy = false }
        do {
            let result = try await repository.confirm(incidentId: selectedIncident.id)
            guard contextIsCurrent(context) else { return }
            incidentGeneration &+= 1
            patchIncident(id: selectedIncident.id) {
                $0.confirmationCount = result.confirmationCount
                $0.clearedCount = result.clearedCount
                $0.reportedCleared = result.reportedCleared
            }
            feedback = .success(result.alreadyConfirmed ? "incidents.verifyAlready" : "incidents.verifySuccess")
        } catch is CancellationError {
            return
        } catch {
            if contextIsCurrent(context) { feedback = .error("incidents.verifyError") }
        }
    }

    func clearSelectedIncident() async {
        guard trafficAlertsEnabled, !busy,
              let repository = incidentRepository, let incident = selectedIncident else { return }
        let context = contextGeneration
        guard !incident.isImported else {
            feedback = .error("incidents.clearedImportedExplanation")
            return
        }
        busy = true
        defer { busy = false }
        guard let fix = await authorizedFreshFix(waitForFirst: true) else {
            if contextIsCurrent(context) { feedback = .error("incidents.clearedNoLocation") }
            return
        }
        guard contextIsCurrent(context) else { return }
        beginMutation()
        do {
            let result = try await repository.reportCleared(incidentId: incident.id, fix: fix)
            guard contextIsCurrent(context) else { return }
            incidentGeneration &+= 1
            if result.removed {
                incidents.removeAll { $0.id == incident.id }
                selectedIncident = nil
            } else {
                patchIncident(id: incident.id) {
                    $0.clearedCount = result.clearedCount
                    $0.confirmationCount = result.confirmationCount
                    $0.reportedCleared = result.reportedCleared
                }
            }
            updateMarkers()
            let key = result.removed ? "incidents.clearedRemoved"
                : result.alreadyVoted ? "incidents.clearedAlready" : "incidents.clearedSuccess"
            feedback = .success(key)
        } catch let rejection as IncidentClearRejection {
            if contextIsCurrent(context) {
                feedback = .error(
                    rejection == .outOfRange ? "incidents.clearedTooFar" : "incidents.clearedError"
                )
            }
        } catch is CancellationError {
            return
        } catch {
            if contextIsCurrent(context) { feedback = .error("incidents.clearedError") }
        }
    }

    func removeSelectedIncident() async {
        guard trafficAlertsEnabled, !busy,
              let repository = incidentRepository, let incident = selectedIncident else { return }
        let context = contextGeneration
        busy = true
        beginMutation()
        defer { busy = false }
        do {
            try await repository.remove(incidentId: incident.id)
            guard contextIsCurrent(context) else { return }
            incidentGeneration &+= 1
            incidents.removeAll { $0.id == incident.id }
            selectedIncident = nil
            updateMarkers()
            feedback = .success("incidents.removeSuccess")
        } catch is CancellationError {
            return
        } catch {
            if contextIsCurrent(context) { feedback = .error("incidents.removeError") }
        }
    }

    func verifySelectedPolice(confirm: Bool) async {
        guard trafficAlertsEnabled, !busy,
              let repository = policeRepository, let pin = selectedPolice else { return }
        let context = contextGeneration
        busy = true
        beginMutation()
        defer { busy = false }
        do {
            let result = try await (confirm
                ? repository.confirm(policeReportId: pin.id)
                : repository.dispute(policeReportId: pin.id))
            guard contextIsCurrent(context) else { return }
            patchPolice(id: pin.id) {
                $0.confirmationCount = result.confirmationCount
                $0.disputeCount = result.disputeCount
            }
            let key: String
            if confirm { key = result.alreadyVoted ? "police.confirmAlready" : "police.confirmSuccess" }
            else { key = result.alreadyVoted ? "police.disputeAlready" : "police.disputeSuccess" }
            feedback = .success(key)
        } catch is CancellationError {
            return
        } catch {
            if contextIsCurrent(context) { feedback = .error("police.verifyError") }
        }
    }

    func removeSelectedPolice() async {
        guard trafficAlertsEnabled, !busy,
              let repository = policeRepository, let pin = selectedPolice else { return }
        let context = contextGeneration
        busy = true
        beginMutation()
        defer { busy = false }
        do {
            _ = try await repository.remove(policeReportId: pin.id)
            guard contextIsCurrent(context) else { return }
            policeReports.removeAll { $0.id == pin.id }
            selectedPolice = nil
            updateMarkers()
            feedback = .success("police.removeSuccess")
        } catch is CancellationError {
            return
        } catch {
            if contextIsCurrent(context) { feedback = .error("police.removeError") }
        }
    }

    func clearFeedback() { feedback = nil }
    func beginMapSelection(for type: IncidentType) { pendingMapReportType = type }
    func cancelMapSelection() { pendingMapReportType = nil }

    private func fetchIncidents(center: MapPoint, radius: Double) async -> [RoadIncident]? {
        guard let incidentRepository else { return [] }
        do { return try await incidentRepository.listNearby(center: center, radiusMeters: radius) }
        catch { return nil }
    }

    private func fetchPolice(center: MapPoint?, radius: Double) async -> [PoliceReport]? {
        guard let center else { return nil }
        guard let policeRepository else { return [] }
        do { return try await policeRepository.listNearby(center: center, radiusMeters: radius) }
        catch { return nil }
    }

    private func updateMarkers() {
        guard trafficAlertsEnabled else {
            surface?.setIncidentMarkers([])
            return
        }
        let visible = visibleIncidents
        surface?.setIncidentMarkers(
            visible.map(\.mapMarker) + PoliceMapMarker.markers(pins: policeReports, incidents: visible)
        )
    }

    private func reconcileSelections() {
        if let id = selectedIncident?.id { selectedIncident = visibleIncidents.first { $0.id == id } }
        if let id = selectedPolice?.id { selectedPolice = policeReports.first { $0.id == id } }
    }

    private func clearLocation() {
        latestFix = nil
        alerts.dismiss()
    }

    private var movingCenter: MapPoint? {
        guard locationProvider?.authorization.isAuthorized == true, let fix = latestFix,
              isFresh(fix), (fix.speedMetersPerSecond ?? 0) >= 2 else { return nil }
        return MapPoint(longitude: fix.longitude, latitude: fix.latitude)
    }

    #if DEBUG
    private var fixtureStreets: [Street]?

    func installAlertFixture(surface: any MapSurface) {
        fixtureStreets = [Street(a: MapPoint(longitude: 12.07, latitude: 57.479),
                                 b: MapPoint(longitude: 12.07, latitude: 57.49), ref: "E6")]
        let provider = StubLocationProvider(authorization: .whileInUse)
        start(surface: surface, provider: provider)
        alerts = RoadAlertQueue(uid: nil)
        incidents = [RoadIncident(id: "fixture", type: .accident, longitude: 12.07, latitude: 57.4872,
            note: "E6 · Fjärås", source: "trafikverket", reporterUid: nil, createdAt: nil, postedAt: nil,
            confirmationCount: 0, clearedCount: 0, reportedCleared: false)]
        updateMarkers()
        provider.emitFix(LocationFix.of(latitude: 57.48, longitude: 12.07, timestamp: now(),
            accuracyMeters: 5, headingDegrees: 0, speedMetersPerSecond: 20)!)
    }
    #endif

    func dismissAlert() { alerts.dismiss() }

    // Resolve against the live layer again on tap, including after a refresh or a filter change.
    func resolveAlert(_ id: String, cameras: RoadCameraMapCoordinator?) -> RoadAlert? {
        if id.hasPrefix("camera:") {
            guard let cameras, cameras.enabledTypes.contains(.speed),
                  let camera = cameras.cameras.first(where: { "camera:" + $0.id == id && $0.type == .speed }) else { return nil }
            return Self.cameraAlert(camera)
        }
        guard trafficAlertsEnabled else { return nil }
        return trafficCandidates().first { $0.id == id }
    }

    func showPlace(_ id: String, cameras: RoadCameraMapCoordinator?, previewOnly: Bool) -> RoadAlert? {
        guard let shown = alerts.current, shown.id == id else { return nil }
        alerts.dismiss()
        guard let item = resolveAlert(id, cameras: cameras), item.point == shown.point else {
            feedback = .error("roadAlert.unavailable")
            return nil
        }
        if !previewOnly {
            if item.type == nil {
                guard let cameras, let camera = cameras.cameras.first(where: { "camera:" + $0.id == id }) else { return nil }
                cameras.select(camera)
            } else {
                selectMarker(id: id)
            }
        }
        return item
    }

    private func trafficCandidates() -> [RoadAlert] {
        let visible = visibleIncidents
        let date = now()
        let live = policeReports.filter { !$0.mine && $0.isLive(at: date) }
        var results = visible.compactMap { incident -> RoadAlert? in
            guard !incident.reportedCleared, !incident.isOwned(by: currentUid) else { return nil }
            let point = MapPoint(longitude: incident.longitude, latitude: incident.latitude)
            guard Self.valid(point) else { return nil }
            var item = RoadAlert(id: incident.id, type: incident.type, point: point,
                                 road: RoadAlert.roadNumber(incident.note))
            if incident.type == .police {
                item.pairedPinIDs = live.filter {
                    abs(incident.latitude - $0.latitude) <= PoliceMapMarker.coincidenceEpsilon &&
                    abs(incident.longitude - $0.longitude) <= PoliceMapMarker.coincidenceEpsilon
                }.map { PoliceMapMarker.prefix + $0.id }
            }
            return item
        }
        for marker in PoliceMapMarker.markers(pins: live, incidents: visible) {
            let point = MapPoint(longitude: marker.longitude, latitude: marker.latitude)
            if Self.valid(point) { results.append(RoadAlert(id: marker.id, type: .police, point: point)) }
        }
        return results
    }

    private static func cameraAlert(_ camera: RoadCamera) -> RoadAlert {
        RoadAlert(id: "camera:" + camera.id, type: nil,
                  point: MapPoint(longitude: camera.longitude, latitude: camera.latitude),
                  bearing: camera.direction, road: RoadAlert.roadNumber(camera.name))
    }

    func evaluateAlerts(cameras: RoadCameraMapCoordinator?, route: [MapPoint]?,
                        tiles: StreetTiles? = nil, streets: [Street] = []) {
        let date = now()
        guard locationProvider?.authorization.isAuthorized == true, let fix = latestFix,
              (-2...10).contains(date.timeIntervalSince(fix.timestamp)),
              let accuracy = fix.accuracyMeters, (0...20).contains(accuracy),
              let speed = fix.speedMetersPerSecond, (2...100).contains(speed), fix.headingDegrees != nil else {
            if alerts.current != nil { alerts.dismiss() }
            return
        }
        let active = alerts.current?.id
        var items = trafficAlertsEnabled ? trafficCandidates() : []
        if let cameras, cameras.enabledTypes.contains(.speed) {
            for camera in cameras.cameras where camera.type == .speed &&
                abs(camera.latitude - fix.latitude) < 0.03 && abs(camera.longitude - fix.longitude) < 0.10 {
                items.append(Self.cameraAlert(camera))
            }
        }
        #if DEBUG
        let source = fixtureStreets == nil ? tiles : nil
        let fallback = fixtureStreets ?? streets
        #else
        let source = tiles
        let fallback = streets
        #endif
        let roads = source?.snapshot(fix: fix, items: items, now: date, active: active) ?? fallback
        if let source { items.removeAll { !source.covers($0.point) } }
        let corridor = RoadCorridor(fix: fix, now: date, route: route, streets: roads)
        let matches = items.compactMap { corridor?.match($0, active: $0.id == active) }
        alerts.update(matches, now: date, moving: true)
    }

    private func upsert(_ incident: RoadIncident) {
        incidents.removeAll { $0.id == incident.id }
        incidents.append(incident)
    }

    private func upsert(_ pin: PoliceReport) {
        policeReports.removeAll { $0.id == pin.id }
        policeReports.append(pin)
    }

    private func patchIncident(id: String, update: (inout RoadIncident) -> Void) {
        guard let index = incidents.firstIndex(where: { $0.id == id }) else { return }
        update(&incidents[index])
        selectedIncident = incidents[index]
        updateMarkers()
    }

    private func patchPolice(id: String, update: (inout PoliceReport) -> Void) {
        guard let index = policeReports.firstIndex(where: { $0.id == id }) else { return }
        update(&policeReports[index])
        selectedPolice = policeReports[index]
    }

    private func beginMutation() {
        mutationGeneration &+= 1
    }

    private func invalidateContext() {
        contextGeneration &+= 1
        mutationGeneration &+= 1
        incidentGeneration &+= 1
        refreshGeneration &+= 1
    }

    private func contextIsCurrent(_ context: Int) -> Bool {
        context == contextGeneration && !Task.isCancelled
    }

    private func authorizedFreshFix(waitForFirst: Bool) async -> LocationFix? {
        guard let provider = locationProvider, provider.authorization.isAuthorized else {
            latestFix = nil
            return nil
        }
        if let latestFix, isFresh(latestFix) { return latestFix }
        guard waitForFirst else { return nil }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: fixWaitTimeout)
        while clock.now < deadline {
            guard provider.authorization.isAuthorized else {
                latestFix = nil
                return nil
            }
            if let latestFix, isFresh(latestFix) { return latestFix }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return nil }
        }
        return nil
    }

    private func isFresh(_ fix: LocationFix) -> Bool {
        let age = now().timeIntervalSince(fix.timestamp)
        return age >= -5 && age <= maximumFixAge
    }

    private static func valid(_ point: MapPoint) -> Bool {
        point.latitude.isFinite && point.longitude.isFinite
            && (-90...90).contains(point.latitude) && (-180...180).contains(point.longitude)
    }
}
