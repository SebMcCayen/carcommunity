package com.kungsbackacarcommunity.app.incidents

import com.kungsbackacarcommunity.app.navigation.LatLng
import com.kungsbackacarcommunity.app.navigation.runCatchingCancellable
import kotlinx.coroutines.*
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlin.math.*

/** Zoom 14 is the native Streets geometry. Requests contain tile indices, never pins or GPS traces. */
internal data class StreetTile(val x: Int, val y: Int) {
    companion object {
        private const val SIDE = 16384
        fun at(p: LatLng): StreetTile {
            val lat = Math.toRadians(p.latitude.coerceIn(-85.0, 85.0))
            return StreetTile(floor((p.longitude + 180) / 360 * SIDE).toInt(),
                floor((1 - asinh(tan(lat)) / PI) / 2 * SIDE).toInt())
        }

        fun needed(fix: AlertFix, alerts: List<RoadAlert>, active: String? = null): Set<StreetTile> {
            val home = at(fix.point)
            val tiles = linkedSetOf<StreetTile>()
            val east = 111195 * cos(Math.toRadians(fix.point.latitude))
            val radius = (fix.speed * 45).coerceIn(150.0, 2000.0) + 35
            for (alert in alerts) {
                val p = alert.point
                val limit = if (alert.id == active) 2035.0 else radius
                if (hypot((p.longitude - fix.point.longitude) * east,
                        (p.latitude - fix.point.latitude) * 111195) > limit) continue
                val end = at(p)
                tiles.add(home)
                tiles.add(end)
                // Include both orders of crossing tile boundaries on a bend.
                for (i in min(home.x,end.x)..max(home.x,end.x)) {
                    for (j in min(home.y,end.y)..max(home.y,end.y)) {
                        tiles.add(StreetTile(i,j))
                        if (tiles.size >= 12) return tiles
                    }
                }
            }
            return tiles
        }
    }

    private fun coordinate(u: Double, v: Double): LatLng {
        val lon = (x + (u * 4096).roundToInt() / 4096.0) / SIDE * 360 - 180
        val row = (y + (v * 4096).roundToInt() / 4096.0) / SIDE
        return LatLng(lon, Math.toDegrees(atan(sinh(PI * (1 - 2 * row)))))
    }

    // Clip the tile buffer so overlapping features join at one common boundary node.
    private fun clip(ax: Double, ay: Double, bx: Double, by: Double): Pair<LatLng,LatLng>? {
        var lo = 0.0
        var hi = 1.0
        fun axis(start: Double, delta: Double): Boolean {
            if (delta == 0.0) return start in 0.0..1.0
            val a = -start / delta
            val b = (1 - start) / delta
            lo = max(lo, min(a,b))
            hi = min(hi, max(a,b))
            return lo < hi
        }
        val dx = bx - ax
        val dy = by - ay
        if (!axis(ax,dx) || !axis(ay,dy)) return null
        return coordinate(ax + lo*dx, ay + lo*dy) to coordinate(ax + hi*dx, ay + hi*dy)
    }

    /** Read only the road LineStrings and attributes required by the matcher (MVT 2.1). */
    fun decode(bytes: ByteArray): List<Street> {
        val results = mutableListOf<Street>()
        Wire(bytes).fields { tag, field ->
            if (tag != 3) return@fields
            val keys = mutableListOf<String>()
            val values = mutableListOf<String>()
            val features = mutableListOf<Wire>()
            var layer = ""
            var extent = 4096.0
            field.fields { number, value ->
                when (number) {
                    1 -> layer = value.text()
                    2 -> { require(features.size < 100_000); features.add(value) }
                    3 -> keys.add(value.text())
                    4 -> {
                        var v = ""
                        value.fields { k, data ->
                            if (k == 1) v = data.text()
                            if (k == 7) v = (data.int() != 0).toString()
                        }
                        values.add(v)
                    }
                    5 -> extent = value.int().toDouble()
                }
            }
            if (layer != "road" || extent !in 1.0..65536.0) return@fields
            for (feature in features) {
                val attrs = mutableMapOf<String,String>()
                var type = 0
                var geometry: Wire? = null
                feature.fields { k, data ->
                    when (k) {
                        2 -> while (data.more) attrs[keys[data.int()]] = values[data.int()]
                        3 -> type = data.int()
                        4 -> geometry = data
                    }
                }
                val kind = attrs["class"] ?: continue
                if (type != 2 || kind !in drivable) continue
                val g = geometry ?: continue
                var u = 0.0
                var v = 0.0
                while (g.more) {
                    val command = g.int()
                    val op = command and 7
                    require(op == 1 || op == 2)
                    repeat(command ushr 3) {
                        val prevU = u
                        val prevV = v
                        u += g.delta() / extent
                        v += g.delta() / extent
                        if (op == 2) clip(prevU,prevV,u,v)?.let { (a,b) ->
                            require(results.size < 50_000)
                            if (a != b) results.add(Street(a, b, kind, attrs["ref"].orEmpty(),
                                attrs["name"].orEmpty(), attrs["oneway"] == "true", attrs["structure"] ?: "none"))
                        }
                    }
                }
            }
        }
        return results
    }
}

private val drivable = setOf("motorway", "trunk", "primary", "secondary", "tertiary",
    "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link",
    "street", "street_limited", "service", "track")

private class Wire(private val bytes: ByteArray, private var pos: Int = 0, private val end: Int = bytes.size) {
    val more get() = pos < end
    fun text() = bytes.decodeToString(pos, end)
    fun int(): Int {
        var result = 0
        for (shift in 0..63 step 7) {
            require(more)
            val b = bytes[pos++].toInt() and 255
            if (shift < 32) result = result or ((b and 127) shl shift)
            if (b < 128) return result
        }
        error("Malformed tile")
    }
    fun delta(): Int {
        val n = int()
        return (n ushr 1) xor -(n and 1)
    }
    fun fields(visit: (Int, Wire) -> Unit) {
        while (more) {
            val tag = int()
            val wire = tag and 7
            val start = pos
            val count = when (wire) {
                0 -> { int(); 0 }
                1 -> 8
                2 -> int()
                5 -> 4
                else -> error("Malformed field")
            }
            require(count in 0..end - pos)
            val field = Wire(bytes, if (wire == 0) start else pos, pos + count)
            pos += count
            visit(tag ushr 3, field)
        }
    }
}

/** Foreground-only cache. A slow or failed request must never stall the sign timer. */
internal class StreetTiles(private val token: String) {
    private data class Entry(val roads: List<Street>, val until: Long)
    private val cache = linkedMapOf<StreetTile, Entry>()
    private val loading = mutableSetOf<StreetTile>()

    fun covers(point: LatLng) = !cache[StreetTile.at(point)]?.roads.isNullOrEmpty()

    fun snapshot(scope: CoroutineScope, fix: AlertFix, items: List<RoadAlert>, now: Long, active: String?): List<Street> {
        if (token.isBlank()) return emptyList()
        val needed = StreetTile.needed(fix, items, active)
        cache.entries.removeAll { it.value.until <= now }
        for (tile in needed) {
            if (loading.size >= 3) break
            if (tile in cache || !loading.add(tile)) continue
            scope.launch {
                try {
                    val roads = withContext(Dispatchers.IO) {
                        runCatchingCancellable {
                            val url = URL("https://api.mapbox.com/v4/mapbox.mapbox-streets-v8/14/" +
                                "${tile.x}/${tile.y}.mvt?access_token=" + URLEncoder.encode(token, "UTF-8"))
                            val connection = url.openConnection() as HttpURLConnection
                            try {
                                connection.instanceFollowRedirects = false
                                connection.useCaches = false
                                connection.connectTimeout = 4000
                                connection.readTimeout = 6000
                                require(connection.responseCode == 200)
                                val out = java.io.ByteArrayOutputStream()
                                connection.inputStream.use { input ->
                                    val buf = ByteArray(16384)
                                    while (true) {
                                        val n = input.read(buf)
                                        if (n < 0) break
                                        require(out.size() + n <= 4_194_304)
                                        out.write(buf, 0, n)
                                    }
                                }
                                tile.decode(out.toByteArray())
                            } finally { connection.disconnect() }
                        }.getOrNull()
                    }
                    cache[tile] = Entry(roads.orEmpty(), now + if (roads == null) 30_000 else 900_000)
                    if (cache.size > 16) cache.remove(cache.keys.first())
                } finally { loading.remove(tile) }
            }
        }
        if (!covers(fix.point)) return emptyList()
        return needed.flatMap { cache[it]?.roads.orEmpty() }
    }
}
