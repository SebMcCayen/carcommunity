import Foundation

/// Zoom 14 is the native Streets geometry. Requests contain tile indices, never pins or GPS traces.
struct StreetTile: Hashable, Sendable {
    let x: Int
    let y: Int
    private static let side = 16384.0

    static func at(_ p: MapPoint) -> Self {
        let lat = max(-85, min(85, p.latitude)) * .pi / 180
        return StreetTile(x: Int(floor((p.longitude + 180) / 360 * side)),
                          y: Int(floor((1 - asinh(tan(lat)) / .pi) / 2 * side)))
    }

    static func needed(fix: LocationFix, alerts: [RoadAlert], active: String? = nil) -> [StreetTile] {
        let home = at(MapPoint(longitude: fix.longitude, latitude: fix.latitude))
        var tiles: [StreetTile] = []
        let east = 111195 * cos(fix.latitude * .pi / 180)
        let radius = min(2000, max(150, (fix.speedMetersPerSecond ?? 0) * 45)) + 35
        for alert in alerts {
            let p = alert.point
            let limit = alert.id == active ? 2035.0 : radius
            guard hypot((p.longitude - fix.longitude) * east, (p.latitude - fix.latitude) * 111195) <= limit else { continue }
            let end = at(p)
            if tiles.isEmpty { tiles.append(home) }
            if !tiles.contains(end) { tiles.append(end) }
            // Include both orders of crossing tile boundaries on a bend.
            for i in min(home.x,end.x)...max(home.x,end.x) {
                for j in min(home.y,end.y)...max(home.y,end.y) {
                    let tile = StreetTile(x: i, y: j)
                    if !tiles.contains(tile) { tiles.append(tile) }
                    if tiles.count >= 12 { return tiles }
                }
            }
        }
        return tiles
    }

    private func coordinate(_ u: Double, _ v: Double) -> MapPoint {
        let lon = (Double(x) + (u * 4096).rounded() / 4096) / Self.side * 360 - 180
        let row = (Double(y) + (v * 4096).rounded() / 4096) / Self.side
        return MapPoint(longitude: lon, latitude: atan(sinh(.pi * (1 - 2 * row))) * 180 / .pi)
    }

    // Clip the tile buffer so overlapping features join at one common boundary node.
    private func clip(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> (MapPoint,MapPoint)? {
        var lo = 0.0
        var hi = 1.0
        func axis(_ start: Double, _ delta: Double) -> Bool {
            if delta == 0 { return (0...1).contains(start) }
            let a = -start / delta
            let b = (1 - start) / delta
            lo = max(lo, min(a,b))
            hi = min(hi, max(a,b))
            return lo < hi
        }
        let dx = bx - ax
        let dy = by - ay
        guard axis(ax,dx), axis(ay,dy) else { return nil }
        return (coordinate(ax + lo*dx, ay + lo*dy), coordinate(ax + hi*dx, ay + hi*dy))
    }

    private static let drivable: Set<String> = [
        "motorway", "trunk", "primary", "secondary", "tertiary",
        "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link",
        "street", "street_limited", "service", "track"
    ]

    /// Read only the road LineStrings and attributes required by the matcher (MVT 2.1).
    func decode(_ data: Data) throws -> [Street] {
        var results: [Street] = []
        try TileWire(Array(data)).fields { tag, field in
            guard tag == 3 else { return }
            var keys: [String] = []
            var values: [String] = []
            var features: [TileWire] = []
            var layer = ""
            var extent = 4096.0
            try field.fields { number, value in
                switch number {
                case 1: layer = value.text
                case 2:
                    guard features.count < 100_000 else { throw TileError.invalid }
                    features.append(value)
                case 3: keys.append(value.text)
                case 4:
                    var v = ""
                    try value.fields { k, data in
                        if k == 1 { v = data.text }
                        if k == 7 { v = try data.int() == 0 ? "false" : "true" }
                    }
                    values.append(v)
                case 5: extent = Double(try value.int())
                default: break
                }
            }
            guard layer == "road", (1...65536).contains(extent) else { return }
            for feature in features {
                var attrs: [String: String] = [:]
                var type = 0
                var geometry: TileWire?
                try feature.fields { k, data in
                    switch k {
                    case 2:
                        while data.more {
                            let key = try data.int()
                            let index = try data.int()
                            guard keys.indices.contains(key), values.indices.contains(index) else { throw TileError.invalid }
                            attrs[keys[key]] = values[index]
                        }
                    case 3: type = try data.int()
                    case 4: geometry = data
                    default: break
                    }
                }
                guard type == 2, let kind = attrs["class"], Self.drivable.contains(kind), let g = geometry else { continue }
                var u = 0.0
                var v = 0.0
                while g.more {
                    let command = try g.int()
                    let op = command & 7
                    guard op == 1 || op == 2 else { throw TileError.invalid }
                    for _ in 0..<(command >> 3) {
                        let prevU = u
                        let prevV = v
                        u += Double(try g.delta()) / extent
                        v += Double(try g.delta()) / extent
                        if op == 2, let (a,b) = clip(prevU,prevV,u,v), a != b {
                            guard results.count < 50_000 else { throw TileError.invalid }
                            results.append(Street(a: a, b: b, kind: kind, ref: attrs["ref"] ?? "",
                                name: attrs["name"] ?? "", oneWay: attrs["oneway"] == "true",
                                level: attrs["structure"] ?? "none"))
                        }
                    }
                }
            }
        }
        return results
    }
}

private enum TileError: Error { case invalid }

private final class TileWire {
    let bytes: [UInt8]
    var pos: Int
    let end: Int

    init(_ bytes: [UInt8], _ pos: Int = 0, _ end: Int? = nil) {
        self.bytes = bytes
        self.pos = pos
        self.end = end ?? bytes.count
    }

    var more: Bool { pos < end }
    var text: String { String(decoding: bytes[pos..<end], as: UTF8.self) }
    func int() throws -> Int {
        var result = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard more else { throw TileError.invalid }
            let b = Int(bytes[pos])
            pos += 1
            if shift < 32 { result |= (b & 127) << shift }
            if b < 128 { return result }
        }
        throw TileError.invalid
    }
    func delta() throws -> Int {
        let n = try int()
        return (n >> 1) ^ -(n & 1)
    }
    func fields(_ visit: (Int, TileWire) throws -> Void) throws {
        while more {
            let tag = try int()
            let wire = tag & 7
            let start = pos
            let count: Int
            switch wire {
            case 0: _ = try int(); count = 0
            case 1: count = 8
            case 2: count = try int()
            case 5: count = 4
            default: throw TileError.invalid
            }
            guard count <= end - pos else { throw TileError.invalid }
            let field = TileWire(bytes, wire == 0 ? start : pos, pos + count)
            pos += count
            try visit(tag >> 3, field)
        }
    }
}

/// Foreground-only cache. A slow or failed request must never stall the sign timer.
@MainActor
final class StreetTiles {
    private struct Entry {
        let roads: [Street]
        let until: Date
    }
    private var cache: [StreetTile: Entry] = [:]
    private var loading: [StreetTile: Task<Void, Never>] = [:]
    private let session = URLSession(configuration: .ephemeral)

    func stop() {
        for task in loading.values { task.cancel() }
        loading.removeAll()
        cache.removeAll()
        session.invalidateAndCancel()
    }

    func covers(_ point: MapPoint) -> Bool { cache[StreetTile.at(point)]?.roads.isEmpty == false }

    func snapshot(fix: LocationFix, items: [RoadAlert], now: Date, active: String?) -> [Street] {
        guard let token = MapboxConfiguration.accessToken() else { return [] }
        let needed = StreetTile.needed(fix: fix, alerts: items, active: active)
        cache = cache.filter { $0.value.until > now }
        for tile in needed {
            if loading.count >= 3 { break }
            guard cache[tile] == nil, loading[tile] == nil else { continue }
            var parts = URLComponents(string: "https://api.mapbox.com/v4/mapbox.mapbox-streets-v8/14/\(tile.x)/\(tile.y).mvt")
            parts?.queryItems = [URLQueryItem(name: "access_token", value: token)]
            guard let url = parts?.url else { continue }
            loading[tile] = Task { [weak self, session] in
                let roads = try? await Self.fetch(tile, url, session)
                guard !Task.isCancelled, let self else { return }
                self.loading[tile] = nil
                self.cache[tile] = Entry(roads: roads ?? [], until: now.addingTimeInterval(roads == nil ? 30 : 900))
                if self.cache.count > 16, let oldest = self.cache.min(by: { $0.value.until < $1.value.until }) {
                    self.cache[oldest.key] = nil
                }
            }
        }
        guard let home = needed.first, cache[home]?.roads.isEmpty == false else { return [] }
        return needed.flatMap { cache[$0]?.roads ?? [] }
    }

    private nonisolated static func fetch(_ tile: StreetTile, _ url: URL, _ session: URLSession) async throws -> [Street] {
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 10))
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 4_194_304 else { throw TileError.invalid }
        try Task.checkCancellation()
        return try tile.decode(data)
    }
}
