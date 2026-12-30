import SwiftUI

/// The DM inbox (conversation list) — the iOS port of Android's
/// `ConversationListScreen` + `ConversationListRoute`: live rows (name,
/// last-message preview, time, unread badge) with a "start a new dialogue"
/// friend picker when a friends repository is wired.
///
/// Exported ready for the shell-wiring PR (``ShellRoute/conversations``):
/// the route host supplies `onOpenConversation`, which receives the resolved
/// peer uid + best-known display name and opens ``ShellRoute/chat``. Until
/// then it defaults to nil and rows render inert.
struct ConversationsScreen: View {
    /// Nil in a config-less build; the screen degrades to a placeholder.
    let coordinator: ConversationsCoordinator?
    /// Builds the "start a new dialogue" picker's coordinator. Nil when no
    /// friends repository is wired — the picker affordance is then hidden
    /// (never a dead control).
    var makeNewDialogueCoordinator: (() -> NewDialogueCoordinator)?
    /// Opens (or re-opens) the 1:1 thread with the given member.
    var onOpenConversation: ((_ uid: String, _ displayName: String?) -> Void)?
    /// Embedded chat uses an inline compose action instead of a navigation bar.
    var showsNavigationTitle = true

    @State private var showPicker = false

    var body: some View {
        titledContent
            .kccReadingSurface(pageBackground: true)
            .task { coordinator?.start() }
            .toolbar {
                // Compose-new-message affordance (Android renders a FAB; the
                // iOS convention is a toolbar compose button).
                if showsNavigationTitle && canStartNew {
                    ToolbarItem(placement: .primaryAction) {
                        newDialogueButton.labelStyle(.iconOnly)
                    }
                }
            }
            .sheet(isPresented: $showPicker) {
                if let makeNewDialogueCoordinator, let onOpenConversation {
                    NewDialogueSheet(
                        coordinator: makeNewDialogueCoordinator(),
                        onPick: { friend in
                            showPicker = false
                            let target = NewDialogue.openTarget(
                                for: friend,
                                in: loadedConversations
                            )
                            // A blank uid would open a dead thread; the picker
                            // already drops blank-uid friends, this is
                            // belt-and-braces.
                            if !target.uid.isEmpty {
                                onOpenConversation(target.uid, target.displayName)
                            }
                        }
                    )
                }
            }
    }

    @ViewBuilder
    private var titledContent: some View {
        if showsNavigationTitle {
            content.navigationTitle(Text("dm.title"))
        } else {
            VStack(spacing: 0) {
                if canStartNew {
                    HStack {
                        Spacer(minLength: 0)
                        newDialogueButton.buttonStyle(.bordered)
                            .frame(minHeight: 48)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                    .padding(.horizontal, KccSpacing.s4)
                    .padding(.top, KccSpacing.s2)
                }
                content
            }
        }
    }

    private var newDialogueButton: some View {
        Button { showPicker = true } label: {
            Label("dm.newDialogue.action", systemImage: "square.and.pencil")
        }
        .accessibilityIdentifier("conversations.newDialogue")
    }

    private var canStartNew: Bool {
        coordinator != nil && makeNewDialogueCoordinator != nil && onOpenConversation != nil
    }

    /// The inbox rows currently loaded, used to resolve whether a picked
    /// friend re-opens an existing conversation or starts a new one. Empty
    /// while loading/errored — a pick then simply opens a fresh thread.
    private var loadedConversations: [DmConversation] {
        guard case .loaded(let conversations) = coordinator?.state else { return [] }
        return conversations
    }

    @ViewBuilder
    private var content: some View {
        if let coordinator {
            switch coordinator.state {
            case .loading:
                VStack(spacing: KccSpacing.s3) {
                    PagePlaceholder()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .error:
                ScrollView {
                    VStack(alignment: .leading, spacing: KccSpacing.s3) {
                        Text("dm.loadError").font(.body)
                        Button { coordinator.retry() } label: {
                            Text("dm.retry").frame(minHeight: 48)
                        }.kccPrimaryAction()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .kccContentCard().padding(KccSpacing.s4)
                }
            case .loaded(let conversations):
                if conversations.isEmpty {
                    SocialReadingState(title: "dm.title", message: "dm.empty", symbol: "tray")
                } else {
                    list(conversations)
                }
            }
        } else {
            SocialReadingState(title: "dm.title", message: "common.placeholder", symbol: "tray")
        }
    }

    private func list(_ conversations: [DmConversation]) -> some View {
        List {
            ForEach(conversations) { conversation in
                Button {
                    onOpenConversation?(
                        conversation.otherUser.uid,
                        conversation.otherUser.displayName
                    )
                } label: {
                    ConversationRow(conversation: conversation)
                        .kccContentCard(border: conversation.unreadCount > 0 ? KccPalette.crownGold : KccTheme.border)
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .disabled(onOpenConversation == nil)
            }
        }
        .listStyle(.plain)
    }
}

/// One inbox row: counterparty name, last-message preview, time, unread
/// badge.
struct ConversationRow: View {
    let conversation: DmConversation

    var body: some View {
        VStack(alignment: .leading, spacing: KccSpacing.s2) {
            SocialMemberLabel(name: conversation.otherUser.displayName, fallback: "dm.unknownMember")
            if let preview = conversation.lastMessage {
                Text(verbatim: preview.text)
                    .font(.body).foregroundStyle(KccTheme.secondary)
                    .lineLimit(3)
            }
            SocialFlow {
                if let millis = conversation.lastMessageAtMillis {
                    Text(Date(timeIntervalSince1970: Double(millis) / 1000), format: .dateTime.month().day().hour().minute())
                        .font(.caption).foregroundStyle(KccTheme.secondary)
                }
                if conversation.unreadCount > 0 {
                    Text(unreadBadgeText).font(.caption.weight(.semibold))
                        .padding(.horizontal, KccSpacing.s2).padding(.vertical, KccSpacing.s1)
                        .foregroundStyle(KccTheme.onGold)
                        .background(KccPalette.crownGold, in: Capsule())
                        .accessibilityLabel(Text(verbatim: unreadAccessibilityText))
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    }

    /// Caps the badge at "99+" (Android's `UnreadBadge`).
    private var unreadBadgeText: String {
        conversation.unreadCount > 99 ? "99+" : "\(conversation.unreadCount)"
    }

    /// "%1$lld unread" (dm.unreadCount) for accessibility.
    private var unreadAccessibilityText: String {
        String.localizedStringWithFormat(
            NSLocalizedString("dm.unreadCount", comment: "Unread count on an inbox row"),
            conversation.unreadCount
        )
    }
}

/// The "start a new dialogue" friend picker sheet (Android:
/// `NewDialogueSheet`). Picking a friend simply reports it upward — opening
/// the thread is pure navigation.
struct NewDialogueSheet: View {
    // The sheet owns this observable reference for its presentation lifetime.
    // The inbox's sheet builder can run again while a live snapshot arrives;
    // replacing the input with a fresh .loading model does not restart .task.
    @State private var coordinator: NewDialogueCoordinator
    let onPick: (FriendSummary) -> Void

    init(coordinator: NewDialogueCoordinator, onPick: @escaping (FriendSummary) -> Void) {
        _coordinator = State(initialValue: coordinator)
        self.onPick = onPick
    }

    var body: some View {
        NavigationStack {
            content
                .kccReadingSurface(pageBackground: true)
                .navigationTitle(Text("dm.newDialogue.title"))
                .navigationBarTitleDisplayMode(.inline)
                .task { await coordinator.load() }
        }
        .presentationDetents([.medium, .large])
        .kccDismissibleSheet()
    }

    @ViewBuilder
    private var content: some View {
        switch coordinator.state {
        case .loading:
            PagePlaceholder()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .error:
            ScrollView {
                VStack(alignment: .leading, spacing: KccSpacing.s3) {
                    Text("dm.newDialogue.error").font(.body)
                    Button { Task { await coordinator.load() } } label: {
                        Text("dm.newDialogue.retry").frame(minHeight: 48)
                    }.kccPrimaryAction()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .kccContentCard().padding(KccSpacing.s4)
            }
        case .ready(let friends):
            if friends.isEmpty {
                SocialReadingState(title: "dm.newDialogue.title", message: "dm.newDialogue.empty", symbol: "person.2")
            } else {
                List {
                    Section {
                        ForEach(friends) { friend in
                            Button {
                                onPick(friend)
                            } label: {
                                SocialMemberLabel(name: friend.displayName, fallback: "dm.newDialogue.unnamedFriend")
                                    .frame(minHeight: 48)
                            }
                            .foregroundStyle(.primary)
                            .accessibilityIdentifier("newDialogue.friend.\(friend.uid)")
                        }
                    } header: {
                        Text("dm.newDialogue.subtitle")
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
    }
}

#if DEBUG
/// No Firebase account or network: redraw the real inbox while its picker is
/// open, as live inbox/appearance updates do in a configured app.
struct ConfiglessNewDialogueFixture: View {
    @State private var revision = 0
    @State private var selectedUID = ""
    @State private var inbox = ConversationsCoordinator(
        repository: PreviewConversationsRepository(),
        blockVisibility: PreviewBlockVisibilityRepository(), uid: "fixture-self")

    var body: some View {
        NavigationStack {
            VStack {
                Text(selectedUID).accessibilityIdentifier("newDialogue.fixture.selected")
                ConversationsScreen(coordinator: inbox, makeNewDialogueCoordinator: { [revision] in
                    _ = revision
                    return NewDialogueCoordinator(friends: PreviewFriendsRepository(result: .loaded(FriendsData(
                        friends: [FriendSummary(uid: "fixture-friend", displayName: "Testvän", avatarPath: nil, friendsSince: nil)],
                        incoming: [], outgoing: []))))
                }, onOpenConversation: { uid, _ in selectedUID = uid }, showsNavigationTitle: false)
            }
        }
        .task {
            for _ in 0..<300 {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                revision += 1
            }
        }
    }
}
#endif

// MARK: - Previews

#Preview("Config-less") {
    NavigationStack {
        ConversationsScreen(coordinator: nil)
    }
}

#Preview("Loaded") {
    NavigationStack {
        ConversationsScreen(
            coordinator: ConversationsCoordinator(
                repository: PreviewConversationsRepository(
                    inbox: .loaded([
                        DmConversation(
                            conversationId: "me__u1",
                            otherUser: DmUser(uid: "u1", displayName: "GT86_swe", avatarPath: nil),
                            lastMessage: DmMessagePreview(
                                text: "Ses vid macken kl 19?",
                                senderUid: "u1",
                                createdAtMillis: 1_760_000_000_000
                            ),
                            unreadCount: 2,
                            lastMessageAtMillis: 1_760_000_000_000
                        ),
                        DmConversation(
                            conversationId: "me__u2",
                            otherUser: DmUser(uid: "u2", displayName: "Åsa", avatarPath: nil),
                            lastMessage: DmMessagePreview(
                                text: "Snygg bil!",
                                senderUid: "me",
                                createdAtMillis: 1_759_000_000_000
                            ),
                            unreadCount: 0,
                            lastMessageAtMillis: 1_759_000_000_000
                        ),
                    ])
                ),
                blockVisibility: PreviewBlockVisibilityRepository(),
                uid: "me"
            ),
            onOpenConversation: { _, _ in }
        )
    }
}

/// Scripted ``ConversationsRepository`` for previews.
final class PreviewConversationsRepository: ConversationsRepository, @unchecked Sendable {
    private let inbox: DmConversationsState
    private let thread: DmThreadState

    init(inbox: DmConversationsState = .loaded([]), thread: DmThreadState = .loaded([])) {
        self.inbox = inbox
        self.thread = thread
    }

    func observeConversations(uid: String) -> AsyncStream<DmConversationsState> {
        let inbox = inbox
        return AsyncStream { $0.yield(inbox) }
    }

    func observeThread(conversationId: String) -> AsyncStream<DmThreadState> {
        let thread = thread
        return AsyncStream { $0.yield(thread) }
    }

    func sendMessage(toUid: String, text: String, clientId: String?) async -> DmSendResult {
        .sent(conversationId: dmPairId("me", toUid), messageId: clientId ?? "m")
    }

    func loadOlder(conversationId: String, before: String) async -> DmOlderResult {
        .loaded(DmMessagesPage(messages: [], nextBefore: nil, hasMore: false))
    }

    func markRead(conversationId: String) async {}
}

/// Hide-nothing block visibility for previews.
final class PreviewBlockVisibilityRepository: BlockVisibilityRepository, Sendable {
    func observeHiddenUids() -> AsyncStream<Set<String>> {
        AsyncStream { $0.yield([]) }
    }
}
