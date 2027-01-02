package com.kungsbackacarcommunity.app.incidents

import androidx.compose.material3.Text
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.kungsbackacarcommunity.app.design.KccTheme
import com.kungsbackacarcommunity.app.navigation.LatLng
import com.kungsbackacarcommunity.app.shell.MapPoint
import com.kungsbackacarcommunity.app.shell.StubMapSurface
import java.util.UUID
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class RoadAlertHostTest {
    @get:Rule val compose = createComposeRule()
    private val map = StubMapSurface()
    private val start = LatLng(12.07, 57.48)
    private val target = LatLng(12.07, 57.485)
    private var preview: LatLng? = null

    private fun render(guidance: Boolean, multiple: Boolean = false) {
        val incident = Incident("alert", IncidentType.ACCIDENT, target.longitude, target.latitude)
        val reports = if (multiple) listOf(incident, incident.copy(id = "work", type = IncidentType.ROADWORK),
            incident.copy(id = "danger", type = IncidentType.HAZARD)) else listOf(incident)
        val data = AlertSources(UUID.randomUUID().toString(), true, reports, emptyList(), emptyList(), false)
        compose.mainClock.autoAdvance = false
        compose.setContent {
            KccTheme {
                RoadAlertHost(data, map, if (guidance) listOf(start, target) else null,
                    roads = listOf(Street(start, target)),
                    location = { AlertFix(start, 0.0, 20.0, 5.0, System.currentTimeMillis()) },
                    previewMap = { point, modifier ->
                        preview = point
                        Text("Preview", modifier)
                    })
            }
        }
        compose.waitForIdle()
        compose.mainClock.advanceTimeBy(200)
        compose.onNodeWithTag("roadAlert.showPlace").assertExists().assertIsDisplayed()
    }

    @Test fun showPlaceCentersAndSelectsTheExactIncident() {
        render(false)
        compose.onNodeWithTag("roadAlert.showPlace").performClick()
        compose.mainClock.advanceTimeBy(100)
        compose.onNodeWithTag("roadAlert.showPlace").assertDoesNotExist()
        assertEquals(MapPoint(target.longitude, target.latitude), map.centeredOn.value)
        assertEquals("alert", map.incidentTap.value)
        assertNull(map.placeRequest.value)
    }

    @Test fun previewLeavesRouteAloneAndReturnsToGuidance() {
        render(true)
        compose.onNodeWithTag("roadAlert.showPlace").performClick()
        compose.mainClock.advanceTimeBy(100)
        compose.onNodeWithTag("roadAlert.preview").assertIsDisplayed()
        assertEquals(target, preview)
        assertNull(map.centeredOn.value)
        assertNull(map.incidentTap.value)
        assertNull(map.placeRequest.value)
        compose.mainClock.advanceTimeBy(6100)
        compose.onNodeWithTag("roadAlert.preview").assertDoesNotExist()
    }

    @Test fun restartedHostKeepsAlertHistoryIsolatedByAccount() {
        val store = ApplicationProvider.getApplicationContext<Context>()
            .getSharedPreferences("test-${UUID.randomUUID()}", Context.MODE_PRIVATE)
        val items = listOf(RoadAlert("pin", IncidentType.POLICE, target))
        val now = System.currentTimeMillis()
        RoadAlertQueue(store, "driver").update(items, now)
        val restarted = RoadAlertQueue(store, "driver")
        restarted.update(items, now + 60_000)
        assertNull(restarted.current)
        val other = RoadAlertQueue(store, "other")
        other.update(items, now + 60_000)
        assertEquals("pin", other.current?.id)
        restarted.update(items, now + 1_900_000)
        assertEquals("pin", restarted.current?.id)
    }

    @Test fun countDropsAfterManualDismissal() {
        render(false, true)
        compose.onNodeWithTag("roadAlert.pending", useUnmergedTree = true).assertTextEquals("+2")
        compose.onNodeWithTag("roadAlert.close").performClick()
        compose.mainClock.advanceTimeBy(1100)
        compose.onNodeWithTag("roadAlert.pending", useUnmergedTree = true).assertTextEquals("+1")
        compose.onNodeWithTag("roadAlert.showPlace").performClick()
        compose.mainClock.advanceTimeBy(100)
        assertEquals("danger", map.incidentTap.value)
    }

    @Test fun loneAccidentExpiresAfterTwentySeconds() {
        render(false)
        compose.mainClock.advanceTimeBy(16_000)
        compose.onNodeWithTag("roadAlert.showPlace").assertIsDisplayed()
        compose.mainClock.advanceTimeBy(4_000)
        compose.onNodeWithTag("roadAlert.showPlace").assertDoesNotExist()
    }

    @Test fun closeDoesNotSelectOrCenter() {
        render(false)
        compose.onNodeWithTag("roadAlert.close").performClick()
        compose.mainClock.advanceTimeBy(100)
        compose.onNodeWithTag("roadAlert.showPlace").assertDoesNotExist()
        assertNull(map.centeredOn.value)
        assertNull(map.incidentTap.value)
    }
}
