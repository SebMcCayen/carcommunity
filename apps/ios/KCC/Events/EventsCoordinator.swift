import Foundation
import Observation

/// UI-facing state of the published-events list — the iOS port of Android's
/// `EventsListState`, with the empty case lifted into the state itself
/// (Android derives it in `EventsListScreen` from `Loaded(emptyList())`;
/// modelling it here keeps the SwiftUI view a dumb switch).
enum EventsListUiState: Equatable, Sendable {
    /// Waiting for the first snapshot (initial entry, or after a reload).
    case loading
    /// The first snapshot arrived and holds no published events.
    case empty
    /// Published events, soonest first.
    case loaded([EventSummary])
    /// The listener failed. `code` is the bare Firestore status name when one
    /// was available (`FAILED_PRECONDITION`, `PERMISSION_DENIED`,
    /// `UNAVAILABLE`, …) — carried for diagnostics parity with Android's
    /// `EventsListState.Error`; the screen renders a generic retryable
    /// message either way.
    case failed(code: String?)
}

/// Orchestrates the read-only published-events list: subscribes the
/// repository stream and folds its emissions into ``EventsListUiState``.
/// Pure Swift (no Firebase/SwiftUI types) so it is unit-testable with a fake
/// repository — the iOS counterpart of Android's events-list wiring in
/// `EventsRoute` (`observePublishedEvents` + `reloadKey`).
@MainActor
@Observable
final class EventsCoordinator {
    private let repository: EventsRepository
    private var eventChatRepository: EventChatRepository?
    private let groupDriveRepository: GroupDriveRepository?
    private weak var locationProvider: (any LocationProvider)?
    private let subscriptionRepository: SubscriptionStateRepository?
    private let uid: String?
    /// The live stream-consuming task. `nonisolated(unsafe)` so the
    /// nonisolated deinit can cancel it — every mutation happens on the main
    /// actor, and by the time deinit runs no other reference exists, so the
    /// unguarded access cannot race.
    @ObservationIgnored
    nonisolated(unsafe) private var subscription: Task<Void, Never>?
    @ObservationIgnored
    nonisolated(unsafe) private var tierSubscription: Task<Void, Never>?

    private(set) var state: EventsListUiState = .loading
    private(set) var refreshFailed = false
    private var lastListAt: ContinuousClock.Instant?
    private(set) var isPaidSubscriber = false
    private(set) var mapEvents: [EventSummary] = []
    @ObservationIgnored
    nonisolated(unsafe) private var pinExpiry: Task<Void, Never>?

    init(
        repository: EventsRepository,
        eventChatRepository: EventChatRepository? = nil,
        groupDriveRepository: GroupDriveRepository? = nil,
        locationProvider: (any LocationProvider)? = nil,
        subscriptionRepository: SubscriptionStateRepository? = nil
    ) {
        self.repository = repository
        self.eventChatRepository = eventChatRepository
        self.groupDriveRepository = groupDriveRepository
        self.locationProvider = locationProvider
        self.subscriptionRepository = subscriptionRepository
        self.uid = repository.currentUserId()
    }

    deinit {
        subscription?.cancel()
        tierSubscription?.cancel()
        pinExpiry?.cancel()
    }

    /// Begins observing on first appearance. Idempotent: a second call (e.g.
    /// SwiftUI re-running `.task` after a tab switch) keeps the live
    /// subscription and its current state instead of flashing back to
    /// loading.
    func start() {
        startMap()
        subscribeToTierIfNeeded()
    }

    /// Share the existing bounded teaser subscription; map viewing does not
    /// require a subscription-tier listener or member-only event details.
    func startMap() {
        guard subscription == nil else { return }
        subscribe()
    }

    func stop() {
        subscription?.cancel(); subscription = nil
        tierSubscription?.cancel(); tierSubscription = nil
        pinExpiry?.cancel(); pinExpiry = nil
        mapEvents = []
        isPaidSubscriber = false
        lastListAt = nil
        refreshFailed = false
        state = .loading
    }

    /// Public for deterministic clock-boundary tests. One wake at the nearest
    /// expiry replaces polling; the server remains the lifecycle authority.
    func refreshMapPins(now: Date = Date()) {
        pinExpiry?.cancel(); pinExpiry = nil
        guard case .loaded(let events) = state else { mapEvents = []; return }
        mapEvents = Events.mapPinEvents(events, now: now)
        guard let expiry = Events.nextPinExpiry(events, now: now) else { return }
        let delay = max(0.001, expiry.timeIntervalSince(now) + 0.001)
        pinExpiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.refreshMapPins()
        }
    }

    func mapEvent(id: String, now: Date = Date()) -> EventSummary? {
        // Re-check the clock on the tap path, including foreground after sleep.
        Events.mapPinEvents(mapEvents, now: now).first { $0.id == id }
    }

    /// The "try again" affordance — Android's `reloadKey++`: tears the
    /// current listener down, returns to ``EventsListUiState/loading``, and
    /// re-subscribes from scratch.
    func reload() {
        subscribe()
    }

    private func subscribe() {
        subscription?.cancel()
        if !refreshFailed { state = .loading }
        refreshFailed = false
        refreshMapPins()
        // The stream is created HERE, not inside the task, so the listener is
        // attached synchronously — reload() has re-subscribed by the time it
        // returns, deterministically (and testably), rather than whenever the
        // task first runs.
        let stream = repository.publishedEvents()
        // `self` is captured weakly so the long-lived stream task never
        // retains the coordinator: otherwise self → subscription → closure →
        // self would cycle, deinit could never run, and the listener would
        // leak for the process lifetime.
        subscription = Task { [weak self] in
            for await snapshot in stream {
                guard !Task.isCancelled, let self else { return }
                self.apply(snapshot)
            }
        }
    }

    /// Builds the detail wiring for one tapped list row — the events
    /// feature's own composition root for the detail push (the shell passes
    /// only this list coordinator, so the detail coordinator is derived here
    /// from the same repository). A fresh coordinator per push, like
    /// Android's per-selection observation keys.
    func makeDetailCoordinator(eventId: String) -> EventDetailCoordinator {
        let preview: EventSummary?
        if case .loaded(let rows) = state { preview = rows.first { $0.id == eventId } }
        else { preview = nil }
        return EventDetailCoordinator(
            repository: repository,
            eventId: eventId,
            preview: preview,
            eventChatRepository: eventChatRepository,
            groupDriveRepository: groupDriveRepository,
            locationProvider: locationProvider
        )
    }

    /// Applies a live event-chat gate change without discarding the events
    /// list subscription. Future detail routes receive the newly composed
    /// repository; the shell resets an already-open detail NavigationStack.
    func updateEventChatRepository(_ repository: EventChatRepository?) {
        eventChatRepository = repository
    }

    private func subscribeToTierIfNeeded() {
        guard tierSubscription == nil, let subscriptionRepository, let uid else { return }
        let stream = subscriptionRepository.subscription(uid: uid)
        tierSubscription = Task { [weak self] in
            for await subscription in stream {
                guard !Task.isCancelled, let self else { return }
                guard let tier = subscription?.effectiveTier else {
                    self.isPaidSubscriber = false
                    continue
                }
                self.isPaidSubscriber = tier == .plus || tier == .supporter
            }
        }
    }

    func makeCreateCoordinator() -> EventFormCoordinator {
        EventFormCoordinator(repository: repository, mode: .create)
    }

    private func apply(_ snapshot: EventsListSnapshot) {
        switch snapshot {
        case .failed(let code):
            if (code == "UNAVAILABLE" || code == "DEADLINE_EXCEEDED"),
               case .loaded = state, let lastListAt, lastListAt.duration(to: .now) < .seconds(60) {
                refreshFailed = true
            } else {
                lastListAt = nil
                refreshFailed = false
                state = .failed(code: code)
            }
        case .loaded(let events):
            refreshFailed = false
            lastListAt = .now
            state = events.isEmpty ? .empty : .loaded(events)
        }
        refreshMapPins()
    }
}
