package com.kungsbackacarcommunity.app.incidents

import androidx.compose.material3.Text
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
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

    private fun render(guidance: Boolean) {
        val incident = Incident("alert", IncidentType.ACCIDENT, target.longitude, target.latitude)
        val data = AlertSources(UUID.randomUUID().toString(), true, listOf(incident), emptyList(), emptyList(), false)
        compose.setContent {
            KccTheme {
                RoadAlertHost(data, map, if (guidance) listOf(start, target) else null,
                    location = { AlertFix(start, 0.0, 20.0, 5.0, System.currentTimeMillis()) },
                    previewMap = { point, modifier ->
                        preview = point
                        Text("Preview", modifier)
                    })
            }
        }
        compose.onNodeWithTag("roadAlert.showPlace").assertIsDisplayed()
    }

    @Test fun showPlaceCentersAndSelectsTheExactIncident() {
        render(false)
        compose.onNodeWithTag("roadAlert.showPlace").performClick()
        compose.onNodeWithTag("roadAlert.showPlace").assertDoesNotExist()
        assertEquals(MapPoint(target.longitude, target.latitude), map.centeredOn.value)
        assertEquals("alert", map.incidentTap.value)
        assertNull(map.placeRequest.value)
    }

    @Test fun previewLeavesRouteAloneAndReturnsToGuidance() {
        render(true)
        compose.onNodeWithTag("roadAlert.showPlace").performClick()
        compose.onNodeWithTag("roadAlert.preview").assertIsDisplayed()
        assertEquals(target, preview)
        assertNull(map.centeredOn.value)
        assertNull(map.incidentTap.value)
        assertNull(map.placeRequest.value)
        compose.mainClock.advanceTimeBy(6100)
        compose.onNodeWithTag("roadAlert.preview").assertDoesNotExist()
    }

    @Test fun closeDoesNotSelectOrCenter() {
        render(false)
        compose.onNodeWithTag("roadAlert.close").performClick()
        compose.onNodeWithTag("roadAlert.showPlace").assertDoesNotExist()
        assertNull(map.centeredOn.value)
        assertNull(map.incidentTap.value)
    }
}
