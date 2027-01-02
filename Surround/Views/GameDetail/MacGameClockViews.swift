#if targetEnvironment(macCatalyst)
import SwiftUI

/// Keep the native toolbar slot stable across turns. The cards share their
/// disconnect snapshot, score, undo menu and details with the stacked clocks.
struct MacGameToolbarClocks: View {
    // A wider item can collapse into an overflow icon at the 900 pt minimum.
    static let width: CGFloat = 370
    static let height: CGFloat = 36

    @ObservedObject var game: Game
    let topLeftPlayerColor: StoneColor
    let blocksGameActions: Bool
    let connection: GameDetailClockConnection
    var alwaysConnected = false
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GameDetailClockPair(game: game, topLeftPlayerColor: topLeftPlayerColor,
                            style: .inline, isInToolbar: true,
                            blocksGameActions: blocksGameActions, connection: connection,
                            alwaysConnected: alwaysConnected)
            .frame(width: Self.width, height: Self.height, alignment: .leading)
            .environment(\.boardAppearance, theme.board(for: theme.colorScheme ?? colorScheme))
            .environment(\.colorScheme, theme.colorScheme ?? colorScheme)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("game.mac.toolbarClocks")
    }
}
#endif
