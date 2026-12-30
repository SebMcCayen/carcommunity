package com.kungsbackacarcommunity.app.convoy

import androidx.compose.foundation.background
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Groups
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material.icons.filled.Timer
import androidx.compose.material.icons.filled.Route
import androidx.compose.material.icons.filled.WorkspacePremium
import androidx.compose.material3.AlertDialog
import com.kungsbackacarcommunity.app.design.KccButton as Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.OutlinedCard
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.MaterialTheme
import com.kungsbackacarcommunity.app.design.KccOutlinedButton as OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLocale
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import com.kungsbackacarcommunity.app.R
import com.kungsbackacarcommunity.app.design.KccSpacing
import com.kungsbackacarcommunity.app.design.LocalKccStatusColors
import com.kungsbackacarcommunity.app.friends.FriendSummary
import com.kungsbackacarcommunity.app.friends.FriendsStatus
import com.kungsbackacarcommunity.app.friends.messageRes
import com.kungsbackacarcommunity.app.media.rememberStorageImageUrl
import com.kungsbackacarcommunity.app.shell.AeroLazyPage
import com.kungsbackacarcommunity.app.shell.AeroPage
import com.kungsbackacarcommunity.app.shell.AeroPageTitle
import com.kungsbackacarcommunity.app.shell.aeroLazyContentPadding
import java.text.DateFormat
import java.time.Instant
import java.util.Date

const val CONVOY_LIST_TAG = "convoy-catalogue-list"
const val CONVOY_DETAIL_DESTINATION_TAG = "convoy-detail-destination"
const val CONVOY_DETAIL_DATE_TAG = "convoy-detail-date"

/** Test tag on the create-convoy submit button, so a UI test can assert it goes
 *  inert (disabled) during the create + post-create hand-off to the map. */
const val CONVOY_CREATE_SUBMIT_TAG = "convoy-create-submit"
const val CONVOY_CREATE_SEARCH_TAG = "convoy-create-search"

/** Test tag on the convoy detail screen's "Leave convoy" button. */
const val CONVOY_DETAIL_LEAVE_TAG = "convoy-detail-leave"

/** Test tag on the convoy detail screen's "End convoy" (for everyone) button. */
const val CONVOY_DETAIL_END_TAG = "convoy-detail-end"

// ---------------------------------------------------------------------------
// Convoy list
// ---------------------------------------------------------------------------

/**
 * The convoy management landing: the caller's convoys (status + member avatars,
 * a green dot on accepted members) and any pending invites with Accept/Decline.
 * Every backend error is surfaced via a `convoy.*` string keyed off the mapped
 * [ConvoyActionError] — never a raw message. Back is handled centrally by the
 * shell, so no Back affordance is rendered here.
 */
@Composable
fun ConvoyListScreen(
    status: ConvoyListStatus,
    refreshError: ConvoyActionError?,
    actionError: ConvoyActionError?,
    busyConvoys: Set<String>,
    onCreate: () -> Unit,
    onOpenConvoy: (String) -> Unit,
    onAccept: (String) -> Unit,
    onDecline: (String) -> Unit,
    onClearActionError: () -> Unit,
    onRefresh: () -> Unit,
    modifier: Modifier = Modifier,
    // The convoy a tapped invite notification was about, if that is why we are
    // here: its invite is pulled to the top of the section so a member with
    // several open invites is not left hunting for the one they just tapped.
    inviteDeepLinkConvoyId: String? = null,
    // Set only when that invite is NOT waiting any more — ended, already
    // answered, or gone. Shown as a notice so the tap is answered with a reason
    // instead of an unexplained list. Null in every other case.
    inviteDeepLinkOutcome: ConvoyInviteDeepLinkOutcome? = null,
    onDismissInviteDeepLinkNotice: () -> Unit = {},
) {
    // ITEM 1 client guard (UX only — the backend is the real gate): a caller who
    // is already an ACTIVE participant of a convoy (owner, or an accepted member
    // of a non-ended convoy — exactly what ConvoyBar.activeConvoy selects) may not
    // create OR accept into a second one. The affordances are disabled with an
    // explanation so they are TOLD, rather than hitting a raw failed-precondition.
    val alreadyInConvoy = ConvoyBar.activeConvoy(status) != null
    val membershipUncertain = (status as? ConvoyListStatus.Loaded)?.isExhaustive != true
    AeroLazyPage(modifier = modifier) {
        LazyColumn(
            modifier = Modifier.fillMaxSize().testTag(CONVOY_LIST_TAG),
            contentPadding = aeroLazyContentPadding(),
            verticalArrangement = Arrangement.spacedBy(KccSpacing.s4),
        ) {
            item(key = "title") { AeroPageTitle(stringResource(R.string.convoy_title)) }

            item(key = "create") {
                Button(
                    onClick = onCreate,
                    enabled = !alreadyInConvoy && !membershipUncertain,
                    modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp),
                ) {
                    Icon(Icons.Filled.Add, contentDescription = null, modifier = Modifier.padding(end = KccSpacing.s2))
                    Text(stringResource(R.string.convoy_createAction))
                }
                if (alreadyInConvoy || membershipUncertain) {
                    Text(
                        text = stringResource(
                            if (alreadyInConvoy) R.string.convoy_alreadyInConvoyCreateHint
                            else R.string.convoy_membershipUncertainHint,
                        ),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (status is ConvoyListStatus.Loaded && !status.isExhaustive) {
                    TextButton(onClick = onRefresh) {
                        Text(stringResource(R.string.convoy_friendsRetry))
                    }
                }
            }

            actionError?.let { error ->
                item(key = "action-error") {
                    ErrorBanner(text = stringResource(error.messageRes()), onDismiss = onClearActionError)
                }
            }

            refreshError?.let { error ->
                item(key = "refresh-error") {
                    Column {
                        InfoNoticeCard(text = stringResource(error.messageRes()))
                        TextButton(onClick = onRefresh) {
                            Text(stringResource(R.string.convoy_friendsRetry))
                        }
                    }
                }
            }

            // Why the invite you tapped isn't here. Shown rather than silently
            // omitted: the member acted, and an action that produces no visible
            // consequence is the bug this originally fixed.
            //
            // A NoticeBanner and not an ErrorBanner, though. Nothing on this
            // path is a failure the member caused or can retry — the convoy
            // ended, or the invite was answered on their other device — and
            // error-red on a routine outcome reads as "something broke". The
            // one case that genuinely WAS the member's own doing (answering
            // right here) no longer reaches this at all; see
            // ConvoyInviteDeepLink.outcome's `answeredHere`.
            inviteDeepLinkOutcome?.let { outcome ->
                item(key = "invite-deep-link-notice") {
                    NoticeBanner(
                        text = stringResource(outcome.messageRes()),
                        onDismiss = onDismissInviteDeepLinkNotice,
                    )
                }
            }

            when (status) {
                ConvoyListStatus.Loading -> item(key = "loading") { com.kungsbackacarcommunity.app.PagePlaceholder() }

                is ConvoyListStatus.Error ->
                    item(key = "load-error") {
                        Column {
                            InfoNoticeCard(text = stringResource(status.error.messageRes()))
                            TextButton(onClick = onRefresh) {
                                Text(stringResource(R.string.convoy_friendsRetry))
                            }
                        }
                    }

                is ConvoyListStatus.Loaded -> {
                    if (status.pendingInvites.isNotEmpty()) {
                        item(key = "invites-header") {
                            SectionHeader(stringResource(R.string.convoy_invitesTitle))
                        }
                        val invites =
                            ConvoyInviteDeepLink.inviteesFirst(
                                status.pendingInvites,
                                inviteDeepLinkConvoyId,
                            )
                        items(invites, key = { "invite-${it.convoyId}" }) { convoy ->
                            PendingInviteRow(
                                convoy = convoy,
                                working = convoy.convoyId in busyConvoys,
                                // Accepting joins a SECOND convoy — blocked while
                                // already in one. Declining stays available (it
                                // commits to nothing).
                                acceptBlocked = alreadyInConvoy || membershipUncertain,
                                acceptBlockedHint = if (alreadyInConvoy) {
                                    R.string.convoy_alreadyInConvoyAcceptHint
                                } else {
                                    R.string.convoy_membershipUncertainHint
                                },
                                onAccept = { onAccept(convoy.convoyId) },
                                onDecline = { onDecline(convoy.convoyId) },
                            )
                        }
                    }

                    val ongoing = status.myConvoys.filter { it.status != ConvoyStatus.Ended }
                    val ended = status.myConvoys.filter { it.status == ConvoyStatus.Ended }
                    if (ongoing.isNotEmpty() || status.myConvoys.isEmpty()) {
                        item(key = "mine-header") {
                            SectionHeader(stringResource(R.string.convoy_myConvoysTitle))
                        }
                    }
                    if (status.myConvoys.isEmpty()) {
                        item(key = "mine-empty") {
                            Text(
                                text = stringResource(R.string.convoy_emptyMine),
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                    items(ongoing, key = { "convoy-${it.convoyId}" }) { convoy ->
                        ConvoyCardRow(convoy = convoy, onClick = { onOpenConvoy(convoy.convoyId) })
                    }
                    if (ended.isNotEmpty()) {
                        item(key = "ended-header") { SectionHeader(stringResource(R.string.convoy_statusEnded)) }
                        items(ended, key = { "convoy-${it.convoyId}" }) { convoy ->
                            ConvoyCardRow(convoy = convoy, onClick = { onOpenConvoy(convoy.convoyId) })
                        }
                    }
                }
            }
        }
    }
}

/**
 * Transient placeholder for the detail route while the target convoy is not (yet)
 * resolvable — the list snapshot is still loading, or the convoy fell out of it
 * and the route is about to pop back to the list. Renders a neutral centered
 * spinner rather than a fully-wired-looking list whose actions would be dead.
 */
@Composable
fun ConvoyLoadingScreen(modifier: Modifier = Modifier) {
    Box(
        modifier = modifier.fillMaxSize(),
        contentAlignment = Alignment.Center,
    ) {
        CircularProgressIndicator()
    }
}

@Composable
private fun ConvoyCardRow(convoy: ConvoySummary, onClick: () -> Unit) {
    OutlinedCard(onClick = onClick, modifier = Modifier.fillMaxWidth()) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(KccSpacing.s4),
            verticalArrangement = Arrangement.spacedBy(KccSpacing.s3),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = convoy.displayTitle(),
                    style = MaterialTheme.typography.titleMedium,
                    color = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.weight(1f).padding(end = KccSpacing.s3),
                )
                StatusChip(convoy.status)
            }
            ConvoyDateLine(convoy)
            ConvoyMetadataLine(Icons.Filled.Groups,
                stringResource(R.string.convoy_barMembers, convoy.members.count { it.inviteStatus == ConvoyInviteStatus.Accepted }))
            convoy.destination?.label?.takeIf { it.isNotBlank() }?.let { label ->
                ConvoyMetadataLine(Icons.Filled.LocationOn, label)
            }
            // A compact cluster of member avatars, each with a green dot when the
            // member has accepted (inviteStatus == Accepted).
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(KccSpacing.s3)) {
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(KccSpacing.s2)) {
                    Text(text = convoy.ownerDisplayName(),
                        style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    AvatarCluster(members = convoy.members)
                }
                Icon(Icons.Filled.ChevronRight, contentDescription = null, tint = MaterialTheme.colorScheme.tertiary)
            }
        }
    }
}

/** A horizontal run of small member avatars with an accepted (green-dot) badge. */
@Composable
private fun AvatarCluster(members: List<ConvoyMember>, max: Int = 6) {
    Row(modifier = Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(KccSpacing.s2)) {
        members.take(max).forEach { member ->
            MemberAvatar(
                avatarPath = member.avatarPath,
                size = KccSpacing.s8,
                accepted = member.inviteStatus == ConvoyInviteStatus.Accepted,
            )
        }
        val overflow = members.size - max
        if (overflow > 0) {
            Box(
                modifier =
                    Modifier
                        .size(KccSpacing.s8)
                        .clip(CircleShape)
                        .background(MaterialTheme.colorScheme.surfaceVariant),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = "+$overflow",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
private fun PendingInviteRow(
    convoy: ConvoySummary,
    working: Boolean,
    acceptBlocked: Boolean,
    acceptBlockedHint: Int,
    onAccept: () -> Unit,
    onDecline: () -> Unit,
) {
    OutlinedCard(modifier = Modifier.fillMaxWidth()) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(KccSpacing.s4),
            verticalArrangement = Arrangement.spacedBy(KccSpacing.s3),
        ) {
            Text(
                text = convoy.displayTitle(),
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Text(
                text = stringResource(R.string.convoy_invitedByLabel, convoy.ownerDisplayName()),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(KccSpacing.s3)) {
                Button(onClick = onAccept, enabled = !working && !acceptBlocked) {
                    Text(stringResource(R.string.convoy_accept))
                }
                OutlinedButton(onClick = onDecline, enabled = !working) {
                    Text(stringResource(R.string.convoy_decline))
                }
            }
            if (acceptBlocked) {
                Text(
                    text = stringResource(acceptBlockedHint),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Create convoy
// ---------------------------------------------------------------------------

/**
 * Create-a-convoy: a multi-select picker over the caller's friends (from the
 * shared FriendsRepository), wired to `convoy-create`. Convoys are unnamed —
 * there is no title input; the list/detail render a neutral fallback label.
 *
 * On success there is NO confirmation page: the host observes
 * [CreateConvoyState.Created] and dismisses the whole convoy surface to the map,
 * where the convoy bar shows the new convoy. This screen only renders the picker
 * (and, inline, a create FAILURE) — a success just leaves it.
 */
@Composable
fun CreateConvoyScreen(
    friendsStatus: FriendsStatus,
    createState: CreateConvoyState,
    selectedUids: Set<String>,
    onToggleFriend: (String) -> Unit,
    onRetryFriends: (() -> Unit)?,
    onSubmit: () -> Unit,
    modifier: Modifier = Modifier,
    successfulInvites: Map<String, Int> = emptyMap(),
) {
    // Inert while the create is in flight (Working) AND once it succeeds (Created):
    // on success this screen no longer swaps to a confirmation page, so without this
    // the picker + submit button would re-enable (Created is not Working, and the
    // selection is still non-empty) during the brief hand-off window before the host
    // navigates to the map — allowing a second `convoy.create` / a selection change.
    // Blocking both states keeps the surface interaction-proof until it leaves.
    val handingOff =
        createState is CreateConvoyState.Working || createState is CreateConvoyState.Created
    var query by rememberSaveable { mutableStateOf("") }
    val friends = (friendsStatus as? FriendsStatus.Loaded)?.friends.orEmpty()
    val visibleFriends = remember(friends, successfulInvites, query) {
        rankedConvoyFriends(friends, successfulInvites, query)
    }
    val validSelection = createConvoySelection(selectedUids, friends, null)
    AeroLazyPage(modifier = modifier, ownerShortcutEnabled = false) {
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = aeroLazyContentPadding(),
            verticalArrangement = Arrangement.spacedBy(KccSpacing.s4),
        ) {
            item(key = "title") { AeroPageTitle(stringResource(R.string.convoy_createTitle)) }

            item(key = "submit") {
                // Disabled (and showing the spinner) both while Working and once
                // Created, so no second submit can fire during the hand-off to the
                // map. The spinner reads as a brief blocking state until navigation.
                Button(
                    onClick = onSubmit,
                    enabled = !handingOff && friendsStatus is FriendsStatus.Loaded &&
                        validSelection.isNotEmpty() && validSelection.size <= MAX_CREATE_CONVOY_INVITEES,
                    modifier = Modifier.fillMaxWidth().testTag(CONVOY_CREATE_SUBMIT_TAG),
                ) {
                    if (handingOff) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(KccSpacing.s6),
                            color = MaterialTheme.colorScheme.onPrimary,
                        )
                    } else {
                        Text(stringResource(R.string.convoy_createSubmit))
                    }
                }
            }

            if (createState is CreateConvoyState.Error) {
                item(key = "create-error") {
                    Text(
                        text = stringResource(createState.error.messageRes()),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.error,
                    )
                }
            }

            item(key = "pick-header") {
                SectionHeader("${stringResource(R.string.convoy_pickFriendsTitle)} (${validSelection.size}/$MAX_CREATE_CONVOY_INVITEES)")
            }

            item(key = "friend-search") {
                OutlinedTextField(
                    value = query,
                    onValueChange = { query = it },
                    label = { Text(stringResource(R.string.userSearch_hint)) },
                    singleLine = true,
                    enabled = !handingOff && friendsStatus is FriendsStatus.Loaded,
                    modifier = Modifier.fillMaxWidth().testTag(CONVOY_CREATE_SEARCH_TAG),
                )
            }

            when (friendsStatus) {
                FriendsStatus.Loading -> item(key = "friends-loading") { com.kungsbackacarcommunity.app.PagePlaceholder() }

                is FriendsStatus.Error ->
                    item(key = "friends-error") {
                        Column(verticalArrangement = Arrangement.spacedBy(KccSpacing.s3)) {
                            // Render the SPECIFIC mapped failure, not one flat
                            // notice. The picker used to show
                            // convoy_friendsUnavailable for every error, so a
                            // backend outage, an expired session and a dropped
                            // connection were indistinguishable here — and the
                            // user was given no advice they could act on.
                            InfoNoticeCard(text = stringResource(friendsStatus.error.messageRes()))
                            // Only when a retry can actually work (a live
                            // coordinator); a null-repo build shows the notice alone.
                            if (onRetryFriends != null) {
                                TextButton(onClick = onRetryFriends) {
                                    Text(stringResource(R.string.convoy_friendsRetry))
                                }
                            }
                        }
                    }

                is FriendsStatus.Loaded ->
                    if (friendsStatus.friends.isEmpty()) {
                        item(key = "friends-empty") {
                            InfoNoticeCard(text = stringResource(R.string.convoy_noFriends))
                        }
                    } else if (visibleFriends.isEmpty()) {
                        item(key = "friends-no-matches") {
                            InfoNoticeCard(text = stringResource(R.string.userSearch_noMatches))
                        }
                    } else {
                        items(visibleFriends, key = { "f-${it.uid}" }) { friend ->
                            SelectableFriendRow(
                                friend = friend,
                                selected = friend.uid in validSelection,
                                enabled = !handingOff && (friend.uid in validSelection ||
                                    validSelection.size < MAX_CREATE_CONVOY_INVITEES),
                                onToggle = { onToggleFriend(friend.uid) },
                            )
                        }
                    }
            }
        }
    }
}

@Composable
private fun SelectableFriendRow(
    friend: FriendSummary,
    selected: Boolean,
    enabled: Boolean,
    onToggle: () -> Unit,
) {
    OutlinedCard(
        modifier = Modifier.fillMaxWidth(),
        border = BorderStroke(1.dp, if (selected) MaterialTheme.colorScheme.tertiary else MaterialTheme.colorScheme.outlineVariant),
        colors = CardDefaults.outlinedCardColors(containerColor =
            if (selected) MaterialTheme.colorScheme.tertiaryContainer else MaterialTheme.colorScheme.surface),
    ) {
        Row(
            modifier =
                Modifier
                    .fillMaxWidth()
                    .toggleable(
                        value = selected,
                        enabled = enabled,
                        role = Role.Checkbox,
                        onValueChange = { onToggle() },
                    )
                    .padding(KccSpacing.s3),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(KccSpacing.s3),
        ) {
            MemberAvatar(avatarPath = friend.avatarPath, size = KccSpacing.s10, accepted = false)
            Text(
                text = friend.displayName ?: stringResource(R.string.convoy_unknownMember),
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.weight(1f).padding(horizontal = KccSpacing.s3),
            )
            // Presentational only — the row's toggleable owns the click +
            // accessibility semantics (Role.Checkbox), avoiding a duplicate toggle
            // target. Mirrors the app's established selectable-row pattern.
            Checkbox(checked = selected, onCheckedChange = null, enabled = enabled,
                colors = CheckboxDefaults.colors(checkedColor = MaterialTheme.colorScheme.tertiary,
                    checkmarkColor = MaterialTheme.colorScheme.onTertiary))
        }
    }
}

/**
 * Invite-more-people picker for an EXISTING convoy, opened from the convoy bar's
 * invite control. The same friend multi-select as [CreateConvoyScreen] (reusing
 * [SelectableFriendRow]), wired to `convoy-invite` — but it grows the convoy the
 * caller is already in, so there is no "created" result to continue into: the host
 * observes [InviteConvoyState.Done] and closes the picker with a confirmation.
 *
 * A failed invite is surfaced inline here (the mapped [ConvoyActionError] message),
 * never a silent no-op.
 */
@Composable
fun ConvoyInvitePickerScreen(
    friendsStatus: FriendsStatus,
    inviteState: InviteConvoyState,
    selectedUids: Set<String>,
    onToggleFriend: (String) -> Unit,
    onRetryFriends: (() -> Unit)?,
    onSubmit: () -> Unit,
    onCancel: () -> Unit,
    modifier: Modifier = Modifier,
    // Uids to hide from the candidate list: this convoy's current members plus
    // the caller (see ConvoySummary.inviteExcludedUids). Only friends NOT already
    // in the convoy are offered, so tapping a row always adds someone new. Derived
    // from the live convoy roster, so a friend who joins while the picker is open
    // drops out on the next recomposition.
    excludedUids: Set<String> = emptySet(),
) {
    val working = inviteState is InviteConvoyState.Working
    AeroLazyPage(modifier = modifier, ownerShortcutEnabled = false) {
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = aeroLazyContentPadding(),
            verticalArrangement = Arrangement.spacedBy(KccSpacing.s4),
        ) {
            item(key = "title") { AeroPageTitle(stringResource(R.string.convoy_inviteTitle)) }

            item(key = "pick-header") {
                SectionHeader(stringResource(R.string.convoy_pickFriendsTitle))
            }

            when (friendsStatus) {
                FriendsStatus.Loading -> item(key = "friends-loading") { com.kungsbackacarcommunity.app.PagePlaceholder() }

                is FriendsStatus.Error ->
                    item(key = "friends-error") {
                        Column(verticalArrangement = Arrangement.spacedBy(KccSpacing.s3)) {
                            InfoNoticeCard(text = stringResource(friendsStatus.error.messageRes()))
                            if (onRetryFriends != null) {
                                TextButton(onClick = onRetryFriends) {
                                    Text(stringResource(R.string.convoy_friendsRetry))
                                }
                            }
                        }
                    }

                is FriendsStatus.Loaded -> {
                    val candidates = invitableFriends(friendsStatus.friends, excludedUids)
                    when {
                        // No friends at all — the same "add friends first" nudge the
                        // create-convoy picker shows.
                        friendsStatus.friends.isEmpty() ->
                            item(key = "friends-empty") {
                                InfoNoticeCard(text = stringResource(R.string.convoy_noFriends))
                            }
                        // Has friends, but every one is already in this convoy — a
                        // distinct empty state so the picker never looks broken (an
                        // empty list with no explanation).
                        candidates.isEmpty() ->
                            item(key = "friends-all-in-convoy") {
                                InfoNoticeCard(
                                    text = stringResource(R.string.convoy_inviteNoInvitable),
                                )
                            }
                        else ->
                            items(candidates, key = { "f-${it.uid}" }) { friend ->
                                SelectableFriendRow(
                                    friend = friend,
                                    selected = friend.uid in selectedUids,
                                    enabled = !working,
                                    onToggle = { onToggleFriend(friend.uid) },
                                )
                            }
                    }
                }
            }

            if (inviteState is InviteConvoyState.Error) {
                item(key = "invite-error") {
                    Text(
                        text = stringResource(inviteState.error.messageRes()),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.error,
                    )
                }
            }

            item(key = "actions") {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(KccSpacing.s3),
                ) {
                    OutlinedButton(
                        onClick = onCancel,
                        enabled = !working,
                        modifier = Modifier.weight(1f),
                    ) {
                        Text(stringResource(R.string.convoy_inviteCancel))
                    }
                    Button(
                        onClick = onSubmit,
                        enabled = !working && selectedUids.isNotEmpty(),
                        modifier = Modifier.weight(1f),
                    ) {
                        if (working) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(KccSpacing.s6),
                                color = MaterialTheme.colorScheme.onPrimary,
                            )
                        } else {
                            Text(stringResource(R.string.convoy_inviteSubmit))
                        }
                    }
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Convoy detail (+ ended summary)
// ---------------------------------------------------------------------------

/**
 * A single convoy's members and their invite statuses. When the convoy has ended,
 * the post-drive [ConvoySummaryStats] is shown to ALL members. The live-map is a
 * separate surface and is deliberately not linked here (a "+" chooser /
 * driving-mode follow-up wires start-and-drive).
 *
 * ## The two exits, as two buttons
 * This screen has the vertical room the convoy bar does not, so the choice is
 * simply two separate buttons rather than the bar's chooser dialog — same rule,
 * same [ConvoyExitChoice], different presentation:
 *  - the LEADER of a live convoy sees "End convoy" (group-wide, destructive), and
 *    additionally "Leave convoy" when enough members would be left behind;
 *  - any other accepted member sees "Leave convoy" alone, since ending is
 *    leader-only. Its confirmation says so when leaving will end the convoy.
 * The destructive one is visually distinguished (error-coloured) and is never the
 * only thing a non-leader can reach.
 *
 * @param onViewMember opens a roster member's read-only profile. Null (the
 *   config-less build) leaves the rows inert.
 * @param viewerUid the caller, whose OWN row never opens a profile — consistent
 *   with chat, where your own messages carry no sender affordance. Null when the
 *   caller is unknown, which simply leaves every row tappable.
 */
@Composable
fun ConvoyDetailScreen(
    convoy: ConvoySummary,
    working: Boolean,
    actionError: ConvoyActionError?,
    onStart: () -> Unit,
    onEnd: () -> Unit,
    onClearActionError: () -> Unit,
    modifier: Modifier = Modifier,
    onViewMember: ((String) -> Unit)? = null,
    viewerUid: String? = null,
    /**
     * Removes the CALLER from this convoy. Null omits the control entirely rather
     * than rendering a dead one — a config-less build has no repository to call.
     */
    onLeave: (() -> Unit)? = null,
) {
    // The convoy this confirmation is ABOUT is this screen's single [convoy], so a
    // plain boolean is enough here (unlike the bar, which re-picks which convoy it
    // describes underneath itself and therefore captures the id).
    var confirmLeave by remember { mutableStateOf(false) }
    AeroPage(
        title = convoy.displayTitle(), modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(KccSpacing.s3),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(KccSpacing.s3),
        ) {
            StatusChip(convoy.status)
            ConvoyMetadataLine(Icons.Filled.Groups,
                stringResource(R.string.convoy_barMembers, convoy.members.count { it.inviteStatus == ConvoyInviteStatus.Accepted }),
                modifier = Modifier.weight(1f))
        }
        ConvoyDateLine(convoy, Modifier.testTag(CONVOY_DETAIL_DATE_TAG))
        // Display only the parent snapshot's destination. Availability, sharing,
        // clearing and navigation controls remain owned by the map/session host.
        convoy.destination?.let { destination ->
            OutlinedCard(Modifier.fillMaxWidth().testTag(CONVOY_DETAIL_DESTINATION_TAG)) {
                Column(Modifier.padding(KccSpacing.s3), verticalArrangement = Arrangement.spacedBy(KccSpacing.s2)) {
                    Text(stringResource(R.string.convoy_barDestinationUnnamed), style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    ConvoyMetadataLine(Icons.Filled.LocationOn,
                        destination.label?.takeIf { it.isNotBlank() }
                            ?: String.format(LocalLocale.current.platformLocale, "%.5f, %.5f", destination.latitude, destination.longitude))
                }
            }
        }

        actionError?.let { error ->
            ErrorBanner(text = stringResource(error.messageRes()), onDismiss = onClearActionError)
        }

        if (convoy.status == ConvoyStatus.Ended) {
            ConvoyRecap.stateFor(convoy)?.let { ConvoyRecapCard(it) }
        }

        // Session exits precede the potentially long roster so a participant can
        // leave without first scrolling past every member. Role gates stay below.
        if (convoy.status != ConvoyStatus.Ended) {
            val acceptedCount =
                convoy.members.count { it.inviteStatus == ConvoyInviteStatus.Accepted }
            val exitChoice =
                ConvoyBar.exitChoice(
                    viewerIsOwner = convoy.viewerIsOwner,
                    acceptedMemberCount = acceptedCount,
                )
            // The legacy owner-only Start, unchanged: a convoy is born active, so
            // this only ever appears for a convoy still stuck `forming`.
            if (convoy.viewerIsOwner && convoy.status == ConvoyStatus.Forming) {
                Button(onClick = onStart, enabled = !working, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.convoy_start))
                }
            }
            // Leave: offered to any accepted member whose exit does not simply end
            // the convoy (in which case End below IS the same action, and two
            // buttons for one outcome would only confuse). The viewer must
            // actually be in the convoy — a still-invited member has nothing to
            // leave, and the backend refuses them.
            val viewerAccepted = convoy.viewer?.inviteStatus == ConvoyInviteStatus.Accepted
            if (onLeave != null && viewerAccepted && exitChoice != ConvoyExitChoice.EndOnly) {
                OutlinedButton(
                    onClick = { confirmLeave = true },
                    enabled = !working,
                    modifier = Modifier.fillMaxWidth().testTag(CONVOY_DETAIL_LEAVE_TAG),
                ) {
                    Text(
                        stringResource(
                            if (exitChoice == ConvoyExitChoice.LeaveEndsConvoy) {
                                R.string.convoy_barLeaveEnds
                            } else {
                                R.string.convoy_leave
                            },
                        ),
                    )
                }
            }
            // End for everyone: LEADER-ONLY, and error-coloured because it stops
            // other people's drive.
            if (convoy.viewerIsOwner && convoy.status == ConvoyStatus.Active) {
                Button(
                    onClick = onEnd,
                    enabled = !working,
                    modifier = Modifier.fillMaxWidth().testTag(CONVOY_DETAIL_END_TAG),
                    colors =
                        ButtonDefaults.buttonColors(
                            containerColor = MaterialTheme.colorScheme.error,
                            contentColor = MaterialTheme.colorScheme.onError,
                        ),
                ) {
                    Text(stringResource(R.string.convoy_end))
                }
            }
        }

        SectionHeader(stringResource(R.string.convoy_membersTitle))
        convoy.members.forEach { member ->
            MemberRow(
                member = member,
                isOwner = member.uid == convoy.ownerUid,
                // Tapping a member opens their read-only profile. Never wired for
                // the caller's own row, nor for a malformed member whose blank uid
                // would open a dead profile route.
                onClick =
                    onViewMember
                        ?.takeIf { member.uid.isNotBlank() && member.uid != viewerUid }
                        ?.let { { it(member.uid) } },
            )
        }
    }

    if (confirmLeave) {
        val leaveEnds =
            ConvoyBar.exitChoice(
                viewerIsOwner = convoy.viewerIsOwner,
                acceptedMemberCount =
                    convoy.members.count { it.inviteStatus == ConvoyInviteStatus.Accepted },
            ) == ConvoyExitChoice.LeaveEndsConvoy
        AlertDialog(
            onDismissRequest = { confirmLeave = false },
            title = {
                Text(
                    stringResource(
                        if (leaveEnds) {
                            R.string.convoy_barLeaveEndsConfirmTitle
                        } else {
                            R.string.convoy_barLeaveConfirmTitle
                        },
                    ),
                )
            },
            text = {
                Text(
                    stringResource(
                        if (leaveEnds) {
                            R.string.convoy_barLeaveEndsConfirmBody
                        } else {
                            R.string.convoy_barLeaveConfirmBody
                        },
                    ),
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmLeave = false
                        onLeave?.invoke()
                    },
                ) {
                    Text(
                        stringResource(
                            if (leaveEnds) {
                                R.string.convoy_barLeaveEndsConfirmAction
                            } else {
                                R.string.convoy_barLeaveConfirmAction
                            },
                        ),
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmLeave = false }) {
                    Text(stringResource(R.string.convoy_barConfirmCancel))
                }
            },
        )
    }
}

/**
 * The ended-convoy recap shown to ALL members: how long it ran, how far (when the
 * backend populated it — otherwise an honest "not available", never a fake 0 km),
 * how many were in it, and — the part a bare summary lacked — WHO came along, with
 * their faces and names from the roster. Driven by the pure [ConvoyRecapState] so
 * the present/partial/absent-field logic stays testable off the Composable.
 */
@Composable
private fun ConvoyRecapCard(recap: ConvoyRecapState) {
    OutlinedCard(modifier = Modifier.fillMaxWidth()) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(KccSpacing.s3),
            verticalArrangement = Arrangement.spacedBy(KccSpacing.s3),
        ) {
            Text(
                text = stringResource(R.string.convoy_summaryTitle),
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.onSurface,
            )
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(KccSpacing.s3),
                verticalArrangement = Arrangement.spacedBy(KccSpacing.s3),
            ) {
                SummaryStatTile(Icons.Filled.Timer, stringResource(R.string.convoy_summaryDuration),
                    ConvoyFormat.duration(recap.durationSeconds), Modifier.weight(1f).widthIn(min = 80.dp))
                SummaryStatTile(Icons.Filled.Groups, stringResource(R.string.convoy_summaryParticipants),
                    recap.participantCount.toString(), Modifier.weight(1f).widthIn(min = 80.dp))
                SummaryStatTile(Icons.Filled.Route, stringResource(R.string.convoy_summaryDistance),
                    recap.distanceMeters?.let { ConvoyFormat.distance(it) }
                        ?: stringResource(R.string.convoy_summaryDistanceUnavailable),
                    Modifier.weight(1f).widthIn(min = 80.dp))
            }
            // The roster of who was actually in it. Only when we can name at least
            // one — an empty list (uids not populated) leaves the count row to tell
            // the honest total rather than showing an empty "who" header.
            if (recap.participants.isNotEmpty()) {
                SectionHeader(stringResource(R.string.convoy_summaryWho))
                recap.participants.forEach { participant ->
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(KccSpacing.s3),
                    ) {
                        MemberAvatar(
                            avatarPath = participant.avatarPath,
                            size = KccSpacing.s8,
                            accepted = false,
                        )
                        Text(
                            text =
                                participant.displayName
                                    ?: stringResource(R.string.convoy_unknownMember),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SummaryStatTile(icon: ImageVector, label: String, value: String, modifier: Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(KccSpacing.s2)) {
        Icon(icon, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(label, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(value, style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurface)
    }
}

@Composable
private fun ConvoyDateLine(convoy: ConvoySummary, modifier: Modifier = Modifier) {
    val raw = when (convoy.status) {
        ConvoyStatus.Forming -> convoy.createdAt
        ConvoyStatus.Active -> convoy.startedAt
        ConvoyStatus.Ended -> convoy.endedAt
    }
    val millis = raw?.let { runCatching { Instant.parse(it).toEpochMilli() }.getOrNull() } ?: return
    val locale = LocalLocale.current.platformLocale
    ConvoyMetadataLine(Icons.Filled.CalendarMonth,
        DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT, locale).format(Date(millis)), modifier)
}

@Composable
private fun ConvoyMetadataLine(icon: ImageVector, text: String, modifier: Modifier = Modifier) {
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(KccSpacing.s2), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun MemberRow(member: ConvoyMember, isOwner: Boolean, onClick: (() -> Unit)?) {
    OutlinedCard(
        modifier =
            Modifier
                .fillMaxWidth()
                .then(
                    if (onClick != null) {
                        // Announce the row as a button so its tap-to-open-profile
                        // affordance reaches accessibility services.
                        Modifier.clickable(role = Role.Button, onClick = onClick)
                    } else {
                        Modifier
                    },
                ),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(KccSpacing.s3),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(KccSpacing.s3),
        ) {
            MemberAvatar(
                avatarPath = member.avatarPath,
                size = KccSpacing.s10,
                accepted = member.inviteStatus == ConvoyInviteStatus.Accepted,
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = member.displayName ?: stringResource(R.string.convoy_unknownMember),
                    style = MaterialTheme.typography.titleMedium,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Text(
                    text =
                        if (isOwner) {
                            stringResource(R.string.convoy_roleOwner)
                        } else {
                            stringResource(member.inviteStatus.labelRes())
                        },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (isOwner) {
                Icon(Icons.Filled.WorkspacePremium, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
            }
            if (onClick != null) {
                Icon(Icons.Filled.ChevronRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Shared building blocks
// ---------------------------------------------------------------------------

@Composable
private fun MemberAvatar(avatarPath: String?, size: androidx.compose.ui.unit.Dp, accepted: Boolean) {
    val context = LocalContext.current
    val url = rememberStorageImageUrl(context, avatarPath)
    val dotColor = LocalKccStatusColors.current.success
    Box(modifier = Modifier.size(size)) {
        Box(
            modifier =
                Modifier
                    .size(size)
                    .clip(CircleShape)
                    .background(MaterialTheme.colorScheme.surfaceVariant),
            contentAlignment = Alignment.Center,
        ) {
            if (url != null) {
                AsyncImage(
                    model = url,
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.size(size),
                )
            } else {
                Icon(
                    imageVector = Icons.Filled.Person,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(size * 0.6f),
                )
            }
        }
        // Green presence dot for an accepted member, ringed with the surface
        // colour so it stays legible over any avatar.
        if (accepted) {
            Box(
                modifier =
                    Modifier
                        .align(Alignment.BottomEnd)
                        .size(size * 0.3f)
                        .clip(CircleShape)
                        .background(MaterialTheme.colorScheme.surface)
                        .padding(1.dp)
                        .clip(CircleShape)
                        .background(dotColor),
            )
        }
    }
}

@Composable
private fun StatusChip(status: ConvoyStatus) {
    val statusColors = LocalKccStatusColors.current
    val (label, color) =
        when (status) {
            ConvoyStatus.Forming ->
                stringResource(R.string.convoy_statusForming) to statusColors.warning
            ConvoyStatus.Active ->
                stringResource(R.string.convoy_statusActive) to statusColors.success
            ConvoyStatus.Ended ->
                stringResource(R.string.convoy_statusEnded) to MaterialTheme.colorScheme.onSurfaceVariant
        }
    Box(
        modifier =
            Modifier
                .clip(CircleShape)
                .border(1.dp, color, CircleShape)
                .padding(horizontal = KccSpacing.s3, vertical = KccSpacing.s1),
    ) {
        Text(text = label, style = MaterialTheme.typography.labelMedium, color = color)
    }
}

@Composable
private fun SectionHeader(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.titleSmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

@Composable
private fun InfoNoticeCard(text: String) {
    Card(modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(KccSpacing.s4),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(KccSpacing.s3),
        ) {
            Icon(
                imageVector = Icons.Filled.Info,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(KccSpacing.s6),
            )
            Text(
                text = text,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/**
 * [InfoNoticeCard]'s dismissible sibling: a NEUTRAL statement of fact the member
 * can put away. Same visual register as the info card (info glyph, surface-variant
 * ink) rather than [ErrorBanner]'s error-red, because the things it carries — a
 * convoy that ended, an invite answered elsewhere — are not failures.
 */
@Composable
private fun NoticeBanner(text: String, onDismiss: () -> Unit) {
    Card(modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(KccSpacing.s4),
            verticalAlignment = Alignment.CenterVertically,
            // No arrangement: the text block takes the weight, which is what
            // pushes the dismiss control to the trailing edge. Unlike
            // [ErrorBanner] the text here is glyph + label, so it needs to be a
            // measured child rather than one that can be squeezed out by a long
            // string.
        ) {
            Row(
                modifier = Modifier.weight(1f).padding(end = KccSpacing.s3),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(KccSpacing.s3),
            ) {
                Icon(
                    imageVector = Icons.Filled.Info,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(KccSpacing.s6),
                )
                Text(
                    text = text,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.convoy_close)) }
        }
    }
}

@Composable
private fun ErrorBanner(text: String, onDismiss: () -> Unit) {
    Card(modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(KccSpacing.s4),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = text,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.padding(end = KccSpacing.s3),
            )
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.convoy_close)) }
        }
    }
}

// ---------------------------------------------------------------------------
// Pure display helpers
// ---------------------------------------------------------------------------

@Composable
private fun ConvoySummary.displayTitle(): String =
    title?.takeIf { it.isNotBlank() } ?: stringResource(R.string.convoy_untitled)

/** The owner's display name from the member list, or a neutral fallback. */
@Composable
private fun ConvoySummary.ownerDisplayName(): String =
    members.firstOrNull { it.uid == ownerUid }?.displayName
        ?: stringResource(R.string.convoy_unknownMember)

private fun ConvoyInviteStatus.labelRes(): Int =
    when (this) {
        ConvoyInviteStatus.Invited -> R.string.convoy_inviteInvited
        ConvoyInviteStatus.Accepted -> R.string.convoy_inviteAccepted
        ConvoyInviteStatus.Declined -> R.string.convoy_inviteDeclined
    }

/** The notice wording for an invite deep link that no longer leads anywhere. */
internal fun ConvoyInviteDeepLinkOutcome.messageRes(): Int =
    when (this) {
        // PENDING never reaches a notice (the invite is on screen), but the
        // mapping is total so a future caller cannot get a blank banner.
        ConvoyInviteDeepLinkOutcome.PENDING -> R.string.convoy_invitesTitle
        ConvoyInviteDeepLinkOutcome.ENDED -> R.string.convoy_inviteLinkEnded
        ConvoyInviteDeepLinkOutcome.ANSWERED -> R.string.convoy_inviteLinkAnswered
        ConvoyInviteDeepLinkOutcome.GONE -> R.string.convoy_inviteLinkGone
    }

internal fun ConvoyActionError.messageRes(): Int =
    when (this) {
        ConvoyActionError.SignedOut -> R.string.convoy_errorSignedOut
        ConvoyActionError.NotMember -> R.string.convoy_errorNotMember
        ConvoyActionError.Invalid -> R.string.convoy_errorInvalid
        ConvoyActionError.NotFound -> R.string.convoy_errorNotFound
        ConvoyActionError.NoInvitees -> R.string.convoy_errorNoInvitees
        ConvoyActionError.InviteGone -> R.string.convoy_errorInviteGone
        ConvoyActionError.CannotStart -> R.string.convoy_errorCannotStart
        ConvoyActionError.AlreadyEnded -> R.string.convoy_errorAlreadyEnded
        ConvoyActionError.LeaveFailed -> R.string.convoy_errorLeaveFailed
        ConvoyActionError.NotAllowed -> R.string.convoy_errorNotAllowed
        ConvoyActionError.NotLeader -> R.string.convoy_errorNotLeader
        ConvoyActionError.AlreadyInConvoy -> R.string.convoy_errorAlreadyInConvoy
        ConvoyActionError.MembershipUncertain -> R.string.convoy_membershipUncertainHint
        ConvoyActionError.Generic -> R.string.convoy_errorGeneric
    }
