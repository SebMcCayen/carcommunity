package com.kungsbackacarcommunity.app.levels

import com.kungsbackacarcommunity.app.profile.SupporterBadge
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

class LevelProgressTest {
    @Test
    fun `XP banked behind a milestone is shown without unlocking its frame`() {
        val progress = requireNotNull(LevelProgress.fromFields(mapOf("level" to 19L, "xp" to 1926L)))
        assertEquals(19, progress.level)
        assertEquals(20, progress.nextMilestone)
        assertEquals(150, progress.xpInStep)
        assertEquals(676, progress.bankedXp)
        assertEquals(0, progress.xpRemaining)
        assertEquals(levelFrameResource(10), levelFrameResource(progress.level))
    }

    @Test
    fun `full XP waits at level 49 until Legend is awarded`() {
        val waiting = requireNotNull(LevelProgress.fromFields(mapOf("level" to 49L, "xp" to 10400L)))
        val legend = requireNotNull(LevelProgress.fromFields(mapOf("level" to 50L, "xp" to 10400L)))
        assertEquals(49, waiting.level)
        assertEquals(450, waiting.xpInStep)
        assertEquals(0, waiting.xpRemaining)
        assertEquals(50, waiting.nextMilestone)
        assertEquals(50, legend.level)
        assertNull(legend.nextMilestone)
        assertNull(LevelProgress.fromFields(mapOf("level" to 50L, "xp" to 10399L)))
    }

    @Test
    fun `week display uses the Stockholm ISO week and rejects last week's rewards`() {
        assertEquals("2026-W53", stockholmWeekKey(LocalDate.parse("2027-01-03")))
        assertEquals("2027-W01", stockholmWeekKey(LocalDate.parse("2027-01-04")))
        assertEquals(120, requireNotNull(LevelProgress.fromFields(
            mapOf("level" to 9, "xp" to 190, "weekKey" to stockholmWeekKey(), "weekXp" to 120),
        )).weekXp)
        assertEquals(0, requireNotNull(LevelProgress.fromFields(
            mapOf("level" to 9, "xp" to 190, "weekKey" to "2000-W01", "weekXp" to 120),
        )).weekXp)
    }

    @Test
    fun `member shields respect visibility including supporter priority`() {
        val plus = SupporterBadge(eligible = true)
        val supporter = SupporterBadge(eligible = true, show = false)
        assertEquals(MemberShield.Plus, MemberShield.visible(SupporterBadge(), plus))
        assertEquals(MemberShield.Supporter, MemberShield.visible(supporter.copy(show = true), plus))
        assertNull(MemberShield.visible(supporter, plus))
        assertNull(MemberShield.visible(SupporterBadge(), plus.copy(show = false)))
    }

    @Test
    fun `migration summary can appear at level one and level ups use milestone durations`() {
        assertFalse(shouldCelebrate(0, 1, migrated = false))
        assertTrue(shouldCelebrate(0, 1, migrated = true))
        assertFalse(shouldCelebrate(1, 1, migrated = true))
        assertTrue(shouldCelebrate(9, 12, migrated = true))
        assertFalse(shouldCelebrate(12, 10, migrated = true))
        assertEquals(1000L, celebrationDuration(19, starting = false))
        assertEquals(2000L, celebrationDuration(20, starting = false))
        assertEquals(3000L, celebrationDuration(50, starting = false))
        assertEquals(3000L, celebrationDuration(1, starting = true))
    }
}
