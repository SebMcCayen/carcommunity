import CryptoKit
import Foundation

/// Same persisted names, limits and legacy fallback as Android.
enum IncidentAgeOption: String, CaseIterable, Sendable {
    case days3 = "DAYS_3"
    case week1 = "WEEK_1"
    case days30 = "DAYS_30"
    case all = "ALL"

    var titleKey: String {
        switch self {
        case .days3: "shell.layersAlertAge3d"
        case .week1: "shell.layersAlertAge1w"
        case .days30: "shell.layersAlertAge30d"
        case .all: "shell.layersAlertAgeAll"
        }
    }

    var maxAge: TimeInterval? {
        switch self {
        case .days3: 3 * 86_400
        case .week1: 7 * 86_400
        case .days30: 30 * 86_400
        case .all: nil
        }
    }

    static func fromStoredName(_ name: String?) -> Self {
        switch name {
        case "HOURS_6", "HOURS_12", "DAY_1": .days3
        default: name.flatMap(Self.init(rawValue:)) ?? .all
        }
    }

    func isVisible(_ incident: RoadIncident, now: Date) -> Bool {
        guard let maxAge, incident.isImported, let postedAt = incident.postedAt else { return true }
        return now.timeIntervalSince(postedAt) <= maxAge
    }
}

enum IncidentType: String, CaseIterable, Sendable {
    case accident
    case roadwork
    case hazard
    case police
    case roadClosed = "road_closed"

    var titleKey: String {
        switch self {
        case .accident: "incidents.typeAccident"
        case .roadwork: "incidents.typeRoadwork"
        case .hazard: "incidents.typeHazard"
        case .police: "incidents.typePolice"
        case .roadClosed: "incidents.typeRoadClosed"
        }
    }

    var symbolName: String {
        switch self {
        case .accident: "car.side.front.open"
        case .roadwork: "road.lanes.curved.left"
        case .hazard: "exclamationmark.triangle.fill"
        case .police: "shield.fill"
        case .roadClosed: "nosign"
        }
    }

    var markerColorArgb: UInt32 {
        switch self {
        case .accident: 0xFFD32F2F
        case .roadwork: 0xFFF57C00
        case .hazard: 0xFFFBC02D
        case .police: 0xFF1565C0
        case .roadClosed: 0xFF7B1FA2
        }
    }

    var glyphColorArgb: UInt32 { IncidentMarkerStyle.glyphColor(on: markerColorArgb) }
    var markerAssetName: String { "incident-" + rawValue }
}

struct RoadIncident: Equatable, Identifiable, Sendable {
    let id: String
    let type: IncidentType
    let longitude: Double
    let latitude: Double
    let note: String?
    let source: String
    let reporterUid: String?
    let createdAt: Date?
    let postedAt: Date?
    var confirmationCount: Int
    var clearedCount: Int
    var reportedCleared: Bool

    var isImported: Bool { source == "trafikverket" }
    var reportedAt: Date? { isImported ? postedAt : createdAt }

    func isOwned(by uid: String?) -> Bool {
        guard let uid, !uid.isEmpty else { return false }
        return reporterUid == uid
    }

    var mapMarker: MapIncidentMarker {
        MapIncidentMarker(
            id: id,
            longitude: longitude,
            latitude: latitude,
            colorArgb: type.markerColorArgb,
            iconName: type.symbolName,
            glyphColorArgb: type.glyphColorArgb,
            reportedCleared: reportedCleared,
            assetName: type.markerAssetName
        )
    }
}

struct IncidentConfirmation: Equatable, Sendable {
    let confirmationCount: Int
    let clearedCount: Int
    let reportedCleared: Bool
    let alreadyConfirmed: Bool
}

struct IncidentClearResult: Equatable, Sendable {
    let clearedCount: Int
    let confirmationCount: Int
    let reportedCleared: Bool
    let removed: Bool
    let alreadyVoted: Bool
}

enum IncidentClearRejection: String, Error, Equatable, Sendable {
    case imported = "imported_incident"
    case inactive = "incident_inactive"
    case outOfRange = "out_of_range"
    case positionTooOld = "position_too_old"
    case notCounted = "vote_not_counted"
}

struct PoliceReport: Equatable, Identifiable, Sendable {
    let id: String
    let latitude: Double
    let longitude: Double
    let source: String
    let expiresAt: Date?
    let mine: Bool
    var confirmationCount: Int
    var disputeCount: Int

    func isLive(at date: Date) -> Bool { expiresAt.map { $0 > date } ?? false }

    var marker: MapIncidentMarker {
        MapIncidentMarker(
            id: PoliceMapMarker.prefix + id,
            longitude: longitude,
            latitude: latitude,
            colorArgb: 0xFF1565C0,
            iconName: "shield.fill",
            glyphColorArgb: 0xFFFFFFFF,
            assetName: IncidentType.police.markerAssetName
        )
    }
}

struct PoliceVerification: Equatable, Sendable {
    let policeReportId: String
    let confirmationCount: Int
    let disputeCount: Int
    let alreadyVoted: Bool
    let switched: Bool
}

enum PoliceMapMarker {
    static let prefix = "police:"
    static let coincidenceEpsilon = 0.0001

    static func markers(pins: [PoliceReport], incidents: [RoadIncident]) -> [MapIncidentMarker] {
        let policeIncidents = incidents.filter { $0.type == .police }
        return pins.filter { pin in
            !policeIncidents.contains {
                abs($0.latitude - pin.latitude) <= coincidenceEpsilon
                    && abs($0.longitude - pin.longitude) <= coincidenceEpsilon
            }
        }.map(\.marker)
    }
}

enum IncidentViewport {
    static let minimumRadius = 100.0
    static let maximumRadius = 50_000.0
    static let defaultRadius = 15_000.0

    static func radius(_ raw: Double?) -> Double {
        guard let raw, raw.isFinite else { return defaultRadius }
        return min(max(raw, minimumRadius), maximumRadius)
    }

    static func distanceMeters(
        latitude1: Double, longitude1: Double,
        latitude2: Double, longitude2: Double
    ) -> Double {
        let radius = 6_371_000.0
        let lat1 = latitude1 * .pi / 180
        let lat2 = latitude2 * .pi / 180
        let deltaLat = (latitude2 - latitude1) * .pi / 180
        let deltaLon = (longitude2 - longitude1) * .pi / 180
        let a = sin(deltaLat / 2) * sin(deltaLat / 2)
            + cos(lat1) * cos(lat2) * sin(deltaLon / 2) * sin(deltaLon / 2)
        return radius * 2 * atan2(sqrt(a), sqrt(1 - a))
    }
}

enum IncidentAttribution {
    static func markerIsVisible(_ point: MapScreenPoint?, width: Double, height: Double) -> Bool {
        guard let point, point.trustworthy else { return false }
        return point.x >= -30 && point.y >= -30
            && point.x <= width + 30 && point.y <= height + 30
    }
}

enum IncidentAge {
    static func localizedDescription(for incident: RoadIncident, now: Date = Date()) -> String {
        guard let reportedAt = incident.reportedAt else {
            return NSLocalizedString("incidents.ageUnknown", comment: "")
        }
        let seconds = max(0, now.timeIntervalSince(reportedAt))
        if seconds < 60 {
            return NSLocalizedString("incidents.ageJustNow", comment: "")
        }
        let minutes = Int64(seconds / 60)
        if minutes < 60 {
            return String.localizedStringWithFormat(
                NSLocalizedString("incidents.ageMinutes", comment: ""), minutes
            )
        }
        let hours = Int64(seconds / 3_600)
        if hours < 24 {
            return String.localizedStringWithFormat(
                NSLocalizedString("incidents.ageHours", comment: ""), hours
            )
        }
        return String.localizedStringWithFormat(
            NSLocalizedString("incidents.ageDays", comment: ""), Int64(seconds / 86_400)
        )
    }
}

enum IncidentAccessibility {
    static func markerLabel(
        id: String,
        incidents: [RoadIncident],
        policeReports: [PoliceReport]
    ) -> String {
        if id.hasPrefix(PoliceMapMarker.prefix),
           policeReports.contains(where: { PoliceMapMarker.prefix + $0.id == id }) {
            return NSLocalizedString("police.markerLabel", comment: "")
        }
        guard let incident = incidents.first(where: { $0.id == id }) else {
            return NSLocalizedString("incidents.markerLabel", comment: "")
        }
        let type = NSLocalizedString(incident.type.titleKey, comment: "")
        guard incident.reportedCleared else { return type }
        return String.localizedStringWithFormat(
            NSLocalizedString("incidents.markerClearedFormat", comment: ""), type
        )
    }
}

enum IncidentLayerPresentation {
    static func markers(
        enabled: Bool,
        incidents: [RoadIncident],
        policeReports: [PoliceReport]
    ) -> [MapIncidentMarker] {
        guard enabled else { return [] }
        return incidents.map(\.mapMarker)
            + PoliceMapMarker.markers(pins: policeReports, incidents: incidents)
    }

    static func importedIncidents(
        enabled: Bool,
        incidents: [RoadIncident]
    ) -> [RoadIncident] {
        guard enabled else { return [] }
        return incidents.filter(\.isImported)
    }
}

struct RoadAlert: Equatable, Identifiable {
    let id: String
    let type: IncidentType? // nil is a fixed speed camera
    let point: MapPoint
    var bearing: Double?
    var road: String?
    var meters = 0
    var pairedPinIDs: [String] = []

    var priority: Int {
        switch type {
        case .accident, .roadClosed: 0
        case .hazard: 1
        case .roadwork: 2
        case .police, nil: 3
        }
    }

    var title: String { NSLocalizedString(type?.titleKey ?? "roadAlert.speedCamera", comment: "") }
    var distance: String {
        if meters < 1000 { return "\(meters) m" }
        return (Double(meters) / 1000).formatted(.number.precision(.fractionLength(1))) + " km"
    }

    static func roadNumber(_ text: String?) -> String? {
        guard let text, let range = text.range(
            of: #"(?i)\b(E\s?[0-9]{1,3}|(?:väg|road|rv)\s+[0-9]{1,4})\b"#, options: .regularExpression
        ) else { return nil }
        return String(text[range]).uppercased().replacingOccurrences(of: "E ", with: "E")
    }
}

/// Local tangent plane in metres. Only the next two kilometres are considered.
struct RoadCorridor {
    private struct Vector {
        let east: Double
        let north: Double
        var length: Double { hypot(east, north) }
        var heading: Double { atan2(east, north) * 180 / .pi }
        func dot(_ v: Self) -> Double { east * v.east + north * v.north }
        static func - (lhs: Self, rhs: Self) -> Self {
            Self(east: lhs.east - rhs.east, north: lhs.north - rhs.north)
        }
    }

    private struct Segment {
        let start: Vector
        let axis: Vector
        let offset: Double
        func project(_ point: Vector) -> (along: Double, gap: Double) {
            let fromStart = point - start
            let t = min(1, max(0, fromStart.dot(axis) / axis.dot(axis)))
            let gap = hypot(fromStart.east - t * axis.east, fromStart.north - t * axis.north)
            return (offset + t * axis.length, gap)
        }
    }

    private let fix: LocationFix
    private let heading: Double
    private let limit: Double
    private let guided: Bool
    private var segments: [Segment] = []

    init?(fix: LocationFix, now: Date, route: [MapPoint]?) {
        guard (-2...10).contains(now.timeIntervalSince(fix.timestamp)),
              let accuracy = fix.accuracyMeters, (0...35).contains(accuracy),
              let speed = fix.speedMetersPerSecond, (2...100).contains(speed),
              let course = fix.headingDegrees, (0...360).contains(course) else { return nil }
        self.fix = fix
        heading = course
        limit = min(2000, max(150, speed * 45))
        guided = route != nil
        guard let route else { return }
        let origin = Vector(east: 0, north: 0)
        var closest = 45.0
        var index: Int?
        var along = 0.0
        for n in route.indices.dropFirst() {
            let start = vector(route[n - 1])
            let axis = vector(route[n]) - start
            guard axis.length > 0.1, Self.aligned(axis.heading, course) else { continue }
            let match = Segment(start: start, axis: axis, offset: 0).project(origin)
            if match.gap < closest {
                closest = match.gap
                index = n
                along = match.along
            }
        }
        guard let index else { return nil }
        var offset = -along
        for n in index..<route.count {
            let start = vector(route[n - 1])
            let axis = vector(route[n]) - start
            guard axis.length > 0.1 else { continue }
            segments.append(Segment(start: start, axis: axis, offset: offset))
            offset += axis.length
            if offset > 2040 { break }
        }
    }

    private func vector(_ point: MapPoint) -> Vector {
        Vector(east: (point.longitude - fix.longitude) * 111_195 * cos(fix.latitude * .pi / 180),
               north: (point.latitude - fix.latitude) * 111_195)
    }

    private static func aligned(_ a: Double, _ b: Double) -> Bool {
        cos((a - b) * .pi / 180) > 0.5
    }

    func match(_ item: RoadAlert, active: Bool) -> RoadAlert? {
        let point = vector(item.point)
        let range = active ? 2000 : limit
        guard point.length <= range + 25 else { return nil }
        var distance: Double
        var course = heading
        if guided {
            var gap = 22.0
            distance = -1
            for segment in segments {
                let match = segment.project(point)
                if match.gap < gap {
                    gap = match.gap
                    course = segment.axis.heading
                    distance = match.along
                }
            }
        } else {
            // Free driving: require a narrow forward corridor, never a radius alone.
            let radians = heading * .pi / 180
            distance = point.east * sin(radians) + point.north * cos(radians)
            let lateral = abs(point.east * cos(radians) - point.north * sin(radians))
            guard lateral <= min(32, 12 + distance * 0.025) else { return nil }
        }
        guard distance > 0, distance <= range else { return nil }
        // Trafikverket Bearing points from camera towards approaching traffic.
        if let bearing = item.bearing, !Self.aligned(bearing, course + 180) { return nil }
        var result = item
        result.meters = max(1, Int(distance.rounded()))
        return result
    }
}

/// One display per drive. Persist opaque identifiers only, never fixes or route geometry.
struct RoadAlertQueue {
    private(set) var current: RoadAlert?
    private(set) var shownAt = Date.distantPast
    private var seen = Set<String>()
    private var lastMoving = Date.distantPast
    private var saved = Date.distantPast
    private let defaults: UserDefaults?
    private let key: String

    init(uid: String?, defaults: UserDefaults? = nil) {
        self.defaults = defaults
        key = "roadAlert." + Self.digest(uid ?? "")
        seen = Set(defaults?.stringArray(forKey: key) ?? [])
        lastMoving = defaults?.object(forKey: key + ".moving") as? Date ?? .distantPast
        saved = lastMoving
    }

    private static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }

    mutating func dismiss() { current = nil }

    mutating func update(_ candidates: [RoadAlert], now: Date, moving: Bool) {
        if now.timeIntervalSince(lastMoving) >= 1800 || now < lastMoving {
            seen.removeAll()
            current = nil
        }
        if moving { lastMoving = now }
        // The incident and the short-lived pin can arrive in separate refreshes.
        let before = seen.count
        for item in candidates where !item.pairedPinIDs.isEmpty {
            let keys = (item.pairedPinIDs + [item.id]).map(Self.digest)
            if !seen.isDisjoint(with: keys) { seen.formUnion(keys) }
        }
        if let id = current?.id {
            current = now.timeIntervalSince(shownAt) < 15 ? candidates.first { $0.id == id } : nil
        }
        let next = candidates.filter { item in
            item.priority < (current?.priority ?? Int.max) && !seen.contains(Self.digest(item.id))
        }.min { ($0.priority, $0.meters, $0.id) < ($1.priority, $1.meters, $1.id) }
        if let next {
            current = next
            shownAt = now
            seen.insert(Self.digest(next.id))
            seen.formUnion(next.pairedPinIDs.map(Self.digest))
        }
        if before != seen.count || lastMoving.timeIntervalSince(saved) > 60 {
            saved = lastMoving
            defaults?.set(Array(seen), forKey: key)
            defaults?.set(lastMoving, forKey: key + ".moving")
        }
    }
}

enum IncidentWire {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeSeconds = Date.ISO8601FormatStyle()

    static func format(_ date: Date) -> String { date.formatted(fractional) }

    static func incident(_ raw: Any?) -> RoadIncident? {
        guard let map = raw as? [String: Any],
              let id = map["id"] as? String,
              let typeRaw = map["type"] as? String,
              let type = IncidentType(rawValue: typeRaw),
              let latitude = (map["latitude"] as? NSNumber)?.doubleValue,
              let longitude = (map["longitude"] as? NSNumber)?.doubleValue,
              latitude.isFinite, longitude.isFinite else { return nil }
        return RoadIncident(
            id: id, type: type, longitude: longitude, latitude: latitude,
            note: map["note"] as? String,
            source: map["source"] as? String ?? "user",
            reporterUid: map["reporterUid"] as? String,
            createdAt: date(map["createdAt"]), postedAt: date(map["postedAt"]),
            confirmationCount: (map["confirmationCount"] as? NSNumber)?.intValue ?? 0,
            clearedCount: (map["clearedCount"] as? NSNumber)?.intValue ?? 0,
            reportedCleared: map["reportedCleared"] as? Bool ?? false
        )
    }

    static func police(_ raw: Any?) -> PoliceReport? {
        guard let map = raw as? [String: Any],
              let id = map["id"] as? String,
              let latitude = (map["latitude"] as? NSNumber)?.doubleValue,
              let longitude = (map["longitude"] as? NSNumber)?.doubleValue,
              latitude.isFinite, longitude.isFinite else { return nil }
        return PoliceReport(
            id: id, latitude: latitude, longitude: longitude,
            source: map["source"] as? String ?? "manual",
            expiresAt: date(map["expiresAt"]), mine: map["mine"] as? Bool ?? false,
            confirmationCount: (map["confirmationCount"] as? NSNumber)?.intValue ?? 0,
            disputeCount: (map["disputeCount"] as? NSNumber)?.intValue ?? 0
        )
    }

    private static func date(_ raw: Any?) -> Date? {
        guard let value = raw as? String else { return nil }
        return (try? Date(value, strategy: fractional))
            ?? (try? Date(value, strategy: wholeSeconds))
    }
}
