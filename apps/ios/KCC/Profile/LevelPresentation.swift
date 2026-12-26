import SwiftUI

struct RoyalRacingAvatarFrame: ViewModifier {
    let level: Int?
    var compact = false

    @ViewBuilder func body(content: Content) -> some View {
        if let level, level >= 10, !compact {
            content.scaleEffect(CGFloat(0.9))
                .overlay {
                    Image(Self.frameName(level)).resizable().scaledToFit().accessibilityHidden(true)
                }
        } else if let level, level >= 10 {
            content.overlay {
                Circle().strokeBorder(gradient(level), lineWidth: 2)
            }
            .overlay(alignment: .bottom) {
                Image(systemName: "crown.fill")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(gradient(level))
                    .padding(.horizontal, 2)
                    .padding(.vertical, 1)
                    .background(Color(red: 0.08, green: 0.09, blue: 0.12), in: Capsule())
                    .offset(y: 2)
                    .accessibilityHidden(true)
            }
        } else { content }
    }

    private func gradient(_ level: Int) -> LinearGradient {
        let colors: [Color] = switch level {
        case 10..<20: [Color(red: 0.96, green: 0.73, blue: 0.52), Color(red: 0.67, green: 0.34, blue: 0.17)]
        case 20..<30: [.white, Color(red: 0.48, green: 0.61, blue: 0.72)]
        case 30..<40: [Color(red: 1, green: 0.89, blue: 0.53), KccPalette.crownGold]
        case 40..<50: [KccPalette.crownGold, Color(red: 0.19, green: 0.21, blue: 0.25)]
        default: [.white, KccPalette.crownGold]
        }
        return LinearGradient(colors: [colors[0], colors[1], colors[0]], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func frameName(_ level: Int) -> String {
        switch level {
        case 10..<20: "level_bronze"
        case 20..<30: "level_silver"
        case 30..<40: "level_gold"
        case 40..<50: "level_carbon"
        default: "level_legend"
        }
    }
}

struct LevelNumber: View {
    let level: Int

    var body: some View {
        if level == 50 { Text("levels.legend") }
        else {
            Text(verbatim: String.localizedStringWithFormat(
                NSLocalizedString("levels.number", comment: "Unlocked level"), level
            ))
        }
    }
}

struct MembershipEmblemView: View {
    let membership: MembershipEmblem
    var showsText = false
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 14
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 4) {
            ZStack {
                Image(systemName: "shield")
                    .font(.system(size: size, weight: .semibold))
                Image(systemName: membership == .plus ? "plus" : "heart.fill")
                    .font(.system(size: size * 0.51, weight: .bold))
                    .offset(y: -size * 0.04)
            }
            .fixedSize()
            if showsText { Text(verbatim: membership.rawValue).font(.caption.weight(.semibold)) }
        }
        .foregroundStyle(tint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: membership.rawValue))
    }

    private var tint: Color {
        switch membership {
        case .plus: return KccTheme.secondary
        case .supporter:
            return colorScheme == .dark ? KccPalette.crownGold : Color(red: 0.53, green: 0.35, blue: 0.08)
        }
    }
}

struct ProfileIdentityLine: View {
    let name: String
    let identity: PublicLevelIdentity

    var body: some View {
        SocialFlow {
            Text(verbatim: name).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let badge = identity.membership, identity.showsMembership {
                MembershipEmblemView(membership: badge, showsText: true)
            }
        }
    }
}

struct LevelClubLine: View {
    let club: ClubBadge
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            AsyncImage(url: club.logoURL) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else {
                    Text(verbatim: club.initials)
                        .font(.system(size: compact ? 7 : 10, weight: .bold))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(KccTheme.driver.opacity(0.24))
                }
            }
            .frame(width: compact ? 14 : 21, height: compact ? 14 : 21)
            .clipShape(Circle())
            .accessibilityHidden(true)
            Text(verbatim: club.clubName).font(compact ? .caption2 : .subheadline)
                .foregroundStyle(KccTheme.secondary)
                .lineLimit(compact ? 1 : nil)
        }
    }
}

struct LevelCelebrationOffer: Sendable {
    let cue: LevelCelebrationCue
    let finish: @MainActor @Sendable (LevelCelebrationCue) -> Void
}

private struct LevelCelebrationKey: EnvironmentKey {
    static let defaultValue: LevelCelebrationOffer? = nil
}

extension EnvironmentValues {
    var levelCelebration: LevelCelebrationOffer? {
        get { self[LevelCelebrationKey.self] }
        set { self[LevelCelebrationKey.self] = newValue }
    }
}

struct LevelCelebrationSlot: View {
    @Environment(\.levelCelebration) private var offer

    var body: some View {
        if let offer {
            LevelCelebrationView(level: offer.cue.level, startLevel: offer.cue.showsStartLevel)
                .id(offer.cue)
                .task(id: offer.cue) {
                    do { try await Task.sleep(for: .seconds(offer.cue.duration)) }
                    catch { return }
                    offer.finish(offer.cue)
                }
        }
    }
}

private struct LevelCelebrationView: View {
    let level: Int
    let startLevel: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    var body: some View {
        HStack(spacing: 6) {
            if level == 50 { Image(systemName: "flag.checkered") }
            if startLevel, level >= 10 {
                Image(RoyalRacingAvatarFrame.frameName(level)).resizable().scaledToFit().frame(width: 26, height: 26)
                    .accessibilityHidden(true)
            } else if level >= 10 { Image(systemName: "crown.fill") }
            VStack(alignment: .leading, spacing: 2) {
                if startLevel { Text("levels.start").font(.caption) }
                LevelNumber(level: level)
                if startLevel, let next = LevelProgress.Milestone.allCases.first(where: { $0.rawValue > level }) {
                    Text(next.title).font(.caption2.weight(.semibold))
                } else if level != 50, let milestone = LevelProgress.Milestone(rawValue: level) {
                    Text(milestone.title).font(.caption.weight(.semibold))
                }
            }
            if level >= 10 && level.isMultiple(of: 10) && !reduceMotion {
                Image(systemName: "sparkle")
            }
        }
        .font(.headline.weight(.bold))
        .foregroundStyle(level >= 10 ? KccPalette.crownGold : KccTheme.text)
        .shadow(color: .black.opacity(0.6), radius: 3, x: 0, y: 1)
        .opacity(entered || reduceMotion ? 1 : 0)
        .scaleEffect(entered || reduceMotion ? CGFloat(1) : CGFloat(0.9))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.23), value: entered)
        .onAppear { entered = true }
        .allowsHitTesting(false)
    }
}

struct LevelProgressCard: View {
    let progress: LevelProgress
    let onFindEvents: (() -> Void)?
    let onOpenGarage: (() -> Void)?
    @State private var showsLevels = false

    var body: some View {
        VStack(alignment: .leading, spacing: KccSpacing.s2) {
            LevelNumber(level: progress.level).font(.title3.bold())
            Text(format("levels.total", progress.xp)).font(.subheadline)
            if progress.level == LevelCurve.maximum {
                Text("levels.max").font(.headline).foregroundStyle(KccTheme.driver)
            } else {
                progressBar
                Text(format("levels.step", progress.stepXP, progress.upperXP - progress.lowerXP))
                    .font(.footnote).foregroundStyle(KccTheme.secondary)
                if progress.remainingXP > 0 {
                    Text(format("levels.remaining", progress.remainingXP, progress.level + 1)).font(.footnote)
                } else {
                    Text("levels.ready").font(.footnote)
                }
                if progress.savedXP > 0 {
                    Text(format("levels.saved", progress.savedXP)).font(.footnote)
                }
                if let next = progress.next, next == .profile || next.rawValue - progress.level <= 5 {
                    Divider()
                    milestone(next, includesXP: false)
                    if next == .event && !progress.meetFive, let onFindEvents {
                        Button(action: onFindEvents) { Text("levels.findEvents") }.buttonStyle(.bordered)
                    }
                    if next == .profile && !progress.garageCar, let onOpenGarage {
                        Button(action: onOpenGarage) { Text("levels.openGarage") }.buttonStyle(.bordered)
                    }
                }
            }
            Text(format("levels.week", progress.weekXP, 200)).font(.footnote).foregroundStyle(KccTheme.secondary)
            Button { showsLevels = true } label: { Label("levels.all", systemImage: "list.bullet") }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .kccContentCard(border: KccPalette.crownGold)
        .sheet(isPresented: $showsLevels) {
            NavigationStack {
                List {
                    Section {
                        ForEach(LevelProgress.Milestone.allCases) { milestone($0, includesXP: true) }
                    }
                    Section("levels.overview") {
                        ForEach(1...LevelCurve.maximum, id: \.self) { level in
                            HStack {
                                LevelNumber(level: level)
                                Spacer()
                                Text(format("levels.total", LevelCurve.threshold(for: level)))
                            }
                        }
                    }
                    Section { Text("levels.earningRules").font(.footnote) }
                }
                .navigationTitle("levels.all")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("levels.close") { showsLevels = false }
                    }
                }
            }
        }
    }

    private var progressBar: some View {
        let total = max(1, progress.upperXP - progress.lowerXP)
        let fraction = Double(progress.stepXP) / Double(total)
        return HStack(spacing: 3) {
            let segments = progress.level >= 20 ? 4 : 1
            ForEach(0..<segments, id: \.self) { index in
                let childFraction = min(1, max(0, fraction * Double(segments) - Double(index)))
                GeometryReader { geometry in
                    Capsule().fill(KccTheme.subtle)
                        .overlay(alignment: .leading) {
                            Capsule().fill(KccTheme.driver).frame(width: geometry.size.width * CGFloat(childFraction))
                        }
                }
                .frame(height: 7)
            }
        }
        .accessibilityHidden(true)
    }

    private func milestone(_ milestone: LevelProgress.Milestone, includesXP: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if includesXP { LevelNumber(level: milestone.rawValue) }
                Text(milestone.title).font(.headline)
            }
            if includesXP {
                Text(format("levels.total", LevelCurve.threshold(for: milestone.rawValue)))
                    .font(.footnote).foregroundStyle(KccTheme.secondary)
            }
            ForEach(progress.requirements(for: milestone)) { req in
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: req.done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(req.done ? KccTheme.driver : KccTheme.secondary)
                        .accessibilityLabel(Text(req.done ? "levels.done" : "levels.todo"))
                    Text(LocalizedStringKey(req.key))
                    if req.target > 1 {
                        Text(verbatim: "\(min(req.target, req.current)) / \(req.target)")
                            .monospacedDigit().foregroundStyle(KccTheme.secondary)
                    }
                }
                .font(.subheadline)
            }
            if milestone == .legend {
                Text("levels.badgeTiers").font(.footnote).foregroundStyle(KccTheme.secondary)
            }
            if milestone == .social {
                Text("levels.wavesLive").font(.footnote).foregroundStyle(KccTheme.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: NSLocalizedString(key, comment: ""), locale: .current, arguments: arguments)
    }
}

struct CompactChatIdentity: View {
    let identity: PublicLevelIdentity?
    let date: Date?
    let name: Text
    let alignment: HorizontalAlignment
    var onOpenProfile: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: alignment, spacing: 3))
                : AnyLayout(HStackLayout(spacing: 5))
            layout {
                if let onOpenProfile {
                    Button(action: onOpenProfile) { nameText }.buttonStyle(.plain)
                } else { nameText }
                if let identity, let membership = identity.membership, identity.showsMembership {
                    MembershipEmblemView(membership: membership)
                }
                if let level = identity?.level {
                    LevelNumber(level: level).font(.caption2).foregroundStyle(KccTheme.secondary).fixedSize()
                }
                if let date {
                    Text(date, style: .time).font(.caption2).foregroundStyle(KccTheme.secondary).fixedSize()
                }
            }
            if let club = identity?.club {
                LevelClubLine(club: club, compact: true)
            }
        }
    }

    private var nameText: some View {
        name.font(.caption.weight(.semibold))
            .foregroundStyle(KccChatColors.readingAccent)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
    }
}

/// Watches the public identity only for the lifetime of a visible message row.
struct ChatSenderIdentityReader<Content: View>: View {
    let senderUid: String?
    @ViewBuilder let content: (UserProfile?) -> Content
    @State private var profile: UserProfile?

    var body: some View {
        content(profile)
            .task(id: senderUid) {
                profile = nil
                guard let senderUid, !senderUid.isEmpty, !senderUid.contains("/"),
                      let repository = FirebaseUserProfileRepository.createIfAvailable() else { return }
                for await update in repository.profileUpdates(uid: senderUid) {
                    guard !Task.isCancelled else { return }
                    if case .loaded(let user) = update { profile = user }
                    else { profile = nil }
                }
            }
    }
}

struct PublicChatSenderHeader: View {
    let senderUid: String?
    let name: String
    let date: Date?
    @State private var avatarURL: URL?

    var body: some View {
        ChatSenderIdentityReader(senderUid: senderUid) { profile in
            HStack(alignment: .top, spacing: KccSpacing.s1) {
                AsyncImage(url: avatarURL) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else {
                        Image(systemName: "person.fill")
                            .foregroundStyle(KccTheme.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(KccTheme.subtle)
                    }
                }
                .frame(width: 32, height: 32)
                .clipShape(Circle())
                .modifier(RoyalRacingAvatarFrame(level: profile?.levelIdentity.level, compact: true))
                .accessibilityHidden(true)
                .task(id: profile?.avatarPath) {
                    avatarURL = nil
                    guard let path = profile?.avatarPath,
                          let repo = FirebaseUserProfileRepository.createIfAvailable() else { return }
                    let url = await repo.avatarDownloadURL(for: path)
                    guard !Task.isCancelled else { return }
                    avatarURL = url
                }
                CompactChatIdentity(identity: profile?.levelIdentity, date: date,
                                    name: Text(verbatim: name), alignment: .leading)
            }
        }
    }
}
