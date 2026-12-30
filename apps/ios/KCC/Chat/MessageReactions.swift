import CryptoKit
import CoreFoundation
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import FirebaseFunctions
import FirebaseStorage
import Foundation
import SwiftUI

struct MessageReactionRoom: Equatable, Sendable {
    let scope: String
    let roomID: String
    var key: String { scope + ":" + roomID }
}
struct MessageReactionChoice: Codable, Equatable, Sendable {
    let emojiID: String?
    let version: Int
    var fetchedAt = Date().timeIntervalSince1970
}
struct MessageReactionConfirmation: Sendable {
    let choice: MessageReactionChoice
    let counts: [String: Int]
}
struct ReactionEmoji: Identifiable, Decodable, Sendable {
    let id: String
    let glyph: String
    let name: String
    let keywords: String
    let category: String
    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        id = try values.decode(String.self); glyph = try values.decode(String.self)
        let localized = try values.decode(String.self)
        keywords = try values.decode(String.self); category = try values.decode(String.self)
        let english = try values.decodeIfPresent(String.self) ?? localized
        name = Locale.current.language.languageCode?.identifier == "sv" ? localized : english
    }
}
enum MessageReactionParser {
    static func counts(_ raw: Any?) -> [String: Int] {
        guard let map = raw as? [String: Any] else { return [:] }
        return map.reduce(into: [:]) { result, entry in
            guard entry.key.range(of: "\\A[a-f0-9-]{1,100}\\z", options: .regularExpression) != nil,
                  let number = entry.value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue > 0, number.doubleValue <= 9_007_199_254_740_991,
                  number.doubleValue == Double(number.int64Value) else { return }
            result[entry.key] = number.intValue
        }
    }
    static func ranking(_ usage: [String: ReactionUsage]) -> [String] {
        usage.keys.sorted { a, b in
            let left = usage[a]!, right = usage[b]!
            if left.count != right.count { return left.count > right.count }
            if left.lastUsed != right.lastUsed { return left.lastUsed > right.lastUsed }
            return a < b
        }
    }
}
struct ReactionUsage: Codable, Equatable, Sendable { var count: Int; var lastUsed: TimeInterval }

@MainActor @Observable
final class ReactionLocalHistory {
    private static var stores: [String: ReactionLocalHistory] = [:]
    static func store(uid: String) -> ReactionLocalHistory {
        if let existing = stores[uid] { return existing }
        let store = ReactionLocalHistory(uid: uid); stores[uid] = store; return store
    }
    private struct Disk: Codable { var usage: [String: ReactionUsage] = [:]; var own: [String: MessageReactionChoice] = [:] }
    private let url: URL
    private var disk = Disk()
    var usage: [String: ReactionUsage] { disk.usage }
    private init(uid: String) {
        let folder = URL.applicationSupportDirectory.appending(path: "EmojiReactions", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var directory = folder
        var resourceValues = URLResourceValues(); resourceValues.isExcludedFromBackup = true
        try? directory.setResourceValues(resourceValues)
        let key = SHA256.hash(data: Data(uid.utf8)).map { String(format: "%02x", $0) }.joined()
        url = folder.appending(path: key + ".json")
        if let bytes = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Disk.self, from: bytes) { disk = saved }
    }
    func cached(_ room: MessageReactionRoom, id: String) -> MessageReactionChoice? {
        guard let state = disk.own[room.key + ":" + id], (0...60).contains(Date().timeIntervalSince1970 - state.fetchedAt) else { return nil }
        return state
    }
    func remember(_ room: MessageReactionRoom, id: String, choice: MessageReactionChoice) {
        disk.own[room.key + ":" + id] = choice
        while disk.own.count > 500, let oldest = disk.own.min(by: { $0.value.fetchedAt < $1.value.fetchedAt })?.key { disk.own.removeValue(forKey: oldest) }
    }
    func record(_ id: String) {
        disk.usage[id] = ReactionUsage(count: min((disk.usage[id]?.count ?? 0) + 1, 1_000_000_000), lastUsed: Date().timeIntervalSince1970)
    }
    func forget(_ room: MessageReactionRoom) { disk.own = disk.own.filter { !$0.key.hasPrefix(room.key + ":") } }
    func save() {
        guard let bytes = try? JSONEncoder().encode(disk) else { return }
        try? bytes.write(to: url, options: [.atomic, .completeFileProtection])
    }
    func clear() { disk = Disk(); try? FileManager.default.removeItem(at: url) }
}

@MainActor @Observable
final class MessageReactionStore {
    let room: MessageReactionRoom
    let uid: String
    let history: ReactionLocalHistory
    var enabled = false
    var catalog: [ReactionEmoji] = []
    var own: [String: MessageReactionChoice] = [:]
    var selectedID: String?
    var picker = false
    var busy: Bool { !presentations.isEmpty }
    var details: ReactionDetails?
    var failed = false
    fileprivate var visible: [String: [String: Int]] = [:]
    private var sourceCounts: [String: [String: Int]] = [:]
    private var sourceRevisions: [String: Int] = [:]
    private var nextSourceRevision = 0
    private var confirmedCounts: [String: [String: Int]] = [:]
    private var revisions: [String: Int] = [:]
    private var nextRevision = 0
    private var refreshPending = false
    private let sessionIsCurrent: (() -> Bool)?
    private let readOverride: (([String]) async throws -> [String: MessageReactionChoice])?
    private let setOverride: ((String, String?, Int, String) async throws -> MessageReactionConfirmation)?
    private var attempted: [String: TimeInterval] = [:]
    private var generation = 0
    private var listenerToken = UUID()
    private var flags: ListenerRegistration?
    private var authHandle: AuthStateDidChangeListenerHandle?
    private var refresh: Task<Void, Never>?
    private var retries: [String: (emoji: String?, version: Int, operation: String)] = [:]
    private var presentations: [String: (counts: [String: Int], choice: MessageReactionChoice)] = [:]
    private var queued: Set<String> = []
    private var recorded: Set<String> = []
    init(room: MessageReactionRoom, uid: String, sessionIsCurrent: (() -> Bool)? = nil,
         readOverride: (([String]) async throws -> [String: MessageReactionChoice])? = nil,
         setOverride: ((String, String?, Int, String) async throws -> MessageReactionConfirmation)? = nil) {
        self.room = room; self.uid = uid; history = .store(uid: uid)
        self.sessionIsCurrent = sessionIsCurrent; self.readOverride = readOverride; self.setOverride = setOverride
    }
    private var current: Bool { sessionIsCurrent?() ?? (FirebaseApp.app() != nil && Auth.auth().currentUser?.uid == uid) }
    private var functions: Functions { Functions.functions(region: "europe-west1") }
    private var setName: String { room.scope == "club" ? "driver-clubsSetMessageReaction" : "chatReactions-set" }
    private var mineName: String { room.scope == "club" ? "driver-clubsGetMyMessageReactions" : "chatReactions-getMine" }
    func start() async {
        generation += 1
        let epoch = generation
        if catalog.isEmpty, let url = Bundle.main.url(forResource: "EmojiCatalog", withExtension: "json") {
            struct Catalog: Decodable, Sendable { let entries: [ReactionEmoji] }
            catalog = (try? await Task.detached { try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url)).entries }.value) ?? []
        }
        guard !Task.isCancelled, generation == epoch, FirebaseApp.app() != nil, flags == nil else { return }
        let token = UUID(); listenerToken = token
        flags = Firestore.firestore().document("config/featureFlags").addSnapshotListener { [weak self] snapshot, error in
            let allowed = error == nil && snapshot?.get("chatReactions") as? Bool == true
            Task { @MainActor in
                guard let self, self.listenerToken == token else { return }
                self.enabled = allowed && self.current
                if self.enabled { self.request() } else { self.resetReactionState() }
            }
        }
        authHandle = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            let uid = user?.uid
            Task { @MainActor in
                guard let self, self.listenerToken == token, uid != self.uid else { return }
                self.stop(); self.history.clear()
            }
        }
    }
    func stop() {
        listenerToken = UUID()
        flags?.remove(); flags = nil
        if let authHandle, FirebaseApp.app() != nil { Auth.auth().removeStateDidChangeListener(authHandle) }; authHandle = nil
        resetReactionState()
    }
    private func resetReactionState() {
        generation += 1
        refresh?.cancel(); refresh = nil; refreshPending = false
        attempted = [:]
        enabled = false; dismiss(); own = [:]; revisions = [:]
        sourceCounts = sourceCounts.filter { visible[$0.key] != nil }
        sourceRevisions = sourceRevisions.filter { sourceCounts[$0.key] != nil }
        visible = sourceCounts; confirmedCounts = [:]; details = nil; retries = [:]; presentations = [:]; queued = []
        history.forget(room)
    }
    func dismiss() { selectedID = nil; picker = false; failed = false }
    func select(_ id: String) { guard enabled, visible[id] != nil else { return }; selectedID = id; failed = false; request() }
    func reload() { if let id = selectedID { nextRevision += 1; revisions[id] = nextRevision; own[id] = nil; attempted[id] = nil }; failed = false; request() }
    func register(_ id: String, counts: [String: Int]) {
        let changed = sourceCounts[id] != counts
        sourceCounts[id] = counts
        if changed { nextSourceRevision += 1; sourceRevisions[id] = nextSourceRevision }
        // Listener echoes must not erase an in-flight optimistic reaction.
        if let presentation = presentations[id] {
            visible[id] = presentation.counts
            own[id] = presentation.choice
            return
        }
        if let confirmed = confirmedCounts[id], !changed, counts != confirmed { return }
        confirmedCounts[id] = nil
        if changed {
            nextRevision += 1; revisions[id] = nextRevision
            if visible[id] != counts { own[id] = nil; attempted[id] = nil; history.forget(room) }
        }
        visible[id] = counts
        if own[id] == nil { own[id] = history.cached(room, id: id) }
        request()
    }
    func unregister(_ id: String) {
        visible[id] = nil; confirmedCounts[id] = nil
        // Retain the source revision across row recycling while its write is in flight.
        if presentations[id] == nil { sourceCounts[id] = nil; sourceRevisions[id] = nil }
        own[id] = nil; revisions[id] = nil; attempted[id] = nil
        if selectedID == id { dismiss() }
        if details?.id == id { details = nil }
    }
    func displayedCounts(_ id: String, fallback: [String: Int]) -> [String: Int] { visible[id] ?? fallback }
    func request() {
        refreshPending = true
        guard refresh == nil else { return }
        let epoch = generation
        refresh = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == epoch { self.refresh = nil } }
            repeat {
                self.refreshPending = false
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard self.generation == epoch, self.enabled, self.current else { return }
                let now = Date().timeIntervalSince1970
                let candidates = (self.selectedID.map { [$0] } ?? []) + self.visible.keys.filter { $0 != self.selectedID }
                let ids = Array(candidates.filter { self.visible[$0] != nil && self.presentations[$0] == nil && now - (self.attempted[$0] ?? 0) > 10 && (self.own[$0] == nil || now - self.own[$0]!.fetchedAt > 60) }.prefix(50))
                if ids.isEmpty { continue }
                let readRevisions = ids.reduce(into: [String: Int]()) { $0[$1] = self.revisions[$1] }
                ids.forEach { self.attempted[$0] = now }
                do {
                    let choices = try await self.readChoices(ids)
                    guard self.generation == epoch, self.current, !Task.isCancelled else { return }
                    for (id, choice) in choices where ids.contains(id) && self.visible[id] != nil && readRevisions[id] == self.revisions[id] {
                        self.own[id] = choice; self.history.remember(self.room, id: id, choice: choice)
                    }
                    self.history.save()
                } catch is CancellationError { return } catch {
                    guard self.generation == epoch, self.current else { return }
                    for id in ids where readRevisions[id] == self.revisions[id] { self.own[id] = nil }
                    self.history.forget(self.room); self.failed = self.selectedID != nil
                }
            } while self.refreshPending
        }
    }
    private func readChoices(_ ids: [String]) async throws -> [String: MessageReactionChoice] {
        if let readOverride { return try await readOverride(ids) }
        let response = try await functions.httpsCallable(mineName).call(["scope": room.scope, "roomId": room.roomID, "messageIds": ids])
        let items = (response.data as? [String: Any])?["items"] as? [[String: Any]] ?? []
        return items.reduce(into: [:]) { result, item in
            guard let id = item["messageId"] as? String, let version = item["version"] as? Int, version >= 0 else { return }
            result[id] = MessageReactionChoice(emojiID: item["emojiId"] as? String, version: version)
        }
    }

    private func project(_ id: String, counts: [String: Int], before: MessageReactionChoice, desired: String?) {
        var optimistic = counts
        if let previous = before.emojiID {
            let count = (optimistic[previous] ?? 0) - 1
            optimistic[previous] = count > 0 ? count : nil
        }
        if let desired { optimistic[desired] = (optimistic[desired] ?? 0) + 1 }
        let choice = MessageReactionChoice(emojiID: desired, version: before.version)
        presentations[id] = (optimistic, choice)
        if visible[id] != nil { visible[id] = optimistic; own[id] = choice }
    }

    func choose(_ emojiID: String?) {
        if let id = selectedID { react(id, emojiID) }
    }

    func react(_ id: String, _ emojiID: String?) {
        guard enabled, current, let initial = visible[id] else { return }
        let known = own[id]
        let desired = known?.emojiID == emojiID ? nil : emojiID
        let inFlight = presentations[id] != nil
        let epoch = generation
        let originalRevision = sourceRevisions[id]
        nextRevision += 1; revisions[id] = nextRevision
        confirmedCounts[id] = nil
        project(id, counts: initial, before: known ?? MessageReactionChoice(emojiID: nil, version: 0), desired: desired)
        if selectedID == id { dismiss() }
        // Each message has an independent writer. A second tap updates its final intent.
        if inFlight { queued.insert(id); return }
        Task {
            defer {
                if generation == epoch {
                    if visible[id] == nil { sourceCounts[id] = nil; sourceRevisions[id] = nil; revisions[id] = nil }
                    presentations[id] = nil; queued.remove(id); request()
                }
            }
            guard generation == epoch, current else { return }
            do {
                var before: MessageReactionChoice
                if let known { before = known }
                else {
                    let choices = try await readChoices([id])
                    guard let fetched = choices[id] else { throw CocoaError(.coderReadCorrupt) }
                    before = fetched
                }
                guard generation == epoch, current else { return }
                var target = before.emojiID == emojiID ? nil : emojiID
                if queued.remove(id) != nil { target = presentations[id]?.choice.emojiID }
                var revision = originalRevision
                var counts = initial
                if known == nil {
                    revision = sourceRevisions[id]
                    if originalRevision != revision { counts = sourceCounts[id] ?? initial }
                    project(id, counts: counts, before: before, desired: target)
                }
                while before.emojiID != target {
                    let operation: String
                    if let retry = retries[id], retry.emoji == target, retry.version == before.version { operation = retry.operation }
                    else { operation = UUID().uuidString }
                    retries[id] = (target, before.version, operation)
                    let confirmation = try await writeChoice(id, target, before.version, operation)
                    guard generation == epoch, current else { return }
                    retries[id] = nil
                    counts = sourceRevisions[id] != revision ? (sourceCounts[id] ?? confirmation.counts) : confirmation.counts
                    before = confirmation.choice
                    if let target, before.emojiID == target, recorded.insert(operation).inserted { history.record(target) }
                    if recorded.count > 100, let first = recorded.first { recorded.remove(first) }
                    guard queued.remove(id) != nil else { break }
                    target = presentations[id]?.choice.emojiID
                    revision = sourceRevisions[id]
                    project(id, counts: counts, before: before, desired: target)
                }
                if visible[id] != nil {
                    visible[id] = counts
                    confirmedCounts[id] = sourceCounts[id] == counts ? nil : counts
                    nextRevision += 1; revisions[id] = nextRevision
                    own[id] = before
                }
                history.remember(room, id: id, choice: before)
                history.save()
            } catch {
                guard generation == epoch, current else { return }
                let code = FunctionsErrorCode(rawValue: (error as NSError).code)
                if code == .aborted || code == .permissionDenied || code == .notFound || code == .failedPrecondition { retries[id] = nil }
                confirmedCounts[id] = nil
                if visible[id] != nil { visible[id] = sourceCounts[id] }
                nextRevision += 1; revisions[id] = nextRevision
                own[id] = nil; attempted[id] = nil; history.forget(room)
                if enabled, visible[id] != nil, selectedID == nil || selectedID == id { selectedID = id; picker = false; failed = true }
            }
        }
    }

    private func writeChoice(_ id: String, _ desired: String?, _ version: Int, _ operation: String) async throws -> MessageReactionConfirmation {
        if let setOverride { return try await setOverride(id, desired, version, operation) }
        let response = try await Self.setReaction(functions: functions, name: setName,
            room: room, messageID: id, emojiID: desired, expectedVersion: version, operationID: operation)
        guard let data = response.data as? [String: Any], let updated = data["version"] as? Int else { throw CocoaError(.coderReadCorrupt) }
        return MessageReactionConfirmation(choice: MessageReactionChoice(emojiID: data["emojiId"] as? String, version: updated),
            counts: MessageReactionParser.counts(data["counts"]))
    }

    func loadDetails(_ filter: ReactionDetails, cursor: String?) async throws -> ReactionPage {
        let epoch = generation
        guard enabled, current, details?.id == filter.id else { throw CancellationError() }
        let name = room.scope == "club" ? "driver-clubsListMessageReactions" : "chatReactions-list"
        var input = ["scope": room.scope, "roomId": room.roomID, "messageId": filter.id]
        input["emojiId"] = filter.emojiID
        input["cursor"] = cursor
        let response = try await functions.httpsCallable(name).call(input)
        try Task.checkCancellation()
        guard enabled, current, generation == epoch, details?.id == filter.id else { throw CancellationError() }
        guard let data = response.data as? [String: Any], let rows = data["items"] as? [[String: Any]] else { throw CocoaError(.coderReadCorrupt) }
        let items = rows.compactMap { row -> ReactionPerson? in
            guard let key = row["emojiId"] as? String, let emoji = catalog.first(where: { $0.id == key }) else { return nil }
            return ReactionPerson(name: row["displayName"] as? String, avatar: row["avatarPath"] as? String,
                mine: row["mine"] as? Bool == true, glyph: emoji.glyph)
        }
        return ReactionPage(people: items, cursor: data["cursor"] as? String)
    }

    // Build and consume the untyped SDK payload outside the main actor. Only
    // Sendable request values and the SDK's transferred result cross that boundary.
    private nonisolated static func setReaction(functions: Functions, name: String,
        room: MessageReactionRoom, messageID: String, emojiID: String?,
        expectedVersion: Int, operationID: String) async throws -> sending HTTPSCallableResult {
        let payload: [String: Any] = ["scope": room.scope, "roomId": room.roomID,
            "messageId": messageID, "emojiId": emojiID as Any? ?? NSNull(),
            "expectedVersion": expectedVersion, "operationId": operationID, "shareIdentity": true]
        return try await functions.httpsCallable(name).call(payload)
    }
}

private struct MessageReactionEnvironmentKey: EnvironmentKey { static let defaultValue: MessageReactionStore? = nil }
extension EnvironmentValues {
    var messageReactionStore: MessageReactionStore? {
        get { self[MessageReactionEnvironmentKey.self] }
        set { self[MessageReactionEnvironmentKey.self] = newValue }
    }
}
private struct ReactionAnchor {
    let anchor: Anchor<CGRect>
    let actions: AnyView
}
private struct ReactionAnchorKey: PreferenceKey {
    static var defaultValue: [String: ReactionAnchor] { [:] }
    static func reduce(value: inout [String: ReactionAnchor], nextValue: () -> [String: ReactionAnchor]) { value.merge(nextValue(), uniquingKeysWith: { _, newest in newest }) }
}

@MainActor
struct MessageReactionHost<Content: View>: View {
    @Environment(\.chatReadingActive) private var readingActive
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: MessageReactionStore
    @ViewBuilder let content: () -> Content
    init(room: MessageReactionRoom, uid: String, @ViewBuilder content: @escaping () -> Content) {
        _store = State(initialValue: MessageReactionStore(room: room, uid: uid)); self.content = content
    }
    var body: some View {
        content().environment(\.messageReactionStore, store)
            .overlayPreferenceValue(ReactionAnchorKey.self) { anchors in
                GeometryReader { geometry in
                    if store.enabled, let id = store.selectedID, let selected = anchors[id] {
                        let rect = geometry[selected.anchor]
                        let width = min(360.0, max(240, geometry.size.width - 24))
                        let x = min(max(rect.midX, width / 2 + 12), geometry.size.width - width / 2 - 12)
                        Color.black.opacity(0.12).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { store.dismiss() }
                        ReactionQuickBar(store: store, width: width)
                            .frame(width: width).position(x: x, y: max(32, rect.minY - 36))
                        VStack(spacing: KccSpacing.s2) {
                            HStack(spacing: KccSpacing.s2) { selected.actions }
                                .labelStyle(ReactionActionLabelStyle()).buttonStyle(.plain)
                            if store.failed { Button("reactions.error") { store.reload() }.font(.footnote).foregroundStyle(KccTheme.error) }
                        }
                        .padding(KccSpacing.s3).frame(width: width)
                        .background(KccTheme.surface, in: RoundedRectangle(cornerRadius: KccRadius.lg))
                        .overlay(RoundedRectangle(cornerRadius: KccRadius.lg).stroke(KccTheme.border))
                        .position(x: x, y: min(geometry.size.height - 52, rect.maxY + (store.visible[id]?.isEmpty == false ? 48 : 0) + 52))
                    }
                }
            }
            .sheet(item: $store.details) { details in
                ReactionDetailsSheet(store: store, filter: details)
            }
            .sheet(isPresented: $store.picker) { ReactionEmojiPicker(store: store) }
            .task(id: readingActive && scenePhase == .active) {
                if readingActive && scenePhase == .active { await store.start() } else { store.stop() }
            }
            .onDisappear { store.stop() }
            .environment(\.messageReactionStore, store)
    }
}

private struct ReactionActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: KccSpacing.s1) { configuration.icon; configuration.title.font(.caption) }
            .frame(minWidth: 64, minHeight: 48)
    }
}
private struct MessageReactionModifier: ViewModifier {
    @Environment(\.messageReactionStore) private var store
    let id: String
    let counts: [String: Int]
    let eligible: Bool
    let isOwn: Bool
    let leadingInset: CGFloat
    let actions: AnyView
    func body(content: Content) -> some View {
        if let store, store.enabled, eligible {
            VStack(alignment: isOwn ? .trailing : .leading, spacing: KccSpacing.s1) {
                content.contentShape(Rectangle())
                    .onLongPressGesture { store.select(id) }
                    .accessibilityAction(named: Text("reactions.react")) { store.select(id) }
                    .anchorPreference(key: ReactionAnchorKey.self, value: .bounds) { [id: ReactionAnchor(anchor: $0, actions: actions)] }
                ReactionChips(store: store, id: id, counts: counts)
                    .padding(.leading, isOwn ? 0 : leadingInset)
            }
            .task(id: counts.keys.sorted().map { $0 + ":" + String(counts[$0] ?? 0) }.joined(separator: ";")) { store.register(id, counts: counts) }
            .onDisappear { store.unregister(id) }
        } else { content.contextMenu { actions } }
    }
}
extension View {
    func messageReactions<Actions: View>(id: String, counts: [String: Int], eligible: Bool = true, isOwn: Bool = false, leadingInset: CGFloat = 0, @ViewBuilder actions: () -> Actions) -> some View {
        modifier(MessageReactionModifier(id: id, counts: counts, eligible: eligible, isOwn: isOwn, leadingInset: leadingInset, actions: AnyView(actions())))
    }
}

private struct ReactionChips: View {
    let store: MessageReactionStore
    let id: String
    let counts: [String: Int]
    var body: some View {
        let sorted = store.displayedCounts(id, fallback: counts).sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        HStack(spacing: KccSpacing.s1) {
            ForEach(Array(sorted.prefix(3)), id: \.key) { entry in
                if let emoji = store.catalog.first(where: { $0.id == entry.key }) {
                    let selected = store.own[id]?.emojiID == entry.key
                    Group {
                        HStack(alignment: .center, spacing: 3) { Text(emoji.glyph); Text(entry.value.formatted()) }
                            .padding(.horizontal, KccSpacing.s2).frame(minWidth: 44, minHeight: 44, alignment: .center)
                            .background(KccTheme.subtle, in: Capsule())
                            .overlay(Capsule().stroke(selected ? KccPalette.crownGold : KccTheme.border))
                    }
                    .contentShape(Capsule())
                    .gesture(LongPressGesture().exclusively(before: TapGesture()).onEnded { gesture in
                        switch gesture {
                        case .first: store.details = ReactionDetails(id: id, emojiID: entry.key)
                        case .second: store.react(id, entry.key)
                        }
                    })
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { store.react(id, entry.key) }
                    .accessibilityAction(named: Text("reactions.details")) { store.details = ReactionDetails(id: id, emojiID: entry.key) }
                    .accessibilityLabel(emoji.name + ", " + String(entry.value))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            if sorted.count > 3 { Button("reactions.more") { store.select(id); store.picker = true }.frame(minHeight: 44) }
        }
    }
}
private struct ReactionQuickBar: View {
    let store: MessageReactionStore
    let width: CGFloat
    var body: some View {
        let defaults = ["1f44d", "2764-fe0f", "1f602", "1f60a", "1f451"]
        let ranking = MessageReactionParser.ranking(store.history.usage) + defaults
        let unique = ranking.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let count = max(1, min(5, Int((width - 8) / 48) - 1))
        HStack(spacing: 0) {
            ForEach(Array(unique.prefix(count)), id: \.self) { key in
                if let emoji = store.catalog.first(where: { $0.id == key }) { ReactionEmojiButton(emoji: emoji, store: store) }
            }
            Button { store.picker = true } label: { Image(systemName: "plus").font(.title2).frame(width: 48, height: 48) }
                .buttonStyle(.plain).accessibilityLabel(Text("reactions.all"))
        }
        .padding(4).frame(maxWidth: .infinity)
        .background(KccTheme.surface, in: RoundedRectangle(cornerRadius: KccRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: KccRadius.lg).stroke(KccTheme.border))
    }
}
private struct ReactionEmojiButton: View {
    let emoji: ReactionEmoji
    let store: MessageReactionStore
    var body: some View {
        Button { store.choose(emoji.id) } label: { Text(emoji.glyph).font(.system(size: 25)).frame(width: 48, height: 48)
                .background(KccTheme.subtle, in: Circle())
                .overlay(Circle().stroke(store.own[store.selectedID ?? ""]?.emojiID == emoji.id ? KccPalette.crownGold : KccTheme.border)) }
            .buttonStyle(.plain)
            .accessibilityLabel(emoji.name)
    }
}
private struct ReactionEmojiPicker: View {
    let store: MessageReactionStore
    @State private var search = ""
    @State private var category: String?
    var body: some View {
        NavigationStack {
            ScrollView {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        Button("reactions.all") { category = nil }.frame(minHeight: 44)
                        ForEach(Array(Set(store.catalog.map(\.category))).sorted(), id: \.self) { name in
                            Button(LocalizedStringKey(reactionCategoryKey(name))) { category = name }.frame(minHeight: 44)
                        }
                    }.padding(.horizontal, KccSpacing.s3)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))], spacing: KccSpacing.s1) {
                    if search.isEmpty {
                        Section {
                            ForEach(MessageReactionParser.ranking(store.history.usage).prefix(20), id: \.self) { key in
                                if let emoji = store.catalog.first(where: { $0.id == key }) { ReactionEmojiButton(emoji: emoji, store: store) }
                            }
                        } header: { Text("reactions.frequent").font(.headline).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    Section {
                        ForEach(store.catalog.filter { (category == nil || $0.category == category) && (search.isEmpty || $0.keywords.localizedCaseInsensitiveContains(search) || $0.glyph == search) }) { emoji in
                            ReactionEmojiButton(emoji: emoji, store: store)
                        }
                    } header: { Text("reactions.all").font(.headline).frame(maxWidth: .infinity, alignment: .leading) }
                }.padding(KccSpacing.s3)
            }
            .searchable(text: $search, prompt: Text("reactions.search"))
            .navigationTitle(Text("reactions.all"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("moderation.close") { store.picker = false } } }
            .safeAreaInset(edge: .bottom) { if store.failed { Button("reactions.error") { store.reload() }.foregroundStyle(KccTheme.error).padding() } }
        }
    }
}

func reactionCategoryKey(_ name: String) -> String {
    let names = ["Smileys & Emotion", "People & Body", "Component", "Animals & Nature", "Food & Drink", "Travel & Places", "Activities", "Objects", "Symbols", "Flags"]
    return "reactions.category" + String(names.firstIndex(of: name) ?? 0)
}

/// Uses the existing blocking boundary and confirmation; a visible label never grants authority.
struct ReactionReplyAction: View {
    @Environment(\.messageReactionStore) private var store
    let action: () -> Void
    var body: some View {
        Button { store?.dismiss(); action() } label: {
            Label("chat.replyQuoteHeaderAction", systemImage: "arrowshape.turn.up.left")
        }
    }
}

struct ReactionBlockAction: View {
    @Environment(\.messageReactionStore) private var store
    let targetUID: String
    @State private var confirming = false
    var body: some View {
        if let store, store.enabled {
        Button { confirming = true } label: { Label("blocking.blockUser", systemImage: "nosign") }
            .confirmationDialog(Text("blocking.blockConfirmTitle"), isPresented: $confirming, titleVisibility: .visible) {
                Button("blocking.blockConfirmAction", role: .destructive) {
                    Task {
                        guard FirebaseApp.app() != nil, Auth.auth().currentUser?.uid == store.uid,
                              let repository = FirebaseBlockingRepository.createIfAvailable() else { return }
                        do { try await repository.block(targetUserId: targetUID); store.dismiss() }
                        catch { store.failed = true }
                    }
                }
                Button("blocking.blockCancelAction", role: .cancel) {}
            } message: { Text("blocking.blockConfirmBody") }
        }
    }
}
struct ReactionReportAction: View {
    @Environment(\.messageReactionStore) private var store
    let messageID: String
    var body: some View {
        if let store, store.enabled {
        Menu {
            ForEach(ChatReportReason.allCases, id: \.self) { reason in
                Button(LocalizedStringKey("chat.reportReason." + reason.wire)) {
                    Task {
                        guard FirebaseApp.app() != nil, Auth.auth().currentUser?.uid == store.uid else { return }
                        do {
                            _ = try await Functions.functions(region: "europe-west1").httpsCallable("dm-reportMessage").call([
                                "conversationId": store.room.roomID, "messageId": messageID, "reason": reason.wire
                            ])
                            store.dismiss()
                        } catch { store.failed = true }
                    }
                }
            }
        } label: { Label("chat.reportMessage", systemImage: "flag") }
        }
    }
}

struct ReactionDetails: Identifiable, Hashable {
    let id: String
    var emojiID: String?
}
struct ReactionPerson: Identifiable {
    let id = UUID()
    let name: String?
    let avatar: String?
    let mine: Bool
    let glyph: String
}
struct ReactionPage {
    let people: [ReactionPerson]
    let cursor: String?
}

private struct ReactionDetailsSheet: View {
    let store: MessageReactionStore
    @State private var filter: ReactionDetails
    @State private var people: [ReactionPerson] = []
    @State private var cursor: String?
    @State private var next: String?
    @State private var loading = true
    @State private var failed = false
    @State private var request = UUID()

    init(store: MessageReactionStore, filter: ReactionDetails) {
        self.store = store
        _filter = State(initialValue: filter)
    }

    private var counts: [String: Int] { store.displayedCounts(filter.id, fallback: [:]) }
    private var keys: [String] {
        let totals = counts
        return totals.keys.sorted { a, b in
            let left = totals[a] ?? 0, right = totals[b] ?? 0
            return left == right ? a < b : left > right
        }
    }

    private func tab(_ label: String, key: String?) -> some View {
        let selected = filter.emojiID == key
        return Button {
            guard !selected else { return }
            filter.emojiID = key
            people = []; next = nil; cursor = nil; loading = true; failed = false
            request = UUID()
        } label: {
            Text(label).padding(.horizontal, KccSpacing.s3).frame(minHeight: 44)
                .background(KccTheme.subtle, in: Capsule())
                .overlay(Capsule().stroke(selected ? KccPalette.crownGold : KccTheme.border))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        VStack(spacing: KccSpacing.s2) {
            HStack {
                Text("reactions.title").font(.headline)
                Spacer()
                Button("reactions.close") { store.details = nil }.frame(minHeight: 44)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: KccSpacing.s2) {
                    tab(String(localized: "reactions.everyone") + " " + counts.values.reduce(0, +).formatted(), key: nil)
                    ForEach(keys, id: \.self) { key in
                        if let emoji = store.catalog.first(where: { $0.id == key }) {
                            tab(emoji.glyph + " " + (counts[key] ?? 0).formatted(), key: key)
                        }
                    }
                }
            }.frame(height: 48)
            ScrollView {
                LazyVStack(spacing: KccSpacing.s2) {
                    ForEach(people) { person in ReactionPersonRow(person: person) }
                    if loading { ProgressView().padding() }
                    else if failed {
                        Button("reactions.loadError") { cursor = nil; request = UUID() }.frame(minHeight: 44)
                    } else if let next {
                        Button("reactions.more") { cursor = next; request = UUID() }.frame(minHeight: 44)
                    } else if people.isEmpty { Text("reactions.empty").padding() }
                }
            }.id(filter)
            Text("reactions.privacy").font(.footnote).foregroundStyle(KccTheme.secondary)
        }
        .padding()
        .presentationDetents([.height(CGFloat(220 + min(counts.values.reduce(0, +), 5) * 54)), .large])
        .presentationDragIndicator(.visible)
        .task(id: request) {
            let token = request
            loading = true; failed = false
            do {
                let page = try await store.loadDetails(filter, cursor: cursor)
                guard token == request, !Task.isCancelled else { return }
                people += page.people
                next = page.cursor
            } catch {
                guard token == request, !Task.isCancelled else { return }
                people = []; next = nil; failed = true
            }
            loading = false
        }
    }
}

private struct ReactionPersonRow: View {
    let person: ReactionPerson
    @State private var url: URL?
    var body: some View {
        let name = person.name.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "reactions.member")
        HStack(spacing: KccSpacing.s3) {
            AsyncImage(url: url) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else { Image(systemName: "person.fill").foregroundStyle(KccTheme.secondary) }
            }
            .frame(width: 36, height: 36).background(KccTheme.subtle).clipShape(Circle())
            .accessibilityHidden(true)
            Text(person.mine ? name + " (" + String(localized: "reactions.you") + ")" : name).lineLimit(2)
            Spacer()
            Text(person.glyph).font(.title2)
        }
        .frame(minHeight: 44)
        .task(id: person.avatar) {
            url = nil
            guard let path = person.avatar, FirebaseApp.app() != nil else { return }
            let resolved = try? await Storage.storage().reference(withPath: path).downloadURL()
            if !Task.isCancelled { url = resolved }
        }
    }
}
