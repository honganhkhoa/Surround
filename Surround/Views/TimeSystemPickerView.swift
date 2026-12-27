//
//  TimeSystemPickerView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 04/02/2021.
//

import SwiftUI

private func timeLabel(prefix: String, value: String) -> AttributedString {
    var label = AttributedString(prefix)
    label.font = .body.bold()
    label.append(AttributedString(value))
    return label
}

private struct TimeStepper: View {
    let value: Binding<Int?>
    let range: ClosedRange<Int>
    let canBeZero: Bool
    let name: String

    var body: some View {
        if let seconds = value.wrappedValue {
            let steps = GameDurationSteps(range: range, canBeZero: canBeZero)
            let duration = durationString(seconds: seconds, longFormat: true)
            GameSettingStepper(
                Text(verbatim: name),
                value: Binding(
                    get: { value.wrappedValue ?? seconds },
                    set: { requested in
                        guard let current = value.wrappedValue else { return }
                        let next = steps.adjust(current, toward: requested)
                        if next != current { value.wrappedValue = next }
                    }
                ),
                in: steps.bounds, reading: Text(verbatim: duration), alignValue: true
            ) {
                Text(timeLabel(prefix: "\(name): ", value: duration))
            }
        }
    }
}

struct TimeControlAdjustmentSteppers: View {
    @Binding var timeControl: TimeControl
    var timeControlSpeed: TimeControlSpeed
    
    typealias TimeRanges = [TimeControlSpeed: [KeyPath<TimeControl.TimeControlCodingData, Int?>: ClosedRange<Int>]]
    
    let byoYomiRanges: TimeRanges = [
        .blitz: [
            \.mainTime: 1...300,
            \.periodTime: 1...10
        ],
        .live: [
            \.mainTime: 30...3600 * 4,
            \.periodTime: 10...3600
        ],
        .correspondence: [
            \.mainTime: 86400...86400 * 28,
            \.periodTime: 86400...86400 * 28
        ]
    ]
    
    let fischerRanges: TimeRanges = [
        .blitz: [
            \.initialTime: 5...300,
            \.timeIncrement: 1...10,
            \.maxTime: 5...300
        ],
        .live: [
            \.initialTime: 30...3600,
            \.timeIncrement: 10...1800,
            \.maxTime: 30...3600
        ],
        .correspondence: [
            \.initialTime: 86400...86400 * 28,
            \.timeIncrement: 14400...86400 * 7,
            \.maxTime: 86400...86400 * 28
        ]
    ]
    
    let canadianRanges: TimeRanges = [
        .blitz: [
            \.mainTime: 1...300,
            \.periodTime: 5...30
        ],
        .live: [
            \.mainTime: 30...3600 * 4,
            \.periodTime: 20...3600
        ],
        .correspondence: [
            \.mainTime: 86400...86400 * 28,
            \.periodTime: 86400...86400 * 28
        ]
    ]
    
    let simpleRanges: TimeRanges = [
        .blitz: [\.perMove: 3...9],
        .live: [\.perMove: 10...3600],
        .correspondence: [\.perMove: 86400...86400 * 28]
    ]
    
    let absoluteRanges: TimeRanges = [
        .blitz: [\.totalTime: 30...300],
        .live: [\.totalTime: 600...14400],
        .correspondence: [\.totalTime: 86400 * 7...86400 * 28]
    ]
    
    var timeRanges: TimeRanges {
        switch timeControl.system {
        case .ByoYomi:
            return byoYomiRanges
        case .Fischer:
            return fischerRanges
        case .Canadian:
            return canadianRanges
        case .Simple:
            return simpleRanges
        case .Absolute:
            return absoluteRanges
        case .None, .Unknown:
            return [:]
        }
    }

    @ViewBuilder
    private func timeStepper(
        keyPath: WritableKeyPath<TimeControl.TimeControlCodingData, Int?>,
        canBeZero: Bool = false, label: String
    ) -> some View {
        let speed = timeControlSpeed == .rapid ? .live : timeControlSpeed
        if let range = timeRanges[speed]?[keyPath] {
            let minimum = keyPath == \.maxTime ? timeControl.system.minimumFischerMaxTime : nil
            let lower = max(range.lowerBound, minimum ?? range.lowerBound)
            TimeStepper(
                value: Binding(
                    get: { timeControl.codingData[keyPath: keyPath] },
                    set: { timeControl.codingData[keyPath: keyPath] = $0 }
                ),
                range: lower...max(lower, range.upperBound),
                canBeZero: canBeZero, name: label
            )
        }
    }
    
    var body: some View {
        VStack(alignment: .leading) {
            switch timeControl.system {
            case .ByoYomi:
                timeStepper(keyPath: \.mainTime, canBeZero: true, label: String(localized: "Main time"))
                if let periods = timeControl.periods {
                    GameSettingStepper(
                        Text("Periods"),
                        value: Binding(get: { timeControl.periods ?? periods }, set: { timeControl.periods = $0 }),
                        in: 1...300, reading: Text(verbatim: String(periods)), alignValue: true
                    ) {
                        Text(timeLabel(prefix: String(localized: "Periods: "), value: "\(periods)"))
                    }
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.timePeriods)
                }
                timeStepper(keyPath: \.periodTime, label: String(localized: "Time per period"))
            case .Fischer:
                timeStepper(keyPath: \.initialTime, label: String(localized: "Initial time"))
                timeStepper(keyPath: \.timeIncrement, label: String(localized: "Time increment"))
                timeStepper(keyPath: \.maxTime, label: String(localized: "Max time"))
            case .Canadian:
                timeStepper(keyPath: \.mainTime, canBeZero: true, label: String(localized: "Main time"))
                timeStepper(keyPath: \.periodTime, label: String(localized: "Time per period"))
                if let stonePerPeriod = timeControl.stonesPerPeriod {
                    GameSettingStepper(
                        Text("Stones per period"),
                        value: Binding(
                            get: { timeControl.stonesPerPeriod ?? stonePerPeriod },
                            set: { timeControl.stonesPerPeriod = $0 }
                        ),
                        in: 1...50, reading: Text(verbatim: String(stonePerPeriod)), alignValue: true
                    ) {
                        Text(timeLabel(prefix: String(localized: "Stone per period: "), value: "\(stonePerPeriod)"))
                    }
                }
            case .Simple:
                timeStepper(keyPath: \.perMove, label: String(localized: "Time per move"))
            case .Absolute:
                timeStepper(keyPath: \.totalTime, label: String(localized: "Total time"))
            case .None, .Unknown:
                EmptyView()
            }
        }
    }
}

struct GameSpeedEstimate: View {
    let speed: TimeControlSpeed

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { contents }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) { contents }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.customGameEstimatedSpeed)
    }

    @ViewBuilder
    private var contents: some View {
        Label("Estimated speed on this board", systemImage: "info.circle")
        Text(verbatim: speed.localizedString()).bold()
    }
}

struct TimeSystemPickerView: View {
    @ObservedObject var draft: ChallengeDraft

    private var speedPicker: some View {
        Picker("Game speed", selection: $draft.timeControlSpeed) {
            Text("Live").tag(TimeControlSpeed.live)
            Text("Correspondence").tag(TimeControlSpeed.correspondence)
        }
        .pickerStyle(.segmented)
        #if targetEnvironment(macCatalyst)
        .labelsHidden()
        .frame(maxWidth: MacSegmentedWidths.speed)
        #endif
    }

    @ViewBuilder
    private var speedOption: some View {
        if draft.timeControlSpeed == .live {
            Toggle("Blitz", isOn: $draft.isBlitz)
        } else if draft.timeControlSpeed == .correspondence {
            Toggle("Pause on weekend", isOn: $draft.pauseOnWeekend)
        }
    }

    private var speedControls: some View {
        #if targetEnvironment(macCatalyst)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                speedPicker
                speedOption.fixedSize()
            }
            VStack(spacing: 8) {
                speedPicker
                speedOption
            }
        }
        .frame(maxWidth: 580)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        #else
        VStack(alignment: .leading, spacing: 10) {
            speedPicker
            speedOption.font(.subheadline)
        }
        .padding(.horizontal)
        .padding(.bottom, 20)
        #endif
    }

    var body: some View {
        let speed = draft.finalTimeControlSpeed
        let defaultOptions = speed.defaultTimeOptions
        let clock = Binding(
            get: { draft.clock(for: speed) },
            set: { draft.updateClock($0, for: speed) }
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                speedControls
                #if !targetEnvironment(macCatalyst)
                Divider()
                #endif
                GameSettingOptions {
                    ForEach(defaultOptions, id: \.self) { option in
                        let selected = option.timeControlObject.timeControl == clock.wrappedValue.timeControl
                        GameSettingChoice(title: option.name, selected: selected) {
                            // Swapping clocks replaces every control in the editor.
                            // A cross-fade puts the outgoing values under the new ones.
                            draft.selectClock(option)
                        } details: {
                            VStack(alignment: .leading, spacing: 8) {
                                TimeControlAdjustmentSteppers(timeControl: clock, timeControlSpeed: speed)
                                clock.wrappedValue.system.descriptionText
                                    .fixedSize(horizontal: false, vertical: true)
                                if let estimate = draft.differentEstimatedSpeed {
                                    GameSpeedEstimate(speed: estimate)
                                }
                            }
                            #if !targetEnvironment(macCatalyst)
                            .font(.subheadline)
                            #endif
                        }
                        if option != defaultOptions.last { Divider() }
                    }
                }
            }
            .padding(.vertical)
        }
        .navigationBarTitle("Advanced time settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG
#Preview("Advanced time — Blitz") {
    @Previewable @StateObject var draft: ChallengeDraft = {
        let draft = ChallengeDraft()
        draft.isBlitz = true
        return draft
    }()
    NavigationStack { TimeSystemPickerView(draft: draft) }
}

#Preview("Advanced time — Live") {
    @Previewable @StateObject var draft = ChallengeDraft()
    NavigationStack { TimeSystemPickerView(draft: draft) }
}

#Preview("Advanced time — Correspondence") {
    @Previewable @StateObject var draft: ChallengeDraft = {
        let draft = ChallengeDraft()
        draft.timeControlSpeed = .correspondence
        return draft
    }()
    NavigationStack { TimeSystemPickerView(draft: draft) }
}
#endif
