//
//  DuoTabContainer.swift
//  Surround
//

import Combine
import SwiftUI
import UIKit
import Observation

/// A tab's bridge to the chrome owned by the UIKit container. Optional in the
/// environment so the existing iPad and Catalyst tab roots keep their behavior.
@MainActor
@Observable
final class DuoTabContext {
    private(set) var sidebarAvailable = false
    private(set) var sidebarVisible = false
    private(set) var sidebarTransitionInProgress = false
    private(set) var horizontalSidebarInsets = EdgeInsets()
    private(set) var physicalHorizontalInsets = EdgeInsets()
    private(set) var layoutSize = CGSize.zero

    @ObservationIgnored private var hiddenTabBarOwners = Set<UUID>()
    @ObservationIgnored var onTabBarVisibilityChange: (() -> Void)?
    @ObservationIgnored var onToggleSidebar: (() -> Void)?

    /// For screens that hide the navigation bar, and with it the system
    /// sidebar toggle, and draw their own.
    func toggleSidebar() {
        onToggleSidebar?()
    }

    func setTabBarHidden(_ hidden: Bool, owner: UUID) {
        let wasHidden = prefersTabBarHidden
        if hidden {
            hiddenTabBarOwners.insert(owner)
        } else {
            hiddenTabBarOwners.remove(owner)
        }
        if wasHidden != prefersTabBarHidden { onTabBarVisibilityChange?() }
    }

    func removeTabBarHiddenRequest(owner: UUID) {
        setTabBarHidden(false, owner: owner)
    }

    fileprivate var prefersTabBarHidden: Bool { !hiddenTabBarOwners.isEmpty }

    fileprivate func setSidebarTransitionInProgress(_ inProgress: Bool) {
        sidebarTransitionInProgress = inProgress
    }

    fileprivate func update(_ metrics: DuoTabMetrics) {
        sidebarAvailable = metrics.sidebarAvailable
        sidebarVisible = metrics.sidebarVisible
        horizontalSidebarInsets = metrics.horizontalSidebarInsets
        physicalHorizontalInsets = metrics.physicalHorizontalInsets
        layoutSize = metrics.layoutSize
    }
}

private struct DuoTabContextKey: EnvironmentKey {
    static let defaultValue: DuoTabContext? = nil
}

extension EnvironmentValues {
    var duoTabContext: DuoTabContext? {
        get { self[DuoTabContextKey.self] }
        set { self[DuoTabContextKey.self] = newValue }
    }
}

fileprivate struct DuoTabMetrics: Equatable {
    var sidebarAvailable = false
    var sidebarVisible = false
    var horizontalSidebarInsets = EdgeInsets()
    var physicalHorizontalInsets = EdgeInsets()
    var layoutSize = CGSize.zero
}

private struct DuoHostBaselineKey: Hashable {
    let root: RootView
    let width: CGFloat
    let height: CGFloat
    let physicalLeft: CGFloat
    let physicalRight: CGFloat
    let rightToLeft: Bool
}

#if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0)
/// Owns the native groups while the hosted SwiftUI stacks continue to own all
/// navigation. Neither the tabs nor their hosting controllers are recreated
/// when the phone folds or a different account destination becomes available.
/// It also hosts the window's Activity bar in UIKit's bottom accessory.
@available(iOS 27.0, *)
struct DuoTabContainer: UIViewControllerRepresentable {
    @Binding var selection: RootView
    let isLoggedIn: Bool
    var messagesBadgeCount = 0
    let content: (RootView) -> AnyView
    /// The window's registry: its settled place for the selected tab hides
    /// the Activity bar.
    let activityPlaces: ActivityPlaceRegistry
    /// The window's bar state, observed, so each change of it calls the
    /// coordinator's `update(...)`.
    @ObservedObject var activityBar: ActivityBarState
    /// Gives the bar the window's environment: MainView's function, the one
    /// its tabs' content goes through.
    let accessoryContent: (AnyView) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection, isLoggedIn: isLoggedIn, content: content)
    }

    func makeUIViewController(context: Context) -> UITabBarController {
        context.coordinator.makeController(
            regularWidth: context.environment.horizontalSizeClass == .regular,
            layoutDirection: context.environment.layoutDirection,
            activity: activity
        )
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        context.coordinator.update(
            selection: $selection,
            isLoggedIn: isLoggedIn,
            messagesBadgeCount: messagesBadgeCount,
            content: content,
            activity: activity,
            regularWidth: context.environment.horizontalSizeClass == .regular,
            layoutDirection: context.environment.layoutDirection
        )
    }

    private var activity: Coordinator.Activity {
        Coordinator.Activity(places: activityPlaces, bar: activityBar, content: accessoryContent)
    }

    @MainActor
    final class Coordinator: NSObject, UITabBarControllerDelegate, UITabBarController.Sidebar.Delegate {
        private var selection: Binding<RootView>
        private var isLoggedIn: Bool
        private var content: (RootView) -> AnyView
        private weak var controller: DuoTabBarController?
        private var hosts = [RootView: DuoTabHostingController]()
        private var tabs = [RootView: UITab]()
        private var contexts = [RootView: DuoTabContext]()
        private let surroundContent = DuoTabGroupContentController()
        private let ogsContent = DuoTabGroupContentController()
        private var surroundGroup: UITabGroup!
        private var ogsGroup: UITabGroup!
        private var topology: [String] = []
        private var changingTabs = false
        private var regularWidth = false
        private var previousBoundsSize: CGSize?
        private var pendingMetrics: DuoTabMetrics?
        private var deliveredMetrics: DuoTabMetrics?
        private var metricsDeliveryScheduled = false
        private var sidebarTransitionID = UUID()
        private var sidebarTransitionInProgress = false
        private var hiddenHostBaselines = [DuoHostBaselineKey: UIEdgeInsets]()
        #if DEBUG
        private var previousDiagnostic = ""
        #endif

        // MARK: The Activity bar's records
        //
        // UIKit's accessory follows these and the window's bar state
        // (`ActivityBarHostState`), never isTabBarHidden, the drawer's
        // isHidden or a frame. Each changes only outside layout: around
        // setTabBarHidden, a main-queue turn after a notification, a trait
        // change or the drawer starting to show, or at a timer.

        /// What MainView gives the bar.
        struct Activity {
            let places: ActivityPlaceRegistry
            let bar: ActivityBarState
            let content: (AnyView) -> AnyView
        }

        private let accessory = ActivityAccessoryHost(container: .duoTabContainer)
        private var activityPlaces: ActivityPlaceRegistry?
        private var activityBar: ActivityBarState?
        private var registrySubscription: AnyCancellable?
        private var keyboardSubscription: AnyCancellable?
        /// The tab-bar state last asked of UIKit: hidden just before
        /// setTabBarHidden(true), shown just after setTabBarHidden(false).
        private var requestedTabBar = ActivityTabBarRecord.shown
        /// A setTabBarHidden call runs. A request made inside its layout
        /// waits for it to return, so the record never changes mid-call.
        private var tabBarChangeInProgress = false
        private var tabBarRequestWaits = false
        /// `applyTabBarVisibility` runs its steps.
        private var tabBarStepsInProgress = false
        /// The accessory is being set or cleared (`changeAccessory`). UIKit
        /// lays the container out inside that call, and SwiftUI can show a
        /// game that was waiting to be pushed inside that layout. The game
        /// then asks for its tab bar to hide: answered there, the accessory
        /// was cleared and the tab bar hidden inside UIKit's own set, which
        /// left the bar drawn over the game with no accessory to clear
        /// (iOS 27.0 and 27.1). So such a request, and a recompute, wait
        /// for the call to return, as a request made inside
        /// `setTabBarHidden` does.
        private var accessoryChangeInProgress = false
        private var accessoryRecomputeWaits = false
        /// The container's view has come into a window: the first set waits
        /// for it, or the closed Duo's accessory would be a short capsule.
        private var isInWindow = false
        /// The drawer as the accessory sees it: shown a main-queue turn after
        /// it starts to show, until `ActivityAccessoryOrder.drawerReturnDelay`
        /// after its close completes.
        private var isDrawerShown = false
        /// The close whose completion started the drawer record's return.
        private var drawerReturn: UUID?
        /// The running drawer transition opens the drawer.
        private var sidebarTransitionShows = false
        private var isKeyboardOverWindow = false
        private var barTraits = DuoBarTraits()
        private var barTraitsReadScheduled = false
        /// The traits each running size transition began with, oldest first.
        private var transitionStarts: [DuoBarTraits] = []
        /// The window has first appeared, for the Debug minimize flag's
        /// after-launch value.
        private var afterLaunch = false

        init(selection: Binding<RootView>, isLoggedIn: Bool, content: @escaping (RootView) -> AnyView) {
            self.selection = selection
            self.isLoggedIn = isLoggedIn
            self.content = content
        }

        func makeController(regularWidth: Bool, layoutDirection: LayoutDirection,
                            activity: Activity) -> UITabBarController {
            let controller = DuoTabBarController()
            self.controller = controller
            #if DEBUG
            controller.view.accessibilityIdentifier = "navigation.container.duo"
            #endif
            controller.delegate = self
            controller.mode = .tabSidebar
            controller.sidebar.preferredPlacement = .sidebar
            controller.sidebar.preferredLayout = .overlap
            controller.sidebar.isHidden = true
            controller.sidebar.delegate = self
            controller.onLayout = { [weak self] in self?.layoutDidChange() }
            controller.onHorizontalSizeClassChange = { [weak self] regular in
                self?.hiddenHostBaselines.removeAll()
                self?.applyTabs(regularWidth: regular)
            }
            controller.onWillTransition = { [weak self, weak controller] in
                controller?.sidebar.isHidden = true
                if let self { self.transitionStarts.append(self.barTraits) }
            }
            controller.onIsAppearing = { [weak self] in self?.viewIsAppearing() }
            controller.onTransitionCompleted = { [weak self] in self?.sizeTransitionCompleted() }
            controller.onBarTraitsChange = { [weak self] in self?.scheduleBarTraitsRead() }
            connect(activity)
            // The minimize behavior here; never the accessory, which waits
            // for the view to be in a window.
            applyMinimize(phase: "make")
            isKeyboardOverWindow = ActivityDockedKeyboard.shared.isShown
            keyboardSubscription = ActivityDockedKeyboard.shared.$isShown.dropFirst()
                .sink { [weak self] shown in self?.keyboardDidChange(shown) }

            for root in RootView.allCases {
                let tabContext = DuoTabContext()
                tabContext.onTabBarVisibilityChange = { [weak self] in
                    self?.applyTabBarVisibility()
                }
                tabContext.onToggleSidebar = { [weak self] in
                    self?.toggleSidebar()
                }
                contexts[root] = tabContext
                let host = DuoTabHostingController(rootView: hostedContent(root))
                host.onLayout = { [weak self] in self?.measureLayout() }
                hosts[root] = host
                let tab = UITab(
                    title: root.title,
                    image: UIImage(systemName: root.systemImage),
                    identifier: root.rawValue
                ) { _ in host }
                // The app owns destination order; there is no sidebar editing.
                tab.preferredPlacement = .fixed
                tab.accessibilityIdentifier = accessibilityIdentifier(root)
                tabs[root] = tab
            }
            surroundGroup = UITabGroup(
                title: "Surround", image: nil, identifier: "surround.group", children: []
            ) { [surroundContent] _ in surroundContent }
            surroundGroup.preferredPlacement = .fixed
            surroundGroup.sidebarAppearance = .rootSection
            ogsGroup = UITabGroup(
                title: "OGS", image: nil, identifier: "ogs.group", children: []
            ) { [ogsContent] _ in ogsContent }
            ogsGroup.preferredPlacement = .fixed
            ogsGroup.sidebarAppearance = .rootSection
            applyLayoutDirection(layoutDirection)
            applyTabs(regularWidth: regularWidth)
            return controller
        }

        func update(
            selection: Binding<RootView>,
            isLoggedIn: Bool,
            messagesBadgeCount: Int,
            content: @escaping (RootView) -> AnyView,
            activity: Activity,
            regularWidth: Bool,
            layoutDirection: LayoutDirection
        ) {
            self.selection = selection
            self.isLoggedIn = isLoggedIn
            self.content = content
            connect(activity)
            applyLayoutDirection(layoutDirection)
            for (root, host) in hosts {
                host.rootView = hostedContent(root)
                tabs[root]?.title = root.title
            }
            tabs[.privateMessages]?.badgeValue = messagesBadgeCount > 0 ? String(messagesBadgeCount) : nil
            applyTabs(regularWidth: regularWidth)
            // The bar state, sign-in or a tab's content changed.
            recomputeAccessory(reason: "update")
            measureLayout()
        }

        /// MainView's inputs; the registry is subscribed to once.
        private func connect(_ activity: Activity) {
            if activityPlaces !== activity.places {
                activityPlaces = activity.places
                // Sent after the settled state is stored, a main-queue turn
                // after the screens change.
                registrySubscription = activity.places.stateDidChange
                    .sink { [weak self] _ in self?.recomputeAccessory(reason: "registry") }
            }
            activityBar = activity.bar
            accessory.setEnvironment(activity.content)
        }

        private func selectedTabRoot(of controller: UITabBarController) -> RootView {
            controller.selectedTab.flatMap { RootView(rawValue: $0.identifier) } ?? selectedRoot
        }

        private func hostedContent(_ root: RootView) -> AnyView {
            AnyView(content(root).environment(\.duoTabContext, contexts[root]))
        }

        private var selectedRoot: RootView {
            let root = selection.wrappedValue
            return !isLoggedIn && (root == .profile || root == .privateMessages) ? .home : root
        }

        private func applyLayoutDirection(_ direction: LayoutDirection) {
            guard let controller else { return }
            let attribute: UISemanticContentAttribute = direction == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
            if controller.view.semanticContentAttribute != attribute {
                controller.sidebar.isHidden = true
                hiddenHostBaselines.removeAll()
                controller.view.semanticContentAttribute = attribute
            }
        }

        private func applyTabs(regularWidth: Bool) {
            guard let controller, let surroundGroup, let ogsGroup, !changingTabs else { return }
            self.regularWidth = regularWidth
            let root = selectedRoot
            if let currentTab = controller.selectedTab, currentTab.identifier != root.rawValue {
                // External routes and account redirects use the same close
                // policy as a user selecting a destination in the sidebar.
                controller.sidebar.isHidden = true
            }
            var primaryRoots: [RootView] = [.home, .publicGames]
            if isLoggedIn { primaryRoots.append(.privateMessages) }
            var desiredRoots = primaryRoots
            if regularWidth {
                if isLoggedIn { desiredRoots.append(.profile) }
            } else {
                desiredRoots.append(.browser)
                if [.profile, .settings, .about, .forums].contains(root) {
                    desiredRoots.append(root)
                }
            }
            let desiredTopology = desiredRoots.map(\.rawValue)
                + (regularWidth ? ["surround.group", "ogs.group"] : [])
                + (regularWidth && root == .forums ? ["ogs.forums"] : [])

            changingTabs = true
            defer { changingTabs = false }
            if topology != desiredTopology {
                controller.performBatchUpdates {
                    // Detach before reparenting: a UITab cannot simultaneously
                    // be a root tab and a child of a group.
                    controller.setTabs(primaryRoots.compactMap { tabs[$0] }, animated: false)
                    surroundContent.show(nil)
                    ogsContent.show(nil)
                    surroundGroup.children = []
                    ogsGroup.children = []
                    var desiredTabs = desiredRoots.compactMap { tabs[$0] }
                    if regularWidth {
                        let surroundRoots: [RootView] = [.settings, .about]
                        let ogsRoots: [RootView] = root == .forums ? [.browser, .forums] : [.browser]
                        surroundGroup.children = surroundRoots.compactMap { tabs[$0] }
                        ogsGroup.children = ogsRoots.compactMap { tabs[$0] }
                        desiredTabs += [surroundGroup, ogsGroup]
                    }
                    controller.setTabs(desiredTabs, animated: false)
                    controller.selectedTab = tabs[root]
                }
                topology = desiredTopology
            } else if controller.selectedTab !== tabs[root] {
                controller.selectedTab = tabs[root]
            }
            if regularWidth {
                // A group's provider supplies its displayed root when no
                // managing navigation controller is set. Forward its selected
                // leaf here; SwiftUI remains the sole navigation-stack owner.
                if root == .settings || root == .about {
                    surroundGroup.selectedChild = tabs[root]
                    surroundContent.show(hosts[root])
                } else if root == .browser || root == .forums {
                    ogsGroup.selectedChild = tabs[root]
                    ogsContent.show(hosts[root])
                }
            }
            applyTabBarVisibility()
            #if DEBUG
            if ProcessInfo.processInfo.environment["SURROUND_DUO_SIDEBAR_DIAGNOSTICS"] == "1" {
                let selectedController = controller.selectedViewController.map { String(describing: type(of: $0)) } ?? "none"
                let host = hosts[root]
                let parent = host?.parent.map { String(describing: type(of: $0)) } ?? "none"
                let group = tabs[root]?.parent
                let groupController = group?.viewController
                print("DUO-SELECTION root=\(root.rawValue) selectedController=\(selectedController) hostParent=\(parent) hostWindow=\(host?.viewIfLoaded?.window != nil) groupWindow=\(groupController?.viewIfLoaded?.window != nil)")
            }
            #endif
        }

        private func toggleSidebar() {
            guard let controller, controller.sidebar.isAvailable else { return }
            controller.sidebar.isHidden.toggle()
        }

        /// Shows or hides the tab bar as the selected tab asks, in
        /// `ActivityAccessoryOrder`'s order: a hide records hidden and clears
        /// the accessory before setTabBarHidden(true); a show records shown
        /// and sets it after setTabBarHidden(false). The tab bar changes only
        /// where UIKit's differs from the request, as it always has; every
        /// call recomputes, since a tab switch to Messages with a
        /// conversation in its pane changes no tab bar but clears the bar.
        private func applyTabBarVisibility() {
            guard let controller else { return }
            guard !tabBarChangeInProgress else {
                // Asked inside setTabBarHidden's own layout: the record holds
                // until the call returns, and the request is applied then.
                tabBarRequestWaits = true
                recomputeAccessory(reason: "tabs.duringChange")
                return
            }
            guard !accessoryChangeInProgress else {
                // Asked inside the accessory's own set or clear: applied
                // once that call has returned (`recomputeAccessory`).
                tabBarRequestWaits = true
                return
            }
            tabBarStepsInProgress = true
            let root = selectedTabRoot(of: controller)
            let hidden = contexts[root]?.prefersTabBarHidden ?? false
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
                    changeAccessory(reason: reason) {
                        accessory.clearWithoutAnimation(on: controller, reason: reason)
                    }
                case .changeTabBar(let hidden):
                    guard controller.isTabBarHidden != hidden else { continue }
                    // Toolbar changes require their own closed baseline; they must
                    // never be misclassified as sidebar occlusion.
                    controller.sidebar.isHidden = true
                    hiddenHostBaselines.removeAll()
                    tabBarChangeInProgress = true
                    controller.setTabBarHidden(hidden, animated: controller.view.window != nil)
                    tabBarChangeInProgress = false
                }
            }
            tabBarStepsInProgress = false
            if tabBarRequestWaits {
                tabBarRequestWaits = false
                applyTabBarVisibility()
            }
        }

        /// The drawer closes before UIKit acts on a choice made in it. When
        /// the choice is the selected tab, UIKit pops that tab's stack by
        /// itself between this call and `didSelectTab`, and a drawer closed
        /// there would lay the container out inside that pop. The list then
        /// came back while the window still held its game, and put the
        /// game's route back, so the game could not be opened again (iOS
        /// 27.1). The stack is now the only record of its games, and no list
        /// puts a route back; the drawer still closes first.
        func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
            if !changingTabs, RootView(rawValue: tab.identifier) != nil {
                tabBarController.sidebar.isHidden = true
            }
            return true
        }

        func tabBarController(_ tabBarController: UITabBarController, didSelectTab selectedTab: UITab, previousTab: UITab?) {
            guard !changingTabs, let root = RootView(rawValue: selectedTab.identifier) else { return }
            if selection.wrappedValue != root { selection.wrappedValue = root }
            tabBarController.sidebar.isHidden = true
            applyTabs(regularWidth: regularWidth)
            measureLayout()
        }

        func tabBarController(_ tabBarController: UITabBarController, sidebarAvailabilityDidChange sidebar: UITabBarController.Sidebar) {
            if !sidebar.isAvailable {
                sidebar.isHidden = true
                // A drawer that goes with its availability may send no
                // transition; the record follows UIKit a turn later.
                DispatchQueue.main.async { [weak self] in self?.seedDrawerRecord(reason: "drawer.unavailable") }
            }
            applyTabs(regularWidth: tabBarController.traitCollection.horizontalSizeClass == .regular)
            measureLayout()
        }

        func tabBarController(_ tabBarController: UITabBarController, sidebarVisibilityWillChange sidebar: UITabBarController.Sidebar, animator: any UITabBarController.Sidebar.Animating) {
            // Set the guard before native layout starts. Publishing geometry
            // later must not let content cache an animated inset as its hidden
            // baseline, including the last frame of a closing animation.
            sidebarTransitionID = UUID()
            sidebarTransitionInProgress = true
            let transitionID = sidebarTransitionID
            // isHidden already holds where the drawer is going.
            let showing = !sidebar.isHidden
            sidebarTransitionShows = showing
            for context in contexts.values { context.setSidebarTransitionInProgress(true) }
            #if DEBUG && MAIN_APP
            NoticesHostProbeLog.event("bar.drawer", [("event", "willChange"),
                                                     ("showing", NoticesHostProbeLog.flag(showing))])
            #endif
            if showing {
                // The bar steps aside a main-queue turn later: a change to
                // the accessory inside this call snaps the drawer open and
                // loses its completion.
                drawerReturn = nil
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.sidebarTransitionID == transitionID else { return }
                    self.setDrawerRecord(true, reason: "drawer.willShow")
                }
            }
            animator.addAnimations { [weak self] in self?.measureLayout() }
            animator.addCompletion { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.sidebarTransitionID == transitionID else { return }
                    // Nonanimated completions may run before UIKit has
                    // finished the setter's layout pass. Read settled geometry
                    // on the next main turn before releasing the guard.
                    self.controller?.view.layoutIfNeeded()
                    self.measureLayout()
                    self.deliverMetrics()
                    self.sidebarTransitionInProgress = false
                    for context in self.contexts.values { context.setSidebarTransitionInProgress(false) }
                    self.measureLayout()
                    #if DEBUG && MAIN_APP
                    NoticesHostProbeLog.event("bar.drawer", [("event", "completed"),
                                                             ("showing", NoticesHostProbeLog.flag(showing))])
                    #endif
                    if !showing { self.scheduleDrawerReturn(after: transitionID) }
                }
            }
        }

        private func layoutDidChange() {
            guard let controller else { return }
            let size = controller.view.bounds.size
            if let previousBoundsSize, previousBoundsSize != size {
                controller.sidebar.isHidden = true
                hiddenHostBaselines.removeAll()
            }
            previousBoundsSize = size
            measureLayout()
            #if DEBUG && MAIN_APP
            // Only logs.
            accessory.logFrame()
            if let window = controller.view.window {
                let divisions = controller.view.activityDivisionFrames.map { controller.view.convert($0, to: window) }
                NoticesHostProbeLog.event("duo.divisions", [
                    ("divisions", divisions.map { NoticesHostProbeLog.rect($0) }.joined(separator: ";")),
                ], key: "duo.divisions")
            }
            #endif
        }

        // MARK: The Activity bar

        /// Sets UIKit's accessory where `ActivityBarHostState` says it shows,
        /// from the records, the registry's settled place for the selected
        /// tab and the window's bar state, and clears it otherwise. A call
        /// inside a layout reads the same records, so it gives the same
        /// answer.
        private func recomputeAccessory(reason: String) {
            guard let controller else { return }
            guard !accessoryChangeInProgress else {
                // Asked inside the accessory's own set or clear: once more
                // when that call has returned, from the records as they
                // are then.
                accessoryRecomputeWaits = true
                return
            }
            let facts = ActivityHostPolicy.Facts.current(.duoTabContainer)
            let overrides = ActivityBarHosting.overrides(afterLaunch: afterLaunch)
            let placement = ActivityHostPolicy.hosts(for: facts, overrides: overrides).connectionStatus
            let content = activityBar.flatMap { ActivityBarHosting.content($0, placement: placement) }
            var state = ActivityBarHostState(facts: facts, overrides: overrides)
            state.placeHidesBar = activityPlaces?.hidesActivity(in: selectedTabRoot(of: controller)) ?? false
            state.hasContent = content != nil
            state.requestedTabBar = requestedTabBar
            state.isInWindow = isInWindow
            state.isDrawerShown = isDrawerShown
            state.isKeyboardOverWindow = isKeyboardOverWindow
            state.hasBottomTabBar = barTraits.hasBottomTabBar
            state.isCompactHeight = barTraits.isCompactHeight
            changeAccessory(reason: reason) {
                accessory.apply(state, content: content, traits: barTraits.bar,
                                isOffline: activityBar.map(ActivityBarHosting.isOffline) ?? false,
                                to: controller, animated: controller.view.window != nil, reason: reason)
            }
        }

        /// Runs one set or clear of UIKit's accessory, then what was asked
        /// inside it (`ActivityAccessoryOrder.afterAccessoryChange`): a
        /// tab-bar request, or else a recompute. Inside
        /// `applyTabBarVisibility`'s steps the request stays for their end,
        /// which recomputes, so a recompute asked with it never reads the
        /// record the request is about to change.
        private func changeAccessory(reason: String, _ change: () -> Void) {
            let insideAnother = accessoryChangeInProgress
            accessoryChangeInProgress = true
            change()
            accessoryChangeInProgress = insideAnother
            // The change this one is inside does it.
            guard !insideAnother else { return }
            let next = ActivityAccessoryOrder.afterAccessoryChange(
                tabBarRequestWaits: tabBarRequestWaits, recomputeWaits: accessoryRecomputeWaits,
                insideTabBarSteps: tabBarStepsInProgress || tabBarChangeInProgress
            )
            // Whatever follows recomputes.
            accessoryRecomputeWaits = false
            switch next {
            case .applyTabBarRequest:
                tabBarRequestWaits = false
                applyTabBarVisibility()
            case .recompute:
                recomputeAccessory(reason: reason)
            case .nothing:
                break
            }
        }

        /// The first set comes here, once the view is in a window, with the
        /// traits and the drawer as UIKit has them then.
        private func viewIsAppearing() {
            guard let controller else { return }
            recordBarTraits(controller.traitCollection, reason: "isAppearing", recomputes: false)
            if !isInWindow {
                isInWindow = true
                // UIKit restores an open drawer at launch.
                seedDrawerRecord(reason: "isAppearing", recomputes: false)
                #if DEBUG && MAIN_APP
                DispatchQueue.main.async { [weak self] in
                    self?.afterLaunch = true
                    self?.applyMinimize(phase: "afterLaunch")
                }
                #endif
            }
            recomputeAccessory(reason: "isAppearing")
        }

        /// After each fold, unfold or turn: cleared without animation, then
        /// set again sized for the new pose, unless a record holds it
        /// cleared. Set before, an accessory keeps the width UIKit gave it,
        /// such as a short capsule after a fold from a tall pose. An iPhone's
        /// turn with its bottom tab bar on both sides only recomputes: UIKit
        /// sizes that accessory itself, and a set again would blink it out
        /// and fade it back in as the turn ends.
        private func sizeTransitionCompleted() {
            guard let controller else { return }
            let start = transitionStarts.isEmpty ? barTraits : transitionStarts.removeFirst()
            recordBarTraits(controller.traitCollection, reason: "transition", recomputes: false)
            // The transition closed the drawer before it began.
            seedDrawerRecord(reason: "transition", recomputes: false)
            let setsAgain = !(start.hasBottomTabBar && barTraits.hasBottomTabBar)
            #if DEBUG && MAIN_APP
            NoticesHostProbeLog.event("bar.transition", [("event", "completed"),
                                                         ("setsAgain", NoticesHostProbeLog.flag(setsAgain))])
            #endif
            guard setsAgain else {
                recomputeAccessory(reason: "transition")
                return
            }
            for step in ActivityAccessoryOrder.sizeTransitionCompleted {
                switch step {
                case .clearWithoutAnimation:
                    changeAccessory(reason: "transition") {
                        accessory.clearWithoutAnimation(on: controller, reason: "transition")
                    }
                case .recompute: recomputeAccessory(reason: "transition")
                case .record, .changeTabBar: break
                }
            }
        }

        private func setDrawerRecord(_ shown: Bool, reason: String, recomputes: Bool = true) {
            guard shown != isDrawerShown else { return }
            isDrawerShown = shown
            #if DEBUG && MAIN_APP
            NoticesHostProbeLog.event("bar.drawer", [("event", "record"), ("shown", NoticesHostProbeLog.flag(shown)),
                                                     ("reason", reason)])
            #endif
            if recomputes { recomputeAccessory(reason: reason) }
        }

        /// The bar comes back this long after the drawer's close completes,
        /// which UIKit reports as the slide begins: a set then would snap the
        /// drawer shut.
        private func scheduleDrawerReturn(after transitionID: UUID) {
            drawerReturn = transitionID
            DispatchQueue.main.asyncAfter(deadline: .now() + ActivityAccessoryOrder.drawerReturnDelay) { [weak self] in
                guard let self, self.drawerReturn == transitionID, self.sidebarTransitionID == transitionID else { return }
                self.drawerReturn = nil
                self.setDrawerRecord(false, reason: "drawer.returned")
            }
        }

        /// The drawer as UIKit has it, read only while no drawer transition
        /// runs or waits to return. While one opens, as UIKit restoring an
        /// open drawer at launch, the record is shown already, so nothing
        /// changes the accessory before that slide ends.
        private func seedDrawerRecord(reason: String, recomputes: Bool = true) {
            guard let controller, drawerReturn == nil else { return }
            if sidebarTransitionInProgress {
                if sidebarTransitionShows { setDrawerRecord(true, reason: reason, recomputes: recomputes) }
                return
            }
            setDrawerRecord(controller.sidebar.isAvailable && !controller.sidebar.isHidden, reason: reason,
                            recomputes: recomputes)
        }

        private func keyboardDidChange(_ shown: Bool) {
            guard shown != isKeyboardOverWindow else { return }
            isKeyboardOverWindow = shown
            #if DEBUG && MAIN_APP
            NoticesHostProbeLog.event("bar.keyboard", [("visible", NoticesHostProbeLog.flag(shown))])
            #endif
            recomputeAccessory(reason: "keyboard")
        }

        /// A size class or the bar edge changed, inside trait propagation:
        /// read them a main-queue turn later.
        private func scheduleBarTraitsRead() {
            guard !barTraitsReadScheduled else { return }
            barTraitsReadScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.barTraitsReadScheduled = false
                guard let controller = self.controller else { return }
                self.recordBarTraits(controller.traitCollection, reason: "traits", recomputes: true)
            }
        }

        private func recordBarTraits(_ traits: UITraitCollection, reason: String, recomputes: Bool) {
            let next = DuoBarTraits(traits)
            guard next != barTraits else { return }
            barTraits = next
            #if DEBUG && MAIN_APP
            let flag = NoticesHostProbeLog.flag
            NoticesHostProbeLog.event("duo.state", [
                ("reason", reason), ("compactWidth", flag(next.isCompactWidth)),
                ("compactHeight", flag(next.isCompactHeight)), ("verticalBarEdge", flag(next.hasVerticalBarEdge)),
                ("bottomTabBar", flag(next.hasBottomTabBar)),
                ("sidebarAvailable", flag(controller?.sidebar.isAvailable == true)),
                ("window", NoticesHostProbeLog.rect(controller?.view.window?.bounds)),
            ])
            #endif
            if recomputes { recomputeAccessory(reason: reason) }
        }

        /// The policy's minimize behavior: on scroll down from iOS 27.0.
        private func applyMinimize(phase: String) {
            guard let controller else { return }
            let minimize = ActivityHostPolicy.hosts(
                for: .current(.duoTabContainer), overrides: ActivityBarHosting.overrides(afterLaunch: afterLaunch)
            ).minimize
            controller.setActivityMinimizeBehavior(minimize)
            #if DEBUG && MAIN_APP
            NoticesHostProbeLog.event("minimize.applied", [
                ("container", "duoTabContainer"), ("minimize", minimize?.rawValue ?? "untouched"), ("phase", phase),
            ])
            #endif
        }

        private func measureLayout() {
            guard let controller, controller.isViewLoaded else { return }
            let root = controller.selectedTab.flatMap { RootView(rawValue: $0.identifier) } ?? selectedRoot
            guard let host = hosts[root],
                  host.isViewLoaded, let window = host.view.window else { return }
            let bounds = host.view.bounds
            let physicalFrame = host.view.convert(window.safeAreaLayoutGuide.layoutFrame, from: window)
            let physicalLeft = max(0, physicalFrame.minX - bounds.minX)
            let physicalRight = max(0, bounds.maxX - physicalFrame.maxX)
            let hostInsets = host.view.safeAreaInsets
            let sidebarVisible = controller.sidebar.isAvailable && !controller.sidebar.isHidden
            let rightToLeft = host.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let baselineKey = DuoHostBaselineKey(
                root: root,
                width: bounds.width,
                height: bounds.height,
                physicalLeft: physicalLeft,
                physicalRight: physicalRight,
                rightToLeft: rightToLeft
            )
            if !sidebarVisible && !sidebarTransitionInProgress {
                hiddenHostBaselines[baselineKey] = hostInsets
            }
            let closedInsets = hiddenHostBaselines[baselineKey]
            if sidebarVisible && closedInsets == nil && !sidebarTransitionInProgress {
                // A new pose or chrome configuration needs one settled hidden
                // measurement before we can attribute any inset to its drawer.
                controller.sidebar.isHidden = true
                return
            }
            let sidebarLeft = sidebarVisible ? max(0, hostInsets.left - (closedInsets?.left ?? hostInsets.left)) : 0
            let sidebarRight = sidebarVisible ? max(0, hostInsets.right - (closedInsets?.right ?? hostInsets.right)) : 0
            let metrics = DuoTabMetrics(
                sidebarAvailable: controller.sidebar.isAvailable,
                sidebarVisible: sidebarVisible,
                horizontalSidebarInsets: EdgeInsets(
                    top: 0,
                    leading: rightToLeft ? sidebarRight : sidebarLeft,
                    bottom: 0,
                    trailing: rightToLeft ? sidebarLeft : sidebarRight
                ),
                physicalHorizontalInsets: EdgeInsets(
                    top: 0,
                    leading: rightToLeft ? physicalRight : physicalLeft,
                    bottom: 0,
                    trailing: rightToLeft ? physicalLeft : physicalRight
                ),
                layoutSize: bounds.size
            )
            pendingMetrics = metrics
            if !metricsDeliveryScheduled {
                metricsDeliveryScheduled = true
                // Layout callbacks run during SwiftUI updates. Coalesce to the
                // current geometry and deliver after that update completes.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.metricsDeliveryScheduled = false
                    self.deliverMetrics()
                }
            }
            #if DEBUG
            if ProcessInfo.processInfo.environment["SURROUND_DUO_SIDEBAR_DIAGNOSTICS"] == "1" {
                let contentFrame = host.view.convert(controller.contentLayoutGuide.layoutFrame, from: controller.view)
                let selectedController = controller.selectedViewController.map { String(describing: type(of: $0)) } ?? "none"
                let hostParent = host.parent.map { String(describing: type(of: $0)) } ?? "none"
                let group = controller.selectedTab?.parent
                let groupController = group?.viewController.map { String(describing: type(of: $0)) } ?? "none"
                let diagnostic = "root=\(controller.selectedTab?.identifier ?? "none") selectedController=\(selectedController) hostParent=\(hostParent) groupController=\(groupController) bounds=\(bounds) safe=\(hostInsets) closed=\(String(describing: closedInsets)) sidebarDelta=(left:\(sidebarLeft),right:\(sidebarRight)) margins=\(host.view.layoutMargins) physical=\(physicalFrame) content=\(contentFrame) available=\(metrics.sidebarAvailable) visible=\(sidebarVisible) transitioning=\(sidebarTransitionInProgress)"
                if diagnostic != previousDiagnostic {
                    previousDiagnostic = diagnostic
                    print("DUO-SIDEBAR \(diagnostic)")
                }
            }
            #endif
        }

        private func deliverMetrics() {
            guard let latest = pendingMetrics, latest != deliveredMetrics else { return }
            deliveredMetrics = latest
            for context in contexts.values { context.update(latest) }
        }

        private func accessibilityIdentifier(_ root: RootView) -> String? {
            switch root {
            case .home: return SurroundUITestContract.AccessibilityID.navigationHome
            case .publicGames: return SurroundUITestContract.AccessibilityID.navigationPublicGames
            case .privateMessages: return SurroundUITestContract.AccessibilityID.navigationMessages
            case .profile: return SurroundUITestContract.AccessibilityID.navigationProfile
            case .settings: return SurroundUITestContract.AccessibilityID.navigationSettings
            case .about: return SurroundUITestContract.AccessibilityID.navigationAbout
            case .browser: return SurroundUITestContract.AccessibilityID.navigationBrowser
            case .forums: return nil
            }
        }
    }
}

/// The container's traits as the Activity bar reads them: the closed Duo's
/// one-line form, the keyboard's rule and the drawer's step-aside.
private struct DuoBarTraits: Equatable {
    var isCompactWidth = true
    var isCompactHeight = false
    /// The tabs run along a vertical edge: the closed Duo's rail.
    var hasVerticalBarEdge = false

    init() {}

    init(_ traits: UITraitCollection) {
        isCompactWidth = traits.horizontalSizeClass != .regular
        isCompactHeight = traits.verticalSizeClass == .compact
        hasVerticalBarEdge = traits.activityHasVerticalBarEdge
    }

    /// A bottom tab bar, which a docked keyboard covers with the bar: an
    /// iPhone in compact width. The Duo has a rail or its drawer, and a Max
    /// in landscape its drawer.
    var hasBottomTabBar: Bool { isCompactWidth && !hasVerticalBarEdge }

    var bar: ActivityBarTraits {
        ActivityBarTraits(bar: .uiKitAccessory, container: .duoTabContainer, isCompactWidth: isCompactWidth,
                          isCompactHeight: isCompactHeight, hasVerticalBarEdge: hasVerticalBarEdge)
    }
}

@available(iOS 27.0, *)
private final class DuoTabGroupContentController: UIViewController {
    private var displayedHost: UIViewController?
    private var childConstraints: [NSLayoutConstraint] = []
    private var childTranslatedAutoresizingMask = true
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
            NSLayoutConstraint.deactivate(childConstraints)
            previous.view.removeFromSuperview()
            previous.view.translatesAutoresizingMaskIntoConstraints = childTranslatedAutoresizingMask
            previous.removeFromParent()
        }
        displayedHost = host
        childConstraints = []
        if let host {
            // Native selection may already have attached the leaf while
            // displaying its group root. This container owns the forwarding
            // relationship, and releases it before compact promotion.
            if host.parent != nil {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
            addChild(host)
            childTranslatedAutoresizingMask = host.view.translatesAutoresizingMaskIntoConstraints
            host.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(host.view)
            childConstraints = [
                host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                host.view.topAnchor.constraint(equalTo: view.topAnchor),
                host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ]
            NSLayoutConstraint.activate(childConstraints)
            host.didMove(toParent: self)
        }
        if hasAppeared {
            previous?.endAppearanceTransition()
            host?.endAppearanceTransition()
        }
        setNeedsStatusBarAppearanceUpdate()
    }

    override var childForStatusBarStyle: UIViewController? { displayedHost }
    override var childForStatusBarHidden: UIViewController? { displayedHost }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        hasAppeared = false
        super.viewWillDisappear(animated)
    }
}

@available(iOS 27.0, *)
private final class DuoTabBarController: UITabBarController {
    var onLayout: (() -> Void)?
    var onHorizontalSizeClassChange: ((Bool) -> Void)?
    var onWillTransition: (() -> Void)?
    /// The view is in a window, with its traits, before its first layout.
    var onIsAppearing: (() -> Void)?
    /// A fold, unfold or turn has finished.
    var onTransitionCompleted: (() -> Void)?
    /// A size class or the vertical bar edge may have changed.
    var onBarTraitsChange: (() -> Void)?

    /// The window's SwiftUI host tracks no keyboard, as with an iPad's tabs
    /// (`IPadTabContainer`).
    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        enclosingSwiftUIHost?.safeAreaRegions.remove(.keyboard)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (controller: DuoTabBarController, _: UITraitCollection) in
            controller.onHorizontalSizeClassChange?(controller.traitCollection.horizontalSizeClass == .regular)
        }
        let barTraits: [UITrait] = [UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]
            + UITraitCollection.activityTraitsAffectingVerticalBarEdge
        registerForTraitChanges(barTraits) { (controller: DuoTabBarController, _: UITraitCollection) in
            controller.onBarTraitsChange?()
        }
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        onIsAppearing?()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        onLayout?()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        onWillTransition?()
        super.viewWillTransition(to: size, with: coordinator)
        let queued = coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.onTransitionCompleted?() }
        // Not queued, the change happens as this returns: complete after it.
        if !queued { DispatchQueue.main.async { [weak self] in self?.onTransitionCompleted?() } }
    }
}

@available(iOS 27.0, *)
private final class DuoTabHostingController: UIHostingController<AnyView> {
    var onLayout: (() -> Void)?

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        onLayout?()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        onLayout?()
    }
}
#endif
