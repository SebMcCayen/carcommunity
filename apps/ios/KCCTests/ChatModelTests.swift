import XCTest

@testable import KCC

/// Pure model/logic tests for the chat channels — tolerant decoding, thread
/// merges, unread derivation, block filtering, and the convoy-list projection.
/// No Firebase; every rule mirrors Android's `ChatChannels.kt` /
/// `ConvoyChatRepository.kt` / `ConvoyRowFormat.kt` pure objects.
final class ChatModelTests: XCTestCase {

    // MARK: - parseMessage tolerant decoding

    func testParseMessageReadsAllFields() {
        let message = ChannelResponseParser.parseMessage([
            "id": "m1",
            "senderUid": "u1",
            "text": "hi",
            "senderDisplayName": "Ada",
            "senderAvatarPath": "avatars/u1.jpg",
            "createdAt": "2026-08-29T10:00:00Z",
            "mentionedUids": ["u2", "u2", "", "u3"],
            "clientId": "c1",
        ])
        XCTAssertEqual(message?.id, "m1")
        XCTAssertEqual(message?.senderUid, "u1")
        XCTAssertEqual(message?.text, "hi")
        XCTAssertEqual(message?.senderDisplayName, "Ada")
        XCTAssertEqual(message?.senderAvatarPath, "avatars/u1.jpg")
        XCTAssertEqual(message?.mentionedUids, ["u2", "u3"])  // deduped, blanks dropped
        XCTAssertEqual(message?.clientId, "c1")
        XCTAssertNotNil(message?.createdAt)
        XCTAssertEqual(message?.createdAtIso, "2026-08-29T10:00:00Z")
    }

    func testParseMessageDropsRowWithMissingOrBlankIdOrSender() {
        XCTAssertNil(ChannelResponseParser.parseMessage(["senderUid": "u1", "text": "x"]))
        XCTAssertNil(ChannelResponseParser.parseMessage(["id": "", "senderUid": "u1"]))
        XCTAssertNil(ChannelResponseParser.parseMessage(["id": "m1", "senderUid": ""]))
        XCTAssertNil(ChannelResponseParser.parseMessage(["id": "m1"]))
        XCTAssertNil(ChannelResponseParser.parseMessage("not a map"))
    }

    func testParseMessageDegradesTextToEmptyAndKeepsUnparseableDate() {
        let message = ChannelResponseParser.parseMessage([
            "id": "m1", "senderUid": "u1", "createdAt": "not-a-date",
        ])
        XCTAssertEqual(message?.text, "")
        XCTAssertNil(message?.createdAt)  // unparseable → nil instant, message kept
        // Regression: the raw invalid string must NOT be kept as createdAtIso —
        // it would otherwise be usable as a pagination cursor and cause an
        // avoidable loadOlder(before:) backend reject.
        XCTAssertNil(message?.createdAtIso)
        XCTAssertNil(message?.senderDisplayName)
        XCTAssertEqual(message?.mentionedUids, [])
    }

    /// Parity guard: community/convoy channels carry NO moderation-state field
    /// (the `visible → auto_hidden → removed` machine is Event-chat only). A doc
    /// that happens to carry one still decodes normally and is NOT hidden
    /// client-side — the only client-side hiding is blocking. Mirrors Android's
    /// `ChannelMessage`, which decodes no moderation field.
    func testMessagesIgnoreAnyModerationStateField() {
        let message = ChannelResponseParser.parseMessage([
            "id": "m1", "senderUid": "u1", "text": "hi", "moderationState": "auto_hidden",
        ])
        XCTAssertNotNil(message)
        XCTAssertEqual(message?.text, "hi")
    }

    // MARK: - parseReplyTo

    func testParseReplyToRequiresMessageIdAndSender() {
        let reply = ChannelResponseParser.parseReplyTo([
            "messageId": "p1", "senderUid": "u9", "senderDisplayName": "Bo", "textPreview": "prev",
        ])
        XCTAssertEqual(reply?.messageId, "p1")
        XCTAssertEqual(reply?.senderUid, "u9")
        XCTAssertEqual(reply?.textPreview, "prev")

        XCTAssertNil(ChannelResponseParser.parseReplyTo(["messageId": "p1"]))  // no sender
        XCTAssertNil(ChannelResponseParser.parseReplyTo(["senderUid": "u9"]))  // no messageId
        XCTAssertNil(ChannelResponseParser.parseReplyTo(nil))
    }

    // MARK: - parsePostSuccess / parseMessagesPage

    func testParsePostSuccessNeedsMessageId() {
        if case .sent(let id, let mentions) = ChannelResponseParser.parsePostSuccess([
            "messageId": "m5", "mentionedUids": ["u2"],
        ]) {
            XCTAssertEqual(id, "m5")
            XCTAssertEqual(mentions, ["u2"])
        } else {
            XCTFail("expected sent")
        }
        XCTAssertEqual(ChannelResponseParser.parsePostSuccess([:]), .failed(.generic))
        XCTAssertEqual(ChannelResponseParser.parsePostSuccess(["messageId": ""]), .failed(.generic))
    }

    func testParseMessagesPageReadsCursorAndHasMore() {
        let page = ChannelResponseParser.parseMessagesPage([
            "messages": [
                ["id": "m1", "senderUid": "u1", "createdAt": "2026-08-29T10:00:00Z"],
                ["id": "", "senderUid": "u1"],  // dropped
            ],
            "nextBefore": "2026-08-29T09:00:00Z",
            "hasMore": true,
        ])
        XCTAssertEqual(page.messages.count, 1)
        XCTAssertEqual(page.nextBefore, "2026-08-29T09:00:00Z")
        XCTAssertTrue(page.hasMore)

        let empty = ChannelResponseParser.parseMessagesPage([:])
        XCTAssertEqual(empty.messages, [])
        XCTAssertNil(empty.nextBefore)
        XCTAssertFalse(empty.hasMore)
    }

    // MARK: - ChannelThread

    func testIsSendableEnforcesTrimAndLength() {
        XCTAssertFalse(ChannelThread.isSendable("   "))
        XCTAssertTrue(ChannelThread.isSendable("  hi  "))
        XCTAssertTrue(ChannelThread.isSendable(String(repeating: "x", count: channelMessageMaxLength)))
        XCTAssertFalse(ChannelThread.isSendable(String(repeating: "x", count: channelMessageMaxLength + 1)))
    }

    func testMergeDeduplicatesLiveWinsAndSortsChronologically() {
        let older = [msg("a", secs: 100), msg("b", secs: 200)]
        let live = [msg("b", secs: 200, text: "edited"), msg("c", secs: 300)]
        let merged = ChannelThread.merge(older: older, live: live)
        XCTAssertEqual(merged.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(merged.first { $0.id == "b" }?.text, "edited")  // live copy wins
    }

    func testMergeSortsNilDateLast() {
        let merged = ChannelThread.merge(
            older: [msg("late", secs: nil), msg("a", secs: 100)],
            live: []
        )
        XCTAssertEqual(merged.map(\.id), ["a", "late"])
    }

    func testMergeWithPendingDropsReconciledBubble() {
        let live = [msg("c1", secs: 500)]  // delivered doc whose id == the clientId
        let pending = [pendingBubble("c1"), pendingBubble("c2")]
        let merged = ChannelThread.mergeWithPending(older: [], live: live, pending: pending)
        XCTAssertEqual(Set(merged.map(\.id)), ["c1", "c2"])
        // The reconciled c1 keeps the server copy (delivery state sent), c2 stays pending.
        XCTAssertEqual(merged.first { $0.id == "c1" }?.deliveryState, .sent)
        XCTAssertEqual(merged.first { $0.id == "c2" }?.deliveryState, .sending)
    }

    func testOldestCursorIsEarliestIso() {
        let cursor = ChannelThread.oldestCursor([msg("b", secs: 200), msg("a", secs: 100)])
        XCTAssertEqual(cursor, msg("a", secs: 100).createdAtIso)
    }

    /// Regression: a same-instant tie must resolve deterministically (by id,
    /// the same total order the merge sorts by) rather than `min` being free
    /// to return either candidate depending on element order.
    func testOldestCursorTieBreaksById() {
        let earliest = msg("a", secs: 100)
        let tied1 = msg("z", secs: 200)
        let tied2 = msg("m", secs: 200)
        XCTAssertEqual(
            ChannelThread.oldestCursor([tied1, tied2, earliest]),
            earliest.createdAtIso)
        // Among two messages at the SAME instant, "a" beats "b" is well
        // defined by the shared total order, not by array position.
        let a = msg("a", secs: 100)
        let b = msg("b", secs: 100)
        XCTAssertEqual(ChannelThread.oldestCursor([b, a]), a.createdAtIso)
        XCTAssertEqual(ChannelThread.oldestCursor([a, b]), a.createdAtIso)
    }

    func testHasUnread() {
        let mine = msg("m", secs: 100, sender: "me")
        let theirs = msg("t", secs: 100, sender: "you")
        XCTAssertFalse(ChannelThread.hasUnread(newest: nil, callerUid: "me", lastReadAt: nil))
        XCTAssertFalse(ChannelThread.hasUnread(newest: mine, callerUid: "me", lastReadAt: nil))
        XCTAssertTrue(ChannelThread.hasUnread(newest: theirs, callerUid: "me", lastReadAt: nil))
        XCTAssertFalse(
            ChannelThread.hasUnread(
                newest: theirs, callerUid: "me",
                lastReadAt: Date(timeIntervalSince1970: 200)))
        XCTAssertTrue(
            ChannelThread.hasUnread(
                newest: theirs, callerUid: "me",
                lastReadAt: Date(timeIntervalSince1970: 50)))
    }

    func testUnreadCountCountsOthersAfterMarker() {
        let window = [
            msg("a", secs: 100, sender: "you"),
            msg("b", secs: 200, sender: "me"),
            msg("c", secs: 300, sender: "you"),
            msg("d", secs: nil, sender: "you"),  // no date → not counted
        ]
        XCTAssertEqual(
            ChannelThread.unreadCount(
                window: window, callerUid: "me",
                lastReadAt: Date(timeIntervalSince1970: 150)),
            1)  // only c
        XCTAssertEqual(ChannelThread.unreadCount(window: window, callerUid: "me", lastReadAt: nil), 2)  // a + c
    }

    func testAnyConvoyUnread() {
        let latest = ["x": Date(timeIntervalSince1970: 300), "y": Date(timeIntervalSince1970: 100)]
        let read = ["x": Date(timeIntervalSince1970: 200), "y": Date(timeIntervalSince1970: 100)]
        XCTAssertTrue(ChannelThread.anyConvoyUnread(latestByConvoy: latest, lastReadByConvoy: read))
        // caught up on x, and a convoy with no marker is unread:
        let read2 = ["x": Date(timeIntervalSince1970: 400)]
        XCTAssertTrue(ChannelThread.anyConvoyUnread(latestByConvoy: latest, lastReadByConvoy: read2))  // y has no marker
        XCTAssertFalse(
            ChannelThread.anyConvoyUnread(
                latestByConvoy: ["x": Date(timeIntervalSince1970: 100)],
                lastReadByConvoy: ["x": Date(timeIntervalSince1970: 200)]))
    }

    // MARK: - Blocking

    func testFilterHiddenAuthorsDropsBlockedBothDirections() {
        let messages = [msg("a", secs: 1, sender: "friend"), msg("b", secs: 2, sender: "blocked")]
        let filtered = ChatBlockVisibility.filterHiddenAuthors(messages, hidden: ["blocked"])
        XCTAssertEqual(filtered.map(\.id), ["a"])
        XCTAssertEqual(ChatBlockVisibility.filterHiddenAuthors(messages, hidden: []).count, 2)
    }

    func testNewestVisibleSkipsHiddenAuthors() {
        // newest-first window
        let window = [msg("b", secs: 2, sender: "blocked"), msg("a", secs: 1, sender: "friend")]
        XCTAssertEqual(ChatBlockVisibility.newestVisible(window, hidden: ["blocked"])?.id, "a")
        XCTAssertNil(ChatBlockVisibility.newestVisible(window, hidden: ["blocked", "friend"]))
    }

    // MARK: - ChannelErrorMapper

    func testMapSend() {
        XCTAssertEqual(ChannelErrorMapper.mapSend(.unauthenticated), .signedOut)
        XCTAssertEqual(ChannelErrorMapper.mapSend(.permissionDenied), .notMember)
        XCTAssertEqual(ChannelErrorMapper.mapSend(.invalidArgument), .invalid)
        XCTAssertEqual(ChannelErrorMapper.mapSend(.failedPrecondition), .cannotDeliver)
        XCTAssertEqual(ChannelErrorMapper.mapSend(.notFound), .cannotDeliver)
        XCTAssertEqual(ChannelErrorMapper.mapSend(.other), .generic)
        XCTAssertTrue(ChannelSendError.generic.isRetryable)
        XCTAssertFalse(ChannelSendError.cannotDeliver.isRetryable)
    }

    func testReportReasonWireStrings() {
        XCTAssertEqual(ChatReportReason.hateOrAbuse.wire, "hate_or_abuse")
        XCTAssertEqual(ChatReportReason.unsafeDriving.wire, "unsafe_driving")
        XCTAssertEqual(ChatReportReason.allCases.map(\.wire).count, 6)
    }

    // MARK: - Convoy-list projection

    func testChatEligibleConvoysKeepsOnlyAcceptedViewer() {
        let convoys = ConvoyChatMapper.chatEligibleConvoys([
            "convoys": [
                [
                    "convoyId": "c1", "status": "active", "title": "Trip",
                    "viewer": ["inviteStatus": "accepted"],
                    "members": [
                        ["inviteStatus": "accepted", "displayName": "Ada"],
                        ["inviteStatus": "accepted", "displayName": "Bo"],
                        ["inviteStatus": "invited", "displayName": "Cy"],
                    ],
                    "createdAt": "2026-08-01T10:00:00Z",
                ],
                [  // viewer not accepted → dropped
                    "convoyId": "c2", "status": "active",
                    "viewer": ["inviteStatus": "invited"],
                ],
                ["status": "active", "viewer": ["inviteStatus": "accepted"]],  // no id → dropped
            ]
        ])
        XCTAssertEqual(convoys.count, 1)
        let c1 = convoys[0]
        XCTAssertEqual(c1.convoyId, "c1")
        XCTAssertEqual(c1.title, "Trip")
        XCTAssertEqual(c1.memberCount, 2)  // accepted only
        XCTAssertEqual(c1.memberNames, ["Ada", "Bo"])
        XCTAssertNotNil(c1.createdAt)
    }

    func testChatEligibleConvoysFallsBackToMemberUidsCount() {
        let convoys = ConvoyChatMapper.chatEligibleConvoys([
            "convoys": [
                [
                    "convoyId": "c1", "status": "forming",
                    "viewer": ["inviteStatus": "accepted"],
                    "memberUids": ["u1", "u2", "u3"],
                ]
            ]
        ])
        XCTAssertEqual(convoys.first?.memberCount, 3)
        XCTAssertNil(convoys.first?.title)  // absent title → nil
    }

    // MARK: - Convoy row format

    func testGroupSplitsOngoingVsPastNewestFirst() {
        let convoys = [
            ChatConvoy(convoyId: "a", status: "active", memberCount: 1, createdAt: Date(timeIntervalSince1970: 100)),
            ChatConvoy(convoyId: "e1", status: "ended", memberCount: 1, createdAt: Date(timeIntervalSince1970: 200)),
            ChatConvoy(convoyId: "e2", status: "ended", memberCount: 1, createdAt: Date(timeIntervalSince1970: 300)),
            ChatConvoy(convoyId: "f", status: "forming", memberCount: 1, createdAt: Date(timeIntervalSince1970: 50)),
        ]
        let grouped = ConvoyRowFormat.group(convoys)
        XCTAssertEqual(grouped.ongoing.map(\.convoyId), ["a", "f"])  // newest-first
        XCTAssertEqual(grouped.past.map(\.convoyId), ["e2", "e1"])  // newest-first
    }

    func testPhase() {
        XCTAssertEqual(ConvoyRowFormat.phase(status: "ended"), .past)
        XCTAssertEqual(ConvoyRowFormat.phase(status: "active"), .ongoing)
        XCTAssertEqual(ConvoyRowFormat.phase(status: "forming"), .ongoing)
    }

    func testMemberLabelTruncatesAndCountsOverflow() {
        let label = ConvoyRowFormat.memberLabel(names: [" Ada ", "Bo", "", "Cy", "Di"])
        XCTAssertEqual(label.shownNames, ["Ada", "Bo"])
        XCTAssertEqual(label.overflow, 2)  // Cy, Di (blank dropped)
        XCTAssertEqual(ConvoyRowFormat.memberLabel(names: []).shownNames, [])
    }

    // MARK: - Tab order

    func testChatTabOrderIsLoadBearing() {
        XCTAssertEqual(ChatTab.allCases, [.community, .convoys, .friends, .club])
        XCTAssertEqual(ChatTab.community.rawValue, 0)
        XCTAssertEqual(ChatTab.club.rawValue, 3)
        XCTAssertEqual(ChatTab.defaultTab, .community)
        XCTAssertTrue(ChatTab.community.isImplemented)
        XCTAssertTrue(ChatTab.convoys.isImplemented)
        XCTAssertTrue(ChatTab.friends.isImplemented)
        XCTAssertTrue(ChatTab.club.isImplemented)
    }

    // MARK: - Fixtures

    private func msg(
        _ id: String,
        secs: TimeInterval?,
        sender: String = "u1",
        text: String = "t"
    ) -> ChannelMessage {
        let date = secs.map { Date(timeIntervalSince1970: $0) }
        return ChannelMessage(
            id: id, senderUid: sender, text: text,
            createdAt: date, createdAtIso: date.map(ChannelTime.isoString))
    }

    private func pendingBubble(_ clientId: String) -> ChannelMessage {
        ChannelMessage(
            id: clientId, senderUid: "me", text: "pending",
            createdAt: Date(timeIntervalSince1970: 500), clientId: clientId, deliveryState: .sending)
    }
}


extension ChatModelTests {
    func testCommunityGroupingPreservesOrderAndBreaksAtSenderWindowAndFailure() {
        func message(_ id: String, _ sender: String = "a", _ seconds: Double = 0,
                     _ state: ChannelDeliveryState = .sent) -> ChannelMessage {
            ChannelMessage(id: id, senderUid: sender, text: id,
                           createdAt: Date(timeIntervalSince1970: 1_700_000_000 + seconds), deliveryState: state)
        }
        let messages = [message("a"), message("b", "a", 5), message("c", "a", 10),
                        message("other", "b", 11), message("d", "a", 12),
                        message("late", "a", 43), message("failed", "a", 44, .failed)]
        let groups = CommunityMessageGroups.build(messages)
        XCTAssertEqual(groups.map { $0.messages.map(\.id) }, [["a", "b", "c"], ["other"], ["d"], ["late"], ["failed"]])
        XCTAssertEqual(groups.flatMap(\.messages), messages)
    }

    func testCommunityGroupingBreaksAtLocalMidnightAndUnknownTimestamp() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let midnight = ChannelTime.parseIso("2026-11-04T23:59:59Z")!
        let messages = [ChannelMessage(id: "a", senderUid: "a", text: "a", createdAt: midnight),
                        ChannelMessage(id: "b", senderUid: "a", text: "b", createdAt: midnight.addingTimeInterval(1)),
                        ChannelMessage(id: "c", senderUid: "a", text: "c")]
        XCTAssertEqual(CommunityMessageGroups.build(messages, calendar: calendar).count, 3)
    }

    func testChatRateLimitValidatesPublicMetadataAndBoundsDurations() {
        let limit = ChatRateLimit.parse(["reason": "chat-rate-limited", "retryAfterMs": 5000,
                                        "blockedUntilMillis": 15000, "serverNowMillis": 10000])
        XCTAssertEqual(limit?.retryAfterMs, 5000)
        XCTAssertEqual(limit?.blockedUntilMillis, 15000)
        for invalid in [true, -1, 1.5, Double.infinity, "5000"] as [Any] {
            XCTAssertNil(ChatRateLimit.parse(["reason": "chat-rate-limited", "retryAfterMs": invalid]))
        }
        XCTAssertNil(ChatRateLimit.parse(["reason": "other", "retryAfterMs": 5000]))
        XCTAssertEqual(ChatRateLimit.parse(["reason": "chat-rate-limited", "retryAfterMs": 900000])?.retryAfterMs, 600000)
    }

    @MainActor
    func testSharedPauseCannotBeExtendedOrRearmedByTheSameServerDeadline() {
        var now: TimeInterval = 10
        let gate = ChatSendCooldown(elapsed: { now })
        let limit = ChatRateLimit(retryAfterMs: 5000, blockedUntilMillis: 15000, serverNowMillis: 10000)
        gate.apply(limit)
        now = 12
        gate.apply(limit)
        XCTAssertEqual(gate.remainingSeconds, 3)
        now = 16
        gate.apply(limit)
        XCTAssertFalse(gate.isBlocked)
        XCTAssertTrue(ChatSendCooldowns.forUser("account-a") === ChatSendCooldowns.forUser("account-a"))
        XCTAssertFalse(ChatSendCooldowns.forUser("account-a") === ChatSendCooldowns.forUser("account-b"))
    }
}

final class MessageReactionModelTests: XCTestCase {
    func testFrequencyRankingUsesCountThenRecencyAndStableID() {
        XCTAssertEqual(MessageReactionParser.ranking([
            "a": ReactionUsage(count: 10, lastUsed: 0), "b": ReactionUsage(count: 3, lastUsed: 10),
            "c": ReactionUsage(count: 3, lastUsed: 20), "d": ReactionUsage(count: 1, lastUsed: 200)
        ]), ["a", "c", "b", "d"])
    }
    func testCountsRejectIdentityTextAndInvalidNumbers() {
        XCTAssertEqual(MessageReactionParser.counts([
            "1f44d": 2, "2764-fe0f": 3, "victim": 100, "1f602": 1.5,
            "1f60a": -1, "1f451": 0, "1f680": Int64.max, "1f603": true
        ]), ["1f44d": 2, "2764-fe0f": 3])
        XCTAssertEqual(MessageReactionParser.counts(nil), [:])
    }
    func testChannelAndPrivatePaginationPreserveCounts() {
        let raw: [String: Any] = ["id": "m", "senderUid": "a", "text": "fixture", "reactionCounts": ["1f44d": 2]]
        XCTAssertEqual(ChannelResponseParser.parseMessage(raw)?.reactionCounts, ["1f44d": 2])
        XCTAssertEqual(DmResponseParser.parseMessage(raw)?.reactionCounts, ["1f44d": 2])
        XCTAssertEqual(ChannelResponseParser.parseMessage(["id": "m", "senderUid": "a"])?.reactionCounts, [:])
    }
    @MainActor func testLocalHistoryIsAccountIsolatedAndNotSharedAcrossUIDs() {
        let first = ReactionLocalHistory.store(uid: "reaction-unit-first"), second = ReactionLocalHistory.store(uid: "reaction-unit-second")
        first.clear(); second.clear(); first.record("1f44d"); first.save()
        XCTAssertEqual(first.usage["1f44d"]?.count, 1)
        XCTAssertNil(second.usage["1f44d"])
        first.clear(); second.clear()
    }
}


@MainActor
final class MessageReactionOptimisticTests: XCTestCase {
    @MainActor private final class Remote {
        var mutation: CheckedContinuation<MessageReactionConfirmation, any Error>?
        var read: CheckedContinuation<[String: MessageReactionChoice], any Error>?
        var operation: String?
        var expectedVersion: Int?
        var desired: String?
        func set(_ id: String, emoji: String?, version: Int, operation: String) async throws -> MessageReactionConfirmation {
            self.operation = operation; expectedVersion = version; desired = emoji
            return try await withCheckedThrowingContinuation { mutation = $0 }
        }
        func get(_ ids: [String]) async throws -> [String: MessageReactionChoice] {
            try await withCheckedThrowingContinuation { read = $0 }
        }
        func resolve(_ emoji: String?, counts: [String: Int]) {
            mutation?.resume(returning: MessageReactionConfirmation(choice: MessageReactionChoice(emojiID: emoji, version: 2), counts: counts))
            mutation = nil
        }
    }
    private func makeStore(_ remote: Remote) -> MessageReactionStore {
        let store = MessageReactionStore(room: MessageReactionRoom(scope: "community", roomID: "test"), uid: UUID().uuidString,
            sessionIsCurrent: { true }, readOverride: { try await remote.get($0) },
            setOverride: { try await remote.set($0, emoji: $1, version: $2, operation: $3) })
        store.enabled = true
        return store
    }
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for reaction request", file: file, line: line)
    }
    func testColdChipUsesFetchedVersionAndDoesNotLockOtherMessages() async {
        let remote = Remote()
        let store = makeStore(remote)
        store.register("m", counts: ["1f44d": 2, "1f602": 1])
        store.select("m"); store.choose("1f44d")
        XCTAssertNil(store.selectedID)
        XCTAssertEqual(store.displayedCounts("m", fallback: [:])["1f44d"], 3)
        XCTAssertNil(store.history.cached(store.room, id: "m"))
        await waitUntil { remote.read != nil }
        store.register("b", counts: [:])
        store.own["b"] = MessageReactionChoice(emojiID: nil, version: 0)
        store.react("b", "1f602")
        await waitUntil { remote.mutation != nil }
        remote.resolve("1f602", counts: ["1f602": 1])
        await waitUntil { store.own["b"]?.version == 2 }
        XCTAssertTrue(store.busy)
        remote.read?.resume(returning: ["m": MessageReactionChoice(emojiID: "1f602", version: 1)])
        remote.read = nil
        await waitUntil { remote.mutation != nil }
        XCTAssertEqual(remote.expectedVersion, 1)
        XCTAssertEqual(store.displayedCounts("m", fallback: [:]), ["1f44d": 3])
        remote.resolve("1f44d", counts: ["1f44d": 3])
        await waitUntil { !store.busy }
        store.stop(); store.history.clear()
    }

    func testRepeatedChipTapQueuesRemovalAfterConfirmation() async {
        let remote = Remote()
        let store = makeStore(remote)
        store.register("m", counts: ["1f44d": 2])
        store.own["m"] = MessageReactionChoice(emojiID: nil, version: 1)
        store.react("m", "1f44d")
        await waitUntil { remote.mutation != nil }
        store.react("m", "1f44d")
        XCTAssertEqual(store.displayedCounts("m", fallback: [:]), ["1f44d": 2])
        remote.resolve("1f44d", counts: ["1f44d": 3])
        await waitUntil { remote.mutation != nil }
        XCTAssertEqual(remote.expectedVersion, 2)
        XCTAssertNil(remote.desired)
        remote.resolve(nil, counts: ["1f44d": 2])
        await waitUntil { !store.busy }
        XCTAssertNil(store.own["m"]?.emojiID)
        store.stop(); store.history.clear()
    }

    func testAddChangeAndRemovalAppearBeforeServerCompletes() async {
        let cases: [(String?, String?, [String: Int], [String: Int])] = [
            (nil, "1f44d", [:], ["1f44d": 1]),
            ("1f44d", "2764-fe0f", ["1f44d": 2], ["1f44d": 1, "2764-fe0f": 1]),
            ("1f44d", "1f44d", ["1f44d": 1], [:])
        ]
        for (before, tapped, initial, expected) in cases {
            let remote = Remote()
            let subject = makeStore(remote)
            subject.register("m", counts: initial)
            subject.own["m"] = MessageReactionChoice(emojiID: before, version: 1)
            subject.select("m"); subject.picker = true; subject.choose(tapped)
            XCTAssertEqual(subject.displayedCounts("m", fallback: initial), expected)
            XCTAssertEqual(subject.own["m"]?.emojiID, before == tapped ? nil : tapped)
            XCTAssertNil(subject.selectedID)
            XCTAssertFalse(subject.picker)
            XCTAssertTrue(subject.busy)
            // An old listener snapshot must not undo the optimistic value.
            subject.register("m", counts: initial)
            XCTAssertEqual(subject.displayedCounts("m", fallback: initial), expected)
            await waitUntil { remote.mutation != nil }
            remote.resolve(before == tapped ? nil : tapped, counts: expected)
            await waitUntil { !subject.busy }
            XCTAssertEqual(subject.displayedCounts("m", fallback: initial), expected)
            // The old snapshot may repeat after acknowledgment.
            subject.register("m", counts: initial)
            XCTAssertEqual(subject.displayedCounts("m", fallback: initial), expected)
            subject.register("m", counts: expected)
            XCTAssertEqual(subject.own["m"]?.emojiID, before == tapped ? nil : tapped)
            subject.stop(); subject.history.clear()
        }
    }
    func testRejectedReactionRollsBackLatestSnapshotAndReopensRetry() async {
        let remote = Remote()
        let subject = makeStore(remote)
        subject.register("m", counts: ["1f44d": 1])
        subject.own["m"] = MessageReactionChoice(emojiID: nil, version: 1)
        subject.select("m"); subject.choose("2764-fe0f")
        subject.register("m", counts: ["1f44d": 3])
        await waitUntil { remote.mutation != nil }
        remote.mutation?.resume(throwing: NSError(domain: "transport", code: -1)); remote.mutation = nil
        await waitUntil { !subject.busy }
        XCTAssertEqual(subject.displayedCounts("m", fallback: [:]), ["1f44d": 3])
        XCTAssertNil(subject.own["m"])
        XCTAssertEqual(subject.selectedID, "m")
        XCTAssertTrue(subject.failed)
        subject.stop(); subject.history.clear()
    }
    func testLateOwnReadCannotReplaceOptimisticOrConfirmedChoice() async {
        let remote = Remote()
        let store = makeStore(remote)
        store.register("m", counts: [:])
        await waitUntil { remote.read != nil }
        store.own["m"] = MessageReactionChoice(emojiID: nil, version: 1)
        store.select("m"); store.choose("1f44d")
        remote.read?.resume(returning: ["m": MessageReactionChoice(emojiID: nil, version: 1)]); remote.read = nil
        await waitUntil { remote.mutation != nil }
        XCTAssertEqual(store.own["m"]?.emojiID, "1f44d")
        remote.resolve("1f44d", counts: ["1f44d": 1])
        await waitUntil { !store.busy }
        XCTAssertEqual(store.own["m"]?.emojiID, "1f44d")
        // A coalesced snapshot can skip the response's exact count map.
        store.register("m", counts: ["1f44d": 4])
        XCTAssertEqual(store.displayedCounts("m", fallback: [:]), ["1f44d": 4])
        store.stop(); store.history.clear()
    }
    func testListenerAdvancingBeforeResponseKeepsNewestAggregate() async {
        let remote = Remote()
        let subject = makeStore(remote)
        subject.register("m", counts: [:])
        subject.own["m"] = MessageReactionChoice(emojiID: nil, version: 1)
        subject.select("m"); subject.choose("1f44d")
        subject.register("m", counts: ["1f44d": 4])
        await waitUntil { remote.mutation != nil }
        remote.resolve("1f44d", counts: ["1f44d": 1])
        await waitUntil { !subject.busy }
        XCTAssertEqual(subject.displayedCounts("m", fallback: [:]), ["1f44d": 4])
        XCTAssertEqual(subject.own["m"]?.emojiID, "1f44d")
        subject.stop(); subject.history.clear()
    }
    func testListenerReturningToOriginalCountsStillWinsOverOlderResponse() async {
        let remote = Remote()
        let subject = makeStore(remote)
        subject.register("m", counts: ["2764-fe0f": 1])
        subject.own["m"] = MessageReactionChoice(emojiID: nil, version: 1)
        subject.select("m"); subject.choose("2764-fe0f")
        subject.register("m", counts: ["2764-fe0f": 2])
        subject.register("m", counts: ["2764-fe0f": 1])
        await waitUntil { remote.mutation != nil }
        remote.resolve("2764-fe0f", counts: ["2764-fe0f": 2])
        await waitUntil { !subject.busy }
        XCTAssertEqual(subject.displayedCounts("m", fallback: [:]), ["2764-fe0f": 1])
        XCTAssertEqual(subject.own["m"]?.emojiID, "2764-fe0f")
        subject.stop(); subject.history.clear()
    }
    func testRemountedRowPreservesPendingAddChangeAndRemovalBeforeResponse() async {
        let cases: [(String?, String?, [String: Int], [String: Int])] = [
            (nil, "1f44d", [:], ["1f44d": 1]),
            ("1f44d", "2764-fe0f", ["1f44d": 2], ["1f44d": 1, "2764-fe0f": 1]),
            ("1f44d", "1f44d", ["1f44d": 1], [:])
        ]
        for (before, tapped, initial, expected) in cases {
            let remote = Remote()
            let subject = makeStore(remote)
            subject.register("m", counts: initial)
            subject.own["m"] = MessageReactionChoice(emojiID: before, version: 1)
            subject.select("m"); subject.picker = true; subject.choose(tapped)
            subject.unregister("m"); subject.register("m", counts: initial)
            XCTAssertEqual(subject.displayedCounts("m", fallback: initial), expected)
            XCTAssertNotNil(subject.own["m"])
            XCTAssertEqual(subject.own["m"]?.emojiID, before == tapped ? nil : tapped)
            XCTAssertNil(subject.selectedID)
            XCTAssertFalse(subject.picker)
            XCTAssertTrue(subject.busy)
            await waitUntil { remote.mutation != nil }
            remote.resolve(before == tapped ? nil : tapped, counts: expected)
            await waitUntil { !subject.busy }
            subject.select("m")
            XCTAssertEqual(subject.selectedID, "m")
            XCTAssertEqual(subject.displayedCounts("m", fallback: initial), expected)
            subject.stop(); subject.history.clear()
        }
    }
    func testStoppedSessionIgnoresLateMutationResponse() async {
        let remote = Remote()
        let store = makeStore(remote)
        store.register("m", counts: [:])
        store.own["m"] = MessageReactionChoice(emojiID: nil, version: 1)
        store.select("m"); store.choose("1f44d")
        await waitUntil { remote.mutation != nil }
        store.stop()
        remote.resolve("1f44d", counts: ["1f44d": 1])
        await Task.yield()
        XCTAssertEqual(store.displayedCounts("m", fallback: [:]), [:])
        XCTAssertTrue(store.own.isEmpty)
        XCTAssertTrue(store.history.usage.isEmpty)
        store.history.clear()
    }
}
