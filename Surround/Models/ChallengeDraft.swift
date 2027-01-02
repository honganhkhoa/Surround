//
//  ChallengeDraft.swift
//  Surround
//

import Foundation
import Combine
import SwiftUI

/// Editable challenge values retained while navigating through player profiles.
final class ChallengeDraft: ObservableObject, Identifiable {
    let id = UUID()

    private let original: OGSChallengeTemplate
    @Published var challenger: OGSUser?
    @Published var gameName: String
    @Published var isPrivate: Bool
    @Published var isRanked: Bool {
        didSet {
            if isRanked { applyRankedSettings() }
        }
    }
    @Published var boardWidth: Int
    @Published var boardHeight: Int
    @Published var standardBoardSize: Bool {
        didSet {
            if standardBoardSize && (boardWidth != boardHeight || !Self.standardSizes.contains(boardWidth)) {
                boardWidth = 19
                boardHeight = 19
            }
        }
    }
    @Published var timeControlSpeed: TimeControlSpeed
    @Published var isBlitz: Bool
    @Published private var clocks: [TimeControlSpeed: TimeControl]
    // Alternative clocks live only as long as this draft. Save and Send
    // always use the current choice for the current speed.
    private var previousClocks: [TimeControlSpeed: [String: TimeControl]] = [:]
    @Published var pauseOnWeekend: Bool
    @Published var isOpen: Bool
    @Published var rankRestricted: Bool
    @Published var maxRank: Int
    @Published var minRank: Int
    @Published var opponent: OGSUser?
    @Published var handicap: Int {
        didSet {
            if handicap < 0 { customKomi = nil }
        }
    }
    @Published var automaticColor: Bool
    /// With automatic assignment off, nil means the explicit Random option.
    @Published var yourColor: StoneColor?
    @Published var rulesSet: OGSRule
    @Published private var customKomi: Double?
    @Published var analysisDisabled: Bool

    static let standardSizes = [9, 13, 19]

    enum Dimension { case width, height }
    static let customSizes = 2...25

    func length(_ dimension: Dimension) -> Int {
        dimension == .width ? boardWidth : boardHeight
    }

    /// Standard controls send a preset index. Custom controls send an
    /// intersection count. Ignore a late repeat from the other mode.
    func setSizeStep(_ step: Int, for dimension: Dimension, standard: Bool) {
        guard standard == standardBoardSize else { return }
        if standard {
            guard Self.standardSizes.indices.contains(step) else { return }
            boardWidth = Self.standardSizes[step]
            boardHeight = boardWidth
        } else {
            guard !isRanked, Self.customSizes.contains(step) else { return }
            switch dimension {
            case .width: boardWidth = step
            case .height: boardHeight = step
            }
        }
    }

    private func applyRankedSettings() {
        isPrivate = false
        standardBoardSize = true
        handicap = min(handicap, 9)
        customKomi = nil
    }

    var allowsCustomKomi: Bool { !isRanked && handicap >= 0 }

    // An explicit value is still custom when it happens to match today's default.
    var standardKomi: Bool {
        get { customKomi == nil }
        set { customKomi = newValue || !allowsCustomKomi ? nil : komi }
    }

    var komi: Double {
        get { customKomi ?? rulesSet.standardKomi(handicap: handicap) }
        set {
            guard allowsCustomKomi else { return }
            customKomi = newValue
        }
    }

    /// Preview, Save and Send use the same values, even when an editor is
    /// covering the form or its SwiftUI change handlers have not run yet.
    var challenge: OGSChallengeTemplate {
        var result = original
        result.challenger = challenger
        result.challenged = isOpen ? nil : opponent
        result.challengerColor = automaticColor ? nil : yourColor
        result.randomColor = !automaticColor && yourColor == nil

        result.game.name = gameName.isEmpty ? defaultGameName : gameName
        result.game.ranked = isRanked
        result.game.isPrivate = isPrivate
        result.game.width = boardWidth
        result.game.height = boardHeight
        result.game.minRank = isOpen && rankRestricted ? minRank : -1000
        result.game.maxRank = isOpen && rankRestricted ? maxRank : 1000
        result.game.handicap = handicap
        result.game.rules = rulesSet
        result.game.komi = customKomi
        result.game.komiAuto = standardKomi ? "automatic" : "custom"
        result.game.disableAnalysis = analysisDisabled
        result.game.timeControl = finalTimeControl
        if finalTimeControlSpeed == .correspondence {
            result.game.timeControl.pauseOnWeekends = pauseOnWeekend
        }
        return result
    }

    static var defaultChallengeTemplate: OGSChallengeTemplate {
        OGSChallengeTemplate(
            game: OGSChallengeTemplate.GameDetail(
                width: 19,
                height: 19,
                ranked: true,
                isPrivate: false,
                handicap: 0,
                disableAnalysis: false,
                name: defaultGameName,
                rules: .japanese,
                timeControl: TimeControlSpeed.live.defaultTimeOptions[0].timeControlObject
            )
        )
    }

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

    var finalTimeControl: TimeControl {
        clock(for: finalTimeControlSpeed)
    }

    /// OGS estimates pace from both the clock and the number of intersections.
    /// Keep the chosen settings and surface the estimate only if it differs.
    var differentEstimatedSpeed: TimeControlSpeed? {
        let selected = finalTimeControlSpeed == .rapid ? .live : finalTimeControlSpeed
        let estimate = finalTimeControl.inferredSpeed(boardWidth: boardWidth, boardHeight: boardHeight)
        return estimate == selected ? nil : estimate
    }

    func clock(for speed: TimeControlSpeed) -> TimeControl {
        clocks[speed] ?? speed.defaultTimeOptions[0].timeControlObject
    }

    /// A stepper reads the whole clock before writing one field. Keep
    /// outgoing controls bound to their system, even if the next system
    /// has a field with the same name.
    var editableClock: Binding<TimeControl> {
        let speed = finalTimeControlSpeed
        let original = clock(for: speed)
        return Binding(
            get: {
                let current = self.clock(for: speed)
                return current.timeControl == original.timeControl ? current : original
            },
            set: { self.updateClock($0, for: speed) }
        )
    }

    func selectClock(_ option: TimeControlSystem) {
        let speed = finalTimeControlSpeed
        guard speed.defaultTimeOptions.contains(option) else { return }
        let current = finalTimeControl
        var next = option.timeControlObject
        guard next.timeControl != current.timeControl else { return }
        previousClocks[speed, default: [:]][current.timeControl] = current
        // Use the selected speed for a new preset, even when a clock
        // (such as Blitz Fischer) straddles a classification boundary.
        // Do not rewrite an existing clock or an absent speed tag.
        if next.codingData.speed != nil { next.codingData.speed = speed.rawValue }
        clocks[speed] = previousClocks[speed]?[next.timeControl] ?? next
    }

    func updateClock(_ value: TimeControl, for speed: TimeControlSpeed) {
        // A disappearing stepper can still write its old binding.
        guard speed == finalTimeControlSpeed, value.timeControl == finalTimeControl.timeControl else { return }
        var edited = value
        if let minimum = value.system.minimumFischerMaxTime, let maximum = value.maxTime,
           maximum < minimum {
            edited.maxTime = minimum
        }
        if edited != finalTimeControl { clocks[speed] = edited }
    }

    func revertToStandardClock() {
        let speed = finalTimeControlSpeed
        previousClocks[speed] = nil
        clocks[speed] = nil
    }

    init(initialChallenge: OGSChallengeTemplate? = nil) {
        let baseChallenge = initialChallenge ?? Self.defaultChallengeTemplate
        let ruleSet = baseChallenge.game.rules
        let gameName = baseChallenge.game.name.isEmpty ? defaultGameName : baseChallenge.game.name

        let boardWidth = baseChallenge.game.width
        let boardHeight = baseChallenge.game.height
        let standardBoardSize = boardWidth == boardHeight && Self.standardSizes.contains(boardWidth)

        let timeControl = baseChallenge.game.timeControl
        let speed = timeControl.resolvedSpeed(boardWidth: boardWidth, boardHeight: boardHeight)
        let timeControlSpeed: TimeControlSpeed = speed == .correspondence ? .correspondence : .live
        let isBlitz = speed == .blitz
        let isOpen = baseChallenge.challenged == nil
        let restrictedMin = baseChallenge.game.minRank ?? -1000
        let restrictedMax = baseChallenge.game.maxRank ?? 1000
        let rankRestricted = isOpen && (restrictedMin != -1000 || restrictedMax != 1000)
        let minRank = rankRestricted ? min(max(restrictedMin, 5), 38) : 5
        let maxRank = rankRestricted ? min(max(restrictedMax, 5), 38) : 36

        self.original = baseChallenge
        self.challenger = baseChallenge.challenger
        self.gameName = gameName
        self.isPrivate = baseChallenge.game.isPrivate
        self.isRanked = baseChallenge.game.ranked
        self.boardWidth = boardWidth
        self.boardHeight = boardHeight
        self.standardBoardSize = standardBoardSize
        self.timeControlSpeed = timeControlSpeed
        self.isBlitz = isBlitz
        self.clocks = [(isBlitz ? .blitz : timeControlSpeed): timeControl]
        self.pauseOnWeekend = timeControl.pauseOnWeekends ?? true
        self.isOpen = isOpen
        self.rankRestricted = rankRestricted
        self.maxRank = maxRank
        self.minRank = minRank
        self.opponent = baseChallenge.challenged
        self.handicap = baseChallenge.game.handicap
        self.automaticColor = !baseChallenge.randomColor && baseChallenge.challengerColor == nil
        self.yourColor = baseChallenge.randomColor ? nil : (baseChallenge.challengerColor ?? .black)
        self.rulesSet = ruleSet
        self.customKomi = baseChallenge.useCustomKomi ? baseChallenge.game.komi : nil
        self.analysisDisabled = baseChallenge.game.disableAnalysis
        if isRanked { applyRankedSettings() }
    }
}
