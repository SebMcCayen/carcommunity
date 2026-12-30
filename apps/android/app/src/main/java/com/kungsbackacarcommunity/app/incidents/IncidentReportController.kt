package com.kungsbackacarcommunity.app.incidents

import android.content.Context
import com.kungsbackacarcommunity.app.navigation.CurrentLocation
import com.kungsbackacarcommunity.app.navigation.LatLng
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.withTimeoutOrNull

/** Outcome of a report attempt, so the UI can show the right feedback. */
sealed interface ReportOutcome {
    /** The incident was reported at [location]. */
    data class Success(val location: LatLng) : ReportOutcome

    /** No device location was available (permission off / no fix). */
    data object NoLocation : ReportOutcome

    /** The backend call failed. */
    data class Failed(val cause: Throwable) : ReportOutcome
}

/** Outcome of a "still there?" confirmation, so the UI can show the right feedback. */
sealed interface ConfirmOutcome {
    /**
     * The confirmation landed. [alreadyConfirmed] is true when this caller had
     * confirmed before (an idempotent repeat, count unchanged) — the UI says
     * "already confirmed" rather than "thanks". [confirmationCount] is the total
     * after this call, for the updated marker/sheet.
     */
    data class Success(val confirmationCount: Int, val alreadyConfirmed: Boolean) : ConfirmOutcome

    /**
     * The backend rejected it or the call failed — e.g. the reporter tried to
     * confirm their own report, or the incident already expired. The sheet keeps
     * showing so the user can retry.
     */
    data class Failed(val cause: Throwable) : ConfirmOutcome
}

/**
 * Outcome of an "it's gone" vote ([IncidentReportController.reportCleared]).
 *
 * The rejections are modelled separately from [Failed] on purpose. "You need to
 * be closer" and "this one comes from Trafikverket" are things the user can act
 * on; showing them the same "couldn't do that, try again" as a network blip would
 * leave someone standing in the wrong place tapping forever.
 */
sealed interface ClearOutcome {
    /**
     * The vote landed. [removed] is true when it took the incident off the map —
     * either the net threshold was reached, or the caller is the original
     * reporter (or an admin), who need no corroboration to clear their own
     * report. [alreadyVoted] is true for an idempotent repeat.
     */
    data class Success(
        val clearedCount: Int,
        val confirmationCount: Int,
        val reportedCleared: Boolean,
        val removed: Boolean,
        val alreadyVoted: Boolean,
    ) : ClearOutcome

    /** No usable device fix, so NOTHING was sent — a vote needs a position. */
    data object NoLocation : ClearOutcome

    /** The backend declined, with a reason worth explaining to the user. */
    data class Rejected(val rejection: IncidentClearRejection) : ClearOutcome

    /** Anything else — a network failure, an unrecognised backend error. */
    data class Failed(val cause: Throwable) : ClearOutcome
}

/**
 * The small, reusable incidents API surfaced to the map shell AND the sibling
 * turn-by-turn navigation PR: report an incident at the user's current
 * location, and keep a live list of nearby incidents to draw on the map.
 *
 * Deliberately UI-framework-light: it exposes a [nearbyIncidents] StateFlow and
 * two suspend entry points. The navigation feature can hold the same controller
 * instance and call [report] from its own "report" button without depending on
 * the shell.
 *
 * The location source is injected ([locationProvider]) so the controller is
 * JVM-unit-testable with a fake provider + fake repository; on device the
 * factory wires it to the fused-location one-shot ([CurrentLocation]).
 */
class IncidentReportController(
    private val repository: IncidentRepository,
    private val locationProvider: suspend () -> LatLng?,
) {
    private var revision = 0L

    suspend fun listenForChanges(onChange: () -> Unit) {
        repository.changes().conflate().collect {
            onChange()
            // Immediate leading edge. Conflate bursts to one trailing refresh.
            delay(2_000)
        }
    }

    private val nearbyFlow = MutableStateFlow<List<Incident>>(emptyList())

    /** Active incidents near the last refreshed centre, for the map layer. */
    val nearbyIncidents: StateFlow<List<Incident>> = nearbyFlow.asStateFlow()

    /**
     * Reports an incident of [type] at the caller's CURRENT location. Returns
     * [ReportOutcome.NoLocation] when no fix is available (nothing is sent).
     *
     * A [ReportOutcome.Success] means the reporter's own marker is IN
     * [nearbyIncidents] — the promise the success message makes ("your report is
     * on the map") is kept by this method, not delegated. The created incident
     * comes back from the write itself and is added here; the follow-up [refresh]
     * is only to pick up anything else that has appeared nearby, and is
     * best-effort by design.
     *
     * That ordering is the whole point. This used to report Success on the
     * strength of the write and leave the pin to [refresh] — a SECOND round-trip
     * (`listNearby`, which unlike the write needs a composite index and an extra
     * read permission) whose failures [refresh] deliberately swallows. Every way
     * that call could fail produced the same silent result: "your report is on
     * the map", and no marker.
     */
    suspend fun report(type: IncidentType, note: String? = null): ReportOutcome {
        // Rethrow cancellation so structured concurrency is honoured; only a real
        // location failure (permission off / no fix) degrades to NoLocation.
        val here =
            try {
                locationProvider()
            } catch (cancellation: CancellationException) {
                throw cancellation
            } catch (_: Throwable) {
                null
            } ?: return ReportOutcome.NoLocation
        return submit(type, here, note)
    }

    /**
     * Reports an incident of [type] at an EXPLICIT [location] the user placed on
     * the map picker, rather than the device's current fix. This is the "pick on
     * map" half of the report flow; [report] remains the quick "at my current
     * location" default.
     *
     * The coordinate is validated here ([isValidReportCoordinate]) before any
     * write, so a picker that yields a non-finite/out-of-range centre (no
     * style/camera yet) degrades to [ReportOutcome.NoLocation] — the same "no
     * usable location" feedback as a missing GPS fix — instead of a wasted
     * round-trip the callable would reject with `invalid-argument`. On a valid
     * coordinate the marker/refresh semantics are identical to [report].
     */
    suspend fun reportAt(type: IncidentType, location: LatLng, note: String? = null): ReportOutcome {
        if (!isValidReportCoordinate(location)) return ReportOutcome.NoLocation
        return submit(type, location, note)
    }

    /**
     * The shared write path behind both [report] (current location) and
     * [reportAt] (a picked location): publish the report at [here] immediately,
     * then keep the marker through the nearby sweep (see [report]'s
     * KDoc for why the ordering matters). Cancellation propagates; any other
     * failure becomes [ReportOutcome.Failed].
     */
    private suspend fun submit(type: IncidentType, here: LatLng, note: String?): ReportOutcome {
        return try {
            val reported = repository.report(type, here, note)
            revision++
            add(reported)
            // Best-effort sweep for everything else nearby. refresh() handles its
            // own non-cancellation failures internally, so a failed refresh never
            // fails the report; cancellation still propagates.
            fetchNearby(here, IncidentRepository.DEFAULT_RADIUS_METERS, reported)
            ReportOutcome.Success(here)
        } catch (cancellation: CancellationException) {
            throw cancellation
        } catch (error: Throwable) {
            ReportOutcome.Failed(error)
        }
    }

    /**
     * Removes the caller's own report [incidentId] and drops it from
     * [nearbyIncidents]. Returns true when the backend accepted the removal.
     *
     * The local drop happens only AFTER the call succeeds, so a rejected removal
     * (the backend refuses anything that is not your own user-sourced report)
     * leaves the marker on the map rather than hiding an incident that is still
     * live for everyone else. Cancellation propagates; any other failure returns
     * false for the caller to surface.
     */
    suspend fun remove(incidentId: String): Boolean {
        return try {
            repository.remove(incidentId)
            revision++
            nearbyFlow.value = nearbyFlow.value.filterNot { it.id == incidentId }
            true
        } catch (cancellation: CancellationException) {
            throw cancellation
        } catch (_: Throwable) {
            false
        }
    }

    /**
     * Confirms SOMEONE ELSE'S report [incidentId] is still there and reflects the
     * new confirmation count on [nearbyIncidents], so an open sheet/marker updates
     * without a refetch.
     *
     * OPTIMISTIC, so the tap feels instant: the shared count is bumped the moment
     * this is called — before the callable round-trip — and only THEN reconciled to
     * the authoritative numbers from the response (the reconcile also carries the
     * clear-vote switch that un-fades a re-corroborated marker, and settles an
     * idempotent repeat that did not actually move the count back to the real
     * value). A rejected confirmation (the reporter cannot confirm their own report;
     * an expired or imported incident cannot be confirmed) ROLLS THE OPTIMISTIC BUMP
     * BACK, so a call the server refused never leaves a phantom confirmation on the
     * map. Cancellation propagates (after rolling back); any other failure returns
     * [ConfirmOutcome.Failed].
     */
    suspend fun confirm(incidentId: String): ConfirmOutcome {
        // Only roll back a bump we actually applied: if the incident is not on the
        // layer, the optimistic patch below is a no-op and so must the rollback be.
        val applied = nearbyFlow.value.any { it.id == incidentId }
        // Optimistic: move the tally now, ahead of the round-trip.
        patchNearby(incidentId) { incident ->
            incident.copy(confirmationCount = incident.confirmationCount + 1)
        }
        return try {
            val result = repository.confirm(incidentId)
            revision++
            // Reconcile to the AUTHORITATIVE counts, overwriting the optimistic
            // guess. The clear-vote fields move too: a confirmation can SWITCH the
            // caller's earlier "it's gone" vote, which un-fades the marker. Patching
            // only the confirmation count would leave a re-corroborated hazard drawn
            // as questioned until the next poll — the wrong way round to be stale.
            patchNearby(incidentId) { incident ->
                incident.copy(
                    confirmationCount = result.confirmationCount,
                    clearedCount = result.clearedCount,
                    reportedCleared = result.reportedCleared,
                )
            }
            ConfirmOutcome.Success(
                confirmationCount = result.confirmationCount,
                alreadyConfirmed = result.alreadyConfirmed,
            )
        } catch (cancellation: CancellationException) {
            if (applied) undoOptimisticConfirm(incidentId)
            throw cancellation
        } catch (error: Throwable) {
            if (applied) undoOptimisticConfirm(incidentId)
            ConfirmOutcome.Failed(error)
        }
    }

    /**
     * Votes that [incidentId] is GONE, from a position supplied by [fixProvider],
     * and reflects the new counts on [nearbyIncidents].
     *
     * The fix is REQUIRED and is not optional politeness: the backend refuses a
     * vote from outside a geofence around the incident, because what makes "it's
     * gone" worth acting on is that the voter just looked at the spot. No fix ⇒
     * [ClearOutcome.NoLocation] and NOTHING is sent — there is no useful request
     * to make without one.
     *
     * OPTIMISTIC, so the tap feels instant: the marker is faded and its clear tally
     * bumped the MOMENT the vote is cast — BEFORE we even wait on [fixProvider] (a
     * fresh high-accuracy fix that can take a second or two) let alone the round-trip
     * — so the reaction is felt now instead of after GPS plus the callable. The
     * optimistic change is a FADE ONLY, never a removal: a single vote weakens a
     * marker below threshold, it does not delete it (the backend owns that decision),
     * and drawing it as gone would be a lie the reconcile might have to take back.
     *
     * The list is then reconciled to the outcome exactly:
     *  - `removed` ⇒ the marker is dropped, because it is off everyone's map;
     *  - otherwise the counts and the fade flag are taken FROM THE RESPONSE, not
     *    inferred, overwriting the optimistic guess. The threshold and tie-breaking
     *    rules live on the backend, and a second copy of them here would be one more
     *    place for them to drift — with "live hazard drawn as stale" as the failure
     *    mode.
     *
     * No fix, a rejection, or a failure ROLLS THE OPTIMISTIC FADE BACK, so a vote
     * that did not count never dims a marker that is still live for everyone else.
     */
    suspend fun reportCleared(
        incidentId: String,
        fixProvider: suspend () -> IncidentClearFix?,
    ): ClearOutcome {
        // Capture the marker's pre-fade state so any bail-out can reverse EXACTLY
        // the optimistic delta (see undoOptimisticClear). `before` null ⇒ the
        // incident is not on the layer, so the patch below is a no-op and so is any
        // rollback.
        val before = nearbyFlow.value.firstOrNull { it.id == incidentId }
        val wasReportedCleared = before?.reportedCleared ?: false
        // Optimistic fade FIRST — ahead of both the GPS fix and the round-trip.
        patchNearby(incidentId) { incident ->
            incident.copy(
                clearedCount = incident.clearedCount + 1,
                reportedCleared = true,
            )
        }

        val fix =
            try {
                fixProvider()
            } catch (cancellation: CancellationException) {
                if (before != null) undoOptimisticClear(incidentId, wasReportedCleared)
                throw cancellation
            } catch (_: Throwable) {
                null
            }
        if (fix == null) {
            // Nothing is sent without a position, so the optimistic fade is undone.
            if (before != null) undoOptimisticClear(incidentId, wasReportedCleared)
            return ClearOutcome.NoLocation
        }

        return try {
            val result = repository.reportCleared(incidentId, fix)
            revision++
            nearbyFlow.value =
                if (result.removed) {
                    nearbyFlow.value.filterNot { it.id == incidentId }
                } else {
                    nearbyFlow.value.map { incident ->
                        if (incident.id == incidentId) {
                            incident.copy(
                                clearedCount = result.clearedCount,
                                confirmationCount = result.confirmationCount,
                                reportedCleared = result.reportedCleared,
                            )
                        } else {
                            incident
                        }
                    }
                }
            ClearOutcome.Success(
                clearedCount = result.clearedCount,
                confirmationCount = result.confirmationCount,
                reportedCleared = result.reportedCleared,
                removed = result.removed,
                alreadyVoted = result.alreadyVoted,
            )
        } catch (cancellation: CancellationException) {
            if (before != null) undoOptimisticClear(incidentId, wasReportedCleared)
            throw cancellation
        } catch (rejected: IncidentClearRejectedException) {
            if (before != null) undoOptimisticClear(incidentId, wasReportedCleared)
            ClearOutcome.Rejected(rejected.rejection)
        } catch (error: Throwable) {
            if (before != null) undoOptimisticClear(incidentId, wasReportedCleared)
            ClearOutcome.Failed(error)
        }
    }

    /**
     * Adds (or replaces, by id) a single incident in [nearbyIncidents]. Keyed on
     * id so a later fetch that also returns it cannot double it up.
     */
    private fun add(incident: Incident) {
        nearbyFlow.value =
            nearbyFlow.value.filterNot { it.id == incident.id } + incident
    }

    /**
     * Applies [transform] to the single incident [incidentId] in place on the
     * shared layer, keyed by id and leaving every other marker untouched. A no-op
     * when the id is not present. Used for the optimistic patch AND the reconcile
     * on [confirm]/[reportCleared], so both are safe against a concurrent poll that
     * has replaced the list around them.
     */
    private fun patchNearby(incidentId: String, transform: (Incident) -> Incident) {
        nearbyFlow.value =
            nearbyFlow.value.map { if (it.id == incidentId) transform(it) else it }
    }

    /**
     * Reverses the optimistic +1 [confirm] applied, keyed by id and SURGICALLY: it
     * subtracts one from the count on the CURRENT marker rather than restoring a
     * pre-vote snapshot, so a refresh that landed during the in-flight window (a
     * resolving `createdAt`, an edited note, another member's confirmation) is not
     * clobbered by the rollback. A no-op when a concurrent poll has already dropped
     * the incident — the poll is authoritative and re-adding it would be a stale
     * write. Floored at zero so a racing reconcile can never drive the count
     * negative; the next poll reconciles the exact number regardless.
     */
    private fun undoOptimisticConfirm(incidentId: String) {
        patchNearby(incidentId) { current ->
            current.copy(confirmationCount = (current.confirmationCount - 1).coerceAtLeast(0))
        }
    }

    /**
     * Reverses the optimistic clear vote [reportCleared] applied, keyed by id and
     * SURGICALLY: it subtracts one from the clear tally on the CURRENT marker and
     * restores the fade flag to [previousReportedCleared] — its value BEFORE the
     * optimistic fade, NOT a blind un-fade, since the marker may already have been
     * faded by an earlier vote. Reversing only the delta (rather than restoring a
     * whole snapshot) keeps any field a concurrent poll refreshed in the in-flight
     * window intact. A no-op when a concurrent poll has already dropped the incident.
     * Floored at zero for the same reason as [undoOptimisticConfirm].
     */
    private fun undoOptimisticClear(incidentId: String, previousReportedCleared: Boolean) {
        patchNearby(incidentId) { current ->
            current.copy(
                clearedCount = (current.clearedCount - 1).coerceAtLeast(0),
                reportedCleared = previousReportedCleared,
            )
        }
    }

    /**
     * Refreshes [nearbyIncidents] around [center]. Failures leave the previous
     * list intact (the map keeps showing the last-known incidents) rather than
     * clearing it.
     */
    suspend fun refresh(center: LatLng, radiusMeters: Double = IncidentRepository.DEFAULT_RADIUS_METERS) {
        fetchNearby(center, radiusMeters, null)
    }

    private suspend fun fetchNearby(center: LatLng, radiusMeters: Double, reported: Incident?) {
        val request = ++revision
        val fetched =
            try {
                repository.listNearby(center, radiusMeters)
            } catch (cancellation: CancellationException) {
                // Propagate cancellation instead of silently keeping the old list.
                throw cancellation
            } catch (_: Throwable) {
                // Any real fetch failure leaves the previous list intact.
                return
            }
        if (request != revision) return
        nearbyFlow.value = if (reported != null && fetched.none { it.id == reported.id }) {
            fetched + reported
        } else fetched
    }

    /**
     * Convenience for the shell/nav: refresh [nearbyIncidents] around the user's
     * CURRENT location. A no-op when no fix is available (the map keeps the last
     * markers). The nav feature can call this on a cadence as the route moves.
     *
     * Returns `true` when a location fix was available and a refresh was
     * performed, `false` when no fix was available (nothing fetched). Callers
     * that retry a cold-open refresh use this to retry only until a fix arrives,
     * rather than looping on a legitimately empty result.
     */
    suspend fun refreshAroundCurrent(
        radiusMeters: Double = IncidentRepository.DEFAULT_RADIUS_METERS
    ): Boolean = refreshAround(radiusMeters, locationProvider)

    /**
     * Refreshes [nearbyIncidents] around whatever [centerProvider] yields.
     * Returns `true` when a centre was available and a refresh was performed,
     * `false` (a no-op) when the provider yielded null. Cancellation from the
     * provider propagates; any other provider failure degrades to `false`.
     *
     * This is the generalisation behind both [refreshAroundCurrent] (centre =
     * the GPS fix) and the map's live poll (centre = the map camera). Keeping
     * the centre a provider is what lets the layer query around the VISIBLE map
     * area rather than being hostage to a GPS fix that may never arrive — see
     * [pollNearby].
     */
    private suspend fun refreshAround(
        radiusMeters: Double,
        centerProvider: suspend () -> LatLng?,
    ): Boolean {
        val center =
            try {
                centerProvider()
            } catch (cancellation: CancellationException) {
                throw cancellation
            } catch (_: Throwable) {
                null
            } ?: return false
        refresh(center, radiusMeters)
        return true
    }

    /**
     * Keeps [nearbyIncidents] LIVE by refreshing around a provided centre on a
     * cadence — the map camera centre in the app wiring, falling back to the
     * user's current GPS location — until the coroutine is cancelled (the caller
     * scopes it to the Map tab being shown and the layer enabled).
     *
     * This is the fix for "an incident someone else reports isn't visible to
     * me". The incident layer is a SHARED, Waze-style map layer: the reporter's
     * own pin is added optimistically from the write's response, but every OTHER
     * user only ever learns of a report through [IncidentRepository.listNearby]
     * (reached here via [refresh] / [refreshAround]). A single fetch on
     * tab-entry left those users looking at a stale layer — a report made while
     * they were already on the map never appeared until they left and came back.
     * Polling closes that gap.
     *
     * ## Centre = the VISIBLE map, not only a GPS fix
     *
     * [centerProvider] supplies the point each pass queries around. It defaults
     * to [locationProvider] (the GPS fix), but the map wires it to the CAMERA
     * CENTRE. That distinction is the fix for "I see no incidents at all": the
     * layer used to poll ONLY around a GPS fix, so a session that never got one
     * — location permission denied, indoors, an emulator, or simply the first
     * seconds after launch — issued NO `listNearby` at all and the layer stayed
     * blank, even though the shared incidents (including the Trafikverket
     * imports) exist in the DB around the area on screen. The map opens on a
     * fixed default camera and pans/follows the user from there, so its centre
     * is ALWAYS available; querying around it means the layer populates for the
     * area the user is actually looking at, GPS or not.
     *
     * Two phases:
     *  1. Cold-open acquisition — the centre can be momentarily null right after
     *     launch (the camera's first change event, or the fused last-known fix,
     *     has not landed yet), so the first few passes retry on a short
     *     [initialRetryMs] backoff until one is available (refreshAround returns
     *     true → a refresh ran), so the layer populates ASAP.
     *  2. Steady state — refresh every [pollIntervalMs] so newly-reported
     *     incidents from other users keep appearing AND the query follows the
     *     camera as the user pans to a new area. A pass with no centre is a
     *     harmless no-op that the next tick retries.
     *
     * Every pass is best-effort: [refreshAround] no-ops without a centre and
     * [refresh] swallows fetch failures, keeping the last-known markers — so a
     * transient outage never blanks the map. Cancellation propagates.
     *
     * The delay inputs MUST be strictly positive: a zero/negative [pollIntervalMs]
     * turns phase 2 into a `delay(0)` busy loop that hammers the callable and
     * drains the battery, and a non-positive [initialRetryMs] does the same to
     * the cold-open retry. Misuse fails fast rather than shipping a hot loop.
     *
     * ## Radius follows the viewport
     *
     * [radiusProvider] supplies the query radius each pass, so the layer asks for
     * exactly the visible area rather than a fixed 15 km. The map wires it to the
     * camera's visible radius ([MapSurface.visibleRadiusMeters]); it defaults to
     * [IncidentRepository.DEFAULT_RADIUS_METERS] for the GPS-only fallback. A null
     * or absurd value degrades to the default and is clamped to the server's
     * bounds ([ViewportRadius.MIN_RADIUS_METERS]..[ViewportRadius.MAX_RADIUS_METERS]),
     * so nothing insane reaches the callable even though the server clamps too.
     *
     * ## Camera-idle re-query, coalesced with the keep-alive
     *
     * [requeryTicks] is an optional channel the map pulses shortly after the
     * camera settles from a MEANINGFUL pan/zoom (the shell debounces and gates
     * this — see `CameraRequeryDecision`). Phase 2 waits for EITHER the next tick
     * OR [pollIntervalMs], whichever comes first, then refreshes — so a settle
     * re-queries promptly instead of waiting out the keep-alive, and, crucially,
     * the wait RESTARTS after every refresh whatever triggered it: an idle refresh
     * and the scheduled keep-alive can never fire back-to-back. A conflated
     * channel is expected, so a pulse sent while a refresh is in flight is not
     * lost. With no channel the loop is the plain keep-alive it always was.
     *
     * If the caller CLOSES [requeryTicks] (a normal lifecycle teardown), the wait
     * returns a closed result and the loop ends cleanly — exactly once, never a
     * throw that cancels the coroutine and never a tight spin on the closed channel.
     */
    suspend fun pollNearby(
        radiusProvider: suspend () -> Double? = { IncidentRepository.DEFAULT_RADIUS_METERS },
        pollIntervalMs: Long = DEFAULT_POLL_INTERVAL_MS,
        initialRetryMs: Long = DEFAULT_INITIAL_RETRY_MS,
        initialAttempts: Int = DEFAULT_INITIAL_ATTEMPTS,
        centerProvider: suspend () -> LatLng? = locationProvider,
        requeryTicks: ReceiveChannel<Unit>? = null,
    ) {
        require(pollIntervalMs > 0) { "pollIntervalMs must be > 0, was $pollIntervalMs" }
        require(initialRetryMs > 0) { "initialRetryMs must be > 0, was $initialRetryMs" }
        // Phase 1: acquire the first centre quickly so the layer is not blank for
        // the whole initial poll interval on a cold open.
        var acquired = false
        var attempt = 0
        while (attempt < initialAttempts && !acquired) {
            acquired = refreshAround(resolveRadius(radiusProvider), centerProvider)
            attempt += 1
            if (!acquired && attempt < initialAttempts) delay(initialRetryMs)
        }
        // Phase 2: keep the shared layer live for the lifetime of this coroutine.
        // Each pass waits for a camera-idle tick OR the keep-alive interval,
        // whichever lands first; either way the next wait starts fresh, coalescing
        // the two so they never double-fire.
        while (true) {
            if (requeryTicks == null) {
                delay(pollIntervalMs)
            } else {
                // A conflated channel holds the latest pulse, so one sent while the
                // previous refresh ran is delivered here rather than dropped.
                // receiveCatching (not receive) so a CLOSED channel — a normal
                // caller-side teardown — hands back a closed result instead of
                // throwing ClosedReceiveChannelException; we end the loop once on
                // it rather than crashing or busy-looping.
                val tick = withTimeoutOrNull(pollIntervalMs) { requeryTicks.receiveCatching() }
                if (tick?.isClosed == true) return
            }
            refreshAround(resolveRadius(radiusProvider), centerProvider)
        }
    }

    /**
     * Reads [radiusProvider], falling back to [IncidentRepository.DEFAULT_RADIUS_METERS]
     * on null, a non-finite value (NaN or ±Infinity — which [Double.coerceIn] would
     * pass straight through), or a non-cancellation failure, and clamps the finite
     * result to the server's accepted bounds so the callable never receives an
     * out-of-range or non-finite radius.
     */
    private suspend fun resolveRadius(radiusProvider: suspend () -> Double?): Double {
        val raw =
            try {
                radiusProvider()
            } catch (cancellation: CancellationException) {
                throw cancellation
            } catch (_: Throwable) {
                null
            }
        // coerceIn does NOT sanitise NaN/±Infinity, so screen out non-finite input
        // (and null) up front rather than letting it reach the callable.
        val finite =
            if (raw != null && raw.isFinite()) raw else IncidentRepository.DEFAULT_RADIUS_METERS
        return finite.coerceIn(ViewportRadius.MIN_RADIUS_METERS, ViewportRadius.MAX_RADIUS_METERS)
    }

    companion object {
        /**
         * Steady-state KEEP-ALIVE cadence for the live incident-layer poll. With
         * the camera now driving prompt re-queries on pan/zoom (see [pollNearby]'s
         * requeryTicks), this interval is what still matters for a STATIONARY user:
         * it is how fast another member's newly-reported incident surfaces while
         * the map sits still. Lowered from 30 s to 15 s to halve that latency; each
         * pass is still just a cheap last-known-location read plus one listNearby
         * callable, and a camera-idle refresh resets this timer so the two never
         * double-fire (incident TTLs are ≥ 1 h, so this is about surfacing NEW
         * reports, not expiry).
         */
        const val DEFAULT_POLL_INTERVAL_MS = 15_000L

        /**
         * Cold-open acquisition backoff + attempt budget: the fused last-known
         * location is frequently null for the first second or two after launch,
         * so retry a few times on a short delay before settling into the steady
         * cadence. Exhausting these is NOT fatal — phase 2 keeps trying — it just
         * bounds how eagerly we spin while waiting for the very first fix.
         */
        const val DEFAULT_INITIAL_RETRY_MS = 3_000L
        const val DEFAULT_INITIAL_ATTEMPTS = 5

        /**
         * Wires a controller to the Firebase repository + the fused one-shot
         * location source, or returns null when Firebase is not configured (so
         * the shell/nav simply omit the incident layer in CI/config-less builds).
         */
        fun createIfAvailable(context: Context): IncidentReportController? {
            val repository = FirebaseIncidentRepository.createIfAvailable(context) ?: return null
            val appContext = context.applicationContext
            return IncidentReportController(
                repository = repository,
                locationProvider = { CurrentLocation.lastKnown(appContext) },
            )
        }
    }
}
