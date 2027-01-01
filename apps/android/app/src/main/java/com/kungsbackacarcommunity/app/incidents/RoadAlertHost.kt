package com.kungsbackacarcommunity.app.incidents

import android.annotation.SuppressLint
import android.content.Context
import android.widget.Toast
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Place
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import com.google.android.gms.location.LocationServices
import com.kungsbackacarcommunity.app.R
import com.kungsbackacarcommunity.app.design.LocalKccDarkTheme
import com.kungsbackacarcommunity.app.events.StaticLocationMap
import com.kungsbackacarcommunity.app.firebase.awaitOrThrow
import com.kungsbackacarcommunity.app.location.hasFineLocationPermission
import com.kungsbackacarcommunity.app.navigation.LatLng
import com.kungsbackacarcommunity.app.navigation.runCatchingCancellable
import com.kungsbackacarcommunity.app.shell.MapSurface
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull

@SuppressLint("MissingPermission")
internal suspend fun cachedAlertFix(context: Context): AlertFix? {
    if (!hasFineLocationPermission(context)) return null
    val location = withTimeoutOrNull(1500) {
        runCatchingCancellable {
            LocationServices.getFusedLocationProviderClient(context.applicationContext)
                .lastLocation.awaitOrThrow { "Location unavailable" }
        }.getOrNull()
    } ?: return null
    if (!location.hasAccuracy() || !location.hasSpeed() || !location.hasBearing()) return null
    return AlertFix(LatLng(location.longitude, location.latitude), location.bearing.toDouble(),
        location.speed.toDouble(), location.accuracy.toDouble(), location.time)
        .takeIf { it.valid(System.currentTimeMillis()) }
}

@Composable
internal fun RoadAlertHost(
    sources: AlertSources,
    map: MapSurface,
    route: List<LatLng>?,
    roads: List<Street>? = null,
    location: suspend (Context) -> AlertFix? = ::cachedAlertFix,
    previewMap: @Composable (LatLng, Modifier) -> Unit = { point, modifier -> StaticLocationMap(point, modifier) },
) {
    if (!sources.trafficEnabled && !sources.speedEnabled) return
    val context = LocalContext.current
    val mapToken = stringResource(R.string.mapbox_access_token)
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val latest by rememberUpdatedState(sources)
    val geometry by rememberUpdatedState(route)
    val queue = remember(sources.uid) {
        RoadAlertQueue(context.getSharedPreferences("road_alerts", Context.MODE_PRIVATE), sources.uid)
    }
    var displayed by remember(queue) { mutableStateOf<RoadAlert?>(null) }
    var pending by remember(queue) { mutableIntStateOf(0) }
    var duration by remember(queue) { mutableLongStateOf(15_000L) }
    var preview by remember(queue) { mutableStateOf<RoadAlert?>(null) }
    LaunchedEffect(queue, lifecycle, mapToken) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            val tiles = StreetTiles(mapToken)
            try {
                while (true) {
                    val fix = location(context)
                    val now = System.currentTimeMillis()
                    if (fix == null || !fix.valid(now) || fix.accuracy > 20) {
                        queue.dismiss()
                    } else if (preview == null) {
                        val items = latest.candidates(now, fix.point)
                        val network = roads ?: tiles.snapshot(this, fix, items, now, queue.current?.id)
                        val corridor = RoadCorridor(fix, geometry, network)
                        val matches = items.mapNotNull {
                            if (roads == null && !tiles.covers(it.point)) null
                            else corridor.match(it, it.id == queue.current?.id)
                        }
                        queue.update(matches, now)
                    }
                    pending = queue.pending
                    duration = queue.durationMs
                    displayed = queue.current
                    delay(1000)
                }
            } finally {
                queue.dismiss()
                displayed = null
                preview = null
            }
        }
    }

    val target = preview ?: displayed ?: return
    val active = sources.resolve(target, System.currentTimeMillis())
    LaunchedEffect(active == null, target.id) {
        if (active == null) {
            queue.dismiss()
            displayed = null
            preview = null
        }
    }
    if (active == null) return
    Box(Modifier.statusBarsPadding().padding(start = 12.dp, end = 76.dp,
        top = if (route == null) 76.dp else 120.dp).widthIn(max = 306.dp).fillMaxWidth()) {
        if (preview != null) {
            previewMap(target.point, Modifier.fillMaxWidth().height(160.dp).testTag("roadAlert.preview"))
            IconButton(onClick = { preview = null }, modifier = Modifier.align(Alignment.TopEnd)
                .background(Color.Black.copy(alpha = 0.75f), CircleShape)) {
                Icon(Icons.Default.Close, stringResource(R.string.incidents_close), tint = Color.White)
            }
            LaunchedEffect(target.id) {
                delay(6000)
                preview = null
            }
        } else {
            val dismiss = {
                queue.dismiss()
                displayed = null
            }
            LaunchedEffect(target.id, duration) {
                delay((duration - (System.currentTimeMillis() - queue.shownAt)).coerceIn(0L, duration))
                if (displayed?.id == target.id) dismiss()
            }
            RoadAlertSign(target, queue.shownAt, duration, pending, dismiss) {
                if (displayed?.id == target.id) {
                    dismiss()
                    val item = latest.resolve(target, System.currentTimeMillis())
                    if (item == null) {
                        Toast.makeText(context, R.string.roadAlert_unavailable, Toast.LENGTH_SHORT).show()
                    } else if (route != null) {
                        preview = item
                    } else {
                        item.showOnMap(map)
                    }
                }
            }
        }
    }
}

@Composable
internal fun RoadAlertSign(item: RoadAlert, shownAt: Long, duration: Long, pending: Int, dismiss: () -> Unit, show: () -> Unit) {
    val night = LocalKccDarkTheme.current
    val ink = if (night) Color.White else Color(0xFF040211)
    val action = if (night) Color(0xFF49DDEB) else Color(0xFF00585D)
    val accent = item.type?.let { IncidentPalette.color(it) } ?: Color(0xFFEAB54B)
    val title = item.type?.let { incidentTypeLabel(it) } ?: stringResource(R.string.roadAlert_speedCamera)
    val distance = if (item.meters < 1000) item.meters.toString() + " m"
        else String.format(LocalConfiguration.current.locales[0], "%.1f km", item.meters / 1000.0)
    val progress = remember(item.id) { Animatable(1f) }
    val view = LocalView.current
    LaunchedEffect(item.id) {
        @Suppress("DEPRECATION")
        view.announceForAccessibility(listOfNotNull(title, item.road, distance).joinToString(", "))
    }
    LaunchedEffect(item.id, duration) {
        val remaining = (duration - (System.currentTimeMillis() - shownAt)).coerceIn(0L, duration)
        progress.snapTo(remaining.toFloat() / duration)
        progress.animateTo(0f, tween(remaining.toInt(), easing = LinearEasing))
    }
    Surface(shape = RoundedCornerShape(10.dp), color = if (night) Color(0xFF121A27) else Color.White,
        contentColor = ink, shadowElevation = 5.dp, border = BorderStroke(1.dp, ink.copy(alpha = 0.25f))) {
        Column(Modifier.fillMaxWidth().padding(start = 8.dp, end = 8.dp, bottom = 8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Column(Modifier.widthIn(max = 82.dp).fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(distance, fontSize = 19.sp, fontWeight = FontWeight.Bold)
                    item.road?.let {
                        Text(it, color = Color.White, fontWeight = FontWeight.Bold, fontSize = 14.sp,
                            modifier = Modifier.background(Color(0xFF07642B), RoundedCornerShape(4.dp))
                                .padding(horizontal = 6.dp))
                    }
                }
                VerticalDivider(Modifier.height(62.dp), color = ink.copy(alpha = 0.3f))
                Column(Modifier.weight(1f)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(painterResource(item.type?.let(::incidentGlyphRes) ?: R.drawable.ic_camera_speed),
                            null, Modifier.size(23.dp), tint = accent)
                        Text(title, Modifier.padding(start = 4.dp).weight(1f), fontSize = 16.sp, fontWeight = FontWeight.Bold)
                        IconButton(onClick = dismiss, modifier = Modifier.testTag("roadAlert.close")) {
                            Icon(Icons.Default.Close, stringResource(R.string.reactionOverlay_dismissAlert),
                                Modifier.background(ink.copy(alpha = 0.12f), CircleShape).padding(4.dp))
                        }
                    }
                    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("roadAlert.showPlace")
                        .clickable(role = Role.Button, onClick = show), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Default.Place, null, Modifier.size(20.dp), tint = action)
                        Text(stringResource(R.string.roadAlert_showPlace), Modifier.padding(start = 4.dp),
                            color = action, fontWeight = FontWeight.Bold, fontSize = 15.sp)
                        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, Modifier.size(18.dp), tint = action)
                        if (pending > 0) {
                            Spacer(Modifier.weight(1f))
                            Text("+$pending", fontWeight = FontWeight.Bold, color = action,
                                modifier = Modifier.testTag("roadAlert.pending")
                                    .background(action.copy(alpha = 0.12f), CircleShape)
                                    .padding(horizontal = 6.dp, vertical = 2.dp))
                        }
                    }
                }
            }
            LinearProgressIndicator(progress = { progress.value }, modifier = Modifier.fillMaxWidth(),
                color = accent, trackColor = ink.copy(alpha = 0.16f))
        }
    }
}
