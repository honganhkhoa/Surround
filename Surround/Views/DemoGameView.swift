import SwiftUI
import Combine
import AVFoundation

// The demo game: a screen that looks like a game and plays a local one, with
// a tray to try things on it. Theme: any theme, locked ones too. Gameplay:
// the person's real settings, felt on the board. It is built from Game
// Detail's own parts (the theme's scene, the clocks, the board) and shares
// nothing with a live game's connection, turn rules or toolbar.

// MARK: - The local game

/// The demo's game and its clock. Stones of both sides are placed by hand;
/// nothing is sent anywhere.
@MainActor
final class DemoGameSession: ObservableObject {
    @Published private(set) var game: Game
    @Published var pendingMove: Move?
    @Published var pendingPosition: BoardPosition?
    @Published var coordinateRequest: BoardCoordinateRequest?
    private weak var typedStone: BoardPosition?
    /// A move is on its way to the board. Game Detail shows a stone's sound
    /// and impact as it is sent and applies it on the echo; the demo keeps
    /// the same short gap.
    @Published private(set) var isSubmitting = false

    private var timer: AnyCancellable?
    private var speechSynthesizer: AVSpeechSynthesizer?
    private var lastUtterance: String?
    private var lastUtteranceTime = Date.distantPast
    private var submission = 0
    /// When the demo last left the screen, until it comes back.
    private var pausedAt: Date?
    /// The stone on its way to the board: its game and its commit's id.
    private var commitInFlight: (game: Game, id: UUID)?

    init(restoredGame: Game? = nil) {
        // The payload is the app's own; if it ever stops decoding, an empty
        // board still lets the demo open.
        game = restoredGame ?? (try? DemoGame.makeGame())
            ?? Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(-1))
    }

    /// Whether there is anything to take back.
    var canUndo: Bool { pendingMove != nil || game.currentPosition.previousPosition != nil }

    var canEnterCoordinate: Bool { pendingMove == nil && !isSubmitting && coordinateRequest == nil }
    var hasTypedStone: Bool {
        guard let pendingPosition else { return false }
        return pendingPosition === typedStone
    }

    func enterCoordinate() {
        guard canEnterCoordinate else { return }
        coordinateRequest = BoardCoordinateRequest(game: game)
    }

    /// Return in the field is never Submit, even if the demo is trying
    /// one-click play. A later click on the same point is a new choice.
    func stage(_ coordinate: String, from request: BoardCoordinateRequest) {
        guard coordinateRequest?.id == request.id, request.matches(game),
              !isSubmitting, pendingMove == nil, let next = request.candidate(coordinate) else { return }
        typedStone = next.position
        pendingPosition = next.position
        pendingMove = next.move
        coordinateRequest = nil
    }

    /// Starts the clock, or lets it go on after a pause. The turn continues
    /// from where it stopped: time on another screen is not counted, and
    /// time already used is not given back.
    func start(owner: UUID, voiceCountdown: @escaping () -> Bool) {
        guard timerOwner != owner else { return }
        // A window move can attach the new host before the old one
        // disappears. Only the newest host controls this same clock.
        if timerOwner != nil {
            timer?.cancel()
            silence()
        }
        let resuming = timerOwner == nil
        timerOwner = owner
        if resuming, let clock = game.clock {
            if let pausedAt {
                game.clock = DemoGame.resumed(clock, afterPause: Date().timeIntervalSince(pausedAt))
            } else {
                // The first turn starts when the board is first seen.
                game.clock = DemoGame.turned(clock, to: clock.currentPlayerColor)
            }
        }
        pausedAt = nil
        timer = TimeUtilities.shared.timer.receive(on: RunLoop.main).sink { [weak self] _ in
            Task { @MainActor in
                guard self?.timerOwner == owner else { return }
                self?.tick(speaks: voiceCountdown())
            }
        }
    }

    private var timerOwner: UUID?

    func lostFocus(owner: UUID) {
        if timerOwner == owner { silence() }
    }

    func stop(owner: UUID) {
        guard timerOwner == owner else { return }
        timerOwner = nil
        timer?.cancel()
        timer = nil
        pausedAt = Date()
        silence()
    }

    /// Ends a number being spoken, at once.
    private func silence() {
        speechSynthesizer?.stopSpeaking(at: .immediate)
        speechSynthesizer = nil
        lastUtterance = nil
    }

    private func tick(speaks: Bool) {
        game.clock?.calculateTimeLeft(with: DemoGame.timeControlSystem, pauseControl: nil)
        guard speaks else {
            // Voice countdown was turned off: nothing more is said.
            if speechSynthesizer != nil { silence() }
            return
        }
        // A submitted move's clock is about to end its turn, and a clock
        // that has run out has nothing left to count.
        guard !isSubmitting, let clock = game.clock,
              let timeLeft = (clock.currentPlayerColor == .black ? clock.blackTime : clock.whiteTime).timeLeft,
              timeLeft > 0, timeLeft <= 10 else { return }
        let utterance = "\(Int(timeLeft))"
        // The same number is said once, unless three seconds have passed.
        guard utterance != lastUtterance || Date().timeIntervalSince(lastUtteranceTime) > 3 else { return }
        lastUtterance = utterance
        lastUtteranceTime = Date()
        if speechSynthesizer == nil { speechSynthesizer = AVSpeechSynthesizer() }
        speechSynthesizer?.speak(AVSpeechUtterance(string: utterance))
    }

    /// Plays the pending stone.
    func submit() {
        guard let move = pendingMove, !isSubmitting else { return }
        isSubmitting = true
        submission += 1
        let current = submission, game = game
        let mover = game.currentPosition.nextToMove
        let requestID = UUID()
        let committed = game.commitMove(move, from: game.currentPosition, id: requestID)
        if committed != nil {
            SystemMoveCommitHaptics.shared.playCommit()
            commitInFlight = (game, requestID)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            // Clear the board, or an undo, came first.
            guard let self, self.submission == current, self.game === game else { return }
            self.commitInFlight = nil
            do {
                try game.makeMove(move: move)
                if let clock = game.clock {
                    game.clock = DemoGame.clock(clock, after: mover, next: game.currentPosition.nextToMove)
                }
            } catch {
                if committed != nil {
                    game.withdrawMoveCommit(id: requestID)
                }
            }
            self.pendingMove = nil
            self.pendingPosition = nil
            self.isSubmitting = false
        }
    }

    /// Calls off a stone that is on its way: its commit is withdrawn, so a
    /// sound still due for it does not play and the same stone can sound
    /// when it is placed again.
    private func cancelSubmission() {
        submission += 1
        isSubmitting = false
        if let commitInFlight {
            commitInFlight.game.withdrawMoveCommit(id: commitInFlight.id)
            self.commitInFlight = nil
        }
        pendingMove = nil
        pendingPosition = nil
    }

    /// Takes back the stone waiting for Submit, or else the last move.
    func undo() {
        coordinateRequest = nil
        if pendingMove != nil || isSubmitting {
            cancelSubmission()
            return
        }
        guard game.currentPosition.previousPosition != nil else { return }
        game.undoLastMoves(count: 1)
        if let clock = game.clock {
            game.clock = DemoGame.turned(clock, to: game.currentPosition.nextToMove)
        }
    }

    /// An empty board and a fresh clock.
    func clear() {
        coordinateRequest = nil
        cancelSubmission()
        if let fresh = try? DemoGame.makeGame(moves: []) {
            game = fresh
        }
    }
}

// MARK: - Staying open

/// One opening of the demo game: what it was opened with, and everything
/// that must outlive the view that draws it.
@MainActor
final class DemoGamePresentation: ObservableObject, Identifiable {
    let id: UUID
    let store: SurroundService
    let session: DemoGameSession
    @Published var tab: DemoTrayTab
    @Published var choice: DemoThemeChoice

    /// - Parameter initialTheme: The theme the demo opens in: the one whose
    ///   page offered it, or the person's own from Settings. It is shown,
    ///   locked or not, and nothing is saved by opening.
    init(initialTheme: SurroundTheme, tab: DemoTrayTab, store: SurroundService,
         id: UUID = UUID(), restoredGame: Game? = nil) {
        self.id = id
        session = DemoGameSession(restoredGame: restoredGame)
        self.store = store
        self.tab = tab
        let saved = SurroundTheme.current(storedID: userDefaults[.gameTheme] ?? SurroundTheme.standard.rawValue)
        choice = DemoThemeChoice.opening(on: initialTheme, saved: saved)
    }
}

typealias DemoGameCoordinator = DemoGameHosts<DemoGamePresentation>

extension DemoGameCoordinator {
    func open(on theme: SurroundTheme, tab: DemoTrayTab = .theme, store: SurroundService = .active) {
        open(DemoGamePresentation(initialTheme: theme, tab: tab, store: store))
    }
}

private struct DemoGameCoordinatorKey: EnvironmentKey {
    static let defaultValue: DemoGameCoordinator? = nil
}

extension EnvironmentValues {
    /// The window's demo game. Nil outside a window, as in a preview.
    var demoGames: DemoGameCoordinator? {
        get { self[DemoGameCoordinatorKey.self] }
        set { self[DemoGameCoordinatorKey.self] = newValue }
    }
}

#if targetEnvironment(macCatalyst)
private struct MacDemoRouteHost: ViewModifier {
    @ObservedObject var coordinator: DemoGameCoordinator
    @EnvironmentObject private var nav: NavigationService

    func body(content: Content) -> some View {
        content.onChange(of: coordinator.presentation?.id, initial: true) { _, _ in
            nav.updateMacDemoRoute()
        }
    }
}
#else
private struct DemoGameHost: ViewModifier {
    @ObservedObject var coordinator: DemoGameCoordinator
    /// Nil for the window's root.
    let depth: Int?
    /// The window's selected tab: a change of it chooses the host again.
    @EnvironmentObject private var nav: NavigationService
    /// The tab whose own stack holds this screen; a presented stack has none.
    @Environment(\.owningTabRoot) private var owningTabRoot
    @State private var id = UUID()
    /// A host removed while its own demo covers it must still be released
    /// when its view state goes away, for instance when folding the Duo.
    @StateObject private var lifetime = ViewLifetime()

    private var place: DemoGamePresenter.Place {
        guard depth != nil else { return .window }
        return owningTabRoot.map(DemoGamePresenter.Place.tab) ?? .presented
    }

    private var presents: Bool {
        coordinator.presentingHost(selectedTab: nav.rootView) == id
    }

    func body(content: Content) -> some View {
        let opening = coordinator.presentation
        content
            .fullScreenCover(item: Binding(
                get: { presents ? coordinator.presentation : nil },
                set: { if $0 == nil, presents { coordinator.close(opening) } }
            )) { presentation in
                DemoGameView(presentation: presentation) { coordinator.close(presentation) }
                    .takesNavigation(of: nav)
            }
            .onAppear { [coordinator] in
                coordinator.add(.init(id: id, place: place, depth: depth ?? 0))
                lifetime.release = { [weak coordinator, id] in coordinator?.removeHost(id) }
            }
            .onDisappear {
                // A dismissed Settings sheet can keep its state long after
                // the page underneath becomes visible. Stop claiming that
                // page's next demo. Keep the host if the demo itself hid it.
                guard place == .presented, coordinator.presentation == nil else { return }
                lifetime.release?()
                lifetime.release = nil
            }
    }
}
#endif

extension View {
    /// Lets this screen present the window's demo game. Apply it to the
    /// screens that open the demo. `depth` is how far inside its stack the
    /// screen sits; whether that stack is a tab's own or a presented one is
    /// read from the environment.
    @ViewBuilder func demoGameHost(_ coordinator: DemoGameCoordinator?, depth: Int) -> some View {
        #if targetEnvironment(macCatalyst)
        self
        #else
        if let coordinator {
            modifier(DemoGameHost(coordinator: coordinator, depth: depth))
        } else {
            self
        }
        #endif
    }

    /// The window's root as the last host of the demo: it presents when no
    /// screen above it can.
    func demoGameWindowHost(_ coordinator: DemoGameCoordinator) -> some View {
        #if targetEnvironment(macCatalyst)
        modifier(MacDemoRouteHost(coordinator: coordinator))
        #else
        modifier(DemoGameHost(coordinator: coordinator, depth: nil))
        #endif
    }
}

// MARK: - The tray

enum DemoTrayTab: String, CaseIterable, Identifiable {
    case theme
    case gameplay

    var id: String { rawValue }
}

/// The tray's switch between its tabs. It is a view of its own so that the
/// clock's tick does not update it: with each update SwiftUI writes the
/// current tab into the segmented control, and an update still waiting when
/// the finger lifts puts the old tab back, so the tap is lost. Seen on
/// iPadOS 18.6, in a slow hosted run.
private struct DemoTrayTabs: View {
    @ObservedObject var presentation: DemoGamePresentation

    var body: some View {
        Picker(selection: $presentation.tab) {
            Text("Theme", comment: "Heading and accessibility label for the choice of theme").tag(DemoTrayTab.theme)
            Text("Gameplay").tag(DemoTrayTab.gameplay)
        } label: {
            Text("What to try", comment: "Accessibility label of the demo game's choice between themes and gameplay settings")
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.demoTabs)
    }
}

/// One theme in the demo's tray. The ring marks what the demo wears; the
/// check marks the person's own theme. They sit on the same tile unless a
/// locked theme is being tried.
private struct DemoThemeTile: View {
    let theme: SurroundTheme
    let isWorn: Bool
    let isMine: Bool
    let isLocked: Bool
    /// The panel beside the board names its themes; the tray's row has no
    /// room for names.
    var showsName = false
    let action: () -> Void
    @Environment(\.surroundTheme) private var surroundingTheme

    private var aspect: CGFloat {
        #if targetEnvironment(macCatalyst)
        1.7
        #else
        1
        #endif
    }

    private var markColor: Color {
        surroundingTheme == .standard ? .accentColor : surroundingTheme.selectionMark
    }

    private func badge(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(Circle().fill(.black.opacity(0.6)))
            .padding(3)
            .accessibilityHidden(true)
    }

    private var value: String {
        var parts = [String]()
        if theme.colorScheme == .dark {
            parts.append(String(localized: "Always dark", comment: "Accessibility value of a theme that stays dark in Light Mode"))
        }
        if isLocked {
            parts.append(String(localized: "Locked", comment: "Accessibility value of a theme that needs a purchase or a Supporter tier"))
        }
        if isMine {
            parts.append(String(localized: "Your theme", comment: "Accessibility value of the person's own theme in the demo game's tray"))
        }
        if isWorn {
            parts.append(String(localized: "Showing now", comment: "Accessibility value of the theme the demo game is wearing"))
        }
        return parts.formatted(.list(type: .and, width: .narrow))
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                ThemePreviewTile(theme: theme, aspect: aspect)
                    .overlay(alignment: .bottomLeading) {
                        if theme.colorScheme == .dark { badge("moon.fill") }
                    }
                    .overlay(alignment: .topLeading) {
                        if isLocked { badge("lock.fill") }
                    }
                    .overlay(alignment: .topTrailing) {
                        if isMine {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(surroundingTheme.panel, markColor)
                                .font(.system(size: 20))
                                .padding(3)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(4)
                    .overlay {
                        if isWorn {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(markColor, lineWidth: 2.5)
                        }
                    }
                if showsName {
                    // Two lines for every name, so the rows of the grid line up.
                    Text(verbatim: theme.title)
                        #if targetEnvironment(macCatalyst)
                        .font(.system(size: 12, weight: .medium))
                        #else
                        .font(.caption2)
                        #endif
                        .multilineTextAlignment(.center)
                        .lineLimit(2, reservesSpace: true)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: theme.title))
        .accessibilityValue(value)
        .accessibilityAddTraits(isWorn ? .isSelected : [])
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.demoTheme(theme.rawValue))
    }
}

/// A gameplay setting as a card: its state above its name.
private struct DemoSettingCardStyle: ToggleStyle {
    @Environment(\.surroundTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        let tint = theme == .standard ? Color.accentColor : theme.selectionMark
        return Button {
            configuration.isOn.toggle()
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    (configuration.isOn
                        ? Text("On", comment: "State of a gameplay setting on its card in the demo game")
                        : Text("Off", comment: "State of a gameplay setting on its card in the demo game"))
                    if configuration.isOn {
                        Image(systemName: "checkmark")
                            .font(.caption2.weight(.bold))
                    }
                }
                .font(.caption.weight(.semibold))
                Spacer(minLength: 4)
                configuration.label
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            // At least the drawn size; a longer name or larger text makes
            // the card grow, and the row gives every card the tallest height.
            .frame(minWidth: 108, maxWidth: 150, minHeight: 84, maxHeight: .infinity, alignment: .leading)
            .foregroundStyle(configuration.isOn ? theme.panel : theme.foreground)
            .background {
                let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                if configuration.isOn {
                    shape.fill(tint)
                } else {
                    shape.strokeBorder(theme.foreground.opacity(0.4), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The card says On or Off in words; VoiceOver hears a switch.
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

// MARK: - The screen

/// A page pushed from the demo keeps the app's own look. Without this it
/// takes the tried theme's ink and mark for its text and buttons.
private struct DemoPushedPageLook: ViewModifier {
    func body(content: Content) -> some View {
        // `surroundTheme(.standard)` clears the theme's ink; buttons keep
        // their own tinted labels.
        content
            .surroundTheme(.standard, ownsWindow: false)
            .tint(.accentColor)
    }
}

@MainActor
private func demoShortcut(_ key: KeyEquivalent) -> KeyboardShortcut? {
    #if !targetEnvironment(macCatalyst)
    if #unavailable(iOS 26.0) { return nil }
    #endif
    return WindowCommandHost.isSupported ? KeyboardShortcut(key, modifiers: .command) : nil
}

#if !targetEnvironment(macCatalyst)
/// A full-screen demo on iPadOS 18 receives taps but misses SwiftUI's
/// keyboard shortcuts. Install the visible action on its own controller
/// without taking focus from a text field.
private struct DemoBoardKey: UIViewRepresentable {
    let session: DemoGameSession?
    let pending: BoardPosition?

    // Snapshot the action here. The session keeps its identity across
    // Submit and Undo, but the controller needs a different shortcut.
    init(session: DemoGameSession?, autoSubmits: Bool) {
        let pending = autoSubmits ? nil : session?.stoneForReview
        self.session = session?.canEnterCoordinate == true || pending != nil ? session : nil
        self.pending = pending
    }

    final class Anchor: UIView {
        static let owners = NSMapTable<UIWindow, Anchor>.weakToWeakObjects()
        weak var session: DemoGameSession?
        weak var host: UIViewController?
        var pending: BoardPosition?
        var command: UIKeyCommand?

        override func willMove(toWindow newWindow: UIWindow?) {
            if newWindow !== window { detach() }
            super.willMove(toWindow: newWindow)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            update()
        }

        func detach() {
            if let command { host?.removeKeyCommand(command) }
            command = nil
            host = nil
            if let window, Self.owners.object(forKey: window) === self {
                Self.owners.removeObject(forKey: window)
            }
        }

        func update() {
            guard session != nil, let window else { detach(); return }
            var responder = next
            while let current = responder, !(current is UIViewController) { responder = current.next }
            guard let controller = responder as? UIViewController else { detach(); return }
            guard host !== controller else { return }
            detach()
            Self.owners.object(forKey: window)?.detach()
            Self.owners.setObject(self, forKey: window)
            host = controller
            let key = UIKeyCommand(input: pending == nil ? "l" : "\r", modifierFlags: .command,
                                   action: #selector(UIWindow.surroundDemoKey(_:)))
            key.discoverabilityTitle = pending == nil ? String(localized: "Enter Coordinate…") : String(localized: "Submit")
            key.wantsPriorityOverSystemBehavior = true
            command = key
            controller.addKeyCommand(key)
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        return anchor
    }

    func updateUIView(_ view: Anchor, context: Context) {
        // Replacing a stone also replaces its command. A late key event
        // must never submit a newer choice.
        if view.pending !== pending || view.session !== session { view.detach() }
        view.session = session
        view.pending = pending
        view.update()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: Void) {
        view.session = nil
        view.pending = nil
        view.detach()
    }
}

private extension DemoGameSession {
    var stoneForReview: BoardPosition? {
        guard !isSubmitting, coordinateRequest == nil, let pendingMove, let pendingPosition,
              pendingPosition.lastMove == pendingMove,
              pendingPosition.previousPosition === game.currentPosition else { return nil }
        return pendingPosition
    }
}

private extension UIWindow {
    @objc func surroundDemoKey(_ sender: UIKeyCommand) {
        guard isKeyWindow, windowScene?.activationState == .foregroundActive,
              let anchor = DemoBoardKey.Anchor.owners.object(forKey: self),
              anchor.command === sender, anchor.window === self,
              let host = anchor.host, host.viewIfLoaded?.window === self,
              host.presentedViewController == nil, let session = anchor.session else { return }
        if let pending = anchor.pending {
            guard session.stoneForReview === pending else { return }
            session.submit()
        } else {
            session.enterCoordinate()
        }
    }
}
#endif

struct DemoGameView: View {
    @AppStorage(.soundOnStonePlacement) private var stoneSounds: Bool
    @AppStorage(.autoSubmitForLiveGames) private var autoSubmitLive: Bool
    /// This opening of the demo: its game, its tab and what it wears. It
    /// belongs to the window, so all three outlive this view.
    @ObservedObject var presentation: DemoGamePresentation
    @ObservedObject var store: SurroundService
    @ObservedObject private var session: DemoGameSession
    @State private var clockOwner = UUID()
    /// Closes the demo for good, as its Back does.
    let close: () -> Void
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var themeID = SurroundTheme.standard.rawValue
    @StateObject private var stoneSoundPlayer = StonePlacementSoundPlayer()
    @EnvironmentObject private var navigation: NavigationService
    #if !targetEnvironment(macCatalyst)
    @State private var unlockPage: SurroundTheme?
    @State private var showingSupporter = false
    #endif
    @State private var isVisible = false
    /// Counts the look button's taps: only they animate the theme's change.
    @State private var lookRevision = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias ID = SurroundUITestContract.AccessibilityID

    init(presentation: DemoGamePresentation, close: @escaping () -> Void) {
        self.presentation = presentation
        self.store = presentation.store
        self.session = presentation.session
        self.close = close
    }

    private var choice: DemoThemeChoice {
        get { presentation.choice }
        nonmutating set { presentation.choice = newValue }
    }
    private var saved: SurroundTheme { SurroundTheme.current(storedID: themeID) }
    private var worn: SurroundTheme { choice.worn(saved: saved) }
    private var isTrying: Bool { choice.isTrying(saved: saved, entitlements: store.themeEntitlements) }
    private var isShowingUnchosen: Bool { choice.isShowingUnchosen(saved: saved, entitlements: store.themeEntitlements) }

    private var autoSubmits: Bool { autoSubmitLive && !session.hasTypedStone }
    private var playsStoneSounds: Bool { stoneSounds && isVisible }

    private func choose(_ theme: SurroundTheme) {
        let result = DemoThemeChoice.choosing(theme, saved: saved, entitlements: store.themeEntitlements)
        choice = result.choice
        if let saves = result.saves {
            themeID = saves.rawValue
        }
    }

    /// Flowing Ink's next look, saved as the game's own button saves it.
    private func cycleLook() {
        guard let result = DemoThemeChoice.cyclingLook(worn: worn, entitlements: store.themeEntitlements) else { return }
        choice = result.choice
        if let saves = result.saves {
            themeID = saves.rawValue
        }
        lookRevision += 1
    }

    private func unlock() {
        #if targetEnvironment(macCatalyst)
        navigation.showMacStore(.theme(worn.pickerTheme))
        #else
        unlockPage = worn.pickerTheme
        #endif
    }

    private func becomeSupporter() {
        #if targetEnvironment(macCatalyst)
        navigation.showMacStore(.support)
        #else
        showingSupporter = true
        #endif
    }

    private func startClock() {
        let window = navigation.announcerWindow
        session.start(owner: clockOwner) {
            AppAnnouncer.windows.frontmostWindow == window && Setting(.voiceCountdown).wrappedValue
        }
    }

    private func coordinateEntry(_ request: BoardCoordinateRequest) -> some View {
        BoardCoordinateEntry(request: request) { session.stage($0, from: request) }
    }

    private var screen: some View {
            DemoGameContent(
                session: session, game: session.game, worn: worn, saved: saved, isTrying: isTrying,
                isShowingUnchosen: isShowingUnchosen,
                store: store, presentation: presentation, autoSubmits: autoSubmits,
                choose: choose,
                cycleLook: cycleLook,
                unlock: unlock, becomeSupporter: becomeSupporter
            )
            .navigationTitle(Text("Demo game", comment: "Title of the screen with a local game for trying themes and gameplay settings"))
            .navigationBarTitleDisplayMode(.inline)
            .modifier(DemoWindowActions(presentation: presentation, close: close))
            #if targetEnvironment(macCatalyst)
            .macGameWindow(minimumGameWidth: MacDemoGameLayout.minimumWidth)
            .sheet(item: $session.coordinateRequest, content: coordinateEntry)
            #else
            .background {
                if #unavailable(iOS 26.0), WindowCommandHost.isSupported {
                    DemoBoardKey(session: isVisible ? session : nil, autoSubmits: autoSubmits)
                        .frame(width: 0, height: 0)
                }
            }
            .toolbar {
                if WindowCommandHost.isSupported {
                    ToolbarItem(placement: .secondaryAction) {
                        Button("Enter Coordinate…", systemImage: "keyboard", action: session.enterCoordinate)
                            .keyboardShortcut(demoShortcut("l"))
                            .disabled(!session.canEnterCoordinate)
                            .accessibilityIdentifier("demo.coordinate")
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        close()
                    } label: {
                        Label {
                            Text("Close")
                        } icon: {
                            Image(systemName: "chevron.backward")
                        }
                    }
                    .accessibilityIdentifier(ID.demoClose)
                }
            }
            #endif
            // The board's own screen: the clock, the voice and the sounds
            // stop while a pushed page covers it.
            .onAppear {
                isVisible = true
                stoneSoundPlayer.prepare(theme: worn, enabled: playsStoneSounds)
                startClock()
            }
            .onReceive(AppAnnouncer.windows.frontmostChanges) { front in
                if front != navigation.announcerWindow { session.lostFocus(owner: clockOwner) }
            }
            .onDisappear {
                isVisible = false
                session.stop(owner: clockOwner)
                stoneSoundPlayer.reset()
            }
            .surroundTheme(worn)
            // As in a game, only the look button animates the theme.
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.38), value: lookRevision)
            #if targetEnvironment(macCatalyst)
            .onChange(of: navigation.macStore != nil, initial: true) { _, covered in
                guard isVisible else { return }
                if covered {
                    session.stop(owner: clockOwner)
                } else {
                    startClock()
                }
            }
            #else
            // Pushed, not presented: a sheet opened from this screen does
            // not appear and restarts it, while a push in its own stack is
            // sound. The pages keep the app's own look, not the tried theme's.
            .appNavigationDestination(isPresented: Binding(
                get: { session.coordinateRequest != nil },
                set: { if !$0 { session.coordinateRequest = nil } }
            )) {
                if let request = session.coordinateRequest { coordinateEntry(request) }
            }
            .appNavigationDestination(isPresented: Binding(
                get: { unlockPage != nil },
                set: { if !$0 { unlockPage = nil } }
            )) {
                if let unlockPage {
                    // Already inside the demo: the page offers no way into it.
                    ThemePageView(theme: unlockPage, store: store, offersDemo: false)
                        .modifier(DemoPushedPageLook())
                }
            }
            .appNavigationDestination(isPresented: $showingSupporter) {
                SupporterView(offersSingleThemes: false)
                    .environmentObject(store)
                    .modifier(DemoPushedPageLook())
            }
            #endif
    }

    @ViewBuilder private var destination: some View {
        #if targetEnvironment(macCatalyst)
        screen
        #else
        AppNavigationStack(isWindowRoot: navigation.gameWindow == .demo(presentation.id)) { screen }
        #endif
    }

    var body: some View {
        destination
        .onReceive(session.game.moveApplied) { move in
            stoneSoundPlayer.play(move: move, theme: worn, enabled: playsStoneSounds)
        }
        .onReceive(session.game.moveCommits) { commit in
            stoneSoundPlayer.play(commit: commit, theme: worn, enabled: playsStoneSounds)
        }
        .onChange(of: worn) { _, theme in
            stoneSoundPlayer.prepare(theme: theme, enabled: playsStoneSounds)
        }
        .onChange(of: playsStoneSounds) { _, plays in
            // Off stops what is sounding; on readies the theme's sounds.
            stoneSoundPlayer.prepare(theme: worn, enabled: plays)
        }
        .onChange(of: autoSubmits && session.pendingMove != nil) { _, shouldSubmit in
            if shouldSubmit { session.submit() }
        }
    }
}

/// The demo's content, observing the game it draws.
private struct DemoGameContent: View {
    @AppStorage(.showsBoardCoordinates) private var showsCoordinates: Bool
    @AppStorage(.soundOnStonePlacement) private var stoneSounds: Bool
    @AppStorage(.voiceCountdown) private var voiceCountdown: Bool
    @AppStorage(.autoSubmitForLiveGames) private var autoSubmitLive: Bool
    @AppStorage(.hapticsFeedback) private var haptics: Bool
    @ObservedObject var session: DemoGameSession
    @ObservedObject var game: Game
    let worn: SurroundTheme
    let saved: SurroundTheme
    let isTrying: Bool
    let isShowingUnchosen: Bool
    @ObservedObject var store: SurroundService
    @ObservedObject var presentation: DemoGamePresentation
    let autoSubmits: Bool
    let choose: (SurroundTheme) -> Void
    let cycleLook: () -> Void
    let unlock: () -> Void
    let becomeSupporter: () -> Void
    /// The Duo draws the toolbar as a rail beside the content.
    @Environment(\.isVerticalToolbar) private var isVerticalToolbar

    private typealias ID = SurroundUITestContract.AccessibilityID

    private var entitlements: ThemeEntitlements { store.themeEntitlements }

    /// Text on a button filled with the worn theme's mark. A themed screen's
    /// own ink would otherwise be used, dark on dark for most themes.
    private var onMark: Color { worn == .standard ? .white : worn.panel }

    /// Every theme, the ones the person can use first, as in the pickers.
    private var themes: [SurroundTheme] {
        let all = SurroundTheme.pickerThemes
        return all.filter { entitlements.unlocks($0) } + all.filter { !entitlements.unlocks($0) }
    }

    // MARK: Parts

    private func clocks(_ style: GameDetailClockStyle, stacked: Bool = false) -> some View {
        GameDetailClockPair(game: game, topLeftPlayerColor: .black, stacked: stacked, style: style, alwaysConnected: true)
            // Clear replaces the game, but every demo has the same game ID.
            // Rebind both clocks to the new instance, including its turn badge.
            .id(ObjectIdentifier(game))
            // A clock opens a game's details; the demo has none.
            .allowsHitTesting(false)
    }

    private var board: some View {
        BoardView(
            boardPosition: game.currentPosition,
            showsCoordinate: showsCoordinates,
            // A second stone while one is on its way would commit over it.
            playable: !session.isSubmitting && session.coordinateRequest == nil,
            newMove: $session.pendingMove,
            newPosition: $session.pendingPosition,
            placementRule: game.placementRule(from: game.currentPosition),
            surfaceIsInScene: worn.usesSceneBoardSurface
        )
        .aspectRatio(1, contentMode: .fit)
        .overlay { boardReading }
    }

    private var boardReading: BoardReading {
        let canEnter = WindowCommandHost.isSupported && session.canEnterCoordinate
        return BoardReading(position: session.pendingPosition ?? game.currentPosition,
                            pending: session.pendingMove, showsPreview: false, testValue: boardUITestValue,
                            enterCoordinate: canEnter ? { session.enterCoordinate() } : nil,
                            identifier: ID.demoBoard)
    }

    private var boardUITestValue: String? {
        #if DEBUG && MAIN_APP
        if SurroundUITestContract.isEnabled,
           !ProcessInfo.processInfo.arguments.contains(SurroundUITestContract.boardReadingLaunchArgument) {
            let position = game.currentPosition
            return "move \(position.lastMoveNumber), \(position.nextToMove == .black ? "black" : "white") to play"
        }
        #endif
        return nil
    }

    private func roundButton(_ systemName: String, label: Text, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(FloatingControlSurface(shape: Circle()))
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func actions(withBoardActions: Bool) -> some View {
        let submit = Button {
            session.submit()
        } label: {
            Text("Submit")
                .font(.headline)
                .foregroundStyle(onMark)
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)

        // Keep the fixed size outside the frame so the hint can grow
        // to two lines in English or three in German.
        let hint = Text("Tap and drag to place a stone. Drag outside of the board to cancel.")
            .font(.footnote)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(FloatingControlSurface(shape: RoundedRectangle(cornerRadius: 22)))

        return HStack(spacing: 8) {
            // Touching a second point clears the old preview on touch
            // down. A height change here would resize the board and
            // cancel the gesture before the new point can be selected.
            ZStack {
                if session.pendingMove != nil, !autoSubmits, !session.isSubmitting {
                    hint.hidden()
                    submit
                        .keyboardShortcut(demoShortcut(.return))
                        .accessibilityIdentifier(ID.demoSubmit)
                } else {
                    submit.hidden()
                    hint
                }
            }
            if withBoardActions {
                roundButton("arrow.uturn.backward", label: Text("Undo", comment: "Button in the demo game that takes back the last stone"), id: ID.demoUndo) {
                    session.undo()
                }
                .disabled(!session.canUndo)
                roundButton("trash", label: Text("Clear the board", comment: "Button in the demo game that removes every stone"), id: ID.demoClear) {
                    session.clear()
                }
            }
        }
    }

    /// Undo and Clear as the rail's own items, where the Duo keeps a game's
    /// toolbar. With Flowing Ink its look button joins them.
    @ViewBuilder private var railActions: some View {
        if worn.isFlowingInk {
            lookButton
        }
        Button {
            session.undo()
        } label: {
            Label {
                Text("Undo", comment: "Button in the demo game that takes back the last stone")
            } icon: {
                Image(systemName: "arrow.uturn.backward")
            }
        }
        .disabled(!session.canUndo)
        .help("Undo")
        .accessibilityIdentifier(ID.demoUndo)
        Button {
            session.clear()
        } label: {
            Label {
                Text("Clear the board", comment: "Button in the demo game that removes every stone")
            } icon: {
                Image(systemName: "trash")
            }
        }
        .help("Clear the board")
        .accessibilityIdentifier(ID.demoClear)
    }

    /// The game's own button for Flowing Ink's four looks, shown while the
    /// demo wears that theme. Built as the game builds it: a native bar item
    /// made from the label alone drops the live accessibility value.
    private var lookButton: some View {
        ZStack {
            Button(action: cycleLook) {
                Label("Flowing Ink", systemImage: "paintbrush.pointed")
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(worn.isFlowingInk ? worn.flowingInkModeDescription : "")
            .accessibilityHint(Text("Cycles the color and landscape background.",
                                    comment: "Accessibility hint for the Flowing Ink toolbar button, which cycles monochrome/color and landscape/no landscape"))
            .accessibilityIdentifier(ID.demoLook)
        }
        .accessibilityElement(children: .contain)
    }

    private func tile(_ theme: SurroundTheme, showsName: Bool = false) -> some View {
        DemoThemeTile(theme: theme, isWorn: theme == worn.pickerTheme, isMine: theme == saved.pickerTheme,
                      isLocked: !entitlements.unlocks(theme), showsName: showsName) {
            choose(theme)
        }
    }

    private var caption: Text {
        if isTrying {
            return Text("Trying \(worn.title). Your theme stays \(saved.title) until you unlock it.", comment: "Under the demo game's themes while a locked theme is shown; the first %@ is the theme being tried, the second the person's own theme")
        }
        if isShowingUnchosen {
            return Text("\(worn.title) is yours to use. Tap it to make it your theme in place of \(saved.title).", comment: "Under the demo game's themes while it shows a theme the person can use but has not chosen; the first %@ is that theme, the second their current theme")
        }
        return Text("\(worn.title) is your theme.", comment: "Under the demo game's themes; %@ is a theme name")
    }

    private var gameplayToggles: [(String, Text, Binding<Bool>)] {
        var toggles = [
            ("coordinates", Text("Board coordinates"), $showsCoordinates),
            ("sounds", Text("Stone sounds"), $stoneSounds),
            ("voice", Text("Voice countdown"), $voiceCountdown),
            ("autoSubmit", Text("Auto-submit moves", comment: "Gameplay setting on its card in the demo game: moves are played without a Submit step in live games"), $autoSubmitLive),
        ]
        #if !targetEnvironment(macCatalyst)
        toggles.insert(("haptics", Text("Haptics"), $haptics), at: 1)
        #endif
        return toggles
    }

    private var gameplayNote: some View {
        Text("These are your real settings. The demo plays as a live game.", comment: "Under the gameplay settings in the demo game")
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The row of themes, the ones the person can use first.
    private func themeRow(tile side: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(themes) { theme in
                        tile(theme)
                            .frame(width: side, height: side)
                            .id(theme)
                    }
                }
                .padding(.horizontal, 12)
            }
            // Opening the row brings the theme the demo wears into view.
            .onAppear {
                proxy.scrollTo(worn.pickerTheme, anchor: .center)
            }
        }
    }

    /// The tray under the board, on a phone and in any tall window. Where
    /// height is tight it is short: smaller tiles and the settings' cards
    /// without their note. Where the bar does not hold Unlock (a short tray,
    /// or a rail for a toolbar), it is a link beside the caption.
    private func tray(_ form: DemoGameLayout.Tray, linksUnlock: Bool) -> some View {
        let short = form == .short
        return VStack(alignment: .leading, spacing: short ? 6 : 10) {
            DemoTrayTabs(presentation: presentation)
                .padding(.horizontal, short ? 12 : 16)
            switch presentation.tab {
            case .theme:
                themeRow(tile: short ? 62 : 70)
                if short || linksUnlock {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        caption
                            .font(.footnote)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: short ? nil : 36, alignment: short ? .leading : .topLeading)
                            .accessibilityIdentifier(ID.demoCaption)
                        if isTrying, linksUnlock {
                            // Unlock is a link here: the rail, or a short
                            // phone's bar, keeps its room for the board.
                            Button(action: unlock) {
                                Text("Unlock", comment: "Button in the demo game that opens the page of the locked theme being tried")
                                    .font(.footnote.weight(.semibold))
                                    // A themed screen's ink would make the link read as a label.
                                    .foregroundStyle(.tint)
                                    .frame(minHeight: 30)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityIdentifier(ID.demoUnlock)
                        }
                    }
                    .padding(.horizontal, short ? 14 : 16)
                } else {
                    caption
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier(ID.demoCaption)
                }
            case .gameplay:
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(gameplayToggles, id: \.0) { key, label, isOn in
                            Toggle(isOn: isOn) { label }
                                .toggleStyle(DemoSettingCardStyle())
                                .accessibilityIdentifier(ID.demoSetting(key))
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                }
                .fixedSize(horizontal: false, vertical: true)
                // The tray is short: beyond this size the cards would crowd out the board.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                if !short {
                    gameplayNote
                        .padding(.horizontal, 16)
                }
            }
        }
        .padding(.top, short ? 8 : 12)
        .padding(.bottom, short ? 6 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A row that scrolls sideways would otherwise show under the Duo's
        // rail, beyond the tray's own edge.
        .clipped()
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous)
                .fill(GameDetailAppearance.panel)
                .overlay {
                    UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous)
                        .strokeBorder(GameDetailAppearance.panelBorder, lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.18), radius: 14, y: -4)
                .ignoresSafeArea(edges: .bottom)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ID.demoTray)
    }

    /// The ways to unlock the theme being tried. Unlock opens its page,
    /// which holds Restore even where nothing can be bought.
    @ViewBuilder private var unlockOffers: some View {
        if store.canMakePayments {
            Button(action: becomeSupporter) {
                Text("Become a Supporter")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(onMark)
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(ID.themeBecomeSupporter)
        }
        Button(action: unlock) {
            Label {
                Text("Unlock", comment: "Button in the demo game that opens the page of the locked theme being tried")
            } icon: {
                Image(systemName: "lock.open.fill")
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier(ID.demoUnlock)
    }

    /// The same choices as a panel beside the board, where a game keeps its
    /// chat: every theme at once, and the two ways to unlock the one tried.
    private func panel(columns: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DemoTrayTabs(presentation: presentation)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch presentation.tab {
                    case .theme:
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns), spacing: 6) {
                            ForEach(themes) { theme in
                                tile(theme, showsName: true)
                            }
                        }
                        caption
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier(ID.demoCaption)
                        if isTrying {
                            // Side by side where both fit, as in a wide
                            // panel; one above the other in a narrow one.
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) { unlockOffers }
                                VStack(spacing: 8) { unlockOffers }
                            }
                        }
                    case .gameplay:
                        ForEach(gameplayToggles, id: \.0) { key, label, isOn in
                            Toggle(isOn: isOn) { label }
                                .accessibilityIdentifier(ID.demoSetting(key))
                        }
                        gameplayNote
                    }
                }
            }
        }
        .padding(14)
        .background(GameDetailAppearance.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(GameDetailAppearance.panelBorder, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ID.demoTray)
    }

    #if targetEnvironment(macCatalyst)
    @EnvironmentObject private var ogs: OGSService
    @EnvironmentObject private var nav: NavigationService

    private var pendingCoordinate: String? {
        guard case let .placeStone(row, column) = session.pendingMove, !session.isSubmitting else { return nil }
        return BoardPoint(row: row, column: column).coordinate(width: game.width, height: game.height)
    }

    @ViewBuilder private var macDemoHint: some View {
        if let point = pendingCoordinate {
            Text("Pending stone at \(point)")
                .fontWeight(.medium)
                .accessibilityIdentifier("demo.pending")
        } else {
            // Let the translated words decide. Measuring with a two-line
            // limit would make the full hint fit even after truncation.
            ViewThatFits(in: .vertical) {
                Text("Click and drag to place a stone. Drag off the board to cancel.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Drag to place. Drag off to cancel.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help("Click and drag to place a stone. Drag off the board to cancel.")
            .accessibilityIdentifier("demo.instructions")
        }
    }

    private var macActions: some View {
        HStack(spacing: 10) {
            macDemoHint
                .font(.system(size: 12))
                .foregroundStyle(worn.foreground)
                .frame(maxWidth: .infinity, maxHeight: 32, alignment: .leading)
            Group {
                if pendingCoordinate != nil {
                    Button("Clear pending stone", systemImage: "xmark.circle") {
                        if pendingCoordinate != nil { session.undo() }
                    }
                    .help(Text("\(Text("Clear pending stone")) (\("Esc"))"))
                    .accessibilityIdentifier("demo.clearPending")
                } else {
                    Button("Enter Coordinate…", systemImage: "keyboard", action: session.enterCoordinate)
                        .disabled(!session.canEnterCoordinate)
                        .help(Text("\(Text("Enter Coordinate…")) (\("⌘L"))"))
                        .accessibilityIdentifier("demo.coordinate")
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .fixedSize()
            if !autoSubmits {
                Button {
                    session.submit()
                } label: {
                    Text("Submit").fontWeight(.medium).foregroundStyle(onMark).frame(minWidth: 70)
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.pendingMove == nil || session.isSubmitting)
                .help("Submit move (⌘↩)")
                .accessibilityIdentifier(ID.demoSubmit)
                .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(GameDetailAppearance.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(GameDetailAppearance.panelBorder) }
    }

    @ViewBuilder private var macUnlockActions: some View {
        Button(action: unlock) {
            Text("Unlock", comment: "Button in the demo game that opens the page of the locked theme being tried")
                .frame(minWidth: 54)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier(ID.demoUnlock)
        if store.canMakePayments {
            Button(action: becomeSupporter) {
                Text("Become a Supporter").foregroundStyle(onMark)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(ID.themeBecomeSupporter)
        }
    }

    private var macPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            DemoTrayTabs(presentation: presentation)
            switch presentation.tab {
            case .theme:
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 2), spacing: 5) {
                            ForEach(themes) { theme in
                                tile(theme, showsName: true)
                                    .id(theme)
                            }
                        }
                    }
                    .onChange(of: worn.pickerTheme, initial: true) { previous, selected in
                        // Center a trial on entry, including its name below
                        // the preview. Clicking a visible tile keeps its row.
                        proxy.scrollTo(selected, anchor: previous == selected ? .center : nil)
                    }
                    .onChange(of: isTrying) { _, _ in
                        // The unlock buttons change the available height.
                        proxy.scrollTo(worn.pickerTheme)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    caption.font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(ID.demoCaption)
                    if isTrying {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { macUnlockActions }.fixedSize()
                            VStack(alignment: .leading, spacing: 8) { macUnlockActions }
                        }
                        .controlSize(.regular)
                        .font(.system(size: 12, weight: .medium))
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            case .gameplay:
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(gameplayToggles, id: \.0) { key, label, isOn in
                            Toggle(isOn: isOn) { label }
                                .accessibilityIdentifier(ID.demoSetting(key))
                        }
                        Divider()
                        gameplayNote.foregroundStyle(worn.detailSecondaryForeground)
                    }
                    .font(.system(size: 13))
                    .padding(.top, 8)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .background(GameDetailAppearance.panel)
        .overlay(alignment: .leading) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ID.demoTray)
    }

    @ToolbarContentBuilder private func macToolbar(_ layout: MacDemoGameLayout) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            MacToolbarControls {
                if layout.clockWidth == nil {
                    MacGameToolbarClocks(game: game, topLeftPlayerColor: .black, blocksGameActions: true,
                                         connection: GameDetailClockConnection(), alwaysConnected: true)
                        .environmentObject(ogs)
                        .environmentObject(nav)
                        .environment(\.surroundTheme, worn)
                        .id(ObjectIdentifier(game))
                        .allowsHitTesting(false)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Demo game", comment: "Title of the screen with a local game for trying themes and gameplay settings")
                            .font(.system(size: 15, weight: .semibold))
                        Text(verbatim: "19 × 19 · 0:20 + 5 × 0:15")
                            .font(.system(size: 12))
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(GameDetailAppearance.panel, in: RoundedRectangle(cornerRadius: 10))
                    .frame(width: MacGameToolbarClocks.width, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }
            .frame(width: MacGameToolbarClocks.width, height: MacGameToolbarClocks.height)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .topBarTrailing) {
            MacToolbarControls {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { railActions }.labelStyle(.titleAndIcon).fixedSize()
                    HStack(spacing: 8) { railActions }.labelStyle(.iconOnly).fixedSize()
                }
                .buttonStyle(.bordered)
                .font(.system(size: 13, weight: .medium))
            }
            .frame(width: worn.isFlowingInk ? 292 : 240, height: 40)
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private func macContent(_ layout: MacDemoGameLayout) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: MacDemoGameLayout.gap) {
                if let width = layout.clockWidth {
                    clocks(.full, stacked: true)
                        .frame(width: width)
                }
                VStack(spacing: 6) {
                    board.frame(width: layout.boardSide, height: layout.boardSide)
                    macActions
                }
                .frame(width: layout.boardSide)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            macPanel.frame(width: layout.panelWidth)
        }
        .toolbar(removing: .title)
        .toolbar { macToolbar(layout) }
        .focusedSceneValue(\.demoBoard, DemoBoardSelection(in: nav, presentation: presentation))
    }
    #endif

    // MARK: Layout

    /// The column beside the board: the clocks over the panel.
    private func column(width: CGFloat, columns: Int) -> some View {
        VStack(spacing: 12) {
            // Two full cards need the iPad's or the open Duo's column. In a
            // narrower one a pair side by side cuts its times short, so the
            // compact cards sit one above the other.
            if width >= 300 {
                clocks(.full)
            } else {
                clocks(.compact, stacked: true)
            }
            panel(columns: columns)
        }
    }

    private func boardColumn(_ layout: DemoGameLayout) -> some View {
        VStack(spacing: 10) {
            board
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            actions(withBoardActions: !layout.actionsInRail)
                .frame(maxWidth: 560)
        }
    }

    @ViewBuilder private func arranged(_ layout: DemoGameLayout) -> some View {
        switch layout.arrangement {
        case .beside(let columnWidth, let fold) where fold > 0:
            // Book: the column fills the leading screen, the board the
            // trailing one, and nothing sits in the fold.
            HStack(alignment: .top, spacing: 0) {
                column(width: columnWidth - 28, columns: layout.panelColumns)
                    .padding(.leading, 16)
                    .padding(.trailing, 12)
                    .frame(width: columnWidth)
                Color.clear
                    .frame(width: fold)
                boardColumn(layout)
                    .padding(.leading, 12)
                    .padding(.trailing, 16)
            }
            .padding(.vertical, 12)
        case .beside(let columnWidth, _):
            HStack(alignment: .top, spacing: 16) {
                column(width: columnWidth, columns: layout.panelColumns)
                    .frame(width: columnWidth)
                boardColumn(layout)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        case .acrossFold(let top, let fold):
            // Book on its side: the game above the fold, the panel below.
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    clocks(.compact)
                    board
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(8)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
                .frame(height: top)
                Color.clear
                    .frame(height: fold)
                VStack(spacing: 10) {
                    actions(withBoardActions: !layout.actionsInRail)
                    panel(columns: layout.panelColumns)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
        case .stacked(let form):
            VStack(spacing: 8) {
                clocks(.compact)
                board
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                actions(withBoardActions: !layout.actionsInRail)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, DemoGameLayout.margin)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .frame(maxWidth: DemoGameLayout.stackedMaximumWidth)
            .frame(maxWidth: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) { tray(form, linksUnlock: layout.unlockPlace == .tray) }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            #if targetEnvironment(macCatalyst)
            macContent(MacDemoGameLayout(size: geometry.size))
            #else
            let layout = DemoGameLayout(size: geometry.size, hasRail: isVerticalToolbar,
                                        fold: SingleGameView.activeDivision(in: geometry))
            arranged(layout)
                .frame(width: geometry.size.width, height: geometry.size.height)
                // The rail has no room for a title beside its items; the
                // screen keeps its name for VoiceOver.
                .toolbar(removing: layout.actionsInRail ? .title : nil)
                .toolbar {
                    if worn.isFlowingInk, !layout.actionsInRail {
                        ToolbarItem(placement: .topBarTrailing) { lookButton }
                    }
                    // With no panel beside the board and room in the bar,
                    // Unlock sits there; elsewhere the tray or the panel
                    // holds it (`DemoGameLayout.unlockPlace`).
                    if isTrying, layout.unlockPlace == .bar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: unlock) {
                                // A plain row: a bar would show a
                                // label's icon alone.
                                HStack(spacing: 6) {
                                    Image(systemName: "lock.open.fill")
                                        .accessibilityHidden(true)
                                    Text("Unlock", comment: "Button in the demo game that opens the page of the locked theme being tried")
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(onMark)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .accessibilityIdentifier(ID.demoUnlock)
                        }
                    }
                    if layout.actionsInRail {
                        AppVerticalToolbarGroup { railActions }
                    }
                }
            #endif
        }
        // Submit, Unlock and the settings' cards take the worn theme's mark,
        // as its selection ring does; Classic keeps the app's accent.
        .tint(worn == .standard ? Color.accentColor : worn.selectionMark)
        .environment(\.excludesBoardsFromSceneShadows, worn == .frostPine || worn == .sakuraStream || worn == .summitMist || worn == .dahliaNursery || worn == .festivalDeck)
        .environment(\.keepsCompactBoardsUnlit, worn == .reefLight)
        // The theme's scene behind everything, drawn as Game Detail draws it.
        .backgroundPreferenceValue(BoardSceneShadowExclusionKey.self) { anchors in
            Group {
                if worn.usesBoardAlignedBackdrop {
                    GeometryReader { scene in
                        GameDetailBackdrop(sceneBoards: scene.boardShadowRegions(anchors))
                    }
                } else {
                    GameDetailBackdrop()
                }
            }
            .overlay { GameDetailSceneFoliage(hasTopEdgeClocks: false) }
            .ignoresSafeArea(.container)
        }
        .overlayPreferenceValue(BoardSceneShadowExclusionKey.self) { anchors in
            if worn == .frostPine || worn == .sakuraStream || worn == .reefLight {
                GeometryReader { scene in
                    GameDetailSceneForeground(shadowExclusions: scene.boardShadowRegions(anchors), animatesWater: false)
                }
                .ignoresSafeArea(.container)
                .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ID.screenDemoGame)
    }
}

#if DEBUG
#Preview("Demo game") {
    DemoGameView(presentation: DemoGamePresentation(initialTheme: .standard, tab: .theme,
                                                    store: SurroundService.previewInstance())) {}
        .environmentObject(OGSService.previewInstance())
        .environmentObject(NavigationService())
}
#endif
