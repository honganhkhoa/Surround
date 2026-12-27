//
//  MacHomeToolbar.swift
//  Surround
//

#if targetEnvironment(macCatalyst)
import SwiftUI

/// Pass a single view through Catalyst's toolbar conversion. Otherwise
/// it extracts just the first button and makes that the entire menu.
/// A toolbar item moves between UIKit windows when a full-screen demo
/// closes. Use a content view without a parent view controller so UIKit
/// can reattach the item to the main window.
struct MacToolbarControls<Content: View>: UIViewRepresentable {
    @ViewBuilder let content: () -> Content

    private var configuration: some UIContentConfiguration {
        UIHostingConfiguration { content() }.margins(.all, 0)
    }

    func makeUIView(context: Context) -> UIView {
        configuration.makeContentView()
    }

    func updateUIView(_ view: UIView, context: Context) {
        (view as? UIContentView)?.configuration = configuration
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        uiView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }
}

/// A translucent shadow still lets mountain ridges cross small subtitle
/// text. Use the theme's panel and ink only where the title sits on art.
struct MacToolbarHeading: ViewModifier {
    let theme: SurroundTheme
    let height: CGFloat

    func body(content: Content) -> some View {
        if theme.showsSceneArt {
            content
                .foregroundStyle(theme.foreground)
                .padding(.horizontal, 9)
                .frame(height: height)
                .background(theme.panel, in: RoundedRectangle(cornerRadius: 10))
                .environment(\.colorScheme, theme.colorScheme ?? colorScheme)
        } else {
            content
        }
    }

    @Environment(\.colorScheme) private var colorScheme
}

/// The two halves of New Game use Home's normal composer and saved game
/// settings menu. Both stay available while the boards scroll underneath.
struct MacHomeToolbar<PreferredSettings: View>: ToolbarContent {
    let moveCount: Int
    let theme: SurroundTheme
    @Binding var displayMode: GameCell.CellDisplayMode
    let newsCount: Int
    let showThemes: () -> Void
    let newGame: () -> Void
    @ViewBuilder let preferredSettings: () -> PreferredSettings

    // Changing the slot from a geometry callback while Catalyst is
    // installing it can leave the title bar empty until the next push.
    private var actionWidth: CGFloat {
        let font = UIFont.systemFont(ofSize: 13, weight: .medium)
        func width(_ title: String, font: UIFont) -> CGFloat {
            ceil((title as NSString).size(withAttributes: [.font: font]).width)
        }
        let titles = width(String(localized: "Themes"), font: font)
            + width(String(localized: "New Game"), font: font)
        let badge = newsCount == 0 ? 0 : 6 + max(18, width(newsCount.formatted(),
                                                         font: .systemFont(ofSize: 11, weight: .bold)) + 8)
        // Two icons and their gaps, button padding, menu and separator,
        // inter-button space and 8 pt in addition to the native item gap.
        return titles + badge + (2 * (20 + 6) + 20 + 24 + 31 + 8 + 8)
    }

    var body: some ToolbarContent {
        // Reserve the slots even while the native window is resizing.
        // With intrinsic sizing alone Catalyst can collapse the items to
        // zero on launch. The hosted content still sizes itself within each
        // slot, including when the news badge disappears.
        ToolbarItem(placement: .topBarLeading) {
            MacToolbarControls {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Home").font(.system(size: 15, weight: .semibold))
                    Text("\(moveCount) games on your move")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.showsSceneArt ? theme.detailSecondaryForeground : SurroundTheme.macSecondaryLabel)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .modifier(MacToolbarHeading(theme: theme, height: 34))
                .padding(.leading, theme.showsSceneArt ? 6 : 15)
                .frame(width: 172, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            .frame(width: 172, height: 34, alignment: .leading)
        }
        .sharedBackgroundVisibility(.hidden)
        // Catalyst can borrow a neighbouring button's title for every
        // hover in one hosted item. Keep the picker in its own item.
        ToolbarItem(placement: .topBarTrailing) {
            MacToolbarControls {
                Picker("Games on Home", selection: $displayMode) {
                    Label("Boards", systemImage: "square.grid.2x2")
                        .tag(GameCell.CellDisplayMode.full)
                    Label("List", systemImage: "list.bullet")
                        .tag(GameCell.CellDisplayMode.compact)
                }
                .labelStyle(.iconOnly)
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.homeDisplayMode)
            }
            .frame(width: 68, height: 34)
            .help("Games on Home")
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .topBarTrailing) {
            MacToolbarControls {
                MacHomeActions(count: newsCount, showThemes: showThemes, newGame: newGame,
                               preferredSettings: preferredSettings)
                    .environment(\.surroundTheme, theme)
            }
            .frame(width: actionWidth, height: 34, alignment: .trailing)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

private struct MacHomeActions<PreferredSettings: View>: View {
    private typealias ID = SurroundUITestContract.AccessibilityID
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    let count: Int
    let showThemes: () -> Void
    let newGame: () -> Void
    @ViewBuilder let preferredSettings: () -> PreferredSettings

    var body: some View {
        HStack(spacing: 8) {
            themes
            splitButton
        }
        .font(.system(size: 13, weight: .medium))
        .fixedSize()
    }

    private var themes: some View {
        Button(action: showThemes) {
            HStack(spacing: 6) {
                Image(systemName: "paintpalette")
                Text("Themes")
                if count > 0 {
                    Text(verbatim: count.formatted())
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(theme.prominentActionFill, in: Capsule())
                        .accessibilityIdentifier(ID.themeNewCount)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(MacThemesSurface())
        .help("Themes")
        .accessibilityLabel("Themes")
        .accessibilityValue(count > 0 ? Text("\(count) new") : Text(""))
        .accessibilityIdentifier(ID.homeThemes)
    }

    private var splitButton: some View {
        HStack(spacing: 0) {
            Button(action: newGame) {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                    Text("New Game")
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("New Game")
            .help("New Game (⌘N)")
            .accessibilityIdentifier(ID.homeNewGame)

            Rectangle().fill(.white.opacity(contrast == .increased ? 1 : 0.25)).frame(width: 1, height: 24)
            Menu(content: preferredSettings) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 30, height: 32)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .accessibilityLabel("Preferred Settings")
            .accessibilityIdentifier(ID.homePreferredSettings)
            .help("Preferred Settings")
        }
        .buttonStyle(.plain)
        .modifier(HomeActionSurface())
    }
}

private struct MacThemesSurface: ViewModifier {
    @Environment(\.surroundTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content
                .foregroundStyle(theme.foreground)
                .background(theme.panel, in: Capsule())
                .overlay { Capsule().strokeBorder(theme.foreground, lineWidth: contrast == .increased ? 2 : 1) }
        } else {
            content.glassEffect(reduceMotion ? .regular : .regular.interactive())
        }
    }
}
#endif
