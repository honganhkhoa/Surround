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
        guard let showing, showing != saved.pickerTheme else { return saved }
        return showing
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
