#if targetEnvironment(macCatalyst)
import SwiftUI

/// Leave the clocks and utilities in the title bar at the 900 pt minimum.
/// Each optional icon occupies one more place beside the two panel buttons.
struct MacGameModeLayout {
    static let height: CGFloat = 36
    static let spacing: CGFloat = 8
    let conditional: Bool
    let analysisWidth: CGFloat
    let chatWidth: CGFloat

    init(windowWidth: CGFloat, conditional: Bool, flowingInk: Bool) {
        self.conditional = conditional
        let step = Self.height + Self.spacing
        let extra = windowWidth - CatalystDesktopWindowMetrics.minimumWidth
        let needed = step + (conditional ? step : 0) + (flowingInk ? step : 0)
        // When both panels open, the window may be growing from 900
        // to 962 pt as Catalyst measures the toolbar. Keep the shorter
        // text buttons through that transition to avoid a second row.
        if extra >= needed + 32 {
            (analysisWidth, chatWidth) = (96, 76)
        } else if extra + step >= needed {
            (analysisWidth, chatWidth) = (74, 54)
        } else {
            (analysisWidth, chatWidth) = (Self.height, Self.height)
        }
    }

    var width: CGFloat {
        analysisWidth + chatWidth + Self.spacing + (conditional ? Self.height + Self.spacing : 0)
    }
}

struct MacGameModeButtons: View {
    private typealias ID = SurroundUITestContract.AccessibilityID
    @ObservedObject var game: Game
    let layout: MacGameModeLayout
    let isAnalyzing: Bool
    let showsChat: Bool
    let setAnalyzing: (Bool) -> Void
    let setChatVisible: (Bool) -> Void
    let selectVariation: (ConditionalMoveBranch) -> Void
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: MacGameModeLayout.spacing) {
            if layout.conditional {
                ConditionalMovesButton(game: game, context: .gameDetail, usesToolbarStyle: true,
                                       onSelect: selectVariation)
            }
            panel(game.analysisAvailable ? "Analysis" : "Playback",
                  symbol: game.analysisAvailable ? "arrow.triangle.branch" : "arrow.left.and.right",
                  width: layout.analysisWidth, selected: isAnalyzing, shortcut: "⌥⌘A", set: setAnalyzing)
                .accessibilityIdentifier(ID.gameAnalyzeToggle)
            panel("Chat", symbol: "message", width: layout.chatWidth, selected: showsChat,
                  unread: showsChat ? 0 : game.chatUnreadCount, shortcut: "⌥⌘C", set: setChatVisible)
                .accessibilityIdentifier(ID.gameDisplayModePicker + ".chat")
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("game.mac.modes")
        .environment(\.boardAppearance, theme.board(for: theme.colorScheme ?? colorScheme))
        .environment(\.colorScheme, theme.colorScheme ?? colorScheme)
    }

    private func panel(_ title: LocalizedStringKey, symbol: String, width: CGFloat, selected: Bool,
                       unread: Int = 0, shortcut: String, set: @escaping (Bool) -> Void) -> some View {
        Button { set(!selected) } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    if unread > 0 {
                        Text(verbatim: unread > 99 ? "99+" : unread.formatted())
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 17, minHeight: 17)
                            .background(Color(red: 0.78, green: 0.1, blue: 0.15), in: Capsule())
                    } else {
                        Image(systemName: symbol)
                    }
                    Text(title)
                }
                .padding(.horizontal, 8)
                .fixedSize()
                if unread == 0 { Text(title).padding(.horizontal, 8).fixedSize() }
                Image(systemName: unread > 0 ? "message.badge" : symbol)
                    .font(.system(size: 15, weight: .medium))
            }
        }
        .buttonStyle(MacGameModeButtonStyle(width: width, selected: selected))
        .accessibilityLabel(unread > 0 ? Text("Chat, unread messages") : Text(title))
        .accessibilityValue(unread > 0 ? Text(verbatim: unread.formatted()) : Text(""))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(Text("\(Text(title)) (\(shortcut))"))
    }
}

struct MacGameModeButtonStyle: ButtonStyle {
    let width: CGFloat
    var selected = false
    @Environment(\.surroundTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        // Use the same opaque, contrast-tested color pairs as Home. The
        // artwork behind the title bar can be bright even in dark mode.
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .frame(width: width, height: MacGameModeLayout.height)
            .foregroundStyle(selected ? Color.white : theme.foreground)
            .background(selected ? theme.homeActionFill : theme.panel, in: Capsule())
            .overlay {
                Capsule().strokeBorder(selected ? .white.opacity(0.3) : .primary.opacity(0.2), lineWidth: 1)
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .hoverEffect(.highlight)
    }
}
#endif
