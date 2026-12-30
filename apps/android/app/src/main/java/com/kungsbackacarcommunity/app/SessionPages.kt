package com.kungsbackacarcommunity.app

import androidx.compose.runtime.*
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.lazy.LazyListState
import com.kungsbackacarcommunity.app.clubs.*
import com.kungsbackacarcommunity.app.drives.*
import com.kungsbackacarcommunity.app.events.*
import com.kungsbackacarcommunity.app.friends.*
import com.kungsbackacarcommunity.app.leaderboard.*
import com.kungsbackacarcommunity.app.partners.*
import com.kungsbackacarcommunity.app.points.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlin.time.TimeSource

// One bounded slot per display surface. Never use a preview to authorize an action.
class Preview<T>(private val seconds: Int = 60) {
    private var value: T? = null
    private var saved = TimeSource.Monotonic.markNow()
    fun read(): T? = value?.takeIf { saved.elapsedNow().inWholeSeconds < seconds }
    fun replace(next: T?) {
        value = next
        saved = TimeSource.Monotonic.markNow()
    }
}

internal class SessionPages {
    val companies = Preview<CompaniesState>(300)
    val upcoming = Preview<EventsListState.Loaded>()
    val archive = Preview<EventsListState.Loaded>()
    val directory = Preview<ClubPage<Club>>(300)
    val ledger = Preview<PointsEntriesState>()
    val history = Preview<DriveHistoryListState.Loaded>(30)
    val historyScroll = LazyListState()
    var driveFilter = DriveFilterCriteria()
    var pointsFilter = PointsFilter.ALL
    val crown = Preview<com.kungsbackacarcommunity.app.crownhunt.CrownStatsUiState>()
    val boards = mutableMapOf<LeaderboardScope, Preview<LeaderboardUiState>>()
    var clubTab = 0
    var boardScope = LeaderboardBoard.DEFAULT_SCOPE
    var eventsTab = EventsListTab.UPCOMING
    var distance = DistanceBand.ALL
}

internal val LocalPages = staticCompositionLocalOf<SessionPages?> { null }

// The listener stops on exit. On re-entry Compose can synchronously render
// the last successful snapshot. An error clears it, including permission loss.
@Composable
internal fun <T> Flow<T>.pageState(slot: Preview<T>?, loading: T, usable: (T) -> Boolean): State<T> =
    key(this, slot) {
        produceState(slot?.read() ?: loading, this, slot) {
            collect { next ->
                if (next != loading) {
                    slot?.replace(next.takeIf(usable))
                    value = next
                }
            }
        }
    }

@Composable
internal fun <T> Flow<T>.immediate(initial: T): State<T> = key(this) {
    if (this is StateFlow<T>) collectAsState() else collectAsState(initial)
}

// Only the authenticated shell holds this wrapper. Underlying listeners are
// shared for simultaneous consumers and stop as soon as the last one leaves.
internal fun <T> Flow<T>.inSession(scope: CoroutineScope, loading: T, replayMillis: Long = 60_000) =
    stateIn(scope, SharingStarted.WhileSubscribed(replayExpirationMillis = replayMillis), loading)

// Keep successful graph data briefly, and never cache a failure. A mutation
// fences both in-flight work and its result, even if a consumer is cancelled.
internal class SessionFriends(private val source: FriendsRepository, private val scope: CoroutineScope) :
    FriendsRepository by source {
    private val last = Preview<FriendsResult.Loaded>(15)
    private var pending: Deferred<FriendsResult>? = null
    private var generation = 0L

    @Synchronized fun preview() = last.read()?.data

    @Synchronized fun invalidate() {
        generation++
        last.replace(null)
        pending = null
    }

    override suspend fun list(): FriendsResult {
        val (version, request) = synchronized(this) {
            last.read()?.let { return it }
            val task = pending ?: scope.async { source.list() }.also { pending = it }
            generation to task
        }
        try {
            val result = request.await()
            return synchronized(this) {
                if (version != generation) return FriendsResult.Failed(FriendActionError.Generic)
                if (request === pending) last.replace(result as? FriendsResult.Loaded)
                result
            }
        } finally {
            synchronized(this) {
                if (request.isCompleted && request === pending) pending = null
            }
        }
    }

    private suspend fun <T> changing(action: suspend () -> T): T {
        invalidate()
        return try { action() } finally { invalidate() }
    }
    override suspend fun sendRequestByNickname(nickname: String) = changing { source.sendRequestByNickname(nickname) }
    override suspend fun sendRequestToUid(toUid: String) = changing { source.sendRequestToUid(toUid) }
    override suspend fun respond(requestId: String, accept: Boolean) = changing { source.respond(requestId, accept) }
    override suspend fun cancelRequest(toUid: String) = changing { source.cancelRequest(toUid) }
    override suspend fun remove(friendUid: String) = changing { source.remove(friendUid) }
}

@Composable
internal fun PagePlaceholder(modifier: Modifier = Modifier) {
    val label = stringResource(R.string.auth_loading)
    val color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.10f)
    Column(
        modifier.fillMaxWidth().padding(16.dp).semantics { contentDescription = label },
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        for (fraction in listOf(.48f, 1f, .72f)) {
            Spacer(Modifier.fillMaxWidth(fraction).height(12.dp).background(color, RoundedCornerShape(6.dp)))
        }
    }
}
