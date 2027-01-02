//
//  GameCommands.swift
//  Surround
//

import SwiftUI

/// The toolbar owns panel changes, including focus dismissal and Zen's
/// transition. The game view owns the board, the pending stone and the tree.
struct GameToolbarActions {
    let chat: Bool
    let analysis: Bool
    let zen: Bool
    let setChat: (Bool) -> Void
    let setAnalysis: (Bool) -> Void
    let setZen: (Bool) -> Void
}

extension EnvironmentValues {
    @Entry var gameToolbarActions: GameToolbarActions?
    @Entry var hostedGameCommands: Binding<PublishedGameCommands?>?
}

extension FocusedValues {
    @Entry var gameCommands: PublishedGameCommands?
    @Entry var demoBoard: DemoBoardSelection?
}

/// Local play only shares the three stone commands. Never expose server
/// commands or reuse a game ID to address the demo: all demos have one ID.
@MainActor
struct DemoBoardSelection: Equatable {
    let window: UUID
    let demo: UUID
    let position: ObjectIdentifier
    let pending: ObjectIdentifier?
    let actions: Set<GamePlayAction>

    init(in nav: NavigationService, presentation: DemoGamePresentation) {
        let session = presentation.session
        window = nav.announcerWindow
        demo = presentation.id
        position = ObjectIdentifier(session.game.currentPosition)
        pending = session.pendingPosition.map(ObjectIdentifier.init)
        if session.canEnterCoordinate {
            actions = [.enterCoordinate]
        } else if session.pendingMove != nil, pending != nil, !session.isSubmitting, session.coordinateRequest == nil {
            actions = [.submit, .clear]
        } else {
            actions = []
        }
    }

    func belongs(to scene: WindowCommandTarget) -> Bool {
        guard window == scene.nav.announcerWindow else { return false }
        if let id = scene.nav.gameWindow { return id == .demo(demo) }
        #if targetEnvironment(macCatalyst)
        return scene.state.top == .macDemo
        #else
        return false
        #endif
    }

    func play(_ action: GamePlayAction, in scene: WindowCommandTarget) {
        guard belongs(to: scene), scene.isCurrent, !scene.window.isEditingText,
              scene.stack.path.last == scene.state.top, actions.contains(action),
              let opening = scene.nav.demoGames.presentation,
              self == DemoBoardSelection(in: scene.nav, presentation: opening) else { return }
        switch action {
        case .enterCoordinate: opening.session.enterCoordinate()
        case .submit: opening.session.submit()
        case .clear: opening.session.undo()
        default: break
        }
    }
}

@MainActor
struct GameCommandTarget {
    /// Publish a new target only for a meaningful change. Publishing a
    /// freshly built closure or binding on every pass can cause a focus loop.
    struct Selection: Equatable {
        let game: ObjectIdentifier
        let position: ObjectIdentifier
        let account: Int?
        let pending: Move?
        let actions: Set<GamePlayAction>
        let selected: ObjectIdentifier?
        let steps: Set<AnalysisNavigation.Step>
        let preview: Bool
        let analysis: Bool
        let playback: Bool
        let chat: Bool
        let zen: Bool
        let coordinates: Bool
        let editing: Bool
        let canEstimateAnalysis: Bool
        let canOpenWindow: Bool
        let canMoveWindow: Bool
    }

    let nav: NavigationService
    let controls: GamePlayControls
    let toolbar: GameToolbarActions
    let session: ChatSessionState
    let analysis: AnalysisNavigation?
    let enterAnalysisCoordinate: (() -> Void)?
    let setCoordinates: (Bool) -> Void
    let estimateAnalysis: () -> Void
    let isVisible: () -> Bool
    let windowActions: GameWindowActions?

    var selection: Selection {
        let game = controls.game
        var available = controls.availability.actions
        if enterAnalysisCoordinate != nil { available.insert(.enterCoordinate) }
        let steps = analysis.map { actions in
            Set(AnalysisNavigation.Step.allCases.filter { actions.destination(for: $0) != nil })
        } ?? []
        return Selection(game: ObjectIdentifier(game), position: ObjectIdentifier(game.currentPosition),
                         account: controls.ogs.user?.id, pending: controls.pendingMove.wrappedValue,
                         actions: available, selected: analysis?.selectedPosition.map(ObjectIdentifier.init),
                         steps: steps, preview: controls.hasPreview, analysis: toolbar.analysis,
                         playback: !game.analysisAvailable, chat: toolbar.chat, zen: toolbar.zen,
                         coordinates: coordinates, editing: session.wantsInputFocus,
                         canEstimateAnalysis: analysis?.selectedPosition != nil && game.analysisAvailable,
                         canOpenWindow: windowActions != nil, canMoveWindow: windowActions?.canMove == true)
    }
    let coordinates: Bool

    /// A published menu represents one particular state of the game.
    /// Re-read live references when the menu item or shortcut fires.
    func accepts(_ snapshot: Selection, in scene: WindowCommandTarget, needsBoardFocus: Bool) -> Bool {
        guard scene.nav === nav, scene.isCurrent, isVisible(), snapshot == selection,
              controls.state.matches(gameID: controls.game.ID, accountID: snapshot.account),
              controls.state.confirmation == nil, controls.state.rematchPresentation == nil,
              controls.state.coordinateRequest == nil else { return false }
        return !needsBoardFocus || (!session.wantsInputFocus && !scene.window.isEditingText)
    }

    func focusChat() {
        if !toolbar.chat { toolbar.setChat(true) }
        session.requestInputFocus()
    }
}

/// The commands keep the snapshot that was actually drawn. An old menu must
/// never submit a newer stone, even if it would also be legal to play.
@MainActor
struct PublishedGameCommands {
    let owner: UUID
    let target: GameCommandTarget
    let selection: GameCommandTarget.Selection

    #if !targetEnvironment(macCatalyst)
    /// Resolve again on key down. A sheet, a different tab or a text
    /// insertion point can take focus while a key command is installed.
    func analysisAction(_ step: AnalysisNavigation.Step, in scene: WindowCommandTarget?) -> (() -> Void)? {
        guard let scene, !selection.editing, scene.state.accountID == selection.account,
              selection.steps.contains(step), let analysis = target.analysis,
              target.accepts(selection, in: scene, needsBoardFocus: true) else { return nil }
        return { analysis.follow(step) }
    }

    func panelAction(in scene: WindowCommandTarget?,
                     _ perform: @escaping (GameCommandTarget) -> Void) -> (() -> Void)? {
        guard let scene, scene.nav.gameWindow != nil, !selection.zen,
              scene.state.accountID == selection.account,
              target.accepts(selection, in: scene, needsBoardFocus: false) else { return nil }
        return { perform(target) }
    }

    func escapeAction(in scene: WindowCommandTarget?) -> (() -> Void)? {
        guard let scene, !selection.editing, scene.state.accountID == selection.account,
              selection.zen || selection.actions.contains(.clear),
              target.accepts(selection, in: scene, needsBoardFocus: true) else { return nil }
        if selection.actions.contains(.clear) {
            return { target.controls.perform(.clear) }
        }
        return { target.toolbar.setZen(false) }
    }
    #endif
}

#if !targetEnvironment(macCatalyst)
@MainActor
final class IPadBoardKeys {
    // Unmodified arrows and Escape normally reach the iPad focus system
    // before the Game menu. Give only the visible board's available keys
    // priority. A text editor or a sheet can take focus after registration.
    private weak var controller: UIViewController?
    private var boardKeys = [BoardKey: UIKeyCommand]()
    private var board: PublishedGameCommands?
    private var commandTarget: WindowCommandTarget?

    private enum BoardKey: Hashable {
        case escape
        case focusChat, toggleChat, toggleAnalysis, openLink
        case step(AnalysisNavigation.Step)

        @MainActor
        var input: String? {
            switch self {
            case .escape: UIKeyCommand.inputEscape
            case .openLink: "o"
            case .focusChat: "l"
            case .toggleChat: "c"
            case .toggleAnalysis: "a"
            case .step(.previous), .step(.first): UIKeyCommand.inputLeftArrow
            case .step(.next), .step(.live): UIKeyCommand.inputRightArrow
            case .step(.previousBranch): UIKeyCommand.inputUpArrow
            case .step(.nextBranch): UIKeyCommand.inputDownArrow
            case .step(.fork): nil
            }
        }

        var modifiers: UIKeyModifierFlags {
            switch self {
            case .focusChat, .toggleChat, .toggleAnalysis: [.command, .alternate]
            case .step(.first), .step(.live), .openLink: .command
            default: []
            }
        }
    }

    func remove() {
        for command in boardKeys.values { controller?.removeKeyCommand(command) }
        boardKeys.removeAll()
        controller = nil
        board = nil
        commandTarget = nil
    }

    func update(_ game: PublishedGameCommands?, in scene: WindowCommandTarget?,
                on controller: UIViewController, action: Selector) {
        if controller !== self.controller { remove() }
        self.controller = controller
        board = game
        commandTarget = scene
        var needed = Set<BoardKey>()
        if let state = game?.selection, !state.editing, scene != nil {
            if state.zen || state.actions.contains(.clear) { needed.insert(.escape) }
            for step in AnalysisNavigation.Step.menuOrder where state.steps.contains(step) {
                needed.insert(.step(step))
            }
        }
        // In Split View on iPadOS 18 the Game menu can come from
        // Home even while the other window receives the board keys.
        // Route panel shortcuts through that window, including while
        // Chat has the insertion point. Leave arrows to the editor.
        if let scene, scene.nav.gameWindow != nil, let game {
            needed.insert(.openLink)
            if !game.selection.zen {
                needed.formUnion([.toggleChat, .toggleAnalysis])
                if scene.state.signedIn { needed.insert(.focusChat) }
            }
        }
        for (key, command) in boardKeys where !needed.contains(key) {
            controller.removeKeyCommand(command)
            boardKeys.removeValue(forKey: key)
        }
        for key in needed where boardKeys[key] == nil {
            guard let input = key.input else { continue }
            let command = UIKeyCommand(input: input, modifierFlags: key.modifiers, action: action)
            command.wantsPriorityOverSystemBehavior = true
            command.allowsAutomaticMirroring = false
            boardKeys[key] = command
            controller.addKeyCommand(command)
        }
    }

    func resolve(_ sender: Any?) -> (() -> Void)? {
        guard let command = sender as? UIKeyCommand, let board, let controller,
              controller.viewIfLoaded?.window === commandTarget?.window.window,
              let key = boardKeys.first(where: {
                  $0.value.input == command.input && $0.value.modifierFlags == command.modifierFlags
              })?.key else { return nil }
        switch key {
        case .openLink:
            guard let commandTarget, commandTarget.isCurrent else { return nil }
            return { commandTarget.openGameLink() }
        case .escape: return board.escapeAction(in: commandTarget)
        case .focusChat:
            guard commandTarget?.state.signedIn == true else { return nil }
            return board.panelAction(in: commandTarget) { $0.focusChat() }
        case .toggleChat:
            return board.panelAction(in: commandTarget) { $0.toolbar.setChat(!$0.toolbar.chat) }
        case .toggleAnalysis:
            return board.panelAction(in: commandTarget) { $0.toolbar.setAnalysis(!$0.toolbar.analysis) }
        case .step(let step): return board.analysisAction(step, in: commandTarget)
        }
    }
}

/// A separate game scene has no tab controller. Its SwiftUI root owns the
/// same priority commands, leaving keyboard focus on the board or its editor.
private struct GameWindowKeys: UIViewRepresentable {
    let game: PublishedGameCommands?
    let scene: WindowCommandTarget

    final class Anchor: UIView {
        // UIKit sends the action up the responder chain to that window.
        // Neither a command nor a closed scene should keep an anchor alive.
        static let owners = NSMapTable<UIWindow, Anchor>.weakToWeakObjects()
        let keys = IPadBoardKeys()
        var game: PublishedGameCommands?
        var scene: WindowCommandTarget?

        override func willMove(toWindow next: UIWindow?) {
            if let window, window !== next { detach() }
            super.willMove(toWindow: next)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            update()
        }

        func detach() {
            keys.remove()
            if let window, Self.owners.object(forKey: window) === self {
                Self.owners.removeObject(forKey: window)
            }
        }

        func update() {
            guard let window, let controller = window.rootViewController, let scene,
                  scene.nav.gameWindow != nil, let game, game.target.nav === scene.nav else {
                detach()
                return
            }
            if let previous = Self.owners.object(forKey: window), previous !== self {
                previous.detach()
            }
            Self.owners.setObject(self, forKey: window)
            keys.update(game, in: scene, on: controller, action: #selector(UIWindow.surroundGameKey(_:)))
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.game = game
        view.scene = scene
        view.update()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: Void) {
        view.detach()
        view.game = nil
        view.scene = nil
    }
}

private extension UIWindow {
    @objc func surroundGameKey(_ sender: UIKeyCommand) {
        GameWindowKeys.Anchor.owners.object(forKey: self)?.keys.resolve(sender)?()
    }
}
#endif

/// Each iPad tab has its own UIHostingController. Publish the visible
/// board and the selected page's Back action on the SwiftUI side of that
/// boundary, where the scene installs the Game and Go menus.
struct IPadTabCommandHost: ViewModifier {
    @State private var published: PublishedGameCommands?
    @State private var pages: [HostedPageDismiss] = []
    @EnvironmentObject private var navigation: NavigationService

    func body(content: Content) -> some View {
        content
            .environment(\.hostedGameCommands, $published)
            .environment(\.hostedPageDismiss, $pages)
            .focusedSceneValue(\.windowDismiss, pages.last { $0.tab == navigation.rootView }?.action)
            .focusedSceneValue(\.gameCommands, published)
    }
}

struct GameCommandFocus: ViewModifier {
    let target: GameCommandTarget?
    @Environment(\.hostedGameCommands) private var hosted
    #if !targetEnvironment(macCatalyst)
    @Environment(\.tabCommandTarget) private var scene
    #endif
    @State private var owner = UUID()
    @State private var published: PublishedGameCommands?
    @State private var appeared = false

    private func publish(_ commands: PublishedGameCommands?) {
        if let hosted {
            // A disappearing tab may report last, after another game took focus.
            if commands != nil || hosted.wrappedValue?.owner == owner {
                hosted.wrappedValue = commands
            }
        } else {
            published = commands
        }
    }

    func body(content: Content) -> some View {
        if WindowCommandHost.isSupported {
            let selection = appeared ? target?.selection : nil
            content
                .focusedSceneValue(\.gameCommands, published)
                #if !targetEnvironment(macCatalyst)
                .background {
                    if let scene, scene.nav.gameWindow != nil {
                        GameWindowKeys(game: published, scene: scene)
                            .frame(width: 0, height: 0)
                    }
                }
                #endif
                .onAppear { appeared = true }
                .onChange(of: selection, initial: true) { _, value in
                    if let value, let target {
                        publish(PublishedGameCommands(owner: owner, target: target, selection: value))
                    } else {
                        publish(nil)
                    }
                }
                .onDisappear {
                    appeared = false
                    publish(nil)
                }
        } else {
            content
        }
    }
}

struct GameCommands: Commands {
    @FocusedValue(\.windowNavigation) private var scene
    @FocusedValue(\.gameCommands) private var game
    @FocusedValue(\.moveDemoWindow) private var moveDemo
    @FocusedValue(\.demoBoard) private var demo

    private var localBoard: DemoBoardSelection? {
        guard let scene, let demo, demo.belongs(to: scene) else { return nil }
        return demo
    }

    /// The demo stays alive when its tab is hidden. A retained menu
    /// command can move only the presentation visible in this main window.
    private var movableDemo: MoveDemoWindow? {
        guard let scene, let moveDemo, scene.nav.gameWindow == nil,
              scene.nav.demoGames.presentation?.id == moveDemo.id else { return nil }
        #if targetEnvironment(macCatalyst)
        guard localBoard?.demo == moveDemo.id, scene.stack.path.last == .macDemo else { return nil }
        #endif
        return moveDemo
    }

    private var selection: GameCommandTarget.Selection? {
        guard localBoard == nil, let scene, let game, game.target.nav === scene.nav,
              scene.state.accountID == game.selection.account else { return nil }
        return game.selection
    }

    private var usingBoard: Bool { selection?.editing == false }
    private var gameURL: URL? {
        guard selection != nil else { return nil }
        return game?.target.controls.game.ogsURL
    }

    private func link(_ action: (URL) -> Void) {
        guard let url = gameURL else { return }
        run { target in
            if target.controls.game.ogsURL == url { action(url) }
        }
    }
    private var showsTools: Bool { selection?.zen == false }

    private func run(needsBoardFocus: Bool = false, _ action: (GameCommandTarget) -> Void) {
        guard let scene, let game, let selection,
              game.target.accepts(selection, in: scene, needsBoardFocus: needsBoardFocus) else { return }
        action(game.target)
    }

    private func toggled(_ key: KeyPath<GameCommandTarget.Selection, Bool>,
                         _ change: @escaping (GameCommandTarget, Bool) -> Void) -> Binding<Bool> {
        Binding(get: { selection?[keyPath: key] == true }, set: { value in run { change($0, value) } })
    }

    private func allows(_ action: GamePlayAction) -> Bool {
        if let localBoard { return localBoard.actions.contains(action) }
        return usingBoard && selection?.actions.contains(action) == true
    }

    private func play(_ action: GamePlayAction) {
        guard allows(action) else { return }
        if let localBoard, let scene {
            localBoard.play(action, in: scene)
        } else {
            run(needsBoardFocus: true) { target in
                if action == .enterCoordinate, target.analysis != nil {
                    target.enterAnalysisCoordinate?()
                } else {
                    target.controls.perform(action)
                }
            }
        }
    }

    @ViewBuilder
    private var analysisSteps: some View {
        ForEach(AnalysisNavigation.Step.menuOrder, id: \.self) { step in
            if let command = step.command {
                let enabled = usingBoard && selection?.steps.contains(step) == true
                Button(command.title) {
                    run(needsBoardFocus: true) { $0.analysis?.follow(step) }
                }
                .keyboardShortcut(enabled ? command.shortcut : nil)
                .disabled(!enabled)
            }
        }
    }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            // A divider after the first item split this group on Catalyst,
            // dropping the window command from File. Keep the game actions together.
            Divider()
            Button("Open Game in New Window") { run { $0.windowActions?.open(false) } }
                .disabled(selection?.canOpenWindow != true)
            Button("Copy Game Link") { link(GameLinkActions.copy) }
                .disabled(gameURL == nil)
            Button("Share…") { link { scene?.window.share($0) } }
                .disabled(gameURL == nil)
            Button("Open in Browser") { link { SystemPlatformServices.shared.open($0) } }
                .disabled(gameURL == nil)
        }
        CommandGroup(after: .windowArrangement) {
            Button("Move Game to New Window") {
                if let movableDemo {
                    guard scene?.isCurrent == true else { return }
                    movableDemo()
                } else {
                    run { $0.windowActions?.open(true) }
                }
            }
            .disabled(selection?.canMoveWindow != true && movableDemo == nil)
        }
        CommandGroup(after: .sidebar) {
            Divider()
            Toggle("Chat", isOn: toggled(\.chat) { $0.toolbar.setChat($1) })
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(!showsTools)
            Toggle(selection?.playback == true ? String(localized: "Playback") : String(localized: "Analysis"),
                   isOn: toggled(\.analysis) { $0.toolbar.setAnalysis($1) })
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(!showsTools)
            Toggle("Zen Mode", isOn: toggled(\.zen) { $0.toolbar.setZen($1) })
                .keyboardShortcut("z", modifiers: [.command, .control])
                .disabled(selection == nil)
            Toggle("Board Coordinates", isOn: toggled(\.coordinates) { $0.setCoordinates($1) })
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(selection == nil)
        }
        CommandMenu("Game") {
            Button("Enter Coordinate…") { play(.enterCoordinate) }
                .keyboardShortcut(allows(.enterCoordinate) ? KeyboardShortcut("l") : nil)
                .disabled(!allows(.enterCoordinate))
            Button("Submit Move") { play(.submit) }
                .keyboardShortcut(allows(.submit) ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .disabled(!allows(.submit))
            if selection?.zen == true && !allows(.clear) {
                Button("Exit Zen Mode") { run(needsBoardFocus: true) { $0.toolbar.setZen(false) } }
                    .keyboardShortcut(usingBoard ? KeyboardShortcut(.escape, modifiers: []) : nil)
                    .disabled(!usingBoard)
            } else {
                Button("Clear Pending Stone") { play(.clear) }
                    .keyboardShortcut(allows(.clear) ? KeyboardShortcut(.escape, modifiers: []) : nil)
                    .disabled(!allows(.clear))
            }
            Button("Pass…") { play(.pass) }.disabled(!allows(.pass))
            Button("Request Undo") { play(.undo) }.disabled(!allows(.undo))
            if selection?.actions.contains(.cancel) == true {
                Button("Cancel Game…") { play(.cancel) }.disabled(!allows(.cancel))
            } else {
                Button("Resign…") { play(.resign) }.disabled(!allows(.resign))
            }
            Button("Accept Removed Stones…") { play(.acceptScore) }.disabled(!allows(.acceptScore))
            Divider()
            Button("Estimate Score") {
                if selection?.canEstimateAnalysis == true {
                    run(needsBoardFocus: true) { $0.estimateAnalysis() }
                } else {
                    play(.estimate)
                }
            }
            .disabled(!usingBoard || !(allows(.estimate) || selection?.canEstimateAnalysis == true))
            Button("Focus Chat") { run { $0.focusChat() } }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(!showsTools || scene?.state.signedIn != true)
            Divider()
            analysisSteps
        }
    }
}
