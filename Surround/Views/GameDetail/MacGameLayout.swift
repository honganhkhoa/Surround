//
//  MacGameLayout.swift
//  Surround
//

#if targetEnvironment(macCatalyst)
import SwiftUI

/// The menu and popover use the same binding as the toolbar. Only a visible
/// game publishes it, so a hidden tab or a Settings window has no target.
struct MacGameLayoutTarget {
    let panels: Binding<MacGamePanels>
    let playback: Bool

    func reset() {
        panels.wrappedValue = MacGamePanels(chat: true, analysis: false)
    }

    var bottom: Binding<Bool> {
        Binding(
            get: { panels.wrappedValue.analysisPlace == .bottom },
            set: { show in
                var updated = panels.wrappedValue
                updated.analysisPlace = show ? .bottom : (updated.arrangement.chatOnLeft ? .right : .left)
                panels.wrappedValue = updated
            }
        )
    }
}

extension FocusedValues {
    @Entry var macGameLayout: MacGameLayoutTarget?
}

/// A freshly constructed Binding has a different identity on each SwiftUI
/// pass. Publishing it can invalidate the window that just built the menu
/// and loop while a game is being pushed. Keep the same binding until the
/// game, one of its menu values or its eligibility changes.
struct MacGameLayoutFocus: ViewModifier {
    let game: Game
    let target: MacGameLayoutTarget?
    @State private var published: MacGameLayoutTarget?

    private struct Selection: Equatable {
        let game: ObjectIdentifier
        let panels: MacGamePanels
        let playback: Bool
    }

    func body(content: Content) -> some View {
        let selection = target.map {
            Selection(game: ObjectIdentifier(game), panels: $0.panels.wrappedValue, playback: $0.playback)
        }
        return content
            .focusedSceneValue(\.macGameLayout, published)
            .onChange(of: selection, initial: true) { _, _ in published = target }
            .onDisappear { published = nil }
    }
}

struct MacGameLayoutCommands: Commands {
    @FocusedValue(\.macGameLayout) private var target

    private var swapTitle: String {
        target?.playback == true ? String(localized: "Swap Chat and Playback")
                                 : String(localized: "Swap Chat and Analysis")
    }

    private var bottomTitle: String {
        target?.playback == true ? String(localized: "Playback Along the Bottom")
                                 : String(localized: "Analysis Along the Bottom")
    }

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Divider()
            Button(swapTitle) {
                target?.panels.wrappedValue.swap()
            }
            .disabled(target?.panels.wrappedValue.canSwap != true)
            Toggle(bottomTitle, isOn: target?.bottom ?? .constant(false))
                .disabled(target == nil)
            Button("Reset Game Layout") { target?.reset() }
                .disabled(target == nil)
        }
    }
}

struct MacGameLayoutPopover: View {
    let target: MacGameLayoutTarget

    // The unrelated "Left" status means that a player left a game.
    private static let leftTitle = String(localized: "game.layout.left", defaultValue: "Left",
                                          comment: "Place the panel to the left of the board.")
    private static let pickerWidth = MacSegmentedWidths.fitting(312, [
        leftTitle, String(localized: "Right"), String(localized: "Bottom"), String(localized: "Hidden")
    ])

    private var analysisTitle: LocalizedStringKey {
        target.playback ? "Playback" : "Analysis"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Game Layout")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            preview
            picker("Chat", selection: target.panels.chatPlace, allowsBottom: false)
                .accessibilityIdentifier("game.layout.chat")
            picker(analysisTitle, selection: target.panels.analysisPlace, allowsBottom: true)
                .accessibilityIdentifier("game.layout.analysis")
            Divider()
            HStack(spacing: 16) {
                Text("Panel positions apply to all games.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Reset") { target.reset() }
                    .accessibilityIdentifier("game.layout.reset")
            }
        }
        .padding(16)
        .frame(width: Self.pickerWidth + 32)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func picker(_ title: LocalizedStringKey, selection: Binding<MacGamePanels.Place>,
                        allowsBottom: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).fontWeight(.medium)
            Picker(title, selection: selection) {
                Text(Self.leftTitle).tag(MacGamePanels.Place.left)
                Text("Right").tag(MacGamePanels.Place.right)
                if allowsBottom {
                    Text("Bottom").tag(MacGamePanels.Place.bottom)
                }
                Text("Hidden").tag(MacGamePanels.Place.hidden)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
        }
    }

    private var preview: some View {
        HStack(spacing: 6) {
            slot(.left)
            VStack(spacing: 6) {
                Canvas { context, size in
                    let step = size.width / 9
                    let first = step / 2, last = size.width - first
                    var path = Path()
                    for index in 0..<9 {
                        let offset = first + CGFloat(index) * step
                        path.move(to: CGPoint(x: first, y: offset))
                        path.addLine(to: CGPoint(x: last, y: offset))
                        path.move(to: CGPoint(x: offset, y: first))
                        path.addLine(to: CGPoint(x: offset, y: last))
                    }
                    context.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 0.75)
                }
                .frame(width: 108, height: 108)
                .background(Color(red: 0.91, green: 0.73, blue: 0.44), in: RoundedRectangle(cornerRadius: 5))
                slot(.bottom).frame(height: 24)
            }
            .frame(width: 140)
            slot(.right)
        }
        .frame(height: 138)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    private func slot(_ place: MacGamePanels.Place) -> some View {
        let panels = target.panels.wrappedValue
        let occupied = panels.chatPlace == place || panels.analysisPlace == place
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return shape.fill(occupied ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.05))
            .overlay {
                shape.strokeBorder(occupied ? Color.accentColor : Color.secondary.opacity(0.3))
            }
            .overlay {
                if occupied {
                    Text(panels.chatPlace == place ? "Chat" : analysisTitle)
                        .font(.caption.weight(.medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 4)
                }
            }
    }
}
#endif
