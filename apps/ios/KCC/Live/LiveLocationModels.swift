// Pure live-location models + timing policy — the Firebase-free vocabulary of
// the live-sharing feature, the iOS port of Android's `live/LiveLocation.kt`
// (session model) and `location/BackgroundLocation.kt` (cadence constants +
// publish throttle). Everything here is deterministic and unit-testable with
// no SDK, mirroring the Kotlin sources' "pure logic first" split.
//
// Deliberate deviations from the Kotlin sources (documented per the parity
// instructions):
// - `LiveSessionInfo` projects Android's full `mainCar` down to the image path
//   needed by drive recording. It also carries owner-only vehicle/convoy ids.
// - Times are `Date`/`TimeInterval` instead of epoch millis — the platform's
//   native clock vocabulary, exactly as `LocationFix` did for `LiveCoordinate`.

import Foundation

/// Session durations — mirror the backend LIVE_SESSION_DURATIONS map
/// (functions/src/live/live-core.ts) and Android's `LiveSessionDuration`.
enum LiveSessionDuration: String, CaseIterable, Sendable {
    case oneHour = "1h"
    case twoHours = "2h"
    case fourHours = "4h"

    /// The window every session now starts with (single AND convoy): 6 hours,
    /// i.e. the hard cap (``LiveLocation/maxSessionInterval``). A session
    /// simply runs to 6h and auto-stops — nothing prompts the user to prolong
    /// it. The shorter keys above are kept only for backward compatibility
    /// (sessions/older clients that still carry them).
    case sixHours = "6h"

    /// The wire key sent to `live-startSession` and stored on the session node.
    var key: String { rawValue }

    var hours: Int {
        switch self {
        case .oneHour: 1
        case .twoHours: 2
        case .fourHours: 4
        case .sixHours: 6
        }
    }

    static func fromKey(_ value: String?) -> LiveSessionDuration? {
        value.flatMap(LiveSessionDuration.init(rawValue:))
    }
}

/// Session status stored at `liveLocation/{uid}/session.status`
/// (contracts/schemas/live-location.schema.json `liveLocationSessionStatus`).
enum LiveSessionStatus: String, Sendable {
    case active
    case stopped
    case expired

    static func fromWire(_ value: String?) -> LiveSessionStatus? {
        value.flatMap(LiveSessionStatus.init(rawValue:))
    }
}

/// The caller's own session node (owner-readable at
/// `liveLocation/{uid}/session` — firebase/database.rules.json). `expiresAt`
/// is the parsed ISO expiry, or nil when it could not be parsed — in which
/// case an ACTIVE session is still treated as sharing so the user is never
/// left without a stop control (Android's `LiveSessionInfo` contract).
struct LiveSessionInfo: Equatable, Sendable {
    let sessionId: String
    let status: LiveSessionStatus
    let duration: LiveSessionDuration?
    let expiresAt: Date?
    /// Start-time vehicle context used by drive recording. These owner-only
    /// fields are never exposed through another member's marker.
    let vehicleId: String?
    let carImagePath: String?
    let convoyId: String?
    let convoyAutoStarted: Bool

    /// Maps the RTDB session node's dictionary value to the model, or nil when
    /// the node is missing a required field. Pure (`[String: Any]` in, model
    /// out) so the wire mapping is unit-testable without the Database SDK —
    /// the same seam `UserProfile.fromMap` gives the Firestore profile.
    static func fromMap(_ map: [String: Any]) -> LiveSessionInfo? {
        guard
            let status = LiveSessionStatus.fromWire(map["status"] as? String),
            let sessionId = map["id"] as? String
        else { return nil }
        return LiveSessionInfo(
            sessionId: sessionId,
            status: status,
            duration: LiveSessionDuration.fromKey(map["duration"] as? String),
            expiresAt: (map["expiresAt"] as? String).flatMap(LiveIsoInstant.parse),
            vehicleId: clean(map["vehicleId"] as? String),
            carImagePath: clean((map["mainCar"] as? [String: Any])?["imagePath"] as? String),
            convoyId: clean(map["convoyId"] as? String),
            convoyAutoStarted: map["convoyAutoStarted"] as? Bool == true
        )
    }

    init(
        sessionId: String,
        status: LiveSessionStatus,
        duration: LiveSessionDuration?,
        expiresAt: Date?,
        vehicleId: String? = nil,
        carImagePath: String? = nil,
        convoyId: String? = nil,
        convoyAutoStarted: Bool = false
    ) {
        self.sessionId = sessionId
        self.status = status
        self.duration = duration
        self.expiresAt = expiresAt
        self.vehicleId = vehicleId
        self.carImagePath = carImagePath
        self.convoyId = convoyId
        self.convoyAutoStarted = convoyAutoStarted
    }

    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

/// One GPS sample to publish via `live-updatePosition` — the iOS mirror of
/// Android's `LiveCoordinate` (`live/LiveLocationRepository.kt`), carrying the
/// wire-format ISO timestamp the callable expects
/// (contracts/schemas/live-location.schema.json `liveLocationCoordinate`).
struct LiveCoordinate: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let recordedAtIso: String
    let accuracyMeters: Double?
    let headingDegrees: Double?
    let speedMetersPerSecond: Double?

    /// Maps a ``LocationFix`` from the provider seam to the publishable wire
    /// shape — the iOS `BackgroundLocation.buildCoordinate`: the fix timestamp
    /// becomes an ISO-8601 instant, and the optional accuracy/heading/speed
    /// fields pass straight through (already nil-normalized at the seam).
    init(fix: LocationFix) {
        latitude = fix.latitude
        longitude = fix.longitude
        recordedAtIso = LiveIsoInstant.format(fix.timestamp)
        accuracyMeters = fix.accuracyMeters
        headingDegrees = fix.headingDegrees
        speedMetersPerSecond = fix.speedMetersPerSecond
    }
}

/// The latest backend-published marker for one live sharer. Viewer features
/// read these one uid at a time; RTDB rules deliberately do not allow a scan.
struct LiveMarker: Equatable, Sendable {
    let uid: String
    let latitude: Double
    let longitude: Double
    let displayName: String?
    let imagePath: String?
    let recordedAt: Date?
    let accuracyMeters: Double?

    let headingDegrees: Double?
    let speedMetersPerSecond: Double?

    init(uid: String, latitude: Double, longitude: Double, displayName: String?,
         imagePath: String?, recordedAt: Date?, accuracyMeters: Double?,
         headingDegrees: Double? = nil, speedMetersPerSecond: Double? = nil) {
        self.uid = uid
        self.latitude = latitude
        self.longitude = longitude
        self.displayName = displayName
        self.imagePath = imagePath
        self.recordedAt = recordedAt
        self.accuracyMeters = accuracyMeters
        self.headingDegrees = headingDegrees
        self.speedMetersPerSecond = speedMetersPerSecond
    }

    static func fromMap(uid: String, _ map: [String: Any]) -> LiveMarker? {
        guard !uid.isEmpty,
              let latitude = number(map["latitude"]),
              let longitude = number(map["longitude"]),
              latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude)
        else { return nil }
        let mainCar = map["mainCar"] as? [String: Any]
        return LiveMarker(
            uid: uid,
            latitude: latitude,
            longitude: longitude,
            displayName: clean(map["displayName"] as? String),
            imagePath: clean(mainCar?["imagePath"] as? String),
            recordedAt: (map["recordedAt"] as? String).flatMap(LiveIsoInstant.parse),
            accuracyMeters: number(map["accuracyMeters"]).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
            headingDegrees: number(map["headingDegrees"]).flatMap { $0.isFinite && (0...360).contains($0) ? $0 : nil },
            speedMetersPerSecond: number(map["speedMetersPerSecond"]).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        )
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

/// Live-location domain rules — the iOS port of Android's `LiveLocation`
/// object, mirroring the backend contract (functions/src/live/live-core.ts).
enum LiveLocation {
    /// The window a Single (solo) live session starts with. Starting is
    /// IMMEDIATE — the user is not asked to pick a time — so this fixed
    /// default is the single source of truth for every session start. It is
    /// the 6h hard cap: the session runs for 6 hours and then auto-stops,
    /// with nothing asking the user to prolong it; the user can Stop (or
    /// Hide me now) at any time. The backend `live-startSession` callable
    /// still requires a `duration`; this `6h` key is passed through unchanged.
    static let defaultSessionDuration: LiveSessionDuration = .sixHours

    /// Absolute hard cap on any one live-sharing window — the iOS copy of the
    /// server's `LIVE_SESSION_MAX_MS` (functions/src/live/live-core.ts) and
    /// Android's `LiveLocation.LIVE_SESSION_MAX_MS`. The three cannot share a
    /// literal constant across language boundaries, so each side defines it
    /// and asserts agreement in tests (LiveLocationModelsTests here). Retune
    /// in ALL places.
    static let maxSessionInterval: TimeInterval = 6 * 60 * 60

    /// Whether the caller is currently sharing: an active session that has
    /// not passed its expiry. Mirrors the backend isSessionActive check. A
    /// nil (unparseable) expiry does not hide an active session.
    static func isSharing(_ session: LiveSessionInfo?, at now: Date) -> Bool {
        guard let session, session.status == .active else { return false }
        guard let expiresAt = session.expiresAt else { return true }
        return expiresAt > now
    }

    /// Whole seconds remaining until expiry, floored at 0; nil if unknown.
    static func remainingSeconds(_ session: LiveSessionInfo?, at now: Date) -> Int? {
        guard let expiresAt = session?.expiresAt else { return nil }
        return max(0, Int(expiresAt.timeIntervalSince(now)))
    }
}

/// Publish cadence policy while sharing — the iOS copy of Android's
/// `BackgroundLocation` timing constants and its `shouldPublish` throttle.
/// The values are the battery/traffic contract both platforms share; retune
/// them together (see the Kotlin source for each constant's full rationale).
enum LiveShareCadence {
    /// Nominal moving publication cadence, matching Android.
    static let updateInterval: TimeInterval = 3

    /// Fastest cadence we will accept updates at (throttles bursty fixes).
    static let minUpdateInterval: TimeInterval = 3
    static let movingSpeedMetersPerSecond = 0.5

    /// How far the device must have moved since the last SUBMITTED fix before
    /// a new one is worth a network round-trip.
    static let movementThresholdMeters: Double = 15

    /// Publish at least this often even when stationary, so viewers can tell
    /// a parked friend from a dead phone. Any reader-staleness window must
    /// stay STRICTLY GREATER than this (see the Kotlin source's
    /// reader-staleness reconciliation note).
    static let stationaryHeartbeat: TimeInterval = 3 * 60

    /// How often a sharer re-checks the clock against the session expiry.
    static let expiryTick: TimeInterval = 15

    /// Whether a freshly received fix is worth publishing, given the last one
    /// we SUBMITTED (recorded at dispatch, not on backend confirmation — see
    /// Android's `shouldPublish` for why). Movement OR the stationary
    /// heartbeat qualifies; the first fix of a session always does; and
    /// nothing publishes faster than ``minUpdateInterval``.
    ///
    /// Both platforms enforce the publication floor independently of provider
    /// delivery. A first observed stop bypasses it, then uses the sparse heartbeat.
    static func shouldPublish(
        lastSubmittedAt: Date?,
        lastSubmittedLatitude: Double?,
        lastSubmittedLongitude: Double?,
        latitude: Double,
        longitude: Double,
        now: Date,
        lastSubmittedSpeedMetersPerSecond: Double? = nil,
        speedMetersPerSecond: Double? = nil
    ) -> Bool {
        guard
            let lastSubmittedAt,
            let lastSubmittedLatitude,
            let lastSubmittedLongitude
        else { return true }
        // A newly observed stop is published once immediately, then returns to
        // the sparse heartbeat instead of leaving viewers predicting motion.
        if isMoving(lastSubmittedSpeedMetersPerSecond),
           let speed = speedMetersPerSecond, speed.isFinite,
           speed >= 0, speed <= movingSpeedMetersPerSecond { return true }
        if now.timeIntervalSince(lastSubmittedAt) < minUpdateInterval { return false }
        if now.timeIntervalSince(lastSubmittedAt) >= stationaryHeartbeat { return true }
        if isMoving(speedMetersPerSecond) { return true }
        let moved = distanceMeters(
            lat1: lastSubmittedLatitude,
            lon1: lastSubmittedLongitude,
            lat2: latitude,
            lon2: longitude
        )
        return moved >= movementThresholdMeters
    }

    static func isMoving(_ speed: Double?) -> Bool {
        guard let speed, speed.isFinite else { return false }
        return speed > movingSpeedMetersPerSecond
    }

    /// Great-circle distance in metres between two WGS-84 coordinates
    /// (haversine, matching Android's `distanceMeters`).
    static func distanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let earthRadiusMeters = 6_371_000.0
        let dLat = (lat2 - lat1) * .pi / 180
        let dLon = (lon2 - lon1) * .pi / 180
        let a =
            sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180)
            * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadiusMeters * atan2(sqrt(a), sqrt(1 - a))
    }
}

/// ISO-8601 instant formatting/parsing for the live-location wire shapes.
///
/// The backend writes `expiresAt`/`recordedAt` with JavaScript's
/// `Date.toISOString()` (always fractional, e.g. `2026-08-30T12:00:00.000Z`),
/// while Android publishes `Instant.toString()` (fractional only when
/// nonzero) — so the parser accepts both, and the formatter always emits
/// fractional seconds, which every consumer parses.
enum LiveIsoInstant {
    /// `Date.ISO8601FormatStyle` (unlike `ISO8601DateFormatter`, a mutable
    /// class Apple does NOT document as thread-safe) is a plain `Sendable`
    /// value type with no shared mutable state, so these statics are safe to
    /// format/parse from any thread with no lock — this path runs off the
    /// main actor (Firebase callbacks, the background publish loop) every
    /// few seconds while sharing.
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeSeconds = Date.ISO8601FormatStyle()

    static func format(_ date: Date) -> String {
        date.formatted(fractional)
    }

    static func parse(_ iso: String) -> Date? {
        (try? Date(iso, strategy: fractional)) ?? (try? Date(iso, strategy: wholeSeconds))
    }
}

/// Shared Android/iOS presentation budget. Transport latency remains separate.
enum DriverMotionPolicy {
    static let presentationDelay: TimeInterval = 0.250
    static let correctionDuration: TimeInterval = 0.250
    static let maximumSampleAge: TimeInterval = 3.500
    // A three-second publication floor can skip a slightly early GPS tick.
    // Allow a fourth second plus delivery jitter only for remote markers.
    static let remotePrediction: TimeInterval = 4.500
    static let maximumVelocitySampleGap: TimeInterval = 5
    static let frameInterval: TimeInterval = 1.0 / 60
    static let maximumSpeedMetersPerSecond = 55.6
}

struct DriverMotionPoint: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    var bearing: Double? = nil
}

/// Presentation-only, local monotonic timeline. Publisher timestamps determine
/// ordering; source age maps the fix into the viewer clock. Never persist or
/// upload the output, and never invent movement beyond the bounded horizon.
struct DriverMotionTimeline {
    private let predictionLimit: TimeInterval

    init(remote: Bool = false) {
        predictionLimit = remote ? DriverMotionPolicy.remotePrediction : DriverMotionPolicy.maximumSampleAge
    }

    private struct Sample {
        let point: DriverMotionPoint
        let sourceTime: TimeInterval
        let recordedAt: Date?
        let speed: Double
        let course: Double?
    }
    private var previous: Sample?
    private var latest: Sample?
    private var correctedAt: TimeInterval = 0
    private var latitudeOffset = 0.0
    private var longitudeOffset = 0.0
    private var bearingOffset = 0.0
    private var lastRenderTime = -Double.greatestFiniteMagnitude

    @discardableResult
    mutating func update(
        _ point: DriverMotionPoint, recordedAt: Date?, sampleAge: TimeInterval,
        now: TimeInterval, speed: Double? = nil, course: Double? = nil
    ) -> Bool {
        guard point.latitude.isFinite, point.longitude.isFinite,
              abs(point.latitude) <= 90, abs(point.longitude) <= 180,
              now.isFinite, sampleAge.isFinite else { return false }
        let before = latest
        if let old = before?.recordedAt, let recordedAt, recordedAt <= old { return false }
        if recordedAt == nil, before?.recordedAt == nil, before?.point == point { return false }
        let time = max(now, lastRenderTime)
        let oldFrame = frame(at: time)
        let sourceTime = time - max(0, sampleAge)
        let interval = before.map { sourceTime - $0.sourceTime }
        let estimated: Double?
        if let before, let interval, interval > 0,
           interval <= DriverMotionPolicy.maximumVelocitySampleGap {
            estimated = LiveShareCadence.distanceMeters(
                lat1: before.point.latitude, lon1: before.point.longitude,
                lat2: point.latitude, lon2: point.longitude
            ) / interval
        } else { estimated = nil }
        let candidateSpeed = speed.flatMap { $0.isFinite && (0...DriverMotionPolicy.maximumSpeedMetersPerSecond).contains($0) ? $0 : nil }
            ?? estimated.flatMap { $0.isFinite && $0 <= DriverMotionPolicy.maximumSpeedMetersPerSecond ? $0 : nil } ?? 0
        let acceptedSpeed = recordedAt != nil && (0...DriverMotionPolicy.maximumSampleAge).contains(sampleAge) ? candidateSpeed : 0
        let acceptedCourse: Double?
        if let value = course, value.isFinite { acceptedCourse = Self.normalized(value) }
        else if let value = point.bearing, value.isFinite { acceptedCourse = Self.normalized(value) }
        else if let before, let estimated, estimated > 0.1 { acceptedCourse = Self.course(from: before.point, to: point) }
        else { acceptedCourse = nil }
        let acceptedPoint = DriverMotionPoint(latitude: point.latitude, longitude: point.longitude,
            bearing: point.bearing.flatMap { $0.isFinite ? Self.normalized($0) : nil })
        previous = before
        latest = Sample(point: acceptedPoint, sourceTime: sourceTime, recordedAt: recordedAt,
                        speed: acceptedSpeed, course: acceptedCourse)
        let target = target(at: time)
        latitudeOffset = oldFrame.map { $0.latitude - target.latitude } ?? 0
        longitudeOffset = oldFrame.map { Self.delta(from: target.longitude, to: $0.longitude) } ?? 0
        if let from = oldFrame?.bearing, let to = target.bearing {
            bearingOffset = Self.delta(from: to, to: from)
        } else { bearingOffset = 0 }
        correctedAt = time
        return true
    }

    mutating func frame(at now: TimeInterval) -> DriverMotionPoint? {
        guard latest != nil else { return nil }
        let time = max(now, lastRenderTime)
        lastRenderTime = time
        let target = target(at: time)
        let remaining = min(1, max(0, 1 - (time - correctedAt) / DriverMotionPolicy.correctionDuration))
        if remaining == 0 || (latitudeOffset == 0 && longitudeOffset == 0 && bearingOffset == 0) { return target }
        return DriverMotionPoint(
            latitude: min(90, max(-90, target.latitude + latitudeOffset * remaining)),
            longitude: Self.longitude(target.longitude + longitudeOffset * remaining),
            bearing: target.bearing.map { Self.normalized($0 + bearingOffset * remaining) }
        )
    }

    func isAnimating(at now: TimeInterval) -> Bool {
        guard let latest else { return false }
        let correcting = now - correctedAt < DriverMotionPolicy.correctionDuration
            && (latitudeOffset != 0 || longitudeOffset != 0 || bearingOffset != 0)
        return correcting || (latest.speed > 0 && latest.course != nil
            && now < latest.sourceTime + DriverMotionPolicy.presentationDelay + predictionLimit)
    }

    private func target(at now: TimeInterval) -> DriverMotionPoint {
        guard let latest else { preconditionFailure("A sample is required") }
        let displayTime = now - DriverMotionPolicy.presentationDelay
        if let previous, latest.sourceTime > previous.sourceTime, displayTime < latest.sourceTime {
            let fraction = min(1, max(0, (displayTime - previous.sourceTime) / (latest.sourceTime - previous.sourceTime)))
            return Self.interpolate(previous.point, latest.point, fraction: fraction)
        }
        let forecast = min(predictionLimit, max(0, displayTime - latest.sourceTime))
        guard forecast > 0, latest.speed > 0, let course = latest.course else { return latest.point }
        return Self.destination(latest.point, course: course, meters: latest.speed * forecast)
    }

    static func interpolate(_ a: DriverMotionPoint, _ b: DriverMotionPoint, fraction: Double) -> DriverMotionPoint {
        if fraction <= 0 { return a }
        if fraction >= 1 { return b }
        let bearing: Double?
        if let from = a.bearing, let to = b.bearing {
            bearing = normalized(from + delta(from: from, to: to) * fraction)
        } else { bearing = b.bearing ?? a.bearing }
        return DriverMotionPoint(latitude: a.latitude + (b.latitude - a.latitude) * fraction,
                                 longitude: a.longitude == b.longitude ? a.longitude : longitude(a.longitude + delta(from: a.longitude, to: b.longitude) * fraction),
                                 bearing: bearing)
    }
    private static func normalized(_ value: Double) -> Double {
        (value.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }
    private static func longitude(_ value: Double) -> Double { normalized(value + 180) - 180 }
    private static func delta(from: Double, to: Double) -> Double { normalized(to - from + 180) - 180 }
    private static func course(from a: DriverMotionPoint, to b: DriverMotionPoint) -> Double {
        let lon = delta(from: a.longitude, to: b.longitude) * .pi / 180
        let aLat = a.latitude * .pi / 180
        let bLat = b.latitude * .pi / 180
        return normalized(atan2(sin(lon) * cos(bLat), cos(aLat) * sin(bLat) - sin(aLat) * cos(bLat) * cos(lon)) * 180 / .pi)
    }
    private static func destination(_ point: DriverMotionPoint, course: Double, meters: Double) -> DriverMotionPoint {
        let radius = meters / 6_371_000
        let lat = point.latitude * .pi / 180
        let angle = course * .pi / 180
        let nextLat = asin(min(1, max(-1, sin(lat) * cos(radius) + cos(lat) * sin(radius) * cos(angle))))
        let nextLon = point.longitude * .pi / 180 + atan2(sin(angle) * sin(radius) * cos(lat), cos(radius) - sin(lat) * sin(nextLat))
        return DriverMotionPoint(latitude: nextLat * 180 / .pi,
                                 longitude: longitude(nextLon * 180 / .pi), bearing: point.bearing ?? course)
    }
}
