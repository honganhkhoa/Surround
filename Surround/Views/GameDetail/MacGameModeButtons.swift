#if targetEnvironment(macCatalyst)
import SwiftUI

extension MacGameModeLayout {
    // Native toolbar slots need their width before Catalyst hosts the view.
    // Use the same weight as the button style and measure once per launch.
    private static func measure(_ title: String) -> CGFloat {
        let font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        return (title as NSString).size(withAttributes: [.font: font]).width
    }

    private static let analysis = measure(String(localized: "Analysis"))
    private static let playback = measure(String(localized: "Playback"))
    private static let chat = measure(String(localized: "Chat"))

    init(windowWidth: CGFloat, conditional: Bool, flowingInk: Bool, hasNext: Bool, playback: Bool) {
        self.init(extraWidth: windowWidth - CatalystDesktopWindowMetrics.minimumWidth,
                  conditional: conditional, flowingInk: flowingInk, hasNext: hasNext,
                  analysisLabel: playback ? Self.playback : Self.analysis, chatLabel: Self.chat)
    }
}

/// One click visits the same turn as Control-Tab. Keep the separate
/// Activity button for challenges, the full list and other live games.
private struct MacNextTurnButton: View {
    @ObservedObject var game: Game
    let width: CGFloat
    let current: Int?
    @Environment(\.isEnabled) private var isEnabled
    @EnvironmentObject private var ogs: OGSService
    @EnvironmentObject private var nav: NavigationService

    /// A correspondence game can have weeks left. Show the same whole
    /// hours as Home, using the locale's shortest day and hour units.
    private func shortTime(_ facts: HomeGameFacts, full: String) -> String {
        guard game.resolvedSpeed?.isRealtime != true,
              let left = facts.chipTimeLeft(facts.bottomColor) else { return full }
        let seconds = GameControlClock(timeLeft: left).seconds
        guard seconds >= 86_400 else { return full }
        return Duration.seconds(seconds / 3600 * 3600)
            .formatted(.units(allowed: [.days, .hours], width: .narrow))
    }

    var body: some View {
        let facts = HomeGameFacts(game: game, user: ogs.user, isConnected: ogs.socketStatus == .connected)
        let name = facts.opponent?.username ?? game.gameName ?? String(localized: "Game")
        let time = facts.macClockText(facts.bottomColor, live: game.resolvedSpeed?.isRealtime == true)
        let clock = Text(verbatim: shortTime(facts, full: time))
            .font(.system(size: 12, weight: .semibold))
            .monospacedDigit()
        let avatar = Group {
            if let player = facts.opponent {
                MessageAvatar(user: player, size: 24)
            } else {
                Image(systemName: "person.circle.fill").frame(width: 24, height: 24)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Circle()
                .fill(facts.topColor == .black ? Color.black : .white)
                .overlay { Circle().strokeBorder(facts.topColor == .black ? .white : .black) }
                .frame(width: 11, height: 11)
                .offset(x: 2, y: 2)
        }
        Button {
            guard let id = game.ogsID, id == ogs.turnCycle(from: current).next else { return }
            nav.visitTurn(id, using: ogs)
        } label: {
            // Without a layout around the label, Catalyst turns the avatar's
            // initial into a menu that replaces the entire group of buttons.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    avatar
                    if width >= 176 {
                        Text(verbatim: name).truncationMode(.tail)
                    }
                    clock.layoutPriority(1)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: width >= 176 ? width : nil)
                // On a short button prefer the whole deadline over a
                // clipped time beside the avatar in a longer locale.
                if width > MacGameModeLayout.height {
                    clock.padding(.horizontal, 8).fixedSize()
                }
                avatar
            }
        }
        .buttonStyle(MacGameModeButtonStyle(width: width))
        .accessibilityLabel(Text("Next Game That Needs You"))
        .accessibilityValue(Text(verbatim: "\(name), \(time)"))
        .accessibilityIdentifier("game.mac.nextTurn")
        .help(isEnabled ? Text("\(Text("Next Game That Needs You")) (⌃Tab) · \(name), \(time)")
                         : Text("Clear or submit your move before switching games."))
    }
}

struct MacGameModeButtons: View {
    private typealias ID = SurroundUITestContract.AccessibilityID
    @ObservedObject var game: Game
    let layout: MacGameModeLayout
    let nextTurn: Game?
    let protectsStone: Bool
    let isAnalyzing: Bool
    let showsChat: Bool
    let setAnalyzing: (Bool) -> Void
    let setChatVisible: (Bool) -> Void
    let selectVariation: (ConditionalMoveBranch) -> Void
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: MacGameModeLayout.spacing) {
            if let nextTurn, layout.nextWidth > 0 {
                MacNextTurnButton(game: nextTurn, width: layout.nextWidth, current: game.ogsID)
                    .disabled(protectsStone)
                    .opacity(protectsStone ? 0.55 : 1)
            }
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

    private static let unreadColor = Color(red: 0.78, green: 0.1, blue: 0.15)

    private func unreadCount(_ unread: Int) -> some View {
        Text(verbatim: unread > 99 ? "99+" : unread.formatted())
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
    }

    private func panel(_ title: LocalizedStringKey, symbol: String, width: CGFloat, selected: Bool,
                       unread: Int = 0, shortcut: String, set: @escaping (Bool) -> Void) -> some View {
        Button { set(!selected) } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    if unread > 0 {
                        unreadCount(unread)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 18, minHeight: 18)
                            .background(Self.unreadColor, in: Capsule())
                    } else {
                        Image(systemName: symbol)
                    }
                    Text(title)
                }
                .padding(.horizontal, MacGameModeLayout.labelInset)
                .fixedSize()
                if unread == 0 {
                    Text(title).padding(.horizontal, MacGameModeLayout.labelInset).fixedSize()
                    Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                } else {
                    // A bubble keeps both the label and the count recognizable
                    // in the smallest 36 pt slot, without overhanging a clock.
                    Image(systemName: "message.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 26, height: 24)
                        .foregroundStyle(Self.unreadColor)
                        .overlay {
                            unreadCount(unread)
                                .minimumScaleFactor(0.88)
                                .frame(width: 22)
                                .offset(y: -1.5)
                        }
                }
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
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let strong = contrast == .increased || (reduceMotion && configuration.isPressed)
        let ink = selected ? Color.white : theme.foreground
        // Use the same opaque, contrast-tested color pairs as Home. The
        // artwork behind the title bar can be bright even in dark mode.
        return configuration.label
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .frame(width: width, height: MacGameModeLayout.height)
            .foregroundStyle(ink)
            .background(selected ? theme.prominentActionFill : theme.panel, in: Capsule())
            .overlay {
                Capsule().strokeBorder(ink.opacity(strong ? 1 : (selected ? 0.3 : 0.2)),
                                       lineWidth: strong ? 2 : 1)
            }
            .overlay(alignment: .bottom) {
                if selected && differentiate {
                    Capsule().fill(ink).frame(width: 14, height: 2).padding(.bottom, 5)
                }
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .hoverEffect(.highlight)
    }
}
#endif
