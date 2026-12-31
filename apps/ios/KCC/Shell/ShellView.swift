import SwiftUI
import UIKit

/// The five-tab, map-first shell. One persistent map sits behind the tab host;
/// History / Social / Garage render as translucent panels over the map per
/// `translucentPanelTabs`; the tab set, default tab, and the map-cover rules
/// all come from the pure ``ShellNavigation`` logic so behaviour stays unit-tested
/// outside SwiftUI.
struct ShellView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    /// The signed-in session, threaded from ``RootView``. The config-less /
    /// unavailable state renders the bare shell with no profile entry —
    /// Android's "unavailable entries are omitted" hub rule.
    @Bindable var session: AuthSession
    /// Canonical identity supplied by the auth-state router so direct account
    /// replacement cannot reuse feature/profile state for the previous user.
    let authenticatedUid: String?
    let access: AccountAccess
    let featureFlags: FeatureFlags
    let diagnostics: IOSDiagnosticsComposition
    /// Reuse the authenticated experience's live profile; no extra listener per avatar.
    let profile: ProfileCoordinator?

    @State private var selectedTab: ShellTab = .defaultTab
    @State private var chatHasOpened = false
    /// The full-screen sub-route back-stack, held as the ONE pure value from
    /// ``ShellRouteStack``; every open/Back goes through its ``ShellRouteStack/opening(_:)``
    /// / ``ShellRouteStack/poppingOne()`` reducers rather than ad-hoc state.
    @State private var routes = ShellRouteStack.empty
    @State private var eventPath: [EventDetailRoute] = []
    @State private var pushNotifications = PushNotificationCoordinator.shared

    init(
        session: AuthSession,
        authenticatedUid: String?,
        access: AccountAccess,
        featureFlags: FeatureFlags,
        diagnostics: IOSDiagnosticsComposition,
        profile: ProfileCoordinator? = nil,
        initialRoute: ShellRoute? = nil,
        initialTab: ShellTab? = nil
    ) {
        self.session = session
        self.authenticatedUid = authenticatedUid
        self.access = access
        self.featureFlags = featureFlags
        self.diagnostics = diagnostics
        self.profile = profile
        let restoredTab = initialTab ?? .defaultTab
        _selectedTab = State(initialValue: ShellNavigation.restoredTab(restoredTab))
        _routes = State(initialValue: ShellNavigation.restoredRoutes(tab: restoredTab, route: initialRoute))
        _accountDeletionCoordinator = State(initialValue: AccountDeletionCoordinator(
            repository: FirebaseAccountDeletionRepository.createIfAvailable()
        ))
        _subscriptionCoordinator = State(initialValue: SubscriptionCoordinator(
            uid: authenticatedUid,
            store: StoreKitSubscriptionStore(),
            verifier: FirebaseAppleSubscriptionVerifier.createIfAvailable()
        ))
    }

    /// The shell's SINGLE map surface, composed once for the whole signed-in
    /// shell and never disposed — Android composes the surface once in
    /// `AuthenticatedApp` and covers/uncovers it; `@State` mirrors that by
    /// keeping this one instance for the shell's lifetime. Covered pages only
    /// stand it down via ``MapSurface/setActive(_:)`` (see the map-cover
    /// effect below), never recreate it.
    @State private var mapDriverControlFrames: [String: CGRect] = [:]
    @State private var mapSurface = StubMapSurface()
    @State private var mapLayerPreferences = MapLayerPreferences.shared
    @State private var showMapLayers = false
    @State private var navSearchOpen = false
    @AccessibilityFocusState private var searchLauncherFocused: Bool
    @State private var mapReadingSelection: MapReadingSelection?
    @State private var densityReadingItems: [MapDensityContentItem] = []
    @State private var mapDockHeight: CGFloat = 0
    @State private var mapSessionHeight: CGFloat = 0
    @State private var invitationFooterHeight: CGFloat = 0
    @State private var invitationAnswerTask: Task<Void, Never>?
    @State private var invitationBusyID: String?
    @State private var invitationErrorID: String?
    @State private var invitationActionError: ConvoyActionError?
    @State private var clubDeepLinkID: String?
    @State private var clubsCoordinator: ClubsCoordinator?
    @State private var savedPlacesCoordinator: SavedPlacesCoordinator?
    @State private var savedPlacesProximity: MapPoint?
    @State private var navigationDestination: PlaceSuggestion?

    /// Feature coordinators are composed once for the signed-in shell. Every
    /// factory is config-safe, so a build without GoogleService-Info.plist
    /// still renders each route's unavailable state rather than crashing.
    @State private var eventsCoordinator: EventsCoordinator?
    @State private var billboardsCoordinator: BillboardsCoordinator?
    @State private var leaderboardCoordinator: LeaderboardCoordinator?
    @State private var clubChatCoordinator: ClubChatCoordinator?
    @State private var notificationsCoordinator: NotificationsInboxCoordinator?
    @State private var epicLocationEnabled: Bool?
    @State private var notificationSettingsCoordinator: NotificationSettingsCoordinator?
    @State private var notificationSettingsAvailable = false
    @State private var notificationsAvailable = false
    @State private var blockedUsersAvailable = false
    @State private var privacySettingsCoordinator: PrivacySettingsCoordinator?
    @State private var friendsCoordinator: FriendsCoordinator?
    @State private var conversationsCoordinator: ConversationsCoordinator?
    @State private var chatHubCoordinator: ChatHubCoordinator?
    @State private var crownHuntComposition: CrownHuntComposition?
    @State private var openCrownShopAfterDismiss = false
    @State private var partnersCoordinator: PartnersCoordinator?
    @State private var feedbackCoordinator: FeedbackCoordinator?
    @State private var openTicketsCoordinator: OpenTicketsCoordinator?
    @State private var partnerApplicationCoordinator: PartnerApplicationCoordinator?
    @State private var partnerMenuAccount: String?
    @State private var partnerMenuEntry = PortalMenuEntry.apply
    @State private var partnerCompanyDestination: String?
    @State private var accountDeletionCoordinator: AccountDeletionCoordinator
    @State private var subscriptionCoordinator: SubscriptionCoordinator
    @State private var liveLocationCoordinator: LiveLocationCoordinator?
    @State private var driveRecordingCoordinator: DriveRecordingCoordinator?
    @State private var convoyEndSessionCoordinator: ConvoyEndSessionCoordinator?
    @State private var locationPermissionCoordinator: LocationPermissionCoordinator?
    @AppStorage("kcc.location.initialMapExplanationShown") private var initialMapExplanationShown = false
    @State private var initialMapPermissionPrompt = false
    @State private var chatKeyboardPresented = false
    @State private var levelProgress: LevelProgress?
    @State private var levelAccount: String?
    @State private var lastKnownLevel: Int?
    @State private var celebration: LevelCelebrationCue?

    @State private var sessionGarage: GarageCoordinator?
    @State private var sessionHistory: DriveHistoryCoordinator?
    @State private var sessionPoints: PointsCoordinator?
    @State private var startDrivingGarage: GarageCoordinator?
    @State private var convoyManagementCoordinator: ConvoyManagementCoordinator?
    @State private var convoyAwareness = ConvoyAwarenessCoordinator()
    @State private var nearbyLive = NearbyLiveCoordinator()
    @State private var liveClubBadges = LiveClubBadgeCoordinator()
    @State private var nearbyDrawnUIDs = Set<String>()
    @State private var convoyDrawnUIDs = Set<String>()
    @State private var nearbyWaveCoordinator: NearbyWaveCoordinator?
    @State private var groupDriveMapUids: [String] = []
    @State private var convoyReactionCoordinator: ConvoyReactionCoordinator?
    @State private var convoyFollowMeCoordinator: ConvoyFollowMeCoordinator?
    @State private var liveLocationRepository: LiveLocationRepository?
    @State private var convoyCreateCoordinator: ConvoyCreateCoordinator?
    @State private var incidentMapCoordinator: IncidentMapCoordinator?
    @State private var roadCameraCoordinator: RoadCameraMapCoordinator?
    @State private var convoyCreateVehicleId: String?
    @State private var convoyCreateReturnsToList = false
    @State private var selectedConvoyId: String?
    @State private var friendsRepository: FriendsRepository?
    @State private var conversationsRepository: ConversationsRepository?
    @State private var dmTarget: DmRouteTarget?
    @State private var dmCoordinator: ChatCoordinator?
    @State private var memberProfileTarget: MemberProfileRouteTarget?
    @State private var locationProvider = CoreLocationProvider()
    /// Live sharing is explicitly user-started and time-bounded, so its own
    /// provider may continue while the app is backgrounded. Keeping it
    /// separate prevents ordinary map-puck demand from ever gaining that
    /// behavior and lets Stop/Hide release live GPS independently of drives.
    @State private var liveLocationProvider = CoreLocationProvider(backgroundEnabled: true)
    /// Separate demand channel: only an explicit drive recording may keep
    /// positioning alive after screen lock. It is independent of both the
    /// foreground map provider and the time-bounded live-sharing provider.
    @State private var driveLocationProvider = CoreLocationProvider(backgroundEnabled: true)
    @State private var showStartDriving = false
    @State private var pendingSingleSessionStart = false
    @State private var pendingStartVehicleId: String?
    @State private var pendingConvoyCreate = false
    @State private var pendingConvoyVehicleId: String?
    @State private var pendingCreateIntent: SingleSessionCreateIntent?
    @State private var pendingSessionCommand: SingleSessionCommand?
    @State private var sessionCommandTask: Task<Void, Never>?
    @State private var sessionActionError = false
    @State private var whatsNewCoordinator = WhatsNewCoordinator()
    @State private var appUpdateCoordinator = AppUpdateCoordinator()
    @State private var appStoreUnavailable = false

    /// What is drawn over the shell's map right now — the ONE pure value
    /// every cover-derived decision reads. Full-screen guidance stands down
    /// the retained map; address search keeps it live beneath its chrome.
    private var mapCover: MapCover {
        ShellNavigation.mapCover(
            tab: selectedTab,
            route: routes.current,
            navigating: navigationDestination != nil,
            navSearchOpen: addressSearchPresented
        )
    }

    private var addressSearchPresented: Bool {
        ShellNavigation.addressSearchPresented(
            tab: selectedTab,
            route: routes.current,
            requested: navSearchOpen
        )
    }

    private var mapHomeChromeVisible: Bool {
        ShellNavigation.mapHomeChromeVisible(
            tab: selectedTab,
            route: routes.current,
            addressSearchRequested: navSearchOpen
        )
    }

    // Bound the modifier chains just like the presentation layers below. This
    // keeps Swift's type checker within budget as shell lifecycle hooks grow.
    private var shellWithFeatureTasks: AnyView {
        shellWithNavigation
            .modifier(ChatKeyboardObserver(isPresented: $chatKeyboardPresented))
            .environment(\.chatKeyboardPresented, chatKeyboardPresented)
            .environment(\.currentLevelProgress, levelAccount == signedInUid ? levelProgress : nil)
            .task(id: levelAccessUid) { await observeLevelProgress() }
            .task(id: scenePhase == .active ? levelAccessUid : nil) {
                guard scenePhase == .active, levelAccessUid != nil,
                      let functions = KccFunctionsClient.createIfAvailable() else { return }
                _ = try? await functions.call("levels-recordDailyOpen", payload: [:])
            }
            .environment(\.levelCelebration, celebrationOffer)
            .task(id: signedInUid) { await wireFeatures() }
            .task(id: signedInUid) {
                openPendingPushDeepLink()
            }
            .onChange(of: pushNotifications.pendingDeepLink) { _, _ in
                openPendingPushDeepLink()
            }
            .task(id: crownFeatureWiringKey) { await wireCrownHunt() }
            .task(id: signedInUid) {
                whatsNewCoordinator.start()
                guard signedInUid != nil else { return }
                await appUpdateCoordinator.checkOnce()
            }
            .eraseToAnyView()
    }

    private var shellWithSessionLifecycle: AnyView {
        shellWithFeatureTasks
            .task(id: initialMapPermissionEligible) {
                guard initialMapPermissionEligible else { return }
                if locationPermissionCoordinator?.requestInitialMapAccess() == true {
                    initialMapExplanationShown = true
                    initialMapPermissionPrompt = true
                }
            }
            .task(id: signedInUid) {
                epicLocationEnabled = nil
                guard let uid = signedInUid,
                      let settings = FirebaseNotificationSettingsRepository.createIfAvailable() else { return }
                for await snapshot in settings.preferences(uid: uid) {
                    guard !Task.isCancelled else { return }
                    if case .loaded(let preferences) = snapshot {
                        epicLocationEnabled = preferences.effective(.epicCrown).inApp
                    } else { epicLocationEnabled = nil }
                }
            }
            .task(id: epicLocationSubscriptionKey) {
                await observeEpicNotificationLocation()
            }
            .task(id: savedPlacesLocationSubscriptionKey) {
                await observeSavedPlacesLocation()
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                notificationsCoordinator?.setInvitationForeground(phase == .active)
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, signedInUid != nil else { return }
                appUpdateCoordinator.scheduleRequiredUpdateRecheck()
                driveRecordingCoordinator?.retryPendingRouteUploads()
                eventsCoordinator?.refreshMapPins()
            }
            // Own the idle timer at shell scope so tabs, routes and sheets
            // do not interrupt an active live session's screen-awake demand.
            .onChange(of: (liveLocationCoordinator?.keepsScreenAwake == true || navigationDestination != nil) && scenePhase == .active,
                      initial: true) { _, keepAwake in
                UIApplication.shared.isIdleTimerDisabled = keepAwake
            }
            .eraseToAnyView()
    }

    var body: some View {
        shellWithSessionLifecycle
            .onChange(of: featureFlags.isEnabled(.liveLocation)) { _, enabled in
                liveLocationCoordinator?.canShare = enabled && !access.isRestricted
                if !enabled {
                    switch mapReadingSelection {
                    case .nearby, .convoyMember: dismissMapReading()
                    default: break
                    }
                }
            }
            .onChange(of: chatFeatureWiringKey) { _, _ in
                applyChatFeatureGate()
            }
            .onChange(of: billboardFeatureWiringKey) { _, _ in
                wireBillboards()
            }
            .onChange(of: access) { _, access in
                partnersCoordinator?.updateAccess(access)
                if !partnerStatsEntryAvailable, routes.current == .partnerStats {
                    routes = routes.poppingOne()
                }
            }
            .onChange(of: routes.current) { _, route in
                if route != nil { closeAddressSearch(); dismissMapReading() }
                if route != .events { eventPath = [] }
            }
            .onChange(of: featureFlags.isEnabled(.partners)) { _, enabled in
                if !enabled, routes.current == .partners {
                    partnersCoordinator?.clearSensitiveOfferState()
                    routes = routes.poppingOne()
                }
            }
            .onChange(of: featureFlags.isEnabled(.reportTicketsBrowser)) { _, enabled in
                if !enabled, routes.current == .openTickets {
                    routes = routes.poppingOne()
                }
            }
            .onChange(of: featureFlags.isEnabled(.partnerStats)) { _, enabled in
                if !enabled, routes.current == .partnerStats {
                    routes = routes.poppingOne()
                }
            }
            .task(id: convoyReactionSubscriptionKey) {
                convoyReactionCoordinator?.sync(convoyId: convoyReactionTargetId)
            }
            .task(id: convoyFollowMeSubscriptionKey) {
                syncFollowMe()
            }
            .onDisappear(perform: tearDownShell)
    }

    private func tearDownShell() {
        UIApplication.shared.isIdleTimerDisabled = false
        // RootView removes the entire shell on sign-out or when a live
        // account update becomes restricted. Stop exact-location and
        // background drive collection synchronously during that swap.
        liveLocationCoordinator?.standDownForRestrictedAccess()
        convoyEndSessionCoordinator?.stop()
        driveRecordingCoordinator?.reset()
        invitationAnswerTask?.cancel()
        invitationAnswerTask = nil
        notificationsCoordinator?.stopObserving()
        billboardsCoordinator?.stop()
        eventsCoordinator?.stop()
        mapSurface.setEventMarkers([])
        clubsCoordinator?.stop()
        mapSurface.setBillboardMarkers([])
    }

    /// A retained sibling overlay, rather than a modal presentation: covering
    /// the map must not disappear/reappear the shell, reset recording, rerun
    /// account wiring or release an independent live session. Removing the
    /// shell at the auth/access boundary still executes its privacy teardown.
    private var shellWithNavigation: AnyView {
        ZStack {
            shellPresentation
                .allowsHitTesting(navigationDestination == nil)
                .accessibilityHidden(navigationDestination != nil)
            if let destination = navigationDestination {
                InAppNavigationScreen(destination: destination,
                    location: InAppNavigationFactory.location(default: locationProvider),
                    service: InAppNavigationFactory.service(),
                    alertOverlay: { AnyView(roadAlerts(guidance: $0)) },
                    onFinish: { navigationDestination = nil })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(KccTheme.page, ignoresSafeAreaEdges: .all)
                    .id(destination)
                    .zIndex(1)
            }
            invitationOverlay.zIndex(2)
            if let liveLocationCoordinator, liveLocationCoordinator.wired {
                StationaryLivePrompt(coordinator: liveLocationCoordinator) { promptID in
                    stopSingleSession(expectedStationaryPromptID: promptID)
                }
            }
        }
        .onPreferenceChange(InvitationFooterHeightKey.self) { invitationFooterHeight = $0 }
        .eraseToAnyView()
    }

    @ViewBuilder private var invitationOverlay: some View {
        if let notifications = notificationsCoordinator,
           let invitation = notifications.convoyInvitation,
           routes.current != .notifications, scenePhase == .active {
            let footer = routes.current == nil && navigationDestination == nil ? invitationFooterHeight : 0
            let dock = mapHomeChromeVisible && navigationDestination == nil ? mapSessionHeight : 0
            VStack {
                Spacer(minLength: 0)
                ConvoyInvitationCard(invitation: invitation, deadline: notifications.convoyInvitationDeadline,
                    busy: invitationBusyID != nil,
                    error: invitationErrorID == invitation.id
                        ? invitationActionError.map(ConvoyManagementStrings.errorKey) : nil,
                    onJoin: { answerInvitation(invitation, join: true) },
                    onDecline: { answerInvitation(invitation, join: false) })
            }
            .padding(.horizontal, KccSpacing.s4)
            .padding(.bottom, footer + dock + KccSpacing.s2)
            .task(id: invitation.id) {
                guard let repository = FirebaseConvoyManagementRepository.createIfAvailable(),
                      let convoyID = invitation.relatedEntityId else { return }
                do {
                    for try await convoy in repository.observeConvoy(convoyId: convoyID) {
                        guard !Task.isCancelled else { return }
                        if convoy == nil || convoy?.status == .ended || convoy?.viewer?.inviteStatus != .invited {
                            notifications.dismissInvitation(expectedID: invitation.id)
                            return
                        }
                    }
                } catch { /* The response callable still validates a transient listener failure. */ }
            }
        }
    }

    private func answerInvitation(_ invitation: AppNotification, join: Bool) {
        guard invitationBusyID == nil, let convoyID = invitation.relatedEntityId,
              let coordinator = convoyManagementCoordinator, let notifications = notificationsCoordinator,
              notifications.convoyInvitation?.id == invitation.id,
              ProcessInfo.processInfo.systemUptime < notifications.convoyInvitationDeadline else { return }
        let identity = signedInUid
        invitationBusyID = invitation.id
        invitationErrorID = nil
        // Shell-owned task survives removal of the timed card.
        invitationAnswerTask = Task { @MainActor in
            defer { invitationBusyID = nil }
            let result = await coordinator.respondToInvitation(convoyId: convoyID, action: join ? .accept : .decline)
            guard !Task.isCancelled, case .signedIn(let currentUid, _) = session.state, currentUid == identity else { return }
            if case .updated(let convoy) = result {
                let joined = join ? convoy : nil
                notifications.dismissInvitation(expectedID: invitation.id)
                if let joined {
                    routes = .empty
                    completeConvoyJoin(joined)
                }
                // Inbox bookkeeping must not keep the next invitation's actions busy.
                Task { await notifications.markRead(notificationId: invitation.id) }
            } else if case .failed(let error) = result {
                invitationErrorID = invitation.id
                invitationActionError = error
            }
        }
    }

    // Build 2 exhausted the device main-thread stack while decoding this
    // composition's type. Explicit AnyView results bound both generic metadata
    // depth and the value sizes carried through these nested getters in Release.
    // Each boundary wraps one stable layout/lifecycle segment, retaining the
    // shell's single map and coordinator identities through tab/route changes.
    private var searchableTabContent: AnyView {
        shellTabContent
        // Search owns the content viewport, not the primary navigation below
        // it. Its full-height native overlay must not intercept dock taps.
        .overlay {
            if addressSearchPresented, let savedPlacesCoordinator {
                AddressSearchOverlay(
                    coordinator: savedPlacesCoordinator,
                    proximity: savedPlacesProximity,
                    onSelect: showPlaceOnMap,
                    onManage: {
                        navSearchOpen = false
                        routes = routes.opening(.savedPlaces)
                    },
                    onClose: { navSearchOpen = false }
                )
            }
        }
        .eraseToAnyView()
    }

    private var shellBase: AnyView {
        VStack(spacing: 0) {
            searchableTabContent
            if !(selectedTab == .chat && chatKeyboardPresented) {
                // Keep the footer above the map and its edge-to-edge overlays.
                primaryNavigation
                    .fixedSize(horizontal: false, vertical: true)
                    .background { GeometryReader { proxy in
                        Color.clear.preference(key: InvitationFooterHeightKey.self, value: proxy.size.height)
                    } }
                    .zIndex(1)
            }
        }
        // Route host: sub-routes render full-screen OVER the tab shell (the
        // Android shell's route-host pattern), each carrying its own back
        // affordance that pops one level via the pure stack.
        .overlay {
            if let route = routes.current {
                routeHost(for: route)
            }
        }
        .overlay(alignment: .bottom) {
            if mapHomeChromeVisible, notificationsCoordinator?.convoyInvitation == nil {
                LevelCelebrationSlot()
                    .padding(.bottom, invitationFooterHeight + mapSessionHeight + KccSpacing.s3)
            }
        }
        .eraseToAnyView()
    }

    private var shellTabContent: some View {
        ZStack {
            // Exactly one native Mapbox view for the signed-in shell. Tabs and
            // routes cover it instead of recreating its Metal render surface.
            MapHomeView(
                surface: mapSurface,
                locationProvider: locationProvider,
                basemap: mapLayerPreferences.basemap,
                bottomClearance: mapHomeChromeVisible ? mapDockHeight : 0,
                featureHealthReporter: FeatureHealthReporter.whenAuthenticated(
                    diagnostics.featureHealthReporter,
                    uid: signedInUid
                ),
                markers: mapMarkerContent
                    .allowsHitTesting(selectedTab == .map && routes.current == nil)
                    .accessibilityHidden(selectedTab != .map || routes.current != nil)
                    .eraseToAnyView()
            )
            .accessibilityHidden(mapCover == .opaque)

            // PR #1165 (codex/ios-map-visibility): remove the opaque TabView
            // content host. Keep map feature tasks mounted across tab changes.
            content(for: .map)
                .allowsHitTesting(selectedTab == .map && routes.current == nil)
                .accessibilityHidden(selectedTab != .map || routes.current != nil)
            // Retain the Chat stack/drafts after first entry. Hiding it does
            // not stop the explicit live/drive session underneath.
            if chatHasOpened || selectedTab == .chat {
                chatTab
                    .environment(\.chatReadingActive,
                        selectedTab == .chat && routes.current == nil && scenePhase == .active)
                    .opacity(selectedTab == .chat ? 1 : 0)
                    .allowsHitTesting(selectedTab == .chat && routes.current == nil)
                    .accessibilityHidden(selectedTab != .chat || routes.current != nil)
                    // Keep the retained native navigation and scroll views
                    // behind the map when Chat is hidden.
                    .zIndex(selectedTab == .chat ? 0 : -1)
            }
            if selectedTab != .map && selectedTab != .chat {
                content(for: selectedTab)
            }
        }
        .overlay(alignment: .bottom) {
            if mapHomeChromeVisible && mapBottomDockVisible { mapBottomDock }
        }
    }

    private var shellBaseInteractions: AnyView {
        shellBase
        .onChange(of: mapLayerPreferences.incidentMaxAge) { _, option in
            incidentMapCoordinator?.setIncidentMaxAge(option)
        }
        // Drive the surface's liveness from the SAME pure cover value the
        // pages derive from — the iOS counterpart of Android's
        // `LaunchedEffect(mapCover) { mapSurface.setActive(...) }`:
        // Transparent/None keep it live, Opaque stands it down.
        .onChange(of: mapCover, initial: true) { _, cover in
            mapSurface.setActive(ShellMapHost.surfaceActive(cover: cover))
        }
        .onChange(of: colorScheme, initial: true) { _, scheme in
            mapSurface.setMapMode(
                mapLayerPreferences.effectiveMapMode(systemIsDark: scheme == .dark)
            )
        }
        .onAppear {
            applyMapLayerPreferences()
        }
        .onChange(of: selectedTab) { _, tab in
            if tab == .chat { chatHasOpened = true }
            if tab != .map { closeAddressSearch(); dismissMapReading() }
            if tab != .map, routes.current == .chatHub {
                routes = routes.poppingOne()
            }
        }
        .eraseToAnyView()
    }

    private var shellReadingInteractions: AnyView {
        shellBaseInteractions
        .onChange(of: mapReadingSelection) { _, selection in
            if case .densityGroup = selection {} else { densityReadingItems = [] }
            if case .camera = selection {} else { roadCameraCoordinator?.dismiss() }
            centerMapReading(selection)
        }
        .onChange(of: roadCameraCoordinator?.selectedCamera?.id) { _, id in
            if let id {
                mapReadingSelection = .camera(id)
            } else if case .camera = mapReadingSelection {
                mapReadingSelection = nil
            }
        }
        .onChange(of: incidentMapCoordinator?.selectedIncident?.id) { _, id in
            if let id {
                billboardsCoordinator?.dismiss()
                crownHuntComposition?.mapCoordinator?.dismissSelection()
                mapReadingSelection = .incident(id)
            }
            else if case .incident = mapReadingSelection { mapReadingSelection = nil }
        }
        .onChange(of: incidentMapCoordinator?.selectedPolice?.id) { _, id in
            if let id {
                billboardsCoordinator?.dismiss()
                crownHuntComposition?.mapCoordinator?.dismissSelection()
                mapReadingSelection = .police(id)
            }
            else if case .police = mapReadingSelection { mapReadingSelection = nil }
        }
        .eraseToAnyView()
    }

    private var shellCrownReadingInteractions: AnyView {
        shellReadingInteractions
        .onChange(of: crownHuntComposition?.mapCoordinator?.selectedTarget) { _, target in
            if let target {
                billboardsCoordinator?.dismiss()
                clearIncidentSelection()
                mapReadingSelection = .crown(target.id)
            } else { closeUnavailableCrownReading() }
        }
        .onChange(of: crownHuntComposition?.mapCoordinator?.claimStatus) { _, _ in
            closeUnavailableCrownReading()
        }
        .onChange(of: crownHuntComposition?.mapCoordinator?.isAvailable) { _, _ in
            closeUnavailableCrownReading()
        }
        .eraseToAnyView()
    }

    private func closeUnavailableCrownReading() {
        guard case .crown = mapReadingSelection else { return }
        guard let coordinator = crownHuntComposition?.mapCoordinator,
              coordinator.isAvailable,
              coordinator.selectedTarget != nil || CrownCollectPresentation.isAwarded(coordinator.claimStatus)
        else { dismissMapReading(); return }
    }

    private var shellReadingDismissals: AnyView {
        shellCrownReadingInteractions
        .onChange(of: billboardsCoordinator?.selectedBillboardId) { _, id in
            if id != nil { dismissMapReading() }
        }
        .onChange(of: showStartDriving) { _, open in
            if open { dismissMapReading() }
        }
        .onChange(of: crownHuntComposition?.perkMapCoordinator?.menuPresented) { _, open in
            if open == true { dismissMapReading() }
        }
        .onChange(of: showMapLayers) { _, open in
            if open { dismissMapReading() }
        }
        .onChange(of: incidentMapCoordinator?.reportSheetPresented) { _, open in
            if open == true { dismissMapReading() }
        }
        .eraseToAnyView()
    }

    private var shellInteractions: AnyView {
        shellReadingDismissals
        .onChange(of: navSearchOpen) { _, open in
            if open { dismissMapReading() }
            if !open, mapReadingSelection == nil { searchLauncherFocused = true }
        }
        .onChange(of: locationPermissionCoordinator?.state) { _, state in
            if state == .granted {
                initialMapPermissionPrompt = false
                startSingleSessionAfterPermissionGrant()
                openConvoyCreateAfterPermissionGrant()
            } else if state == .deniedNeedsSettings && initialMapPermissionPrompt
                        && !pendingSingleSessionStart && !pendingConvoyCreate {
                // A first-use refusal leaves the browsing map usable. Settings
                // is offered later only for an explicit location action.
                initialMapPermissionPrompt = false
                locationPermissionCoordinator?.dismissSettingsHint()
            }
        }
        .onChange(of: liveLocationCoordinator?.isSharing) { _, sharing in
            if sharing != true {
                nearbyWaveCoordinator?.sharingEnded()
                if case .stopLive = mapReadingSelection { dismissMapReading() }
            }
            guard let sharing,
                  let command = pendingSessionCommand,
                  command.isReconciled(isSharing: sharing)
            else { return }
            clearSessionCommand()
        }
        .onChange(of: liveLocationCoordinator?.sessionSnapshotRevision, initial: true) { _, _ in
            reconcileDriveRecording()
        }
        .eraseToAnyView()
    }

    private func centerMapReading(_ selection: MapReadingSelection?) {
        // Reuse the existing user-requested center command without replacing
        // or resizing the native map behind the reading panel.
        switch selection {
        case .crown(let id):
            if let target = crownHuntComposition?.mapCoordinator?.selectedTarget, target.id == id {
                mapSurface.centerOn(MapPoint(longitude: target.longitude, latitude: target.latitude))
            }
        case .event(let id):
            if let item = eventsCoordinator?.mapEvent(id: id),
               let longitude = item.longitude, let latitude = item.latitude {
                mapSurface.centerOn(MapPoint(longitude: longitude, latitude: latitude))
            }
        case .incident(let id):
            if let item = incidentMapCoordinator?.selectedIncident, item.id == id {
                mapSurface.centerOn(MapPoint(longitude: item.longitude, latitude: item.latitude))
            }
        case .camera(let id):
            if let item = roadCameraCoordinator?.selectedCamera, item.id == id {
                mapSurface.centerOn(MapPoint(longitude: item.longitude, latitude: item.latitude))
            }
        case .police(let id):
            if let item = incidentMapCoordinator?.selectedPolice, item.id == id {
                mapSurface.centerOn(MapPoint(longitude: item.longitude, latitude: item.latitude))
            }
        case .convoyMember(let uid):
            if let item = convoyAwareness.visibleMembers.first(where: { $0.uid == uid && $0.isFresh() }) {
                mapSurface.centerOn(MapPoint(longitude: item.longitude, latitude: item.latitude))
            }
        case .nearby(let uid):
            if let item = nearbyLive.visibleMarkers().first(where: { $0.uid == uid }) {
                mapSurface.centerOn(MapPoint(longitude: item.longitude, latitude: item.latitude))
            }
        default: break
        }
    }

    private var shellSheets: AnyView {
        shellInteractions
        .sheet(isPresented: $showStartDriving, onDismiss: releaseStartDrivingGarage) {
            if let startDrivingGarage {
                StartDrivingSheet(
                    garage: startDrivingGarage,
                    isStarting: liveLocationCoordinator?.actionStatus == .working,
                    canStartSingleSession: liveLocationCoordinator?.canShare == true,
                    onStart: requestSingleSessionStart,
                    onConvoy: requestConvoyCreation
                )
            }
        }
        .sheet(isPresented: driveSummaryIsPresented) {
            if let driveRecordingCoordinator {
                DriveRecordingSummarySheet(coordinator: driveRecordingCoordinator)
            }
        }
        .sheet(isPresented: incidentReportIsPresented) {
            if let incidentMapCoordinator {
                IncidentReportSheet(
                    coordinator: incidentMapCoordinator
                )
            }
        }
        .sheet(isPresented: crownPerkMenuIsPresented, onDismiss: perkMenuDismissed) {
            if let coordinator = crownHuntComposition?.perkMapCoordinator {
                CrownPerkDeploySheet(coordinator: coordinator) {
                    openCrownShopAfterDismiss = true
                    coordinator.menuPresented = false
                }
            }
        }
        .sheet(isPresented: $showMapLayers) {
            MapLayersSheet(
                preferences: mapLayerPreferences,
                systemIsDark: colorScheme == .dark,
                cameraCatalogErrorKey: roadCameraCoordinator?.catalogErrorKey,
                trafikverketDataShown: incidentMapCoordinator?.incidents.contains(where: \.isImported) == true,
                onTrafficAlertsChanged: { enabled in
                    incidentMapCoordinator?.setTrafficAlertsEnabled(enabled)
                },
                onTrafficChanged: mapSurface.setTrafficEnabled,
                onMapModeChanged: mapSurface.setMapMode,
                on3DChanged: mapSurface.set3DEnabled,
                onBrowsingZoomChanged: mapSurface.setBrowsingZoom
            )
        }
        .sheet(isPresented: whatsNewAnnouncementIsPresented) {
            if let announcement = whatsNewCoordinator.announcement {
                WhatsNewAnnouncementSheet(
                    announcement: announcement,
                    onShowAll: {
                        whatsNewCoordinator.acknowledge()
                        routes = routes.opening(.whatsNew)
                    },
                    onClose: whatsNewCoordinator.acknowledge
                )
            }
        }
        .eraseToAnyView()
    }

    private func perkMenuDismissed() {
        crownHuntComposition?.perkMapCoordinator?.resetStatus()
        guard openCrownShopAfterDismiss else { return }
        openCrownShopAfterDismiss = false
        guard crownHuntComposition?.shopCoordinator.isShopEnabled == true else { return }
        selectedTab = .map
        routes = .empty.opening(.crownHuntShop)
    }

    private var shellPresentation: AnyView {
        shellSheets
        .foregroundStyle(KccTheme.text)
        .tint(KccTheme.driver)
        .background(KccTheme.page, ignoresSafeAreaEdges: .all)
        .alert(Text("map.locationNeededTitle"), isPresented: permissionPromptIsPresented) {
            if locationPermissionCoordinator?.state == .rationale {
                Button("map.locationDismiss", role: .cancel) {
                    cancelPendingCreateAction()
                    initialMapPermissionPrompt = false
                    locationPermissionCoordinator?.dismissRationale()
                }
                Button("map.locationAllow") {
                    locationPermissionCoordinator?.proceedFromRationale()
                }
            } else {
                Button("map.locationDismiss", role: .cancel) {
                    cancelPendingCreateAction()
                    initialMapPermissionPrompt = false
                    locationPermissionCoordinator?.dismissSettingsHint()
                }
                Button("map.locationOpenSettings") {
                    locationPermissionCoordinator?.dismissSettingsHint()
                    guard let url = URL(string: UIApplication.openSettingsURLString) else {
                        cancelPendingCreateAction()
                        return
                    }
                    openURL(url)
                }
            }
        } message: {
            Text("map.locationPermissionBody")
        }
        .alert("liveLocation.statusError", isPresented: $sessionActionError) {
            Button("notifications.errorDismiss", role: .cancel) {}
        } message: {
            Text("liveLocation.error")
        }
        .alert(incidentFeedbackTitle, isPresented: incidentFeedbackIsPresented) {
            Button("notifications.errorDismiss", role: .cancel) {
                incidentMapCoordinator?.clearFeedback()
            }
        }
        .alert(convoyLeaveResultMessage, isPresented: convoyLeaveResultIsPresented) {
            Button("convoy.close", role: .cancel) {
                convoyManagementCoordinator?.clearLeaveResult()
            }
        }
        .alert(appUpdateTitle, isPresented: appUpdateIsPresented) {
            Button("appUpdate.update") { openAvailableUpdate() }
            if appUpdateCoordinator.availability?.isRequired != true {
                Button("appUpdate.dismiss", role: .cancel) {
                    appUpdateCoordinator.dismiss()
                }
            }
        } message: {
            Text(appUpdateMessage)
        }
        .alert("convoy.endedContinueTitle", isPresented: convoyEndChoicePresented) {
            Button("convoy.endedContinueAsSingle") {
                Task { await convoyEndSessionCoordinator?.chooseContinue() }
            }
            Button("convoy.endedContinueEnd", role: .cancel) {
                convoyEndSessionCoordinator?.chooseEnd()
            }
        } message: {
            Text("convoy.endedContinueBody")
        }
        .alert("liveLocation.statusError", isPresented: convoyEndCommandFailurePresented) {
            Button("notifications.errorDismiss", role: .cancel) { convoyEndSessionCoordinator?.commandFailed = false }
        } message: { Text("liveLocation.error") }
        .alert("appUpdate.iosStoreUnavailable", isPresented: $appStoreUnavailable) {
            Button("notifications.errorDismiss", role: .cancel) {}
        }
        .eraseToAnyView()
    }

    /// Per-tab foreground content. The persistent map is owned by `body`, so
    /// map and panel tabs stay transparent wherever it should remain visible.
    @ViewBuilder
    private func content(for tab: ShellTab) -> some View {
        switch tab {
        case .map:
            mapContent
        case .chat:
            chatTab
        case .history:
            myDrives()
        case .social:
            panelTab {
                SocialHubPanel(
                    onOpenClubs: { routes = routes.opening(.clubs) },
                    crownHuntEnabled: featureFlags.isEnabled(.crownHunt),
                    partnersEnabled: featureFlags.isEnabled(.partners)
                        && partnersCoordinator != nil,
                    onOpenEvents: { openEvents() },
                    onOpenCrownHunt: { routes = routes.opening(.crownHunt) },
                    onOpenLeaderboard: { routes = routes.opening(.leaderboard) },
                    onOpenPartners: { routes = routes.opening(.partners) }
                )
            }
        case .garage:
            panelTab {
                if let sessionGarage { GaragePanel(coordinator: sessionGarage) }
                else { PagePlaceholder() }
            }
        case .create:
            // Create is an action, never a destination. `tabSelection` keeps
            // Map selected and presents Start driving (or Stop) instead.
            Color.clear.ignoresSafeArea()
        }
    }

    // Keep layout and lifecycle modifiers in separate, type-erased segments.
    // A computed `some View` property alone does not bound the concrete type:
    // Release must still decode every nested generic modifier at first render.
    private var mapOverlayContent: AnyView {
        Color.clear.allowsHitTesting(false).ignoresSafeArea()
            .overlay { mapChromeContent }
            .eraseToAnyView()
    }

    private var billboardPartnerNavigation: ((String) -> Bool)? {
        guard featureFlags.isEnabled(.partners), partnersCoordinator != nil else { return nil }
        return { companyId in
            // Recheck at activation as well as rendering: feature availability
            // may change after the popup was presented.
            BillboardPartnerNavigation.open(
                companyId: companyId,
                partnersEnabled: featureFlags.isEnabled(.partners),
                coordinatorAvailable: partnersCoordinator != nil
            ) { destination in
                partnerCompanyDestination = destination
                routes = routes.opening(.partners)
            }
        }
    }

    private var mapMarkerContent: AnyView {
        ZStack {
            #if DEBUG
            if ConfiglessMapMarkerFixture.isEnabled {
                ConfiglessMapMarkerFixture(mapMode: mapSurface.mapMode)
            }
            if ConfiglessLiveSessionFixture.isEnabled {
                ConfiglessNearbyLiveMarker(coordinator: nearbyLive) {
                    selectMapReading(.nearby(ConfiglessLiveSessionFixture.otherUid))
                }
                ConfiglessDriveSaveProbe(state: driveRecordingCoordinator?.state)
            }
            #endif
            MapDensityOverlay(surface: mapSurface, incidents: incidentMapCoordinator,
                cameras: roadCameraCoordinator, crowns: crownHuntComposition?.mapCoordinator,
                onSelect: selectDensityItem, onGroup: { items in
                    densityReadingItems = items
                    selectMapReading(.densityGroup)
                })
            if let perkMapCoordinator = crownHuntComposition?.perkMapCoordinator {
                CrownPerkMapOverlay(
                    coordinator: perkMapCoordinator,
                    projection: mapSurface,
                    ownFix: crownHuntComposition?.mapCoordinator?.latestFix
                )
            }
            if let eventsCoordinator {
                EventMapOverlay(coordinator: eventsCoordinator, projection: mapSurface) { id in
                    guard eventsCoordinator.mapEvent(id: id) != nil else { return }
                    selectMapReading(.event(id))
                }
                .id(ObjectIdentifier(eventsCoordinator))
            }
            if let billboardsCoordinator {
                BillboardMapOverlay(
                    coordinator: billboardsCoordinator,
                    projection: mapSurface,
                    onOpenPartner: billboardPartnerNavigation
                )
            }
            if liveLocationFeatureEnabled {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                LiveDriverMapOverlay(
                    convoy: convoyAwareness.visibleMembers,
                    nearby: nearbyLive.visibleMarkers(at: context.date),
                    convoyImageURLs: convoyAwareness.imageURLs,
                    nearbyImageURLs: nearbyLive.imageURLs,
                    projection: mapSurface,
                    onSelect: { uid, isConvoy in
                        if isConvoy {
                            guard convoyAwareness.profileTarget(uid: uid) != nil else { return }
                            selectMapReading(.convoyMember(uid))
                        } else {
                            guard nearbyLive.profileTarget(uid: uid) != nil else { return }
                            selectMapReading(.nearby(uid))
                        }
                    },
                    clubBadges: liveClubBadges, badgeViewerID: liveClubBadgeViewerID,
                    controlFrames: Array(mapDriverControlFrames.values),
                    onConvoyDrawn: { convoyDrawnUIDs = $0 },
                    onNearbyDrawn: { nearbyDrawnUIDs = $0 }
                )
                }
            }
        }

        .environment(\.mapPresentationActive, mapSurface.isActive && mapHomeChromeVisible)
        .task(id: liveClubBadgeRosterKey) {
            liveClubBadges.setRoster(
                viewerID: liveClubBadgeViewerID,
                drawnUIDs: nearbyDrawnUIDs.union(convoyDrawnUIDs))
        }
        .onDisappear { liveClubBadges.stop() }
        .eraseToAnyView()
    }


    private func recordDriverControl(_ id: String, _ bounds: CGRect?) {
        if let bounds, bounds.width > 0, bounds.height > 0 {
            guard mapDriverControlFrames[id] != bounds else { return }
            mapDriverControlFrames[id] = bounds
        } else if mapDriverControlFrames[id] != nil {
            mapDriverControlFrames.removeValue(forKey: id)
        }
    }

    private var mapChromeContent: AnyView {
        Color.clear
            .allowsHitTesting(false)
            // Account entries require a real session. Public Settings
            // (including legal links) also remain usable without config.
            .overlay(alignment: .topTrailing) {
                if selectedTab == .map, routes.current == nil { shellMenuButton }
            }
            .overlay(alignment: .topLeading) {
                if mapHomeChromeVisible {
                    mapSearchButton.padding(KccSpacing.s4)
                }
            }
            .overlay(alignment: .top) {
                if !groupDriveMapUids.isEmpty, mapHomeChromeVisible {
                    HStack(spacing: KccSpacing.s2) {
                        Label("groupDrive.mapTitle", systemImage: "car.2")
                        Button {
                            closeGroupDriveMap()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .accessibilityLabel(Text("events.attendeesClose"))
                    }
                    .font(.system(size: KccTypeScale.bodySm, weight: KccTypeScale.semibold))
                    .padding(.horizontal, KccSpacing.s3)
                    .padding(.vertical, KccSpacing.s2)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, KccSpacing.s4)
                }
            }
            .overlay {
                if mapHomeChromeVisible,
                   convoyReactionTargetId != nil,
                   let convoyReactionCoordinator {
                    ConvoyReactionControls(
                        coordinator: convoyReactionCoordinator,
                        followMeCoordinator: convoyFollowMeCoordinator,
                        bottomClearance: mapDockHeight
                    )
                }
            }
            .overlay(alignment: .topTrailing) {
                if mapHomeChromeVisible { mapTopTools }
            }
            .overlay {
                if mapHomeChromeVisible,
                   incidentMapCoordinator?.pendingMapReportType != nil {
                    IncidentLocationPickerControls(
                        canConfirm: currentMapCenter != nil,
                        confirm: submitMapCenterIncident,
                        cancel: { incidentMapCoordinator?.cancelMapSelection() }
                    )
                }
            }
            .overlay(alignment: .topLeading) {
                if mapHomeChromeVisible, navigationDestination == nil, mapReadingSelection == nil {
                    roadAlerts(guidance: nil)
                }
            }
            .overlay {
                if nearbyWaveUid != nil, let nearbyWaveCoordinator {
                    NearbyWaveOverlay(coordinator: nearbyWaveCoordinator)
                }
            }
            .eraseToAnyView()
    }

    @ViewBuilder
    private func roadAlerts(guidance: (any InAppGuidanceSession)?) -> some View {
        if let coordinator = incidentMapCoordinator, scenePhase == .active,
           mapLayerPreferences.trafficAlertsEnabled || mapLayerPreferences.cameraLayers.contains(.speed) {
            RoadAlertHost(coordinator: coordinator, cameras: roadCameraCoordinator,
                          mode: mapSurface.mapMode, guidance: guidance)
        }
    }

    private var roadDataActive: Bool {
        foregroundMapWorkActive || (navigationDestination != nil && scenePhase == .active)
    }

    private var mapContent: AnyView {
        mapOverlayWithWaves
            .task(id: roadCameraLifecycleKey) {
                guard let roadCameraCoordinator else { return }
                guard roadDataActive else { roadCameraCoordinator.stop(); return }
                await roadCameraCoordinator.refresh(enabledTypes: mapLayerPreferences.cameraLayers)
            }
            .task(id: incidentMapLifecycleKey) {
                guard roadDataActive, let incidentMapCoordinator else { return }
                #if DEBUG
                if ConfiglessMapMarkerFixture.showsRoadAlert {
                    incidentMapCoordinator.installAlertFixture(surface: mapSurface)
                    return
                }
                #endif
                incidentMapCoordinator.start(
                    surface: mapSurface,
                    provider: locationProvider
                )
                do { try await Task.sleep(for: .seconds(86_400)) } catch {}
                incidentMapCoordinator.stop()
            }
            .onChange(of: mapLayerPreferences.crownHuntVisible) { _, visible in
                guard let coordinator = crownHuntComposition?.mapCoordinator else { return }
                coordinator.setLayerVisible(visible)
                if foregroundMapWorkActive { updateCrownMapLocation(coordinator) }
            }
            .onChange(of: foregroundMapWorkActive) { _, active in
                // Cancel local evidence immediately, even if an earlier refresh
                // is still waiting for its network response.
                if !active { crownHuntComposition?.mapCoordinator?.stop() }
            }
            .task(id: crownMapLifecycleKey) {
                guard foregroundMapWorkActive,
                      let coordinator = crownHuntComposition?.mapCoordinator else { return }
                let perkCoordinator = crownHuntComposition?.perkMapCoordinator
                updateCrownMapLocation(coordinator)
                perkCoordinator?.start()
                await coordinator.refresh(
                    camera: mapSurface.cameraSnapshot,
                    visibleRadiusMeters: mapSurface.visibleRadiusMeters()
                )
                // Like Android's map poll, keep stationary foreground maps
                // current when a crown is removed or moved by an admin.
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) } catch { break }
                    guard coordinator.isAvailable else { continue }
                    await coordinator.refresh(
                        camera: mapSurface.cameraSnapshot,
                        visibleRadiusMeters: mapSurface.visibleRadiusMeters(),
                        force: true
                    )
                }
                coordinator.stop()
                perkCoordinator?.stop()
            }
            .task(id: incidentMapRefreshKey) {
                guard foregroundMapWorkActive, let incidentMapCoordinator else { return }
                // Camera snapshots update while panning. Cancellation turns
                // this into a trailing-edge debounce, avoiding callable spam.
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                await incidentMapCoordinator.refresh(surface: mapSurface)
            }
            .task(id: crownMapRefreshKey) {
                guard foregroundMapWorkActive, mapLayerPreferences.crownHuntVisible,
                      let coordinator = crownHuntComposition?.mapCoordinator else { return }
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                await coordinator.refresh(
                    camera: mapSurface.cameraSnapshot,
                    visibleRadiusMeters: mapSurface.visibleRadiusMeters()
                )
            }
            .task(id: convoyAwarenessSubscriptionKey) {
                convoyAwareness.sync(
                    convoy: convoyAwarenessTargetConvoy,
                    repository: liveLocationRepository,
                    currentUid: signedInUid
                )
                applyConvoyFocus()
            }
            .task(id: nearbyLiveTaskKey) {
                #if DEBUG
                if ConfiglessLiveSessionFixture.isEnabled {
                    guard selectedTab == .map, routes.current == nil, scenePhase == .active else {
                        nearbyLive.deactivate(); return
                    }
                    nearbyLive.activateRoster(repository: ConfiglessLiveSessionFixture.repository,
                        currentUid: ConfiglessLiveSessionFixture.selfUid,
                        participantUids: [ConfiglessLiveSessionFixture.otherUid], excludedUids: [])
                    do { try await Task.sleep(for: .seconds(86_400)) } catch {}
                    return
                }
                #endif
                guard nearbyLiveShouldRun,
                      let repository = liveLocationRepository,
                      let uid = signedInUid
                else {
                    nearbyLive.deactivate()
                    return
                }
                nearbyLive.activate(
                    repository: repository, currentUid: uid,
                    excludedUids: nearbyLiveExcludedUids)
                if !groupDriveMapUids.isEmpty {
                    nearbyLive.activateRoster(
                        repository: repository,
                        currentUid: uid,
                        participantUids: groupDriveMapUids,
                        excludedUids: nearbyLiveExcludedUids
                    )
                    do { try await Task.sleep(for: .seconds(86_400)) } catch {}
                    return
                }
                // This lifecycle task deliberately does not depend on the
                // camera. Each cadence tick reads the latest settled view,
                // so rapid pans cannot restart discovery or compress its
                // monotonic 20-second request interval.
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                while !Task.isCancelled {
                    if let camera = mapSurface.cameraSnapshot {
                        let visibleRadius = mapSurface.visibleRadiusMeters() ?? defaultNearbyLiveRadiusMeters
                        // Keep Android's discovery reach for waves even when the map is zoomed in.
                        let radius = nearbyWaveUid == nil
                            ? visibleRadius : max(visibleRadius, NearbyWaveRange.radiusMeters)
                        await nearbyLive.poll(
                            center: MapPoint(
                                longitude: camera.longitude,
                                latitude: camera.latitude
                            ),
                            radiusMeters: radius
                        )
                        do {
                            try await Task.sleep(for: NearbyLiveCoordinator.discoveryInterval)
                        } catch { return }
                    } else {
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    }
                }
            }
            .onChange(of: nearbyLiveExcludedUids) { _, excludedUids in
                guard nearbyLiveShouldRun else { return }
                if groupDriveMapUids.isEmpty {
                    nearbyLive.activate(
                        repository: liveLocationRepository,
                        currentUid: signedInUid,
                        excludedUids: excludedUids
                    )
                } else {
                    nearbyLive.activateRoster(
                        repository: liveLocationRepository,
                        currentUid: signedInUid,
                        participantUids: groupDriveMapUids,
                        excludedUids: excludedUids
                    )
                }
            }
            .onChange(of: eventsCoordinator.map { ObjectIdentifier($0) }, initial: true) { _, _ in
                eventsCoordinator?.startMap()
            }
            .onChange(of: eventsCoordinator?.mapEvents, initial: true) { _, events in
                mapSurface.setEventMarkers((events ?? []).compactMap { event in
                    guard let latitude = event.latitude, let longitude = event.longitude else { return nil }
                    return MapEventMarker(id: event.id, longitude: longitude, latitude: latitude)
                })
                if case .event(let id) = mapReadingSelection,
                   eventsCoordinator?.mapEvent(id: id) == nil { dismissMapReading() }
            }
            .onChange(of: billboardsCoordinator?.markers, initial: true) { _, markers in
                mapSurface.setBillboardMarkers(markers ?? [])
            }
            .onChange(of: convoyAwareness.focusMode) { _, _ in applyConvoyFocus() }
            .onChange(of: convoyAwareness.positions) { _, _ in
                applyConvoyFocus()
                syncFollowMe()
            }
            .task(id: convoyAwareness.focusMode) {
                guard convoyAwareness.focusMode == .convoy else { return }
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(
                            for: .seconds(ConvoyArrowPlanner.staleAfter / 4)
                        )
                    } catch {
                        return
                    }
                    applyConvoyFocus()
                }
            }
            .eraseToAnyView()
    }

    private var mapOverlayWithWaves: AnyView {
        mapOverlayContent
            .task(id: nearbyWaveUid) {
                nearbyWaveCoordinator?.dismissPop()
                guard let uid = nearbyWaveUid, let nearbyWaveCoordinator else { return }
                await nearbyWaveCoordinator.observeInbox(uid: uid)
            }
            .task(id: standaloneWaveUid) {
                await nearbyWaveCoordinator?.observeOrigin(uid: standaloneWaveUid, repository: liveLocationRepository)
            }
            .eraseToAnyView()
    }

    /// A translucent panel tab: the persistent map remains visible above the
    /// bottom-anchored card. Dismiss returns to the Map tab.
    private func panelTab(@ViewBuilder content: @escaping () -> some View) -> some View {
        TranslucentShellPanel(
            onDismiss: { selectedTab = .map },
            content: content
        )
    }

    private var shellMenuButton: some View {
        Menu {
            if case .signedIn = session.state {
                Button {
                    routes = routes.opening(.profile)
                } label: {
                    Label("shell.moreProfile", systemImage: "person")
                }
            }
            Button {
                routes = routes.opening(.profile).opening(.myDrives)
            } label: {
                Label("shell.moreDrives", systemImage: "chart.bar.xaxis")
            }
            .accessibilityIdentifier("shell.myDrives")
            if savedPlacesCoordinator != nil {
                Button { selectMapReading(.savedPlaces) } label: {
                    Label("settingsMenu.savedPlaces", systemImage: "bookmark")
                }
                .accessibilityIdentifier("shell.savedPlaces")
            }
            if friendsCoordinator != nil {
                Button {
                    routes = routes.opening(.friends)
                } label: {
                    Label("shell.friendsTitle", systemImage: "person.2")
                }
            }
            Button {
                routes = routes.opening(.settings)
            } label: {
                Label("settingsMenu.title", systemImage: "gearshape")
            }
            .accessibilityIdentifier("shell.settings")
            if feedbackCoordinator != nil {
                Button {
                    routes = routes.opening(.feedback)
                } label: {
                    Label("shell.moreFeedback", systemImage: "exclamationmark.bubble")
                }
            }
            if partnerApplicationCoordinator != nil {
                switch partnerMenuAccount == signedInUid ? partnerMenuEntry : .apply {
                case .business:
                    Button { routes = routes.opening(.partnerWorkspace) } label: {
                        Label(portalString("portal.workspace"), systemImage: "building.2")
                    }
                case .application:
                    Button { routes = routes.opening(.partnerWorkspace) } label: {
                        Label("partnerPortal.application", systemImage: "doc.text")
                    }
                case .apply:
                    Button { routes = routes.opening(.partnerApplication) } label: {
                        Label("shell.morePartnerApplication", systemImage: "briefcase")
                    }
                }
                if featureFlags.isEnabled(.partners) {
                    Button {
                        routes = routes.opening(.partnerReservations)
                    } label: {
                        Label(portalString("portal.myReservations"), systemImage: "qrcode")
                    }
                }
            }
        } label: {
            MapProfileAvatar(
                avatarURL: profile?.avatarURL,
                clubBadge: profile?.clubBadge,
                signedIn: signedInUid != nil
            )
        }
        .task(id: scenePhase == .active ? signedInUid : nil) {
            guard scenePhase == .active, let uid = signedInUid else { return }
            let workspace = try? await PartnerPortalClient.createIfAvailable()?.call("workspace", as: PortalWorkspace.self)
            guard !Task.isCancelled, signedInUid == uid else { return }
            partnerMenuAccount = uid
            partnerMenuEntry = workspace?.menuEntry ?? .apply
        }
        .accessibilityIdentifier("shell.menu")
        .driverPhotoObstacle("profile", update: recordDriverControl)
        .padding(KccSpacing.s4)
    }

    /// S01 rail stays below the avatar and above the measured bottom dock.
    private var mapTopTools: some View {
        GeometryReader { geometry in
            VStack(spacing: KccSpacing.s3) {
                HStack(alignment: .top, spacing: 0) {
                    Spacer(minLength: 0)
                    // A full-height scroll view intercepts a pinch that starts on
                    // the map below the last button. Only scroll when the tools overflow.
                    ViewThatFits(in: .vertical) {
                        mapCommunicationControls.fixedSize(horizontal: false, vertical: true)
                        ScrollView(.vertical) { mapCommunicationControls }
                            .scrollBounceBehavior(.basedOnSize)
                    }
                    .frame(width: 48 + KccSpacing.s4 * 2)
                }
            }
            .padding(.top, KccSpacing.s4 + 48 + KccSpacing.s3)
            .padding(.bottom, mapDockHeight + (
                geometry.size.width < 640 && convoyReactionTargetId != nil && convoyReactionCoordinator != nil
                    ? ConvoyReactionControls.controlsClearance : 0
            ))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }

    private var mapBottomDockVisible: Bool {
        mapReadingSelection != nil || convoyManagementCoordinator?.activeConvoy != nil
            || liveSessionBarStart != nil
    }

    private var liveSessionBarStart: Date? {
        if let coordinator = liveLocationCoordinator, coordinator.isSharing {
            return coordinator.readout.startedAt
        }
        return pendingSessionCommand?.startRequestedAt
    }

    /// The dock and the rail use the same measured clearance. The persistent
    /// primary navigation is outside this body and cannot be covered by it.
    private var mapBottomDock: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(spacing: KccSpacing.s2) {
                    if let selection = mapReadingSelection {
                        let available = max(0, geometry.size.height - mapSessionHeight - KccSpacing.s4)
                        if case .stopLive = selection {
                            mapReadingPanel(selection)
                                .id(selection)
                                .frame(height: min(available, max(220, min(320, geometry.size.height * 0.45))))
                                .padding(.horizontal, -KccSpacing.s4)
                        } else if case .crown = selection {
                            mapReadingPanel(selection)
                                .id(selection)
                                .frame(height: min(available, max(240, min(420, geometry.size.height * 0.62))), alignment: .bottom)
                                .padding(.horizontal, -KccSpacing.s4)
                        } else {
                            mapReadingPanel(selection)
                                .id(selection)
                                .frame(height: min(
                                    max(96, available),
                                    max(180, min(320, geometry.size.height * 0.55 - mapSessionHeight))))
                        }
                    }
                    VStack(spacing: KccSpacing.s1) { mapSessionControls }
                        .background { GeometryReader { proxy in
                            Color.clear.preference(key: MapSessionHeightKey.self, value: proxy.size.height)
                        } }
                }
                .padding(.horizontal, KccSpacing.s3)
                .padding(.bottom, KccSpacing.s2)
                .background { GeometryReader { proxy in
                    Color.clear.preference(key: MapDockHeightKey.self, value: proxy.size.height)
                } }
                .driverPhotoObstacle("dock", update: recordDriverControl)
            }
            .onPreferenceChange(MapSessionHeightKey.self) { mapSessionHeight = $0 }
        }
        .onPreferenceChange(MapDockHeightKey.self) { mapDockHeight = $0 }
        .onDisappear { mapDockHeight = 0; mapSessionHeight = 0 }
    }

    @ViewBuilder private var mapSessionControls: some View {
        // Match Android's bottom dock: live metrics, then convoy controls,
        // immediately above the persistent primary navigation.
        if let coordinator = liveLocationCoordinator, let startedAt = liveSessionBarStart {
            LiveSessionBar(startedAt: startedAt, live: coordinator, recording: driveRecordingCoordinator,
                onManage: { routes = routes.opening(.liveLocation) })
        }
        if let coordinator = convoyManagementCoordinator,
           let convoy = coordinator.activeConvoy {
            ConvoyStatusBar(
                coordinator: coordinator,
                convoy: convoy,
                friendsCoordinator: friendsCoordinator,
                awareness: convoyAwareness,
                mapSurface: mapSurface,
                liveLocationEnabled: liveLocationFeatureEnabled,
                viewerUid: memberProfileViewerUid,
                chat: chatHubCoordinator?.convoyList,
                chatRepliesEnabled: featureFlags.isEnabled(.chatReplies),
                onOpenMemberProfile: openMemberProfile
            )
        }
    }

    @ViewBuilder private func mapReadingPanel(_ selection: MapReadingSelection) -> some View {
        switch selection {
        case .densityGroup:
            MapReadingPanel(title: "mapDensity.title", onClose: dismissMapReading, docksToBottom: true) {
                MapDensityGroupContents(entries: currentDensityReadingItems, mapMode: mapSurface.mapMode, onSelect: selectDensityItem)
            }
        case .stopLive:
            MapReadingPanel(title: "shell.liveTitle", onClose: dismissMapReading, docksToBottom: true) {
                LiveSessionStopContent(busy: pendingSessionCommand != nil || liveLocationCoordinator?.actionStatus == .working) {
                    dismissMapReading()
                    stopSingleSession()
                }
            }
        case .place(let place):
            MapReadingPanel(title: "shell.placeMenuTitle", onClose: dismissMapReading) {
                PlaceNavigationContent(place: place) { navigateToPlace(place) }
            }
        case .crown(let id):
            if let coordinator = crownHuntComposition?.mapCoordinator, coordinator.isAvailable,
               coordinator.selectedTarget?.id == id || CrownCollectPresentation.isAwarded(coordinator.claimStatus) {
                MapReadingPanel(
                    title: coordinator.selectedTarget?.popupTitle ?? "crownHunt.popupTitle",
                    onClose: dismissMapReading, scrollsContent: false,
                    leadingImage: coordinator.selectedTarget?.popupGlyph,
                    leadingTint: coordinator.selectedTarget?.popupAccent ?? KccTheme.driver,
                    docksToBottom: true
                ) {
                    CrownHuntCollectContent(
                        coordinator: coordinator,
                        showLiveShareTip: featureFlags.isEnabled(.crownHuntLiveShareScoring)
                            && liveLocationCoordinator?.isSharing != true,
                        onNavigate: { target in
                            let name: String
                            switch target {
                            case .point(let point): name = point.title
                            case .spawn(let spawn): name = CrownHuntStrings.rarityName(spawn.rarity)
                            }
                            navigateToPlace(PlaceSuggestion(id: target.id, name: name, address: nil,
                                point: MapPoint(longitude: target.longitude, latitude: target.latitude)))
                        }
                    )
                }
            }
        case .savedPlaces:
            if let coordinator = savedPlacesCoordinator {
                MapReadingPanel(title: "shell.savedPlacesPickerTitle", onClose: dismissMapReading) {
                    SavedPlacesPickerContent(places: coordinator.places, onSelect: { saved in
                        dismissMapReading()
                        showPlaceOnMap(saved.place)
                    }, onManage: {
                        dismissMapReading()
                        routes = routes.opening(.savedPlaces)
                    })
                }
            }
        case .event(let id):
            if let event = eventsCoordinator?.mapEvent(id: id) {
                MapReadingPanel(title: LocalizedStringKey(event.title), onClose: dismissMapReading,
                    leadingImage: "event-calendar", leadingTint: Color(argb: 0xFF00897B), docksToBottom: true) {
                    EventMapContents(event: event) {
                        guard eventsCoordinator?.mapEvent(id: id) != nil else { return }
                        dismissMapReading()
                        openEvents(eventId: id)
                    }
                }
            }
        case .incident(let id):
            if let coordinator = incidentMapCoordinator, coordinator.selectedIncident?.id == id {
                MapReadingPanel(title: "incidents.markerLabel", onClose: dismissMapReading) {
                    IncidentDetailsContent(coordinator: coordinator)
                }
            }
        case .camera(let id):
            if let coordinator = roadCameraCoordinator, let camera = coordinator.selectedCamera, camera.id == id {
                MapReadingPanel(title: LocalizedStringKey(camera.type.titleKey), onClose: dismissMapReading) {
                    RoadCameraDetailsContent(coordinator: coordinator, camera: camera) {
                        let zoom = (mapSurface.cameraSnapshot?.zoom ?? 13) + 2
                        mapSurface.setBrowsingZoom(max(14, min(17, zoom)))
                        mapSurface.centerOn(MapPoint(longitude: camera.longitude, latitude: camera.latitude))
                        dismissMapReading()
                    }
                }
            }
        case .police(let id):
            if let coordinator = incidentMapCoordinator, coordinator.selectedPolice?.id == id {
                MapReadingPanel(title: "police.sheetTitle", onClose: dismissMapReading) {
                    PoliceDetailsContent(coordinator: coordinator)
                }
            }
        case .convoyMember(let uid):
            if liveLocationFeatureEnabled {
                MapReadingPanel(title: "liveLocation.screenTitle", onClose: dismissMapReading) {
                    ConvoySharerDetail(coordinator: convoyAwareness, uid: uid,
                        onUnavailable: dismissMapReading, onViewProfile: openMemberProfile,
                        clubsCoordinator: clubsCoordinator, onViewClub: openClub)
                }
            }
        case .nearby(let uid):
            if liveLocationFeatureEnabled {
                MapReadingPanel(title: "liveLocation.screenTitle", onClose: dismissMapReading) {
                    NearbySharerDetail(coordinator: nearbyLive, uid: uid,
                        onUnavailable: dismissMapReading, onViewProfile: openMemberProfile,
                        clubsCoordinator: clubsCoordinator, onViewClub: openClub)
                }
            }
        }
    }

    /// Re-resolve the open group against current sources; removed/expired rows cannot open stale details.
    private var currentDensityReadingItems: [MapDensityContentItem] {
        let incidentIDs = Set(incidentMapCoordinator.map {
            IncidentLayerPresentation.markers(enabled: $0.trafficAlertsEnabled,
                incidents: $0.visibleIncidents, policeReports: $0.policeReports).map(\.id)
        } ?? [])
        let crownIDs = Set(crownHuntComposition?.mapCoordinator?.markers.filter { !$0.collectedByYou }.map(\.id) ?? [])
        let cameraIDs = Set(roadCameraCoordinator?.cameras.filter {
            roadCameraCoordinator?.enabledTypes.contains($0.type) == true
        }.map(\.id) ?? [])
        return densityReadingItems.filter { entry in
            if let incident = entry.incident { return incidentIDs.contains(incident.id) }
            if let crown = entry.crown { return crownIDs.contains(crown.id) }
            if let camera = entry.camera { return camera.views.contains { cameraIDs.contains($0.id) } }
            return false
        }
    }

    private func selectDensityItem(_ entry: MapDensityContentItem) {
        if let marker = entry.incident, let coordinator = incidentMapCoordinator {
            let current = IncidentLayerPresentation.markers(enabled: coordinator.trafficAlertsEnabled,
                incidents: coordinator.visibleIncidents, policeReports: coordinator.policeReports)
            guard current.contains(where: { $0.id == marker.id }) else { return }
            coordinator.selectMarker(id: marker.id)
            selectMapReading(.incident(marker.id))
        } else if let group = entry.camera, let coordinator = roadCameraCoordinator {
            let catalog = Dictionary(uniqueKeysWithValues: coordinator.cameras.map { ($0.id, $0) })
            let retained = group.views.compactMap { catalog[$0.id] }.filter { coordinator.enabledTypes.contains($0.type) }
            guard !retained.isEmpty else { return }
            let current = RoadCameraMapGroup(sites: RoadCameraLocation.group(retained))
            clearIncidentSelection()
            coordinator.selectGroup(current)
            selectMapReading(.camera(current.camera.id))
        } else if let marker = entry.crown, let coordinator = crownHuntComposition?.mapCoordinator {
            guard coordinator.markers.contains(where: { $0.id == marker.id && !$0.collectedByYou }) else { return }
            coordinator.select(markerId: marker.id)
        }
    }

    private func selectMapReading(_ selection: MapReadingSelection) {
        if case .camera = selection {} else { roadCameraCoordinator?.dismiss() }
        // The marker coordinator still owns authorization, freshness and actions.
        if case .crown = mapReadingSelection { crownHuntComposition?.mapCoordinator?.dismissSelection() }
        billboardsCoordinator?.dismiss()
        if case .incident = selection, let pin = incidentMapCoordinator?.selectedPolice {
            mapReadingSelection = .police(pin.id)
        } else { mapReadingSelection = selection }
        if case .densityGroup = selection { clearIncidentSelection() }
        if case .savedPlaces = selection { clearIncidentSelection() }
        if case .stopLive = selection { clearIncidentSelection() }
        if case .event = selection { clearIncidentSelection() }
        if case .nearby = selection { clearIncidentSelection() }
        if case .convoyMember = selection { clearIncidentSelection() }
    }

    private func clearIncidentSelection() {
        incidentMapCoordinator?.selectedIncident = nil
        incidentMapCoordinator?.selectedPolice = nil
    }

    private func dismissMapReading() {
        roadCameraCoordinator?.dismiss()
        if case .crown = mapReadingSelection { crownHuntComposition?.mapCoordinator?.dismissSelection() }
        mapReadingSelection = nil
        clearIncidentSelection()
    }

    private var mapCommunicationControls: some View {
        VStack(spacing: 0) {
            mapToolButtons
            // Keep the tools fixed when the nearby-wave control appears.
            if nearbyWaveUid != nil, groupDriveMapUids.isEmpty, let nearbyWaveCoordinator {
                NearbyWaveButton(coordinator: nearbyWaveCoordinator, rangeAt: nearbyWaveRange(at:))
                    .driverPhotoObstacle("wave", update: recordDriverControl)
            }
        }
        .font(.system(size: 20, weight: .semibold))
        .padding(.horizontal, KccSpacing.s4)
        .padding(.bottom, KccSpacing.s4)
    }

    private var mapToolButtons: some View {
        VStack(spacing: KccSpacing.s3) {
            if incidentMapCoordinator?.available == true {
                Button {
                    incidentMapCoordinator?.reportSheetPresented = true
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .frame(width: 48, height: 48)
                        .kccMapControl()
                }
                .accessibilityLabel(Text("incidents.reportButton"))
                .driverPhotoObstacle("report", update: recordDriverControl)
            }

            MapLayersButton(isPresented: $showMapLayers, isActive:
                mapLayerPreferences.basemap == .satellite ||
                mapLayerPreferences.trafficEnabled || !mapLayerPreferences.is3D ||
                (mapLayerPreferences.mapModeOverride != nil &&
                 mapLayerPreferences.mapModeOverride != (colorScheme == .dark ? .night : .day)))
                .accessibilityIdentifier("shell.mapLayers")
                .driverPhotoObstacle("layers", update: recordDriverControl)
            MapCompassButton(mode: mapSurface.compassMode, bearing: mapSurface.bearing) {
                mapSurface.setCompassMode($0)
            }
            .driverPhotoObstacle("compass", update: recordDriverControl)

            if let coordinator = crownHuntComposition?.perkMapCoordinator, coordinator.isAvailable {
                CrownPerkMapControl(coordinator: coordinator)
                    .driverPhotoObstacle("perks", update: recordDriverControl)
            }
        }
    }

    private var mapSearchButton: some View {
        Button {
            navSearchOpen = true
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 48, height: 48)
                .kccMapControl()
                .contentShape(.interaction, Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("shell.searchExpand"))
        .accessibilityIdentifier("shell.search")
        .accessibilityFocused($searchLauncherFocused)
        .driverPhotoObstacle("search", update: recordDriverControl)
    }

    private var primaryNavigation: some View {
        HStack(spacing: 0) {
            ForEach(ShellTab.allCases, id: \.self) { tab in
                Button {
                    tabSelection.wrappedValue = tab
                } label: {
                    VStack(spacing: KccSpacing.s1) {
                        Image(systemName: tabSystemImage(tab))
                            .font(.system(size: 20, weight: .semibold))
                            .frame(height: 28)
                            .accessibilityHidden(true)
                        if tab != .create {
                          Text(LocalizedStringKey(tabTitle(tab))).font(.caption2)
                            // Only navigation chrome is bounded. Reading content
                            // keeps the user's full accessibility text size.
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .foregroundStyle(tab == .create
                        ? (liveLocationCoordinator?.isSharing == true ? KccPalette.warmIvory : KccTheme.onGold)
                        : KccTheme.text)
                    .background {
                        if tab == .create {
                            RoundedRectangle(cornerRadius: KccRadius.xl)
                                .fill(liveLocationCoordinator?.isSharing == true ? KccPalette.errorRed : KccPalette.crownGold)
                        }
                    }
                    .background { KccTheme.overlay }
                    .overlay(alignment: .bottom) {
                        if selectedTab == tab {
                            Capsule().fill(KccPalette.crownGold).frame(width: 28, height: 3)
                                .allowsHitTesting(false)
                        }
                    }
                    // Keep the gap between the icon and title inside the tap target.
                    .contentShape(.interaction, Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(LocalizedStringKey(tabTitle(tab))))
                .accessibilityIdentifier("shell.tab.\(tab.accessibilityID)")
                .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                .accessibilityValue(tab == .chat && chatUnreadCount > 0
                    ? Text(String(format: String(localized: "dm.unreadCount"), chatUnreadCount)) : Text(""))
            }
        }
        .padding(.horizontal, KccSpacing.s2)
        .padding(.vertical, KccSpacing.s2)
        .background(KccTheme.overlay, ignoresSafeAreaEdges: .bottom)
        .overlay(alignment: .top) {
            Rectangle().fill(KccTheme.border).frame(height: 1)
                .allowsHitTesting(false)
        }
    }

    /// Existing block-filtered inbox state; Driver activity never enters it.
    private var chatUnreadCount: Int {
        guard case .loaded(let rows) = conversationsCoordinator?.state else { return 0 }
        return rows.reduce(0) { $0 + max(0, $1.unreadCount) }
    }

    private func myDrives(showsNavigationTitle: Bool = false) -> some View {
        DrivesPanel(
            coordinator: sessionHistory ?? DriveHistoryCoordinator(repository: nil),
            sharingEnabled: FeatureGate.isAvailable(
                flags: featureFlags, flag: .socialSharing, memberGated: false, access: access
            ),
            showsNavigationTitle: showsNavigationTitle
        )
        .kccReadingSurface()
    }

    private var chatTab: some View {
        // The shell's vertical layout already reserves the footer's space.
        NavigationStack {
            chatHubContent
        }
            .kccReadingSurface()
            .accessibilityAction(.escape) { selectedTab = .map }
    }

    private func applyMapLayerPreferences() {
        incidentMapCoordinator?.setTrafficAlertsEnabled(mapLayerPreferences.trafficAlertsEnabled)
        incidentMapCoordinator?.setIncidentMaxAge(mapLayerPreferences.incidentMaxAge)
        mapSurface.setTrafficEnabled(mapLayerPreferences.trafficEnabled)
        mapSurface.setMapMode(
            mapLayerPreferences.effectiveMapMode(systemIsDark: colorScheme == .dark)
        )
        mapSurface.set3DEnabled(mapLayerPreferences.is3D)
        mapSurface.setBrowsingZoom(mapLayerPreferences.browsingZoom)
    }

    @ViewBuilder
    private func routeHost(for route: ShellRoute) -> some View {
        switch route {
        case .profile:
            ProfileScreen(
                uid: signedInUid,
                displayName: signedInDisplayName,
                onSignOut: { endDeletionSession() },
                onBack: { routes = routes.poppingOne() },
                onOpenPoints: { routes = routes.opening(.points) },
                onFindEvents: { routes = routes.opening(.events) },
                onOpenGarage: {
                    routes = .empty
                    selectedTab = .garage
                },
                onOpenDrives: { routes = routes.opening(.myDrives) },
                onOpenWhatsNew: { routes = routes.opening(.whatsNew) },
                onOpenAccountDeletion: { routes = routes.opening(.accountDeletion) }
            )
            .overlay(alignment: .topTrailing) {
                LevelCelebrationSlot()
                    .lineLimit(1)
                    .padding(.trailing, KccSpacing.s4)
                    .frame(height: 48)
                    .frame(maxWidth: 182, alignment: .trailing)
                    .allowsHitTesting(false)
            }
        case .clubs:
            routeNavigation {
                ClubsScreen(coordinator: clubsCoordinator, initialClubID: clubDeepLinkID,
                    onInitialClubConsumed: { clubDeepLinkID = nil })
            }
        case .myDrives:
            routeNavigation { myDrives(showsNavigationTitle: true) }
        case .points:
            routeNavigation {
                if let sessionPoints { PointsScreen(coordinator: sessionPoints) } else { PagePlaceholder() }
            }
        case .events:
            // The read-only events list, opened from the Social hub. The
            // NavigationStack hosts the screen's `navigationTitle`; Back pops
            // one level via the pure stack, like every route.
            NavigationStack(path: $eventPath) {
                EventsScreen(
                    coordinator: eventsCoordinator,
                    locationProvider: locationProvider,
                    onShowGroupDriveOnMap: showGroupDriveOnMap
                )
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                routes = routes.poppingOne()
                            } label: {
                                Label("shell.back", systemImage: "chevron.backward")
                            }
                        }
                    }
            }
            // A live chat-flag change must invalidate NavigationStack's
            // current detail/chat destination, not only replace the list's
            // repository behind an already-open child view.
            .id(eventChatFeatureWiringKey)
        case .leaderboard:
            routeNavigation {
                LeaderboardScreen(coordinator: leaderboardCoordinator)
            }
        case .partners:
            if featureFlags.isEnabled(.partners), let partnersCoordinator {
                PartnersScreen(
                    coordinator: partnersCoordinator,
                    onBack: { routes = routes.poppingOne(); partnerCompanyDestination = nil },
                    initialCompanyId: partnerCompanyDestination,
                    sponsoredEntry: partnerCompanyDestination != nil
                )
            } else {
                unavailableRoute
            }
        case .partnerWorkspace:
            PartnerWorkspaceScreen(
                onBack: { routes = routes.poppingOne() },
                onApply: { routes = routes.opening(.partnerApplication) }
            ).id(signedInUid)
        case .partnerReservations:
            if featureFlags.isEnabled(.partners) {
                PartnerMyReservationsScreen(onBack: { routes = routes.poppingOne() }).id(signedInUid)
            } else { unavailableRoute }
        case .partnerApplication:
            if let partnerApplicationCoordinator {
                routeNavigation {
                    PartnerApplicationScreen(
                        coordinator: partnerApplicationCoordinator,
                        onClose: { routes = routes.poppingOne() },
                        accountUID: signedInUid
                    ).id(signedInUid)
                }
            } else {
                unavailableRoute
            }
        case .crownHunt, .crownHuntShop:
            if let composition = crownHuntComposition {
                CrownHuntHubView(
                    statsCoordinator: composition.statsCoordinator,
                    claimsCoordinator: composition.claimsCoordinator,
                    shopCoordinator: composition.shopCoordinator,
                    crownHuntEnabled: composition.flags.crownHuntEnabled,
                    initialTab: route == .crownHuntShop ? .shop : .overview,
                    onBack: { routes = routes.poppingOne() }
                )
                .background(.background, ignoresSafeAreaEdges: .all)
            } else {
                unavailableRoute
            }
        case .liveLocation:
            if let liveLocationCoordinator, let locationPermissionCoordinator {
                LiveLocationScreen(
                    coordinator: liveLocationCoordinator,
                    permissionCoordinator: locationPermissionCoordinator,
                    onBack: { routes = routes.poppingOne() }
                )
            } else {
                unavailableRoute
            }
        case .chatHub:
            chatHubOverlay
                .environment(\.chatReadingActive, scenePhase == .active)
        case .notifications:
            routeNavigation {
                NotificationsInboxScreen(
                    coordinator: notificationsCoordinator,
                    onOpenSettings: { routes = routes.opening(.notificationSettings) },
                    onOpen: openNotificationDeepLink
                )
            }
        case .notificationSettings:
            routeNavigation {
                NotificationSettingsScreen(
                    coordinator: notificationSettingsCoordinator,
                    pushNotifications: pushNotifications
                )
            }
        case .blocked:
            BlockedUsersScreen(uid: signedInUid) {
                routes = routes.poppingOne()
            }
        case .settings:
            routeNavigation {
                SettingsScreen(actions: settingsActions)
            }
        case .whatsNew:
            routeNavigation {
                WhatsNewScreen(entries: whatsNewCoordinator.entries)
            }
        case .subscription:
            routeNavigation {
                MembershipScreen(access: access, coordinator: subscriptionCoordinator)
            }
        case .savedPlaces:
            if let savedPlacesCoordinator {
                routeNavigation {
                    SavedPlacesScreen(
                        coordinator: savedPlacesCoordinator,
                        proximity: savedPlacesProximity
                    )
                }
            } else {
                unavailableRoute
            }
        case .accountDeletion:
            AccountDeletionScreen(
                coordinator: accountDeletionCoordinator,
                onDeleted: { endDeletionSession(purgeRoutes: true) },
                onReauthenticate: { endDeletionSession(purgeRoutes: false) },
                onBack: { routes = routes.poppingOne() }
            )
        case .partnerStats:
            if partnerStatsEntryAvailable, let privacySettingsCoordinator {
                routeNavigation {
                    PrivacySettingsScreen(coordinator: privacySettingsCoordinator)
                }
            } else {
                unavailableRoute
            }
        case .friends:
            routeNavigation {
                FriendsScreen(
                    coordinator: friendsCoordinator,
                    onMessageFriend: { friend in
                        openDm(uid: friend.uid, displayName: friend.displayName)
                    },
                    onViewProfile: { friend in
                        openMemberProfile(uid: friend.uid, displayName: friend.displayName)
                    }
                )
            }
        case .convoys:
            if let convoyManagementCoordinator {
                NavigationStack {
                    Group {
                        if let convoyCreateCoordinator {
                            ConvoyCreateScreen(
                                coordinator: convoyCreateCoordinator,
                                friendsCoordinator: friendsCoordinator,
                                vehicleId: convoyCreateVehicleId,
                                onCreated: completeConvoyCreation
                            )
                        } else if let convoy = selectedConvoyDetail {
                            ConvoyDetailScreen(
                                coordinator: convoyManagementCoordinator,
                                convoy: convoy,
                                friendsCoordinator: friendsCoordinator
                            )
                        } else {
                            ConvoyManagementScreen(
                                coordinator: convoyManagementCoordinator,
                                onCreate: openConvoyCreateFromList,
                                onJoined: completeConvoyJoin,
                                onOpen: { selectedConvoyId = $0.convoyId }
                            )
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                closeConvoyScreen()
                            } label: {
                                Label("shell.back", systemImage: "chevron.backward").frame(minHeight: 48)
                            }
                            .disabled(convoyActionIsWorking)
                        }
                    }
                }
                .background(KccTheme.page, ignoresSafeAreaEdges: .all)
                .tint(KccTheme.driver)
            } else {
                unavailableRoute
            }
        case .conversations:
            routeNavigation {
                ConversationsScreen(
                    coordinator: conversationsCoordinator,
                    makeNewDialogueCoordinator: makeNewDialogueCoordinator,
                    onOpenConversation: openDm
                )
            }
        case .memberProfile:
            if let target = memberProfileTarget, let viewerUid = memberProfileViewerUid {
                routeNavigation {
                    MemberProfileScreen(
                        targetUid: target.uid,
                        viewerUid: viewerUid,
                        friends: friendsRepository,
                        onMessage: openDm
                    )
                }
            } else {
                unavailableRoute
            }
        case .chat:
            if let target = dmTarget {
                routeNavigation {
                    ChatScreen(
                        coordinator: dmCoordinator,
                        otherName: target.displayName,
                        currentUid: signedInUid ?? "",
                        onViewProfile: {
                            openMemberProfile(uid: target.uid, displayName: target.displayName)
                        }
                    )
                }
            } else {
                unavailableRoute
            }
        case .feedback:
            if let feedbackCoordinator {
                routeNavigation(onBack: feedbackCoordinator.reset) {
                    FeedbackScreen(
                        coordinator: feedbackCoordinator,
                        openTicketsEnabled: featureFlags.isEnabled(.reportTicketsBrowser),
                        onOpenTickets: { routes = routes.opening(.openTickets) },
                        onClose: { routes = routes.poppingOne() }
                    )
                }
            } else {
                unavailableRoute
            }
        case .openTickets:
            if featureFlags.isEnabled(.reportTicketsBrowser), let openTicketsCoordinator {
                routeNavigation {
                    OpenTicketsScreen(coordinator: openTicketsCoordinator)
                }
            } else {
                unavailableRoute
            }
        default:
            // No other route is reachable yet — each renders here as its
            // feature is ported. Falling back to nothing (rather than
            // trapping) keeps an unexpected value harmless.
            EmptyView()
        }
    }

    private var settingsActions: SettingsActions {
        SettingsActions(
            onManageSubscription: { routes = routes.opening(.subscription) },
            onSavedPlaces: savedPlacesCoordinator != nil
                ? { routes = routes.opening(.savedPlaces) } : nil,
            onNotifications: notificationsAvailable ? { routes = routes.opening(.notifications) } : nil,
            onNotificationSettings: notificationSettingsAvailable
                ? { routes = routes.opening(.notificationSettings) } : nil,
            onBlockedUsers: blockedUsersAvailable
                ? { routes = routes.opening(.blocked) } : nil,
            onPartnerStats: partnerStatsEntryAvailable
                ? { routes = routes.opening(.partnerStats) } : nil,
            onFeedback: feedbackCoordinator != nil
                ? { routes = routes.opening(.feedback) } : nil,
            onDeleteAccount: authenticatedUid != nil
                ? { routes = routes.opening(.accountDeletion) } : nil,
            onWhatsNew: { routes = routes.opening(.whatsNew) }
        )
    }

    private func endDeletionSession(purgeRoutes: Bool = false) -> Bool {
        guard let authenticatedUid else { return true }
        if purgeRoutes {
            driveRecordingCoordinator?.purgeForAccountDeletion()
            // Also cover deletion before feature wiring creates the coordinator.
            FileDriveRecordingJournal.purgeOwnerData(ownerId: authenticatedUid)
        }
        return session.signOut(ifSignedInAs: authenticatedUid)
    }

    private var whatsNewAnnouncementIsPresented: Binding<Bool> {
        Binding(
            get: { whatsNewCoordinator.announcement != nil },
            set: { presented in
                if !presented { whatsNewCoordinator.acknowledge() }
            }
        )
    }

    private var levelAccessUid: String? { access.isRestricted ? nil : signedInUid }

    private var celebrationOffer: LevelCelebrationOffer? {
        guard let uid = levelAccount, uid == levelAccessUid, let celebration,
              scenePhase == .active, navigationDestination == nil,
              !updatePromptSuppressedForDriving else { return nil }
        return LevelCelebrationOffer(
            cue: celebration,
            finish: { finished in
                guard levelAccount == uid, self.celebration == finished else { return }
                let acknowledged = levelProgress?.level ?? finished.level
                UserDefaults.standard.set(acknowledged, forKey: "levelCelebrationSeen.\(uid)")
                if finished.showsStartLevel {
                    UserDefaults.standard.set(true, forKey: "levelStartSeen.\(uid)")
                }
                self.celebration = nil
            }
        )
    }

    private func observeLevelProgress() async {
        let uid = levelAccessUid
        levelAccount = uid
        levelProgress = nil
        celebration = nil
        lastKnownLevel = nil
        guard let uid else { return }
        let preference = "levelCelebrationSeen.\(uid)"
        lastKnownLevel = UserDefaults.standard.object(forKey: preference) as? Int
        for await update in FirebaseLevelProgress.updates(uid: uid) {
            guard !Task.isCancelled, levelAccount == uid else { return }
            levelProgress = update
            guard let update else { continue }
            if let cue = LevelCelebrationCue.pending(
                progress: update, previousLevel: lastKnownLevel,
                startSummarySeen: UserDefaults.standard.bool(forKey: "levelStartSeen.\(uid)")
            ) {
                celebration = cue
            }
            lastKnownLevel = max(lastKnownLevel ?? 0, update.level)
        }
    }

    private var updatePromptSuppressedForDriving: Bool {
        if liveLocationCoordinator?.isSharing == true { return true }
        return driveRecordingCoordinator?.state.summary != nil
    }

    private var appUpdateIsPresented: Binding<Bool> {
        Binding(
            get: {
                !appStoreUnavailable && appUpdateCoordinator.shouldPresent(
                    isDriving: updatePromptSuppressedForDriving,
                    announcementIsPresented: whatsNewCoordinator.announcement != nil
                )
            },
            set: { _ in }
        )
    }

    private var appUpdateTitle: LocalizedStringKey {
        appUpdateCoordinator.availability?.isRequired == true
            ? "appUpdate.requiredTitle" : "appUpdate.title"
    }

    private var appUpdateMessage: LocalizedStringKey {
        appUpdateCoordinator.availability?.isRequired == true
            ? "appUpdate.iosRequiredMessage" : "appUpdate.iosMessage"
    }

    private func openAvailableUpdate() {
        guard let url = appUpdateCoordinator.availability?.storeURL else {
            appStoreUnavailable = true
            return
        }
        openURL(url) { accepted in
            if accepted {
                appUpdateCoordinator.accepted()
            } else {
                appStoreUnavailable = true
            }
        }
    }

    private var routeBackButton: some View {
        Button {
            routes = routes.poppingOne()
        } label: {
            Label("shell.back", systemImage: "chevron.backward")
        }
        .padding(KccSpacing.s4)
    }

    private var chatHubContent: some View {
        ChatHubScreen(
                coordinator: chatHubCoordinator,
                conversationsCoordinator: conversationsCoordinator,
                makeNewDialogueCoordinator: makeNewDialogueCoordinator,
                onOpenConversation: openDm,
                clubChatCoordinator: clubChatCoordinator,
                onViewProfile: { uid, name in
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    openMemberProfile(uid: uid, displayName: name)
                },
                driverContent: AnyView(
                    ShellDriverFeed(uid: signedInUid)
                ),
                onBackToMap: closeChatToMap
            )
            .kccReadingSurface()
    }

    private var chatHubOverlay: some View {
        NavigationStack {
            chatHubContent
        }
        .kccReadingSurface()
        .accessibilityAction(.escape) { routes = routes.poppingOne() }
    }

    private func closeChatToMap() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        routes = .empty
        selectedTab = .map
    }

    private var unavailableRoute: some View {
        VStack(spacing: KccSpacing.s3) {
            Text("shell.unavailable")
                .foregroundStyle(.secondary)
            routeBackButton
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .kccReadingSurface()
    }

    private func routeNavigation<Content: View>(
        onBack: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        NavigationStack {
            content()
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if let onBack {
                            Button {
                                onBack()
                                routes = routes.poppingOne()
                            } label: {
                                Label("shell.back", systemImage: "chevron.backward")
                            }
                            .padding(KccSpacing.s4)
                        } else {
                            routeBackButton
                        }
                    }
                }
        }
        .kccReadingSurface()
    }

    private var makeNewDialogueCoordinator: (() -> NewDialogueCoordinator)? {
        friendsRepository.map { repository in
            { NewDialogueCoordinator(friends: repository) }
        }
    }

    private func openDm(uid: String, displayName: String?) {
        guard !uid.isEmpty, let conversationsRepository, let selfUid = signedInUid else { return }
        dmTarget = DmRouteTarget(uid: uid, displayName: displayName)
        dmCoordinator = ChatCoordinator(
            repository: conversationsRepository,
            selfUid: selfUid,
            otherUid: uid
        )
        routes = routes.opening(.chat)
    }

    private func openPendingPushDeepLink() {
        guard let link = pushNotifications.pendingDeepLink, signedInUid != nil else { return }
        if link.target == .dm, link.entityId != nil, conversationsRepository == nil {
            return
        }
        _ = pushNotifications.consumePendingDeepLink()
        openNotificationDeepLink(link)
    }

    private func openNotificationDeepLink(_ link: NotificationDeepLink) {
        guard signedInUid != nil else { return }
        switch link.target {
        case .map:
            selectedTab = .map
            routes = .empty
            dismissMapReading()
        case .dm:
            if let uid = link.entityId { openDm(uid: uid, displayName: nil) }
            else { routes = routes.opening(.conversations) }
        case .communityChat:
            chatHubCoordinator?.select(.community)
            selectedTab = .chat
            routes = .empty
        case .convoyChat:
            chatHubCoordinator?.select(.convoys)
            selectedTab = .chat
            routes = .empty
        case .convoys:
            closeConvoyCreate()
            selectedConvoyId = link.entityId
            routes = routes.opening(.convoys)
        case .friends:
            routes = routes.opening(.friends)
        case .event:
            openEvents(eventId: link.entityId)
        case .subscription:
            routes = routes.opening(.subscription)
        case .notifications:
            routes = routes.opening(.notifications)
        }
    }

    private func openClub(id: String) {
        guard !id.isEmpty, clubsCoordinator?.enabled == true else { return }
        dismissMapReading()
        clubDeepLinkID = id
        routes = routes.opening(.clubs)
    }

    private func openMemberProfile(uid: String, displayName: String?) {
        guard !uid.isEmpty, uid != signedInUid else { return }
        memberProfileTarget = MemberProfileRouteTarget(uid: uid, displayName: displayName)
        routes = routes.opening(.memberProfile)
    }

    private func openEvents(eventId: String? = nil) {
        eventPath = eventId.map { [EventDetailRoute(eventId: $0)] } ?? []
        routes = routes.opening(.events)
    }

    private var tabSelection: Binding<ShellTab> {
        Binding(
            get: { selectedTab },
            set: { tab in
                if routes.current == .chatHub { routes = routes.poppingOne() }
                guard tab == .create else {
                    selectedTab = tab
                    return
                }
                selectedTab = .map
                sessionActionError = false
                guard pendingSessionCommand == nil else { return }
                guard let liveLocationCoordinator else {
                    pendingCreateIntent = SingleSessionCreateIntent(identity: signedInUid)
                    return
                }
                pendingCreateIntent = nil
                presentSingleSessionAction(using: liveLocationCoordinator)
            }
        )
    }

    private func presentSingleSessionAction(using coordinator: LiveLocationCoordinator) {
        guard coordinator.actionStatus != .working else { return }
        let actions = StartDrivingSelection.actions(
            wired: coordinator.wired,
            canShareLive: coordinator.canShare
        )
        if coordinator.isSharing {
            closeAddressSearch()
            selectMapReading(.stopLive)
        } else if actions.showChooser {
            startDrivingGarage = sessionGarage
            showStartDriving = true
        } else {
            routes = routes.opening(.liveLocation)
        }
    }

    private func requestConvoyCreation(vehicleId: String?) {
        sessionActionError = false
        guard pendingSessionCommand == nil,
              let liveLocationCoordinator,
              liveLocationCoordinator.wired
        else {
            routes = routes.opening(.liveLocation)
            return
        }
        let actions = StartDrivingSelection.actions(
            wired: liveLocationCoordinator.wired,
            canShareLive: liveLocationCoordinator.canShare
        )
        guard actions.convoyRequiresLocation else {
            openConvoyCreate(vehicleId: vehicleId)
            return
        }
        guard let locationPermissionCoordinator else {
            routes = routes.opening(.liveLocation)
            return
        }
        pendingConvoyCreate = true
        pendingConvoyVehicleId = vehicleId
        locationPermissionCoordinator.requestAccess()
        if locationPermissionCoordinator.state == .granted {
            openConvoyCreateAfterPermissionGrant()
        }
    }

    private func openConvoyCreateAfterPermissionGrant() {
        guard pendingConvoyCreate else { return }
        let vehicleId = pendingConvoyVehicleId
        pendingConvoyCreate = false
        pendingConvoyVehicleId = nil
        guard pendingSessionCommand == nil else { return }
        openConvoyCreate(vehicleId: vehicleId)
    }

    private func openConvoyCreate(vehicleId: String?) {
        convoyCreateReturnsToList = false
        convoyCreateVehicleId = vehicleId
        convoyCreateCoordinator = ConvoyCreateCoordinator(
            repository: FirebaseConvoyCreateRepository.createIfAvailable()
        )
        routes = routes.opening(.convoys)
    }

    private func closeConvoyCreate() {
        guard !convoyCreationIsWorking else { return }
        convoyCreateCoordinator = nil
        convoyCreateVehicleId = nil
        convoyCreateReturnsToList = false
    }

    /// Rendering and Back must agree: a pending invitation opens the list,
    /// not a member detail that would swallow the first Back press.
    private var selectedConvoyDetail: ConvoyItem? {
        guard let selectedConvoyId else { return nil }
        return convoyManagementCoordinator?.snapshot?.convoys.first {
            $0.convoyId == selectedConvoyId && $0.viewer?.inviteStatus == .accepted
        }
    }

    private func closeConvoyScreen() {
        guard !convoyCreationIsWorking else { return }
        if convoyCreateCoordinator != nil, convoyCreateReturnsToList {
            closeConvoyCreate()
        } else if selectedConvoyDetail != nil {
            selectedConvoyId = nil
        } else {
            selectedConvoyId = nil
            closeConvoyCreate()
            if routes.current == .convoys { routes = routes.poppingOne() }
        }
    }

    private func openConvoyManagement() {
        closeConvoyCreate()
        selectedConvoyId = nil
        routes = routes.opening(.convoys)
    }

    private func openConvoyCreateFromList() {
        convoyCreateReturnsToList = true
        convoyCreateVehicleId = nil
        convoyCreateCoordinator = ConvoyCreateCoordinator(
            repository: FirebaseConvoyCreateRepository.createIfAvailable()
        )
    }

    private var convoyCreationIsWorking: Bool {
        guard let convoyCreateCoordinator else { return false }
        if case .working = convoyCreateCoordinator.createState { return true }
        return false
    }

    private var convoyActionIsWorking: Bool {
        convoyCreationIsWorking
            || !(convoyManagementCoordinator?.busyConvoyIds.isEmpty ?? true)
    }

    private var convoyLeaveResultIsPresented: Binding<Bool> {
        Binding(
            get: { convoyManagementCoordinator?.lastLeaveResult != nil },
            set: { if !$0 { convoyManagementCoordinator?.clearLeaveResult() } }
        )
    }

    private var convoyLeaveResultMessage: LocalizedStringKey {
        guard let result = convoyManagementCoordinator?.lastLeaveResult else {
            return "convoy.leftConvoyToast"
        }
        if result.outcome == .leftAndEnded {
            return "convoy.leftAndEndedToast"
        }
        return result.newLeaderUid?.isEmpty == false
            ? "convoy.leftAsLeaderToast"
            : "convoy.leftConvoyToast"
    }

    private func completeConvoyCreation(_ created: ConvoyCreated) {
        guard !created.convoyId.isEmpty else { return }
        if let convoy = created.convoy {
            convoyManagementCoordinator?.recordCreatedConvoy(convoy)
        }
        closeConvoyCreate()
        if routes.current == .convoys { routes = routes.poppingOne() }
        selectedTab = .map
        Task { _ = await convoyManagementCoordinator?.refresh() }
        retainConvoySessionStartUntilObserved()
    }

    private func completeConvoyJoin(_ convoy: ConvoyItem) {
        guard !convoy.convoyId.isEmpty else { return }
        closeConvoyCreate()
        if routes.current == .convoys { routes = routes.poppingOne() }
        selectedTab = .map
        if convoy.status == .active { retainConvoySessionStartUntilObserved() }
    }

    private func retainConvoySessionStartUntilObserved() {
        guard pendingSessionCommand == nil,
              let liveLocationCoordinator,
              liveLocationCoordinator.canShare
        else { return }
        let identity = signedInUid
        guard !liveLocationCoordinator.isSharing else { return }
        let command = SingleSessionCommand.starting(at: .now)
        pendingSessionCommand = command
        sessionCommandTask = Task {
            do {
                try await Task.sleep(for: .seconds(15))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  identity == signedInUid,
                  liveLocationCoordinator === self.liveLocationCoordinator,
                  pendingSessionCommand == command
            else { return }
            pendingSessionCommand = nil
            sessionCommandTask = nil
            sessionActionError = true
        }
    }

    private func tabTitle(_ tab: ShellTab) -> String {
        if tab == .create,
           (liveLocationCoordinator?.isSharing == true || pendingSessionCommand?.startRequestedAt != nil) {
            return "liveLocation.stop"
        }
        return tab.titleKey
    }

    private func tabSystemImage(_ tab: ShellTab) -> String {
        if tab == .create,
           (liveLocationCoordinator?.isSharing == true || pendingSessionCommand?.startRequestedAt != nil) {
            return "stop.fill"
        }
        return tab.systemImage
    }

    private func requestSingleSessionStart(vehicleId: String?) {
        sessionActionError = false
        guard pendingSessionCommand == nil,
              let liveLocationCoordinator,
              liveLocationCoordinator.canShare,
              liveLocationCoordinator.wired
        else {
            routes = routes.opening(.liveLocation)
            return
        }
        guard let locationPermissionCoordinator else {
            routes = routes.opening(.liveLocation)
            return
        }
        pendingSingleSessionStart = true
        pendingStartVehicleId = vehicleId
        locationPermissionCoordinator.requestAccess()
        if locationPermissionCoordinator.state == .granted {
            startSingleSessionAfterPermissionGrant()
        }
    }

    private func startSingleSessionAfterPermissionGrant() {
        guard pendingSingleSessionStart else { return }
        guard pendingSessionCommand == nil,
              let liveLocationCoordinator,
              liveLocationCoordinator.canShare,
              liveLocationCoordinator.wired
        else {
            cancelPendingSingleSessionStart()
            routes = routes.opening(.liveLocation)
            return
        }
        let vehicleId = pendingStartVehicleId
        let identity = signedInUid
        cancelPendingSingleSessionStart()
        let command = SingleSessionCommand.starting(at: .now)
        pendingSessionCommand = command
        sessionCommandTask = Task {
            let result = await liveLocationCoordinator.startSharing(vehicleId: vehicleId)
            await finishSessionCommand(
                result,
                command: command,
                identity: identity,
                coordinator: liveLocationCoordinator
            )
        }
    }

    private func stopSingleSession(expectedStationaryPromptID: UUID? = nil) {
        guard pendingSessionCommand == nil, let liveLocationCoordinator else { return }
        sessionActionError = false
        let identity = signedInUid
        pendingSessionCommand = .stopping
        sessionCommandTask = Task {
            if let expectedStationaryPromptID,
               liveLocationCoordinator.stationaryPromptID != expectedStationaryPromptID {
                clearSessionCommand()
                return
            }
            let result = await liveLocationCoordinator.stopSharing()
            await finishSessionCommand(
                result,
                command: .stopping,
                identity: identity,
                coordinator: liveLocationCoordinator
            )
        }
    }

    private func finishSessionCommand(
        _ result: LiveCommandResult,
        command: SingleSessionCommand,
        identity: String?,
        coordinator: LiveLocationCoordinator
    ) async {
        guard !Task.isCancelled,
              identity == signedInUid,
              coordinator === liveLocationCoordinator,
              pendingSessionCommand == command
        else { return }

        switch result {
        case .failed:
            pendingSessionCommand = nil
            sessionCommandTask = nil
            sessionActionError = true
        case .busy:
            pendingSessionCommand = nil
            sessionCommandTask = nil
        case .success:
            if command.isReconciled(isSharing: coordinator.isSharing) {
                clearSessionCommand()
                return
            }
            // A successful callable normally echoes through RTDB immediately.
            // Bound the optimistic lock so a lost listener event cannot leave
            // Create/Stop disabled for the rest of the signed-in session.
            do {
                try await Task.sleep(for: .seconds(15))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  identity == signedInUid,
                  coordinator === liveLocationCoordinator,
                  pendingSessionCommand == command
            else { return }
            pendingSessionCommand = nil
            sessionCommandTask = nil
            sessionActionError = true
        }
    }

    private func cancelPendingSingleSessionStart() {
        pendingSingleSessionStart = false
        pendingStartVehicleId = nil
    }

    private func cancelPendingCreateAction() {
        cancelPendingSingleSessionStart()
        pendingConvoyCreate = false
        pendingConvoyVehicleId = nil
    }

    private func clearSessionCommand() {
        sessionCommandTask?.cancel()
        sessionCommandTask = nil
        pendingSessionCommand = nil
    }

    private func releaseStartDrivingGarage() {
        startDrivingGarage = nil
    }

    private var initialMapPermissionEligible: Bool {
        signedInUid != nil && mapHomeChromeVisible && scenePhase == .active
            && locationPermissionCoordinator != nil && !initialMapExplanationShown
            && whatsNewCoordinator.announcement == nil && !showStartDriving
    }

    private var permissionPromptIsPresented: Binding<Bool> {
        Binding(
            get: {
                (initialMapPermissionPrompt || pendingSingleSessionStart || pendingConvoyCreate)
                    && (locationPermissionCoordinator?.state == .rationale
                        || locationPermissionCoordinator?.state == .deniedNeedsSettings)
            },
            set: { _ in }
        )
    }

    @MainActor
    private func wireFeatures() async {
        let uid = signedInUid
        let eventChatEnabled = ChatFeatureGate.eventChatEnabled(
            flags: featureFlags,
            access: access
        )
        let channelAndDirectChatEnabled = ChatFeatureGate.channelAndDirectChatEnabled(
            access: access
        )

        if pendingCreateIntent?.belongs(to: uid) == false {
            pendingCreateIntent = nil
        }

        showStartDriving = false
        cancelPendingCreateAction()
        clearSessionCommand()
        sessionActionError = false

        // Remove a conversation built for the previous identity before doing
        // any asynchronous flag work. If Chat was opened from a parent hub,
        // return to that hub; otherwise close the route entirely.
        while routes.current == .chat || routes.current == .memberProfile {
            routes = routes.poppingOne()
        }
        dmTarget = nil
        dmCoordinator = nil
        memberProfileTarget = nil
        if routes.current == .convoys { routes = routes.poppingOne() }
        convoyEndSessionCoordinator?.stop()
        convoyEndSessionCoordinator = nil
        convoyManagementCoordinator = nil
        convoyAwareness.sync(convoy: nil, repository: nil, currentUid: nil)
        nearbyLive.deactivate()
        nearbyWaveCoordinator?.sharingEnded()
        nearbyWaveCoordinator = nil
        groupDriveMapUids = []
        convoyReactionCoordinator?.sync(convoyId: nil)
        convoyReactionCoordinator = nil
        convoyFollowMeCoordinator?.stop()
        convoyFollowMeCoordinator = nil
        liveLocationRepository = nil
        convoyCreateCoordinator = nil
        incidentMapCoordinator?.stop()
        incidentMapCoordinator = nil
        roadCameraCoordinator?.stop()
        roadCameraCoordinator = nil
        billboardsCoordinator?.stop()
        billboardsCoordinator = nil
        mapSurface.setBillboardMarkers([])
        wireBillboards()
        convoyCreateVehicleId = nil
        convoyCreateReturnsToList = false
        selectedConvoyId = nil
        liveLocationCoordinator?.shutdown()
        liveLocationCoordinator = nil
        driveRecordingCoordinator?.reset()
        driveRecordingCoordinator = nil
        startDrivingGarage = nil
        crownHuntComposition?.mapCoordinator?.stop()
        crownHuntComposition?.perkMapCoordinator?.stop()
        crownHuntComposition = nil
        partnersCoordinator?.clearSensitiveOfferState()
        partnersCoordinator = nil
        clubsCoordinator?.stop()
        clubsCoordinator = nil
        clubDeepLinkID = nil
        savedPlacesCoordinator = nil
        navSearchOpen = false
        dismissMapReading()
        openTicketsCoordinator?.stop()
        feedbackCoordinator = nil
        openTicketsCoordinator = nil
        partnerApplicationCoordinator = nil
        partnerCompanyDestination = nil

        navigationDestination = nil
        let friends = FirebaseFriendsRepository.createIfAvailable().map { SessionFriends($0) }
        sessionGarage = GarageCoordinator(
            repository: FirebaseVehiclesRepository.createIfAvailable(),
            subscriptionRepository: FirebaseSubscriptionStateRepository.createIfAvailable(),
            uid: uid
        )
        sessionHistory = DriveHistoryCoordinator(repository: FirebaseDriveHistoryRepository.createIfAvailable())
        sessionPoints = PointsCoordinator(repository: FirebasePointsRepository.createIfAvailable(), uid: uid)
        let conversations = FirebaseConversationsRepository.createIfAvailable()
        let notifications = FirebaseNotificationsRepository.createIfAvailable()
        notificationsAvailable = notifications != nil && uid != nil
        clubChatCoordinator?.stop()
        clubChatCoordinator = uid.map { ClubChatCoordinator(repository: FirebaseClubChatRepository.createIfAvailable(uid: $0), uid: $0) }
        if locationPermissionCoordinator == nil {
            #if DEBUG
            let provider: any LocationProvider
            if ConfiglessLiveSessionFixture.isEnabled {
                provider = ConfiglessLiveLocationProvider()
            } else {
                provider = locationProvider
            }
            #else
            let provider = locationProvider
            #endif
            let permissionCoordinator = LocationPermissionCoordinator(provider: provider)
            permissionCoordinator.start()
            locationPermissionCoordinator = permissionCoordinator
        }
        if let uid {
            let clubs = ClubsCoordinator(repository: FirebaseClubsRepository.createIfAvailable(uid: uid), friendsRepository: friends)
            clubs.start(autoLoad: false)
            clubsCoordinator = clubs
        }
        friendsRepository = friends
        conversationsRepository = conversations
        let incidentMap = IncidentMapCoordinator(
            incidentRepository: FirebaseIncidentRepository.createIfAvailable(),
            policeRepository: FirebasePoliceRepository.createIfAvailable(),
            currentUid: uid, alertDefaults: .standard
        )
        incidentMap.setTrafficAlertsEnabled(mapLayerPreferences.trafficAlertsEnabled)
        incidentMap.setIncidentMaxAge(mapLayerPreferences.incidentMaxAge)
        incidentMapCoordinator = incidentMap
        roadCameraCoordinator = RoadCameraMapCoordinator(repository:
            FirebaseRoadCameraRepository.createIfAvailable().map { CachedRoadCameraRepository(upstream: $0) })
        let eventChat = eventChatEnabled
            ? FirebaseEventChatRepository.createIfAvailable() : nil
        eventsCoordinator?.stop()
        mapSurface.setEventMarkers([])
        eventsCoordinator = FirebaseEventsRepository.createIfAvailable().map {
            EventsCoordinator(
                repository: $0,
                eventChatRepository: eventChat,
                groupDriveRepository: FirebaseGroupDriveRepository.createIfAvailable(),
                locationProvider: locationProvider,
                subscriptionRepository: FirebaseSubscriptionStateRepository.createIfAvailable()
            )
        }
        leaderboardCoordinator = LeaderboardCoordinator(
            repository: FirebaseLeaderboardRepository.createIfAvailable()
        )
        partnersCoordinator = FirebasePartnersRepository.createIfAvailable().map {
            PartnersCoordinator(
                repository: $0,
                subscriptionRepository: FirebaseSubscriptionStateRepository.createIfAvailable(),
                uid: uid,
                access: access
            )
        }
        let notificationSettingsRepository =
            FirebaseNotificationSettingsRepository.createIfAvailable()
        notificationSettingsAvailable = notificationSettingsRepository != nil && uid != nil
        blockedUsersAvailable = FirebaseBlockingRepository.createIfAvailable() != nil && uid != nil
        feedbackCoordinator = FeedbackCoordinator(
            repository: FirebaseFeedbackRepository.createIfAvailable()
        )
        openTicketsCoordinator = OpenTicketsCoordinator(
            repository: FirebaseOpenTicketsRepository.createIfAvailable()
        )
        partnerApplicationCoordinator = FirebasePartnerApplicationRepository.createIfAvailable().map {
            PartnerApplicationCoordinator(repository: $0)
        }
        notificationsCoordinator = NotificationsInboxCoordinator(
            repository: notifications,
            uid: uid,
            errorReporter: diagnostics.clientErrorReporter
        )
        notificationSettingsCoordinator = NotificationSettingsCoordinator(
            repository: notificationSettingsRepository,
            uid: uid
        )
        if let uid, !uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let searchClient: AddressSearchClient
            if let token = MapboxConfiguration.accessToken() {
                searchClient = MapboxAddressSearchClient(
                    token: token,
                    language: Locale.current.language.languageCode?.identifier ?? "sv"
                )
            } else {
                searchClient = UnavailableAddressSearchClient()
            }
            savedPlacesCoordinator = SavedPlacesCoordinator(
                store: ProtectedFileSavedPlacesStore(uid: uid),
                searchClient: searchClient
            )
        } else {
            let store = TransientSavedPlacesStore()
            let searchClient: AddressSearchClient
            #if DEBUG
            if ConfiglessPlaceSearchFixture.isEnabled {
                store.save(ConfiglessPlaceSearchFixture.savedPlaces)
                searchClient = ConfiglessPlaceSearchClient()
            } else { searchClient = UnavailableAddressSearchClient() }
            #else
            searchClient = UnavailableAddressSearchClient()
            #endif
            savedPlacesCoordinator = SavedPlacesCoordinator(
                store: store,
                searchClient: searchClient
            )
        }
        privacySettingsCoordinator = PrivacySettingsCoordinator(
            repository: FirebasePrivacySettingsRepository.createIfAvailable(),
            uid: uid
        )
        friendsCoordinator = friends.map {
            FriendsCoordinator(
                repository: $0,
                pointsRepository: FirebaseFriendPointsRepository.createIfAvailable()
            )
        }
        conversationsCoordinator = nil
        if channelAndDirectChatEnabled, let conversations, let uid {
            conversationsCoordinator = ConversationsCoordinator(
                repository: conversations,
                blockVisibility: FirebaseBlockVisibilityRepository.createOrEmpty(),
                uid: uid
            )
        }
        var convoyChatRepository = channelAndDirectChatEnabled
            ? FirebaseConvoyChatRepository.createIfAvailable() : nil
        var convoyManagementRepository = FirebaseConvoyManagementRepository.createIfAvailable()
        #if DEBUG
        if ConfiglessConvoyDockFixture.isEnabled {
            convoyChatRepository = ConfiglessConvoyDockFixture.chat
            convoyManagementRepository = ConfiglessConvoyDockRepository()
        }
        #endif
        chatHubCoordinator = ChatHubCoordinator(
            communityRepository: channelAndDirectChatEnabled
                ? CommunityChatRepositoryFactory.make() : nil,
            convoyRepository: convoyChatRepository,
            chatRepliesEnabled: featureFlags.isEnabled(.chatReplies)
        )
        // A cold-start push can arrive before asynchronous feature composition
        // installs the DM repository. Retry now that every destination has its
        // required coordinator instead of losing the one-shot handoff.
        openPendingPushDeepLink()
        let convoyManagement = ConvoyManagementCoordinator(
            repository: convoyManagementRepository
        )
        convoyManagementCoordinator = convoyManagement
        convoyReactionCoordinator = FirebaseConvoyReactionRepository.createIfAvailable().map { repository in
            ConvoyReactionCoordinator(
                repository: repository,
                onPoliceSent: { [incidentMap] in
                    _ = await incidentMap.reportPoliceAtCurrentLocation(
                        source: "convoy",
                        surfaceError: false
                    )
                }
            )
        }
        convoyFollowMeCoordinator = FirebaseConvoyFollowMeRepository.createIfAvailable().map {
            ConvoyFollowMeCoordinator(repository: $0)
        }

        let liveRepository: LiveLocationRepository?
        let liveProvider: any LocationProvider
        let recordingProvider: any LocationProvider
        let recordingRepository: DriveRecordingRepository?
        #if DEBUG
        if ConfiglessLiveSessionFixture.isEnabled {
            liveRepository = ConfiglessLiveSessionFixture.repository
            liveProvider = ConfiglessLiveLocationProvider()
            recordingProvider = ConfiglessLiveLocationProvider()
            recordingRepository = ConfiglessDriveRecordingRepository()
        } else {
            liveRepository = FirebaseLiveLocationRepository.createIfAvailable()
            liveProvider = liveLocationProvider
            recordingProvider = driveLocationProvider
            recordingRepository = FirebaseDriveRecordingRepository.createIfAvailable()
        }
        #else
        liveRepository = FirebaseLiveLocationRepository.createIfAvailable()
        liveProvider = liveLocationProvider
        recordingProvider = driveLocationProvider
        recordingRepository = FirebaseDriveRecordingRepository.createIfAvailable()
        #endif
        liveLocationRepository = liveRepository
        if let repository = FirebaseNearbyWaveRepository.createIfAvailable() {
            nearbyWaveCoordinator = NearbyWaveCoordinator(repository: repository)
        }
        let liveLocation = LiveLocationCoordinator(
            repository: liveRepository,
            provider: liveProvider,
            canShare: FeatureGate.isAvailable(
                flags: featureFlags,
                flag: .liveLocation,
                memberGated: false,
                access: access
            ),
            onStationaryPromptChanged: LiveStationaryNotifications.update,
            beginAutomaticStop: LiveStationaryNotifications.beginStop
        )
        LiveStationaryNotifications.coordinator = liveLocation
        // Observe the own session from the shell so a flag-disabled feature
        // can still reveal its control when an existing session needs Stop or
        // Hide access. Starting this listener does not request GPS permission.
        liveLocation.start()
        liveLocationCoordinator = liveLocation
        let driveJournal = uid.flatMap { FileDriveRecordingJournal(ownerId: $0) }
        driveRecordingCoordinator = DriveRecordingCoordinator(
            repository: recordingRepository,
            provider: recordingProvider,
            journal: driveJournal,
            uploadSpool: driveJournal?.routeUploadSpool
        )
        if let recording = driveRecordingCoordinator {
            convoyEndSessionCoordinator = ConvoyEndSessionCoordinator(
                repository: FirebaseConvoyManagementRepository.createIfAvailable(),
                live: liveLocation, recording: recording,
                localExit: { convoyManagement.locallyExitedConvoyIds.contains($0) },
                pendingExit: { convoyManagement.pendingExitConvoyIds.contains($0) }
            )
        }
        if pendingCreateIntent?.belongs(to: uid) == true {
            pendingCreateIntent = nil
            presentSingleSessionAction(using: liveLocation)
        }

        // Convoy discovery is independent of the map's live-session wiring.
        // Load it last so a slow callable cannot delay location controls.
        notificationsCoordinator?.observe()
        await pushNotifications.refreshPermissionState()
        if uid == signedInUid, pushNotifications.permissionState == .notDetermined,
           notificationsAvailable {
            await pushNotifications.requestPermission()
        }
        await convoyManagement.load()
        // The shell may have disappeared (restriction/sign-out) or switched
        // identities while the callable was suspended. Its onDisappear path
        // has already stopped exact-location/background recording; never let
        // this stale continuation reconcile and start it again.
        guard !Task.isCancelled, uid == signedInUid else { return }
        reconcileDriveRecording()
        await wireCrownHunt()
    }

    @MainActor
    private func wireCrownHunt() async {
        let uid = signedInUid
        let composition = await CrownHuntComposition.live(
            uid: uid,
            passesMemberGate: MemberGating.allows(access: access),
            featureFlags: featureFlags,
            locationProvider: locationProvider
        )
        guard !Task.isCancelled, uid == signedInUid else { return }
        composition.mapCoordinator?.setLayerVisible(mapLayerPreferences.crownHuntVisible)
        crownHuntComposition = composition
    }

    @MainActor
    private func wireBillboards() {
        billboardsCoordinator?.stop()
        billboardsCoordinator = nil
        mapSurface.setBillboardMarkers([])
        guard signedInUid != nil,
              FeatureGate.isAvailable(
                flags: featureFlags,
                flag: .digitalBillboards,
                memberGated: false,
                access: access
              ) else { return }
        let coordinator = BillboardsCoordinator(
            repository: FirebaseBillboardsRepository.createIfAvailable()
        )
        billboardsCoordinator = coordinator
        coordinator.start()
    }

    @MainActor
    private func applyChatFeatureGate() {
        let eventChatEnabled = ChatFeatureGate.eventChatEnabled(
            flags: featureFlags,
            access: access
        )
        let channelChatEnabled = ChatFeatureGate.channelAndDirectChatEnabled(access: access)
        chatHubCoordinator = ChatHubCoordinator(
            communityRepository: channelChatEnabled
                ? CommunityChatRepositoryFactory.make() : nil,
            convoyRepository: channelChatEnabled
                ? FirebaseConvoyChatRepository.createIfAvailable() : nil,
            chatRepliesEnabled: featureFlags.isEnabled(.chatReplies)
        )
        // Keep the loaded events list and its listener, but replace the
        // repository captured by future detail routes. The view identity key
        // above resets an already-open detail/chat destination.
        eventsCoordinator?.updateEventChatRepository(
            eventChatEnabled ? FirebaseEventChatRepository.createIfAvailable() : nil
        )
    }

    private var driveSummaryIsPresented: Binding<Bool> {
        Binding(
            get: { driveRecordingCoordinator?.state.presentsSummary == true },
            set: { _ in }
        )
    }

    private var convoyEndChoicePresented: Binding<Bool> {
        Binding(get: {
            convoyEndSessionCoordinator?.presentsChoice == true
                && convoyEndSessionCoordinator?.commandFailed != true
        }, set: { _ in })
    }

    private var convoyEndCommandFailurePresented: Binding<Bool> {
        Binding(get: { convoyEndSessionCoordinator?.commandFailed == true },
                set: { if !$0 { convoyEndSessionCoordinator?.commandFailed = false } })
    }

    private func reconcileDriveRecording() {
        guard let liveLocationCoordinator, liveLocationCoordinator.hasReceivedSessionSnapshot else { return }
        let session = liveLocationCoordinator.session
        convoyEndSessionCoordinator?.update(session: session, context: session.map(driveRecordingContext))
    }

    private func driveRecordingContext(_ session: LiveSessionInfo) -> DriveRecordingContext {
        let convoy = session.convoyId.flatMap { id in
            convoyManagementCoordinator?.snapshot?.convoys.first { $0.convoyId == id }
        }
        let members = convoy?.acceptedMembers.compactMap { member -> ConvoyDriveMember? in
            guard member.uid != signedInUid else { return nil }
            return ConvoyDriveMember(
                uid: member.uid,
                displayName: member.displayName,
                avatarPath: nil
            )
        } ?? []
        return DriveRecordingContext(
            sourceSessionId: session.sessionId,
            vehicleId: session.vehicleId,
            carImagePath: session.carImagePath,
            convoyMembers: members,
            expiresAt: session.expiresAt
        )
    }

    private var signedInDisplayName: String? {
        if case .signedIn(_, let displayName) = session.state {
            return displayName
        }
        return nil
    }

    private var currentMapCenter: MapPoint? {
        mapSurface.cameraSnapshot.map {
            MapPoint(longitude: $0.longitude, latitude: $0.latitude)
        }
    }

    private var epicLocationSubscriptionKey: String {
        "\(signedInUid ?? "")|\(scenePhase)|\(locationProvider.authorization)|\(String(describing: epicLocationEnabled))|\(access.isRestricted)"
    }

    private func observeEpicNotificationLocation() async {
        guard signedInUid != nil, !access.isRestricted,
              let repository = FirebaseNotificationsRepository.createIfAvailable() else { return }
        if epicLocationEnabled == false || !locationProvider.authorization.isAuthorized {
            try? await repository.updateEpicLocation(nil)
            return
        }
        guard epicLocationEnabled == true, scenePhase == .active else { return }
        while !Task.isCancelled {
            // Release this feature's positioning demand before uploading/sleeping.
            // Chat and settings must not leave the GPS running for five minutes.
            let fix = await locationProvider.freshFix()
            guard !Task.isCancelled else { return }
            if let fix { try? await repository.updateEpicLocation(fix) }
            do { try await Task.sleep(for: .seconds(300)) }
            catch { return }
        }
    }

    private var savedPlacesLocationSubscriptionKey: String {
        let needed = addressSearchPresented || routes.current == .savedPlaces
        return "\(needed)|\(locationProvider.authorization)"
    }

    private func observeSavedPlacesLocation() async {
        savedPlacesProximity = nil
        guard (addressSearchPresented || routes.current == .savedPlaces),
              locationProvider.authorization.isAuthorized
        else { return }
        let stream = locationProvider.fixes()
        let point = await withTaskGroup(of: MapPoint?.self) { group in
            group.addTask {
                for await fix in stream {
                    let point = MapPoint(longitude: fix.longitude, latitude: fix.latitude)
                    if SavedPlacesPolicy.isValid(point: point) { return point }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(3))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard !Task.isCancelled, let point else { return }
        savedPlacesProximity = point
        if let savedPlacesCoordinator, !savedPlacesCoordinator.query.isEmpty {
            savedPlacesCoordinator.updateQuery(savedPlacesCoordinator.query, proximity: point)
        }
    }

    private func showPlaceOnMap(_ place: PlaceSuggestion) {
        guard SavedPlacesPolicy.isValid(point: place.point) else { return }
        dismissMapReading()
        billboardsCoordinator?.dismiss()
        savedPlacesCoordinator?.clearSearch()
        navSearchOpen = false
        selectedTab = .map
        mapSurface.centerOn(place.point)
        mapReadingSelection = .place(place)
    }

    private func navigateToPlace(_ place: PlaceSuggestion) {
        guard SavedPlacesPolicy.isValid(point: place.point) else { return }
        navigationDestination = place
    }

    private func closeAddressSearch() {
        savedPlacesCoordinator?.clearSearch()
        navSearchOpen = false
    }

    private func submitMapCenterIncident() {
        guard let incidentMapCoordinator,
              let type = incidentMapCoordinator.pendingMapReportType,
              let point = currentMapCenter else { return }
        incidentMapCoordinator.cancelMapSelection()
        Task { await incidentMapCoordinator.report(type, at: point) }
    }

    private var roadCameraLifecycleKey: String {
        "\(signedInUid ?? "unavailable")|\(roadDataActive)|\(roadCameraCoordinator != nil)|"
            + mapLayerPreferences.cameraLayers.map(\.rawValue).sorted().joined(separator: ",")
    }

    private var incidentMapLifecycleKey: String {
        "\(signedInUid ?? "unavailable")|\(incidentMapCoordinator == nil ? "off" : "on")|\(roadDataActive)"
    }

    private func updateCrownMapLocation(_ coordinator: CrownHuntMapCoordinator) {
        // Perk deployment also uses the current fix while crown markers are hidden.
        if mapLayerPreferences.crownHuntVisible || crownHuntComposition?.perkMapCoordinator?.isAvailable == true {
            coordinator.start()
        } else {
            coordinator.stop()
        }
    }

    private var crownMapLifecycleKey: String {
        [
            signedInUid ?? "unavailable",
            crownHuntComposition?.mapCoordinator.map { String(describing: ObjectIdentifier($0)) } ?? "off",
            foregroundMapWorkActive ? "active" : "inactive"
        ].joined(separator: "|")
    }

    private var incidentMapRefreshKey: String {
        let camera = mapSurface.cameraSnapshot
        return [
            incidentMapLifecycleKey,
            camera.map { "\($0.latitude)|\($0.longitude)|\($0.zoom)" } ?? "no-camera"
        ].joined(separator: "|")
    }

    private var crownMapRefreshKey: String {
        let camera = mapSurface.cameraSnapshot
        return [
            crownMapLifecycleKey,
            String(mapLayerPreferences.crownHuntVisible),
            camera.map { "\($0.latitude)|\($0.longitude)|\($0.zoom)" } ?? "no-camera"
        ].joined(separator: "|")
    }

    private var crownPerkMenuIsPresented: Binding<Bool> {
        Binding(
            get: { crownHuntComposition?.perkMapCoordinator?.menuPresented == true },
            set: { crownHuntComposition?.perkMapCoordinator?.menuPresented = $0 }
        )
    }

    private var incidentReportIsPresented: Binding<Bool> {
        Binding(
            get: { incidentMapCoordinator?.reportSheetPresented == true },
            set: { incidentMapCoordinator?.reportSheetPresented = $0 }
        )
    }

    private var incidentFeedbackIsPresented: Binding<Bool> {
        Binding(
            get: {
                incidentMapCoordinator?.feedback != nil
            },
            set: { if !$0 { incidentMapCoordinator?.clearFeedback() } }
        )
    }

    private var incidentFeedbackTitle: LocalizedStringKey {
        guard let feedback = incidentMapCoordinator?.feedback else {
            return "incidents.reportError"
        }
        switch feedback {
        case .success(let key), .error(let key): return LocalizedStringKey(key)
        }
    }

    private var signedInUid: String? {
        authenticatedUid
    }

    private var crownFeatureWiringKey: String {
        [
            signedInUid ?? "unavailable",
            String(featureFlags.isEnabled(.liveLocation)),
            String(featureFlags.isEnabled(.crownHunt)),
            String(featureFlags.isEnabled(.crownHuntSpawn)),
            String(featureFlags.isEnabled(.crownHuntPerks)),
            String(featureFlags.isEnabled(.crownHuntLiveShareScoring)),
            String(MemberGating.allows(access: access))
        ].joined(separator: "|")
    }

    private var chatFeatureWiringKey: String {
        "\(featureFlags.isEnabled(.chat))|\(featureFlags.isEnabled(.chatReplies))|\(access.isRestricted)"
    }

    private var billboardFeatureWiringKey: String {
        "\(signedInUid ?? "unavailable")|\(featureFlags.isEnabled(.digitalBillboards))|\(access.isRestricted)"
    }

    private var foregroundMapWorkActive: Bool {
        ShellMapHost.foregroundMapWorkActive(
            cover: mapCover,
            sceneIsActive: scenePhase == .active
        )
    }

    private var eventChatFeatureWiringKey: String {
        String(ChatFeatureGate.eventChatEnabled(flags: featureFlags, access: access))
    }

    private var liveLocationFeatureEnabled: Bool {
        #if DEBUG
        if ConfiglessLiveSessionFixture.isEnabled { return true }
        #endif
        return crownHuntComposition?.flags.liveLocationEnabled == true
    }

    private var liveClubBadgeViewerID: String? {
        guard liveLocationFeatureEnabled, foregroundMapWorkActive else { return nil }
        return signedInUid
    }

    private var liveClubBadgeRosterKey: String {
        "\(liveClubBadgeViewerID ?? "")|\(nearbyDrawnUIDs.union(convoyDrawnUIDs).sorted().joined(separator: ","))"
    }

    private var memberProfileViewerUid: String? {
        #if DEBUG
        if ConfiglessLiveSessionFixture.isEnabled { return ConfiglessLiveSessionFixture.selfUid }
        #endif
        return signedInUid
    }

    private var partnerStatsEntryAvailable: Bool {
        ShellNavigation.partnerStatsEntryAvailable(
            flags: featureFlags,
            access: access,
            repositoryAvailable: privacySettingsCoordinator?.isAvailable == true
        )
    }

    private var convoyAwarenessTargetConvoy: ConvoyItem? {
        guard liveLocationFeatureEnabled else { return nil }
        return convoyManagementCoordinator?.activeConvoy
    }

    private var convoyAwarenessSubscriptionKey: String {
        guard let convoy = convoyAwarenessTargetConvoy else {
            return "disabled|\(signedInUid ?? "")"
        }
        return "enabled|\(convoy.convoyId)|\(convoy.livePositionUids.sorted().joined(separator: ","))|\(signedInUid ?? "")"
    }

    private var nearbyLiveShouldRun: Bool {
        liveLocationFeatureEnabled
            && selectedTab == .map
            && mapCover == .none
            && scenePhase == .active
            && liveLocationRepository != nil
            && signedInUid != nil
    }

    private var nearbyLiveExcludedUids: Set<String> {
        Set(convoyAwarenessTargetConvoy?.livePositionUids ?? [])
    }

    private var nearbyWaveUid: String? {
        guard nearbyLiveShouldRun, liveLocationCoordinator?.isSharing == true,
              nearbyWaveCoordinator != nil else { return nil }
        return signedInUid
    }

    private var standaloneWaveUid: String? {
        guard let uid = nearbyWaveUid, groupDriveMapUids.isEmpty,
              !nearbyLiveExcludedUids.contains(uid) else { return nil }
        return uid
    }

    private func nearbyWaveRange(at now: Date) -> NearbyWaveRange? {
        guard let uid = nearbyWaveUid, groupDriveMapUids.isEmpty,
              let discovery = nearbyLive.discoverySessions else { return nil }
        // Reuse the convoy's own RTDB marker when that listener is already active.
        let convoyUids = nearbyLiveExcludedUids
        let origin = convoyUids.contains(uid)
            ? convoyAwareness.ownPoint(now: now) : nearbyWaveCoordinator?.ownPoint(uid: uid, now: now)
        guard let origin else { return nil }
        return NearbyWaveRange(
            origin: origin,
            markers: nearbyLive.visibleMarkers(at: now),
            discovery: discovery.filter { $0.uid != uid && !convoyUids.contains($0.uid) }
        )
    }

    private var nearbyLiveTaskKey: String {
        #if DEBUG
        if ConfiglessLiveSessionFixture.isEnabled {
            return "fixture|\(selectedTab)|\(String(describing: routes.current))|\(scenePhase)"
        }
        #endif
        return "\(nearbyLiveShouldRun)|\(signedInUid ?? "")|\(groupDriveMapUids.joined(separator: ","))"
    }

    private func showGroupDriveOnMap(_ participantUids: [String]) {
        nearbyLive.deactivate()
        var seen = Set<String>()
        groupDriveMapUids = participantUids.filter {
            !$0.isEmpty && seen.insert($0).inserted
        }
        routes = .empty
        selectedTab = .map
    }

    private func closeGroupDriveMap() {
        nearbyLive.deactivate()
        groupDriveMapUids = []
    }

    /// Reactions follow the same map-chrome gate as Android: listen only while
    /// the map home is unobscured and an accepted, non-ended convoy owns the bar.
    private var convoyReactionTargetId: String? {
        ConvoyReactionSubscription.targetConvoyId(
            mapIsUncovered: mapCover == .none,
            activeConvoyId: convoyManagementCoordinator?.activeConvoy?.convoyId,
            appIsActive: scenePhase == .active
        )
    }

    private var convoyReactionSubscriptionKey: String {
        "\(convoyReactionCoordinator != nil)|\(convoyReactionTargetId ?? "")"
    }

    private var convoyFollowMeSubscriptionKey: String {
        let convoy = convoyManagementCoordinator?.activeConvoy
        let members = convoy?.acceptedMembers.map(\.uid).sorted().joined(separator: ",") ?? ""
        return "\(convoyFollowMeCoordinator != nil)|\(convoy?.convoyId ?? "")|\(members)|\(signedInUid ?? "")"
    }

    private func syncFollowMe() {
        convoyFollowMeCoordinator?.sync(
            convoy: convoyManagementCoordinator?.activeConvoy,
            currentUid: signedInUid,
            positions: convoyAwareness.positions,
            surface: mapSurface
        )
    }

    private func applyConvoyFocus() {
        let hasConvoyContext = convoyAwarenessTargetConvoy != nil
        mapSurface.setConvoyFit(
            points: convoyAwareness.fitPoints(),
            focusEnabled: convoyAwareness.focusMode == .convoy,
            userPoint: convoyAwareness.ownPoint(),
            followSelfEnabled: hasConvoyContext
        )
    }
}

private extension View {
    func eraseToAnyView() -> AnyView { AnyView(self) }
}

private struct DmRouteTarget: Equatable, Sendable {
    let uid: String
    let displayName: String?
}

/// The inherited visibility is source-, route-, tab- and scene-aware. It keeps
/// source/detail identity while pausing the adapter behind an opaque child.
private struct ShellDriverFeed: View {
    @Environment(\.chatReadingActive) private var readingActive
    let uid: String?

    var body: some View {
        DriverFeedScreen(
            uid: uid,
            strings: DriverFeedStrings(lookup: { key in
                Bundle.main.localizedString(forKey: key, value: nil, table: nil)
            }),
            isActive: readingActive
        )
    }
}

private struct MemberProfileRouteTarget: Equatable, Sendable {
    let uid: String
    let displayName: String?
}

extension ShellTab {
    /// Localized tab title. Keys live in the generated `Localizable.xcstrings`
    /// and are the same semantic names as `contracts/localization`
    /// (`shell.tabMap` …) — see `apps/ios/scripts/generate-strings.mjs`.
    var title: LocalizedStringKey { LocalizedStringKey(titleKey) }

    var titleKey: String {
        switch self {
        case .map: "shell.tabMap"
        case .history: "shell.moreDrives"
        case .chat: "shell.tabChat"
        case .create: "shell.tabCreate"
        case .social: "shell.tabSocial"
        case .garage: "shell.tabGarage"
        }
    }

    var systemImage: String {
        switch self {
        case .map: "map"
        case .history: "clock"
        case .chat: "bubble.left.and.bubble.right"
        case .create: "plus.circle"
        case .social: "person.2"
        case .garage: "car"
        }
    }

    var accessibilityID: String {
        switch self {
        case .map: "map"
        case .history: "history"
        case .chat: "chat"
        case .create: "create"
        case .social: "social"
        case .garage: "garage"
        }
    }
}

#Preview {
    // Config-less session: the bare shell, no profile entry.
    ShellView(
        session: AuthSession(repository: nil),
        authenticatedUid: nil,
        access: .unrestrictedCommunity,
        featureFlags: .contractDefaults,
        diagnostics: IOSDiagnosticsComposition()
    )
}

private struct InvitationFooterHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The map menu consumes resolved own-profile state, just like Android MapHome.
struct MapProfileAvatar: View {
    let avatarURL: URL?
    let clubBadge: ClubBadge?
    let signedIn: Bool

    var body: some View {
        AsyncImage(url: signedIn ? avatarURL : nil) { avatar in
            AsyncImage(url: signedIn ? clubBadge?.logoURL : nil) { logo in
                MapProfileAvatarContent(
                    avatar: avatar.image, clubBadge: signedIn ? clubBadge : nil,
                    clubLogo: logo.image, signedIn: signedIn
                )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(signedIn
            ? Text("shell.moreProfile") : Text("settingsMenu.title"))
        .accessibilityValue(signedIn ? clubBadge.map {
            String(format: String(localized: "clubBadge.accessibility"), $0.clubName)
        } ?? "" : "")
    }
}

/// Image phases share the same geometry; loading/failure keep visible fallbacks.
struct MapProfileAvatarContent: View {
    let avatar: Image?
    let clubBadge: ClubBadge?
    let clubLogo: Image?
    let signedIn: Bool

    var body: some View {
        ZStack {
            Image(systemName: signedIn ? "person.circle" : "gearshape")
                .font(.system(size: 22))
            if let avatar, signedIn {
                avatar.resizable().scaledToFill()
                    .frame(width: 48, height: 48)
                    .clipShape(Circle())
            }
        }
        .frame(width: 48, height: 48)
        .kccMapControl()
        .overlay(alignment: .topLeading) {
            if let clubBadge, signedIn {
                ZStack {
                    KccTheme.subtle
                    Text(clubBadge.initials)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(KccTheme.text)
                        .lineLimit(1)
                    if let clubLogo {
                        clubLogo.resizable().scaledToFill()
                            .frame(width: 20, height: 20)
                    }
                }
                .frame(width: 20, height: 20)
                .clipShape(Circle())
                .overlay { Circle().strokeBorder(KccTheme.surface, lineWidth: 2) }
                .allowsHitTesting(false)
            }
        }
    }
}


private struct DriverPhotoObstacle: ViewModifier {
    let id: String
    let update: @MainActor (String, CGRect?) -> Void
    func body(content: Content) -> some View {
        content
            // Measurement must not introduce an interactive layer around a
            // control: the surrounding map still owns taps and pans.
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: DriverPhotoObstacleFrameKey.self,
                        value: geometry.frame(in: .global))
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .onPreferenceChange(DriverPhotoObstacleFrameKey.self) { update(id, $0) }
            .onDisappear { update(id, nil) }
    }
}

private struct DriverPhotoObstacleFrameKey: PreferenceKey {
    static var defaultValue: CGRect { .zero }
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}
private extension View {
    func driverPhotoObstacle(_ id: String, update: @escaping @MainActor (String, CGRect?) -> Void) -> some View {
        modifier(DriverPhotoObstacle(id: id, update: update))
    }
}
