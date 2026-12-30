import SwiftUI

struct EventChatScreen: View {
    let coordinator: EventChatCoordinator
    let accessCoordinator: EventDetailCoordinator

    @State private var draft = ""
    @State private var reportMessage: EventChatMessage?

    var body: some View {
        MessageReactionHost(room: MessageReactionRoom(scope: "event", roomID: coordinator.eventId), uid: coordinator.currentUserId) { reactionContent }
            .id(MessageReactionRoom(scope: "event", roomID: coordinator.eventId).key + ":" + coordinator.currentUserId)
    }

    private var reactionContent: some View {
        Group {
            if accessCoordinator.canOpenEventChat {
                messageArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        VStack(spacing: 0) {
                            Divider()
                            statusArea
                            composer
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .background(KccTheme.surface)
                    }
            } else {
                Text("chat.accessLost")
                    .foregroundStyle(KccTheme.secondary)
                    .multilineTextAlignment(.center)
                    .padding(KccSpacing.s4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .kccReadingSurface(pageBackground: true).tint(KccChatColors.readingAccent)
        .navigationTitle(Text("chat.eventChatTitle"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: accessCoordinator.canOpenEventChat) {
            coordinator.setAccess(accessCoordinator.canOpenEventChat)
        }
        .confirmationDialog(
            Text("chat.reportReasonPrompt"),
            isPresented: Binding(
                get: { reportMessage != nil },
                set: { if !$0 { reportMessage = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let message = reportMessage {
                ForEach(ChatReportReason.allCases, id: \.self) { reason in
                    Button(reasonKey(reason)) {
                        reportMessage = nil
                        Task { await coordinator.report(message, reason: reason) }
                    }
                }
            }
            Button("chat.replyCancel", role: .cancel) { reportMessage = nil }
        }
    }

    @ViewBuilder
    private var messageArea: some View {
        switch coordinator.messagesState {
        case .loading:
            PagePlaceholder()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            VStack(spacing: KccSpacing.s3) {
                Text("chat.errorLoading")
                    .multilineTextAlignment(.center)
                Button("events.retry") { coordinator.reload() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(KccSpacing.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let messages):
            if messages.isEmpty {
                Text("chat.empty")
                    .foregroundStyle(KccTheme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                messageList(messages)
            }
        }
    }

    private func messageList(_ messages: [EventChatMessage]) -> some View {
        ChatThreadScrollView(latestMessageID: messages.last?.id,
                             latestIsOwn: messages.last?.authorUserId == coordinator.currentUserId) {
            ForEach(messages) { message in
                EventChatMessageRow(
                    message: message,
                    isOwn: message.authorUserId == coordinator.currentUserId
                )
                .id(message.id)
                .messageReactions(id: message.id, counts: message.reactionCounts, eligible: !message.isRemoved && !message.isAutoHidden, isOwn: message.authorUserId == coordinator.currentUserId) {
                    if message.authorUserId != coordinator.currentUserId,
                        !message.isRemoved,
                        !message.isAutoHidden
                    {
                        Button {
                            reportMessage = message
                        } label: {
                            Label("chat.reportMessage", systemImage: "flag")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var statusArea: some View {
        if coordinator.sendState == .failed {
            Button("chat.errorSending") { coordinator.resetSendFailure() }
                .font(.subheadline)
                .foregroundStyle(KccTheme.error)
                .padding(.horizontal, KccSpacing.s3)
                .padding(.top, KccSpacing.s2)
                .accessibilityHint(Text("events.retry"))
        }
        if coordinator.reportState == .done {
            Button("chat.reportSubmitted") { coordinator.resetReport() }
                .font(.subheadline)
                .padding(.horizontal, KccSpacing.s3)
                .padding(.top, KccSpacing.s2)
        } else if coordinator.reportState == .failed {
            Button("chat.reportError") { coordinator.resetReport() }
                .font(.subheadline)
                .foregroundStyle(KccTheme.error)
                .padding(.horizontal, KccSpacing.s3)
                .padding(.top, KccSpacing.s2)
        }
    }

    private var composer: some View {
        ChannelComposer(draft: $draft,
            canSend: coordinator.sendState != .sending && EventChat.isSendable(draft),
            onQuickEmoji: { emoji in Task { _ = await coordinator.send(emoji) } },
            quickEmojiEnabled: coordinator.sendState != .sending) {
                let message = draft
                Task { if await coordinator.send(message), draft == message { draft = "" } }
            }
            .onChange(of: draft) { _, value in
                let limited = EventChat.truncateToMessageLimit(value)
                if limited != value { draft = limited }
            }
            .background(KccTheme.surface)
    }

    private func reasonKey(_ reason: ChatReportReason) -> LocalizedStringKey {
        switch reason {
        case .harassment: return "chat.reportReason.harassment"
        case .hateOrAbuse: return "chat.reportReason.hate_or_abuse"
        case .spam: return "chat.reportReason.spam"
        case .unsafeDriving: return "chat.reportReason.unsafe_driving"
        case .privacy: return "chat.reportReason.privacy"
        case .other: return "chat.reportReason.other"
        }
    }
}

struct EventChatMessageRow: View {
    let message: EventChatMessage
    let isOwn: Bool
    @State private var revealed = false

    var body: some View {
        VStack(alignment: isOwn ? .trailing : .leading, spacing: KccSpacing.s1) {
            if !isOwn {
                PublicChatSenderHeader(senderUid: message.isRemoved ? nil : message.authorUserId,
                                       name: displayName, date: message.createdAt)
            }
            messageBody
                .padding(.horizontal, KccSpacing.s3)
                .padding(.vertical, KccSpacing.s2)
                .foregroundStyle(isOwn ? KccTheme.onGold : KccTheme.text)
                .background(isOwn ? KccPalette.crownGold : KccTheme.surface)
                .overlay { RoundedRectangle(cornerRadius: KccRadius.md).strokeBorder(isOwn ? KccPalette.crownGold : KccTheme.border).allowsHitTesting(false) }
                .clipShape(RoundedRectangle(cornerRadius: KccRadius.md))
        }
        .frame(maxWidth: .infinity, alignment: isOwn ? .trailing : .leading)
        .tint(isOwn ? KccTheme.onGold : KccChatColors.readingAccent)
    }

    private var displayName: String {
        let value = message.authorDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value, !value.isEmpty { return value }
        return String(localized: "chat.unknownAuthor")
    }

    @ViewBuilder
    private var messageBody: some View {
        if message.isRemoved {
            Text("chat.removedMessage")
                .italic()
                .foregroundStyle(isOwn ? KccTheme.onGold : KccTheme.secondary)
        } else if message.isAutoHidden && !revealed {
            VStack(alignment: .leading, spacing: KccSpacing.s1) {
                Text("chat.reportedHidden")
                    .italic()
                    .foregroundStyle(isOwn ? KccTheme.onGold : KccTheme.secondary)
                Button("chat.showReportedMessage") { revealed = true }
                    .frame(minHeight: 48)
            }
        } else {
            Text(verbatim: message.message).font(.body).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}
