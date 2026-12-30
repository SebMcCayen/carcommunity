import SwiftUI

/// The member's own BADGE WALL — every rung of every ladder, earned lit and
/// unearned greyed, with unlock dates and the climb to the next rung, plus the
/// standalone milestones the member holds. The iOS port of Android's
/// own-profile badge wall (`badges/BadgeWall.kt` +
/// `profile/ProfileBadgesSection.kt`), including its milestones behaviour:
/// unlike a ladder rung, an unheld milestone is never rendered as a locked
/// goal — several (`early_tester`, the per-season podium badges) are granted
/// by an admin or by a one-off event rather than earned by climbing, so there
/// is nothing actionable to show as "locked".
///
/// The signed-in profile hosts this reusable wall with an injected coordinator.
/// The argument-free initializer remains available for a standalone destination
/// and builds its own coordinator from the feature-level factory.
///
/// Presentational only beyond the coordinator it drives: it renders the
/// pre-folded ``BadgeShowcase`` and reads no backend itself.
struct BadgesWall: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.recordedLoginDay) private var recordedLoginDay
    @State private var coordinator: BadgesCoordinator
    private let isEmbedded: Bool

    /// Production wiring: builds the coordinator from the feature-level factory.
    /// In a config-less build the factory returns nil and the coordinator
    /// settles on ``BadgesUiState/unavailable``. The uid is resolved by the
    /// coordinator from the repository's own session seam.
    init() {
        self.init(
            coordinator: BadgesCoordinator(repository: FirebaseBadgesRepository.createIfAvailable())
        )
    }

    /// Preview/test seam: inject a coordinator (typically fed by a fake
    /// repository). Embedded walls rely on their parent's scroll container so
    /// the profile has a single vertical gesture and accessibility surface.
    init(coordinator: BadgesCoordinator, isEmbedded: Bool = false) {
        _coordinator = State(initialValue: coordinator)
        self.isEmbedded = isEmbedded
    }

    var body: some View {
        Group {
            if isEmbedded {
                wallContent
            } else {
                ScrollView {
                    wallContent
                }
                .kccReadingSurface(pageBackground: true)
            }
        }
        .tint(KccTheme.driver)
        .task(id: recordedLoginDay) {
            if scenePhase == .active { coordinator.start() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { coordinator.start() }
        }
    }

    private var wallContent: some View {
        VStack(alignment: .leading, spacing: KccSpacing.s5) {
            Text("badges.screenTitle")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)

            content
        }
        .padding(isEmbedded ? 0 : KccSpacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var content: some View {
        switch coordinator.state {
        case .loading:
            PagePlaceholder()
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, KccSpacing.s8)
        case .unavailable:
            Text("memberProfile.badgesUnavailable")
                .font(.body)
                .foregroundStyle(KccTheme.secondary)
        case .failed:
            VStack(alignment: .leading, spacing: KccSpacing.s3) {
                Text("memberProfile.badgesLoadError")
                    .font(.body)
                    .foregroundStyle(KccTheme.secondary)
                Button { coordinator.reload() } label: {
                    Text("badges.retry").frame(minHeight: 48)
                }
                .buttonStyle(.bordered)
            }
        case .empty(let showcase), .loaded(let showcase):
            BadgeWallContent(showcase: showcase)
        }
    }
}

/// The wall itself, given a folded showcase — shared by the earned and
/// zero-earned states (the zero-earned wall is the same catalog rendered as a
/// menu of goals, so the only difference is the header copy).
struct BadgeWallContent: View {
    let showcase: BadgeShowcase

    var body: some View {
        VStack(alignment: .leading, spacing: KccSpacing.s5) {
            header

            let unfinished = showcase.laddersInProgress
            if !unfinished.isEmpty {
                Text("badgeShowcase.progressTitle")
                    .font(.title3.bold()).accessibilityAddTraits(.isHeader)
                ForEach(unfinished) { progress in
                    LadderProgressRow(progress: progress)
                }
            }

            AllAwardsGrid(showcase: showcase)
        }
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: KccSpacing.s2) {
            Text(BadgeText.subtitle(earned: showcase.earnedCount, total: showcase.totalCount))
                .font(.subheadline)
                .foregroundStyle(KccTheme.secondary)

            if !showcase.hasAnyBadge {
                Text("badgeShowcase.emptyTitle")
                    .font(.headline)
                Text("badgeShowcase.emptyBody")
                    .font(.subheadline)
                    .foregroundStyle(KccTheme.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .kccContentCard()
    }
}

// MARK: - Progress rows

/// The climb: target rung, what it takes, and a bar when the counter is
/// knowable — Android's `LadderProgressRow`.
struct LadderProgressRow: View {
    let progress: LadderProgress

    var body: some View {
        let ladder = progress.ladder
        if let next = progress.nextRung {
            let threshold = formatLadderValue(unit: ladder.unit, value: next.threshold)
            VStack(alignment: .leading, spacing: KccSpacing.s1) {
                SocialFlow {
                    Text(LocalizedStringKey(BadgeStrings.ladderNameKey(ladder.id)))
                        .font(.body)
                    SocialFlowSpacer()
                    Text(BadgeText.nextTier(tierName: tierName(next.tier)))
                        .font(.subheadline)
                        .foregroundStyle(KccTheme.secondary)
                }
                Text(BadgeText.ladderRequirement(ladder.id, threshold: threshold))
                    .font(.subheadline)
                    .foregroundStyle(KccTheme.secondary)

                if let fraction = progress.fractionToNext {
                    ProgressView(value: fraction)
                        .tint(KccTheme.driver)
                }
                LadderCounts(progress: progress, target: threshold)
                if progress.observedValue == nil && progress.personalBest == nil {
                    // No honest client-readable counter yet — say so rather
                    // than draw a bar the app cannot back up.
                    Text(LocalizedStringKey(BadgeStrings.ladderTaglineKey(ladder.id)))
                        .font(.footnote)
                        .foregroundStyle(KccTheme.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .kccContentCard()
        }
    }

    private func tierName(_ tier: BadgeTier) -> String {
        String(localized: String.LocalizationValue(BadgeStrings.tierNameKey(tier)))
    }
}

private struct LadderCounts: View {
    let progress: LadderProgress
    var target: String?

    var body: some View {
        VStack(alignment: .leading, spacing: KccSpacing.s1) {
            if let value = progress.observedValue {
                let formatted = formatLadderValue(unit: progress.ladder.unit, value: value)
                let count = target.map { BadgeText.progressCount(current: formatted, target: $0) } ?? formatted
                switch progress.ladder.id {
                case .trogen: Text(BadgeText.count("badgeShowcase.currentStreak", count))
                case .samlare: Text(BadgeText.count("badgeShowcase.currentGarage", count))
                default: Text(target == nil ? BadgeText.count("badgeShowcase.total", count) : count)
                }
            }
            if let best = progress.personalBest {
                Text(BadgeText.count("badgeShowcase.personalBest", String(best)))
            }
        }
        .font(.footnote)
        .foregroundStyle(KccTheme.secondary)
    }
}

// MARK: - Full wall grid

/// Every rung of every ladder plus the standalone milestones — Android's
/// `AllAwardsGrid`. Earned rungs are lit with their tier colour and carry
/// their unlock date; unearned rungs are greyed.
private struct AllAwardsGrid: View {
    let showcase: BadgeShowcase

    @Environment(\.dynamicTypeSize) private var typeSize
    private var columns: [GridItem] {
        typeSize.isAccessibilitySize ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 104), spacing: KccSpacing.s3)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KccSpacing.s5) {
            ForEach(showcase.ladders) { progress in
                let earnedKeys = Set(progress.earnedRungs.map(\.badgeKey))
                VStack(alignment: .leading, spacing: KccSpacing.s3) {
                    Text(LocalizedStringKey(BadgeStrings.ladderNameKey(progress.ladder.id)))
                        .font(.headline)
                    if progress.isComplete { LadderCounts(progress: progress) }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: KccSpacing.s3) {
                        ForEach(progress.ladder.rungs, id: \.badgeKey) { rung in
                            let earned = earnedKeys.contains(rung.badgeKey)
                            BadgeMedallionTile(
                                tier: rung.tier,
                                earned: earned,
                                label: tierName(rung.tier),
                                ladderName: ladderName(progress.ladder.id),
                                awardedAt: earned ? showcase.awardedAtByKey[rung.badgeKey] : nil
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .kccContentCard()
            }

            if !showcase.milestones.isEmpty {
                VStack(alignment: .leading, spacing: KccSpacing.s3) {
                    Text("badgeShowcase.milestonesTitle")
                        .font(.headline)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: KccSpacing.s3) {
                        ForEach(showcase.milestones) { milestone in
                            let name = milestoneName(milestone)
                            BadgeMedallionTile(
                                tier: nil,
                                earned: true,
                                label: name,
                                ladderName: name,
                                awardedAt: milestone.awardedAt
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .kccContentCard()
            }
        }
    }

    private func ladderName(_ id: BadgeLadderId) -> String {
        String(localized: String.LocalizationValue(BadgeStrings.ladderNameKey(id)))
    }

    private func tierName(_ tier: BadgeTier) -> String {
        String(localized: String.LocalizationValue(BadgeStrings.tierNameKey(tier)))
    }

    /// The localized milestone name, or the award doc's denormalized Swedish
    /// name, or the key — Android's `milestoneNameFor`.
    private func milestoneName(_ milestone: MilestoneBadge) -> String {
        if let key = BadgeStrings.badgeNameKey(for: milestone.key) {
            return String(localized: String.LocalizationValue(key))
        }
        return milestone.fallbackName ?? milestone.key
    }
}

/// One badge in the wall: a tier-coloured medallion, its label, and either its
/// unlock date (earned) or a "no tier yet" caption (locked) — Android's
/// `BadgeMedallionTile`.
struct BadgeMedallionTile: View {
    let tier: BadgeTier?
    let earned: Bool
    let label: String
    let ladderName: String
    let awardedAt: Date?

    var body: some View {
        VStack(spacing: KccSpacing.s1) {
            BadgeMedallion(tier: tier, earned: earned)
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(earned ? KccTheme.text : KccTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let caption {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(KccTheme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .padding(KccSpacing.s2)
        .background(KccTheme.subtle, in: RoundedRectangle(cornerRadius: KccRadius.md))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityLabel))
    }

    /// The second caption line — the unlock date (earned, dated), the "no
    /// tier yet" hint (locked), or nil when earned but undated (an
    /// admin-granted award whose document carries no `awardedAt`). Nil omits
    /// the line entirely rather than reserving blank vertical space for it —
    /// Android's `BadgeMedallionTile` likewise renders no caption `Text` at
    /// all when its `caption` parameter is null.
    private var caption: String? {
        if earned, let awardedAt {
            return BadgeText.awardedOn(date: awardedAt)
        }
        if earned {
            return nil
        }
        return String(localized: "badgeShowcase.noTierYet")
    }

    /// The spoken label. For an earned, dated badge this appends the unlock
    /// date so VoiceOver carries the same information the caption line shows
    /// visually — the tile collapses its children into this one label
    /// (`accessibilityElement(children: .ignore)`), so without this the date
    /// would be silently dropped rather than merely unspoken.
    private var accessibilityLabel: String {
        let key = earned ? "badgeShowcase.medallionEarned" : "badgeShowcase.medallionLocked"
        let spoken = tier == nil ? label : "\(ladderName) \(label)"
        let base = String.localizedStringWithFormat(String(localized: String.LocalizationValue(key)), spoken)
        guard earned, let awardedAt else { return base }
        // `badgeShowcase.medallionEarned` already reads "…, unlocked"; append
        // just the formatted date, not `BadgeText.awardedOn`'s own "Unlocked
        // <date>" template, or VoiceOver doubles up as "…, unlocked, Unlocked
        // <date>".
        return "\(base), \(awardedAt.formatted(date: .abbreviated, time: .omitted))"
    }
}

/// The medallion glyph: a tier-coloured rosette, dimmed when locked. A single
/// SF Symbol stands in for Android's per-ladder drawn glyph; the tier colour
/// carries the rank, and the greyed treatment carries the locked state.
struct BadgeMedallion: View {
    let tier: BadgeTier?
    let earned: Bool

    private static let size: CGFloat = 44

    var body: some View {
        Circle()
            .fill(earned ? fillColor.opacity(0.18) : Color.secondary.opacity(0.12))
            .frame(width: Self.size, height: Self.size)
            .overlay(
                Image(systemName: "rosette")
                    .font(.system(size: Self.size * 0.5, weight: .semibold))
                    .foregroundStyle(earned ? fillColor : Color.secondary.opacity(0.5))
            )
            .overlay(
                Circle().strokeBorder(
                    earned ? fillColor.opacity(0.55) : Color.secondary.opacity(0.25),
                    lineWidth: 1.5
                )
            )
    }

    /// Tier colour, from the design palette. A milestone (no tier) uses the
    /// brand gold, like an earned reward.
    private var fillColor: Color {
        switch tier {
        case .brons: return Color(red: 176 / 255, green: 121 / 255, blue: 65 / 255)
        case .silver: return KccPalette.silverGrey
        case .guld: return KccPalette.crownGold
        case .platina: return Color(red: 156 / 255, green: 174 / 255, blue: 186 / 255)
        case nil: return KccPalette.crownGold
        }
    }
}

// MARK: - Formatted strings

/// Formats the badge wall's positional-argument strings from the generated
/// catalog — the iOS analog of Android resolving `stringResource(id, args…)`.
/// Kept in one place so every `%1$…` template is filled the same way.
enum BadgeText {
    /// `%1$lld of %2$lld unlocked`.
    static func subtitle(earned: Int, total: Int) -> String {
        // The catalog string is `%1$lld of %2$lld unlocked` (a 64-bit format
        // specifier); pass Int64 explicitly rather than relying on Int's
        // CVarArg encoding to happen to match on every current ABI.
        String.localizedStringWithFormat(template("badgeShowcase.subtitle"), Int64(earned), Int64(total))
    }

    /// `Next: %1$@`.
    static func nextTier(tierName: String) -> String {
        String.localizedStringWithFormat(template("badgeShowcase.nextTier"), tierName)
    }

    /// `%1$@ / %2$@`.
    static func progressCount(current: String, target: String) -> String {
        String.localizedStringWithFormat(template("badgeShowcase.progressCount"), current, target)
    }

    static func count(_ key: String, _ value: String) -> String {
        String.localizedStringWithFormat(template(key), value)
    }

    /// The ladder's requirement sentence with its single threshold.
    static func ladderRequirement(_ id: BadgeLadderId, threshold: String) -> String {
        String.localizedStringWithFormat(template(BadgeStrings.ladderRequirementKey(id)), threshold)
    }

    /// `Unlocked <date>` — the award's date, medium style, in the current
    /// locale.
    static func awardedOn(date: Date) -> String {
        let formatted = date.formatted(date: .abbreviated, time: .omitted)
        return String.localizedStringWithFormat(template("badgeShowcase.awardedOn"), formatted)
    }

    private static func template(_ key: String) -> String {
        String(localized: String.LocalizationValue(key))
    }
}

#Preview("Loaded") {
    BadgesWall(coordinator: BadgesCoordinator(repository: PreviewBadgesRepository()))
}

/// A tiny in-file fake so the SwiftUI preview renders a populated wall without
/// Firebase. Not used outside previews.
private final class PreviewBadgesRepository: BadgesRepository, @unchecked Sendable {
    func observeBadges(uid: String) -> AsyncStream<BadgesSnapshot> {
        AsyncStream { continuation in
            continuation.yield(
                .loaded([
                    Badge(key: "kronjagare_brons", fallbackName: "Kronjägare Brons", awardedAt: Date()),
                    Badge(key: "traffrav_brons", fallbackName: "Träffräv Brons", awardedAt: Date()),
                    Badge(key: "first_event", fallbackName: "Första träffen", awardedAt: Date()),
                ])
            )
            continuation.finish()
        }
    }

    func fetchMyProgress() async -> BadgeCounters? {
        BadgeCounters(crownsCollected: 12, verifiedEventsAttended: 2)
    }

    func currentUserId() -> String? { "preview-uid" }
}
