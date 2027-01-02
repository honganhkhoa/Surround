//
//  GameWindowRequest.swift
//  Surround
//

import Foundation

/// Only presentation choices cross a relaunch. Local edits, drafts and a
/// pending server action are never serialized with the window.
struct GameWindowMode: Codable, Equatable {
    let chat: Bool
    let analysis: Bool
    let zen: Bool

    var interaction: GameDetailInteraction {
        var result = GameDetailInteraction.forGame()
        result.setChatVisible(chat)
        result.setAnalyzing(analysis)
        return result
    }
}

/// The last main destination, scoped to its account. Sheets, post forms,
/// message threads, searches and unsent actions do not become launch routes.
struct MainWindowBookmark: Codable, Equatable {
    let root: String
    let accountID: Int?
    let gameID: Int?
    private(set) var panels: GameWindowMode?

    init(root: RootView, accountID: Int?, gameID: Int?, panels: GameWindowMode? = nil) {
        self.root = root.rawValue
        self.accountID = accountID
        self.gameID = gameID
        self.panels = panels
    }

    func mode(for gameID: Int?, tab: RootView?) -> GameWindowMode? {
        guard self.gameID != nil, gameID == self.gameID, tab?.rawValue == root else { return nil }
        return panels
    }

    func route(for account: Int?) -> AppRoute? {
        guard account == accountID, let tab = RootView(rawValue: root) else { return nil }
        switch tab {
        case .home, .publicGames: break
        case .privateMessages, .profile:
            guard account != nil else { return nil }
        case .settings, .about, .browser, .forums: return nil
        }
        return AppRoute(rootView: tab, ogsGameID: gameID)
    }
}

/// The scene can carry a live study between windows without archiving
/// references to a move tree that could change before a later launch.
struct GameWindowStudy: Equatable {
    let position: BoardPosition?
    let preferred: [ObjectIdentifier: BoardPosition]
    let markups: [ObjectIdentifier: BoardMarkups]

    /// Marks on a different move still belong to this study. Stepping
    /// through the recorded game, by itself, leaves no local work behind.
    func hasEdits(in tree: MoveTree) -> Bool {
        if !markups.isEmpty { return true }
        guard let position else { return false }
        return (tree.indexByBoardPosition[ObjectIdentifier(position)] ?? 0) > 0
    }

    /// Another window can remove an entire variation. Keep this window's
    /// closest surviving position and its own annotations on the remaining tree.
    func reconciled(in tree: MoveTree, live: BoardPosition) -> GameWindowStudy {
        var selected = position
        while let node = selected, !tree.contains(node) { selected = node.previousPosition }
        if position != nil, selected == nil { selected = live }
        return GameWindowStudy(
            position: selected,
            preferred: preferred.filter { tree.indexByBoardPosition[$0.key] != nil && tree.contains($0.value) },
            markups: markups.filter { tree.indexByBoardPosition[$0.key] != nil }
        )
    }

    /// Identical stones in two branches do not make them interchangeable.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.position === rhs.position && lhs.markups == rhs.markups
            && lhs.preferred.count == rhs.preferred.count
            && lhs.preferred.allSatisfy { rhs.preferred[$0.key] === $0.value }
    }
}

/// A handoff lives until the receiving scene has actually attached. SwiftUI
/// may coalesce an open or fail to create a window. Neither is a reason to
/// pop the user's current screen.
@MainActor
struct GameWindowRequest {
    enum Content {
        case game(Game, GameWindowMode?)
        case demo(UUID, DemoGameCoordinator.Presentation)
    }

    let id: GameWindowID
    let ticket = UUID()
    let content: Content
    let study: GameWindowStudy?
    let accountID: Int?
    let finish: () -> Void

    init?(game: Game, mode: GameWindowMode? = nil, study: GameWindowStudy? = nil,
          accountID: Int?, finish: @escaping () -> Void = {}) {
        guard let gameID = game.ogsID, gameID > 0 else { return nil }
        id = .game(gameID)
        content = .game(game, mode)
        self.study = study
        self.accountID = accountID
        self.finish = finish
    }

    init(demo: DemoGameCoordinator.Presentation, id: UUID, finish: @escaping () -> Void) {
        self.id = .demo(id)
        content = .demo(id, demo)
        study = nil
        accountID = nil
        self.finish = finish
    }

    func belongs(to account: Int?) -> Bool {
        if case .demo = content { return true }
        return accountID == account
    }
}

/// Only the local stones and presentation choices belong to this scene.
/// No timers, submissions or StoreKit state survive a relaunch.
struct DemoWindowSnapshot: Codable, Equatable {
    let id: UUID
    let moves: String
    let theme: String?
    let tray: String

    init(id: UUID, position: BoardPosition, theme: String?, tray: String) {
        self.id = id
        self.theme = theme
        self.tray = tray
        var last: BoardPosition? = position
        var path: [Move] = []
        while let position = last, let move = position.lastMove {
            path.append(move)
            last = position.previousPosition
        }
        moves = path.reversed().map { $0.toOGSString() }.joined()
    }

    func game(for window: UUID) -> Game? {
        guard id == window,
              let decoded = try? Move.fromMoveString(moveString: moves, boardWidth: 19, boardHeight: 19) else {
            return nil
        }
        let stones = decoded.compactMap { move -> [Int]? in
            guard case .placeStone(let row, let column) = move else { return nil }
            return [column, row]
        }
        guard stones.count == decoded.count, let game = try? DemoGame.makeGame(moves: stones),
              game.currentPosition.lastMoveNumber == stones.count else { return nil }
        return game
    }
}
