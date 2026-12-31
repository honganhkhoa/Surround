//
//  FloatingControlSurface.swift
//  Surround
//

import SwiftUI

/// Buttons with no system-provided background in the Mac toolbar, Zen
/// mode and the demo. Keep both the face and its border inside the same
/// hit area when the user asks for solid controls.
struct FloatingControlSurface<Surface: InsettableShape>: ViewModifier {
    let shape: Surface
    var theme: SurroundTheme = .standard

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content
                .foregroundStyle(theme.foreground)
                .background(theme.panel, in: shape)
                .overlay {
                    shape.strokeBorder(theme.foreground, lineWidth: contrast == .increased ? 2 : 1)
                        .allowsHitTesting(false)
                }
                .environment(\.colorScheme, theme.colorScheme ?? colorScheme)
        } else {
            let lit = content.background { KoiPondSheen(shape: shape) }
            if #available(iOS 26.0, macCatalyst 26.0, *) {
                lit.glassEffect(reduceMotion ? .regular : .regular.interactive(), in: shape)
            } else {
                lit.background(.regularMaterial, in: shape)
            }
        }
    }
}

/// Opening a game and recovering a score can put an entire line of text
/// over stones or scene art. The notice uses system labels and colours.
struct GameNoticeSurface: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        content.background {
            if reduceTransparency || contrast == .increased {
                shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .overlay { shape.strokeBorder(.primary, lineWidth: contrast == .increased ? 2 : 1) }
            } else {
                shape.fill(.regularMaterial)
            }
        }
    }
}
