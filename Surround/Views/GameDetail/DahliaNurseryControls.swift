import SwiftUI
import CoreImage

enum DahliaNurseryControlRole: Equatable {
    case clock, identity
}

/// Pressed flowers stay inside the existing clock and player surfaces.
struct DahliaNurseryControlSurface: View {
    let color: StoneColor
    let cornerRadius: CGFloat
    var compact = false
    var running = false
    var isWarning = false
    var role: DahliaNurseryControlRole = .clock
    var reliefOnLeadingEdge = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        DahliaNurseryControlMaterial(color: color, cornerRadius: cornerRadius, compact: compact,
                                    scheme: scheme, reduceTransparency: reduceTransparency,
                                    contrast: contrast, running: running, isWarning: isWarning,
                                    role: role, reliefOnLeadingEdge: reliefOnLeadingEdge)
    }
}

/// Explicit accessibility inputs exercise the actual rendered material in tests.
struct DahliaNurseryControlMaterial: View {
    let color: StoneColor
    let cornerRadius: CGFloat
    var compact = false
    let scheme: ColorScheme
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast
    var running = false
    var isWarning = false
    var role: DahliaNurseryControlRole = .clock
    var reliefOnLeadingEdge = false

    private static let soil = UIImage(named: "DahliaNurserySoil", in: DahliaNursery.bundle,
                                      compatibleWith: nil).map { Image(uiImage: $0) }
    // Grade once, retaining the generated folds and alpha. Clock updates only
    // reuse these images; no processing occurs while the card is rendering.
    private static let reliefs: (black: Image, whiteLight: Image, whiteDark: Image)? = {
        guard let black = UIImage(named: "DahliaNurseryControlReliefBlack", in: DahliaNursery.bundle,
                                  compatibleWith: nil)?.cgImage,
              let white = UIImage(named: "DahliaNurseryControlReliefWhite", in: DahliaNursery.bundle,
                                  compatibleWith: nil)?.cgImage,
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let context = CIContext(options: [.workingColorSpace: sRGB, .outputColorSpace: sRGB])
        func grade(_ source: CGImage, inputRange: ClosedRange<CGFloat>, low: UInt32, high: UInt32) -> Image? {
            let input = CIImage(cgImage: source, options: [.colorSpace: sRGB])
            let gain = 1 / (inputRange.upperBound - inputRange.lowerBound)
            let intensity = CIVector(x: 0.2126 * gain, y: 0.7152 * gain, z: 0.0722 * gain, w: 0)
            let offset = -inputRange.lowerBound * gain
            let relief = input.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": intensity, "inputGVector": intensity, "inputBVector": intensity,
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: offset, y: offset, z: offset, w: 0)
            ]).applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
            ])
            func channel(_ value: UInt32, shift: UInt32) -> CGFloat { CGFloat((value >> shift) & 255) / 255 }
            func vector(_ shift: UInt32) -> CIVector {
                CIVector(x: channel(high, shift: shift) - channel(low, shift: shift), y: 0, z: 0, w: 0)
            }
            let tinted = relief.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": vector(16), "inputGVector": vector(8), "inputBVector": vector(0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: channel(low, shift: 16), y: channel(low, shift: 8),
                                            z: channel(low, shift: 0), w: 0)
            ])
            guard let output = context.createCGImage(tinted, from: input.extent, format: .RGBA8,
                                                     colorSpace: sRGB) else { return nil }
            return Image(uiImage: UIImage(cgImage: output))
        }
        // Bound the face pigments using the limiting existing foregrounds:
        // Black warning needs L <= .0887; Light White supporter needs L >= .588;
        // Dark White warning needs L >= .4568. Native tests check the complete
        // composed face. Normal blending preserves fold contrast within these
        // bands, rather than flattening it against the backdrop with softLight.
        // Use the measured opaque petal distribution, not isolated extremes:
        // White P5...P99 is .653... .914; Black P2...P99 is .167... .523.
        // Expanding these folds preserves relief within the same pigment bounds.
        guard let blackGrade = grade(black, inputRange: 0.18...0.50, low: 0x25221F, high: 0x57524C),
              let whiteLight = grade(white, inputRange: 0.65...0.92, low: 0xD5C9B4, high: 0xFAF3E5),
              let whiteDark = grade(white, inputRange: 0.65...0.92, low: 0xC4B79F, high: 0xEAE0CD)
        else { return nil }
        return (blackGrade, whiteLight, whiteDark)
    }()

    private var plain: Bool { reduceTransparency || contrast == .increased }

    var body: some View {
        let theme = SurroundTheme.dahliaNursery
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let ink = theme.clockForeground(color, scheme: scheme)
        GeometryReader { geometry in
            ZStack {
                shape.fill(theme.clockSolidSurface(color))
                if !plain {
                    if let soil = Self.soil {
                        soil.resizable(resizingMode: .stretch)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .opacity(color == .black ? 0.07 : 0.08)
                    }
                    // Broad, low-contrast light keeps the center matte; the
                    // material stays opaque beneath every label and badge.
                    shape.fill(LinearGradient(stops: [
                        .init(color: .white.opacity(color == .black ? 0.045 : 0.08), location: 0),
                        .init(color: .clear, location: 0.42),
                        .init(color: .black.opacity(color == .black ? 0.10 : 0.035), location: 1)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing))
                    relief(in: geometry.size)
                    // The fine inward edge leaves the current clock and chip
                    // footprints intact, including compact column layouts.
                    shape.strokeBorder(LinearGradient(
                        colors: [.white.opacity(color == .black ? 0.20 : 0.58),
                                 Color(themeHex: 0xBDA07A).opacity(0.22),
                                 Color(themeHex: 0x30251D).opacity(0.30)],
                        startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: compact ? 0.65 : 1)
                } else {
                    shape.strokeBorder(ink.opacity(0.6), lineWidth: contrast == .increased ? 2 : 1)
                }
                if running {
                    let rim = contrast == .increased ? ink
                        : isWarning ? theme.clockSuddenDeathAccent(color, scheme: scheme)
                        : color == .black ? Color(themeHex: 0xC7D398) : Color(themeHex: 0x637144)
                    shape.strokeBorder(rim, lineWidth: contrast == .increased ? 2 : 1)
                }
            }
            .clipShape(shape)
            .background {
                if !plain {
                    // Only the opaque card silhouette casts this tight
                    // contact shade; content and layout remain untouched.
                    shape.fill(Color(themeHex: 0x30251D))
                        .shadow(color: Color(themeHex: 0x30251D).opacity(scheme == .dark ? 0.22 : 0.18),
                                radius: compact ? 0.6 : 1.1, y: compact ? 0.5 : 0.9)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func relief(in size: CGSize) -> some View {
        if let grades = Self.reliefs {
            let artwork = color == .black ? grades.black : scheme == .dark ? grades.whiteDark : grades.whiteLight
            // One broad crop, never a repeated pattern or a stretched flower.
            // The tighter small-card crop keeps individual petals recognizable.
            let short = size.height < 55
            let diameter = min(size.width * 0.96,
                               size.height * (short ? 1.7 : role == .identity ? 1.85 : compact ? 1.52 : 1.72))
            let centerX = size.width * (reliefOnLeadingEdge ? 0.04 : 0.96)
            let centerY = size.height * (short ? 0.5 : color == .black ? 0.9 : role == .identity ? 0.12 : 0.32)
            ZStack {
                artwork.resizable().interpolation(.high)
                    .scaledToFit()
                    .frame(width: diameter, height: diameter)
                    .position(x: centerX, y: centerY)
            }
            .frame(width: size.width, height: size.height)
            // Mirrored names and clocks move the crop, not its authored light.
            // No corner is assumed empty: the whole material remains readable,
            // while the central and opposite text fields get a quieter relief.
            .mask(LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: 0.33),
                .init(color: .white.opacity(0.22), location: 0.55),
                .init(color: .white.opacity(0.82), location: 0.78),
                .init(color: .white, location: 1)
            ], startPoint: reliefOnLeadingEdge ? .trailing : .leading,
               endPoint: reliefOnLeadingEdge ? .leading : .trailing))
            .opacity(color == .black ? 0.85 : 0.88)
        }
    }
}
