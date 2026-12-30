package com.kungsbackacarcommunity.app.appcheck

import android.os.SystemClock
import com.google.firebase.appcheck.FirebaseAppCheck
import com.kungsbackacarcommunity.app.firebase.awaitOrThrow
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Functions can send a placeholder when attestation fails. Ask the public SDK for
 * a usable token first. Firebase owns caching, expiry, refresh and header wiring.
 * Only the three nearby reads share this gate. Never queue a location for retry.
 */
internal val nearbyAppCheck = NearbyAppCheck(
    elapsedMillis = SystemClock::elapsedRealtime,
    attest = {
        FirebaseAppCheck.getInstance().getAppCheckToken(false)
            .awaitOrThrow { "App Check task did not complete successfully" }
    },
)

internal class NearbyAppCheck(
    private val elapsedMillis: () -> Long,
    private val attest: suspend () -> Unit,
) {
    private val mutex = Mutex()
    private var retryAt = 0L
    private var delayMillis = INITIAL_DELAY_MS

    suspend fun <T> read(fetch: suspend () -> T): T {
        mutex.withLock {
            if (elapsedMillis() < retryAt) throw NearbyAttestationDeferred()
            val ready = try {
                withTimeoutOrNull(TIMEOUT_MS) { attest() } != null
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // Do not forward provider diagnostics or token material to crash reporting.
                false
            }
            if (!ready) {
                retryAt = elapsedMillis() + delayMillis
                delayMillis = minOf(delayMillis * 2, MAX_DELAY_MS)
                throw NearbyAttestationUnavailable()
            }
            delayMillis = INITIAL_DELAY_MS
        }
        // Independent reads may overlap. Never replay a callable or reinterpret Auth errors.
        currentCoroutineContext().ensureActive()
        return fetch()
    }

    private companion object {
        const val TIMEOUT_MS = 10_000L
        const val INITIAL_DELAY_MS = 10_000L
        const val MAX_DELAY_MS = 60_000L
    }
}

internal class NearbyAttestationUnavailable : Exception("Nearby App Check unavailable")
internal class NearbyAttestationDeferred : Exception("Nearby App Check in backoff")
