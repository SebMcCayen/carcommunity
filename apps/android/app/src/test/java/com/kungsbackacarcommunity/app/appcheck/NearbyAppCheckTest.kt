package com.kungsbackacarcommunity.app.appcheck

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

class NearbyAppCheckTest {
    @Test
    fun `three simultaneous polls fail closed then recover with fresh requests`() = runTest {
        var now = 0L
        var checks = 0
        var reads = 0
        val gate = NearbyAppCheck({ now }) {
            checks++
            delay(10)
            if (checks == 1) error("sensitive provider detail")
        }
        val errors = List(3) {
            async { runCatching { gate.read { reads++ } }.exceptionOrNull() }
        }.awaitAll()
        val failure = errors.filterIsInstance<NearbyAttestationUnavailable>().single()
        assertNull(failure.cause)
        assertFalse(failure.message.orEmpty().contains("sensitive"))
        assertEquals(2, errors.count { it is NearbyAttestationDeferred })
        assertEquals(1, checks)
        assertEquals(0, reads)

        now = 10_000
        assertEquals("new request", gate.read { reads++; "new request" })
        assertEquals(1, reads)
        assertEquals(2, checks)
    }

    @Test
    fun `repeated provider failure backs off to one minute and success resets delay`() = runTest {
        var now = 0L
        var failed = true
        val gate = NearbyAppCheck({ now }) { if (failed) error("offline") }
        suspend fun attempt() = runCatching { gate.read { true } }.exceptionOrNull()
        for (wait in listOf(10_000, 20_000, 40_000, 60_000, 60_000)) {
            assertTrue(attempt() is NearbyAttestationUnavailable)
            now += wait - 1
            assertTrue(attempt() is NearbyAttestationDeferred)
            now++
        }
        failed = false
        assertNull(attempt())
        failed = true
        assertTrue(attempt() is NearbyAttestationUnavailable)
        now += 10_000
        assertTrue(attempt() is NearbyAttestationUnavailable)
    }

    @Test
    fun `timeout skips the callable and cancellation never enters backoff`() = runTest {
        var checks = 0
        val gate = NearbyAppCheck({ 0L }) {
            if (++checks == 1) throw CancellationException("screen closed")
            awaitCancellation()
        }
        val first = runCatching { gate.read { fail() } }
        assertTrue(first.exceptionOrNull() is CancellationException)
        val second = runCatching { gate.read { fail() } }
        assertTrue(second.exceptionOrNull() is NearbyAttestationUnavailable)
        assertEquals(2, checks)
    }

    @Test
    fun `callables overlap and propagate their own failures without retries`() = runTest {
        val gate = NearbyAppCheck({ 0L }) {}
        val started = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val first = async { gate.read { started.complete(Unit); release.await() } }
        started.await()
        var attempts = 0
        val denied = IllegalStateException("denied")
        val second = runCatching { gate.read { attempts++; throw denied } }
        assertSame(denied, second.exceptionOrNull())
        assertEquals(1, attempts)
        assertTrue(gate.read { true })
        release.complete(Unit)
        first.await()
    }
}
