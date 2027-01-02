//
//  MacStoreSheet.swift
//  Surround
//

#if targetEnvironment(macCatalyst)
import SwiftUI

extension EnvironmentValues {
    /// One control row for a sheet, including all its pushed screens.
    /// A picker inside another stack keeps its own Restore button.
    @Entry var macStoreShowsSupport: Binding<Bool>?
}

/// Local sheets do not all have a route. Report them to their window so
/// its menu can react on presentation and again on dismissal, including
/// when the presenting page leaves the view hierarchy.
private struct LocalMacPresentation: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension View {
    func localMacPresentation(_ presented: Bool) -> some View {
        transformPreference(LocalMacPresentation.self) { $0 = $0 || presented }
    }
}

private extension FocusedValues {
    @Entry var macStoreWindow: NavigationService?
    @Entry var macRestoreRequest: Binding<Bool>?
}

struct MacStoreCommands: Commands {
    @FocusedValue(\.macStoreWindow) private var navigation
    @FocusedBinding(\.macRestoreRequest) private var restore

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            Divider()
            Button("Themes…") { navigation?.showMacStore(.themes) }
                .disabled(navigation == nil)
            Button("Support Surround…") { navigation?.showMacStore(.support) }
                .disabled(navigation == nil)
            Button("Restore Purchases") {
                guard restore == false, navigation?.canPresentMacSheet == true else { return }
                restore = true
            }
            .disabled(restore != false)
        }
    }
}

extension NavigationService {
    /// Only a main window has a tab stack that can host a trial. Preserve a
    /// detached game (or a demo in another tab) and give the trial its own scene.
    @MainActor
    func openThemeTrial(_ demo: DemoGamePresentation, using openWindow: OpenWindowAction, separately: Bool = false) {
        switch windowRole {
        case .main where !separately && demoGames.presentation == nil:
            demoGames.open(demo)
        case .main, .game(.game):
            let request = GameWindowRequest(demo: demo, id: demo.id, finish: {})
            AppWindowCoordinator.shared.show(request, using: openWindow)
        case .settings, .game(.demo):
            break
        }
    }
}

/// One sheet per window. A demo starts only once the sheet has
/// dismissed, so its board is immediately usable on the first click.
struct MacStorePresentation: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var nav: NavigationService
    @EnvironmentObject private var ogs: OGSService
    @EnvironmentObject private var store: SurroundService
    @State private var pendingDemo: DemoGamePresentation?
    @State private var restoring = false
    @State private var foundNothing = false

    private var canOpen: Bool { ogs.superchatCover == nil && nav.canOfferMacPresentation }

    func body(content: Content) -> some View {
        content
            .appReviewPresentationBlocked(nav.macStore != nil || restoring || foundNothing || pendingDemo != nil)
            .localMacPresentation(restoring || foundNothing || pendingDemo != nil)
            .onPreferenceChange(LocalMacPresentation.self) { presented in
                if nav.hasLocalMacPresentation != presented { nav.hasLocalMacPresentation = presented }
            }
            .focusedSceneValue(\.macStoreWindow, canOpen ? nav : nil)
            .focusedSceneValue(\.macRestoreRequest, canOpen && !store.processingTransaction
                               && !store.themePurchaseStates.values.contains(.buying) ? $restoring : nil)
            .sheet(item: $nav.macStore, onDismiss: finish) { page in
                MacStoreSheet(page: page, store: store, fromDemo: nav.demoGames.presentation != nil) {
                    nav.macStore = nil
                }
                .environment(\.openMacDemo, { demo in
                    pendingDemo = demo
                    nav.macStore = nil
                })
                .environmentObject(ogs)
                .takesNavigation(of: nav)
            }
            .onChange(of: ogs.user?.id) { _, _ in
                pendingDemo = nil
                if nav.macStore != nil { nav.macStore = nil }
            }
            .onChange(of: nav.rootView) { _, _ in
                pendingDemo = nil
                if nav.macStore != nil { nav.macStore = nil }
            }
            .task(id: restoring) {
                guard restoring else { return }
                defer { restoring = false }
                foundNothing = await store.restorePurchases() == .foundNothing
            }
            .alert(Text("Nothing to restore"), isPresented: $foundNothing) {
                Button(role: .cancel) {} label: { Text("OK") }
            } message: {
                Text("No Supporter tier or theme purchase was found for this Apple Account.")
            }
    }

    private func finish() {
        guard let pendingDemo else { return }
        self.pendingDemo = nil
        guard ogs.superchatCover == nil else { return }
        nav.openThemeTrial(pendingDemo, using: openWindow)
    }
}

/// The main window, the demo and Settings share this browser. Each has
/// its own navigation stack and receives its own Done action.
struct MacStoreSheet: View {
    private typealias ID = SurroundUITestContract.AccessibilityID
    let page: MacStorePage
    @ObservedObject var store: SurroundService
    var fromDemo = false
    let close: () -> Void
    @State private var showsSupport = false
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var themeID = SurroundTheme.standard.rawValue

    var body: some View {
        VStack(spacing: 0) {
            AppNavigationStack {
                switch page {
                case .themes:
                    AllThemesView(selection: SurroundTheme.storedBinding($themeID), store: store, offersDemo: !fromDemo)
                case .theme(let theme):
                    ThemePageView(theme: theme, store: store, offersDemo: !fromDemo)
                case .support:
                    SupporterView(offersSingleThemes: !fromDemo)
                }
            }
            .environment(\.macStoreShowsSupport, $showsSupport)
            .environment(\.demoGames, nil)
            .environmentObject(store)
            MacSheetFooter {
                RestoreThemePurchases(store: store, inFooter: true)
                    .fixedSize()
                    .disabled(store.themePurchaseStates.values.contains(.buying))
                if showsSupport {
                    Link("Manage Subscription…", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier(ID.supporterManage)
                }
            } actions: {
                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(ID.themeSheetDone)
            }
        }
        .macSheetSize(width: 600, height: 600)
    }
}
#endif
