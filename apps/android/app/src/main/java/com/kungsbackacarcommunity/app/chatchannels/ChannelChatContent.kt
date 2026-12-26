package com.kungsbackacarcommunity.app.chatchannels

import com.kungsbackacarcommunity.app.chat.*
import com.kungsbackacarcommunity.app.chat.ChatMessageBody
import com.kungsbackacarcommunity.app.chat.rememberChatDraftSendAttempt
import com.kungsbackacarcommunity.app.chat.rememberChatSendAcknowledgement
import com.kungsbackacarcommunity.app.chat.ChatCooldownNotice
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Person
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.structuralEqualityPolicy
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import com.kungsbackacarcommunity.app.R
import com.kungsbackacarcommunity.app.blocking.BlockActionStatus
import com.kungsbackacarcommunity.app.chat.ChatLinkSpans
import com.kungsbackacarcommunity.app.chat.ChatQuoteHeader
import com.kungsbackacarcommunity.app.chat.ChatReply
import com.kungsbackacarcommunity.app.chat.ChatReportReason
import com.kungsbackacarcommunity.app.chat.ChatUrlOpener
import com.kungsbackacarcommunity.app.chat.KeepPinnedToNewest
import com.kungsbackacarcommunity.app.chat.RepinToNewestOnImeRise
import com.kungsbackacarcommunity.app.chat.ReplyComposerChip
import com.kungsbackacarcommunity.app.chat.WebLinks
import com.kungsbackacarcommunity.app.chat.chatAccentTextColor
import com.kungsbackacarcommunity.app.chattime.ChatDateContext
import com.kungsbackacarcommunity.app.chattime.ChatTimeline
import com.kungsbackacarcommunity.app.chattime.ChatTimelineItem
import com.kungsbackacarcommunity.app.chattime.DaySeparatorRow
import com.kungsbackacarcommunity.app.chattime.MessageTimeText
import com.kungsbackacarcommunity.app.chattime.rememberChatDateContext
import com.kungsbackacarcommunity.app.design.KccRadius
import com.kungsbackacarcommunity.app.design.KccSpacing
import com.kungsbackacarcommunity.app.location.GeoLinks
import com.kungsbackacarcommunity.app.levels.ChatClubLine
import com.kungsbackacarcommunity.app.levels.ChatMemberLevel
import com.kungsbackacarcommunity.app.levels.LevelAvatarFrame
import com.kungsbackacarcommunity.app.levels.LevelCelebration
import com.kungsbackacarcommunity.app.levels.LocalLevelCelebration
import com.kungsbackacarcommunity.app.levels.rememberSenderBadges
import com.kungsbackacarcommunity.app.media.rememberStorageImageUrl
import com.kungsbackacarcommunity.app.moderation.BlockConfirmDialog
import com.kungsbackacarcommunity.app.moderation.ChatSurface
import com.kungsbackacarcommunity.app.moderation.MessageActionsSheet
import com.kungsbackacarcommunity.app.moderation.MessageActionsPreview
import com.kungsbackacarcommunity.app.moderation.MessageModeration
import com.kungsbackacarcommunity.app.moderation.ReportReasonDialog
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Test tag for the message input (Compose tests type into it to drive the picker). */
const val CHANNEL_INPUT_TEST_TAG = "channel-input"

/** Test tag for the @-autocomplete list; present only while a query is live. */
const val MENTION_PICKER_TEST_TAG = "mention-picker"

/** Test tag for the "you can mention at most 10" note. */
const val MENTION_CAP_TEST_TAG = "mention-cap-note"

/** Test tag for the "some mentions weren't delivered" note. */
const val MENTION_DROPPED_TEST_TAG = "mention-dropped-note"

/** Test tag for the report outcome line (shown on report Done/Failed). */
const val CHANNEL_REPORT_STATUS_TEST_TAG = "channel-report-status"

/** Test tag of one picker row (keyed by uid — display names are not unique). */
fun mentionCandidateTestTag(uid: String): String = "mention-candidate-$uid"

/**
 * ASCII unit separator, the [MentionSpansSaver] field delimiter.
 *
 * Two of the three encoded fields provably cannot contain it: a uid is
 * `[A-Za-z0-9._-]+` (the backend's own id schema, functions/src/chatchannels/
 * chat-core.ts), and an offset is decimal digits. A LABEL can — it is "@" plus a
 * display name, and the backend constrains a display name's length but not its
 * charset, so nothing stops one holding a control character. Hence the field
 * order and the bounded split in [MentionSpansSaver]: the two constrained fields
 * go first, and the unconstrained one takes the remainder.
 */
private const val MENTION_SEPARATOR = '\u001F'

/**
 * Saves the draft's mention spans across configuration change / process death,
 * alongside the draft text itself. Flattened to strings because a
 * [rememberSaveable] Bundle takes no arbitrary data classes.
 *
 * Encoded `uid<sep>start<sep>label` and split with `limit = 3`, which makes the
 * encoding TOTAL: uid and start cannot contain the separator, so the third field
 * is simply whatever remains and a label round-trips whatever it holds. The
 * obvious `uid<sep>label<sep>start` is PARTIAL — a separator anywhere in the
 * display name splits into four parts and silently drops the span, losing a
 * mention over what someone called themselves.
 *
 * A row that still doesn't round-trip is dropped — that costs a mention rather
 * than restoring a half-parsed one, and the composer re-verifies every restored
 * span against the text on the next edit regardless.
 */
internal val MentionSpansSaver: Saver<List<MentionSpan>, Any> =
    Saver(
        save = { spans ->
            ArrayList(
                spans.map { span ->
                    listOf(span.uid, span.start.toString(), span.label)
                        .joinToString(MENTION_SEPARATOR.toString())
                },
            )
        },
        restore = { saved ->
            @Suppress("UNCHECKED_CAST")
            (saved as? List<String>)?.mapNotNull { encoded ->
                val parts = encoded.split(MENTION_SEPARATOR, limit = 3)
                val start = parts.getOrNull(1)?.toIntOrNull()
                if (parts.size == 3 && start != null) {
                    MentionSpan(uid = parts[0], label = parts[2], start = start)
                } else {
                    null
                }
            }
        },
    )

/**
 * Shared group-channel chat body (community + convoy): a message list with the
 * caller's own vs others' bubbles (others carry the sender's avatar + name, since
 * a channel has an unbounded roster), an optional "load earlier" affordance at
 * the top, and a text input + send pinned to the bottom. Stateless apart from the
 * draft. Unlike the DM [ChatScreen] this is NOT wrapped in the Aero page chrome —
 * it fills whatever container the chat hub gives it (below the hub's tab row).
 *
 * Bubbles appear optimistically without waiting for the `*-post` round-trip;
 * the draft clears immediately on submission. A failed
 * bubble shows a tappable "tap to retry"
 * affordance ([onRetry]); the user's text is never lost. The caller merges its own
 * pending bubbles into [messages] via [ChannelThread.mergeWithPending].
 *
 * @MENTIONS are COMMUNITY-only, switched on by a non-empty [mentionCandidates].
 * Convoy passes none and gets no picker: per the backend, convoyChat-post accepts
 * no mentions and every convoy message stores `mentionedUids: []`, so there is
 * nothing there to pick or to highlight.
 *
 * @param mentionCandidates members the @-picker may insert (already excludes the
 *   caller). Empty disables the picker entirely.
 * @param mentionDisplayNames uid → display name for HIGHLIGHTING. Highlighting
 *   resolves only what this map contains; a mentioned uid absent from it renders
 *   unhighlighted (its member was still notified — see [MentionRendering]).
 *   Callers are expected to pass a SUPERSET of [mentionCandidates], one that
 *   still includes the caller: the picker excludes you, but being mentioned
 *   yourself must highlight, and only the caller can supply that name.
 * @param droppedMentionCount mentions the server dropped from the last send (see
 *   [ChannelChatCoordinator.droppedMentionCount]); > 0 shows one quiet note.
 * @param onViewProfile opens the read-only member profile for a sender's uid.
 *   Null (the default) leaves the sender header inert — the config-less build has
 *   no profile repository to open. Only OTHER members' messages carry a sender
 *   header at all, so the caller's own messages can never navigate here.
 * @param surface which channel this is. It decides whether the long-press action
 *   sheet's "Report message" can reach a backend
 *   ([MessageModeration.reportAvailability]) — neither channel has a report
 *   callable today, so the row is omitted. Deliberately has NO default: a caller
 *   that forgets it would silently pick some other channel's report wiring. See
 *   [MessageModeration] for the precise gap.
 * @param onBlock blocks a sender's uid. Null (the default) means blocking is
 *   unwired (config-less build), and the sheet then omits the block row.
 */
@Composable
fun ChannelChatContent(
    messages: List<ChannelMessage>,
    currentUid: String,
    loading: Boolean,
    emptyText: String,
    canLoadOlder: Boolean,
    isLoadingOlder: Boolean,
    onSend: (String, List<String>, ChannelReplyTo?) -> Unit,
    onRetry: (ChannelMessage) -> Unit,
    onLoadOlder: () -> Unit,
    surface: ChatSurface,
    modifier: Modifier = Modifier,
    // The `chatReplies` flag: gates the inline-reply entry point (long-press
    // "Svara" + the composer quote chip). Off leaves the screen exactly as before.
    chatRepliesEnabled: Boolean = false,
    mentionCandidates: List<MentionCandidate> = emptyList(),
    mentionDisplayNames: Map<String, String> = emptyMap(),
    droppedMentionCount: Int = 0,
    onDismissDroppedMentions: () -> Unit = {},
    onViewProfile: ((String) -> Unit)? = null,
    onBlock: ((String) -> Unit)? = null,
    blockStatus: BlockActionStatus = BlockActionStatus.Idle,
    onBlockDismiss: () -> Unit = {},
    // Reporting another member's message. Non-null ONLY on a surface whose report
    // callable is wired (community today; [MessageModeration.reportAvailability]
    // must agree). Null (the default, e.g. convoy) leaves the report row hidden —
    // the report picker is never shown on a surface that can't submit. Tapping
    // "Report message" opens the shared reason picker, then this fires with the
    // long-pressed message id + chosen reason.
    onReport: ((messageId: String, reason: ChatReportReason) -> Unit)? = null,
    reportStatus: ChannelReportStatus = ChannelReportStatus.Idle,
    onReportDismiss: () -> Unit = {},
    // Tapping a shared `geo:` location link in a message moves the app's OWN map
    // to that point, IN-APP — the recipient's map camera, never an external maps
    // chooser. Null (the default, and in a config-less build with no map to move)
    // renders a location link as plain, unclickable styled text.
    onShowLocationOnMap: ((latitude: Double, longitude: Double) -> Unit)? = null,
    cooldownSeconds: Int = 0,
    protectCommunity: Boolean = false,
    reactionRoomId: String = "global",
    onSendConfirmed: (suspend (String, List<String>, ChannelReplyTo?, String) -> Boolean)? = null,
    onRetryConfirmed: (suspend (ChannelMessage) -> Boolean)? = null,
    publicModeration: com.kungsbackacarcommunity.app.moderation.PublicChatModerationSession? = null,
) {
    ReactionRoomHost(ReactionRoom(if (surface == ChatSurface.ConvoyChannel) "convoy" else "community", reactionRoomId), currentUid) {
    val publicSession = publicModeration?.takeIf { surface == ChatSurface.CommunityChannel && it.uid == currentUid }
    val writingPaused = com.kungsbackacarcommunity.app.moderation.rememberPublicChatWritingPaused(publicSession)
    val reactionsEnabled = LocalReactionRoom.current?.enabled == true
    val sendScope = rememberCoroutineScope()
    val draftAttempt = rememberChatDraftSendAttempt()
    var submitting by remember { mutableStateOf(false) }
    var draftRevision by rememberSaveable { mutableLongStateOf(0L) }
    var restoredRevision by rememberSaveable { mutableLongStateOf(-1L) }
    val acknowledgement = rememberChatSendAcknowledgement(
        messages.filter { it.senderUid == currentUid && it.deliveryState == ChannelDeliveryState.Sent }
            .mapTo(mutableSetOf()) { it.id },
    )
    var draft by rememberSaveable(stateSaver = TextFieldValue.Saver) {
        mutableStateOf(TextFieldValue(""))
    }
    // The uids the picker resolved, each welded to the exact text it inserted.
    // Held beside the draft rather than inside the TextFieldValue so the entire
    // tracking model stays pure and unit-testable (see DraftMentions).
    var mentions by rememberSaveable(stateSaver = MentionSpansSaver) {
        mutableStateOf(emptyList<MentionSpan>())
    }
    var atMentionCap by rememberSaveable { mutableStateOf(false) }
    // Long-press targets are held by message ID, not by the message itself: the ID
    // is Saveable (so the sheet survives rotation), and resolving it against the
    // live list means an open sheet collapses on its own if its message leaves the
    // stream (author blocked, message moderated away) while it is showing.
    var actionsMessageId by rememberSaveable { mutableStateOf<String?>(null) }
    var blockTargetUid by rememberSaveable { mutableStateOf<String?>(null) }
    // The message the report reason picker is open for, held by id (Saveable) and
    // resolved against the live list — same convention as the action sheet, so an
    // open picker collapses if its message leaves the stream (author blocked,
    // moderated away). Null while the picker is closed.
    var reportingMessageId by rememberSaveable { mutableStateOf<String?>(null) }
    // The message being replied to, held by id (Saveable) and resolved against the
    // live list, so the composer quote chip clears itself if its target leaves the
    // stream. Only meaningful while [chatRepliesEnabled].
    var replyToId by rememberSaveable { mutableStateOf<String?>(null) }
    // Quote recovery belongs to a send attempt, independently of typed text.
    // Explicit reply choices (even the same parent again) revoke that ownership.
    var replyRevision by rememberSaveable { mutableLongStateOf(0L) }
    var restoredReplyAttemptId by rememberSaveable { mutableStateOf<String?>(null) }
    fun clearRecoveredReply(id: String?) {
        if (id != null && restoredReplyAttemptId == id) {
            replyToId = null
            restoredReplyAttemptId = null
        }
    }
    fun restoreReply(id: String, revision: Long, reply: String?) {
        if (reply != null && replyRevision == revision && replyToId == null) {
            replyToId = reply
            restoredReplyAttemptId = id
        }
    }
    // A delivered row can arrive after a refusal restored the old composer, or
    // after recreation replaced its in-memory acknowledgement tracker.
    LaunchedEffect(messages) {
        val deliveredRecovery = messages.firstOrNull {
            it.senderUid == currentUid && it.deliveryState == ChannelDeliveryState.Sent &&
                draftAttempt.owns(it.id) && draftRevision == restoredRevision &&
                draft.text.trim() == it.text &&
                MentionDraft(draft.text, mentions).sendableUids == it.mentionedUids && replyToId == it.replyTo?.messageId
        }
        if (deliveredRecovery != null) {
            draftAttempt.acknowledge(deliveredRecovery.id)
            draft = TextFieldValue(""); mentions = emptyList(); atMentionCap = false
        }
        messages.firstOrNull {
            it.senderUid == currentUid && it.deliveryState == ChannelDeliveryState.Sent &&
                it.id == restoredReplyAttemptId
        }?.let {
            draftAttempt.acknowledge(it.id)
            clearRecoveredReply(it.id)
        }
    }


    val activeQuery =
        if (mentionCandidates.isEmpty()) {
            null
        } else {
            DraftMentions.activeQuery(
                text = draft.text,
                cursor = draft.selection.start,
                selectionEnd = draft.selection.end,
                mentions = mentions,
            )
        }
    val suggestions =
        remember(mentionCandidates, activeQuery?.term) {
            activeQuery?.let { MentionCandidates.matching(mentionCandidates, it.term) }.orEmpty()
        }

    Column(
        // Inset for the IME *and* the system navigation bar (their union, so the
        // taller of the two wins rather than double-counting): with the keyboard
        // down this clears the message-input row above the Android nav bar
        // (back/home/recents or the gesture pill), and with the keyboard up it
        // lifts above the IME. Without the nav-bar half the input sat hidden
        // behind the system bar at the bottom of the chat.
        modifier =
            modifier
                .fillMaxSize()
                .windowInsetsPadding(WindowInsets.ime.union(WindowInsets.navigationBars))
                .padding(horizontal = KccSpacing.s4, vertical = KccSpacing.s2),
        verticalArrangement = Arrangement.spacedBy(KccSpacing.s2),
    ) {
        Box(modifier = Modifier.weight(1f).fillMaxWidth().testTag("channel_message_viewport")) {
            if (loading && messages.isEmpty()) {
                CircularProgressIndicator(modifier = Modifier.align(Alignment.Center))
            } else if (messages.isEmpty()) {
                Text(
                    text = emptyText,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.align(Alignment.Center),
                )
                LevelCelebration(Modifier.align(Alignment.BottomCenter))
            } else {
                ChannelMessageList(
                    protectCommunity = protectCommunity,
                    messages = messages,
                    currentUid = currentUid,
                    mentionDisplayNames = mentionDisplayNames,
                    canLoadOlder = canLoadOlder,
                    isLoadingOlder = isLoadingOlder,
                    onLoadOlder = onLoadOlder,
                    retryEnabled = cooldownSeconds == 0 && !submitting && !writingPaused,
                    onRetry = { message ->
                        if (cooldownSeconds == 0 && !submitting && !writingPaused) {
                            val confirm = onRetryConfirmed
                            if (confirm == null) onRetry(message) else {
                                submitting = true
                                val revision = draftRevision
                                val snapshot = draft
                                val oldMentions = mentions
                                val oldReply = replyToId
                                val replyRevisionAtRetry = replyRevision
                                val ownsReply = message.clientId != null &&
                                    restoredReplyAttemptId == message.clientId &&
                                    replyToId == message.replyTo?.messageId
                                val ownsDraft = draftRevision == restoredRevision && draftAttempt.owns(message.clientId) &&
                                    draft.text.trim() == message.text &&
                                    MentionDraft(draft.text, mentions).sendableUids == message.mentionedUids &&
                                    replyToId == message.replyTo?.messageId
                                if (ownsDraft) {
                                    draft = TextFieldValue(""); mentions = emptyList()
                                    atMentionCap = false
                                }
                                if (ownsReply) clearRecoveredReply(message.clientId)
                                sendScope.launch {
                                    try {
                                        val id = message.clientId
                                        if (id != null) {
                                            acknowledgement.track(id) {
                                                draftAttempt.acknowledge(id)
                                                if (ownsDraft && draftRevision == revision && draft == snapshot &&
                                                    mentions == oldMentions && replyToId == oldReply) {
                                                    draft = TextFieldValue(""); mentions = emptyList()
                                                }
                                                clearRecoveredReply(id)
                                            }
                                        }
                                        if (confirm(message)) {
                                            if (id != null) acknowledgement.acknowledge(id)
                                        } else if (id != null && acknowledgement.pendingId == id) {
                                            if (ownsDraft && draftRevision == revision && draft.text.isEmpty()) {
                                                draft = snapshot; mentions = oldMentions
                                            }
                                            if (ownsReply) restoreReply(id, replyRevisionAtRetry, oldReply)
                                        }
                                    } finally { submitting = false }
                                }
                            }
                        }
                    },
                    onViewProfile = onViewProfile,
                    ownMessageActionsEnabled = chatRepliesEnabled || publicSession?.adminCandidate == true,
                    onShowLocationOnMap = onShowLocationOnMap,
                    // Long-press opens the shared context menu. It opens whenever
                    // there is ANY action to offer: Reply (on any message, incl.
                    // your own, while the flag is on) OR a moderation action on
                    // another member's message (block/report). With replies off and
                    // no moderation action available it does nothing, as before.
                    onMessageLongPress = { message ->
                        val moderationActions =
                            MessageModeration.canActOn(message.senderUid, currentUid) &&
                                MessageModeration.hasActions(
                                    canBlock = onBlock != null,
                                    // Report only counts as an available action when the
                                    // route wired a submit lambda too — otherwise its row
                                    // is hidden and long-press would open an empty sheet.
                                    reportAvailability =
                                        if (onReport != null) {
                                            MessageModeration.reportAvailability(surface)
                                        } else {
                                            com.kungsbackacarcommunity.app.moderation
                                                .ReportAvailability.BackendMissing
                                        },
                                )
                        if (reactionsEnabled || chatRepliesEnabled || moderationActions || publicSession?.adminCandidate == true) {
                            actionsMessageId = message.id
                        }
                    },
                )
            }
        }

        if (blockStatus == BlockActionStatus.Failed) {
            Text(
                text = stringResource(R.string.blocking_errorGeneric),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.error,
            )
        }
        if (blockStatus == BlockActionStatus.Done) {
            Text(
                text = stringResource(R.string.blocking_blockSuccess),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.chatAccentTextColor(MaterialTheme.colorScheme.background),
            )
        }

        // Report outcome, on its own status line (a report never blocks sending).
        // A brief confirmation on success, a graceful retry-able message on failure;
        // both are transient banners the route clears.
        if (reportStatus == ChannelReportStatus.Failed) {
            Text(
                text = stringResource(R.string.chat_reportError),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.testTag(CHANNEL_REPORT_STATUS_TEST_TAG),
            )
        }
        if (reportStatus == ChannelReportStatus.Done) {
            Text(
                text = stringResource(R.string.chat_reportSubmitted),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.chatAccentTextColor(MaterialTheme.colorScheme.background),
                modifier = Modifier.testTag(CHANNEL_REPORT_STATUS_TEST_TAG),
            )
        }

        // The message posted; only some mentions didn't reach anyone. That's a
        // note, not an error — hence onSurfaceVariant rather than error colour.
        if (droppedMentionCount > 0) {
            Text(
                text = stringResource(R.string.channel_mentionsNotDelivered),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.testTag(MENTION_DROPPED_TEST_TAG),
            )
        }

        if (atMentionCap) {
            Text(
                // Formatted from the constant, never spelled out in the copy: the
                // cap mirrors the backend's MAX_MESSAGE_MENTIONS, and a sentence
                // carrying its own literal would drift the moment that moves.
                text = stringResource(R.string.channel_mentionLimit, MAX_MESSAGE_MENTIONS),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.testTag(MENTION_CAP_TEST_TAG),
            )
        }

        if (activeQuery != null && suggestions.isNotEmpty()) {
            MentionPicker(
                suggestions = suggestions,
                onPick = { candidate ->
                    when (
                        val result =
                            DraftMentions.insert(
                                draft = MentionDraft(draft.text, mentions),
                                query = activeQuery,
                                candidate = candidate,
                            )
                    ) {
                        is MentionInsertResult.Inserted -> {
                            draftRevision++
                            mentions = result.draft.mentions
                            draft =
                                TextFieldValue(
                                    text = result.draft.text,
                                    selection = TextRange(result.cursor),
                                )
                            atMentionCap = false
                        }
                        // The one rule the server hard-rejects on, so the user
                        // gets a sentence instead of a failed send.
                        MentionInsertResult.AtCap -> atMentionCap = true
                    }
                },
            )
        }

        // Resolve the reply target against the LIVE list: a target that has left
        // the stream (moderated away, paged out) simply clears the chip. The
        // client-side quote snapshot is built once so both send paths (the Send
        // button and a quick-emoji tap) attach the same one; the delivered
        // document carries the server's authoritative snapshot.
        val replyTarget =
            if (chatRepliesEnabled) messages.firstOrNull { it.id == replyToId } else null
        LaunchedEffect(replyToId, replyTarget == null, loading) {
            if (replyToId != null && replyTarget == null && !loading) {
                replyRevision++
                replyToId = null
                restoredReplyAttemptId = null
            }
        }
        val replySnapshot =
            replyTarget?.let {
                ChannelReplyTo(
                    messageId = it.id,
                    senderUid = it.senderUid,
                    senderDisplayName = it.senderDisplayName,
                    textPreview = ChatReply.quotePreview(it.text),
                )
            }
        if (replyTarget != null) {
            ReplyComposerChip(
                authorName =
                    replyTarget.senderDisplayName
                        ?: stringResource(R.string.channel_unknownSender),
                preview = replySnapshot?.textPreview.orEmpty(),
                onCancel = {
                    draftRevision++; replyRevision++
                    replyToId = null; restoredReplyAttemptId = null
                },
            )
        }

        // Move the submitted snapshot out of the composer before any network work.
        // Delivery stays visible in the existing pending/failed bubble. Only restore
        // a rejected snapshot when the user has not started another draft meanwhile.
        fun submit(text: String, clearDraft: Boolean) {
            if (writingPaused) return
            if (submitting || cooldownSeconds > 0 || !ChannelThread.isSendable(text)) return
            val submittedDraft = draft
            val revision = draftRevision
            val submittedMentions = mentions
            val submittedReply = replyToId
            val submittedReplyRevision = ++replyRevision
            restoredReplyAttemptId = null
            // This submission does not own an earlier automatically restored text draft.
            restoredRevision = -1L
            val picked = if (clearDraft) MentionDraft(text, mentions).sendableUids else emptyList()
            if (clearDraft) {
                draft = TextFieldValue("")
                mentions = emptyList()
                atMentionCap = false
            }
            replyToId = null
            val confirm = onSendConfirmed
            if (confirm == null) {
                onSend(text, picked, replySnapshot)
            } else {
                val id = draftAttempt.idFor(text, replySnapshot?.messageId, picked)
                acknowledgement.track(id) {
                    draftAttempt.acknowledge(id)
                    // A listener may confirm delivery after a transport failure restored
                    // this snapshot. Clear only that untouched recovery, never a new edit.
                    if (clearDraft && draftRevision == revision && draft.text == submittedDraft.text &&
                        mentions == submittedMentions) {
                        draft = TextFieldValue(""); mentions = emptyList(); atMentionCap = false
                    }
                    clearRecoveredReply(id)
                }
                submitting = true
                sendScope.launch {
                    try {
                        if (confirm(text, picked, replySnapshot, id)) {
                            acknowledgement.acknowledge(id)
                        } else if (acknowledgement.pendingId == id) {
                            if (clearDraft && draftRevision == revision && draft.text.isEmpty()) {
                                draft = submittedDraft
                                mentions = submittedMentions
                                restoredRevision = revision
                            }
                            if (draftRevision == revision) restoreReply(id, submittedReplyRevision, submittedReply)
                        }
                    } finally { submitting = false }
                }
            }
        }
        com.kungsbackacarcommunity.app.moderation.PublicChatPauseNotice(publicSession?.pause, writingPaused)
        ChatCooldownNotice(cooldownSeconds)
        ChannelChatComposer(
            draft = draft,
            onValueChange = update@ { updated ->
                if (updated.text.length > CHANNEL_MESSAGE_MAX_LENGTH) return@update
                // Re-anchor the recorded uids against the edited text BEFORE
                // accepting it. A mention only survives while the exact text
                // the picker inserted still stands where it was inserted; an
                // edit that touches (or might have touched) it drops it back
                // to plain text rather than let the uid drift onto whatever
                // the user typed there instead.
                if (updated.text != draft.text) {
                    draftRevision++
                    mentions =
                        DraftMentions.onTextChanged(
                            draft = MentionDraft(draft.text, mentions),
                            newText = updated.text,
                        ).mentions
                    atMentionCap = false
                    if (droppedMentionCount > 0) onDismissDroppedMentions()
                }
                draft = updated
            },
            onSend = { submit(draft.text, clearDraft = true) },
            onQuickEmoji = { submit(it, clearDraft = false) },
            canSend = ChannelThread.isSendable(draft.text) && cooldownSeconds == 0 && !submitting && !writingPaused,
            quickEmojiEnabled = cooldownSeconds == 0 && !submitting && !writingPaused,
            placeholder = stringResource(R.string.channel_inputPlaceholder),
            sendLabel = stringResource(R.string.channel_send),
            inputModifier = Modifier.testTag(CHANNEL_INPUT_TEST_TAG),
        )
    }

    // Resolve the long-pressed message against the LIVE list, so a sheet whose
    // message vanished (its author was blocked, it was moderated away) closes
    // itself rather than acting on a message that is no longer there.
    val actionsMessage = messages.firstOrNull { it.id == actionsMessageId }
    if (actionsMessage != null) {
        // Moderation actions apply only to ANOTHER member's message; the sheet can
        // now also open on your own (for Reply), so block/report are gated here.
        val canModerate = MessageModeration.canActOn(actionsMessage.senderUid, currentUid)
        MessageActionsSheet(
            publicModeration = publicSession,
            publicTarget = publicSession?.let { com.kungsbackacarcommunity.app.moderation.PublicChatTarget("community", actionsMessage.id, expectedAuthorUid = actionsMessage.senderUid) },
            memberName = actionsMessage.senderDisplayName,
            preview = MessageActionsPreview(actionsMessage.senderDisplayName, actionsMessage.text),
            canReply = chatRepliesEnabled,
            onReply = {
                draftRevision++; replyRevision++
                restoredReplyAttemptId = null
                replyToId = actionsMessage.id
                actionsMessageId = null
            },
            canBlock = onBlock != null && canModerate,
            // Wired only when the surface's report callable is live AND the route
            // handed down a submit lambda — otherwise the row stays hidden rather
            // than opening a picker that can't submit.
            reportAvailability =
                if (canModerate && onReport != null) {
                    MessageModeration.reportAvailability(surface)
                } else {
                    com.kungsbackacarcommunity.app.moderation.ReportAvailability.BackendMissing
                },
            onBlock = {
                actionsMessageId = null
                blockTargetUid = actionsMessage.senderUid
            },
            // Reporting is a two-step confirm: the sheet closes and the shared reason
            // picker opens for this message; the actual submit fires on a reason pick.
            onReport = {
                reportingMessageId = actionsMessage.id
                actionsMessageId = null
            },
            onDismiss = { actionsMessageId = null },
        )
    }

    // The reason picker for a report in progress, resolved against the LIVE list so
    // it closes itself if its message leaves the stream. Only reachable on a surface
    // that passed [onReport] (the report row is hidden otherwise).
    val reportingMessage = messages.firstOrNull { it.id == reportingMessageId }
    if (reportingMessage != null && onReport != null) {
        ReportReasonDialog(
            onSelect = { reason ->
                val id = reportingMessage.id
                reportingMessageId = null
                onReport(id, reason)
            },
            onDismiss = {
                reportingMessageId = null
                // Clear any lingering Done/Failed banner from a prior report when the
                // user backs out of a new one (mirrors EventChatScreen).
                onReportDismiss()
            },
        )
    }

    val blockTarget = blockTargetUid
    if (blockTarget != null) {
        BlockConfirmDialog(
            memberName = messages.firstOrNull { it.senderUid == blockTarget }?.senderDisplayName,
            onConfirm = {
                blockTargetUid = null
                onBlock?.invoke(blockTarget)
            },
            onDismiss = {
                blockTargetUid = null
                onBlockDismiss()
            },
        )
    }
    }
}

/**
 * The @-autocomplete list, shown directly above the input while a query is live.
 *
 * The surface carries its own label: it otherwise appears unannounced, and a list
 * that materialises silently over the composer is exactly what a screen-reader
 * user has no way to discover. Each row's label is merged up from its
 * display-name [Text] by the clickable, so the rows announce as themselves.
 */
@Composable
private fun MentionPicker(
    suggestions: List<MentionCandidate>,
    onPick: (MentionCandidate) -> Unit,
) {
    val pickerLabel = stringResource(R.string.channel_mentionPicker)
    Surface(
        color = MaterialTheme.colorScheme.surfaceVariant,
        shape = androidx.compose.foundation.shape.RoundedCornerShape(KccRadius.md),
        modifier =
            Modifier
                .fillMaxWidth()
                .testTag(MENTION_PICKER_TEST_TAG)
                .semantics { contentDescription = pickerLabel },
    ) {
        LazyColumn(modifier = Modifier.heightIn(max = 200.dp)) {
            items(suggestions, key = { it.uid }) { candidate ->
                Row(
                    modifier =
                        Modifier
                            .fillMaxWidth()
                            // Role.Button so it announces as actionable, matching
                            // the sender-header affordances on this screen.
                            .clickable(role = Role.Button) { onPick(candidate) }
                            .testTag(mentionCandidateTestTag(candidate.uid))
                            .padding(horizontal = KccSpacing.s4, vertical = KccSpacing.s3),
                    horizontalArrangement = Arrangement.spacedBy(KccSpacing.s3),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    // Decorative: the display name sits right next to it, and the
                    // row's clickable merges that name up as the row's own label.
                    SenderAvatar(avatarPath = candidate.avatarPath, contentDescription = null)
                    Text(
                        text = candidate.displayName,
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

/** Shared chronological presentation; callers retain their own authorization and send/paging contracts. */
@Composable
internal fun ChannelMessageList(
    messages: List<ChannelMessage>,
    currentUid: String,
    mentionDisplayNames: Map<String, String>,
    canLoadOlder: Boolean,
    isLoadingOlder: Boolean,
    onLoadOlder: () -> Unit,
    onRetry: (ChannelMessage) -> Unit,
    onViewProfile: ((String) -> Unit)?,
    ownMessageActionsEnabled: Boolean,
    onShowLocationOnMap: ((latitude: Double, longitude: Double) -> Unit)?,
    onMessageLongPress: (ChannelMessage) -> Unit,
    modifier: Modifier = Modifier,
    retryEnabled: Boolean = true,
    protectCommunity: Boolean = false,
) {
    val dates = rememberChatDateContext()
    // Day separators are inserted by pure logic over the WHOLE list (see
    // ChatTimeline) — including after an older page is prepended, which is what
    // keeps the pagination seam from growing a duplicate or losing a heading.
    val groups = remember(messages, dates.zone, protectCommunity) {
        if (protectCommunity) CommunityMessageGroups.build(messages, dates.zone)
        else messages.map { CommunityMessageGroup(listOf(it)) }
    }
    var expandedGroups by rememberSaveable { mutableStateOf(emptyList<String>()) }
    val timeline = remember(groups, dates.zone) {
        ChatTimeline.build(groups, dates.zone, id = { it.id }, timestampMillis = { it.messages.first().createdAtMillis })
    }
    val listState = rememberLazyListState()
    // On open, JUMP straight to the newest message; thereafter follow new messages
    // down to the bottom, but only when it won't fight a reader scrolled up into
    // history. Targets the LazyColumn's last item directly (totalItemsCount - 1),
    // so day separators and the optional "load older" header need no offset
    // bookkeeping here. Shared with the DM thread and event chat.
    val newest = messages.lastOrNull()
    KeepPinnedToNewest(
        listState = listState,
        newestMessageId = newest?.id,
        isOwnNewestMessage = newest?.senderUid == currentUid,
        newestItemKey = groups.lastOrNull()?.let { "msg-${it.id}" },
        requireVisibleTail = protectCommunity,
    )

    // Keyboard just came up: the viewport shrank from the bottom, so re-pin the
    // newest message — shared with the DM thread and event chat so the three
    // surfaces cannot drift apart.
    RepinToNewestOnImeRise(listState, requireVisibleTail = protectCommunity)

    // Tapping a reply's quote header scrolls to and briefly highlights the ORIGINAL
    // message — but only when it is still in the loaded window; a quoted parent
    // that has expired or paged out simply does nothing (the snapshot on the reply
    // still renders). The highlight clears itself after a moment.
    val scope = rememberCoroutineScope()
    var highlightedId by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(highlightedId) {
        if (highlightedId != null) {
            delay(1500)
            highlightedId = null
        }
    }
    val headerOffset = if (canLoadOlder || isLoadingOlder) 1 else 0
    val onQuoteTap: (String) -> Unit = { parentId ->
        val index =
            ChatReply.indexOfMessage(timeline, parentId) { item ->
                (item as? ChatTimelineItem.Message)?.message?.messages?.firstOrNull { it.id == parentId }?.id.orEmpty()
            }
        if (index != null) {
            groups.firstOrNull { group -> group.messages.any { it.id == parentId } }?.let {
                if (it.id !in expandedGroups) expandedGroups = expandedGroups + it.id
            }
            scope.launch {
                listState.animateScrollToItem((index + headerOffset).coerceAtLeast(0))
                highlightedId = parentId
            }
        }
    }

    Box(modifier.fillMaxSize()) {
    LazyColumn(
        state = listState,
        modifier = Modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(KccSpacing.s2),
    ) {
        if (canLoadOlder || isLoadingOlder) {
            item(key = "load-older") {
                Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                    if (isLoadingOlder) {
                        CircularProgressIndicator(modifier = Modifier.size(24.dp))
                    } else {
                        TextButton(
                            onClick = onLoadOlder,
                            colors = ButtonDefaults.textButtonColors(
                                contentColor = MaterialTheme.colorScheme.chatAccentTextColor(MaterialTheme.colorScheme.background),
                            ),
                        ) {
                            Text(stringResource(R.string.channel_loadOlder))
                        }
                    }
                }
            }
        }
        items(timeline, key = { it.key }) { item ->
            when (item) {
                is ChatTimelineItem.DaySeparator -> DaySeparatorRow(date = item.date, dates = dates)
                is ChatTimelineItem.Message -> {
                    val group = item.message
                    val expanded = group.id in expandedGroups || group.messages.any { it.id == highlightedId }
                    val visible = if (expanded) group.messages else group.messages.takeLast(2)
                    Column(verticalArrangement = Arrangement.spacedBy(KccSpacing.s1)) {
                        if (group.messages.size > 2) {
                            TextButton(
                                onClick = {
                                    expandedGroups = if (expanded) expandedGroups - group.id else expandedGroups + group.id
                                },
                                modifier = Modifier.testTag("community-group-toggle-${group.id}"),
                            ) {
                                Text(if (expanded) stringResource(R.string.chat_flood_show_less) else
                                    stringResource(R.string.chat_flood_more_from,
                                        group.messages.first().senderDisplayName ?: stringResource(R.string.channel_unknownSender),
                                        group.messages.size - 2))
                            }
                        }
                        visible.forEachIndexed { index, message ->
                            androidx.compose.runtime.key(message.id) {
                                ChannelMessageRow(
                                    message = message,
                                    isOwn = message.senderUid == currentUid,
                                    showSender = index == 0,
                                    collapsedBodyLines = if (protectCommunity) 4 else 8,
                                    mentionDisplayNames = mentionDisplayNames,
                                    dates = dates,
                                    onViewProfile = onViewProfile,
                                    onShowLocationOnMap = onShowLocationOnMap,
                                    onRetry = { onRetry(message) },
                                    retryEnabled = retryEnabled,
                                    onLongPress = { onMessageLongPress(message) },
                                    ownMessageActionsEnabled = ownMessageActionsEnabled,
                                    highlighted = message.id == highlightedId,
                                    onQuoteTap = onQuoteTap,
                                )
                            }
                        }

                    }
                }
            }
        }
    }
        CelebrateInMessageGap(listState, Modifier.align(Alignment.BottomCenter))
    }
}

@Composable
private fun CelebrateInMessageGap(listState: LazyListState, modifier: Modifier) {
    if (LocalLevelCelebration.current == null) return

    val requiredGap = with(LocalDensity.current) { (78.dp * fontScale).roundToPx() }
    // Lazy list layout info changes on each measure. Only invalidate the
    // overlay when the amount of free space crosses the visibility threshold.
    val hasSpace by remember(listState, requiredGap) {
        derivedStateOf(structuralEqualityPolicy()) {
            val layout = listState.layoutInfo
            val last = layout.visibleItemsInfo.lastOrNull()
            last != null && !listState.isScrollInProgress &&
                layout.viewportEndOffset - (last.offset + last.size) >= requiredGap
        }
    }
    if (hasSpace) LevelCelebration(modifier)
}

@Composable
private fun ChannelMessageRow(
    message: ChannelMessage,
    isOwn: Boolean,
    mentionDisplayNames: Map<String, String>,
    dates: ChatDateContext,
    onViewProfile: ((String) -> Unit)?,
    onShowLocationOnMap: ((latitude: Double, longitude: Double) -> Unit)?,
    onRetry: () -> Unit,
    onLongPress: () -> Unit,
    ownMessageActionsEnabled: Boolean,
    highlighted: Boolean,
    onQuoteTap: (String) -> Unit,
    retryEnabled: Boolean,
    showSender: Boolean = true,
    collapsedBodyLines: Int = 8,
) {
    if (message.systemEvent == "epic_crown_claimed") {
        Column(
            modifier = Modifier.fillMaxWidth().padding(vertical = KccSpacing.s2),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(stringResource(R.string.channel_epicSystem), style = MaterialTheme.typography.labelSmall)
            TextButton(onClick = { onViewProfile?.invoke(message.senderUid) }, enabled = onViewProfile != null) {
                Text(message.senderDisplayName ?: stringResource(R.string.channel_unknownSender))
            }
            Text(stringResource(R.string.channel_epicCaught), style = MaterialTheme.typography.bodyMedium)
            MessageTimeText(millis = message.createdAtMillis, dates = dates)
        }
        return
    }
    val bringIntoView = remember { BringIntoViewRequester() }
    LaunchedEffect(highlighted) {
        if (highlighted) bringIntoView.bringIntoView()
    }
    if (isOwn) {
        // The time sits on the line ABOVE the bubble, aligned to the bubble's own
        // (right) edge. Your own messages carry no sender header, so this line is
        // the counterpart of the sender-name line on an incoming message — which
        // keeps the stamp in the same place on every message in the thread.
        Column(
            modifier = Modifier.fillMaxWidth().bringIntoViewRequester(bringIntoView),
            horizontalAlignment = Alignment.End,
        ) {
            MessageTimeText(millis = message.createdAtMillis, dates = dates)
            // Own bubbles expose long-press only when the route offers an action:
            // channel replies, or Club's moderator-only hide action.
            ChannelBubble(
                collapsedBodyLines = collapsedBodyLines,
                message = message,
                isOwn = true,
                mentionDisplayNames = mentionDisplayNames,
                onShowLocationOnMap = onShowLocationOnMap,
                onLongPress = onLongPress.takeIf { ownMessageActionsEnabled || LocalReactionRoom.current?.enabled == true },
                highlighted = highlighted,
                onQuoteTap = onQuoteTap,
            )
            // Delivery status sits under your OWN optimistic bubbles only. A
            // delivered (server-sourced) message is [ChannelDeliveryState.Sent] and
            // shows nothing. Mirrors the DM thread's status line.
            OwnDeliveryStatus(message = message, onRetry = onRetry, retryEnabled = retryEnabled)
        }
        return
    }
    // Incoming message: avatar + sender name above the bubble (group context).
    // Tapping the sender (avatar or name) opens their read-only profile; the
    // BUBBLE's tap stays free, and its LONG-press opens the moderation sheet. A
    // malformed message can carry a blank senderUid, which would open a dead
    // profile route, so the affordance is only wired for a resolvable sender.
    val openProfile =
        onViewProfile?.takeIf { message.senderUid.isNotBlank() }?.let {
            { it(message.senderUid) }
        }
    val senderName = message.senderDisplayName ?: stringResource(R.string.channel_unknownSender)
    val badges = if (showSender) rememberSenderBadges(message.senderUid) else null
    Row(
        modifier = Modifier.fillMaxWidth().bringIntoViewRequester(bringIntoView),
        horizontalArrangement = Arrangement.spacedBy(KccSpacing.s2),
    ) {
        if (showSender) LevelAvatarFrame(badges?.level, compact = true) { SenderAvatar(
            avatarPath = message.senderAvatarPath,
            // The avatar image is decorative while inert — the sender name sits
            // right next to it — but once it becomes a button it has to carry its
            // own label, or screen readers focus an unlabeled button. The label is
            // merged up from the image by the clickable below.
            contentDescription =
                if (openProfile != null) {
                    stringResource(R.string.channel_openSenderProfile, senderName)
                } else {
                    null
                },
            // Announce the sender as a button to screen readers — without the role
            // it reads as a plain image/text and the tap-to-open-profile
            // affordance is invisible to accessibility services.
            modifier =
                if (openProfile != null) {
                    Modifier.clickable(role = Role.Button, onClick = openProfile)
                } else {
                    Modifier
                },
        ) }
        else Spacer(Modifier.size(48.dp))
        Column(Modifier.weight(1f)) {
            // Sender name and time share the header line above the bubble, the
            // conventional group-chat header. Only the NAME is the profile tap
            // target — the time is inert, so a mis-tap can't navigate.
            if (showSender) Row(
                horizontalArrangement = Arrangement.spacedBy(KccSpacing.s2),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = senderName,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.chatAccentTextColor(MaterialTheme.colorScheme.background),
                    modifier = Modifier.weight(1f, fill = false).then(
                        if (openProfile != null) Modifier.clickable(role = Role.Button, onClick = openProfile)
                        else Modifier,
                    ),
                )
                ChatMemberLevel(badges)
                MessageTimeText(millis = message.createdAtMillis, dates = dates)
            }
            if (showSender) ChatClubLine(badges?.clubBadge)
            ChannelBubble(
                collapsedBodyLines = collapsedBodyLines,
                message = message,
                isOwn = false,
                mentionDisplayNames = mentionDisplayNames,
                onShowLocationOnMap = onShowLocationOnMap,
                onLongPress = onLongPress,
                highlighted = highlighted,
                onQuoteTap = onQuoteTap,
            )
        }
    }
}

/**
 * Delivery-status line under the caller's OWN optimistic bubble: "Sending…" while
 * in flight, and a failure reason on failure — tappable to retry when the failure
 * is transient ([ChannelSendError.isRetryable]). A delivered
 * [ChannelDeliveryState.Sent] message shows nothing. Mirrors dm/ChatScreen.
 */
@Composable
private fun OwnDeliveryStatus(message: ChannelMessage, onRetry: () -> Unit, retryEnabled: Boolean) {
    when (message.deliveryState) {
        ChannelDeliveryState.Sending ->
            Text(
                text = stringResource(R.string.channel_statusSending),
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        ChannelDeliveryState.Failed -> {
            val retryable = message.sendError?.isRetryable ?: true
            Text(
                // Retryable (transient) failures invite a resend; terminal ones
                // (signed out / not a member / cannot deliver) show the specific
                // reason instead of a "retry" that would just fail.
                text =
                    if (retryable) {
                        stringResource(R.string.channel_statusFailedRetry)
                    } else {
                        stringResource(message.sendError!!.messageRes())
                    },
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.error,
                modifier =
                    if (retryable) {
                        // clickable BEFORE padding so the whole padded area is the
                        // tap target; the resend reuses the SAME idempotency key so
                        // it never double-posts.
                        Modifier.clickable(enabled = retryEnabled, role = Role.Button, onClick = onRetry)
                            .padding(vertical = KccSpacing.s2)
                    } else {
                        Modifier
                    },
            )
        }
        ChannelDeliveryState.Sent -> Unit
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ChannelBubble(
    message: ChannelMessage,
    isOwn: Boolean,
    mentionDisplayNames: Map<String, String>,
    onShowLocationOnMap: ((latitude: Double, longitude: Double) -> Unit)?,
    onLongPress: (() -> Unit)?,
    highlighted: Boolean = false,
    onQuoteTap: (String) -> Unit = {},
    collapsedBodyLines: Int = 8,
) {
    val reactionRoom = LocalReactionRoom.current
    Column {
    val bubbleColor =
        if (isOwn) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surface
    val textColor =
        if (isOwn) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurface
    // Highlight from the message's OWN stored mentionedUids — the set the server
    // ACCEPTED. A uid it dropped isn't in there, so its text renders plain, which
    // is exactly what it now is.
    val mentionColor =
        if (isOwn) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.chatAccentTextColor()
    // A shared `geo:` link renders as a single tappable chip. Coloured like a
    // mention (so it reads as "special" against the bubble) but UNDERLINED, so it
    // reads as tappable rather than merely emphasised.
    val linkColor =
        if (isOwn) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.chatAccentTextColor()
    val linkLabel = stringResource(R.string.channel_locationLink)
    // Detection depends only on WHETHER a map-move handler exists, so the body is
    // keyed on that boolean rather than the lambda's (per-recomposition) identity —
    // otherwise every message's AnnotatedString would rebuild on each recompose.
    // The listener captures the handler that was current when the body was built;
    // its behaviour (move the map to a fixed point) is stable, so a captured-but-
    // slightly-stale handler is harmless.
    val canShowLocation = onShowLocationOnMap != null
    // Tapping an auto-linkified http/https URL opens it in the phone's DEFAULT
    // browser (an ACTION_VIEW intent the OS resolves), guarded against a missing
    // browser. The handler captures the (stable) context, so it is deliberately
    // NOT a remember key below — only the message content drives a rebuild.
    val context = LocalContext.current
    val onOpenUrl: (String) -> Unit = remember(context) { { url -> ChatUrlOpener.open(context, url) } }
    val body =
        remember(
            message.text,
            message.mentionedUids,
            mentionDisplayNames,
            mentionColor,
            linkColor,
            linkLabel,
            canShowLocation,
        ) {
            annotateMessageBody(
                text = message.text,
                mentionedUids = message.mentionedUids,
                displayNames = mentionDisplayNames,
                mentionColor = mentionColor,
                linkColor = linkColor,
                linkLabel = linkLabel,
                onShowLocationOnMap = onShowLocationOnMap,
                onOpenUrl = onOpenUrl,
            )
        }
    val bubbleShape = androidx.compose.foundation.shape.RoundedCornerShape(
        topStart = KccRadius.lg, topEnd = KccRadius.lg,
        bottomStart = if (isOwn) KccRadius.lg else KccSpacing.s1,
        bottomEnd = if (isOwn) KccSpacing.s1 else KccRadius.lg)
    Surface(
        color = bubbleColor,
        shape = bubbleShape,
        modifier =
            Modifier.then(reactionAnchor(message.id, onLongPress))
                .widthIn(max = 320.dp)
                // Keep a comfortable long-press target even for a short reply.
                .heightIn(min = 48.dp)
                // A brief outline while this message is the tap-to-scroll target of
                // a quote header, so the reader's eye lands on the original.
                .then(
                    if (highlighted) {
                        Modifier.border(
                            2.dp,
                            if (isOwn) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.primary,
                            bubbleShape,
                        )
                    } else {
                        Modifier
                    },
                )
                .then(
                    if (onLongPress != null || reactionRoom?.enabled == true) {
                        // combinedClickable, not pointerInput: it announces the
                        // long-press to accessibility services as a custom action,
                        // so the context menu (Reply + moderation) is reachable
                        // without a physical long-press. onClick is a deliberate
                        // no-op — the bubble has no tap action; only the sender
                        // header navigates and only the quote header scrolls.
                        Modifier.combinedClickable(onLongClick = { openReactionActions(reactionRoom, message.id, onLongPress) }, onClick = {})
                    } else {
                        Modifier
                    },
                ),
    ) {
        // Bubble layout is [optional quote header] · [text] · [reserved reactions
        // row]: the pieces stack in a Column so the message-REACTIONS fast-follow
        // is purely additive — a reactions row slots in after the text with no
        // change to the quote header or the text above it.
        Column(
            modifier = Modifier.padding(horizontal = KccSpacing.s4, vertical = KccSpacing.s2),
            verticalArrangement = Arrangement.spacedBy(KccSpacing.s1, Alignment.CenterVertically),
        ) {
            message.replyTo?.let { reply ->
                ChatQuoteHeader(
                    authorName =
                        reply.senderDisplayName?.takeIf { it.isNotBlank() }
                            ?: stringResource(R.string.channel_unknownSender),
                    preview = reply.textPreview,
                    isOwn = isOwn,
                    onClick = { onQuoteTap(reply.messageId) },
                )
            }
            ChatMessageBody(
                collapsedMaxLines = collapsedBodyLines,
                messageId = message.id,
                text = body,
                style = MaterialTheme.typography.bodyLarge,
                color = textColor,
                textAlign = TextAlign.Start,
            )
            // Reserved slot for the future message-reactions row (a reactions
            // fast-follow attaches here, keyed off this message's stable id).
        }
    }
    if (message.deliveryState == ChannelDeliveryState.Sent) MessageReactionChips(message.id, message.reactionCounts)
    }
}

/**
 * [text] with each accepted mention emphasised AND each shared `geo:` location
 * link turned into a single tappable chip.
 *
 * Mentions: the stored message carries uids and no offsets, so [MentionRendering]
 * maps them back onto spans by matching "@displayName" — see its KDoc for what an
 * unresolvable uid or a duplicated display name does (both are cosmetic; neither
 * affects who was notified).
 *
 * Location links: [GeoLinks.findAll] detects the `geo:lat,lng` tokens (the SAME
 * parser the clipboard writer uses, so the two can never disagree) and each is
 * replaced by a [linkLabel] chip carrying a [LinkAnnotation.Clickable]. Tapping
 * it calls [onShowLocationOnMap] — an IN-APP camera move, never an external maps
 * intent. When [onShowLocationOnMap] is null (no map to move) links are not
 * detected at all, so the raw token renders as plain text. A malformed or
 * out-of-range token is not returned by [GeoLinks.findAll], so it likewise stays
 * plain text and can never move the map to a garbage coordinate.
 *
 * Web links: [WebLinks.findAll] detects each `http://`/`https://` URL a user pasted
 * and it becomes a tappable span (the URL text itself, styled + underlined) that
 * opens the phone's default browser via [onOpenUrl]. Only http/https are ever
 * detected — dangerous schemes (`tel:`, `intent:`, `javascript:`, `file:`) never
 * become links — and nothing opens without an explicit tap.
 *
 * Mentions (`@`), location links (`geo:`) and web links (`http(s)://`) are matched
 * independently and their ranges are NOT guaranteed disjoint — a pasted URL can
 * contain a `geo:`-looking substring in its path that [GeoLinks] also flags — so
 * [ChatLinkSpans.nonOverlapping] reconciles the three sets into one strictly
 * non-overlapping, ascending list (the outer URL wins) before rendering. The append
 * loop then only ever advances, so nothing is duplicated or misordered.
 */
private sealed interface BodySpan {
    val range: IntRange

    data class Mention(override val range: IntRange) : BodySpan

    data class Geo(override val range: IntRange, val latitude: Double, val longitude: Double) :
        BodySpan

    data class Web(override val range: IntRange, val url: String) : BodySpan
}

private fun annotateMessageBody(
    text: String,
    mentionedUids: List<String>,
    displayNames: Map<String, String>,
    mentionColor: Color,
    linkColor: Color,
    linkLabel: String,
    onShowLocationOnMap: ((latitude: Double, longitude: Double) -> Unit)?,
    onOpenUrl: (String) -> Unit,
): AnnotatedString {
    val spans = buildList<BodySpan> {
        if (onShowLocationOnMap != null) {
            GeoLinks.findAll(text).forEach {
                add(BodySpan.Geo(it.range, it.link.latitude, it.link.longitude))
            }
        }
        WebLinks.findAll(text).forEach { add(BodySpan.Web(it.range, it.link.url)) }
        MentionRendering.highlightRanges(text, mentionedUids, displayNames).forEach {
            add(BodySpan.Mention(it))
        }
    }.let { ChatLinkSpans.nonOverlapping(it) { span -> span.range } }
    if (spans.isEmpty()) return AnnotatedString(text)

    val linkStyles =
        TextLinkStyles(
            style =
                SpanStyle(
                    color = linkColor,
                    fontWeight = FontWeight.SemiBold,
                    textDecoration = TextDecoration.Underline,
                ),
        )

    return buildAnnotatedString {
        var index = 0
        for (span in spans) {
            if (span.range.first > index) append(text.substring(index, span.range.first))
            when (span) {
                is BodySpan.Geo ->
                    withLink(
                        LinkAnnotation.Clickable(
                            tag = "geo",
                            styles = linkStyles,
                            linkInteractionListener = {
                                onShowLocationOnMap?.invoke(span.latitude, span.longitude)
                            },
                        ),
                    ) {
                        append(linkLabel)
                    }

                is BodySpan.Web ->
                    withLink(
                        LinkAnnotation.Url(
                            url = span.url,
                            styles = linkStyles,
                            linkInteractionListener = { onOpenUrl(span.url) },
                        ),
                    ) {
                        append(span.url)
                    }

                is BodySpan.Mention ->
                    withStyle(SpanStyle(color = mentionColor, fontWeight = FontWeight.SemiBold)) {
                        append(text.substring(span.range.first, span.range.last + 1))
                    }
            }
            index = span.range.last + 1
        }
        if (index < text.length) append(text.substring(index))
    }
}

@Composable
private fun SenderAvatar(
    avatarPath: String?,
    contentDescription: String?,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val url = rememberStorageImageUrl(context, avatarPath)
    Box(
        // The caller's modifier (the tap-to-open-profile clickable) is applied
        // AFTER the clip, so the touch ripple is clipped to the circular avatar
        // rather than painting a square behind it.
        modifier =
            Modifier
                .size(48.dp)
                .clip(CircleShape)
                .then(modifier)
                .background(MaterialTheme.colorScheme.surfaceVariant),
        contentAlignment = Alignment.Center,
    ) {
        if (url != null) {
            AsyncImage(
                model = url,
                contentDescription = contentDescription,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            Icon(
                imageVector = Icons.Filled.Person,
                contentDescription = contentDescription,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(20.dp),
            )
        }
    }
}

/** The `channel.*` send-error string for a mapped [ChannelSendError]. */
private fun ChannelSendError.messageRes(): Int =
    when (this) {
        ChannelSendError.SignedOut -> R.string.channel_sendErrorSignedOut
        ChannelSendError.NotMember -> R.string.channel_sendErrorNotMember
        ChannelSendError.Invalid -> R.string.channel_sendErrorInvalid
        ChannelSendError.CannotDeliver -> R.string.channel_sendErrorCannotDeliver
        ChannelSendError.Generic -> R.string.channel_sendErrorGeneric
    }
