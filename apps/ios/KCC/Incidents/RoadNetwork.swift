import Foundation

/// A directed piece of a Streets centreline. Crossings do not imply connectivity.
struct Street: Equatable, Sendable {
    var a: MapPoint
    var b: MapPoint
    var kind = "street"
    var ref = ""
    var name = ""
    var oneWay = false
    var level = "none"

    var ramp: Bool { kind.hasSuffix("_link") }

    func sharesRoad(_ other: Street) -> Bool {
        (!ref.isEmpty && ref == other.ref) || (!name.isEmpty && name == other.name)
    }

    func accepts(_ label: String?) -> Bool {
        guard let label, !ref.isEmpty else { return true }
        var number = label.uppercased().replacingOccurrences(of: " ", with: "")
        for prefix in ["VÄG", "ROAD", "RV"] where number.hasPrefix(prefix) { number.removeFirst(prefix.count) }
        return ref.uppercased().replacingOccurrences(of: " ", with: "")
            .components(separatedBy: CharacterSet(charactersIn: ";/,")).contains(number)
    }
}

/// Snap independently before comparing with the path. Never extrapolate a straight GPS ray.
struct RoadCorridor {
    private struct Vector {
        let x: Double
        let y: Double
        var length: Double { hypot(x, y) }
        var heading: Double { atan2(x, y) * 180 / .pi }
        static func - (p: Self, q: Self) -> Self { Self(x: p.x - q.x, y: p.y - q.y) }
        static func + (p: Self, q: Self) -> Self { Self(x: p.x + q.x, y: p.y + q.y) }
        static func * (p: Self, t: Double) -> Self { Self(x: p.x * t, y: p.y * t) }
    }

    private struct Edge {
        let road: Street
        let origin: Vector
        let axis: Vector
        var length: Double { axis.length }
        var heading: Double { axis.heading }
        func reverse() -> Self {
            var reversed = road
            reversed.a = road.b
            reversed.b = road.a
            return Edge(road: reversed, origin: origin + axis, axis: axis * -1)
        }
        func project(_ p: Vector) -> Snap {
            let d = p - origin
            let t = min(1, max(0, (d.x * axis.x + d.y * axis.y) / (length * length)))
            let foot = origin + axis * t
            return Snap(edge: self, foot: foot, gap: (foot - p).length, along: length * t)
        }
    }

    private struct Snap {
        let edge: Edge
        let foot: Vector
        let gap: Double
        let along: Double
    }

    private struct Step {
        let edge: Edge
        let offset: Double
    }

    private let fix: LocationFix
    private let east: Double
    private let heading: Double
    private let speed: Double
    private let accuracy: Double
    private let guided: Bool
    private var roads: [Edge] = []
    private var path: [Step] = []

    init?(fix: LocationFix, now: Date, route: [MapPoint]?, streets: [Street]) {
        guard (-2...10).contains(now.timeIntervalSince(fix.timestamp)),
              let accuracy = fix.accuracyMeters, (0...20).contains(accuracy),
              let speed = fix.speedMetersPerSecond, (2...100).contains(speed),
              let course = fix.headingDegrees, (0...360).contains(course) else { return nil }
        self.fix = fix
        self.accuracy = accuracy
        self.speed = speed
        heading = course
        east = 111195 * cos(fix.latitude * .pi / 180)
        guided = route != nil
        roads = streets.compactMap { edge($0) }
        path = buildPath(route)
        if path.isEmpty { return nil }
    }

    private func vector(_ point: MapPoint) -> Vector {
        Vector(x: (point.longitude - fix.longitude) * east, y: (point.latitude - fix.latitude) * 111195)
    }

    private func angle(_ a: Double, _ b: Double) -> Double {
        abs((a - b).remainder(dividingBy: 360))
    }

    private func edge(_ road: Street) -> Edge? {
        let start = vector(road.a)
        let end = vector(road.b)
        let bound = RoadAlert.maxDistanceMeters + 100
        guard min(start.x,end.x) <= bound, max(start.x,end.x) >= -bound,
              min(start.y,end.y) <= bound, max(start.y,end.y) >= -bound else { return nil }
        let result = Edge(road: road, origin: start, axis: end - start)
        return result.length > 0.1 ? result : nil
    }

    private func oriented(_ edge: Edge, _ course: Double) -> Edge? {
        if angle(edge.heading, course) <= 48 { return edge }
        if !edge.road.oneWay && angle(edge.heading, course + 180) <= 48 { return edge.reverse() }
        return nil
    }

    private func driver() -> Snap? {
        let candidates = roads.compactMap { oriented($0, heading)?.project(Vector(x: 0, y: 0)) }
            .filter { $0.gap <= min(16, accuracy + 5) }
        func score(_ s: Snap) -> Double { s.gap + angle(s.edge.heading, heading) * 0.08 }
        guard let best = candidates.min(by: { score($0) < score($1) }) else { return nil }
        for other in candidates where other.gap <= best.gap + max(3, accuracy * 0.5) {
            if other.edge.road.b != best.edge.road.a && other.edge.road.a != best.edge.road.b &&
                (other.foot - best.foot).length > 2 { return nil }
        }
        return best
    }

    private func buildPath(_ route: [MapPoint]?) -> [Step] {
        guard let driver = driver() else { return [] }
        var result: [Step] = []
        if let route {
            var legs: [Edge?] = []
            var best = 6.0
            var start: Int?
            var offset = 0.0
            for (a,b) in zip(route, route.dropFirst()) where a != b {
                let candidate = edge(Street(a: a, b: b, oneWay: true))
                legs.append(candidate)
                guard let leg = candidate, angle(leg.heading, driver.edge.heading) < 48 else { continue }
                let match = leg.project(driver.foot)
                if match.gap < best {
                    best = match.gap
                    start = legs.count - 1
                    offset = -match.along
                }
            }
            guard let start else { return [] }
            for candidate in legs[start...] {
                guard let leg = candidate else { break }
                result.append(Step(edge: leg, offset: offset))
                offset += leg.length
                if offset > RoadAlert.maxDistanceMeters + 40 { break }
            }
            return result
        }
        var outgoing: [MapPoint: [Edge]] = [:]
        for e in roads {
            outgoing[e.road.a, default: []].append(e)
            if !e.road.oneWay { outgoing[e.road.b, default: []].append(e.reverse()) }
        }
        var visited = Set<MapPoint>()
        var current = driver.edge
        var offset = -driver.along
        while visited.insert(current.road.a).inserted && offset < RoadAlert.maxDistanceMeters + 40 && result.count < 1500 {
            result.append(Step(edge: current, offset: offset))
            offset += current.length
            var ends = Set<MapPoint>()
            var options: [(Edge, Double)] = []
            for next in outgoing[current.road.b] ?? [] where ends.insert(next.road.b).inserted {
                let turn = angle(next.heading, current.heading)
                let same = current.road.sharesRoad(next.road)
                if next.road.b == current.road.a || (!current.road.ramp && next.road.ramp) ||
                    turn > (same ? 85 : 48) ||
                    (!same && !current.road.ref.isEmpty && !next.road.ref.isEmpty) { continue }
                let score = turn + (same ? 0.0 : 35.0) + (current.road.kind == next.road.kind ? 0.0 : 24.0)
                options.append((next,score))
            }
            options.sort { $0.1 < $1.1 }
            guard let best = options.first else { break }
            if options.count > 1 && options[1].1 - best.1 < 18 { break }
            current = best.0
        }
        return result
    }

    func match(_ item: RoadAlert, active: Bool) -> RoadAlert? {
        let p = vector(item.point)
        let range = item.rangeMeters(speed: speed, active: active)
        guard p.length <= range + 15 else { return nil }
        let near: [Snap] = roads.compactMap { edge in
            let start = edge.origin
            let end = start + edge.axis
            guard p.x >= min(start.x,end.x) - 15, p.x <= max(start.x,end.x) + 15,
                  p.y >= min(start.y,end.y) - 15, p.y <= max(start.y,end.y) + 15 else { return nil }
            return edge.project(p)
        }
        guard let raw = near.map(\.gap).min() else { return nil }
        let snaps = near.filter { $0.gap <= raw + 3 && $0.edge.road.accepts(item.road) }
        guard let snap = snaps.min(by: { $0.gap < $1.gap }), snap.gap <= 12 else { return nil }
        // At an overpass or between two carriageways a point alone may be ambiguous.
        for other in snaps {
            let delta = angle(other.edge.heading, snap.edge.heading)
            if other.edge.road.level != snap.edge.road.level || (other.foot - snap.foot).length > 3 ||
                (delta > 45 && delta < 135) ||
                (delta >= 135 && other.edge.road.oneWay && snap.edge.road.oneWay) { return nil }
        }
        var distance = -1.0
        var course = 0.0
        var gap = 6.0
        var routeFoot = snap.foot
        for step in path {
            let leg = step.edge
            let hit = leg.project(snap.foot)
            guard hit.gap < gap, oriented(snap.edge, leg.heading) != nil else { continue }
            if !guided && !(leg.road == snap.edge.road ||
                (leg.road.a == snap.edge.road.b && leg.road.b == snap.edge.road.a) ||
                hit.gap < 0.1) { continue }
            distance = step.offset + hit.along
            course = leg.heading
            gap = hit.gap
            routeFoot = hit.foot
        }
        guard distance > 0, distance <= range else { return nil }
        if let bearing = item.bearing, angle(bearing, course + 180) >= 60 { return nil }
        // Resolve even tightly spaced parallel carriageways against the route.
        if guided && gap > 2 && near.contains(where: { $0.edge.project(routeFoot).gap + 2 < gap }) { return nil }
        var result = item
        result.meters = max(1, Int(distance.rounded()))
        result.seconds = distance / speed
        return result
    }
}
