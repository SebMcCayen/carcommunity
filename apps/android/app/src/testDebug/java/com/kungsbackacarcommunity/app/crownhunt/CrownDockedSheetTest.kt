package com.kungsbackacarcommunity.app.crownhunt

import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.kungsbackacarcommunity.app.R
import com.kungsbackacarcommunity.app.design.KccTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Guard/callback regressions for the map-facing content moved to MapDetailSheet. */
@RunWith(AndroidJUnit4::class)
class CrownDockedSheetTest {
    @get:Rule val compose = createComposeRule()
    private val point = CrownHuntPoint("fixture-point", "Curated fixture", "Actual description", 100, 57.0, 12.0, 75.0)
    private fun str(id: Int, vararg args: Any) =
        InstrumentationRegistry.getInstrumentation().targetContext.getString(id, *args)

    @Test
    fun curatedPoint_outOfRange_cannotClaimButKeepsNavigation() {
        var claims = 0
        var navigations = 0
        compose.setContent {
            KccTheme {
                CrownPointPopup(point, CrownHuntClaimStatus.Idle, false,
                    { claims++ }, { navigations++ }, {})
            }
        }
        compose.onNodeWithTag(CROWN_POINT_POPUP_TAG).assertIsDisplayed()
        compose.onNodeWithTag(CROWN_POINT_COLLECT_TAG).performScrollTo().assertIsNotEnabled().performClick()
        assertEquals(0, claims)
        compose.onNodeWithTag(CROWN_POINT_NAVIGATE_TAG).performScrollTo().performClick()
        assertEquals(1, navigations)
    }

    @Test
    fun curatedAward_usesClippedServerPointsAndBalance_andRemovesClaimActions() {
        compose.setContent {
            KccTheme {
                CrownPointPopup(point, CrownHuntClaimStatus.Done(ClaimOutcome(CrownHuntClaimResult.AWARDED, 7, 207)),
                    true, {}, {}, {})
            }
        }
        compose.onNodeWithText(str(R.string.crownHunt_spawnResultAwardedPoints, 7)).performScrollTo().assertIsDisplayed()
        compose.onNodeWithText(str(R.string.crownHunt_kpValue, 207)).performScrollTo().assertIsDisplayed()
        compose.onNodeWithText(str(R.string.crownHunt_spawnResultAwardedPoints, 100)).assertDoesNotExist()
        compose.onNodeWithTag(CROWN_POINT_COLLECT_TAG).assertDoesNotExist()
        compose.onNodeWithTag(CROWN_POINT_NAVIGATE_TAG).assertDoesNotExist()
    }

    @Test
    fun duplicateCuratedClaim_neverReplaysReceipt_evenWhenPayloadHasNumbers() {
        compose.setContent {
            KccTheme {
                CrownPointPopup(point, CrownHuntClaimStatus.Done(ClaimOutcome(CrownHuntClaimResult.ALREADY_CLAIMED, 7, 207)),
                    true, {}, {}, {})
            }
        }
        compose.onNodeWithText(str(R.string.crownHunt_spawnResultAwardedPoints, 7)).assertDoesNotExist()
        compose.onNodeWithText(str(R.string.crownHunt_kpValue, 207)).assertDoesNotExist()
        compose.onNodeWithTag(CROWN_POINT_COLLECT_TAG).assertDoesNotExist()
    }

    @Test
    fun waitingInstruction_isReadableOutsideDisabledCollect_andUpdatesWithoutReopening() {
        val state = mutableStateOf<CrownCollectState>(CrownCollectState.Moving)
        val status = mutableStateOf<CrownClaimStatus>(CrownClaimStatus.Idle)
        compose.setContent {
            KccTheme {
                CrownSpawnPopup(CrownSpawn("test", 57.0, 12.0, CrownRarity.COMMON, 10, 75.0, null),
                    state.value, status.value, 10.0, {}, {}, {})
            }
        }
        val action = compose.onNodeWithTag(CROWN_SPAWN_COLLECT_TAG)
        val instruction = compose.onNodeWithTag(CROWN_SPAWN_STATUS_TAG)
        action.performScrollTo().assertIsNotEnabled().assert(hasText(str(R.string.crownHunt_spawnCollect)))
        instruction.assertIsEnabled().assertIsDisplayed()
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.LiveRegion, LiveRegionMode.Polite))
            .assert(hasText(str(R.string.crownHunt_spawnStopFirst)))
        compose.runOnIdle { state.value = CrownCollectState.Confirming(4) }
        instruction.assert(hasText(str(R.string.crownHunt_spawnConfirming)))
        compose.runOnIdle { state.value = CrownCollectState.Confirming(1) }
        instruction.assert(hasText(str(R.string.crownHunt_spawnConfirming))) // No per-second announcement.
        compose.runOnIdle { state.value = CrownCollectState.Ready }
        instruction.assert(hasText(str(R.string.crownHunt_spawnReadyToCollect)))
        action.assertIsEnabled()
        compose.runOnIdle { status.value = CrownClaimStatus.Collecting }
        instruction.assert(hasText(str(R.string.crownHunt_spawnCollecting)))
        action.assertIsNotEnabled().assert(hasText(str(R.string.crownHunt_spawnCollect)))
    }

    @Test
    fun staleSpawnClaim_keepsCollectDisabledUntilTheReadyPairUsesANewerFix() {
        val proofAtMillis = mutableStateOf(4_000L)
        var claims = 0
        compose.setContent {
            KccTheme {
                CrownSpawnPopup(
                    spawn = CrownSpawn("test", 57.0, 12.0, CrownRarity.COMMON, 10, 75.0, null),
                    state = CrownCollectState.Ready,
                    status = CrownClaimStatus.AwaitingNewerFix(4_000L),
                    distanceMeters = 35.0,
                    onCollect = { claims++ },
                    onNavigate = {},
                    onDismiss = {},
                    currentProofAtMillis = proofAtMillis.value,
                )
            }
        }
        val action = compose.onNodeWithTag(CROWN_SPAWN_COLLECT_TAG)
        val instruction = compose.onNodeWithTag(CROWN_SPAWN_STATUS_TAG)
        action.performScrollTo().assertIsNotEnabled().performClick()
        assertEquals(0, claims)
        instruction.assertIsDisplayed().assert(hasText(str(R.string.crownHunt_spawnNoPositionDetail)))
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.LiveRegion, LiveRegionMode.Polite))
        compose.runOnIdle { proofAtMillis.value = 8_000L }
        action.assertIsEnabled().performClick()
        assertEquals(1, claims)
        instruction.assert(hasText(str(R.string.crownHunt_spawnReadyToCollect)))
    }

    @Test
    fun activePerk_cannotBeActivatedAgain_afterMovingToDockedSheet() {
        val item = PerkDeployItem("shield", PerkKind.SHIELD, "Shield fixture", ownedCount = 2,
            activeUntilMillis = 90_000, activeTrapCount = 0, active = true, activatable = false)
        var calls = 0
        compose.setContent {
            KccTheme {
                PerkDeployPopup(PerkDeployMenuState.Loaded(listOf(item), false), PerkDeployStatus.Idle,
                    0, { calls++ }, {}, {})
            }
        }
        compose.onNodeWithTag(PERK_DEPLOY_POPUP_TAG).assertIsDisplayed()
        compose.onNodeWithTag(perkDeployActivateTag("shield")).performScrollTo().assertIsNotEnabled().performClick()
        assertEquals(0, calls)
    }
}
