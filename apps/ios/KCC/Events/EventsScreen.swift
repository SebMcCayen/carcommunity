import SwiftUI

/// The upcoming-events list and create entry point — the iOS slice of
/// Android's `EventsListScreen` (the past archive remains a later slice).
/// Tapping a row pushes ``EventDetailScreen`` on this feature's NavigationStack.
///
/// A dumb switch over ``EventsListUiState``: all decisions live in the pure
/// ``EventsCoordinator``. The `coordinator` is nil in a config-less build
/// (no GoogleService-Info.plist → ``FirebaseEventsRepository/createIfAvailable()``
/// returns nil); the screen then renders the placeholder state instead of
/// crashing — the same seam every Firebase-backed surface honors
/// (apps/ios/README.md, "Firebase configuration").
///
/// Reached from the Social hub panel via ``ShellRoute/events`` — see
/// ``ShellView``'s route host, which wraps this screen in a `NavigationStack`
/// and supplies the Back affordance.
struct EventsScreen: View {
    /// Nil in a config-less build; the screen degrades to a placeholder.
    let coordinator: EventsCoordinator?
    let locationProvider: any LocationProvider
    let onShowGroupDriveOnMap: (([String]) -> Void)?
    @State private var createCoordinator: EventFormCoordinator?

    var body: some View {
        content
            .kccReadingSurface(pageBackground: true)
            .accessibilityIdentifier("events.screen")
            .navigationTitle(Text("events.title"))
            .navigationBarTitleDisplayMode(.inline)
            .task { coordinator?.start() }
            .toolbar {
                if let coordinator {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            createCoordinator = coordinator.makeCreateCoordinator()
                        } label: {
                            Label("events.createButton", systemImage: "plus")
                        }
                    }
                }
            }
            .sheet(item: $createCoordinator) { coordinator in
                EventFormScreen(
                    coordinator: coordinator,
                    locationProvider: locationProvider
                )
            }
            // The list→detail push lives INSIDE the events feature: rows are
            // `NavigationLink(value:)`s and this destination resolves them on
            // the same NavigationStack that hosts the list — no shell wiring.
            .navigationDestination(for: EventDetailRoute.self) { route in
                EventDetailScreen(makeCoordinator: { [weak coordinator] in
                    coordinator?.makeDetailCoordinator(eventId: route.eventId)
                }, locationProvider: locationProvider,
                   onShowGroupDriveOnMap: coordinator?.isPaidSubscriber == true
                       ? onShowGroupDriveOnMap : nil)
            }
    }

    @ViewBuilder
    private var content: some View {
        if let coordinator {
            switch coordinator.state {
            case .loading:
                loadingState
            case .empty:
                messageState(
                    title: "events.noUpcomingTitle",
                    body: "events.noUpcomingBody"
                )
            case .failed:
                errorState
            case .loaded(let events):
                list(events)
            }
        } else {
            // Config-less build: events are not wired in this build. The
            // closest existing contract key — an "unavailable" key does not
            // exist in the events.* vocabulary.
            messageState(title: "events.title", body: "events.placeholder")
        }
    }

    private var loadingState: some View {
        VStack(spacing: KccSpacing.s3) {
            PagePlaceholder()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var errorState: some View {
        VStack(spacing: KccSpacing.s3) {
            Text("events.error")
                .multilineTextAlignment(.center)
            Button {
                coordinator?.reload()
            } label: {
                Text("events.retry")
            }
            .kccPrimaryAction()
        }
        .padding(KccSpacing.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func messageState(title: LocalizedStringKey, body: LocalizedStringKey) -> some View {
        ScrollView {
            VStack(spacing: KccSpacing.s3) {
                Text(title).font(.title2.weight(.semibold))
                Text(body).font(.body).foregroundStyle(KccTheme.secondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(KccSpacing.s4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func list(_ events: [EventSummary]) -> some View {
        List {
            if coordinator?.refreshFailed == true {
                Text("events.error").foregroundStyle(KccTheme.error)
                Button("events.retry") { coordinator?.reload() }
            }
            Section {
                ForEach(events) { event in
                    NavigationLink(value: EventDetailRoute(eventId: event.id)) {
                        EventRow(event: event)
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            } header: {
                Text("events.screenSubtitle")
            }
        }
        .listStyle(.plain)
    }
}

/// The value a tapped list row pushes — resolved by ``EventsScreen``'s
/// `navigationDestination` into an ``EventDetailScreen``. Only the id
/// travels: the detail screen re-observes the teaser itself (live updates,
/// same as Android's `observeEvent(selected)`), rather than freezing the
/// row's snapshot.
struct EventDetailRoute: Hashable, Sendable {
    let eventId: String
}

/// One teaser row: title, start time, place, official badge, going tally —
/// the same teaser fields Android's upcoming list renders.
struct EventRow: View {
    let event: EventSummary

    var body: some View {
        VStack(alignment: .leading, spacing: KccSpacing.s1) {
            HStack(spacing: KccSpacing.s2) {
                Text(event.title)
                    .font(.headline)
                if event.isOfficial {
                    Text("events.officialBadge")
                        .font(.subheadline)
                        .padding(.horizontal, KccSpacing.s2)
                        .padding(.vertical, KccSpacing.s1 / 2)
                        .foregroundStyle(KccTheme.onGold)
                        .background(KccPalette.crownGold)
                        .clipShape(Capsule())
                }
            }
            EventScheduleContent(event: event)
            if event.counts.going > 0 {
                Text(goingCountText(event.counts.going))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .kccContentCard()
        .accessibilityIdentifier("events.row.\(event.id)")
    }

    /// "%1$lld going" (events.rowGoingCount) with the going tally.
    private func goingCountText(_ going: Int) -> String {
        String.localizedStringWithFormat(
            NSLocalizedString("events.rowGoingCount", comment: "Going tally on an event row"),
            going
        )
    }
}

/// Shared list/detail schedule built from the public teaser only. Missing dates
/// or places stay absent; decorative calendar tiles are not read twice.
struct EventScheduleContent: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let event: EventSummary
    var detailed = false

    private var dateStyle: Date.FormatStyle {
        if detailed { return .dateTime.weekday(.wide).day().month(.wide).year().hour().minute() }
        return .dateTime.day().month(.abbreviated).year().hour().minute()
    }

    private var placeName: String? { nonEmpty(event.locationName) ?? nonEmpty(event.approximateArea) }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: KccSpacing.s3))
            : AnyLayout(HStackLayout(alignment: .top, spacing: KccSpacing.s3))
        layout {
            if let date = event.startsAt {
                VStack(spacing: KccSpacing.s1) {
                    Text(date, format: .dateTime.day()).font(.title2.weight(.semibold))
                    Text(date, format: .dateTime.month(.abbreviated)).font(.subheadline)
                }
                .padding(KccSpacing.s2)
                .frame(minWidth: 48)
                .background(KccTheme.subtle, in: RoundedRectangle(cornerRadius: KccRadius.md))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: KccSpacing.s2) {
                if let date = event.startsAt {
                    Label {
                        Text(date, format: dateStyle)
                    } icon: { Image(systemName: "calendar").accessibilityHidden(true) }
                }
                if let place = placeName {
                    Label(place, systemImage: "mappin.and.ellipse")
                }
                if detailed, let area = nonEmpty(event.approximateArea), area != placeName {
                    Text(area)
                }
            }
            .font(.subheadline)
            .foregroundStyle(KccTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview {
    NavigationStack {
        EventsScreen(
            coordinator: nil,
            locationProvider: StubLocationProvider(),
            onShowGroupDriveOnMap: nil
        )
    }
}

extension EventFormCoordinator: Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}


/// Public teaser pins share the list coordinator's bounded listener. The native
/// presence layer owns the finite 200 ms fade, Reduce Motion and map lifecycle.
struct EventMapOverlay: View {
    let coordinator: EventsCoordinator
    let projection: any MapProjection
    let onSelect: (String) -> Void

    var body: some View {
        GeometryReader { geometry in
            MapPresenceLayer(items: Dictionary(uniqueKeysWithValues: coordinator.mapEvents.map { ($0.id, $0) }),
                retainRemovedPublicItems: true, appliesOpacity: false) { present in
                let event = present.value
                if let latitude = event.latitude, let longitude = event.longitude,
                   let point = projection.screenPositionFor(latitude: latitude, longitude: longitude),
                   point.trustworthy, point.x >= -32, point.y >= -32,
                   point.x <= Double(geometry.size.width + 32),
                   point.y <= Double(geometry.size.height + 32) {
                    Button {
                        // An outgoing/expired pin must never reopen a stale teaser.
                        guard coordinator.mapEvent(id: event.id) != nil else { return }
                        onSelect(event.id)
                    } label: {
                        EventMapMarker()
                    }
                    .buttonStyle(.plain)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel(Text(event.title))
                    .accessibilityIdentifier("map.event." + event.id)
                    .opacity(present.alpha)
                    .position(x: CGFloat(point.x), y: CGFloat(point.y))
                }
            }
        }
    }
}

/// Android's exact calendar vector, teal disc, and shared two-tone marker ring.
private struct EventMapMarker: View {
    var body: some View {
        let diameter = IncidentMarkerStyle.discDiameter
        ZStack {
            Circle().fill(Color(argb: IncidentMarkerStyle.dark))
                .frame(width: diameter + 7, height: diameter + 7)
            Circle().fill(Color(argb: IncidentMarkerStyle.light))
                .frame(width: diameter + 5, height: diameter + 5)
            Circle().fill(Color(argb: 0xFF00897B)).frame(width: diameter, height: diameter)
            Image("event-calendar").renderingMode(.template).resizable().scaledToFit()
                .frame(width: diameter * IncidentMarkerStyle.glyphScale,
                       height: diameter * IncidentMarkerStyle.glyphScale)
                .foregroundStyle(.white)
        }
        .frame(width: diameter + 7, height: diameter + 7)
        .accessibilityHidden(true)
    }
}

/// Teaser-only docked content. The existing detail route keeps ownership of
/// private reads, membership, blocking, RSVP and chat authorization.
struct EventMapContents: View {
    let event: EventSummary
    let onViewDetails: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: KccSpacing.s3) {
            EventScheduleContent(event: event)
            Text(String.localizedStringWithFormat(
                NSLocalizedString("events.mapPopupGoing", comment: "Going tally on the event map teaser"),
                event.counts.going
            ))
            .font(.subheadline)
            .foregroundStyle(KccTheme.secondary)
            Button(action: onViewDetails) {
                Text("events.mapPopupViewDetails").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("map.event.details")
        }
        .accessibilityIdentifier("map.event.teaser")
    }
}
