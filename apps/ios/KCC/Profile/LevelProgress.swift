import FirebaseCore
import FirebaseFirestore
import SwiftUI

enum LevelCurve {
    static let maximum = 50
    static let maximumXP = 10_400
    private static let earlyThresholds = [0, 5, 15, 30, 50, 70, 95, 125, 160, 200]

    static func threshold(for level: Int) -> Int {
        let bounded = min(maximum, max(1, level))
        if bounded <= 10 { return earlyThresholds[bounded - 1] }
        let steps = bounded - 10
        return 200 + 55 * steps + 5 * steps * steps
    }
}

enum MembershipEmblem: String, Sendable {
    case plus = "Plus"
    case supporter = "Supporter"

    var preferenceField: String {
        switch self {
        case .plus: "showPlusBadge"
        case .supporter: "showSupporterBadge"
        }
    }

    var tint: Color {
        switch self {
        case .plus: KccTheme.secondary
        case .supporter: KccTheme.driver
        }
    }
}

struct PublicLevelIdentity: Equatable, Sendable {
    var level: Int? = nil
    var membership: MembershipEmblem? = nil
    var showsMembership = true
    var club: ClubBadge? = nil

    static func fromMap(_ fields: [String: Any]) -> Self {
        let level = fields["level"] as? Int
        let membership: MembershipEmblem? = if fields["supporterBadgeEligible"] as? Bool == true {
            .supporter
        } else if fields["plusBadgeEligible"] as? Bool == true {
            .plus
        } else { nil }
        return Self(
            level: level.flatMap { (1...LevelCurve.maximum).contains($0) ? $0 : nil },
            membership: membership,
            showsMembership: membership.map { fields[$0.preferenceField] as? Bool != false } ?? true,
            club: ClubBadge.fromField(fields["clubBadge"])
        )
    }
}

struct LevelCelebrationCue: Hashable, Sendable {
    let level: Int
    let showsStartLevel: Bool

    var duration: Int {
        if showsStartLevel || level == 50 { return 3 }
        return level.isMultiple(of: 10) ? 2 : 1
    }

    static func pending(
        progress: LevelProgress, previousLevel: Int?, startSummarySeen: Bool
    ) -> Self? {
        if progress.wasMigrated && !startSummarySeen {
            return Self(level: progress.startLevel ?? progress.level, showsStartLevel: true)
        }
        guard progress.level > max(previousLevel ?? 0, 1) else { return nil }
        return Self(level: progress.level, showsStartLevel: false)
    }
}

struct LevelProgress: Equatable, Sendable {
    enum Milestone: Int, CaseIterable, Identifiable, Sendable {
        case profile = 10, social = 20, event = 30, convoy = 40, legend = 50
        var id: Int { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .profile: "levels.challenge10"
            case .social: "levels.challenge20"
            case .event: "levels.challenge30"
            case .convoy: "levels.challenge40"
            case .legend: "levels.challenge50"
            }
        }
    }

    struct Requirement: Identifiable {
        let key: String
        let current: Int
        let target: Int
        var id: String { key }
        var done: Bool { current >= target }
    }

    let level: Int
    let xp: Int
    let wasMigrated: Bool
    let startLevel: Int?
    private let weekKey: String?
    private let awardedThisWeek: Int
    let profilePicture: Bool
    let garageCar: Bool
    let fiveFriends: Bool
    let wavesSent: Int
    let meetFive: Bool
    let convoysLed: Int
    let silverCategories: Int
    let goldCategories: Int

    init?(_ fields: [String: Any]) {
        guard let level = fields["level"] as? Int, (1...LevelCurve.maximum).contains(level),
              let xp = fields["xp"] as? Int, (0...LevelCurve.maximumXP).contains(xp)
        else { return nil }
        self.level = level
        self.xp = xp
        wasMigrated = fields["migratedAt"] is Timestamp
        startLevel = (fields["startLevel"] as? Int).flatMap {
            (1...LevelCurve.maximum).contains($0) ? $0 : nil
        }
        weekKey = fields["weekKey"] as? String
        awardedThisWeek = min(200, max(0, fields["weekXp"] as? Int ?? 0))
        profilePicture = fields["profilePicture"] as? Bool == true
        garageCar = fields["garageCar"] as? Bool == true
        fiveFriends = fields["fiveFriends"] as? Bool == true
        wavesSent = fields["wavesSent"] as? Int ?? 0
        meetFive = fields["meetFive"] as? Bool == true
        convoysLed = fields["convoysLed"] as? Int ?? 0
        silverCategories = fields["silverCategories"] as? Int ?? 0
        goldCategories = fields["goldCategories"] as? Int ?? 0
    }

    var weekXP: Int {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "Europe/Stockholm")!
        guard let monday = calendar.dateInterval(of: .weekOfYear, for: .now)?.start else { return 0 }
        let date = calendar.dateComponents([.year, .month, .day], from: monday)
        let key = String(format: "w%04d-%02d-%02d", date.year ?? 0, date.month ?? 0, date.day ?? 0)
        return weekKey == key ? awardedThisWeek : 0
    }

    var next: Milestone? { Milestone.allCases.first { $0.rawValue > level } }
    var lowerXP: Int { LevelCurve.threshold(for: level) }
    var upperXP: Int { LevelCurve.threshold(for: level + 1) }
    var stepXP: Int { min(max(0, xp - lowerXP), upperXP - lowerXP) }
    var remainingXP: Int { max(0, upperXP - xp) }
    var savedXP: Int { max(0, xp - upperXP) }

    func requirements(for milestone: Milestone) -> [Requirement] {
        switch milestone {
        case .profile:
            [Requirement(key: "levels.taskPicture", current: profilePicture ? 1 : 0, target: 1),
             Requirement(key: "levels.taskCar", current: garageCar ? 1 : 0, target: 1)]
        case .social:
            [Requirement(key: "levels.taskFriends", current: fiveFriends ? 1 : 0, target: 1),
             Requirement(key: "levels.taskWaves", current: wavesSent, target: 20)]
        case .event:
            [Requirement(key: "levels.taskMeet", current: meetFive ? 1 : 0, target: 1)]
        case .convoy:
            [Requirement(key: "levels.taskConvoys", current: convoysLed, target: 3)]
        case .legend:
            [Requirement(key: "levels.taskSilver", current: silverCategories, target: 3),
             Requirement(key: "levels.taskGold", current: goldCategories, target: 1)]
        }
    }
}

enum FirebaseLevelProgress {
    static func updates(uid: String) -> AsyncStream<LevelProgress?> {
        guard FirebaseApp.app() != nil else { return AsyncStream { $0.finish() } }
        let firestore = Firestore.firestore()
        if let emulator = FirebaseEmulatorHost.parse(
            ProcessInfo.processInfo.environment["FIREBASE_FIRESTORE_EMULATOR_HOST"]
        ), firestore.settings.host != "\(emulator.host):\(emulator.port)" {
            firestore.useEmulator(withHost: emulator.host, port: emulator.port)
        }
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let listener = firestore.collection("levels").document(uid).addSnapshotListener { snapshot, error in
                guard error == nil, let fields = snapshot?.data() else {
                    continuation.yield(nil)
                    return
                }
                continuation.yield(LevelProgress(fields))
            }
            let box = LevelListener(registration: listener)
            continuation.onTermination = { _ in box.registration.remove() }
        }
    }
}

private struct LevelListener: @unchecked Sendable {
    let registration: ListenerRegistration
}

private struct CurrentLevelProgressKey: EnvironmentKey {
    static let defaultValue: LevelProgress? = nil
}

extension EnvironmentValues {
    var currentLevelProgress: LevelProgress? {
        get { self[CurrentLevelProgressKey.self] }
        set { self[CurrentLevelProgressKey.self] = newValue }
    }
}
