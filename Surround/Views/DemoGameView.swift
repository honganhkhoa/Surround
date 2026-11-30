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

    init() {
        // The payload is the app's own; if it ever stops decoding, an empty
        // board still lets the demo open.
        game = (try? DemoGame.makeGame())
            ?? Game(width: 19, height: 19, blackName: "Black", whiteName: "White", gameId: .OGS(-1))
    }

    /// Whether there is anything to take back.
    var canUndo: Bool { pendingMove != nil || game.currentPosition.previousPosition != nil }

    /// Starts the clock, or lets it go on after a pause. The turn continues
    /// from where it stopped: time on another screen is not counted, and
    /// time already used is not given back.
    func start(voiceCountdown: @escaping () -> Bool) {
        guard timer == nil else { return }
        if let clock = game.clock {
            if let pausedAt {
                game.clock = DemoGame.resumed(clock, afterPause: Date().timeIntervalSince(pausedAt))
            } else {
                // The first turn starts when the board is first seen.
                game.clock = DemoGame.turned(clock, to: clock.currentPlayerColor)
            }
        }
        pausedAt = nil
        timer = TimeUtilities.shared.timer.receive(on: RunLoop.main).sink { [weak self] _ in
            Task { @MainActor in self?.tick(speaks: voiceCountdown()) }
        }
    }

    func stop() {
        guard timer != nil else { return }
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
        cancelSubmission()
        if let fresh = try? DemoGame.makeGame(moves: []) {
            game = fresh
        }
    }
}

// MARK: - The tray

enum DemoTrayTab: String, CaseIterable, Identifiable {
    case theme
    case gameplay

    var id: String { rawValue }
}

/// One theme in the demo's tray. The ring marks what the demo wears; the
/// check marks the person's own theme. They sit on the same tile unless a
/// locked theme is being tried.
private struct DemoThemeTile: View {
    let theme: SurroundTheme
    let isWorn: Bool
    let isMine: Bool
    let isLocked: Bool
    let action: () -> Void
    @Environment(\.surroundTheme) private var surroundingTheme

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
            ThemePreviewTile(theme: theme)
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

struct DemoGameView: View {
    /// The theme the demo opens in: the one whose page offered it, or the
    /// person's own from Settings.
    let initialTheme: SurroundTheme
    @ObservedObject var store: SurroundService
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var themeID = SurroundTheme.standard.rawValue
    @ObservedObject private var preferences = userDefaults
    @StateObject private var session = DemoGameSession()
    @StateObject private var stoneSoundPlayer = StonePlacementSoundPlayer()
    @State private var choice: DemoThemeChoice
    @State private var tab: DemoTrayTab
    @State private var unlockPage: SurroundTheme?
    @State private var showingSupporter = false
    @State private var isVisible = false

    private typealias ID = SurroundUITestContract.AccessibilityID

    init(initialTheme: SurroundTheme, tab: DemoTrayTab = .theme, store: SurroundService = .active) {
        self.initialTheme = initialTheme
        self.store = store
        _tab = State(initialValue: tab)
        // The demo shows the theme it was opened on, locked or not, and
        // saves nothing by opening.
        let saved = SurroundTheme.current(storedID: userDefaults[.gameTheme] ?? SurroundTheme.standard.rawValue)
        _choice = State(initialValue: DemoThemeChoice.opening(on: initialTheme, saved: saved))
    }

    private var saved: SurroundTheme { SurroundTheme.current(storedID: themeID) }
    private var worn: SurroundTheme { choice.worn(saved: saved) }
    private var isTrying: Bool { choice.isTrying(saved: saved, entitlements: store.themeEntitlements) }
    private var isShowingUnchosen: Bool { choice.isShowingUnchosen(saved: saved, entitlements: store.themeEntitlements) }

    private var showsCoordinates: Bool { Setting(.showsBoardCoordinates).wrappedValue }
    private var autoSubmits: Bool { Setting(.autoSubmitForLiveGames).wrappedValue }
    private var playsStoneSounds: Bool { Setting(.soundOnStonePlacement).wrappedValue && isVisible }

    private func choose(_ theme: SurroundTheme) {
        let result = DemoThemeChoice.choosing(theme, saved: saved, entitlements: store.themeEntitlements)
        choice = result.choice
        if let saves = result.saves {
            themeID = saves.rawValue
        }
    }

    var body: some View {
        AppNavigationStack {
            DemoGameContent(
                session: session, game: session.game, worn: worn, saved: saved, isTrying: isTrying,
                isShowingUnchosen: isShowingUnchosen,
                store: store, tab: $tab, showsCoordinates: showsCoordinates, autoSubmits: autoSubmits,
                choose: choose,
                unlock: { unlockPage = worn.pickerTheme },
                becomeSupporter: { showingSupporter = true }
            )
            .navigationTitle(Text("Demo game", comment: "Title of the screen with a local game for trying themes and gameplay settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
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
            // The board's own screen: the clock, the voice and the sounds
            // stop while a pushed page covers it.
            .onAppear {
                isVisible = true
                stoneSoundPlayer.prepare(theme: worn, enabled: playsStoneSounds)
                session.start { Setting(.voiceCountdown).wrappedValue }
            }
            .onDisappear {
                isVisible = false
                session.stop()
                stoneSoundPlayer.reset()
            }
            .surroundTheme(worn)
            // Pushed, not presented: a sheet opened from this screen does
            // not appear and restarts it, while a push in its own stack is
            // sound. The pages keep the app's own look, not the tried theme's.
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
        }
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
        .onChange(of: session.pendingMove) { _, move in
            if move != nil, autoSubmits {
                session.submit()
            }
        }
        .onChange(of: autoSubmits) { _, autoSubmits in
            // A stone already waiting for Submit is played, since Submit is
            // gone with the setting on.
            if autoSubmits, session.pendingMove != nil {
                session.submit()
            }
        }
    }
}

/// The demo's content, observing the game it draws.
private struct DemoGameContent: View {
    @ObservedObject var session: DemoGameSession
    @ObservedObject var game: Game
    let worn: SurroundTheme
    let saved: SurroundTheme
    let isTrying: Bool
    let isShowingUnchosen: Bool
    @ObservedObject var store: SurroundService
    @Binding var tab: DemoTrayTab
    let showsCoordinates: Bool
    let autoSubmits: Bool
    let choose: (SurroundTheme) -> Void
    let unlock: () -> Void
    let becomeSupporter: () -> Void
    @ObservedObject private var preferences = userDefaults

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

    private func clocks(_ style: GameDetailClockStyle) -> some View {
        GameDetailClockPair(game: game, topLeftPlayerColor: .black, style: style, alwaysConnected: true)
            // A clock opens a game's details; the demo has none.
            .allowsHitTesting(false)
    }

    private var board: some View {
        BoardView(
            boardPosition: game.currentPosition,
            showsCoordinate: showsCoordinates,
            // A second stone while one is on its way would commit over it.
            playable: !session.isSubmitting,
            newMove: $session.pendingMove,
            newPosition: $session.pendingPosition,
            surfaceIsInScene: worn.usesSceneBoardSurface
        )
        .aspectRatio(1, contentMode: .fit)
        #if DEBUG && MAIN_APP
        .overlay {
            if SurroundUITestContract.isEnabled {
                // The board is a canvas: this gives XCTest one stable
                // element over it, with the position as its value.
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "Go board"))
                    .accessibilityIdentifier(ID.demoBoard)
                    .accessibilityValue(Text(verbatim: boardUITestValue))
            }
        }
        #endif
    }

    #if DEBUG && MAIN_APP
    private var boardUITestValue: String {
        let position = game.currentPosition
        return "move \(position.lastMoveNumber), \(position.nextToMove == .black ? "black" : "white") to play"
    }
    #endif

    private func roundButton(_ systemName: String, label: Text, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(GameChromeButtonSurface())
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if session.pendingMove != nil, !autoSubmits, !session.isSubmitting {
                Button {
                    session.submit()
                } label: {
                    Text("Submit")
                        .font(.headline)
                        .foregroundStyle(onMark)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier(ID.demoSubmit)
            } else {
                // The hint is two lines in English and three in German. The
                // row grows with it: a frame with only a minimum height
                // takes no more than it is offered, so the fixed size goes
                // outside the frame. At 44 pt the shape is a capsule.
                Text("Tap and drag to place a stone. Drag outside of the board to cancel.")
                    .font(.footnote)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(GameChromeButtonSurface(shape: RoundedRectangle(cornerRadius: 22)))
            }
            roundButton("arrow.uturn.backward", label: Text("Undo", comment: "Button in the demo game that takes back the last stone"), id: ID.demoUndo) {
                session.undo()
            }
            .disabled(!session.canUndo)
            roundButton("trash", label: Text("Clear the board", comment: "Button in the demo game that removes every stone"), id: ID.demoClear) {
                session.clear()
            }
        }
    }

    private var tabs: some View {
        Picker(selection: $tab) {
            Text("Theme", comment: "Heading and accessibility label for the choice of theme").tag(DemoTrayTab.theme)
            Text("Gameplay").tag(DemoTrayTab.gameplay)
        } label: {
            Text("What to try", comment: "Accessibility label of the demo game's choice between themes and gameplay settings")
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier(ID.demoTabs)
    }

    private func tile(_ theme: SurroundTheme) -> some View {
        DemoThemeTile(theme: theme, isWorn: theme == worn.pickerTheme, isMine: theme == saved.pickerTheme,
                      isLocked: !entitlements.unlocks(theme)) {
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
        [
            ("coordinates", Text("Board coordinates"), Setting(.showsBoardCoordinates).binding),
            ("haptics", Text("Haptics"), Setting(.hapticsFeedback).binding),
            ("sounds", Text("Stone sounds"), Setting(.soundOnStonePlacement).binding),
            ("voice", Text("Voice countdown"), Setting(.voiceCountdown).binding),
            ("autoSubmit", Text("Auto-submit moves", comment: "Gameplay setting on its card in the demo game: moves are played without a Submit step in live games"), Setting(.autoSubmitForLiveGames).binding),
        ]
    }

    private var gameplayNote: some View {
        Text("These are your real settings. The demo plays as a live game.", comment: "Under the gameplay settings in the demo game")
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The tray under the board, on a phone and in portrait.
    private var tray: some View {
        VStack(alignment: .leading, spacing: 10) {
            tabs
                .padding(.horizontal, 16)
            switch tab {
            case .theme:
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            ForEach(themes) { theme in
                                tile(theme)
                                    .frame(width: 70, height: 70)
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
                caption
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier(ID.demoCaption)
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
                gameplayNote
                    .padding(.horizontal, 16)
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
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
    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            tabs
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch tab {
                    case .theme:
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 5), spacing: 2) {
                            ForEach(themes) { theme in
                                tile(theme)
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

    // MARK: Layout

    var body: some View {
        GeometryReader { geometry in
            // Landscape with room for a column beside the board, as Game
            // Detail has on iPad; otherwise the board over the tray.
            let wide = geometry.size.width >= 820 && geometry.size.width > geometry.size.height
            Group {
                if wide {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 12) {
                            clocks(.full)
                            panel
                        }
                        .frame(width: min(400, geometry.size.width * 0.36))
                        VStack(spacing: 10) {
                            board
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            actions
                                .frame(maxWidth: 560)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                } else {
                    VStack(spacing: 8) {
                        clocks(.compact)
                        board
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .layoutPriority(1)
                        actions
                            .padding(.horizontal, 4)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                    .frame(maxWidth: 700)
                    .frame(maxWidth: .infinity)
                    .safeAreaInset(edge: .bottom, spacing: 0) { tray }
                    // With no panel beside the board, Unlock sits in the bar.
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            if isTrying {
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
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        // Submit, Unlock and the settings' cards take the worn theme's mark,
        // as its selection ring does; Classic keeps the app's accent.
        .tint(worn == .standard ? Color.accentColor : worn.selectionMark)
        .environment(\.excludesBoardsFromSceneShadows, worn == .frostPine || worn == .sakuraStream)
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
    DemoGameView(initialTheme: .standard, store: SurroundService.previewInstance())
        .environmentObject(OGSService.previewInstance())
        .environmentObject(NavigationService())
}
#endif
