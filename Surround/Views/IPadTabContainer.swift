import Combine
import SwiftUI
import UIKit
import Observation

/// The small chrome bridge needed by roots hosted outside SwiftUI's TabView.
@MainActor
@Observable
final class IPadTabContext {
    private(set) var sidebarAvailable = false
    private(set) var sidebarVisible = false
    private(set) var sidebarInsets = EdgeInsets()
    private(set) var physicalHorizontalInsets = EdgeInsets()
    /// The sidebar as the window's SwiftUI chrome reads it: the custom
    /// Activity bar and the host policy's facts. It is the coordinator's
    /// sidebar record a main-queue turn later (shown as the sidebar starts to
    /// show, hidden once its hide completes) and unavailable without a
    /// sidebar. Never `sidebarVisible`, which follows layout a turn late.
    private(set) var activitySidebar = ActivityHostPolicy.Sidebar.unavailable
    /// Whether the container keeps the window's tab bar away, as a screen of
    /// the selected tab asks. The custom Activity bar stays away as long. It
    /// is the coordinator's own record, copied with the sidebar's into every
    /// tab, so after a game the bar never shows before the sidebar's return,
    /// whether Back or a change of tab left it.
    private(set) var isTabBarAway = false
    /// A docked keyboard covers this window, as the coordinator reads each
    /// keyboard notification's end frame against the window
    /// (`ActivityBarHostState.keyboardIsOverWindow`): the custom Activity bar
    /// hides while one does. Not whether the app shows one, which can be
    /// docked under another window.
    private(set) var activityKeyboardOverWindow = false
    /// What this tab's screens ask of the tab bar.
    @ObservationIgnored fileprivate private(set) var requests = IPadTabBarRequests() {
        didSet { if requests.hideTabBar != oldValue.hideTabBar { onTabBarVisibilityChange?() } }
    }
    @ObservationIgnored var onTabBarVisibilityChange: (() -> Void)?
    @ObservationIgnored var onToggleSidebar: (() -> Void)?
    /// This tab's top route shows Game Detail, from its stack's own path:
    /// set as soon as a game is asked for, before the game's first layout.
    @ObservationIgnored private(set) var isGameAskedFor = false
    @ObservationIgnored var onGameAskedForChange: (() -> Void)?

    /// Before iPadOS 27, the sidebar toggle lives in the tab bar; a screen
    /// that hides the tab bar draws its own.
    func toggleSidebar() {
        onToggleSidebar?()
    }

    func setTabBarHidden(_ hidden: Bool, owner: UUID) { requests.setTabBarHidden(hidden, by: owner) }

    func removeTabBarHiddenRequest(owner: UUID) { setTabBarHidden(false, owner: owner) }

    /// From the tab's own stack, as its top route changes; nil is the root.
    /// That a game is asked for goes to the coordinator at once. What the
    /// route means for the tab bar before iPadOS 26 (`IPadTabBarRequests`)
    /// counts a main-queue turn later, outside SwiftUI's update.
    fileprivate func setTopRoute(_ route: StackRoute?) {
        if #unavailable(iOS 26) {
            requests.setTopRoute(route)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                requests.applyTopRoute(hasSidebar: sidebarAvailable)
            }
        }
        let asked = route?.showsGameDetail == true
        guard asked != isGameAskedFor else { return }
        isGameAskedFor = asked
        onGameAskedForChange?()
    }

    fileprivate func update(_ metrics: IPadTabMetrics) {
        sidebarAvailable = metrics.sidebarAvailable
        sidebarVisible = metrics.sidebarVisible
        sidebarInsets = metrics.insets.occlusion
        physicalHorizontalInsets = metrics.insets.physical
    }

    /// Both copies at once, so the custom bar reads them in the same update.
    fileprivate func setActivitySidebar(_ sidebar: ActivityHostPolicy.Sidebar, isTabBarAway isAway: Bool) {
        if isAway != isTabBarAway { isTabBarAway = isAway }
        if sidebar != activitySidebar { activitySidebar = sidebar }
    }

    fileprivate func setActivityKeyboardOverWindow(_ over: Bool) {
        guard over != activityKeyboardOverWindow else { return }
        activityKeyboardOverWindow = over
    }
}

fileprivate struct IPadTabMetrics: Equatable {
    let sidebarAvailable: Bool
    let sidebarVisible: Bool
    let insets: AppSidebarInsets
}

private struct IPadHostBaselineKey: Hashable {
    let root: RootView
    let width: CGFloat
    let height: CGFloat
    let physicalLeft: CGFloat
    let physicalRight: CGFloat
    let rightToLeft: Bool
}

private struct IPadTabContextKey: EnvironmentKey {
    static let defaultValue: IPadTabContext? = nil
}

extension EnvironmentValues {
    /// The window's native tabs; nil outside `IPadTabContainer`, and in a
    /// presented stack.
    var iPadTabContext: IPadTabContext? {
        get { self[IPadTabContextKey.self] }
        set { self[IPadTabContextKey.self] = newValue }
    }
}

extension IPadTabContext {
    /// Before iPadOS 27 the sidebar's toggle lives in the tab bar, so a
    /// screen that hides the tab bar draws its own; iPadOS 27 adds one to
    /// the navigation bar instead.
    fileprivate var screensDrawSidebarToggle: Bool {
        guard sidebarAvailable else { return false }
        if #available(iOS 27.0, *) { return false }
        return true
    }
}

extension View {
    /// The sidebar's toggle, for a screen that hides iPad's tab bar
    /// (`appTabBarHidden(_:)`): a game's page, with Game Detail or without.
    /// Drawn only where the system draws none, and `isShown` says the screen
    /// has its bar's items. `tap` runs the toggle's action, or keeps it from
    /// running.
    func iPadSidebarToggle(isShown: Bool = true, tap: @escaping (() -> Void) -> Void = { $0() }) -> some View {
        modifier(IPadSidebarToggle(isShown: isShown, tap: tap))
    }
}

private struct IPadSidebarToggle: ViewModifier {
    @Environment(\.iPadTabContext) private var tabs
    let isShown: Bool
    let tap: (() -> Void) -> Void

    func body(content: Content) -> some View {
        content.toolbar {
            if isShown, let tabs, tabs.screensDrawSidebarToggle {
                ToolbarItem(placement: .topBarLeading) {
                    Button { tap { tabs.toggleSidebar() } } label: {
                        Label("Toggle sidebar", systemImage: "sidebar.left")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.gameSidebarToggle)
                }
            }
        }
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
/// Native overlay navigation with account rows that open the shared
/// sheet presenter. Each SwiftUI root retains its own navigation stack.
/// It also hosts the window's Activity: the floating bar in UIKit's bottom
/// accessory from iPadOS 26 while the sidebar is hidden or the window is
/// compact, and the Now section in the sidebar's bottom bar.
@available(iOS 18.0, *)
struct IPadTabContainer: UIViewControllerRepresentable {
    @Environment(\.hostedGameCommands) private var gameCommands
    @Environment(\.hostedPageDismiss) private var pageDismiss
    @Environment(\.tabCommandTarget) private var commandTarget
    @Binding var selection: RootView
    let isLoggedIn: Bool
    var messagesBadgeCount = 0
    let onAccountSheet: (AccountSheet) -> Void
    /// Reports a tab's top route from now on
    /// (`NavigationService.reportTopRoute(of:to:)`).
    let reportTopRoute: (RootView, @escaping (StackRoute?) -> Void) -> Void
    let content: (RootView) -> AnyView
    /// The window's registry: its settled place for the selected tab hides
    /// the Activity bar.
    let activityPlaces: ActivityPlaceRegistry
    /// The window's bar state, observed, so each change of it calls the
    /// coordinator's `update(...)`.
    @ObservedObject var activityBar: ActivityBarState
    /// Gives the bar and the Now section the window's environment: MainView's
    /// function, the one its tabs' content goes through.
    let accessoryContent: (AnyView) -> AnyView
    /// Closes the window's Activity popover where the Now section opened it,
    /// as the sidebar it hangs from goes.
    let closeNowSectionPopover: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UITabBarController {
        context.coordinator.persistsSidebarChoice = context.environment.surroundAllowsLocalPersistence
        return context.coordinator.makeController(
            regularWidth: context.environment.horizontalSizeClass == .regular,
            layoutDirection: context.environment.layoutDirection
        )
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        (controller as? IPadTabBarController)?.updateBoardKeys(gameCommands?.wrappedValue, in: commandTarget)
        context.coordinator.persistsSidebarChoice = context.environment.surroundAllowsLocalPersistence
        context.coordinator.update(
            self, regularWidth: context.environment.horizontalSizeClass == .regular,
            layoutDirection: context.environment.layoutDirection
        )
    }

    /// iPadOS 18 keeps the tabs of a tab bar controller that has gone, each
    /// with its screens' controller, and SwiftUI then makes the selected
    /// tab's views anew there (seen on 18.6, not on 26.5 or 27.2). A window
    /// that has closed would so go on drawing that tab's stack, beside the
    /// views of the window as it comes back.
    static func dismantleUIViewController(_ controller: UITabBarController, coordinator: Coordinator) {
        (controller as? IPadTabBarController)?.updateBoardKeys(nil, in: nil)
        coordinator.releaseTabContent()
    }

    @MainActor
    final class Coordinator: NSObject, UITabBarControllerDelegate, UITabBarController.Sidebar.Delegate {
        private var parent: IPadTabContainer
        private weak var controller: IPadTabBarController?
        private var hosts = [RootView: IPadTabHostingController]()
        private var tabs = [RootView: UITab]()
        private var contexts = [RootView: IPadTabContext]()
        private let surroundContent = IPadTabGroupContentController()
        private let ogsContent = IPadTabGroupContentController()
        private var surroundGroup: UITabGroup!
        private var ogsGroup: UITabGroup!
        private var topology: [String] = []
        private var changingTabs = false
        private var regularWidth = false
        private var hiddenHostBaselines = [IPadHostBaselineKey: UIEdgeInsets]()
        private var sidebarTransitionID = UUID()
        private var sidebarTransitionInProgress = false
        private var pendingMetrics: IPadTabMetrics?
        private var deliveredMetrics: IPadTabMetrics?
        private var metricsDeliveryScheduled = false
        /// Where the sidebar sits beside content, the person's choice between
        /// it and the top tab bar. It outlives games and launches.
        private var prefersSidebarHidden = userDefaults[.iPadSidebarHidden] ?? false
        var persistsSidebarChoice = true
        /// The window size at which the open sidebar last sat beside content.
        private var sidebarBesideContentSize: CGSize?
        private var changingSidebar = false
        private var selectingTab = false
        private var revealedByPerson = false
        /// When the app last showed the sidebar again after a game or a
        /// conversation. Before iPadOS 26 the open sidebar's own button stands
        /// where Back was, so another tap on Back closes the sidebar that is
        /// just coming back. UIKit doesn't say what closed it: for a second,
        /// every closing is taken for such a tap, and undone. Someone who
        /// meant to close it has to do it again after that. Nil from iPadOS 26
        /// on, where the button stands at the sidebar's other end.
        private var sidebarReturnBegan: CFTimeInterval?
        /// How long after that a closing is undone, in seconds. Longer in UI
        /// tests: a slow simulator can handle the last of a row of quick taps
        /// long after it was made, and the test would then fail for its pace.
        private let sidebarReturnLasts: CFTimeInterval = SurroundUITestContract.isEnabled ? 4 : 1

        // MARK: The Activity bar's records
        //
        // UIKit's accessory follows these and the window's bar state
        // (`ActivityBarHostState`), never isTabBarHidden, the sidebar's
        // isHidden or a frame. Each changes only outside layout: around
        // setTabBarHidden, as a tab's stack asks for a game, as the sidebar
        // starts to show or its hide completes, a main-queue turn after a
        // keyboard notification, or as the view comes into a window.

        private let accessory = ActivityAccessoryHost(container: .iPadTabContainer)
        /// The Now section's host in the sidebar's bottom bar, made once. It
        /// sizes itself to its content, down to nothing, and its root view is
        /// updated in place.
        private let nowSection = UIHostingController(rootView: AnyView(EmptyView()))
        private weak var subscribedPlaces: ActivityPlaceRegistry?
        private var registrySubscription: AnyCancellable?
        private var keyboardSubscription: AnyCancellable?
        /// The tab-bar state last asked of UIKit: hidden just before
        /// setTabBarHidden(true), shown once setTabBarHidden(false) has
        /// returned and the person's sidebar choice is restored.
        private var requestedTabBar = ActivityTabBarRecord.shown
        /// A setTabBarHidden call runs, or the sidebar's change that belongs
        /// to it. A request made inside their layout waits for both to
        /// return, so the record never changes in between.
        private var tabBarChangeInProgress = false
        private var tabBarRequestWaits = false
        /// The container's view has come into a window: the first set waits
        /// for it.
        private var isInWindow = false
        /// The sidebar as the accessory sees it: shown as it starts to show,
        /// hidden once its hide completes, or at once for a change that
        /// starts no transition. Never the sidebar's isHidden, which already
        /// holds where a slide goes as it starts.
        private var isSidebarRecordShown = false
        /// A sidebar change made here started a transition.
        private var sidebarChangeStartedTransition = false
        /// The show whose animator takes the bar away, until it does.
        private var sidebarClearWaits: UUID?
        private var isKeyboardOverWindow = false
        private var sidebarCopyScheduled = false
        #if DEBUG && MAIN_APP
        private var nowSectionFocusObserver: NSObjectProtocol?
        #endif

        init(_ parent: IPadTabContainer) { self.parent = parent }

        func makeController(regularWidth: Bool, layoutDirection: LayoutDirection) -> UITabBarController {
            let controller = IPadTabBarController()
            self.controller = controller
            controller.view.accessibilityIdentifier = "navigation.container.ipad"
            controller.delegate = self
            controller.mode = .tabSidebar
            controller.sidebar.preferredLayout = .overlap
            // From iPadOS 26, UIKit restores the sidebar's last toggled
            // visibility under this identifier. UI tests start from its default.
            if SurroundUITestContract.isEnabled { controller.customizationIdentifier = UUID().uuidString }
            if prefersSidebarHidden { controller.sidebar.isHidden = true }
            controller.sidebar.delegate = self
            controller.onHorizontalSizeClassChange = { [weak self] in self?.horizontalSizeClassDidChange($0) }
            controller.onLayout = { [weak self] in self?.layoutDidChange() }
            controller.onIsAppearing = { [weak self] in self?.viewIsAppearing() }
            controller.onTransitionCompleted = { [weak self] in self?.sizeTransitionCompleted() }
            controller.onTextSizeChange = { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.readWindowForNowSection() }
            }
            // The bar's environment before any recompute draws it.
            connect()
            keyboardSubscription = SystemPlatformServices.shared.keyboardWillChangeFramePublisher
                // A main-queue turn after each notification, outside the
                // layout it may arrive in.
                .receive(on: DispatchQueue.main)
                .sink { [weak self] notification in self?.keyboardDidChange(notification) }
            for root in RootView.allCases {
                let tabContext = IPadTabContext()
                // From the stack itself, as soon as the container is made. A
                // link can open a game in a tab that was never shown: the
                // Activity bar then goes before the tab comes. When the
                // tab's first view told the container, the bar went inside
                // that view's first layout, and on iPadOS 27.2 SwiftUI took
                // the root it had just laid out for the way back from the
                // game: the tab showed its list, without the link's game.
                parent.reportTopRoute(root) { [weak tabContext] in tabContext?.setTopRoute($0) }
                tabContext.onTabBarVisibilityChange = { [weak self] in self?.applyTabBarVisibility() }
                tabContext.onToggleSidebar = { [weak self] in self?.toggleSidebar() }
                tabContext.onGameAskedForChange = { [weak self] in self?.gameAskedForDidChange(root) }
                contexts[root] = tabContext
                let host = IPadTabHostingController(rootView: hostedContent(root))
                host.onLayout = { [weak self] in self?.measureLayout() }
                hosts[root] = host
                let tab = UITab(title: root == .about ? String(localized: "About") : root.title,
                                image: UIImage(systemName: root.systemImage),
                                identifier: root.rawValue) { _ in host }
                tab.preferredPlacement = isPrimary(root) ? .fixed : .sidebarOnly
                tab.allowsHiding = false
                tab.accessibilityIdentifier = accessibilityIdentifier(root)
                tabs[root] = tab
            }
            surroundGroup = UITabGroup(title: "Surround", image: nil, identifier: "surround.group",
                                      children: []) { [surroundContent] _ in surroundContent }
            surroundGroup.defaultChildIdentifier = RootView.about.rawValue
            ogsGroup = UITabGroup(title: "OGS", image: nil, identifier: "ogs.group",
                                 children: []) { [ogsContent] _ in ogsContent }
            ogsGroup.defaultChildIdentifier = RootView.browser.rawValue
            for group in [surroundGroup!, ogsGroup!] {
                group.preferredPlacement = .fixed
                group.sidebarAppearance = .rootSection
                group.allowsHiding = false
                group.allowsReordering = false
            }
            // Keep Surround as the sidebar section, with its existing About
            // child representing the destination in the top tab bar.
            surroundGroup.preferredPlacement = .sidebarOnly
            tabs[.about]?.preferredPlacement = .fixed
            applyLayoutDirection(layoutDirection)
            applyTabs(regularWidth: regularWidth)
            // Seeded once the tabs are in place: from iPadOS 26 UIKit
            // restores the sidebar itself. No view has read the copies yet.
            seedSidebarRecord(reason: "make", recomputes: false)
            for context in contexts.values {
                context.setActivitySidebar(accessorySidebar, isTabBarAway: requestedTabBar == .hidden)
            }
            // The Now section, in the sidebar's bottom bar on every iPadOS.
            nowSection.sizingOptions = .intrinsicContentSize
            // The sidebar's own insets, but not the keyboard's. A keyboard
            // over the sidebar would otherwise change the section's size,
            // the sidebar would lay its bottom bar out again at that size,
            // which changes how much of it the keyboard covers, and so on
            // without end: the app would stop responding.
            nowSection.safeAreaRegions = .container
            nowSection.view.backgroundColor = .clear
            nowSection.rootView = nowSectionRoot()
            controller.sidebar.bottomBarView = nowSection.view
            #if DEBUG && MAIN_APP
            observeNowSectionFocus()
            #endif
            return controller
        }

        func update(_ parent: IPadTabContainer, regularWidth: Bool, layoutDirection: LayoutDirection) {
            self.parent = parent
            connect()
            applyLayoutDirection(layoutDirection)
            for (root, host) in hosts {
                host.rootView = hostedContent(root)
                tabs[root]?.title = root == .about ? String(localized: "About") : root.title
            }
            tabs[.privateMessages]?.badgeValue = parent.messagesBadgeCount > 0
                ? String(parent.messagesBadgeCount) : nil
            applyTabs(regularWidth: regularWidth)
            nowSection.rootView = nowSectionRoot()
            // The bar state, sign-in or a tab's content changed.
            recomputeAccessory(reason: "update")
        }

        /// Empties the tabs as the container goes. On iPadOS 18, where UIKit
        /// keeps the fixed tabs' controllers, SwiftUI then doesn't make the
        /// selected tab's own views anew. It takes nothing away there, as it
        /// draws no root outside a window: the old screens stay, and a page
        /// over a stack's root is made anew all the same and goes on
        /// following the stack (seen on 18.6).
        func releaseTabContent() {
            for host in hosts.values { host.rootView = AnyView(EmptyView()) }
        }

        /// MainView's inputs; the registry is subscribed to once.
        private func connect() {
            accessory.setEnvironment(parent.accessoryContent)
            guard subscribedPlaces !== parent.activityPlaces else { return }
            subscribedPlaces = parent.activityPlaces
            // Sent after the settled state is stored, a main-queue turn after
            // the screens change.
            registrySubscription = parent.activityPlaces.stateDidChange
                .sink { [weak self] _ in self?.recomputeAccessory(reason: "registry") }
        }

        private func hostedContent(_ root: RootView) -> AnyView {
            AnyView(parent.content(root)
                .environment(\.iPadTabContext, contexts[root])
                .environment(\.hostedPageDismiss, parent.pageDismiss)
                .environment(\.hostedGameCommands, parent.gameCommands))
        }

        private func nowSectionRoot() -> AnyView {
            parent.accessoryContent(AnyView(ActivityNowSection(bar: parent.activityBar)))
        }

        private func isPrimary(_ root: RootView) -> Bool {
            [.home, .publicGames, .privateMessages].contains(root)
        }

        private var selectedRoot: RootView {
            let root = parent.selection
            return !parent.isLoggedIn && (root == .profile || root == .privateMessages) ? .home : root
        }

        /// Whether the window has a sidebar, from the controller's state:
        /// none in compact width, where a bottom tab bar takes its place.
        private var isSidebarAvailable: Bool {
            guard let controller else { return false }
            #if canImport(SwiftUI, _version: 8.0)
            if #available(iOS 27.0, *) { return controller.sidebar.isAvailable }
            #endif
            return regularWidth && controller.mode != .tabBar
        }

        private func applyLayoutDirection(_ direction: LayoutDirection) {
            guard let controller else { return }
            let attribute: UISemanticContentAttribute = direction == .rightToLeft
                ? .forceRightToLeft : .forceLeftToRight
            let current = controller.view.semanticContentAttribute
            guard current != attribute else { return }
            // The first direction is set at creation; only a later flip moves
            // the sidebar to the other edge.
            if current != .unspecified {
                setSidebarHidden(true)
                hiddenHostBaselines.removeAll()
            }
            controller.view.semanticContentAttribute = attribute
        }

        /// The sidebar stays open beside other screens after a selection. It
        /// overlays only a game, which hides the tab bar, so close it there.
        /// In overlay widths (portrait) UIKit closes it after a selection.
        private func closeSidebarOverGame() {
            guard let controller, controller.isTabBarHidden else { return }
            setSidebarHidden(true)
        }

        /// The app's own changes never count as the person's choice.
        private func setSidebarHidden(_ hidden: Bool) {
            guard let controller, controller.sidebar.isHidden != hidden else { return }
            changingSidebar = true
            sidebarChangeStartedTransition = false
            controller.sidebar.isHidden = hidden
            changingSidebar = false
            sidebarChangedWithoutTransition()
        }

        private func saveSidebarChoice(hidden: Bool) {
            prefersSidebarHidden = hidden
            if persistsSidebarChoice { userDefaults[.iPadSidebarHidden] = hidden }
        }

        /// Puts back the person's choice after a game, or after another tap on
        /// Back closed the sidebar. UIKit forgets its own once the app changes
        /// the sidebar.
        private func restoreSidebarChoice() {
            guard let controller, !controller.isTabBarHidden else { return }
            if prefersSidebarHidden {
                setSidebarHidden(true)
            } else if sidebarBesideContentSize == controller.view.bounds.size {
                setSidebarHidden(false)
            }
            scheduleSidebarCopy()
        }

        private func applyTabs(regularWidth: Bool) {
            guard let controller, surroundGroup != nil, ogsGroup != nil, !changingTabs else { return }
            self.regularWidth = regularWidth
            tabs[.browser]?.preferredPlacement = regularWidth ? .sidebarOnly : .fixed
            let root = selectedRoot
            if let selected = controller.selectedTab, effectiveRoot(selected) != root {
                closeSidebarOverGame()
            }
            var primary: [RootView] = [.home, .publicGames]
            if parent.isLoggedIn { primary.append(.privateMessages) }
            var roots = primary
            if regularWidth {
                if parent.isLoggedIn || root == .profile { roots.append(.profile) }
            } else {
                roots.append(.browser)
                // Compact width keeps a selected legacy secondary destination,
                // without exposing account actions in its bottom tab bar.
                if !isPrimary(root), root != .browser { roots.append(root) }
            }
            let desiredTopology = roots.map(\.rawValue)
                + (regularWidth ? ["surround.group", "ogs.group"] : [])
                + (regularWidth && root == .forums ? ["ogs.forums"] : [])
            changingTabs = true
            defer { changingTabs = false }
            if topology != desiredTopology {
                let reparent = {
                    controller.setTabs(primary.compactMap { self.tabs[$0] }, animated: false)
                    self.surroundContent.show(nil)
                    self.ogsContent.show(nil)
                    self.surroundGroup.children = []
                    self.ogsGroup.children = []
                    var desired = roots.compactMap { self.tabs[$0] }
                    if regularWidth {
                        let surroundRoots: [RootView] = [.settings, .about]
                        self.surroundGroup.children = surroundRoots.compactMap { self.tabs[$0] }
                        self.surroundGroup.selectedChild = self.tabs[root == .settings ? .settings : .about]
                        let ogsRoots: [RootView] = root == .forums ? [.browser, .forums] : [.browser]
                        self.ogsGroup.children = ogsRoots.compactMap { self.tabs[$0] }
                        self.ogsGroup.selectedChild = self.tabs[root == .forums ? .forums : .browser]
                        desired += [self.surroundGroup, self.ogsGroup]
                    }
                    controller.setTabs(desired, animated: false)
                    controller.selectedTab = self.tabs[root]
                }
                #if canImport(SwiftUI, _version: 8.0)
                if #available(iOS 27.0, *) { controller.performBatchUpdates(reparent) }
                else { reparent() }
                #else
                reparent()
                #endif
                topology = desiredTopology
            } else if controller.selectedTab !== tabs[root] {
                controller.selectedTab = tabs[root]
            }
            if regularWidth {
                surroundGroup.selectedChild = tabs[root == .settings ? .settings : .about]
                if root == .settings || root == .about { surroundContent.show(hosts[root]) }
                if root == .browser || root == .forums {
                    ogsGroup.selectedChild = tabs[root]
                    ogsContent.show(hosts[root])
                }
            }
            applyTabBarVisibility()
            // Trait and representable updates both use this path. Publish the
            // current visibility after SwiftUI finishes its controller update.
            DispatchQueue.main.async { [weak self] in self?.measureLayout() }
        }

        private func effectiveRoot(_ tab: UITab) -> RootView? {
            if let group = tab as? UITabGroup {
                let child = group.selectedChild
                    ?? group.defaultChildIdentifier.flatMap { group.tab(forIdentifier: $0) }
                    ?? group.children.first
                return child.flatMap(effectiveRoot)
            }
            return RootView(rawValue: tab.identifier)
        }

        func tabBarController(_ controller: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
            selectingTab = true
            DispatchQueue.main.async { [weak self] in self?.selectingTab = false }
            closeSidebarOverGame()
            switch effectiveRoot(tab) {
            case .profile:
                if parent.isLoggedIn { parent.onAccountSheet(.profile) }
                return false
            case .settings:
                parent.onAccountSheet(.settings)
                return false
            default: return true
            }
        }

        func tabBarController(_ controller: UITabBarController, didSelectTab tab: UITab, previousTab: UITab?) {
            guard !changingTabs, let root = effectiveRoot(tab) else { return }
            if parent.selection != root { parent.selection = root }
            applyTabs(regularWidth: regularWidth)
        }

        func tabBarController(_ controller: UITabBarController, sidebarAvailabilityDidChange sidebar: UITabBarController.Sidebar) {
            applyTabs(regularWidth: controller.traitCollection.horizontalSizeClass == .regular)
            measureLayout()
            // A sidebar that goes or comes with its availability may send no
            // transition: the record follows UIKit a turn later.
            DispatchQueue.main.async { [weak self] in self?.seedSidebarRecord(reason: "sidebar.availability") }
            scheduleSidebarCopy()
            recomputeAccessory(reason: "sidebar.availability")
        }

        func tabBarController(_ controller: UITabBarController, sidebarVisibilityWillChange sidebar: UITabBarController.Sidebar,
                              animator: any UITabBarController.Sidebar.Animating) {
            // Only the person's own toggle beside content is a choice: not the
            // app's, not UIKit's after a selection or a resize, not over a game.
            // Nor is what may be another tap on Back (`sidebarReturnBegan`).
            revealedByPerson = false
            if !changingSidebar, !selectingTab, !controller.isTabBarHidden,
               self.controller?.isTransitioningSize == false {
                if !sidebar.isHidden {
                    revealedByPerson = true
                } else if let sidebarReturnBegan, CACurrentMediaTime() - sidebarReturnBegan < sidebarReturnLasts {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.controller?.isTransitioningSize == false else { return }
                        self.restoreSidebarChoice()
                    }
                } else if sidebarBesideContentSize == controller.view.bounds.size {
                    saveSidebarChoice(hidden: true)
                }
            }
            sidebarTransitionID = UUID()
            sidebarTransitionInProgress = true
            sidebarChangeStartedTransition = true
            let transitionID = sidebarTransitionID
            // isHidden already holds where the sidebar is going.
            let showing = !sidebar.isHidden
            #if DEBUG && MAIN_APP
            let started = CACurrentMediaTime()
            logSidebar("willChange", transitionID, [("target", showing ? "shown" : "hidden")])
            #endif
            if showing {
                // The record turns shown as the sidebar starts to show, and
                // the bar goes inside the sidebar's own animator, with no
                // animation of its own: an animated change here stalls the
                // slide, and an unanimated one before it snaps it open. The
                // animator runs before the main queue's next turn; on iPadOS
                // 26.1 an app's own show can run neither its animator nor its
                // completion, and the bar then goes on that turn.
                setSidebarRecord(true, reason: "sidebar.willShow", recomputes: false)
                sidebarClearWaits = transitionID
                animator.addAnimations { [weak self] in
                    #if DEBUG && MAIN_APP
                    self?.logSidebar("animations", transitionID, [])
                    #endif
                    self?.clearBesideSidebar(transitionID, reason: "sidebar.animator")
                }
                DispatchQueue.main.async { [weak self] in
                    self?.clearBesideSidebar(transitionID, reason: "sidebar.nextTurn")
                }
            }
            animator.addAnimations { [weak self] in self?.measureLayout() }
            animator.addCompletion { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.sidebarTransitionID == transitionID else { return }
                    self.controller?.view.layoutIfNeeded()
                    self.measureLayout()
                    self.deliverMetrics()
                    self.sidebarTransitionInProgress = false
                    self.measureLayout()
                    // An opened overlay (portrait) is not a choice.
                    if self.revealedByPerson, let controller = self.controller, !controller.sidebar.isHidden,
                       self.sidebarBesideContentSize == controller.view.bounds.size {
                        self.saveSidebarChoice(hidden: false)
                    }
                    self.revealedByPerson = false
                    #if DEBUG && MAIN_APP
                    self.logSidebar("completion", transitionID, [
                        ("afterMs", String(Int((CACurrentMediaTime() - started) * 1000))),
                    ])
                    #endif
                    // A show whose animator never ran still takes the bar away.
                    self.clearBesideSidebar(transitionID, reason: "sidebar.completed")
                    // The record follows where the sidebar ended, so a hide's
                    // set comes here, at its completion.
                    self.seedSidebarRecord(reason: "sidebar.completed")
                    self.scheduleSidebarCopy()
                }
            }
        }

        func tabBarController(_ controller: UITabBarController, sidebar: UITabBarController.Sidebar,
                              itemFor request: UITabSidebarItem.Request) -> UITabSidebarItem {
            let item = UITabSidebarItem(request: request)
            tabBarController(controller, sidebar: sidebar, update: item)
            return item
        }

        func tabBarController(_ controller: UITabBarController, sidebar: UITabBarController.Sidebar,
                              update item: UITabSidebarItem) {
            guard case .tab(let tab) = item.content, tab === tabs[.about] else { return }
            var configuration = item.defaultContentConfiguration()
            configuration.text = RootView.about.title
            item.contentConfiguration = configuration
        }

        private func layoutDidChange() {
            measureLayout()
            #if DEBUG && MAIN_APP
            // Only logs.
            accessory.logFrame()
            #endif
        }

        private func measureLayout() {
            guard let controller, controller.isViewLoaded,
                  let host = hosts[selectedRoot], host.isViewLoaded,
                  let window = host.view.window else { return }
            let bounds = host.view.bounds
            let physicalFrame = host.view.convert(window.safeAreaLayoutGuide.layoutFrame, from: window)
            let physicalLeft = max(0, physicalFrame.minX - bounds.minX)
            let physicalRight = max(0, bounds.maxX - physicalFrame.maxX)
            let physicalTop = max(0, physicalFrame.minY - bounds.minY)
            let physicalBottom = max(0, bounds.maxY - physicalFrame.maxY)
            let rightToLeft = host.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let hostInsets = host.view.safeAreaInsets
            let available = isSidebarAvailable
            let visible = available && !controller.sidebar.isHidden
            // In a turn the view has its new size a moment before UIKit closes or
            // opens the sidebar for it, so a size counts once the turn is over.
            if visible && !controller.isTabBarHidden && !sidebarTransitionInProgress && !controller.isTransitioningSize {
                // Beside content, the host's leading inset makes room for it;
                // an overlay leaves only the window's own edge.
                let leading = rightToLeft ? hostInsets.right - physicalRight : hostInsets.left - physicalLeft
                let size = controller.view.bounds.size
                if leading > 0.5 { sidebarBesideContentSize = size }
                else if sidebarBesideContentSize == size { sidebarBesideContentSize = nil }
            }
            let key = IPadHostBaselineKey(root: selectedRoot, width: bounds.width, height: bounds.height,
                physicalLeft: physicalLeft, physicalRight: physicalRight, rightToLeft: rightToLeft)
            func logical(_ insets: UIEdgeInsets) -> EdgeInsets {
                EdgeInsets(top: insets.top, leading: rightToLeft ? insets.right : insets.left,
                           bottom: insets.bottom, trailing: rightToLeft ? insets.left : insets.right)
            }
            let revealing = !visible && controller.isTabBarHidden
                && AppSidebarInsets.revealsHiddenDrawer(
                    current: logical(hostInsets), closed: hiddenHostBaselines[key].map(logical),
                    physicalTop: physicalTop, physicalBottom: physicalBottom)
            let occluded = visible || revealing
            let samplesBaseline = !occluded && !sidebarTransitionInProgress
            if samplesBaseline { hiddenHostBaselines[key] = hostInsets }
            #if DEBUG && MAIN_APP
            logBaseline(hostInsets, recorded: samplesBaseline, revealing: revealing)
            #endif
            // Rotation may introduce a new baseline while the drawer is open.
            // With hidden tabs, this outer host reserves only physical vertical
            // edges when closed; the child navigation stack owns its header.
            // Use those edges until a closed sample exists for the new size.
            // Other screens retain their own native chrome as the fallback.
            let fallbackInsets = controller.isTabBarHidden
                ? UIEdgeInsets(top: physicalTop, left: hostInsets.left,
                               bottom: physicalBottom, right: hostInsets.right)
                : hostInsets
            let closedInsets = hiddenHostBaselines[key] ?? fallbackInsets
            pendingMetrics = IPadTabMetrics(
                sidebarAvailable: available, sidebarVisible: visible,
                insets: AppSidebarInsets(
                    current: logical(hostInsets), closed: logical(closedInsets),
                    physical: AppSidebarInsets.horizontal(left: physicalLeft, right: physicalRight,
                                                          rightToLeft: rightToLeft),
                    sidebarVisible: occluded))
            if !metricsDeliveryScheduled {
                metricsDeliveryScheduled = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.metricsDeliveryScheduled = false
                    self.deliverMetrics()
                }
            }
        }

        private func deliverMetrics() {
            guard let latest = pendingMetrics, latest != deliveredMetrics else { return }
            deliveredMetrics = latest
            for context in contexts.values { context.update(latest) }
        }

        /// A screen's own toggle, the person's choice.
        private func toggleSidebar() {
            guard let controller, regularWidth, controller.mode != .tabBar else { return }
            sidebarChangeStartedTransition = false
            controller.sidebar.isHidden.toggle()
            sidebarChangedWithoutTransition()
        }

        /// Shows or hides the tab bar as the selected tab asks, in
        /// `ActivityAccessoryOrder`'s order: a hide records hidden and clears
        /// the accessory, then drops the closed baselines and calls
        /// setTabBarHidden(true); a show calls setTabBarHidden(false), closes
        /// the sidebar and restores the person's choice, then records shown
        /// and recomputes, which sets the accessory only once the sidebar
        /// record says hidden. The tab bar changes only where UIKit's differs
        /// from the request, and every call recomputes and renews SwiftUI's
        /// copy of the records.
        private func applyTabBarVisibility() {
            guard let controller else { return }
            scheduleSidebarCopy()
            guard !tabBarChangeInProgress else {
                // Asked inside the layout of setTabBarHidden, or of the
                // sidebar's change after it: the record holds until both have
                // returned, and the request is applied then. Answered in
                // there, a hide's record would be overwritten by the show's.
                tabBarRequestWaits = true
                recomputeAccessory(reason: "tabs.duringChange")
                return
            }
            let hidden = contexts[selectedRoot]?.requests.hideTabBar ?? false
            let requested: ActivityTabBarRecord = hidden ? .hidden : .shown
            let from = controller.isTabBarHidden == hidden ? requestedTabBar : (hidden ? .shown : .hidden)
            let reason = from == requested ? "tabs" : hidden ? "tabBar.hide" : "tabBar.show"
            for step in ActivityAccessoryOrder.tabBar(from: from, to: requested) {
                switch step {
                case .record(let record):
                    requestedTabBar = record
                case .recompute:
                    recomputeAccessory(reason: reason)
                case .clearWithoutAnimation:
                    accessory.clearWithoutAnimation(on: controller, reason: reason)
                case .changeTabBar(let hidden):
                    guard controller.isTabBarHidden != hidden else { continue }
                    // Hide the tab bar before closing the sidebar. On iPadOS 27,
                    // closing an open sidebar first leaves the closed host with
                    // the drawer's bottom inset, which shrinks the game's board.
                    // The accessory's clear lays out once with the tab bar still
                    // shown; its baseline goes here.
                    hiddenHostBaselines.removeAll()
                    tabBarChangeInProgress = true
                    controller.setTabBarHidden(hidden, animated: controller.view.window != nil)
                    // UIKit animates a sidebar change as a morph with the
                    // floating tab bar. In a turn or a resize that bar can
                    // still be outside the window just after the tab bar comes
                    // back, and a morph from a view outside a window stops the
                    // app, so there the sidebar changes without animation.
                    let closeSidebar = {
                        self.setSidebarHidden(true)
                        self.restoreSidebarChoice()
                        if #unavailable(iOS 26), !controller.sidebar.isHidden {
                            self.sidebarReturnBegan = CACurrentMediaTime()
                        }
                    }
                    if controller.isTransitioningSize {
                        UIView.performWithoutAnimation(closeSidebar)
                    } else {
                        closeSidebar()
                    }
                    tabBarChangeInProgress = false
                }
            }
            if tabBarRequestWaits {
                tabBarRequestWaits = false
                applyTabBarVisibility()
            }
        }

        private func horizontalSizeClassDidChange(_ regular: Bool) {
            hiddenHostBaselines.removeAll()
            applyTabs(regularWidth: regular)
            scheduleSidebarCopy()
            recomputeAccessory(reason: "sizeClass")
            // A popover from the Now section hangs from a sidebar the new
            // width may not have.
            DispatchQueue.main.async { [weak self] in
                self?.parent.closeNowSectionPopover()
                self?.readWindowForNowSection()
            }
        }

        // MARK: The Activity bar

        /// The sidebar as the accessory reads it.
        private var accessorySidebar: ActivityHostPolicy.Sidebar {
            !isSidebarAvailable ? .unavailable : isSidebarRecordShown ? .shown : .hidden
        }

        private var barTraits: ActivityBarTraits {
            ActivityBarTraits(bar: .uiKitAccessory, container: .iPadTabContainer, isCompactWidth: !regularWidth)
        }

        /// Sets UIKit's accessory where `ActivityBarHostState` says it shows,
        /// from the records, the registry's settled place for the selected
        /// tab and the window's bar state, and clears it otherwise. A call
        /// inside a layout reads the same records, so it gives the same
        /// answer. While a showing sidebar's animator is to take the bar
        /// away, nothing else does.
        private func recomputeAccessory(reason: String, animated: Bool? = nil) {
            guard let controller else { return }
            let facts = ActivityHostPolicy.Facts.current(.iPadTabContainer, sidebar: accessorySidebar)
            let overrides = ActivityBarHosting.overrides(afterLaunch: true)
            let placement = ActivityHostPolicy.hosts(for: facts, overrides: overrides).connectionStatus
            let content = ActivityBarHosting.content(parent.activityBar, placement: placement)
            var state = ActivityBarHostState(facts: facts, overrides: overrides)
            state.placeHidesBar = parent.activityPlaces.hidesActivity(in: selectedRoot)
            state.hasContent = content != nil
            state.requestedTabBar = requestedTabBar
            state.isInWindow = isInWindow
            state.isGameAskedFor = contexts[selectedRoot]?.isGameAskedFor ?? false
            state.isKeyboardOverWindow = isKeyboardOverWindow
            state.hasBottomTabBar = !regularWidth
            if sidebarClearWaits != nil, controller.hasActivityAccessory, state.shownBar != .uiKitAccessory {
                #if DEBUG && MAIN_APP
                NoticesHostProbeLog.event("bar.accessory", [
                    ("container", "iPadTabContainer"), ("action", "waits"), ("reason", reason),
                ])
                #endif
                return
            }
            accessory.apply(state, content: content, traits: barTraits,
                            isOffline: ActivityBarHosting.isOffline(parent.activityBar),
                            to: controller, animated: animated ?? (controller.view.window != nil), reason: reason)
        }

        /// The first set comes here, once the view is in a window.
        private func viewIsAppearing() {
            if !isInWindow {
                isInWindow = true
                // UIKit may restore the sidebar after the controller is made.
                seedSidebarRecord(reason: "isAppearing", recomputes: false)
            }
            readWindowForNowSection()
            recomputeAccessory(reason: "isAppearing")
        }

        /// After each turn or resize, a main-queue turn after its completion:
        /// UIKit has closed or opened the sidebar for the window's new size,
        /// so that size counts now, and the window may be shorter or taller.
        /// The sidebar's own change ends while the window still turns, when no
        /// size is noted, so `measureLayout()` looks here.
        private func sizeTransitionCompleted() {
            measureLayout()
            seedSidebarRecord(reason: "transition", recomputes: false)
            scheduleSidebarCopy()
            readWindowForNowSection()
            recomputeAccessory(reason: "transition")
        }

        /// A tab's stack started or stopped showing a game on top. For the
        /// selected tab the bar clears at once, before the game's first
        /// layout. Nothing sets it again while that tab's top route shows a
        /// game, so a clear that lands inside a layout can't flip back; if
        /// the route goes before the tab bar hides, the bar comes back.
        ///
        /// An open chooses its tab and writes that tab's stack before SwiftUI
        /// has updated this container. If the person left the tab less than
        /// about a second ago, UIKit still has it in the window, on its way
        /// out. The clear lays the container out at once. When the open came
        /// with an answer from OGS, as after Accept, SwiftUI drew the stack
        /// in that layout, and a game pushed in a tab on its way out ended
        /// the app (iPadOS 26.5); after a tap or a link the push waits. So
        /// UIKit selects such a tab first.
        private func gameAskedForDidChange(_ root: RootView) {
            let asked = contexts[root]?.isGameAskedFor ?? false
            #if DEBUG && MAIN_APP
            NoticesHostProbeLog.event("ipad.gameAskedFor", [
                ("root", root.rawValue), ("asked", NoticesHostProbeLog.flag(asked)),
                ("selected", selectedRoot.rawValue),
                ("accessory", NoticesHostProbeLog.flag(controller?.hasActivityAccessory == true)),
                ("tabBarHidden", NoticesHostProbeLog.flag(controller?.isTabBarHidden == true)),
            ])
            #endif
            guard root == selectedRoot else { return }
            if asked, let controller, controller.selectedTab !== tabs[root],
               hosts[root]?.viewIfLoaded?.window != nil {
                applyTabs(regularWidth: regularWidth)
            }
            recomputeAccessory(reason: asked ? "gameAskedFor" : "gameAskedFor.ended")
        }

        /// The bar goes beside a showing sidebar: inside its animator, with no
        /// animation of its own, or without one on the main queue's next turn
        /// where the animator hasn't run by then, or at its completion.
        private func clearBesideSidebar(_ transitionID: UUID, reason: String) {
            guard sidebarClearWaits == transitionID else { return }
            sidebarClearWaits = nil
            recomputeAccessory(reason: reason, animated: false)
        }

        private func setSidebarRecord(_ shown: Bool, reason: String, recomputes: Bool = true) {
            guard shown != isSidebarRecordShown else { return }
            isSidebarRecordShown = shown
            #if DEBUG && MAIN_APP
            NoticesHostProbeLog.event("bar.sidebar", [("phase", "record"), ("shown", NoticesHostProbeLog.flag(shown)),
                                                      ("reason", reason)])
            #endif
            scheduleSidebarCopy()
            if recomputes { recomputeAccessory(reason: reason) }
        }

        /// The sidebar as UIKit has it, read only while no sidebar
        /// transition runs: while one does, its own start and completion
        /// keep the record.
        private func seedSidebarRecord(reason: String, recomputes: Bool = true) {
            guard let controller, !sidebarTransitionInProgress else { return }
            setSidebarRecord(isSidebarAvailable && !controller.sidebar.isHidden, reason: reason,
                             recomputes: recomputes)
        }

        /// A change made here that started no transition: the record follows
        /// UIKit at once.
        private func sidebarChangedWithoutTransition() {
            guard let controller, !sidebarChangeStartedTransition else { return }
            setSidebarRecord(isSidebarAvailable && !controller.sidebar.isHidden, reason: "sidebar.set")
        }

        /// SwiftUI's copy of the sidebar's record and the tab bar's, a
        /// main-queue turn after either changes, so nothing publishes inside
        /// the layout that changed it. It says what this container has done,
        /// not which tab is selected: that can change before the container
        /// follows. As the sidebar turns from shown, a popover the Now
        /// section opened closes: it would point at nothing.
        private func scheduleSidebarCopy() {
            guard !sidebarCopyScheduled else { return }
            sidebarCopyScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.sidebarCopyScheduled = false
                let copy = self.accessorySidebar
                let wasShown = self.contexts.values.contains { $0.activitySidebar == .shown }
                let isTabBarAway = self.requestedTabBar == .hidden
                for context in self.contexts.values { context.setActivitySidebar(copy, isTabBarAway: isTabBarAway) }
                #if DEBUG && MAIN_APP
                NoticesHostProbeLog.event("bar.sidebar", [("phase", "copy"), ("sidebar", copy.rawValue),
                                                          ("tabBarAway", NoticesHostProbeLog.flag(isTabBarAway))],
                                          key: "bar.sidebar.copy")
                #endif
                if wasShown, copy != .shown { self.parent.closeNowSectionPopover() }
            }
        }

        private func keyboardDidChange(_ notification: Notification) {
            guard let window = controller?.view.window else { return }
            let end = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            let screen = window.windowScene?.screen.coordinateSpace
            let endInWindow = end.flatMap { frame in screen.map { window.convert(frame, from: $0) } } ?? .null
            let over = ActivityBarHostState.keyboardIsOverWindow(
                docked: SystemPlatformServices.shared.isAttachedSoftwareKeyboardVisible(from: notification),
                keyboardEnd: endInWindow, window: window.bounds)
            guard over != isKeyboardOverWindow else { return }
            isKeyboardOverWindow = over
            for context in contexts.values { context.setActivityKeyboardOverWindow(over) }
            #if DEBUG && MAIN_APP
            NoticesHostProbeLog.event("bar.keyboard", [
                ("container", "iPadTabContainer"), ("overWindow", NoticesHostProbeLog.flag(over)),
                ("end", NoticesHostProbeLog.rect(endInWindow)), ("window", NoticesHostProbeLog.rect(window.bounds)),
            ])
            #endif
            recomputeAccessory(reason: "keyboard")
        }

        /// How many rows the Now section has room for, from the window
        /// scene's height, the text size and the language the sidebar is
        /// drawn in: as the window comes, after each turn or resize, and as
        /// the text size changes. Never the section's own geometry.
        private func readWindowForNowSection() {
            guard let controller, let scene = controller.view.window?.windowScene else { return }
            let height = scene.coordinateSpace.bounds.height
            let category = controller.traitCollection.preferredContentSizeCategory
            let language = ActivityNowSectionRows.Language.app
            let rows = ActivityNowSectionRows.count(windowHeight: height, sizeCategory: category, language: language)
            #if DEBUG && MAIN_APP
            NoticesHostProbeLog.event("now.rows", [
                ("rows", "\(rows)"), ("windowHeight", NoticesHostProbeLog.number(height)),
                ("textSize", category.rawValue), ("strings", language.strings), ("lines", language.lines),
            ], key: "now.rows")
            #endif
            parent.activityBar.setNowSectionRows(rows)
        }

        #if DEBUG && MAIN_APP
        // MARK: The Debug host log

        private func logSidebar(_ phase: String, _ transitionID: UUID, _ fields: [(String, String)]) {
            guard let controller else { return }
            NoticesHostProbeLog.event("ipad.sidebar", [
                ("phase", phase), ("transition", String(transitionID.uuidString.prefix(8))),
                ("isHidden", NoticesHostProbeLog.flag(controller.sidebar.isHidden)),
                ("record", NoticesHostProbeLog.flag(isSidebarRecordShown)),
                ("tabBarHidden", NoticesHostProbeLog.flag(controller.isTabBarHidden)),
                ("accessory", NoticesHostProbeLog.flag(controller.hasActivityAccessory)),
                ("app", NoticesHostProbeLog.flag(changingSidebar)),
                ("sizeTransition", NoticesHostProbeLog.flag(controller.isTransitioningSize)),
                ("root", selectedRoot.rawValue),
            ] + fields)
        }

        /// Keyboard focus moving into, within or out of the Now section, for a
        /// person's check with a hardware keyboard: the focused item's frame
        /// in the window. Only logs.
        private func observeNowSectionFocus() {
            nowSectionFocusObserver = NotificationCenter.default.addObserver(
                forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
                MainActor.assumeIsolated { self?.logNowSectionFocus(context) }
            }
        }

        private func logNowSectionFocus(_ context: UIFocusUpdateContext?) {
            guard let window = nowSection.view.window else { return }
            let section = nowSection.view.convert(nowSection.view.bounds, to: window)
            func frame(_ item: UIFocusItem?) -> CGRect? {
                guard let item else { return nil }
                if let view = item as? UIView { return view.convert(view.bounds, to: window) }
                guard let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace else { return nil }
                return space.convert(item.frame, to: window)
            }
            let next = frame(context?.nextFocusedItem), previous = frame(context?.previouslyFocusedItem)
            let inSection = { (rect: CGRect?) in rect.map { section.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false }
            guard inSection(next) || inSection(previous) else { return }
            NoticesHostProbeLog.event("now.focus", [
                ("next", NoticesHostProbeLog.rect(next)), ("nextInSection", NoticesHostProbeLog.flag(inSection(next))),
                ("previous", NoticesHostProbeLog.rect(previous)), ("section", NoticesHostProbeLog.rect(section)),
            ])
        }

        /// The closed-baseline sampling, as measureLayout does it.
        private func logBaseline(_ insets: UIEdgeInsets, recorded: Bool, revealing: Bool) {
            guard let controller else { return }
            let number = NoticesHostProbeLog.number
            let flag = NoticesHostProbeLog.flag
            NoticesHostProbeLog.event("ipad.baseline", [
                ("root", selectedRoot.rawValue),
                ("insets", [insets.top, insets.left, insets.bottom, insets.right].map(number).joined(separator: ",")),
                ("recorded", flag(recorded)), ("revealing", flag(revealing)),
                ("tabBarHidden", flag(controller.isTabBarHidden)),
                ("accessory", flag(controller.hasActivityAccessory)),
            ], key: "ipad.baseline.\(selectedRoot.rawValue)")
        }
        #endif

        private func accessibilityIdentifier(_ root: RootView) -> String? {
            switch root {
            case .home: SurroundUITestContract.AccessibilityID.navigationHome
            case .publicGames: SurroundUITestContract.AccessibilityID.navigationPublicGames
            case .privateMessages: SurroundUITestContract.AccessibilityID.navigationMessages
            case .profile: SurroundUITestContract.AccessibilityID.navigationProfile
            case .settings: SurroundUITestContract.AccessibilityID.navigationSettings
            case .about: SurroundUITestContract.AccessibilityID.navigationAbout
            case .browser: SurroundUITestContract.AccessibilityID.navigationBrowser
            case .forums: nil
            }
        }
    }
}

@available(iOS 18.0, *)
private final class IPadTabGroupContentController: UIViewController {
    private var displayedHost: UIViewController?
    private var hasAppeared = false

    func show(_ host: UIViewController?) {
        guard displayedHost !== host else { return }
        let previous = displayedHost
        if hasAppeared {
            previous?.beginAppearanceTransition(false, animated: false)
            host?.beginAppearanceTransition(true, animated: false)
        }
        if let previous, previous.parent === self {
            previous.willMove(toParent: nil)
            previous.view.removeFromSuperview()
            previous.removeFromParent()
        }
        displayedHost = host
        if let host {
            if host.parent != nil {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
            addChild(host)
            host.view.frame = view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(host.view)
            host.didMove(toParent: self)
        }
        if hasAppeared { previous?.endAppearanceTransition(); host?.endAppearanceTransition() }
        setNeedsStatusBarAppearanceUpdate()
    }

    override var childForStatusBarStyle: UIViewController? { displayedHost }
    override var childForStatusBarHidden: UIViewController? { displayedHost }
    override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); hasAppeared = true }
    override func viewWillDisappear(_ animated: Bool) { hasAppeared = false; super.viewWillDisappear(animated) }
}

private extension UIViewController {
    /// The navigation controller that a tab's `NavigationStack` is drawn by.
    var innerNavigationController: UINavigationController? {
        if let controller = self as? UINavigationController { return controller }
        return children.lazy.compactMap(\.innerNavigationController).first
    }
}

@available(iOS 18.0, *)
private final class IPadTabBarController: UITabBarController {
    private let boardKeys = IPadBoardKeys()

    func updateBoardKeys(_ game: PublishedGameCommands?, in scene: WindowCommandTarget?) {
        boardKeys.update(game, in: scene, on: self, action: #selector(handleBoardKey(_:)))
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(handleBoardKey(_:)) { return boardKeys.resolve(sender) != nil }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc private func handleBoardKey(_ sender: UIKeyCommand) { boardKeys.resolve(sender)?() }

    var onHorizontalSizeClassChange: ((Bool) -> Void)?
    var onLayout: (() -> Void)?
    /// The view is in a window, with its traits, before its first layout.
    var onIsAppearing: (() -> Void)?
    /// A turn or a resize has finished, a main-queue turn after it.
    var onTransitionCompleted: (() -> Void)?
    /// The person's text size changed, inside trait propagation.
    var onTextSizeChange: (() -> Void)?
    /// A rotation or window resize, during which UIKit moves the sidebar
    /// itself.
    private(set) var isTransitioningSize = false
    /// Counts size transitions, so only the latest one's end clears
    /// `isTransitioningSize`.
    private var sizeTransitions = 0

    /// The window's SwiftUI host, above this container, tracks no keyboard.
    /// Each tab's own host keeps its screens clear of one, and so does each
    /// sheet's and popover's. Beside the tabs the window's host holds only the
    /// place that Activity's popover points at. On iPadOS 27.2, as the
    /// keyboard left, it laid this container out without the keyboard's height
    /// for a moment, though the container ignores the safe area. The app noted
    /// that size as the one with the sidebar beside content, so the sidebar
    /// stayed closed after a game that a link had opened. A page that comes
    /// together with its tab would also slide in squeezed to that height.
    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        enclosingSwiftUIHost?.safeAreaRegions.remove(.keyboard)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (controller: IPadTabBarController, _: UITraitCollection) in
            controller.onHorizontalSizeClassChange?(controller.traitCollection.horizontalSizeClass == .regular)
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
            (controller: IPadTabBarController, _: UITraitCollection) in
            controller.onTextSizeChange?()
        }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        onIsAppearing?()
    }

    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); onLayout?() }

    /// While a game hides the tab bar, a size transition must not open the
    /// sidebar. UIKit restores its own landscape visibility on rotation (the
    /// size class stays regular, so no trait change fires); close it again if
    /// it was closed before. A sidebar the person opened stays open.
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        let keepsSidebarClosed = isTabBarHidden && sidebar.isHidden
        isTransitioningSize = true
        sizeTransitions &+= 1
        let transition = sizeTransitions
        super.viewWillTransition(to: size, with: coordinator)
        // Ends this transition, whichever way UIKit runs it, unless a later
        // one has begun: UIKit may run the completion even when it queued no
        // animation, and a late completion mustn't end the next transition.
        let complete: () -> Void = { [weak self] in
            guard let self else { return }
            if keepsSidebarClosed { self.closeSidebarIfReopened() }
            if self.sizeTransitions == transition { self.isTransitioningSize = false }
            self.onTransitionCompleted?()
        }
        let queued = coordinator.animate(alongsideTransition: { [weak self] _ in
            if keepsSidebarClosed { self?.closeSidebarIfReopened() }
        }) { [weak self] _ in
            if keepsSidebarClosed { self?.closeSidebarIfReopened() }
            // UIKit can apply its restored visibility after the completion.
            DispatchQueue.main.async(execute: complete)
        }
        // Not queued, the change happens as this returns: complete after it.
        if !queued { DispatchQueue.main.async(execute: complete) }
    }

    private func closeSidebarIfReopened() {
        guard isTabBarHidden, !sidebar.isHidden else { return }
        sidebar.isHidden = true
        // As the app leaves the screen, iPadOS 18 lays it out in other sizes
        // for the app switcher and opens the sidebar. Closed again, it left
        // its room in the game's navigation bar until the bar was next laid
        // out: Back would stand where the sidebar ended. Seen on 18.6. On
        // 26.5 and 27.2 the sidebar stays closed as the app leaves.
        if #unavailable(iOS 26) {
            selectedViewController?.innerNavigationController?.navigationBar.setNeedsLayout()
        }
    }
}

@available(iOS 18.0, *)
private final class IPadTabHostingController: UIHostingController<AnyView> {
    var onLayout: (() -> Void)?

    override func viewSafeAreaInsetsDidChange() { super.viewSafeAreaInsetsDidChange(); onLayout?() }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); onLayout?() }
}
#endif
