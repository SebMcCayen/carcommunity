package com.kungsbackacarcommunity.app

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class SessionPagesTest {
    @Test
    fun previewsExpireAndCanBeRevoked() {
        val expired = Preview<String>(0)
        expired.replace("old")
        assertNull(expired.read())
        val page = Preview<String>()
        page.replace("visible")
        assertEquals("visible", page.read())
        page.replace(null)
        assertNull(page.read())
    }

    @Test
    fun oneListenerUntilLastConsumerLeavesThenBoundedReplay() = runTest {
        var active = 0
        val shared = flow {
            active++
            try {
                emit("visible")
                awaitCancellation()
            } finally { active-- }
        }.inSession(backgroundScope, "loading", replayMillis = 100)
        val first = backgroundScope.launch { shared.collect {} }
        val second = backgroundScope.launch { shared.collect {} }
        runCurrent()
        assertEquals(1, active)
        first.cancel()
        runCurrent()
        assertEquals(1, active)
        second.cancel()
        runCurrent()
        assertEquals(0, active)
        assertEquals("visible", shared.value)
        advanceTimeBy(101)
        assertEquals("loading", shared.value)
    }
}
