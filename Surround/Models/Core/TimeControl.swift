//
//  TimeControl.swift
//  Surround
//
//  Created by Anh Khoa Hong on 5/5/20.
//

import Foundation
import SwiftUI

func durationString(seconds: Int, longFormat: Bool = false) -> String {
    if seconds == 0 {
        return longFormat ? String(localized: "No duration", comment: "Long duration string for 0 seconds") : ""
    }
    
    var secondsLeft = seconds
    let weeks = secondsLeft / (86400 * 7)
    secondsLeft %= 86400 * 7
    let days = secondsLeft / 86400
    secondsLeft %= 86400
    let hours = secondsLeft / 3600
    secondsLeft %= 3600
    let minutes = secondsLeft / 60
    secondsLeft %= 60
    var weeksString = ""
    var daysString = ""
    var hoursString = ""
    var minutesString = ""
    var secondsString = ""
    if weeks > 0 {
        if longFormat {
            weeksString = String(localized: "\(weeks) weeks", comment: "Duration - week parts, long format")
        } else {
            weeksString = String(localized: "\(weeks)w", comment: "Duration - week parts, short format")
        }
    }
    if days > 0 {
        if longFormat {
            daysString = String(localized: "\(days) days", comment: "Duration - day parts, long format")
        } else {
            daysString = String(localized: "\(days)d", comment: "Duration - week parts, short format")
        }
    }
    if hours > 0 {
        if longFormat {
            hoursString = String(localized: "\(hours) hours", comment: "Duration - hours part, long format")
        } else {
            hoursString = String(localized: "\(hours)h", comment: "Duration - hours part, short format")
        }
    }
    if minutes > 0 {
        if longFormat {
            minutesString = String(localized: "\(minutes) minutes", comment: "Duration - minutes part, long format")
        } else {
            minutesString = String(localized: "\(minutes)m", comment: "Duration - minutes part, short format")
        }
    }
    if secondsLeft > 0 {
        if longFormat {
            secondsString = String(localized: "\(secondsLeft) seconds", comment: "Duration - seconds part, long format")
        } else {
            secondsString = String(localized: "\(secondsLeft)s", comment: "Duration - seconds part, short format")
        }
    }

    return  String(localized: "\(weeksString) \(daysString) \(hoursString) \(minutesString) \(secondsString)", comment: "Duration string [weeks days hours minutes seconds]").trimmingCharacters(in: .whitespaces)
}

/// A saved challenge or rematch can use a duration between the local
/// presets. Keep that value until the person steps in either direction.
struct GameDurationSteps {
    let range: ClosedRange<Int>
    let canBeZero: Bool

    var bounds: ClosedRange<Int> {
        canBeZero ? 0...range.upperBound : range
    }

    func adjust(_ current: Int, toward requested: Int) -> Int {
        if requested > current {
            return Self.presets.first { $0 > current && range.contains($0) } ?? current
        }
        if requested < current {
            return Self.presets.last { $0 < current && range.contains($0) }
                // A custom Fischer cap can stop at a saved initial time
                // between presets, such as 37 seconds.
                ?? (canBeZero ? 0 : min(current, range.lowerBound))
        }
        return current
    }

    private static let presets = [
        1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12,
        15, 20, 25, 30, 35, 40, 45, 50, 55, 60,
        70, 80, 90,
        105, 120,
        150, 180, 210, 240, 270, 300,
        360, 420, 480, 540, 600, 720,
        900, 1200, 1500, 1800, 2100, 2400, 2700, 3000, 3300, 3600,
        4200, 4800, 5400, 6000, 6600, 7200,
        8100, 9000, 9900, 10800,
        12600, 14400,
        16200, 18000, 19800, 21600,
        25200, 28800, 36000, 43200,
        57600, 72000,
        86400,
        86400 + 43200,
        86400 * 2,
        86400 * 3,
        86400 * 4,
        86400 * 5,
        86400 * 6,
        86400 * 7,
        86400 * 8,
        86400 * 9,
        86400 * 10,
        86400 * 11,
        86400 * 12,
        86400 * 13,
        86400 * 14,
        86400 * 21,
        86400 * 28
    ]
}

enum TimeControlSystem: Hashable {
    case Fischer(initialTime: Int, timeIncrement: Int, maxTime: Int)
    case ByoYomi(mainTime: Int, periods: Int, periodTime: Int)
    case Simple(perMove: Int)
    case Canadian(mainTime: Int, periodTime: Int, stonesPerPeriod: Int)
    case Absolute(totalTime: Int)
    case None
    case Unknown(String)
    
    var name: String {
        switch self {
        case .Fischer:
            return String(localized: "Fischer", comment: "TimeControl system name")
        case .ByoYomi:
            return String(localized: "Japanese Byo-Yomi", comment: "TimeControl system name")
        case .Canadian:
            return String(localized: "Canadian Byo-Yomi", comment: "TimeControl system name")
        case .Absolute:
            return String(localized: "Absolute", comment: "Time-control system name: Absolute, a fixed total time for the game.")
        case .Simple:
            return String(localized: "Simple", comment: "Time-control system name: Simple, a fixed time allowance for each move.")
        case .None:
            return String(localized: "No time control", comment: "TimeControl system name")
        case .Unknown(let system):
            return system
        }
    }
    
    var shortName: String {
        switch self {
        case .Fischer:
            return String(localized: "Fischer")
        case .ByoYomi:
            return String(localized: "Byo-Yomi", comment: "TimeControl system name - shorter")
        case .Canadian:
            return String(localized: "Canadian", comment: "TimeControl system name - shorter")
        case .Absolute:
            return String(localized: "Absolute", comment: "Time-control system name: Absolute, a fixed total time for the game.")
        case .Simple:
            return String(localized: "Simple", comment: "Time-control system name: Simple, a fixed time allowance for each move.")
        case .None:
            return String(localized: "No control", comment: "TimeControl system name - shorter")
        case .Unknown(let system):
            return system
        }
    }
    
    var shortDescription: String {
        switch self {
        case .Fischer(let initialTime, let timeIncrement, let maxTime):
            return String(localized: "\(durationString(seconds: initialTime)) + \(durationString(seconds: timeIncrement)) up to \(durationString(seconds: maxTime))", comment: "TimeControl - short description for fischer system")
        case .Simple(let perMove):
            return String(localized: "\(durationString(seconds: perMove))/move", comment: "TimeControl - short description for simple system")
        case .ByoYomi(let mainTime, let periods, let periodTime):
            return String(localized: "\(durationString(seconds: mainTime))\(mainTime > 0 ? " + " : "")\(periods)×\(durationString(seconds: periodTime))", comment: "TimeControl - short description for byo-yomi system")
        case .Canadian(let mainTime, let periodTime, let stonesPerPeriod):
            return String(localized: "\(durationString(seconds: mainTime))\(mainTime > 0 ? " + " : "")\(durationString(seconds: periodTime))/\(stonesPerPeriod)", comment: "TimeControl - short description for canadian system")
        case .Absolute(let totalTime):
            return durationString(seconds: totalTime)
        case .None:
            return String(localized: "No time limits", comment: "TimeControl - short description for no system")
        case .Unknown:
            return ""
        }
    }
    
    var descriptionText: Text {
        switch self {
        case .Fischer(let initialTime, let timeIncrement, let maxTime):
            return Text(.init(localized: "Clock starts with **\(durationString(seconds: initialTime, longFormat: true))** and increases by **\(durationString(seconds: timeIncrement, longFormat: true))** per move, up to a maximum of **\(durationString(seconds: maxTime, longFormat: true))**.", comment: "TimeControl - long description for fischer system"))
        case .Simple(let perMove):
            return Text(.init(localized: "**\(durationString(seconds: perMove, longFormat: true))** per move.", comment: "TimeControl - long description for simple system"))
        case .ByoYomi(let mainTime, let periods, let periodTime):
            if mainTime == 0 {
                return Text(.init(localized: "**\(periods) periods** of **\(durationString(seconds: periodTime, longFormat: true))**.", comment: "TimeControl - long description for Japanese byo-yomi system without main time"))
            }
            return Text(.init(localized: "Clock starts with **\(durationString(seconds: mainTime, longFormat: true))** main time, follows by **\(periods) periods** of **\(durationString(seconds: periodTime, longFormat: true))**.", comment: "TimeControl - long description for Japanese byo-yomi system"))
        case .Canadian(let mainTime, let periodTime, let stonesPerPeriod):
            if mainTime == 0 {
                return Text(.init(localized: "**\(durationString(seconds: periodTime, longFormat: true))** for every **\(stonesPerPeriod) moves**.", comment: "TimeControl - long description for Canadian byo-yomi system without main time"))
            }
            return Text(.init(localized: "Clock starts with **\(durationString(seconds: mainTime, longFormat: true))** main time, follows by **\(durationString(seconds: periodTime, longFormat: true))** for every **\(stonesPerPeriod) moves**.", comment: "TimeControl - long description for Canadian byo-yomi system"))
        case .Absolute(let totalTime):
            return Text(.init(localized: "**\(durationString(seconds: totalTime, longFormat: true))** of total play time for each player.", comment: "TimeControl - long description for absolute system"))
        case .None:
            return Text("No time limits.", comment: "TimeControl - long description for no system")
        case .Unknown:
            return Text(verbatim: "")
        }
    }
    
    /// Unsupported clocks must not be presented as an unlimited game or used
    /// to infer a speed from parameters whose meaning the client does not know.
    var supportsClock: Bool {
        if case .Unknown = self { return false }
        return true
    }

    /// The OGS editor keeps the Fischer cap at least as large as both
    /// the starting clock and the amount added after a move.
    var minimumFischerMaxTime: Int? {
        guard case .Fischer(let initialTime, let timeIncrement, _) = self else { return nil }
        return max(initialTime, timeIncrement)
    }

    var averageSecondsPerMove: Double? {
        averageSecondsPerMove(movesPerPlayer: 90)
    }

    /// Per-system formulas from Goban's `computeAverageMoveTime`.
    private func averageSecondsPerMove(movesPerPlayer: Double) -> Double? {
        switch self {
        case .Fischer(let initialTime, let timeIncrement, _):
            return Double(initialTime) / movesPerPlayer + Double(timeIncrement)
        case .ByoYomi(let mainTime, _, let periodTime):
            return Double(mainTime) / movesPerPlayer + Double(periodTime)
        case .Simple(let perMove):
            return Double(perMove)
        case .Canadian(let mainTime, let periodTime, let stonesPerPeriod):
            return Double(mainTime) / movesPerPlayer + Double(periodTime) / Double(stonesPerPeriod)
        case .Absolute(let totalTime):
            return Double(totalTime) / movesPerPlayer
        case .None:
            return 0
        case .Unknown:
            return nil
        }
    }

    var speed: TimeControlSpeed? {
        guard let secondsPerMove = averageSecondsPerMove else { return nil }
        return Self.speed(averageSecondsPerMove: secondsPerMove)
    }

    /// Mirrors the OGS web client's `classifyGameSpeed`: a game lasts about
    /// 0.7·w·h moves, half of them per player, and Goban rounds the average
    /// to whole seconds before classifying it.
    func inferredSpeed(boardWidth: Int, boardHeight: Int) -> TimeControlSpeed? {
        let movesPerPlayer = boardWidth > 0 && boardHeight > 0
            ? (0.7 * Double(boardWidth) * Double(boardHeight)).rounded() / 2
            : 90
        guard let secondsPerMove = averageSecondsPerMove(movesPerPlayer: movesPerPlayer) else { return nil }
        return Self.speed(averageSecondsPerMove: secondsPerMove.rounded())
    }

    private static func speed(averageSecondsPerMove secondsPerMove: Double) -> TimeControlSpeed {
        if secondsPerMove == 0 || secondsPerMove > 3600 {
            return .correspondence
        } else if secondsPerMove < 10 {
            return .blitz
        } else {
            return .live
        }
    }

    var timeControlObject: TimeControl {
        TimeControl(system: self)
    }

    static let QuestionableSecondsPerMove = 4
    static let QuestionableAbsoluteTime = 900
    
    var isUnusual: Bool {
        switch self {
        case .Fischer(let initialTime, let timeIncrement, _):
            return !(initialTime > TimeControlSystem.QuestionableAbsoluteTime || timeIncrement > TimeControlSystem.QuestionableSecondsPerMove)
        case .Simple(let perMove):
            return perMove < TimeControlSystem.QuestionableSecondsPerMove
        case .ByoYomi(let mainTime, _, let periodTime):
            return !(mainTime > TimeControlSystem.QuestionableAbsoluteTime || periodTime > TimeControlSystem.QuestionableSecondsPerMove)
        case .Canadian(let mainTime, let periodTime, let stonesPerPeriod):
            return !(mainTime > TimeControlSystem.QuestionableAbsoluteTime || periodTime / stonesPerPeriod > TimeControlSystem.QuestionableSecondsPerMove)
        case .Absolute(let totalTime):
            return totalTime <= TimeControlSystem.QuestionableAbsoluteTime
        case .None, .Unknown:
            return false
        }
    }
}

enum TimeControlSpeed: String, Codable, Hashable {
    case live
    case rapid
    case correspondence
    case blitz

    var isRealtime: Bool {
        self != .correspondence
    }
    
    func localizedString() -> String {
        switch self {
        case .live, .rapid: return String(localized: "live", comment: "TimeControlSpeed enum localization")
        case .correspondence: return String(localized: "correspondence", comment: "TimeControlSpeed enum localization")
        case .blitz: return String(localized: "blitz", comment: "TimeControlSpeed enum localization")
        }
    }
    
    var defaultTimeOptions: [TimeControlSystem] {
        switch self {
        case .blitz:
            return [
                .ByoYomi(mainTime: 30, periods: 5, periodTime: 5),
                .Fischer(initialTime: 30, timeIncrement: 10, maxTime: 60),
                .Canadian(mainTime: 30, periodTime: 30, stonesPerPeriod: 5),
                .Simple(perMove: 5),
                .Absolute(totalTime: 300)
            ]
        case .live, .rapid:
            return [
                .ByoYomi(mainTime: 10 * 60, periods: 5, periodTime: 30),
                .Fischer(initialTime: 120, timeIncrement: 30, maxTime: 300),
                .Canadian(mainTime: 10 * 60, periodTime: 180, stonesPerPeriod: 10),
                .Simple(perMove: 60),
                .Absolute(totalTime: 900)
            ]
        case .correspondence:
            return [
                .Fischer(initialTime: 3 * 86400, timeIncrement: 86400, maxTime: 7 * 86400),
                .ByoYomi(mainTime: 7 * 86400, periods: 5, periodTime: 86400),
                .Canadian(mainTime: 7 * 86400, periodTime: 7 * 86400, stonesPerPeriod: 10),
                .Simple(perMove: 2 * 86400),
                .Absolute(totalTime: 28 * 86400),
                .None
            ]
        }
    }
}

@dynamicMemberLookup
struct TimeControl: Codable, Equatable, Hashable {
    struct TimeControlCodingData: Codable, Hashable {
        internal init(timeControl: String, system: String? = nil, initialTime: Int? = nil, timeIncrement: Int? = nil, maxTime: Int? = nil, mainTime: Int? = nil, periods: Int? = nil, periodTime: Int? = nil, perMove: Int? = nil, stonesPerPeriod: Int? = nil, totalTime: Int? = nil, speed: TimeControlSpeed? = nil, pauseOnWeekends: Bool? = nil) {
            self.timeControl = timeControl
            self.system = system ?? timeControl
            self.initialTime = initialTime
            self.timeIncrement = timeIncrement
            self.maxTime = maxTime
            self.mainTime = mainTime
            self.periods = periods
            self.periodTime = periodTime
            self.perMove = perMove
            self.stonesPerPeriod = stonesPerPeriod
            self.totalTime = totalTime
            self.speed = speed?.rawValue
            self.pauseOnWeekends = pauseOnWeekends
        }
        
        /// Goban clocks name the system once. Older responses may have only
        /// time_control, or carry both fields with different values.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            system = try container.decodeIfPresent(String.self, forKey: .system)
            guard let name = try container.decodeIfPresent(String.self, forKey: .timeControl) ?? system else {
                throw DecodingError.dataCorruptedError(forKey: .system, in: container, debugDescription: "Missing clock system")
            }
            timeControl = name
            initialTime = try container.decodeIfPresent(Int.self, forKey: .initialTime)
            timeIncrement = try container.decodeIfPresent(Int.self, forKey: .timeIncrement)
            maxTime = try container.decodeIfPresent(Int.self, forKey: .maxTime)
            mainTime = try container.decodeIfPresent(Int.self, forKey: .mainTime)
            periods = try container.decodeIfPresent(Int.self, forKey: .periods)
            periodTime = try container.decodeIfPresent(Int.self, forKey: .periodTime)
            perMove = try container.decodeIfPresent(Int.self, forKey: .perMove)
            stonesPerPeriod = try container.decodeIfPresent(Int.self, forKey: .stonesPerPeriod)
            totalTime = try container.decodeIfPresent(Int.self, forKey: .totalTime)
            speed = try container.decodeIfPresent(String.self, forKey: .speed)
            pauseOnWeekends = try container.decodeIfPresent(Bool.self, forKey: .pauseOnWeekends)
        }

        var timeControl: String
        var system: String?
        var initialTime: Int?
        var timeIncrement: Int?
        var maxTime: Int?
        var mainTime: Int?
        var periods: Int?
        var periodTime: Int?
        var perMove: Int?
        var stonesPerPeriod: Int?
        var totalTime: Int?
        /// Raw OGS wire value. Keep the transport representation separate from
        /// the app's supported speed classifications so future values remain
        /// decodable without coercing them to a known speed.
        var speed: String?
        var pauseOnWeekends: Bool?

        fileprivate func validatedSystem(codingPath: [CodingKey] = []) throws -> TimeControlSystem {
            let systemName = system ?? timeControl
            func required(_ value: Int?, _ field: String, strictlyPositive: Bool = false) throws -> Int {
                guard let value, !strictlyPositive || value > 0 else {
                    throw DecodingError.dataCorrupted(.init(
                        codingPath: codingPath,
                        debugDescription: "Invalid or missing \(field) for \(systemName) time control"
                    ))
                }
                return value
            }

            // These fields are required by Goban's JGOFTimeControl variants.
            // Zero main time is valid for overtime-only games. Only the two
            // values used as divisors must be positive to avoid arithmetic traps.
            switch systemName {
            case "fischer":
                return .Fischer(
                    initialTime: try required(initialTime, "initial_time"),
                    timeIncrement: try required(timeIncrement, "time_increment"),
                    maxTime: try required(maxTime, "max_time")
                )
            case "byoyomi":
                return .ByoYomi(
                    mainTime: try required(mainTime, "main_time"),
                    periods: try required(periods, "periods"),
                    periodTime: try required(periodTime, "period_time", strictlyPositive: true)
                )
            case "simple":
                return .Simple(perMove: try required(perMove, "per_move"))
            case "canadian":
                return .Canadian(
                    mainTime: try required(mainTime, "main_time"),
                    periodTime: try required(periodTime, "period_time"),
                    stonesPerPeriod: try required(stonesPerPeriod, "stones_per_period", strictlyPositive: true)
                )
            case "absolute":
                return .Absolute(totalTime: try required(totalTime, "total_time"))
            case "none":
                return .None
            default:
                return .Unknown(systemName)
            }
        }
    }
    
    var codingData: TimeControlCodingData {
        didSet {
            // Form bindings edit individual wire fields. Keep the last valid
            // control if an edit removes a required field or changes to an
            // incomplete system, just as decoding rejects malformed snapshots.
            guard let updatedSystem = try? codingData.validatedSystem() else {
                codingData = oldValue
                return
            }
            system = updatedSystem
        }
    }
    private(set) var system: TimeControlSystem

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let codingData = try container.decode(TimeControlCodingData.self)
        system = try codingData.validatedSystem(codingPath: decoder.codingPath)
        self.codingData = codingData
    }

    init(codingData: TimeControlCodingData) throws {
        system = try codingData.validatedSystem()
        self.codingData = codingData
    }

    fileprivate init(system: TimeControlSystem) {
        self.system = system
        switch system {
        case .Fischer(let initialTime, let timeIncrement, let maxTime):
            codingData = TimeControlCodingData(
                timeControl: "fischer",
                initialTime: initialTime, timeIncrement: timeIncrement, maxTime: maxTime, speed: system.speed
            )
        case .Simple(let perMove):
            codingData = TimeControlCodingData(
                timeControl: "simple", perMove: perMove, speed: system.speed
            )
        case .ByoYomi(let mainTime, let periods, let periodTime):
            codingData = TimeControlCodingData(
                timeControl: "byoyomi", mainTime: mainTime, periods: periods, periodTime: periodTime, speed: system.speed
            )
        case .Canadian(let mainTime, let periodTime, let stonesPerPeriod):
            codingData = TimeControlCodingData(
                timeControl: "canadian", mainTime: mainTime, periodTime: periodTime, stonesPerPeriod: stonesPerPeriod, speed: system.speed
            )
        case .Absolute(let totalTime):
            codingData = TimeControlCodingData(
                timeControl: "absolute", totalTime: totalTime, speed: system.speed
            )
        case .None:
            codingData = TimeControlCodingData(
                timeControl: "none"
            )
        case .Unknown(let name):
            codingData = TimeControlCodingData(timeControl: name)
        }
    }

    /// OGS's speed tag is presentation metadata. If the server introduces a
    /// new tag, retain the authoritative clock fields and classify from them
    /// instead of rejecting the entire game payload.
    var speed: TimeControlSpeed? {
        guard let wireSpeed = codingData.speed else {
            return nil
        }
        return TimeControlSpeed(rawValue: wireSpeed) ?? system.speed
    }

    /// Classifies a game whose OGS payload omits the speed tag from its clock
    /// and board size. Nil for clock systems the client does not know.
    func inferredSpeed(boardWidth: Int, boardHeight: Int) -> TimeControlSpeed? {
        system.inferredSpeed(boardWidth: boardWidth, boardHeight: boardHeight)
    }

    /// OGS's speed tag, or the speed the clock and board size give when the
    /// tag is missing. Nil only for an untagged clock system the client does
    /// not know.
    func resolvedSpeed(boardWidth: Int, boardHeight: Int) -> TimeControlSpeed? {
        speed ?? inferredSpeed(boardWidth: boardWidth, boardHeight: boardHeight)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        var encodableCodingData = codingData
        if let wireSpeed = encodableCodingData.speed,
           TimeControlSpeed(rawValue: wireSpeed) == nil {
            encodableCodingData.speed = nil
        }
        try container.encode(encodableCodingData)
    }

    subscript<T>(dynamicMember keyPath: WritableKeyPath<TimeControlCodingData, T>) -> T {
        get {
            if keyPath == \.timeControl {
                if let system = self.codingData.system, system != self.codingData.timeControl {
                    if let timeControl = system as? T {
                        return timeControl
                    }
                }
            }
            return self.codingData[keyPath: keyPath]
        }
        set { self.codingData[keyPath: keyPath] = newValue }
    }
    
    var shortDescription: String {
        return system.shortDescription
    }
    
    var systemName: String {
        return system.name
    }
}
