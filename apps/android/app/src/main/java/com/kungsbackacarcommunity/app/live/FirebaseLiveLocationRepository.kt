package com.kungsbackacarcommunity.app.live

import android.content.Context
import com.google.firebase.FirebaseApp
import com.google.firebase.database.DataSnapshot
import com.google.firebase.database.DatabaseError
import com.google.firebase.database.FirebaseDatabase
import com.google.firebase.database.ValueEventListener
import com.google.firebase.functions.FirebaseFunctions
import com.google.firebase.functions.FirebaseFunctionsException
import com.kungsbackacarcommunity.app.appcheck.nearbyAppCheck
import com.kungsbackacarcommunity.app.firebase.awaitOrThrow
import com.kungsbackacarcommunity.app.garage.VehicleValidation
import com.kungsbackacarcommunity.app.navigation.LatLng
import java.time.Instant
import java.time.Year
import java.util.UUID
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.flow

/**
 * [LiveLocationRepository] backed by the live.* callables (europe-west1) and a
 * Realtime Database value listener on the caller's own session node (Phase 12
 * slice 5).
 *
 * Callable names are the grouped-export forms live-startSession /
 * live-updatePosition / live-stopSession / live-hideMeNow
 * (contracts/functions/functions.json). Tasks are bridged to coroutines with
 * the same isActive-guarded pattern as the other repositories — no
 * play-services-await dependency. Construction is guarded ([createIfAvailable]
 * returns null when Firebase is not configured).
 */
class FirebaseLiveLocationRepository private constructor(
    private val functions: FirebaseFunctions,
    private val database: FirebaseDatabase,
) : LiveLocationRepository {

    override suspend fun startSession(duration: LiveSessionDuration, vehicleId: String?) {
        val payload = buildMap {
            put("duration", duration.key)
            vehicleId?.takeIf { it.isNotBlank() }?.let { put("vehicleId", it) }
        }
        try {
            call(START_SESSION, payload + ("startRequestId" to UUID.randomUUID().toString()))
        } catch (error: FirebaseFunctionsException) {
            // The previous backend's strict schema rejects the new key before
            // any write. Keep older deployments usable during rollout.
            if (error.code != FirebaseFunctionsException.Code.INVALID_ARGUMENT) throw error
            call(START_SESSION, payload)
        }
    }

    override suspend fun updatePosition(coordinate: LiveCoordinate) {
        val coord =
            buildMap<String, Any> {
                put("latitude", coordinate.latitude)
                put("longitude", coordinate.longitude)
                put("recordedAt", coordinate.recordedAtIso)
                coordinate.accuracyMeters?.let { put("accuracyMeters", it) }
                coordinate.headingDegrees?.let { put("headingDegrees", it) }
                coordinate.speedMetersPerSecond?.let { put("speedMetersPerSecond", it) }
            }
        call(UPDATE_POSITION, mapOf("coordinate" to coord))
    }

    override suspend fun stopSession() {
        call(STOP_SESSION, mapOf("reason" to "user_stop"))
    }

    override suspend fun hideMeNow() {
        call(HIDE_ME_NOW, emptyMap())
    }

    override suspend fun listNearby(
        center: LatLng,
        radiusMeters: Double,
    ): List<NearbyLiveSession> {
        val result =
            nearbyAppCheck.read {
                functions.getHttpsCallable(LIST_NEARBY)
                    .call(
                        mapOf(
                            "latitude" to center.latitude,
                            "longitude" to center.longitude,
                            "radiusMeters" to radiusMeters,
                        ),
                    )
                    .awaitOrThrow { "$LIST_NEARBY failed without a cause" }
            }
        // Parsing is delegated so the SDK->model mapping stays unit-testable.
        return NearbyLiveParser.parse(result.data)
    }

    override fun observeOwnSession(uid: String): Flow<LiveSessionInfo?> = callbackFlow {
        val ref = database.getReference("liveLocation/$uid/session")
        val listener =
            object : ValueEventListener {
                override fun onDataChange(snapshot: DataSnapshot) {
                    trySend(snapshot.toSessionInfo())
                }

                override fun onCancelled(error: DatabaseError) {
                    // Read denied/interrupted: surface "no session" instead of
                    // hanging; a later successful read self-corrects.
                    trySend(null)
                }
            }
        ref.addValueEventListener(listener)
        awaitClose { ref.removeEventListener(listener) }
    }

    override fun observeLatest(uid: String): Flow<LiveMarker?> =
        recoverLatestMarkerFlow {
            callbackFlow {
                // Per-uid marker read only (liveLocation/{uid}/latest); never scans the
                // collection. Mirrors observeOwnSession's callbackFlow/ValueEventListener.
                val ref = database.getReference("liveLocation/$uid/latest")
                val listener =
                    object : ValueEventListener {
                        override fun onDataChange(snapshot: DataSnapshot) {
                            trySend(LatestMarkerObservation.Value(snapshot.toLiveMarker(uid)))
                        }

                        override fun onCancelled(error: DatabaseError) {
                            // Read denied (not an active, non-suspended member) or
                            // interrupted: emit null (no marker) rather than hanging.
                            // If the listener itself was cancelled, mark the end of this
                            // one-shot observation as retryable so the repository can
                            // attach a fresh RTDB observer for the same uid.
                            if (shouldRetryLatestObserve(error)) {
                                trySend(LatestMarkerObservation.Retry)
                            } else {
                                trySend(LatestMarkerObservation.Value(null))
                            }
                            close()
                        }
                    }
                ref.addValueEventListener(listener)
                awaitClose { ref.removeEventListener(listener) }
            }
        }

    private suspend fun call(name: String, data: Map<String, Any>) {
        functions.getHttpsCallable(name).call(data)
            .awaitOrThrow { "$name failed without a cause" }
    }

    companion object {
        private const val REGION = "europe-west1"
        private const val START_SESSION = "live-startSession"
        private const val UPDATE_POSITION = "live-updatePosition"
        private const val STOP_SESSION = "live-stopSession"
        private const val HIDE_ME_NOW = "live-hideMeNow"
        private const val LIST_NEARBY = "live-listNearby"

        fun createIfAvailable(context: Context): LiveLocationRepository? {
            if (FirebaseApp.getApps(context).isEmpty()) return null
            return FirebaseLiveLocationRepository(
                FirebaseFunctions.getInstance(REGION),
                FirebaseDatabase.getInstance(),
            )
        }
    }
}

internal sealed interface LatestMarkerObservation<out T> {
    data class Value<T>(val value: T) : LatestMarkerObservation<T>
    data object Retry : LatestMarkerObservation<Nothing>
}

private const val OBSERVE_LATEST_RETRY_MILLIS = 1_000L

internal fun <T> recoverLatestMarkerFlow(
    retryDelayMillis: Long = OBSERVE_LATEST_RETRY_MILLIS,
    observeOnce: () -> Flow<LatestMarkerObservation<T>>,
): Flow<T> =
    flow {
        while (currentCoroutineContext().isActive) {
            var shouldRetry = false
            observeOnce().collect { observation ->
                when (observation) {
                    is LatestMarkerObservation.Value -> emit(observation.value)
                    LatestMarkerObservation.Retry -> shouldRetry = true
                }
            }
            if (!shouldRetry || !currentCoroutineContext().isActive) break
            delay(retryDelayMillis)
        }
    }

internal fun shouldRetryLatestObserve(error: DatabaseError): Boolean =
    when (error.code) {
        DatabaseError.DISCONNECTED, DatabaseError.NETWORK_ERROR -> true
        DatabaseError.PERMISSION_DENIED -> false
        DatabaseError.OPERATION_FAILED -> {
            val detail =
                buildString {
                    append(error.message.lowercase())
                    append(' ')
                    append(error.details.lowercase())
                }
            listOf(
                "permission_denied",
                "permission denied",
                "permission-denied",
                "unauthorized",
                "unauthorised",
            ).none(detail::contains)
        }
        else -> false
    }

/**
 * Maps the RTDB `latest` node to the Firebase-free [LiveMarker], or null when
 * absent (not sharing) or missing a coordinate. Reads only the marker-complete
 * fields written by live.updatePosition (latitude/longitude/displayName), plus
 * `recordedAt` so viewers can judge staleness and `accuracyMeters` so they can
 * judge the fix itself.
 *
 * `accuracyMeters` is read as a [Double] rather than through a typed getter that
 * would assume a shape: `buildLatestNode` writes it as `null` when the publisher
 * sent none, and RTDB stores a whole number as a Long — `getValue(Double::class)`
 * handles both numeric encodings and yields null for the absent case, which the
 * quality rules treat as UNKNOWN rather than as poor.
 */
private fun DataSnapshot.toLiveMarker(uid: String): LiveMarker? {
    if (!exists()) return null
    val latitude = child("latitude").getValue(Double::class.java) ?: return null
    val longitude = child("longitude").getValue(Double::class.java) ?: return null
    val displayName = child("displayName").getValue(String::class.java)
    return LiveMarker(
        uid = uid,
        latitude = latitude,
        longitude = longitude,
        displayName = displayName,
        mainCar = child("mainCar").toLiveMainCar(),
        recordedAtIso = child("recordedAt").getValue(String::class.java),
        accuracyMeters = child("accuracyMeters").getValue(Double::class.java),
        headingDegrees = child("headingDegrees").getValue(Double::class.java)?.takeIf { it.isFinite() && it in 0.0..360.0 },
        speedMetersPerSecond = child("speedMetersPerSecond").getValue(Double::class.java)?.takeIf { it.isFinite() && it >= 0.0 },
    )
}

/**
 * Maps the RTDB `mainCar` child (written by live.startSession's denormalization)
 * to [LiveMainCar], or null when absent or missing a required display field.
 * modelYear is read as a [Long] (RTDB stores integers as Long) and narrowed.
 */
private fun DataSnapshot.toLiveMainCar(): LiveMainCar? {
    if (!exists()) return null
    val make = child("make").getValue(String::class.java) ?: return null
    val model = child("model").getValue(String::class.java) ?: return null
    // Guard the Long before narrowing: a bare toInt() silently overflows on
    // malformed data (a client writing a huge/negative value would surface a
    // wrong year). Only accept plausible model years (same bounds the garage
    // form enforces); anything outside drops the whole main car rather than
    // render a bogus year.
    val modelYear =
        child("modelYear").getValue(Long::class.java)?.let { raw ->
            val minYear = VehicleValidation.MIN_MODEL_YEAR.toLong()
            val maxYear = VehicleValidation.maxModelYear(Year.now().value).toLong()
            if (raw in minYear..maxYear) raw.toInt() else null
        } ?: return null
    val imagePath = child("imagePath").getValue(String::class.java)
    return LiveMainCar(make = make, model = model, modelYear = modelYear, imagePath = imagePath)
}

/** Maps the RTDB session node to the Firebase-free [LiveSessionInfo]. */
internal fun DataSnapshot.toSessionInfo(): LiveSessionInfo? {
    if (!exists()) return null
    val status = LiveSessionStatus.fromWire(child("status").getValue(String::class.java)) ?: return null
    val sessionId = child("id").getValue(String::class.java) ?: return null
    val duration = LiveSessionDuration.fromKey(child("duration").getValue(String::class.java))
    val expiresAtMillis =
        child("expiresAt").getValue(String::class.java)?.let { iso ->
            try {
                Instant.parse(iso).toEpochMilli()
            } catch (parse: Exception) {
                null
            }
        }
    // Absent on a manually-started solo session (the field is only written by the
    // convoy auto-start producer), so a missing/false child means "not a convoy
    // session". Read as a boxed Boolean and default to false.
    val convoyAutoStarted =
        child("convoyAutoStarted").getValue(Boolean::class.java) == true
    // The car denormalized onto the session node at start (same projection the
    // marker carries), so the drive recording can stamp its photo onto the saved
    // drive. Absent → null (no car).
    val mainCar = child("mainCar").toLiveMainCar()
    // The garage-vehicle id being driven (denormalized alongside mainCar), so the
    // saved drive links back to the exact vehicle. Absent → null.
    val vehicleId = child("vehicleId").getValue(String::class.java)
    return LiveSessionInfo(
        sessionId,
        status,
        duration,
        expiresAtMillis,
        convoyAutoStarted,
        mainCar,
        vehicleId,
        convoyId = child("convoyId").getValue(String::class.java)?.takeIf { it.isNotBlank() },
        discoveryRefreshedAtMillis = child("discoveryRefreshedAt").getValue(String::class.java)?.let {
            try {
                Instant.parse(it).toEpochMilli()
            } catch (_: Exception) {
                null
            }
        },
    )
}
