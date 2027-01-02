package com.kungsbackacarcommunity.app.incidents

import com.kungsbackacarcommunity.app.navigation.LatLng
import kotlin.math.*

/** A directed piece of a Streets centreline. Crossings do not imply connectivity. */
internal data class Street(
    val a: LatLng, val b: LatLng,
    val kind: String = "street", val ref: String = "", val name: String = "",
    val oneWay: Boolean = false, val level: String = "none",
) {
    val ramp get() = kind.endsWith("_link")
    fun sharesRoad(other: Street) =
        (ref.isNotEmpty() && ref == other.ref) || (name.isNotEmpty() && name == other.name)
    fun accepts(label: String?): Boolean {
        if (label == null || ref.isBlank()) return true
        val number = label.uppercase().replace(" ", "").removePrefix("VÄG").removePrefix("ROAD").removePrefix("RV")
        return ref.uppercase().replace(" ", "").split(';', '/', ',').contains(number)
    }
}

/** Snap independently before comparing with the path. Never extrapolate a straight GPS ray. */
internal class RoadCorridor(private val fix: AlertFix, route: List<LatLng>?, streets: List<Street>) {
    private data class Vector(val x: Double, val y: Double) {
        val length get() = hypot(x, y)
        val heading get() = Math.toDegrees(atan2(x, y))
        operator fun minus(v: Vector) = Vector(x - v.x, y - v.y)
        operator fun plus(v: Vector) = Vector(x + v.x, y + v.y)
        operator fun times(t: Double) = Vector(x * t, y * t)
    }
    private data class Edge(val road: Street, val origin: Vector, val axis: Vector) {
        val length = axis.length
        val heading = axis.heading
        fun reverse() = Edge(road.copy(a = road.b, b = road.a), origin + axis, axis * -1.0)
        fun project(p: Vector): Snap {
            val d = p - origin
            val t = ((d.x * axis.x + d.y * axis.y) / (length * length)).coerceIn(0.0, 1.0)
            val foot = origin + axis * t
            return Snap(this, foot, (foot - p).length, length * t)
        }
    }
    private data class Snap(val edge: Edge, val foot: Vector, val gap: Double, val along: Double)
    private data class Step(val edge: Edge, val offset: Double)
    private val east = 111195 * cos(Math.toRadians(fix.point.latitude))
    private fun vector(p: LatLng) = Vector((p.longitude - fix.point.longitude) * east,
        (p.latitude - fix.point.latitude) * 111195)
    private fun angle(a: Double, b: Double) = abs(Math.IEEEremainder(a - b, 360.0))
    private fun edge(s: Street): Edge? {
        val start = vector(s.a)
        val end = vector(s.b)
        val bound = RoadAlert.MAX_DISTANCE_METERS + 100
        if (min(start.x, end.x) > bound || max(start.x, end.x) < -bound ||
            min(start.y, end.y) > bound || max(start.y, end.y) < -bound) return null
        return Edge(s, start, end - start).takeIf { it.length > 0.1 }
    }
    private val roads = streets.mapNotNull(::edge)
    private val guided = route != null
    private val path = buildPath(route)

    private fun oriented(edge: Edge, heading: Double): Edge? = when {
        angle(edge.heading, heading) <= 48 -> edge
        !edge.road.oneWay && angle(edge.heading, heading + 180) <= 48 -> edge.reverse()
        else -> null
    }

    private fun driver(edges: List<Edge>): Snap? {
        val candidates = edges.mapNotNull { oriented(it, fix.heading)?.project(Vector(0.0, 0.0)) }
            .filter { it.gap <= min(16.0, fix.accuracy + 5.0) }
        val closest = candidates.minByOrNull { it.gap + angle(it.edge.heading, fix.heading) * 0.08 } ?: return null
        if (candidates.any { other ->
            other.edge != closest.edge && other.gap <= closest.gap + max(3.0, fix.accuracy * 0.5) &&
                other.edge.road.b != closest.edge.road.a && other.edge.road.a != closest.edge.road.b &&
                (other.foot - closest.foot).length > 2
        }) return null
        return closest
    }

    private fun buildPath(route: List<LatLng>?): List<Step> {
        if (fix.accuracy > 20) return emptyList()
        val driver = driver(roads) ?: return emptyList()
        if (route != null) {
            val legs = route.zipWithNext { a, b -> edge(Street(a, b, oneWay = true)) }
            val start = legs.withIndex().mapNotNull { (index, leg) ->
                leg?.takeIf { angle(it.heading, driver.edge.heading) < 48 }
                    ?.let { index to it.project(driver.foot) }
            }.minByOrNull { it.second.gap } ?: return emptyList()
            if (start.second.gap >= 6) return emptyList()
            var offset = -start.second.along
            return buildList {
                for (n in start.first until legs.size) {
                    if (route[n] == route[n + 1]) continue
                    val leg = legs[n] ?: break
                    add(Step(leg, offset))
                    offset += leg.length
                    if (offset > RoadAlert.MAX_DISTANCE_METERS + 40) break
                }
            }
        }
        val outgoing = mutableMapOf<LatLng, MutableList<Edge>>()
        for (e in roads) {
            outgoing.getOrPut(e.road.a) { mutableListOf() }.add(e)
            if (!e.road.oneWay) outgoing.getOrPut(e.road.b) { mutableListOf() }.add(e.reverse())
        }
        val visited = mutableSetOf<LatLng>()
        var current = driver.edge
        var offset = -driver.along
        return buildList {
            while (visited.add(current.road.a) && offset < RoadAlert.MAX_DISTANCE_METERS + 40 && size < 1500) {
                add(Step(current, offset))
                offset += current.length
                val options = outgoing[current.road.b].orEmpty().distinctBy { it.road.b }.mapNotNull { next ->
                    val turn = angle(next.heading, current.heading)
                    val same = current.road.sharesRoad(next.road)
                    if (next.road.b == current.road.a || (!current.road.ramp && next.road.ramp) ||
                        turn > (if (same) 85 else 48) ||
                        (!same && current.road.ref.isNotEmpty() && next.road.ref.isNotEmpty())) return@mapNotNull null
                    val score = turn + (if (same) 0 else 35) +
                        (if (current.road.kind == next.road.kind) 0 else 24)
                    next to score
                }.sortedBy { it.second }
                val best = options.firstOrNull() ?: break
                if (options.size > 1 && options[1].second - best.second < 18) break
                current = best.first
            }
        }
    }

    fun match(item: RoadAlert, active: Boolean = false): RoadAlert? {
        val p = vector(item.point)
        val range = item.rangeMeters(fix.speed, active)
        if (path.isEmpty() || !p.length.isFinite() || p.length > range + 15) return null
        val near = roads.mapNotNull { edge ->
            val start = edge.origin
            val end = start + edge.axis
            if (p.x !in min(start.x,end.x)-15..max(start.x,end.x)+15 ||
                p.y !in min(start.y,end.y)-15..max(start.y,end.y)+15) null else edge.project(p)
        }
        val raw = near.minOfOrNull { it.gap } ?: return null
        val snaps = near.filter { it.gap <= raw + 3 && it.edge.road.accepts(item.road) }
        val snap = snaps.minByOrNull { it.gap } ?: return null
        if (snap.gap > 12) return null
        // At an overpass or between two carriageways a point alone may be ambiguous.
        if (snaps.any { other ->
            val delta = angle(other.edge.heading, snap.edge.heading)
            other.edge.road.level != snap.edge.road.level || (other.foot - snap.foot).length > 3 ||
                (delta > 45 && delta < 135) ||
                (delta >= 135 && other.edge.road.oneWay && snap.edge.road.oneWay)
        }) return null
        var distance = -1.0
        var course = 0.0
        var gap = 6.0
        var routeFoot = snap.foot
        for ((leg, offset) in path) {
            val hit = leg.project(snap.foot)
            if (hit.gap >= gap || oriented(snap.edge, leg.heading) == null) continue
            if (!guided && !(leg.road == snap.edge.road ||
                    (leg.road.a == snap.edge.road.b && leg.road.b == snap.edge.road.a) ||
                    hit.gap < 0.1)) continue
            distance = offset + hit.along
            course = leg.heading
            gap = hit.gap
            routeFoot = hit.foot
        }
        if (distance <= 0 || distance > range || (item.bearing != null && angle(item.bearing, course + 180) >= 60)) return null
        // A guided line can run very close to a separate parallel carriageway.
        // Do not accept the more distant road if the route itself fits another one.
        if (guided && gap > 2) {
            if (near.any { it.edge.project(routeFoot).gap + 2 < gap }) return null
        }
        return item.copy(meters = distance.roundToInt().coerceAtLeast(1), seconds = distance / fix.speed)
    }
}
