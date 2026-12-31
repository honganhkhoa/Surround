//
//  MacGameLayout.swift
//  Surround
//

#if targetEnvironment(macCatalyst)
import SwiftUI

/// The menu and popover use the same binding as the toolbar. Only a visible
/// game publishes it, so a hidden tab or a Settings window has no target.
struct MacGameLayoutTarget {
    let board: ObjectIdentifier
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
            .environment(\.panelLayoutTarget, published)
            .onChange(of: selection, initial: true) { _, _ in published = target }
            .onDisappear { published = nil }
    }
}

// MARK: - Moving a panel by its heading

private extension EnvironmentValues {
    @Entry var panelLayoutTarget: MacGameLayoutTarget?
    @Entry var panelArea: MacGamePanelArea?
}

private extension MacGamePanels.Place {
    var moveTitle: LocalizedStringKey {
        switch self {
        case .left: "Move to the left"
        case .right: "Move to the right"
        case .bottom: "Move to the bottom"
        case .hidden: "Hidden"
        }
    }
}

/// Keep the gesture local to this game. A panel is neither a URL nor a
/// transferable object, and a drag across windows must not open a game.
private struct PanelPreview: Equatable {
    let game: ObjectIdentifier
    let move: MacGamePanelMove
    var destination: MacGamePanels.Place?
}

private struct PanelPreviewKey: PreferenceKey {
    static var defaultValue: PanelPreview? { nil }

    static func reduce(value: inout PanelPreview?, nextValue: () -> PanelPreview?) {
        if let next = nextValue() { value = next }
    }
}

private enum PanelCoordinates { case game }

struct MacGamePanelArea: ViewModifier {
    let game: ObjectIdentifier
    let size: CGSize

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: PanelCoordinates.game)
            .environment(\.panelArea, self)
            .overlayPreferenceValue(PanelPreviewKey.self) { preview in
                if let preview, preview.game == game, preview.move.size == size {
                    ZStack {
                        ForEach(preview.move.destinations, id: \.self) { place in
                            target(place, in: preview.move.region(for: place), selected: preview.destination == place)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .environment(\.layoutDirection, .leftToRight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }

    private func target(_ place: MacGamePanels.Place, in rect: CGRect, selected: Bool) -> some View {
        let tint = SurroundTheme.standard.prominentActionFill
        let shape = RoundedRectangle(cornerRadius: 12)
        return shape
            .fill(tint.opacity(selected ? 0.23 : 0.05))
            .overlay {
                shape.strokeBorder(.white.opacity(0.85), lineWidth: 4)
                shape.strokeBorder(tint, style: StrokeStyle(lineWidth: 2, dash: selected ? [] : [6, 4]))
                Text(place.moveTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(selected ? tint : Color(uiColor: .systemBackground), in: Capsule())
                    .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                    .padding(8)
            }
            .padding(8)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }
}

struct MacGamePanelHandle: ViewModifier {
    let panel: MacGamePanelMove.Panel
    @Environment(\.surroundTheme) private var theme
    @Environment(\.panelArea) private var area
    @Environment(\.panelLayoutTarget) private var target
    @Environment(\.scenePhase) private var phase
    @GestureState private var dragging = false
    @State private var preview: PanelPreview?
    @State private var hovered = false

    private var move: MacGamePanelMove? {
        guard let area, let target else { return nil }
        return MacGamePanelMove(panel: panel, source: target.panels.wrappedValue, size: area.size)
    }

    private func apply(_ move: MacGamePanelMove, to place: MacGamePanels.Place) {
        guard let target, phase == .active,
              let panels = move.moving(to: place, in: target.panels.wrappedValue) else { return }
        target.panels.wrappedValue = panels
    }

    private var positions: some View {
        ForEach(move?.destinations ?? [], id: \.self) { place in
            Button(place.moveTitle) {
                if let move { apply(move, to: place) }
            }
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(PanelCoordinates.game))
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                guard let area, let move, phase == .active else { return }
                var next = preview ?? PanelPreview(game: area.game, move: move)
                next.destination = next.move.destination(at: value.location)
                if next != preview { preview = next }
            }
            .onEnded { value in
                defer { preview = nil }
                guard let preview, area?.game == preview.game, move == preview.move,
                      let destination = preview.move.destination(at: value.location) else { return }
                apply(preview.move, to: destination)
            }
    }

    func body(content: Content) -> some View {
        content
            .padding(.trailing, 24)
            .overlay(alignment: .trailing) {
                Image(systemName: "circle.grid.3x3.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(hovered || dragging ? theme.foreground : theme.detailSecondaryForeground)
                    .padding(.trailing, 12)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // Catalyst otherwise exposes the grip and title as duplicate drag targets.
            .accessibilityElement(children: .combine)
            .contentShape(Rectangle())
            .help("Drag to move this panel.")
            .onHover { hovered = $0 }
            .gesture(drag)
            .onChange(of: dragging) { _, active in if !active { preview = nil } }
            .preference(key: PanelPreviewKey.self, value: dragging && phase == .active ? preview : nil)
            .contextMenu { positions }
            .accessibilityActions { positions }
            .accessibilityIdentifier(panel == .chat ? "game.panel.chat" : "game.panel.analysis")
    }
}

struct MacGameLayoutCommands: Commands {
    @FocusedValue(\.macGameLayout) private var target
    @FocusedValue(\.windowNavigation) private var scene
    @FocusedValue(\.gameCommands) private var game

    // A layout binding can outlive the board's command focus while a
    // sheet or confirmation covers it. Recheck before each write too.
    private var available: MacGameLayoutTarget? {
        guard let scene, let game, let target, !game.selection.zen,
              game.target.nav === scene.nav, scene.state.accountID == game.selection.account,
              game.selection.game == target.board else { return nil }
        return target
    }

    private func change(_ action: (MacGameLayoutTarget) -> Void) {
        guard let scene, let game, let available,
              game.target.accepts(game.selection, in: scene, needsBoardFocus: false) else { return }
        action(available)
    }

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
                change { $0.panels.wrappedValue.swap() }
            }
            .disabled(available?.panels.wrappedValue.canSwap != true)
            Toggle(bottomTitle, isOn: Binding(
                get: { target?.bottom.wrappedValue ?? false },
                set: { value in change { $0.bottom.wrappedValue = value } }
            ))
            .disabled(available == nil)
            Button("Reset Game Layout") { change { $0.reset() } }
                .disabled(available == nil)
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
                    .systemSecondaryText()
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
