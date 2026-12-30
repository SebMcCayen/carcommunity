package com.kungsbackacarcommunity.app.events

import androidx.activity.compose.BackHandler
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import com.kungsbackacarcommunity.app.R
import com.kungsbackacarcommunity.app.crownhunt.CrownLocation
import com.kungsbackacarcommunity.app.design.LocalSnackbarHostState
import com.kungsbackacarcommunity.app.chat.ChatCoordinator
import com.kungsbackacarcommunity.app.chat.EventChat
import com.kungsbackacarcommunity.app.blocking.BlockedUsersState
import com.kungsbackacarcommunity.app.blocking.BlockingRepository
import com.kungsbackacarcommunity.app.chat.EventChatRepository
import com.kungsbackacarcommunity.app.chat.EventChatRoute
import com.kungsbackacarcommunity.app.diagnostics.ClientErrorReporter
import com.kungsbackacarcommunity.app.diagnostics.rememberClientErrorReporter
import com.kungsbackacarcommunity.app.dm.DmRepository
import com.kungsbackacarcommunity.app.friends.FriendsRepository
import com.kungsbackacarcommunity.app.navigation.ExternalNavigation
import com.kungsbackacarcommunity.app.profile.LiveProfileRepository
import com.kungsbackacarcommunity.app.groupdrive.GroupDrive
import com.kungsbackacarcommunity.app.groupdrive.GroupDriveCoordinator
import com.kungsbackacarcommunity.app.groupdrive.GroupDriveRepository
import com.kungsbackacarcommunity.app.groupdrive.GroupDriveRoute
import com.kungsbackacarcommunity.app.navigation.CurrentLocation
import com.kungsbackacarcommunity.app.navigation.LatLng
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/** Loading vs loaded (null = missing/unreadable) for a single event's teaser. */
private sealed interface EventLoad {
    data object Loading : EventLoad

    data class Loaded(val event: EventSummary?) : EventLoad
}

/**
 * Loading vs SETTLED (null = no detail doc / denied) for a single event's
 * member-gated detail. The distinction matters for the creator edit form: it
 * pre-fills description + precise address from the detail, so it must not open
 * (and thus must never submit a partial update built from blank, un-loaded
 * fields) until the detail read has actually settled — `null` alone can't tell
 * "not loaded yet" from "no detail". Mirrors [EventLoad].
 */
private sealed interface DetailLoad {
    data object Loading : DetailLoad

    data class Loaded(val detail: EventDetail?) : DetailLoad
}

/**
 * Events integration route (Phase 12 slices 9–10): owns the list ↔ detail ↔
 * chat selection and wires the repository flows into the stateless screens.
 * Kept out of AuthenticatedApp so that composable stays small; the screens
 * themselves are UI-tested directly.
 */
@Composable
fun EventsRoute(
    repository: EventsRepository,
    rsvpCoordinator: RsvpCoordinator?,
    uid: String,
    passesMemberGate: Boolean,
    // Full details and RSVP are free; identities require verified paid/admin access.
    canViewAttendees: Boolean = false,
    // Opens the subscription screen from the detail's upgrade prompt. Null leaves
    // the prompt informational (config-less build).
    onUpgrade: (() -> Unit)? = null,
    chatRepository: EventChatRepository?,
    chatCoordinator: ChatCoordinator?,
    chatEnabled: Boolean,
    groupDriveRepository: GroupDriveRepository?,
    groupDriveCoordinator: GroupDriveCoordinator?,
    onShowOnMap: ((List<String>) -> Unit)? = null,
    // A specific event to open on entry, carried by an event-reminder push tap
    // (the backend sends the event id as the deep link's entityId). Consumed
    // exactly once via [onInitialEventConsumed]; null on every normal entry,
    // where the list is the honest landing. Reuses the same list ↔ detail
    // selection the list rows drive — no second navigation path into detail.
    initialEventId: String? = null,
    onInitialEventConsumed: () -> Unit = {},
    onBack: () -> Unit,
    // Blocking-in-context: null-safe. When null, chat offers no block action
    // and does no blocked-author filtering (config-less builds pass unchanged).
    blockingRepository: BlockingRepository? = null,
    // Opens a member's read-only profile (the shell's MemberProfile route —
    // reused, not rebuilt). Two member-bearing surfaces share it: the event
    // chat's message authors, and the attendee list's rows. Null in a build
    // with no member-profile repository, which leaves both inert rather than
    // navigating into a route that could only render a permanent spinner.
    onViewProfile: ((String) -> Unit)? = null,
    // Auto-files a STRUCTURAL events-list failure (a missing composite index or
    // a rules gap) as a deduplicated public GitHub issue, so the class of bug
    // that made the Past tab dead-end announces itself if it ever recurs.
    // Null in a config-less build, which the `?.` is the whole handling for.
    errorReporter: ClientErrorReporter? = rememberClientErrorReporter(),
    // Backs the event detail's in-app Share button: the friend picker (from
    // friendsRepository) sends the chosen friend a DM carrying a tappable "Open
    // event" chip (via dmRepository). BOTH null (config-less build) hides Share.
    friendsRepository: FriendsRepository? = null,
    dmRepository: DmRepository? = null,
    // The app's OWN in-app navigate-to-point handoff ((latitude, longitude,
    // name) -> Unit): the same "Navigate here" preview a tapped map place or a
    // chat geo-link raises. Backs the event detail's Navigate button so it stays
    // INSIDE the app instead of firing the device's maps app. Non-null in the
    // real app (the shell always supplies moveMapToPoint); null in a config-less
    // build, where Navigate falls back to the external maps handoff.
    onNavigateToPoint: ((latitude: Double, longitude: Double, name: String?) -> Unit)? = null,
    // Resolves the event organiser's CURRENT display name from the creator uid
    // (a live users/{uid} read) for the detail page's "Organizer: …" line. The
    // EMPTY default (config-less build) simply resolves no name, hiding the line.
    liveProfileRepository: LiveProfileRepository = LiveProfileRepository.EMPTY,
) {
    val scope = rememberCoroutineScope()
    val pages = com.kungsbackacarcommunity.app.LocalPages.current
    var tapped by remember(uid) { mutableStateOf<EventSummary?>(null) }
    var selectedEventId by rememberSaveable { mutableStateOf<String?>(null) }
    var showChat by rememberSaveable { mutableStateOf(false) }
    var showGroupDrive by rememberSaveable { mutableStateOf(false) }
    var showCreate by rememberSaveable { mutableStateOf(false) }
    // Creator edit form (the shared CreateEventScreen in edit mode) for the
    // selected event. A detail-level state, declared here alongside showCreate so
    // the top-level BackHandler can dismiss it too.
    var showEdit by rememberSaveable { mutableStateOf(false) }
    // Upcoming vs past. Saveable so a rotation does not silently drop the user
    // back onto the upcoming tab while they are reading the archive.
    var listTab by rememberSaveable { mutableStateOf(pages?.eventsTab ?: EventsListTab.UPCOMING) }
    // Bumped by the "try again" affordance to re-subscribe the observe flows.
    var reloadKey by rememberSaveable { mutableStateOf(0) }
    // Selected distance band for the list filter. Saveable so a rotation keeps the
    // viewer's chosen radius instead of snapping back to "All".
    var distanceBand by rememberSaveable { mutableStateOf(pages?.distance ?: DistanceBand.ALL) }

    // Seed the detail view from a deep link (event-reminder push) exactly once,
    // then have the shell clear its pending id so the same tap can't re-open the
    // event after the user backs out to the list, and a later plain tab open
    // lands on the list. Keyed on the id: a second reminder for a DIFFERENT event
    // re-seeds; rotation (same id) does not, because the shell has already
    // cleared it back to null by then and selectedEventId is itself saveable.
    LaunchedEffect(initialEventId) {
        if (initialEventId != null) {
            selectedEventId = initialEventId
            onInitialEventConsumed()
        }
    }

    val selected = selectedEventId

    // Owns the create-event write status; built here (a thin wrapper over the
    // repository) so AuthenticatedApp does not have to thread another coordinator.
    val createCoordinator = remember(repository) { CreateEventCoordinator(repository) }
    // Owns the creator edit-event write status; a thin wrapper over the repository,
    // built alongside createCoordinator.
    val editCoordinator = remember(repository) { EditEventCoordinator(repository) }

    // System/gesture Back unwinds one internal level (edit/chat/group-drive ->
    // detail, detail -> list); at the list root it is disabled so the shell's
    // BackHandler returns to Home. Mirrors the in-screen Back buttons' reset.
    BackHandler(enabled = selected != null || showCreate) {
        when {
            showCreate -> {
                showCreate = false
                createCoordinator.reset()
            }
            showEdit -> {
                showEdit = false
                editCoordinator.reset()
            }
            showChat -> showChat = false
            showGroupDrive -> showGroupDrive = false
            else -> {
                selectedEventId = null
                rsvpCoordinator?.reset()
            }
        }
    }

    if (selected == null) {
        if (showCreate) {
            val createStatus by
                createCoordinator.status.collectAsState(initial = CreateEventStatusUi.Idle)

            // Return as soon as the server confirms creation. The snackbar uses
            // the route's scope so it survives removal of this form's effect
            // without delaying navigation until the message is dismissed.
            // A member's event is published on creation (post-moderated), so it
            // appears in the published-only list straight away — no draft wait.
            val snackbarHostState = LocalSnackbarHostState.current
            val createdMessage = stringResource(R.string.events_createSuccess)
            LaunchedEffect(createStatus, snackbarHostState, createdMessage) {
                if (createStatus is CreateEventStatusUi.Success) {
                    showCreate = false
                    createCoordinator.reset()
                    scope.launch { snackbarHostState?.showSnackbar(createdMessage) }
                }
            }

            // Resolve the create failure copy here so the shared form stays
            // agnostic to which coordinator drives it. A rate limit is not a fault
            // the member can retry away, so it names the real cap.
            val createErrorMessage =
                when (val current = createStatus) {
                    is CreateEventStatusUi.Failed ->
                        when (current.reason) {
                            CreateEventFailure.RATE_LIMITED ->
                                stringResource(
                                    R.string.events_createRateLimited,
                                    Events.MEMBER_EVENT_RATE_LIMIT_PER_DAY,
                                )
                            CreateEventFailure.UNKNOWN -> stringResource(R.string.events_createError)
                        }
                    else -> null
                }

            CreateEventScreen(
                saving = createStatus == CreateEventStatusUi.Saving,
                errorMessage = createErrorMessage,
                onSubmit = { input -> scope.launch { createCoordinator.submit(input) } },
                onCancel = {
                    showCreate = false
                    createCoordinator.reset()
                },
            )
            return
        }

        // One tab is subscribed at a time: `remember(listTab, ...)` tears the
        // previous listener down when the tab flips, so browsing the archive
        // does not leave the upcoming query attached (and vice versa).
        val rows =
            remember(repository, reloadKey, listTab) {
                when (listTab) {
                    EventsListTab.UPCOMING -> repository.observePublishedEvents()
                    EventsListTab.PAST -> repository.observePastEvents()
                }
            }
        val preview = if (listTab == EventsListTab.UPCOMING) pages?.upcoming else pages?.archive
        val latest by key(rows, preview) {
            val current = (rows as? kotlinx.coroutines.flow.StateFlow<EventsListState>)?.value
            produceState<EventsListState>(
                current?.takeUnless { it == EventsListState.Loading } ?: preview?.read() ?: EventsListState.Loading,
                rows,
            ) {
                rows.collect { next ->
                    if (next != EventsListState.Loading) {
                        if (!next.isTemporaryFailure()) preview?.replace(next as? EventsListState.Loaded)
                        value = next
                    }
                }
            }
        }
        val fallback = if (latest.isTemporaryFailure()) preview?.read() else null
        val listState = fallback ?: latest

        // Auto-file a STRUCTURAL list failure. Gated twice on purpose:
        //  - EventsErrorReporting.shouldReport ignores offline/transient codes,
        //    so a user in a tunnel never files a bug, and fires at most once
        //    per tab per process however many times they retry;
        //  - the effect is keyed on (tab, code, retry) so it is evaluated on
        //    entry into the error state rather than on every recomposition.
        // Only a literal feature key, a literal app-authored sentence and a
        // Firestore status name cross this boundary — the resulting GitHub
        // issue is public, so no exception text, uid or query value may.
        val listError = listState as? EventsListState.Error
        LaunchedEffect(listTab, listError?.code, listError != null, reloadKey) {
            val code = listError?.code ?: return@LaunchedEffect
            val feature =
                when (listTab) {
                    EventsListTab.UPCOMING -> EventsErrorReporting.FEATURE_UPCOMING_LIST
                    EventsListTab.PAST -> EventsErrorReporting.FEATURE_PAST_LIST
                }
            if (!EventsErrorReporting.shouldReport(feature, code)) return@LaunchedEffect
            errorReporter?.report(
                feature = feature,
                message =
                    when (listTab) {
                        EventsListTab.UPCOMING -> EventsErrorReporting.MESSAGE_UPCOMING_LIST
                        EventsListTab.PAST -> EventsErrorReporting.MESSAGE_PAST_LIST
                    },
                code = code,
            )
        }

        // The viewer's current position for the distance filter, from the same
        // navigation/CurrentLocation source the map and crown poll use. Null until
        // a fix resolves, or permanently when permission is denied — the filter
        // row degrades to "All only" then. Re-fetched when the viewer retries so a
        // just-granted permission takes effect. lastKnown (cheap, cached-or-fresh)
        // is close enough to sort meetups into coarse km bands.
        val listContext = LocalContext.current
        val userLocation by
            produceState<LatLng?>(initialValue = null, listContext, reloadKey) {
                value = CurrentLocation.lastKnown(listContext)
            }

        EventsListScreen(
            state = listState,
            refreshFailed = fallback != null,
            onOpenEvent = { id ->
                tapped = (listState as? EventsListState.Loaded)?.events?.firstOrNull { it.id == id }
                selectedEventId = id
            },
            tab = listTab,
            onSelectTab = { listTab = it; pages?.eventsTab = it },
            onRetry = { reloadKey++ },
            onBack = onBack,
            onCreateEvent = { showCreate = true },
            userLocation = userLocation,
            distanceBand = distanceBand,
            onSelectDistanceBand = { distanceBand = it; pages?.distance = it },
        )
        return
    }

    // Track the first snapshot so a null event reads as "loading" (not "error")
    // on the initial composition.
    val eventLoad by
        remember(repository, selected, reloadKey) {
            repository.observeEvent(selected).map<EventSummary?, EventLoad> { EventLoad.Loaded(it) }
        }
            .collectAsState(initial = EventLoad.Loading)
    val event = (eventLoad as? EventLoad.Loaded)?.event
    val eventLoading = eventLoad is EventLoad.Loading
    val myRsvp by
        remember(selected, uid) { repository.observeMyRsvp(selected, uid) }
            .collectAsState(initial = null)

    if (showChat && chatRepository != null) {
        EventChatRoute(
            repository = chatRepository,
            coordinator = chatCoordinator,
            eventId = selected,
            eventTitle = event?.title,
            currentUid = uid,
            passesMemberGate = passesMemberGate,
            eventStatus = event?.status,
            myRsvp = myRsvp,
            onBack = { showChat = false },
            blockingRepository = blockingRepository,
            onViewProfile = onViewProfile,
        )
        return
    }

    if (showGroupDrive && groupDriveRepository != null) {
        GroupDriveRoute(
            event = event,
            repository = groupDriveRepository,
            coordinator = groupDriveCoordinator,
            eventId = selected,
            uid = uid,
            passesMemberGate = passesMemberGate,
            eventStatus = event?.status,
            myRsvp = myRsvp,
            onShowOnMap = onShowOnMap,
            onBack = { showGroupDrive = false },
        )
        return
    }

    val detailLoad by
        remember(selected, passesMemberGate) {
            if (passesMemberGate) {
                repository
                    .observeEventDetail(selected)
                    .map<EventDetail?, DetailLoad> { DetailLoad.Loaded(it) }
            } else {
                // A non-member can't read the detail — treat it as immediately
                // settled-empty so the rest of the screen (which gates on the
                // event status anyway) never waits on a read that won't come.
                flowOf(DetailLoad.Loaded(null))
            }
        }
            .collectAsState(initial = DetailLoad.Loading)
    val detail = (detailLoad as? DetailLoad.Loaded)?.detail
    // True once the detail read has emitted at least once (loaded or empty), so
    // the creator edit form only ever pre-fills from a settled read.
    val detailSettled = detailLoad is DetailLoad.Loaded
    val rsvpStatus by
        (rsvpCoordinator?.status ?: flowOf(RsvpStatusUi.Idle))
            .collectAsState(initial = RsvpStatusUi.Idle)

    // The shared, non-blocking feedback channel — reused by the RSVP-failed line,
    // the creator edit-success snackbar, and the remove success/failure snackbars.
    val snackbarHostState = LocalSnackbarHostState.current

    // Creator edit form — the shared CreateEventScreen in edit mode, pre-filled
    // from the event teaser (title, start, map pin) and its member-gated detail
    // (description, precise address). On success the snackbar confirms and the
    // detail listener refreshes the changed event in place; permission-denied /
    // immutable / generic failures surface inline via the resolved errorMessage.
    if (showEdit && event != null && detailSettled) {
        val currentEvent = event
        val editStatus by editCoordinator.status.collectAsState(initial = EditEventStatusUi.Idle)
        val editedMessage = stringResource(R.string.events_editSuccess)
        LaunchedEffect(editStatus, snackbarHostState, editedMessage) {
            if (editStatus is EditEventStatusUi.Success) {
                snackbarHostState?.showSnackbar(editedMessage)
                showEdit = false
                editCoordinator.reset()
            }
        }
        val editErrorMessage =
            when (val current = editStatus) {
                is EditEventStatusUi.Failed ->
                    when (current.reason) {
                        ManageEventFailure.PERMISSION_DENIED ->
                            stringResource(R.string.events_editErrorPermission)
                        ManageEventFailure.IMMUTABLE ->
                            stringResource(R.string.events_editErrorImmutable)
                        ManageEventFailure.UNKNOWN -> stringResource(R.string.events_editError)
                    }
                else -> null
            }
        val prefill =
            remember(currentEvent, detail) {
                CreateEventInput(
                    title = currentEvent.title,
                    // Every manageable (draft/published) event has a start; the
                    // fallback only guards a malformed teaser, and the user re-picks
                    // a real time before submit (validation requires it).
                    startsAtMillis = currentEvent.startsAtMillis ?: System.currentTimeMillis(),
                    endsAtMillis = currentEvent.endsAtMillis,
                    description = detail?.description,
                    address = detail?.address,
                    latitude = currentEvent.latitude,
                    longitude = currentEvent.longitude,
                )
            }
        // Keyed on the event id so the form's rememberSaveable field state is torn
        // down and re-seeded from the new prefill when the selected event changes
        // in place, rather than carrying one event's edits onto another.
        key(selected) {
            CreateEventScreen(
                saving = editStatus == EditEventStatusUi.Saving,
                errorMessage = editErrorMessage,
                initialInput = prefill,
                isEdit = true,
                onSubmit = { input -> scope.launch { editCoordinator.submit(currentEvent.id, input) } },
                onCancel = {
                    showEdit = false
                    editCoordinator.reset()
                },
            )
        }
        return
    }

    // Transient failure surfacing: a failed RSVP write raises a shell snackbar
    // (the shared, non-blocking feedback channel) instead of a persistent line.
    val rsvpFailedMessage = stringResource(R.string.events_rsvpSubmitError)
    LaunchedEffect(rsvpStatus, snackbarHostState, rsvpFailedMessage) {
        if (rsvpStatus == RsvpStatusUi.Failed) {
            // Null when no shell host is attached (previews / isolated tests):
            // skip so the coroutine never hangs waiting on a detached host.
            snackbarHostState?.showSnackbar(rsvpFailedMessage)
        }
    }

    // Who's going. Loaded once per (event, reload) and folded through the
    // viewer's block list: someone the viewer blocked is invisible here just as
    // they are in chat and on profiles. The count rendered beside the list
    // stays the server's public tally — see EventAttendees.stateFor.
    // The attendee roster is a paid benefit (Slice D): a free viewer never
    // triggers the events-listAttendees read (which would return an empty
    // requiresPaid roster anyway), and the reveal button is hidden in the screen.
    val attendeesVisible =
        canViewAttendees &&
            Events.canSeeDetails(passesMemberGate, event?.status ?: EventStatus.DRAFT)
    var attendeesReloadKey by rememberSaveable { mutableStateOf(0) }
    // The roster is collapsed behind the detail page's "Check who answered"
    // button; it flips this true (via onRevealAttendees) so the events-listAttendees
    // read below is DEFERRED until the viewer asks for it. Keyed on the selected
    // event so switching events in place re-collapses and re-defers.
    var attendeesRevealed by rememberSaveable(selected) { mutableStateOf(false) }
    var attendees by remember(selected) {
        mutableStateOf<EventAttendeesState>(EventAttendeesState.Loading)
    }
    LaunchedEffect(selected, attendeesVisible, attendeesRevealed, attendeesReloadKey, blockingRepository, uid) {
        if (!attendeesVisible || !attendeesRevealed) {
            attendees = EventAttendeesState.Unavailable
            return@LaunchedEffect
        }
        attendees = EventAttendeesState.Loading
        val result = repository.loadAttendees(selected)
        // Only a Loaded roster has rows to filter, and stateFor ignores the
        // block list on every other branch (see EventAttendeesTest's
        // "blocked uids are irrelevant unless the roster loaded"). Skipping the
        // fetch matters because Unavailable is the COMMON path — the roster read
        // is denied for a normal member today — and waiting on a block-list read
        // there would hold the section on Loading for a result it cannot use.
        val blocked =
            if (result is EventAttendeesResult.Loaded) {
                blockedUids(blockingRepository, uid)
            } else {
                emptySet()
            }
        attendees = EventAttendees.stateFor(result, blocked)
    }

    val chatEligible =
        chatEnabled &&
            chatRepository != null &&
            chatCoordinator != null &&
            EventChat.canParticipate(passesMemberGate, event?.status, myRsvp)
    val groupDriveEligible =
        groupDriveRepository != null &&
            GroupDrive.canJoin(passesMemberGate, event?.status, myRsvp)

    // --- Geofenced check-in ---
    // One-shot HIGH-accuracy fix reused from Kronjakt (CrownLocation): fresh,
    // no background-location permission, and carrying accuracy + isMock — exactly
    // what the geofence + anti-fraud pipeline needs. A fresh coordinator per
    // selected event so state never leaks from one event to the next.
    val context = LocalContext.current
    val checkInCoordinator =
        remember(selected, repository) {
            CheckInCoordinator(
                repository = repository,
                locationSource = {
                    CrownLocation.currentFix(context)?.let { fix ->
                        CheckInFix(
                            latitude = fix.latitude,
                            longitude = fix.longitude,
                            accuracyMeters = fix.accuracyMeters,
                            capturedAtMillis = fix.recordedAtMillis,
                            isMock = fix.isMock ?: false,
                        )
                    }
                },
            )
        }
    val checkInState by checkInCoordinator.status.collectAsState()
    val attendanceFlow =
        remember(selected, uid) { repository.observeMyAttendance(selected, uid) }
    val attendance by attendanceFlow.collectAsState(initial = null)
    // Anchor of the dwell countdown: the EARLIEST of this session's first-fix
    // capturedAt (a DEVICE-clock instant, the basis the backend measures dwell
    // from) and the persisted record's server `createdAt` (the only anchor that
    // survives a process restart). The min keeps the session fix during snapshot
    // lag (no jump when it lands) yet, after a restart, stops a later new-session
    // tap from pushing the anchor forward past the persisted original — which
    // would make the UI ask for a LONGER wait than the backend. See
    // CheckInDwell.selectAnchor.
    val sessionFirstFixAt by checkInCoordinator.firstFixAtMillis.collectAsState()
    val firstSampleAtMillis =
        CheckInDwell.selectAnchor(sessionFirstFixAt, attendance?.recordCreatedAtMillis)

    // Re-evaluate the window at its next boundary (opening or closing edge) rather
    // than polling — the same delay-to-boundary shape the map's pin expiry uses.
    var nowMillis by remember { mutableStateOf(System.currentTimeMillis()) }
    LaunchedEffect(event?.id, event?.startsAtMillis, event?.endsAtMillis) {
        while (true) {
            nowMillis = System.currentTimeMillis()
            val current = event ?: break
            val boundary = EventCheckIn.nextWindowBoundaryMillis(current, nowMillis) ?: break
            delay((boundary - nowMillis).coerceAtLeast(0L) + 1_000L)
        }
    }
    val checkInAvailable =
        event != null && EventCheckIn.canCheckIn(event, nowMillis)

    // --- Navigate / calendar / share wiring ---
    val hasMapToken = stringResource(R.string.mapbox_access_token).isNotBlank()
    val markerPoint = remember(event) { event?.let { EventMapPresentation.markerPoint(it) } }
    val navUnavailableMsg = stringResource(R.string.events_navigateUnavailable)
    val calendarUnavailableMsg = stringResource(R.string.events_calendarUnavailable)
    val shareFailedMsg = stringResource(R.string.events_shareEventFailed)
    val shareSuccessTemplate = stringResource(R.string.events_shareEventSuccess)
    val shareUnnamedFriend = stringResource(R.string.events_shareEventUnnamedFriend)

    // Navigate to the event's pin via the app's OWN in-app navigate-to-point
    // handoff ([onNavigateToPoint]) — the same "Navigate here" preview a tapped
    // map place or a chat geo-link raises — so Navigate stays inside the app. The
    // external maps handoff is kept only as a fallback for a config-less build
    // that wires no in-app handoff. Offered only when the event has a valid pin.
    val navLabel =
        event?.locationName?.takeIf { it.isNotBlank() } ?: event?.title.orEmpty()
    val onNavigate: (() -> Unit)? =
        EventNavigation.navigateAction(
            point = markerPoint,
            label = navLabel,
            onNavigateToPoint = onNavigateToPoint,
            onExternalFallback = markerPoint?.let { point ->
                {
                    ExternalNavigation.launch(
                        context = context,
                        destination = point,
                        label = navLabel,
                        onUnavailable = {
                            scope.launch { snackbarHostState?.showSnackbar(navUnavailableMsg) }
                        },
                    )
                }
            },
        )

    // Add to the phone's calendar with a one-hour reminder (Intent-based; no
    // write-permission). Offered only when the event has a readable start time.
    val onAddToCalendar: (() -> Unit)? =
        event?.takeIf { EventCalendar.values(it) != null }?.let { current ->
            {
                EventCalendar.launch(
                    context = context,
                    event = current,
                    onUnavailable = {
                        scope.launch { snackbarHostState?.showSnackbar(calendarUnavailableMsg) }
                    },
                )
            }
        }

    // Share in-app: raise the friend picker. Offered only when BOTH the friends
    // and DM repositories are wired (a config-less build has neither).
    var showShare by rememberSaveable { mutableStateOf(false) }
    val onShareEvent: (() -> Unit)? =
        if (friendsRepository != null && dmRepository != null && event != null) {
            { showShare = true }
        } else {
            null
        }
    if (showShare && friendsRepository != null && dmRepository != null && event != null) {
        EventShareSheet(
            event = event,
            eventId = event.id,
            eventTitle = event.title,
            friendsRepository = friendsRepository,
            dmRepository = dmRepository,
            onShared = { friendName ->
                showShare = false
                val name = friendName?.takeIf { it.isNotBlank() } ?: shareUnnamedFriend
                scope.launch {
                    snackbarHostState?.showSnackbar(String.format(shareSuccessTemplate, name))
                }
            },
            onSendFailed = {
                scope.launch { snackbarHostState?.showSnackbar(shareFailedMsg) }
            },
            onDismiss = { showShare = false },
        )
    }

    // Resolve the organiser's CURRENT display name from the event's creator uid
    // (a one-shot live users/{uid} read), so the detail page can show
    // "Organizer: <name>". Null while unresolved, for an event with no creator
    // uid, or when the user doc has no name — the line is simply hidden then.
    val organizerName by produceState<String?>(
        initialValue = null,
        event?.createdByUserId,
        liveProfileRepository,
    ) {
        val creatorId = event?.createdByUserId
        value =
            if (creatorId.isNullOrBlank()) {
                null
            } else {
                liveProfileRepository.loadProfiles(setOf(creatorId))[creatorId]?.displayName
            }
    }

    // --- Creator actions (edit / remove) ---
    // The signed-in user manages this event only when they CREATED it and it is
    // still editable (draft/published) — the same gate the backend enforces, so a
    // cancelled/completed event or someone else's event never sees the actions.
    val isCreator =
        event != null && !event.createdByUserId.isNullOrBlank() && event.createdByUserId == uid
    val canManage = event != null && Events.canManageOwnEvent(isCreator, event.status)
    // Edit is offered only once the member-gated detail has SETTLED, so the
    // pre-filled edit form can never be opened — and thus never submit a partial
    // update — from blank, un-loaded description/address fields (which would clear
    // them server-side). Remove needs no detail, so it stays on [canManage].
    val onEdit: (() -> Unit)? = if (canManage && detailSettled) { { showEdit = true } } else null

    val removeSuccessMsg = stringResource(R.string.events_removeSuccess)
    val removeErrorMsg = stringResource(R.string.events_removeError)
    val removeErrorPermissionMsg = stringResource(R.string.events_removeErrorPermission)
    val removeErrorImmutableMsg = stringResource(R.string.events_removeErrorImmutable)
    // Removal = events.cancel (never a hard delete): sets cancelledAt, the event
    // drops out of the published list, so on success we return to the list. The
    // audit reason is a fixed backend-only string (not user-facing copy).
    val onRemove: (() -> Unit)? =
        if (canManage) {
            {
                scope.launch {
                    try {
                        repository.cancelEvent(selected, EVENT_CREATOR_REMOVE_REASON)
                        snackbarHostState?.showSnackbar(removeSuccessMsg)
                        selectedEventId = null
                        rsvpCoordinator?.reset()
                    } catch (cancellation: CancellationException) {
                        throw cancellation
                    } catch (failure: Exception) {
                        val message =
                            when ((failure as? CancelEventException)?.reason) {
                                ManageEventFailure.PERMISSION_DENIED -> removeErrorPermissionMsg
                                ManageEventFailure.IMMUTABLE -> removeErrorImmutableMsg
                                else -> removeErrorMsg
                            }
                        snackbarHostState?.showSnackbar(message)
                    }
                }
            }
        } else {
            null
        }

    EventDetailScreen(
        clubAttendance = { com.kungsbackacarcommunity.app.clubs.ClubEventAttendanceSection(uid, selected) },
        event = event,
        detail = detail,
        myRsvp = myRsvp,
        passesMemberGate = passesMemberGate,
        canViewAttendees = canViewAttendees,
        onUpgrade = onUpgrade,
        rsvpStatus = rsvpStatus,
        isLoading = eventLoading,
        preview = tapped?.takeIf { eventLoading && it.id == selected },
        onRsvp = { answer ->
            rsvpCoordinator?.let { c -> scope.launch { c.submit(selected, uid, answer) } }
        },
        onBack = {
            selectedEventId = null
            rsvpCoordinator?.reset()
        },
        onRetry = { reloadKey++ },
        onOpenChat = if (chatEligible) { { showChat = true } } else null,
        onOpenGroupDrive = if (groupDriveEligible) { { showGroupDrive = true } } else null,
        attendees = if (attendeesVisible) attendees else EventAttendeesState.Unavailable,
        onOpenMember = onViewProfile,
        onRetryAttendees = { attendeesReloadKey++ },
        checkInAvailable = checkInAvailable,
        checkInState = checkInState,
        attendance = attendance,
        firstSampleAtMillis = firstSampleAtMillis,
        onCheckIn = {
            event?.takeIf { EventCheckIn.canCheckIn(it, System.currentTimeMillis()) }?.let { current ->
                scope.launch { checkInCoordinator.checkIn(current) }
            }
        },
        onNavigate = onNavigate,
        onShareEvent = onShareEvent,
        onAddToCalendar = onAddToCalendar,
        organizerName = organizerName,
        // Defer the attendee-roster read until the viewer taps "Check who answered".
        onRevealAttendees = { attendeesRevealed = true },
        hasMapToken = hasMapToken,
        canManage = canManage,
        onEdit = onEdit,
        onRemove = onRemove,
    )
}

/**
 * Backend-only audit reason stamped on a creator's own removal via events.cancel.
 * Not user-facing copy (it never renders in the app), so it is a code constant
 * rather than a localized string — the cancelEventRequest schema requires a
 * non-empty reason for the audit log.
 */
private const val EVENT_CREATOR_REMOVE_REASON = "Removed by event creator"

/**
 * The uids [viewerUid] has blocked, read from their own owner-scoped block
 * list. Best-effort and deliberately mirrors MemberProfileRoute.hasBlocked: a
 * null repository, a blank uid, or a settled non-Loaded state resolves to "no
 * blocks" — the attendee read is rules-protected either way, and failing the
 * whole roster because the block list hiccuped would be a worse trade.
 *
 * This only ever reflects who the VIEWER blocked, never who blocked them.
 */
private suspend fun blockedUids(
    blockingRepository: BlockingRepository?,
    viewerUid: String,
): Set<String> {
    if (blockingRepository == null || viewerUid.isBlank()) return emptySet()
    val settled =
        blockingRepository.observeBlocked(viewerUid).first { it !is BlockedUsersState.Loading }
    return if (settled is BlockedUsersState.Loaded) {
        settled.users.map { it.userId }.toSet()
    } else {
        emptySet()
    }
}

private fun EventsListState.isTemporaryFailure(): Boolean =
    this is EventsListState.Error && (code == "UNAVAILABLE" || code == "DEADLINE_EXCEEDED")
