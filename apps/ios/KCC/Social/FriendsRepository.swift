import Foundation

/// Friends access — the iOS port of Android's `FriendsRepository`.
///
/// Every operation is a member-gated europe-west1 callable; there is NO
/// client Firestore listener for the friend graph (it is read via
/// `friend-list` and re-fetched after each mutation), mirroring the
/// callable-only-write model in firebase/firestore.rules. Firebase-free
/// protocol so ``FriendsCoordinator`` is unit-testable with fakes.
protocol FriendsRepository: AnyObject, Sendable {
    /// Fetches the caller's friends + incoming/outgoing pending requests.
    func list() async -> FriendsResult

    /// Sends a request to whoever owns `nickname` (may be ambiguous).
    func sendRequest(nickname: String) async -> SendRequestResult

    /// Sends a request to a specific uid (used to resolve an ambiguity).
    func sendRequest(toUid: String) async -> SendRequestResult

    /// Accepts or declines an incoming request.
    func respond(requestId: String, accept: Bool) async -> RespondResult

    /// Withdraws the caller's own pending outgoing request to `toUid`.
    ///
    /// Addressed by RECIPIENT rather than by request id: the backend derives
    /// the request document from (caller, toUid), so a caller can only ever
    /// cancel a request they themselves sent. Idempotent; an already-handled
    /// (or never sent) request is a no-op.
    func cancelRequest(toUid: String) async -> CancelResult

    /// Removes an established friend. Idempotent.
    func remove(friendUid: String) async -> RemoveResult
}

/// Reads members' PUBLIC Crown Points balances — the same denormalized
/// `pointsLedger/{uid}.balance` the member profile surfaces as its headline
/// number (Android: `FriendPointsRepository`). Firebase-free so
/// ``FriendsCoordinator`` stays unit-testable with a fake.
protocol FriendPointsRepository: AnyObject, Sendable {
    /// Best-effort per-uid balance lookup for the friends list. A uid with no
    /// wallet — or one whose read failed — is simply ABSENT from the returned
    /// map (the screen renders that as 0), so a points read can never fail or
    /// block the friends list itself.
    func balances(for uids: [String]) async -> [String: Int64]
}

// The shell creates a new actor per authenticated session. Coalesce list work
// across inbox, profile, convoy and friends. A mutation fences late responses.
actor SessionFriends: FriendsRepository {
    private let source: any FriendsRepository
    private var pending: Task<FriendsResult, Never>?
    private var last: (ContinuousClock.Instant, FriendsResult)?
    private var generation = 0

    init(_ source: any FriendsRepository) { self.source = source }

    func invalidate() {
        generation += 1
        pending?.cancel()
        pending = nil
        last = nil
    }

    func list() async -> FriendsResult {
        if let last, last.0.duration(to: .now) < .seconds(15) { return last.1 }
        let request = generation
        let task = pending ?? Task { [source] in await source.list() }
        pending = task
        let result = await task.value
        guard generation == request else { return .failed(.generic) }
        pending = nil
        if case .loaded = result { last = (.now, result) }
        return result
    }

    func sendRequest(nickname: String) async -> SendRequestResult {
        invalidate(); defer { invalidate() }
        return await source.sendRequest(nickname: nickname)
    }
    func sendRequest(toUid: String) async -> SendRequestResult {
        invalidate(); defer { invalidate() }
        return await source.sendRequest(toUid: toUid)
    }
    func respond(requestId: String, accept: Bool) async -> RespondResult {
        invalidate(); defer { invalidate() }
        return await source.respond(requestId: requestId, accept: accept)
    }
    func cancelRequest(toUid: String) async -> CancelResult {
        invalidate(); defer { invalidate() }
        return await source.cancelRequest(toUid: toUid)
    }
    func remove(friendUid: String) async -> RemoveResult {
        invalidate(); defer { invalidate() }
        return await source.remove(friendUid: friendUid)
    }
}
