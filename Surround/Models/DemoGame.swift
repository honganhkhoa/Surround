import Combine
import Foundation

// The demo game: a local 19×19 game where one person places the stones of
// both sides, to feel the gameplay settings and to see a theme on a real
// board. These are its rules only: the position it starts from, its clock,
// and what choosing a theme there does. `DemoGameView` draws it.

enum DemoGame {
    /// 20 seconds, then 5 periods of 15: short enough that the low-time look
    /// and the voice countdown come within a move or two.
    static let mainTime = 20
    static let periods = 5
    static let periodTime = 15
    static var timeControlSystem: TimeControlSystem {
        .ByoYomi(mainTime: mainTime, periods: periods, periodTime: periodTime)
    }

    /// The ten opening moves, each as column and row from the top left,
    /// Black first. A board with stones on it shows a theme's stones and its
    /// last-move mark at once.
    static let opening: [[Int]] = [
        [15, 3], [3, 15], [15, 15], [3, 3], [5, 16],
        [2, 13], [9, 15], [16, 5], [13, 2], [16, 9],
    ]

    /// The game as OGS would describe it. Game Detail's clocks and board read
    /// a game through this payload, so the demo makes one.
    static func payload(moves: [[Int]] = opening, now: Date = Date()) -> [String: Any] {
        let time: [String: Any] = ["thinking_time": mainTime, "periods": periods, "period_time": periodTime]
        let nextIsBlack = moves.count % 2 == 0
        return [
            "game_id": -1,
            "game_name": "Demo game",
            "private": true,
            "ranked": false,
            "disable_analysis": true,
            "black_player_id": 1,
            "white_player_id": 2,
            "width": 19,
            "height": 19,
            "handicap": 0,
            "komi": 6.5,
            "rules": "japanese",
            "phase": "play",
            "initial_player": "black",
            "initial_state": ["black": "", "white": ""],
            "moves": moves.map { [$0[0], $0[1], 0] },
            "players": [
                "black": ["username": "Black", "id": 1],
                "white": ["username": "White", "id": 2],
            ],
            "time_control": [
                "system": "byoyomi",
                "time_control": "byoyomi",
                "speed": "live",
                "pause_on_weekends": false,
                "main_time": mainTime,
                "period_time": periodTime,
                "periods": periods,
            ],
            "clock": [
                "game_id": -1,
                "title": "Demo game",
                "current_player": nextIsBlack ? 1 : 2,
                "black_player_id": 1,
                "white_player_id": 2,
                "last_move": now.timeIntervalSince1970 * 1000,
                "black_time": time,
                "white_time": time,
            ],
        ]
    }

    /// A new demo game on `moves`, its clock starting now.
    static func makeGame(moves: [[Int]] = opening, now: Date = Date()) throws -> Game {
        let data = try JSONSerialization.data(withJSONObject: payload(moves: moves, now: now))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let game = Game(ogsGame: try decoder.decode(OGSGame.self, from: data))
        game.clock?.calculateTimeLeft(with: timeControlSystem, pauseControl: nil)
        return game
    }

    /// The clock of the side that just moved: main time keeps what is left,
    /// and a period that was running starts again in full.
    static func timeAfterMove(_ time: ThinkingTime) -> ThinkingTime {
        var time = time
        if time.thinkingTimeLeft == 0 {
            time.thinkingTime = 0
            time.periodTimeLeft = Double(periodTime)
            time.periods = time.periodsLeft
        } else {
            time.thinkingTime = time.thinkingTimeLeft
        }
        return time
    }

    /// The clock once `mover` has played and it is `next`'s turn.
    static func clock(_ clock: OGSClock, after mover: StoneColor, next: StoneColor, now: Date = Date()) -> OGSClock {
        var clock = clock
        if mover == .black {
            clock.blackTime = timeAfterMove(clock.blackTime)
        } else {
            clock.whiteTime = timeAfterMove(clock.whiteTime)
        }
        return turned(clock, to: next, now: now)
    }

    /// The clock after the demo was off screen for `pause` seconds: the turn
    /// goes on from where it stopped. Time already used stays used, in main
    /// time and in periods alike, and the time away is not counted.
    static func resumed(_ clock: OGSClock, afterPause pause: TimeInterval) -> OGSClock {
        var clock = clock
        clock.lastMoveTime += max(0, pause) * 1000
        return clock
    }

    /// The same clock with `next` to move from now, as after an undo.
    static func turned(_ clock: OGSClock, to next: StoneColor, now: Date = Date()) -> OGSClock {
        var clock = clock
        clock.lastMoveTime = now.timeIntervalSince1970 * 1000
        clock.currentPlayerColor = next
        clock.currentPlayerId = next == .black ? clock.blackPlayerId : clock.whitePlayerId
        return clock
    }
}

/// What the demo wears. Choosing a theme the person can use makes it their
/// theme at once, as in every picker. A locked one is only worn in the demo:
/// nothing is saved, and it is gone when the demo closes.
struct DemoThemeChoice: Equatable {
    /// A theme the demo shows in place of the person's own: a locked one
    /// being tried, or one they can use that the demo was opened on and
    /// that they have not chosen.
    var showing: SurroundTheme?

    /// The demo as it opens on `theme`'s page, or on the person's own theme
    /// from Settings. It shows that theme, whether or not it is locked, and
    /// saves nothing: opening the demo is not choosing a theme.
    static func opening(on theme: SurroundTheme, saved: SurroundTheme) -> DemoThemeChoice {
        theme.pickerTheme == saved.pickerTheme ? DemoThemeChoice() : DemoThemeChoice(showing: theme.pickerTheme)
    }

    /// What a tap on `theme`'s tile does: the choice afterwards, and the
    /// theme to save, if any.
    static func choosing(_ theme: SurroundTheme, saved: SurroundTheme,
                         entitlements: ThemeEntitlements,
                         enforcing: Bool = SurroundTheme.sellsPaidThemes) -> (choice: DemoThemeChoice, saves: SurroundTheme?) {
        let theme = theme.pickerTheme
        guard entitlements.unlocks(theme, enforcing: enforcing) else {
            return (DemoThemeChoice(showing: theme), nil)
        }
        // Choosing the family again keeps its current look.
        return (DemoThemeChoice(), theme == saved.pickerTheme ? nil : theme)
    }

    /// The theme the demo shows. Once the shown theme is the person's own
    /// (bought from the demo, which saves it), their saved look of it is worn.
    func worn(saved: SurroundTheme) -> SurroundTheme {
        guard let showing, showing.pickerTheme != saved.pickerTheme else { return saved }
        return showing
    }

    /// What the look button does while the demo wears Flowing Ink: the next
    /// of its four looks. A look the person can use is saved, as the button
    /// saves it in a game, and Flowing Ink becomes their theme if it was not.
    /// A look they cannot use is only worn. Nil for any other theme.
    static func cyclingLook(worn: SurroundTheme, entitlements: ThemeEntitlements,
                            enforcing: Bool = SurroundTheme.sellsPaidThemes) -> (choice: DemoThemeChoice, saves: SurroundTheme?)? {
        guard worn.isFlowingInk else { return nil }
        let next = worn.nextFlowingInkTheme
        guard entitlements.unlocks(next, enforcing: enforcing) else {
            return (DemoThemeChoice(showing: next), nil)
        }
        return (DemoThemeChoice(), next)
    }

    /// Whether the demo shows a theme the person cannot use yet.
    func isTrying(saved: SurroundTheme, entitlements: ThemeEntitlements,
                  enforcing: Bool = SurroundTheme.sellsPaidThemes) -> Bool {
        let worn = worn(saved: saved)
        return worn.pickerTheme != saved.pickerTheme && !entitlements.unlocks(worn, enforcing: enforcing)
    }

    /// Whether the demo shows a theme the person can use but has not chosen:
    /// one they opened the demo on, or one a Supporter tier bought from the
    /// demo has just unlocked. It stays on screen until they pick a theme.
    func isShowingUnchosen(saved: SurroundTheme, entitlements: ThemeEntitlements,
                           enforcing: Bool = SurroundTheme.sellsPaidThemes) -> Bool {
        let worn = worn(saved: saved)
        return worn.pickerTheme != saved.pickerTheme && entitlements.unlocks(worn, enforcing: enforcing)
    }
}

/// A mounted screen that can present the window's demo game, and the rule
/// for which of them does.
struct DemoGamePresenter: Equatable {
    /// Where in the window the screen sits.
    enum Place: Equatable {
        /// The window's root, under everything: the last to present.
        case window
        /// A tab's own stack. The tab keeps its stack mounted while another
        /// tab is selected, and nothing can be presented from it then.
        case tab(RootView)
        /// A sheet or another presented stack. It is above every tab, and a
        /// screen under it cannot present without closing it.
        case presented

        fileprivate var level: Int {
            switch self {
            case .window: 0
            case .tab: 1
            case .presented: 2
            }
        }
    }

    let id: UUID
    let place: Place
    /// How far inside its stack the screen sits: a theme's page is above the
    /// Settings that led to it.
    let depth: Int

    /// The one that presents the demo: of the screens the person can see,
    /// the topmost. A presented stack comes before the selected tab's own,
    /// and the window's root last; in the same place the deepest, and among
    /// equals the newest.
    static func presenting(among presenters: [DemoGamePresenter], selectedTab: RootView) -> UUID? {
        presenters.reduce(nil as DemoGamePresenter?) { best, presenter in
            if case .tab(let tab) = presenter.place, tab != selectedTab { return best }
            guard let best else { return presenter }
            return (presenter.place.level, presenter.depth) >= (best.place.level, best.depth) ? presenter : best
        }?.id
    }
}

/// Holds one window's demo game while it is open, and says which of the
/// mounted screens presents it.
///
/// A screen that opens the demo can go while the demo is open, as the
/// window's layout changes: the Duo switches between its screens when it
/// folds, and between a rail and a bar when it turns. A sheet over the
/// Settings tab is built anew then (`TabStack`), without a theme's page that
/// was open in it, and a cover presented from that page goes with it. So each
/// such screen is a host (`demoGameHost`), the topmost host the person can see
/// presents the demo (`DemoGamePresenter.presenting`), and when that host goes
/// the next one presents it again, with the same game.
@MainActor
final class DemoGameHosts<Opening: AnyObject>: ObservableObject {
    typealias Presentation = Opening

    @Published private(set) var presentation: Opening?
    @Published private(set) var hosts: [DemoGamePresenter] = []

    nonisolated init() {}

    /// The host that presents while `selectedTab` is the window's tab. A
    /// host left in another tab stays mounted there and is passed over.
    func presentingHost(selectedTab: RootView) -> UUID? {
        DemoGamePresenter.presenting(among: hosts, selectedTab: selectedTab)
    }

    func open(_ opening: Opening) {
        presentation = opening
    }

    func close(_ opening: Opening?) {
        guard let opening, presentation === opening else { return }
        presentation = nil
    }

    func add(_ host: DemoGamePresenter) {
        if let index = hosts.firstIndex(where: { $0.id == host.id }) {
            if hosts[index] != host { hosts[index] = host }
        } else {
            hosts.append(host)
        }
    }

    func removeHost(_ id: UUID) {
        hosts.removeAll { $0.id == id }
    }
}

/// Keep the same play area when the clocks move to the title bar. The
/// panel narrows first, leaving a 400 pt board even at the window minimum.
struct MacDemoGameLayout: Equatable {
    static let minimumWidth: CGFloat = 760
    static let gap: CGFloat = 12
    let panelWidth: CGFloat
    let boardSide: CGFloat
    let clockWidth: CGFloat?

    init(size: CGSize) {
        panelWidth = min(300, max(264, floor(size.width / 4)))
        let width = max(0, size.width - panelWidth - 2 * Self.gap)
        // Allow a 40 pt action row and space above and below the board.
        let margins = min(78, max(56, size.height - 400))
        boardSide = max(0, min(width, size.height - margins))
        let column = width - boardSide - Self.gap
        clockWidth = column >= 176 ? min(column, 220) : nil
    }
}

/// How the demo game arranges itself in its window: the board over a tray,
/// or clocks and a panel beside the board, and where Undo and Clear go. It
/// reads the window's size, never the device: a phone on its side, an iPad's
/// narrow window and the Duo's screens all come out of the same rules.
struct DemoGameLayout: Equatable {
    enum Tray: Equatable {
        /// Tabs, the row of themes with its caption, or the settings' cards
        /// with their note.
        case full
        /// Where height is tight, as on a short phone or the Duo's cover
        /// screen: tabs, the row and one line.
        case short
    }

    enum Arrangement: Equatable {
        /// The board over the tray: a tall window.
        case stacked(Tray)
        /// Clocks and the panel in a column beside the board: a wide window.
        /// Where the Duo's fold divides the window (Book), the column fills
        /// the leading screen and `fold` is the width kept free between the
        /// two; otherwise `fold` is zero.
        case beside(columnWidth: CGFloat, fold: CGFloat)
        /// Book turned on its side: clocks and the board in the `top` points
        /// above the fold, the panel below it.
        case acrossFold(top: CGFloat, fold: CGFloat)
    }

    /// Where Unlock sits while a locked theme is tried.
    enum UnlockPlace: Equatable {
        /// In the bar: a tall window with the full tray and a bar of its own.
        case bar
        /// A link beside the tray's caption: where the tray is short, and
        /// where the toolbar is a rail, which has no room for it.
        case tray
        /// With the offers in the panel, beside the board or below the fold.
        case panel
    }

    var arrangement: Arrangement
    /// Whether Undo and Clear sit in the toolbar's rail (the Duo) and not
    /// beside the hint.
    var actionsInRail: Bool
    /// How many themes the panel shows across.
    var panelColumns: Int

    /// Every arrangement has one place for Unlock, with a rail or without.
    var unlockPlace: UnlockPlace {
        switch arrangement {
        case .stacked(.full) where !actionsInRail: .bar
        case .stacked: .tray
        case .beside, .acrossFold: .panel
        }
    }

    /// What the stacked arrangement needs besides the board with the full
    /// tray: the clocks, the hint's row, the tray and the gaps between them.
    static let stackedChromeWithFullTray: CGFloat = 300
    /// The widest the stacked content gets, and the margin beside the board.
    static let stackedMaximumWidth: CGFloat = 700
    static let margin: CGFloat = 8
    /// A pane of the Duo must be at least this large to hold a part of the demo.
    static let minimumPane: CGFloat = 200

    /// - Parameters:
    ///   - size: The demo's content area, inside the safe area.
    ///   - hasRail: Whether the toolbar is a rail beside the content.
    ///   - fold: The Duo's fold where it divides the content (Book), in the
    ///     content's coordinates.
    init(size: CGSize, hasRail: Bool, fold: CGRect? = nil) {
        actionsInRail = hasRail
        if let fold, fold.height > fold.width,
           fold.minX >= Self.minimumPane, size.width - fold.maxX >= Self.minimumPane {
            arrangement = .beside(columnWidth: fold.minX, fold: fold.width)
            panelColumns = Self.columns(across: fold.minX)
        } else if let fold, fold.width >= fold.height,
                  fold.minY >= Self.minimumPane, size.height - fold.maxY >= Self.minimumPane {
            arrangement = .acrossFold(top: fold.minY, fold: fold.height)
            panelColumns = Self.columns(across: size.width)
        } else if size.width > size.height {
            // As wide as a third of the window and what the board leaves
            // free, between 240 pt (three themes across) and 400.
            let board = size.height - 2 * Self.margin - (hasRail ? 0 : 54)
            let column = min(400, max(240, (size.width * 0.36).rounded(), size.width - board - 40))
            arrangement = .beside(columnWidth: column, fold: 0)
            panelColumns = Self.columns(across: column)
        } else {
            let board = min(size.width, Self.stackedMaximumWidth) - 2 * Self.margin
            arrangement = .stacked(size.height < board + Self.stackedChromeWithFullTray ? .short : .full)
            panelColumns = Self.columns(across: min(size.width, Self.stackedMaximumWidth))
        }
    }

    /// Tiles of about 70 pt inside the panel's padding: five across the
    /// iPad's column, four across the Duo's, three in a narrow one.
    static func columns(across width: CGFloat) -> Int {
        min(6, max(3, Int((width - 28) / 68)))
    }
}
