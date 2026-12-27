package com.kungsbackacarcommunity.app.levels

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.google.firebase.FirebaseApp
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.functions.FirebaseFunctions
import com.kungsbackacarcommunity.app.memberprofile.MemberAvatarBadges
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.flowOf
import com.kungsbackacarcommunity.app.firebase.await
import java.time.LocalDate
import java.time.ZoneId

internal val LocalLevelProgress = compositionLocalOf<LevelProgress?> { null }

internal class FirebaseLevels private constructor(
    private val firestore: FirebaseFirestore,
    private val functions: FirebaseFunctions,
) {
    fun observe(uid: String) = callbackFlow {
        val registration = firestore.collection("levels").document(uid)
            .addSnapshotListener { snapshot, error ->
                // Keep the last known state during transient errors.
                if (error == null) trySend(LevelProgress.fromFields(snapshot?.data))
            }
        awaitClose { registration.remove() }
    }

    suspend fun recordDailyOpen(): Boolean {
        val result = functions.getHttpsCallable("levels-recordDailyOpen")
            .call(emptyMap<String, Any>()).await()
        return (result.data as? Map<*, *>)?.get("active") == true
    }

    companion object {
        fun create(context: Context): FirebaseLevels? {
            if (FirebaseApp.getApps(context).isEmpty()) return null
            return FirebaseLevels(FirebaseFirestore.getInstance(), FirebaseFunctions.getInstance("europe-west1"))
        }
    }
}

@Composable
internal fun rememberLevelProgress(uid: String): LevelProgress? {
    val context = LocalContext.current
    val repo = remember(context) { FirebaseLevels.create(context) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var lastRecorded by remember(uid) { mutableStateOf<LocalDate?>(null) }
    LaunchedEffect(repo, uid, lifecycle) {
        if (repo == null) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            val day = LocalDate.now(ZoneId.of("Europe/Stockholm"))
            if (day != lastRecorded && FirebaseAuth.getInstance().currentUser?.uid == uid) {
                try {
                    if (repo.recordDailyOpen()) lastRecorded = day
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    // Retry at the next foreground entry. The backend deduplicates
                    // retries and calls from other devices for the same day.
                }
            }
        }
    }
    return key(uid) {
        val progress by remember(repo) { repo?.observe(uid) ?: flowOf(null) }.collectAsState(initial = null)
        progress
    }
}

/** Only composed for visible, unblocked sender headers. Firestore shares duplicate listeners. */
@Composable
internal fun rememberSenderBadges(uid: String): MemberAvatarBadges? {
    val context = LocalContext.current
    val flow: Flow<MemberAvatarBadges?> = remember(context, uid) {
        if (uid.isBlank() || FirebaseApp.getApps(context).isEmpty()) {
            flowOf(null)
        } else {
            callbackFlow<MemberAvatarBadges?> {
                val registration = FirebaseFirestore.getInstance().collection("users").document(uid)
                    .addSnapshotListener { snapshot, error ->
                        trySend(if (error == null && snapshot?.exists() == true) {
                            MemberAvatarBadges.fromFields(snapshot.data)
                        } else {
                            null
                        })
                    }
                awaitClose { registration.remove() }
            }
        }
    }
    return key(uid) {
        val badges by flow.collectAsState(initial = null)
        badges
    }
}
