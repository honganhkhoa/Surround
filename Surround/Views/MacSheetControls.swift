//
//  MacSheetControls.swift
//  Surround
//

import SwiftUI

/// Catalyst exposes a native Stepper as two unnamed buttons. Keep the
/// visible control and give VoiceOver one adjustable field. Its spoken
/// value can be a rank, a duration, or a board size instead of an index.
struct GameSettingStepper<Value: Strideable, Label: View>: View {
    private let value: Binding<Value>
    private let range: ClosedRange<Value>
    private let step: Value.Stride
    private let label: Label
    #if targetEnvironment(macCatalyst)
    @Environment(\.isEnabled) private var isEnabled
    private let name: Text
    private let reading: Text
    private let alignValue: Bool
    #endif

    init(_ name: Text, value: Binding<Value>, in range: ClosedRange<Value>, step: Value.Stride = 1,
         reading: @autoclosure () -> Text, alignValue: Bool = false, @ViewBuilder label: () -> Label) {
        self.value = value
        self.range = range
        self.step = step
        self.label = label()
        #if targetEnvironment(macCatalyst)
        self.name = name
        self.reading = reading()
        self.alignValue = alignValue
        #endif
    }

    private var stepper: some View {
        Stepper(value: value, in: range, step: step) { label }
    }

    @ViewBuilder
    private var control: some View {
        #if targetEnvironment(macCatalyst)
        if alignValue {
            HStack(spacing: 8) {
                name
                Spacer(minLength: 12)
                reading.monospacedDigit()
                stepper.labelsHidden().fixedSize()
            }
            .frame(maxWidth: .infinity, minHeight: 26)
        } else {
            stepper
        }
        #else
        stepper
        #endif
    }

    var body: some View {
        control
            #if targetEnvironment(macCatalyst)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityValue(reading)
            .accessibilityAdjustableAction(adjust)
            #endif
    }

    #if targetEnvironment(macCatalyst)
    private func adjust(_ direction: AccessibilityAdjustmentDirection) {
        guard isEnabled else { return }
        let current = value.wrappedValue
        let next: Value
        switch direction {
        case .increment:
            guard current < range.upperBound else { return }
            next = current.advanced(by: step)
        case .decrement:
            guard current > range.lowerBound else { return }
            next = current.advanced(by: -step)
        @unknown default: return
        }
        value.wrappedValue = min(range.upperBound, max(range.lowerBound, next))
    }
    #endif
}

/// The advanced rules and clocks share one selection pattern. Keep the
/// mobile list edge to edge and group the options inside a Mac sheet.
struct GameSettingOptions<Rows: View>: View {
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        #if targetEnvironment(macCatalyst)
        MacFormGroup { rows() }
            .frame(maxWidth: 580)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        #else
        VStack(alignment: .leading, spacing: 0) { rows() }
        #endif
    }
}

struct GameSettingChoice<Details: View>: View {
    let title: String
    let selected: Bool
    let choose: () -> Void
    @ViewBuilder let details: () -> Details

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 8) {
                #if targetEnvironment(macCatalyst)
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .fontWeight(selected ? .semibold : .regular)
                Spacer(minLength: 0)
                #else
                Text(verbatim: title).font(.headline)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                #endif
            }
            #if targetEnvironment(macCatalyst)
            .macFormRow()
            #else
            .padding(.horizontal)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            #endif
            .contentShape(Rectangle())
        }
        #if targetEnvironment(macCatalyst)
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(selected ? .isSelected : [])

        if selected {
            details()
                #if targetEnvironment(macCatalyst)
                .padding(.leading, 36)
                .padding(.trailing, 14)
                .padding(.bottom, 12)
                #else
                .padding(.horizontal)
                .padding(.bottom)
                #endif
        }
    }
}

#if targetEnvironment(macCatalyst)

/// Propose the final size on the first pass, before Catalyst tries to fit
/// the navigation stack's scroll view. Keep a solid surface under empty
/// spaces so the entire sheet accepts scroll-wheel events.
private struct MacSheetSize: PresentationSizing {
    let width: CGFloat
    let height: CGFloat

    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(width: width, height: height)
    }
}

extension View {
    func macSheetSize(width: CGFloat, height: CGFloat) -> some View {
        frame(width: width, height: height)
            .background(Color(uiColor: .systemBackground))
            .presentationBackground(.clear)
            .presentationSizing(MacSheetSize(width: width, height: height))
            .presentationBackgroundInteraction(.disabled)
    }

    func macFormRow() -> some View {
        frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .padding(.horizontal, 12)
    }
}

/// Catalyst divides the picker equally, even when only one title is long.
/// Keep the original widths for short translations. The parent still
/// limits a picker to the sheet's content area.
enum MacSegmentedWidths {
    static let newGame = fitting(430, [
        String(localized: "Quick Match"), String(localized: "Open Challenges"), String(localized: "Custom")
    ])
    static let stoneColor = fitting(288, [
        String(localized: "Black"), String(localized: "White"), String(localized: "Random")
    ])
    static let speed = fitting(254, [String(localized: "Real-time"), String(localized: "Correspondence")])

    static func fitting(_ minimum: CGFloat, _ labels: [String]) -> CGFloat {
        let font = UIFont.systemFont(ofSize: 13, weight: .medium)
        let widest = labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(minimum, (ceil(widest) + 20) * CGFloat(labels.count))
    }
}

struct MacFormGroup<Rows: View>: View {
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        let border = RoundedRectangle(cornerRadius: 9, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            rows()
        }
        .background(Color(.secondarySystemBackground), in: border)
        .overlay { border.strokeBorder(Color(.separator), lineWidth: 0.5).allowsHitTesting(false) }
    }
}

/// A persistent button row outside the form's scrolling viewport.
struct MacSheetFooter<Leading: View, Actions: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                leading()
                Spacer(minLength: 0)
                HStack(spacing: 8) { actions() }
                    .fixedSize(horizontal: true, vertical: false)
                    .controlSize(.regular)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(minHeight: 56)
        }
    }
}

/// SwiftUI's .checkbox is macOS-only. UISwitch provides the native
/// checkbox, including its tappable title, in Catalyst's Mac idiom.
struct MacCheckbox: UIViewRepresentable {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var enabled

    final class Coordinator: NSObject {
        var binding: Binding<Bool>

        init(binding: Binding<Bool>) { self.binding = binding }

        @objc func changed(_ sender: UISwitch) {
            guard sender.isEnabled, binding.wrappedValue != sender.isOn else { return }
            binding.wrappedValue = sender.isOn
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(binding: $isOn) }

    func makeUIView(context: Context) -> UISwitch {
        let control = UISwitch()
        control.preferredStyle = .checkbox
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        return control
    }

    func updateUIView(_ control: UISwitch, context: Context) {
        context.coordinator.binding = $isOn
        if control.title != title { control.title = title }
        control.isEnabled = enabled
        if control.isOn != isOn { control.setOn(isOn, animated: false) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISwitch, context: Context) -> CGSize? {
        uiView.intrinsicContentSize
    }
}
#endif
