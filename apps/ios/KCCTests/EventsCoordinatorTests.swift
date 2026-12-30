import XCTest

@testable import KCC

/// Unit tests for the pure events-list orchestration: every repository
/// emission maps to the right ``EventsListUiState``, reload tears down and
/// re-subscribes (Android's `reloadKey++` semantics), and start is
/// idempotent. No Firebase — the repository is a scripted fake.
final class EventsCoordinatorTests: XCTestCase {

    // MARK: - fakes

    private final class FakeEventsRepository: EventsRepository, @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [EventsListSnapshot] = []
        private var continuations: [UUID: AsyncStream<EventsListSnapshot>.Continuation] = [:]
        private(set) var subscribeCount = 0
        private(set) var eventReadCount = 0
        private(set) var privateDetailReadCount = 0

        /// Snapshots replayed to each FUTURE subscription (the listener's
        /// initial snapshot). The stream then stays open, like a real
        /// listener.
        func script(_ snapshots: [EventsListSnapshot]) {
            lock.lock()
            pending = snapshots
            lock.unlock()
        }

        /// Pushes a snapshot to every LIVE subscription (a later listener
        /// update).
        func emit(_ snapshot: EventsListSnapshot) {
            lock.lock()
            let live = Array(continuations.values)
            lock.unlock()
            for continuation in live {
                continuation.yield(snapshot)
            }
        }

        func publishedEvents() -> AsyncStream<EventsListSnapshot> {
            lock.lock()
            subscribeCount += 1
            let snapshots = pending
            lock.unlock()
            return AsyncStream { continuation in
                for snapshot in snapshots {
                    continuation.yield(snapshot)
                }
                let id = UUID()
                self.lock.lock()
                self.continuations[id] = continuation
                self.lock.unlock()
                // Drop the continuation when its consumer goes away (a reload
                // tears down the old subscription) so dead sinks do not
                // accumulate — same pattern as FirebaseEventsRepository /
                // FirebaseAuthRepository.
                continuation.onTermination = { [weak self] _ in
                    guard let self else { return }
                    self.lock.lock()
                    self.continuations[id] = nil
                    self.lock.unlock()
                }
            }
        }

        // MARK: unused by the list slice — inert conformance only. The
        // streams finish immediately so an accidental consumer can never
        // hang a test.

        func event(withId eventId: String) -> AsyncStream<EventSummary?> {
            eventReadCount += 1
            return AsyncStream { $0.finish() }
        }

        func eventDetail(eventId: String) -> AsyncStream<EventPrivateDetailSnapshot> {
            privateDetailReadCount += 1
            return AsyncStream { $0.finish() }
        }

        func myRsvp(eventId: String, uid: String) -> AsyncStream<RsvpStatus?> {
            AsyncStream { $0.finish() }
        }

        func submitRsvp(eventId: String, uid: String, status: RsvpStatus) async throws {}

        func currentUserId() -> String? { nil }
    }

    private final class FakeEventChatRepository: EventChatRepository, @unchecked Sendable {
        func messages(eventId: String) -> AsyncStream<EventChatMessagesState> {
            AsyncStream { $0.finish() }
        }

        func enabled() -> AsyncStream<Bool> {
            AsyncStream { continuation in
                continuation.yield(true)
                continuation.finish()
            }
        }

        func post(eventId: String, message: String) async throws {}
        func report(eventId: String, messageId: String, reason: ChatReportReason) async throws {}
        func currentUserId() -> String? { "me" }
    }

    // MARK: - fixtures

    private static func event(
        _ id: String,
        startsAt: Date? = Date(timeIntervalSince1970: 1_700_000_000),
        going: Int = 0
    ) -> EventSummary {
        EventSummary(
            id: id,
            title: "Event \(id)",
            summary: nil,
            startsAt: startsAt,
            endsAt: nil,
            approximateArea: nil,
            locationName: nil,
            latitude: nil,
            longitude: nil,
            isOfficial: false,
            status: .published,
            counts: RsvpCounts(going: going, maybe: 0, notGoing: 0)
        )
    }

    /// Polls until `predicate` holds, yielding to let the coordinator's
    /// subscription task drain the stream. Fails the test on timeout.
    @MainActor
    private func waitForState(
        of coordinator: EventsCoordinator,
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line,
        until predicate: (EventsListUiState) -> Bool
    ) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while clock.now < deadline {
            if predicate(coordinator.state) { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail(
            "Timed out waiting for state; last: \(coordinator.state)",
            file: file,
            line: line
        )
    }

    // MARK: - state mapping

    @MainActor
    func testInitialStateIsLoadingBeforeStart() {
        let coordinator = EventsCoordinator(repository: FakeEventsRepository())
        XCTAssertEqual(coordinator.state, .loading)
    }

    @MainActor
    func testLoadedSnapshotWithItemsBecomesLoaded() async {
        let repository = FakeEventsRepository()
        let events = [Self.event("a"), Self.event("b")]
        repository.script([.loaded(events)])
        let coordinator = EventsCoordinator(repository: repository)

        coordinator.start()
        await waitForState(of: coordinator) { $0 == .loaded(events) }
        XCTAssertEqual(repository.subscribeCount, 1)
    }

    @MainActor
    func testLoadedSnapshotWithNoItemsBecomesEmpty() async {
        let repository = FakeEventsRepository()
        repository.script([.loaded([])])
        let coordinator = EventsCoordinator(repository: repository)

        coordinator.start()
        await waitForState(of: coordinator) { $0 == .empty }
    }

    @MainActor
    func testListenerFailureCarriesTheBareStatusCode() async {
        let repository = FakeEventsRepository()
        repository.script([.failed(code: "FAILED_PRECONDITION")])
        let coordinator = EventsCoordinator(repository: repository)

        coordinator.start()
        await waitForState(of: coordinator) { $0 == .failed(code: "FAILED_PRECONDITION") }
    }

    @MainActor
    func testLaterSnapshotUpdatesALoadedList() async {
        let repository = FakeEventsRepository()
        let initial = [Self.event("a")]
        repository.script([.loaded(initial)])
        let coordinator = EventsCoordinator(repository: repository)

        coordinator.start()
        await waitForState(of: coordinator) { $0 == .loaded(initial) }

        let updated = [Self.event("a"), Self.event("b")]
        repository.emit(.loaded(updated))
        await waitForState(of: coordinator) { $0 == .loaded(updated) }
        XCTAssertEqual(repository.subscribeCount, 1)
    }

    @MainActor
    func testRecentListSurvivesNetworkFailureButNotPermissionLoss() async {
        let repository = FakeEventsRepository()
        let rows = [Self.event("a")]
        repository.script([.loaded(rows)])
        let coordinator = EventsCoordinator(repository: repository)
        coordinator.start()
        await waitForState(of: coordinator) { $0 == .loaded(rows) }
        repository.emit(.failed(code: "UNAVAILABLE"))
        await waitForState(of: coordinator) { _ in coordinator.refreshFailed }
        XCTAssertEqual(coordinator.state, .loaded(rows))
        repository.emit(.failed(code: "PERMISSION_DENIED"))
        await waitForState(of: coordinator) { $0 == .failed(code: "PERMISSION_DENIED") }
        XCTAssertFalse(coordinator.refreshFailed)
    }

    // MARK: - start/reload semantics

    @MainActor
    func testStartIsIdempotent() async {
        let repository = FakeEventsRepository()
        let events = [Self.event("a")]
        repository.script([.loaded(events)])
        let coordinator = EventsCoordinator(repository: repository)

        coordinator.start()
        await waitForState(of: coordinator) { $0 == .loaded(events) }
        coordinator.start()

        // A second start must neither re-subscribe nor flash back to loading.
        XCTAssertEqual(repository.subscribeCount, 1)
        XCTAssertEqual(coordinator.state, .loaded(events))
    }

    @MainActor
    func testReloadReturnsToLoadingBeforeTheNewSnapshot() async {
        let repository = FakeEventsRepository()
        repository.script([.loaded([Self.event("a")])])
        let coordinator = EventsCoordinator(repository: repository)

        coordinator.start()
        await waitForState(of: coordinator) { $0 != .loading }

        // The re-subscribed stream emits nothing yet — reload must show
        // loading, not linger on the stale list.
        repository.script([])
        coordinator.reload()
        XCTAssertEqual(coordinator.state, .loading)
        XCTAssertEqual(repository.subscribeCount, 2)
    }

    @MainActor
    func testReloadRecoversFromAFailure() async {
        let repository = FakeEventsRepository()
        repository.script([.failed(code: "UNAVAILABLE")])
        let coordinator = EventsCoordinator(repository: repository)

        coordinator.start()
        await waitForState(of: coordinator) { $0 == .failed(code: "UNAVAILABLE") }

        let events = [Self.event("a")]
        repository.script([.loaded(events)])
        coordinator.reload()
        await waitForState(of: coordinator) { $0 == .loaded(events) }
        XCTAssertEqual(repository.subscribeCount, 2)
    }

    @MainActor
    func testEventChatCanBecomeEnabledWithoutRebuildingTheEventsList() {
        let repository = FakeEventsRepository()
        let coordinator = EventsCoordinator(repository: repository)

        XCTAssertFalse(coordinator.makeDetailCoordinator(eventId: "event").eventChatEnabled)

        coordinator.updateEventChatRepository(FakeEventChatRepository())

        XCTAssertTrue(coordinator.makeDetailCoordinator(eventId: "event").eventChatEnabled)
        XCTAssertEqual(repository.subscribeCount, 0)
    }

    // MARK: - map teaser lifecycle

    private static func mapEvent(_ id: String, endsAt: Date? = nil) -> EventSummary {
        EventSummary(id: id, title: id, summary: nil, startsAt: nil, endsAt: endsAt,
            approximateArea: nil, locationName: "Kungsbacka", latitude: 57.5, longitude: 12.0,
            isOfficial: false, status: .published, counts: .empty)
    }

    @MainActor
    func testMapAndListShareOneTeaserListenerWithoutPrivateReads() async {
        let repository = FakeEventsRepository()
        let events = [Self.mapEvent("public")]
        repository.script([.loaded(events)])
        let coordinator = EventsCoordinator(repository: repository)
        coordinator.startMap()
        await waitForState(of: coordinator) { $0 == .loaded(events) }
        coordinator.start()
        coordinator.startMap()
        XCTAssertEqual(coordinator.mapEvents, events)
        XCTAssertEqual(coordinator.mapEvent(id: "public"), events.first)
        XCTAssertEqual(repository.subscribeCount, 1)
        XCTAssertEqual(repository.eventReadCount, 0)
        XCTAssertEqual(repository.privateDetailReadCount, 0)
        coordinator.stop()
    }

    @MainActor
    func testMapSelectionRejectsRemovedFailedReloadedAndStoppedItems() async {
        let repository = FakeEventsRepository()
        let events = [Self.mapEvent("public")]
        repository.script([.loaded(events)])
        let coordinator = EventsCoordinator(repository: repository)
        coordinator.startMap()
        await waitForState(of: coordinator) { $0 == .loaded(events) }
        repository.emit(.loaded([]))
        await waitForState(of: coordinator) { $0 == .empty }
        XCTAssertNil(coordinator.mapEvent(id: "public"))
        repository.emit(.loaded(events))
        await waitForState(of: coordinator) { $0 == .loaded(events) }
        repository.emit(.failed(code: "PERMISSION_DENIED"))
        await waitForState(of: coordinator) { $0 == .failed(code: "PERMISSION_DENIED") }
        XCTAssertTrue(coordinator.mapEvents.isEmpty)
        XCTAssertNil(coordinator.mapEvent(id: "public"))
        repository.script([.loaded(events)])
        coordinator.reload()
        XCTAssertTrue(coordinator.mapEvents.isEmpty)
        await waitForState(of: coordinator) { $0 == .loaded(events) }
        coordinator.stop()
        XCTAssertTrue(coordinator.mapEvents.isEmpty)
        XCTAssertNil(coordinator.mapEvent(id: "public"))
        XCTAssertEqual(coordinator.state, .loading)
        coordinator.startMap()
        await waitForState(of: coordinator) { $0 == .loaded(events) }
        XCTAssertEqual(repository.subscribeCount, 3)
        coordinator.stop()
    }

    @MainActor
    func testExpiryWakeRemovesPinsWithoutAnotherSnapshotOrListener() async {
        let repository = FakeEventsRepository()
        let end = Date().addingTimeInterval(1)
        let events = [Self.mapEvent("ending", endsAt: end)]
        repository.script([.loaded(events)])
        let coordinator = EventsCoordinator(repository: repository)
        coordinator.startMap()
        await waitForState(of: coordinator) { $0 == .loaded(events) }
        XCTAssertEqual(coordinator.mapEvents, events)
        await waitForState(of: coordinator, timeout: 3) { _ in coordinator.mapEvents.isEmpty }
        XCTAssertEqual(coordinator.state, .loaded(events))
        XCTAssertNil(coordinator.mapEvent(id: "ending"))
        XCTAssertEqual(repository.subscribeCount, 1)
        coordinator.stop()
    }

    @MainActor
    func testForegroundRefreshRechecksClockWithoutResubscribing() async {
        let repository = FakeEventsRepository()
        let end = Date().addingTimeInterval(60)
        let events = [Self.mapEvent("ending", endsAt: end), Self.mapEvent("untimed")]
        repository.script([.loaded(events)])
        let coordinator = EventsCoordinator(repository: repository)
        coordinator.startMap()
        await waitForState(of: coordinator) { $0 == .loaded(events) }
        // Selection checks the current clock even before the scheduled wake.
        XCTAssertNotNil(coordinator.mapEvent(id: "ending", now: end))
        XCTAssertNil(coordinator.mapEvent(id: "ending", now: end.addingTimeInterval(0.001)))
        coordinator.refreshMapPins(now: end.addingTimeInterval(1))
        XCTAssertEqual(coordinator.mapEvents.map(\.id), ["untimed"])
        XCTAssertNil(coordinator.mapEvent(id: "ending"))
        XCTAssertEqual(repository.subscribeCount, 1)
        coordinator.stop()
    }
}
