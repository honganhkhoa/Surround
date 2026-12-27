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
                in: steps.bounds, reading: Text(verbatim: duration)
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
            TimeStepper(
                value: Binding(
                    get: { timeControl.codingData[keyPath: keyPath] },
                    set: { timeControl.codingData[keyPath: keyPath] = $0 }
                ),
                range: range,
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
                        in: 1...300, reading: Text(verbatim: String(periods))
                    ) {
                        Text(timeLabel(prefix: String(localized: "Periods: "), value: "\(periods)"))
                    }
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
                        in: 1...50, reading: Text(verbatim: String(stonePerPeriod))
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

struct TimeSystemPickerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var blitzTimeControl: Binding<TimeControl>
    var liveTimeControl: Binding<TimeControl>
    var correspondenceTimeControl: Binding<TimeControl>
    @Binding var timeControlSpeed: TimeControlSpeed
    @Binding var isBlitz: Bool
    @Binding var pauseOnWeekend: Bool

    var finalTimeControlSpeed: TimeControlSpeed {
        if timeControlSpeed == .correspondence {
            return .correspondence
        } else {
            if isBlitz {
                return .blitz
            } else {
                return timeControlSpeed
            }
        }
    }

    var finalTimeControl: Binding<TimeControl> {
        switch finalTimeControlSpeed {
        case .blitz:
            return blitzTimeControl
        case .live, .rapid:
            return liveTimeControl
        case .correspondence:
            return correspondenceTimeControl
        }
    }

    var body: some View {
        let defaultOptions = finalTimeControlSpeed.defaultTimeOptions
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Picker(selection: $timeControlSpeed.animation(reduceMotion ? nil : .default), label: Text("Game speed")) {
                    Text("Live").tag(TimeControlSpeed.live)
                    Text("Correspondence").tag(TimeControlSpeed.correspondence)
                }
                .pickerStyle(SegmentedPickerStyle())
                .padding(.horizontal)
                if timeControlSpeed == .live {
                    Spacer().frame(height: 10)
                    Toggle(isOn: $isBlitz) {
                        Text("Blitz").font(.subheadline)
                    }.padding(.horizontal)
                } else if timeControlSpeed == .correspondence {
                    Spacer().frame(height: 10)
                    Toggle(isOn: $pauseOnWeekend) {
                        Text("Pause on weekend").font(.subheadline)
                    }.padding(.horizontal)
                }
                Spacer().frame(height: 20)
                Divider()
                ForEach(defaultOptions.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 0) {
                        Button(action: {
                            withAnimation(reduceMotion ? nil : .default) {
                                finalTimeControl.wrappedValue = defaultOptions[index].timeControlObject
                            }
                        }) {
                            HStack {
                                Text(defaultOptions[index].name).font(.headline)
                                    .padding()
                                Spacer()
                                if defaultOptions[index].name == finalTimeControl.wrappedValue.systemName {
                                    Image(systemName: "checkmark")
                                        .padding()
                                }
                            }
                        }
                        if defaultOptions[index].name == finalTimeControl.wrappedValue.systemName {
                            VStack(alignment: .leading) {
                                TimeControlAdjustmentSteppers(
                                    timeControl: finalTimeControl,
                                    timeControlSpeed: finalTimeControlSpeed
                                )
                                finalTimeControl.wrappedValue.system.descriptionText
                            }
                            .font(.subheadline)
                            .padding(.horizontal)
                            .padding(.bottom)
                        }
                        Divider()
                    }
                }
            }.padding(.vertical)
        }
        .navigationBarTitle("Advanced time settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG
#Preview("Advanced time — Blitz") {
    @Previewable @State var blitzTimeControl =
        TimeControlSpeed.blitz.defaultTimeOptions[0].timeControlObject
    @Previewable @State var liveTimeControl =
        TimeControlSpeed.live.defaultTimeOptions[0].timeControlObject
    @Previewable @State var correspondenceTimeControl =
        TimeControlSpeed.correspondence.defaultTimeOptions[0]
            .timeControlObject
    @Previewable @State var timeControlSpeed = TimeControlSpeed.live
    @Previewable @State var isBlitz = true
    @Previewable @State var pauseOnWeekend = true

    NavigationStack {
        TimeSystemPickerView(
            blitzTimeControl: $blitzTimeControl,
            liveTimeControl: $liveTimeControl,
            correspondenceTimeControl: $correspondenceTimeControl,
            timeControlSpeed: $timeControlSpeed,
            isBlitz: $isBlitz,
            pauseOnWeekend: $pauseOnWeekend
        )
    }
}

#Preview("Advanced time — Live") {
    @Previewable @State var blitzTimeControl =
        TimeControlSpeed.blitz.defaultTimeOptions[0].timeControlObject
    @Previewable @State var liveTimeControl =
        TimeControlSpeed.live.defaultTimeOptions[0].timeControlObject
    @Previewable @State var correspondenceTimeControl =
        TimeControlSpeed.correspondence.defaultTimeOptions[0]
            .timeControlObject
    @Previewable @State var timeControlSpeed = TimeControlSpeed.live
    @Previewable @State var isBlitz = false
    @Previewable @State var pauseOnWeekend = true

    NavigationStack {
        TimeSystemPickerView(
            blitzTimeControl: $blitzTimeControl,
            liveTimeControl: $liveTimeControl,
            correspondenceTimeControl: $correspondenceTimeControl,
            timeControlSpeed: $timeControlSpeed,
            isBlitz: $isBlitz,
            pauseOnWeekend: $pauseOnWeekend
        )
    }
}

#Preview("Advanced time — Correspondence") {
    @Previewable @State var blitzTimeControl =
        TimeControlSpeed.blitz.defaultTimeOptions[0].timeControlObject
    @Previewable @State var liveTimeControl =
        TimeControlSpeed.live.defaultTimeOptions[0].timeControlObject
    @Previewable @State var correspondenceTimeControl =
        TimeControlSpeed.correspondence.defaultTimeOptions[0]
            .timeControlObject
    @Previewable @State var timeControlSpeed =
        TimeControlSpeed.correspondence
    @Previewable @State var isBlitz = false
    @Previewable @State var pauseOnWeekend = true

    NavigationStack {
        TimeSystemPickerView(
            blitzTimeControl: $blitzTimeControl,
            liveTimeControl: $liveTimeControl,
            correspondenceTimeControl: $correspondenceTimeControl,
            timeControlSpeed: $timeControlSpeed,
            isBlitz: $isBlitz,
            pauseOnWeekend: $pauseOnWeekend
        )
    }
}
#endif
