package com.kungsbackacarcommunity.app.navigation.turnbyturn

import android.Manifest
import android.app.KeyguardManager
import android.content.Context
import android.graphics.Bitmap
import android.location.LocationManager
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import androidx.test.uiautomator.UiDevice
import com.google.firebase.FirebaseApp
import com.kungsbackacarcommunity.app.BuildConfig
import com.kungsbackacarcommunity.app.R
import com.kungsbackacarcommunity.app.design.KccTheme
import com.kungsbackacarcommunity.app.navigation.LatLng
import com.kungsbackacarcommunity.app.navigation.NavGeo
import com.kungsbackacarcommunity.app.navigation.PolylineCodec
import com.mapbox.common.location.Location
import com.mapbox.navigation.core.lifecycle.MapboxNavigationApp
import com.mapbox.navigation.core.trip.session.LocationMatcherResult
import com.mapbox.navigation.core.trip.session.LocationObserver
import com.mapbox.navigation.core.trip.session.RouteProgressObserver
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import kotlin.math.atan2
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class NavigationLifecycleDeviceTest {
    private val compose = createAndroidComposeRule<ComponentActivity>()
    private val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    private val device get() = UiDevice.getInstance(instrumentation)
    private val power get() = instrumentation.targetContext.getSystemService(Context.POWER_SERVICE) as PowerManager
    private val keyguard get() = instrumentation.targetContext.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
    private val origin = LatLng(longitude = -122.41926, latitude = 37.77734)
    private val destination = LatLng(longitude = -122.41142, latitude = 37.78590)
    private val active = mutableStateOf(false)
    private lateinit var activity: ComponentActivity

    @get:Rule val rules: RuleChain = RuleChain.outerRule(
        GrantPermissionRule.grant(
            Manifest.permission.ACCESS_COARSE_LOCATION,
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.POST_NOTIFICATIONS,
        ),
    ).around(compose)

    @Test
    fun guidanceContinuesAtHomeAndWithScreenLocked() {
        host()
        val progress = AtomicReference<Float>()
        val fixes = AtomicInteger()
        val locationObserver = object : LocationObserver {
            override fun onNewRawLocation(rawLocation: Location) { fixes.incrementAndGet() }
            override fun onNewLocationMatcherResult(locationMatcherResult: LocationMatcherResult) = Unit
        }
        val observer = RouteProgressObserver { routeProgress -> progress.set(routeProgress.distanceRemaining.toFloat()) }
        try {
            activate()
            awaitService()
            val route = AtomicReference<List<LatLng>>()
            waitFor("Mapbox Directions response", 40_000) {
                instrumentation.runOnMainSync {
                    MapboxNavigationApp.current()?.getNavigationRoutes()?.firstOrNull()
                        ?.directionsRoute?.geometry()?.let { route.set(PolylineCodec.decode(it)) }
                }
                (route.get()?.size ?: 0) > 15
            }
            val path = evenlySpaced(requireNotNull(route.get()))
            assertTrue(path.size > 60)
            val nav = requireNotNull(navigation())
            instrumentation.runOnMainSync {
                nav.registerRouteProgressObserver(observer)
                nav.registerLocationObserver(locationObserver)
            }
            val foregroundEnd = path.lastIndex / 12
            val homeEnd = path.lastIndex / 3
            val lockedEnd = path.lastIndex * 2 / 3
            val first = advance(path, 0, foregroundEnd, progress)
            assertTrue(first > 100)
            capture("01-guidance")
            assertTrue(device.pressHome())
            waitFor("Activity stopped at Home") { lifecycleState() == Lifecycle.State.CREATED }
            assertEquals(true, foregroundService())
            val fixesBeforeHome = fixes.get()
            val home = advance(path, foregroundEnd, homeEnd, progress)
            Log.i("KccNavigationQA", "Home distance=$home initial=$first rawFixes=${fixes.get() - fixesBeforeHome}")
            assertTrue("Route progress must advance at Home: $first → $home", home < first - 30)
            assertEquals(true, foregroundService())

            device.sleep()
            waitFor("Display goes to sleep and keyguard shows") { !power.isInteractive && keyguard.isKeyguardLocked }
            val fixesBeforeLock = fixes.get()
            val locked = advance(path, homeEnd, lockedEnd, progress)
            Log.i("KccNavigationQA", "Locked distance=$locked initial=$home rawFixes=${fixes.get() - fixesBeforeLock}")
            assertFalse(power.isInteractive)
            assertTrue(keyguard.isKeyguardLocked)
            assertTrue("New SDK location fixes under keyguard", fixes.get() > fixesBeforeLock)
            assertTrue("Route progress must advance with display asleep: $home → $locked", locked < home - 30)
            assertEquals(true, foregroundService())

            wakeAndDismissKeyguard()
            returnToNavigation()
            assertEquals(true, foregroundService())
            assertTrue("Returning should keep the same SDK instance", nav === navigation())
            capture("02-guidance-resumed")
            Log.i("KccNavigationQA", "Same session advanced in foreground, at Home and with display off")
            exitNavigation()
            waitFor("Navigation service to stop on exit") { !foregroundService() }
        } catch (failure: Throwable) {
            saveDiagnostics("guidance")
            throw failure
        } finally {
            wakeAndDismissKeyguard()
            removeMockProviders()
        }
    }

    @Test
    fun quickHomeDuringStartupCanResumeGuidance() {
        host()
        try {
            repeat(4) { iteration ->
                activate()
                if (iteration % 2 == 0) {
                    assertTrue(device.pressHome())
                    waitFor("Activity stopped at Home") { lifecycleState() == Lifecycle.State.CREATED }
                } else {
                    device.sleep()
                    waitFor("Keyguard during startup") { keyguard.isKeyguardLocked }
                    wakeAndDismissKeyguard()
                }
                returnToNavigation()
                awaitService()
                exitNavigation()
                waitFor("Navigation service to stop before retry") { !foregroundService() }
            }
        } catch (failure: Throwable) {
            saveDiagnostics("startup")
            throw failure
        } finally {
            removeMockProviders()
        }
    }

    @Test
    fun initialStartWaitsForResumedOwner() {
        val owner = AtomicReference<ProbeLifecycleOwner>()
        instrumentation.runOnMainSync {
            owner.set(ProbeLifecycleOwner().apply { lifecycle.currentState = Lifecycle.State.CREATED })
        }
        try {
            host(owner.get())
            activate()
            waitFor("SDK attached to created owner") { navigation() != null }
            repeat(8) {
                assertFalse("Trip service must wait for resume", foregroundService())
                SystemClock.sleep(250)
            }
            instrumentation.runOnMainSync { owner.get().lifecycle.currentState = Lifecycle.State.RESUMED }
            compose.waitForIdle()
            awaitService()
            exitNavigation()
            waitFor("Navigation service to stop on exit") { !foregroundService() }
        } catch (failure: Throwable) {
            saveDiagnostics("deferred-start")
            throw failure
        } finally {
            instrumentation.runOnMainSync { owner.get().lifecycle.currentState = Lifecycle.State.DESTROYED }
            removeMockProviders()
        }
    }

    private class ProbeLifecycleOwner : LifecycleOwner {
        override val lifecycle = LifecycleRegistry(this)
    }

    private fun host(owner: LifecycleOwner? = null) {
        activity = compose.activity
        assertTrue("Nav-enabled variant required", BuildConfig.NAV_SDK_ENABLED)
        val context = instrumentation.targetContext
        assertTrue("Mapbox runtime configuration required", context.getString(R.string.mapbox_access_token).isNotBlank())
        assertTrue("Config-less build required", FirebaseApp.getApps(context).isEmpty())
        for (provider in listOf("gps", "fused")) {
            shell("cmd location providers add-test-provider $provider --requiresSatellite --supportsSpeed --supportsBearing")
            shell("cmd location providers set-test-provider-enabled $provider true")
        }
        mockFix(origin)
        compose.setContent {
            CompositionLocalProvider(LocalLifecycleOwner provides (owner ?: LocalLifecycleOwner.current)) {
                KccTheme(darkTheme = false) {
                    if (active.value) {
                        TurnByTurnNavScreen(origin, destination, "Navigation lifecycle test", { active.value = false }, { _, _ -> })
                    } else {
                        Button(onClick = { active.value = true }) { Text("Start route") }
                    }
                }
            }
        }
    }

    private fun activate() {
        compose.onNodeWithText("Start route").performClick()
        compose.waitForIdle()
    }

    private fun exitNavigation() {
        compose.runOnIdle { active.value = false }
        compose.waitForIdle()
    }

    private fun evenlySpaced(points: List<LatLng>): List<LatLng> {
        val samples = mutableListOf(points.first())
        var distanceLeft = 10.0
        for ((start, end) in points.zipWithNext()) {
            val length = NavGeo.distanceMeters(start, end)
            while (distanceLeft <= length) {
                val fraction = distanceLeft / length
                samples += LatLng(
                    longitude = start.longitude + fraction * (end.longitude - start.longitude),
                    latitude = start.latitude + fraction * (end.latitude - start.latitude),
                )
                distanceLeft += 10.0
            }
            distanceLeft -= length
        }
        return samples
    }

    private fun advance(path: List<LatLng>, from: Int, to: Int, progress: AtomicReference<Float>): Float {
        for (i in from..to) {
            mockFix(path[i], path.getOrElse(i + 1) { path[i] })
            SystemClock.sleep(620)
        }
        repeat(3) {
            mockFix(path[to])
            SystemClock.sleep(800)
        }
        return requireNotNull(progress.get()) { "Waiting for Mapbox route progress" }
    }

    private fun mockFix(point: LatLng, next: LatLng? = null) {
        val manager = instrumentation.targetContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        for (provider in listOf("gps", "fused")) {
            val sample = android.location.Location(provider).apply {
                latitude = point.latitude
                longitude = point.longitude
                accuracy = 4f
                time = System.currentTimeMillis()
                elapsedRealtimeNanos = SystemClock.elapsedRealtimeNanos()
                if (next != null) {
                    val lng = (next.longitude - point.longitude) * kotlin.math.cos(Math.toRadians(point.latitude))
                    bearing = (Math.toDegrees(atan2(lng, next.latitude - point.latitude)) + 360).toFloat() % 360
                    speed = 16f
                }
            }
            manager.setTestProviderLocation(provider, sample)
        }
    }

    private fun wakeAndDismissKeyguard() {
        if (!power.isInteractive) device.wakeUp()
        shell("wm dismiss-keyguard")
        waitFor("Display interactive and unlocked") { power.isInteractive && !keyguard.isKeyguardLocked }
    }

    private fun removeMockProviders() {
        for (provider in listOf("gps", "fused")) shell("cmd location providers remove-test-provider $provider")
    }

    private fun awaitService() {
        waitFor("Mapbox SDK attached", 15_000) { navigation() != null }
        waitFor("Mapbox location service at foreground priority", 25_000) { foregroundService() }
    }

    private fun returnToNavigation() {
        shell("am task focus ${activity.taskId}")
        waitFor("Existing navigation activity resumed") { lifecycleState() == Lifecycle.State.RESUMED }
    }

    private fun saveDiagnostics(stage: String) {
        var sdkState = "detached"
        instrumentation.runOnMainSync {
            sdkState = MapboxNavigationApp.current()?.getTripSessionState()?.toString() ?: "detached"
        }
        val context = instrumentation.targetContext
        val directory = File(context.getExternalFilesDir(null), "navigation-qa").apply { mkdirs() }
        File(directory, "$stage-state.txt").writeText(
            "sdkSetup=${MapboxNavigationApp.isSetup()} trip=$sdkState activity=${lifecycleState()} locked=${keyguard.isKeyguardLocked}\n" +
                shell("dumpsys activity services ${context.packageName}")
        )
        capture("$stage-failure")
    }

    private fun foregroundService(): Boolean {
        val packageName = instrumentation.targetContext.packageName
        val services = shell("dumpsys activity services $packageName")
        val service = services.split("ServiceRecord{").firstOrNull { "NavigationNotificationService" in it }
        return service?.contains("isForeground=true") == true
    }

    private fun navigation(): com.mapbox.navigation.core.MapboxNavigation? {
        var nav: com.mapbox.navigation.core.MapboxNavigation? = null
        instrumentation.runOnMainSync { nav = MapboxNavigationApp.current() }
        return nav
    }

    private fun lifecycleState(): Lifecycle.State {
        var state = Lifecycle.State.DESTROYED
        instrumentation.runOnMainSync { state = activity.lifecycle.currentState }
        return state
    }

    private fun waitFor(description: String, timeout: Long = 10_000, matches: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + timeout
        while (SystemClock.elapsedRealtime() < deadline) {
            if (matches()) return
            SystemClock.sleep(250)
        }
        assertTrue(description, matches())
    }

    private fun capture(name: String) {
        device.waitForIdle()
        val directory = File(instrumentation.targetContext.getExternalFilesDir(null), "navigation-qa").apply { mkdirs() }
        val bitmap = requireNotNull(instrumentation.uiAutomation.takeScreenshot())
        File(directory, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
    }

    private fun shell(command: String): String {
        val descriptor = instrumentation.uiAutomation.executeShellCommand(command)
        return ParcelFileDescriptor.AutoCloseInputStream(descriptor).bufferedReader().use { it.readText() }
    }
}
