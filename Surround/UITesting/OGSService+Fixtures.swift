//
//  OGSService+Fixtures.swift
//  Surround
//
//  Preview and deterministic UI-test fixtures for OGSService.
//

import Foundation

#if DEBUG && MAIN_APP
import SwiftUI
import UIKit
import WidgetKit
import os

private final class MessagesHistoryReplayUITestProgress: ObservableObject {
    static let shared = MessagesHistoryReplayUITestProgress()
    @Published var delivered = 0
    @Published var expected = 0
    @Published var canRelease = false
}

private struct MessagesHistoryReplayUITestModifier: ViewModifier {
    @EnvironmentObject private var ogs: OGSService
    @ObservedObject private var progress = MessagesHistoryReplayUITestProgress.shared

    func body(content: Content) -> some View {
        if SurroundUITestContract.includesMessagesIncoming {
            content.accessibilityValue(Text(verbatim: "delivered:\(progress.delivered)/\(progress.expected)"))
                .toolbar {
                    if MessagesHistoryReplayUITestGate.isHeld {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                MessagesHistoryReplayUITestGate.release(service: ogs, peerID: 765826)
                            } label: {
                                Text(verbatim: "Replay incoming")
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .disabled(!progress.canRelease)
                            .accessibilityIdentifier("test.messagesReplay.release")
                        }
                    }
                }
        } else {
            content
        }
    }
}

extension View {
    func messagesHistoryReplayUITestHarness() -> some View {
        modifier(MessagesHistoryReplayUITestModifier())
    }
}

/// Delivers an opt-in offline history only after its transcript appears.
private enum MessagesHistoryReplayUITestGate {
    static var pending = [ObjectIdentifier: [OGSPrivateMessage]]()
    static var isHeld: Bool {
        SurroundUITestContract.includesMessagesIncoming
            && ProcessInfo.processInfo.environment["SURROUND_UI_MESSAGES_REPLAY_HELD"] == "1"
    }
    private static let log = Logger(subsystem: "com.honganhkhoa.Surround.MessagesReplay", category: "offline")

    static func begin(service: OGSService, peerID: Int) {
        guard peerID == 765826,
              let messages = pending[ObjectIdentifier(service)] else { return }
        let progress = MessagesHistoryReplayUITestProgress.shared
        progress.delivered = 0
        progress.expected = messages.count
        progress.canRelease = isHeld
        if isHeld {
            log.notice("Offline history replay held; count=\(messages.count)")
            return
        }
        pending.removeValue(forKey: ObjectIdentifier(service))
        let requestedDelay = Double(ProcessInfo.processInfo.environment["SURROUND_UI_MESSAGES_REPLAY_DELAY"] ?? "") ?? 2
        schedule(messages, service: service, peerID: peerID, delay: min(60, max(0, requestedDelay)))
    }

    static func release(service: OGSService, peerID: Int) {
        guard isHeld, peerID == 765826,
              let messages = pending.removeValue(forKey: ObjectIdentifier(service)) else { return }
        MessagesHistoryReplayUITestProgress.shared.canRelease = false
        schedule(messages, service: service, peerID: peerID, delay: 0)
    }

    private static func schedule(_ messages: [OGSPrivateMessage], service: OGSService,
                                 peerID: Int, delay: Double) {
        let progress = MessagesHistoryReplayUITestProgress.shared
        log.notice("Offline history replay started; count=\(messages.count)")
        let requestedInterval = Double(ProcessInfo.processInfo.environment["SURROUND_UI_MESSAGES_REPLAY_INTERVAL"] ?? "") ?? 0.35
        let interval = min(1, max(0, requestedInterval))
        for (index, message) in messages.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + Double(index) * interval) { [weak service] in
                guard let service else { return }
                service.handlePrivateMessage(message)
                if service.privateMessagesByPeerId[peerID]?.contains(where: { $0.messageKey == message.messageKey }) == true {
                    progress.delivered += 1
                }
                log.notice("Offline history delivered index=\(index), total=\(service.privateMessagesByPeerId[peerID]?.count ?? 0)")
            }
        }
    }
}

extension OGSService {
    func beginMessagesHistoryUITestReplay(peerID: Int) {
        guard SurroundUITestContract.includesMessagesDelayedHistory
            || SurroundUITestContract.includesMessagesIncoming else { return }
        MessagesHistoryReplayUITestGate.begin(service: self, peerID: peerID)
    }
}

@MainActor
private final class MessagesLoadingUITestSearchGate: ObservableObject {
    static let shared = MessagesLoadingUITestSearchGate()
    @Published private(set) var pendingCount = 0
    private var pending = [UUID: CheckedContinuation<Void, Error>]()
    private var hasFailedSearch = false

    func waitForRelease() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending[id] = continuation
                pendingCount = pending.count
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        pendingCount = pending.count
        continuation.resume(throwing: CancellationError())
    }

    func release() {
        let continuations = Array(pending.values)
        pending.removeAll()
        pendingCount = 0
        let fails = !continuations.isEmpty && !hasFailedSearch
            && ProcessInfo.processInfo.environment["SURROUND_UI_MESSAGES_SEARCH_FAIL_ONCE"] == "1"
        if fails { hasFailedSearch = true }
        for continuation in continuations {
            if fails {
                continuation.resume(throwing: OGSServiceError.invalidJSON)
            } else {
                continuation.resume()
            }
        }
    }
}

@MainActor
func awaitMessagesSearchUITestRelease() async throws {
    guard SurroundUITestContract.includesMessagesLoading else { return }
    try await MessagesLoadingUITestSearchGate.shared.waitForRelease()
}

/// Every held player search answers, as with the row's Search button.
@MainActor
func answerHeldPlayerSearchesForUITests() {
    MessagesLoadingUITestSearchGate.shared.release()
}

private struct MessagesLoadingUITestModifier: ViewModifier {
    @EnvironmentObject private var ogs: OGSService
    @ObservedObject private var gate = MessagesLoadingUITestSearchGate.shared

    private var state: String {
        let errorCount = (ogs.friendsError == nil ? 0 : 1) + (ogs.friendInvitationsError == nil ? 0 : 1)
        return "friends:\(ogs.friendsLoading ? 1 : 0);requests:\(ogs.friendInvitationsLoading ? 1 : 0)"
            + ";errors:\(errorCount);search:\(gate.pendingCount)"
    }

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            // Every control keeps the same footprint during all fixture states.
            HStack(spacing: 4) {
                control("Read", identifier: SurroundUITestContract.AccessibilityID.messagesLoadingStartRead) {
                    ogs.applyMessagesLoadingUITestAction(.beginRead)
                }
                .accessibilityValue(Text(verbatim: state))
                control("Friends", identifier: SurroundUITestContract.AccessibilityID.messagesLoadingEndFriends) {
                    ogs.applyMessagesLoadingUITestAction(.finishFriends)
                }
                control("Requests", identifier: SurroundUITestContract.AccessibilityID.messagesLoadingEndRequests) {
                    ogs.applyMessagesLoadingUITestAction(.finishRequests)
                }
                control("Fail", identifier: SurroundUITestContract.AccessibilityID.messagesLoadingFailRead) {
                    ogs.applyMessagesLoadingUITestAction(.failRead)
                }
                control("Search", identifier: SurroundUITestContract.AccessibilityID.messagesLoadingReleaseSearch) {
                    gate.release()
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
    }

    private func control(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.caption2)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

/// Holds the first offline friendship response until a UI journey has verified
/// its navigation destination. Later responses, including Retry, run normally.
final class FriendshipResponseUITestGate: ObservableObject {
    static let shared = FriendshipResponseUITestGate()

    @Published private(set) var state = "idle"
    private var response: (() -> Void)?

    func holdIfNeeded(_ response: @escaping () -> Void) -> Bool {
        guard SurroundUITestContract.gatesFriendshipResponse, state == "idle" else { return false }
        self.response = response
        state = "held"
        return true
    }

    func release() {
        guard let response else { return }
        self.response = nil
        response()
        state = "delivered"
    }
}

private struct FriendshipResponseUITestModifier: ViewModifier {
    @ObservedObject private var gate = FriendshipResponseUITestGate.shared

    func body(content: Content) -> some View {
        if SurroundUITestContract.includesMessagesLoading {
            content.modifier(MessagesLoadingUITestModifier())
        } else if SurroundUITestContract.gatesFriendshipResponse {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                Button(action: gate.release) {
                    Text(verbatim: "Release friendship response")
                }
                    .buttonStyle(.bordered)
                    .disabled(gate.state != "held")
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.friendshipReleaseResponse)
                    .accessibilityValue(Text(verbatim: gate.state))
                    .padding(6)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        } else {
            content
        }
    }
}

extension View {
    func friendshipResponseUITestHarness() -> some View {
        modifier(FriendshipResponseUITestModifier())
    }
}

private struct AppStoreScreenshotPublicClockFixture {
    let timeControl: TimeControlSystem
    let currentPlayerTime: ThinkingTime
    let opponentTime: ThinkingTime

    private init(
        timeControl: TimeControlSystem,
        currentPlayerTime: ThinkingTime,
        opponentTime: ThinkingTime
    ) {
        precondition(
            (currentPlayerTime.timeLeft ?? 0) > 0
                && (opponentTime.timeLeft ?? 0) > 0,
            "Public-game screenshot clocks must show playable time remaining."
        )
        self.timeControl = timeControl
        self.currentPlayerTime = currentPlayerTime
        self.opponentTime = opponentTime
    }

    static func byoYomi(
        mainTime: Int,
        periods: Int,
        periodTime: Int,
        currentMainTimeLeft: Int,
        currentPeriodsLeft: Int,
        currentPeriodTimeLeft: Int,
        opponentMainTimeLeft: Int,
        opponentPeriodsLeft: Int,
        opponentPeriodTimeLeft: Int
    ) -> Self {
        precondition(mainTime >= 0 && periods > 0 && periodTime > 0)

        func thinkingTime(
            mainTimeLeft: Int,
            periodsLeft: Int,
            periodTimeLeft: Int
        ) -> ThinkingTime {
            precondition(
                mainTimeLeft >= 0
                    && mainTimeLeft <= mainTime
                    && periodsLeft > 0
                    && periodsLeft <= periods
                    && periodTimeLeft > 0
                    && periodTimeLeft <= periodTime
            )
            return ThinkingTime(
                thinkingTime: Double(mainTimeLeft),
                thinkingTimeLeft: Double(mainTimeLeft),
                periods: mainTimeLeft > 0 ? periods : periodsLeft,
                periodsLeft: periodsLeft,
                periodTime: Double(periodTime),
                periodTimeLeft: Double(periodTimeLeft)
            )
        }

        return Self(
            timeControl: .ByoYomi(
                mainTime: mainTime,
                periods: periods,
                periodTime: periodTime
            ),
            currentPlayerTime: thinkingTime(
                mainTimeLeft: currentMainTimeLeft,
                periodsLeft: currentPeriodsLeft,
                periodTimeLeft: currentPeriodTimeLeft
            ),
            opponentTime: thinkingTime(
                mainTimeLeft: opponentMainTimeLeft,
                periodsLeft: opponentPeriodsLeft,
                periodTimeLeft: opponentPeriodTimeLeft
            )
        )
    }

    static func fischer(
        initialTime: Int,
        timeIncrement: Int,
        maxTime: Int,
        currentTimeLeft: Int,
        opponentTimeLeft: Int
    ) -> Self {
        precondition(
            initialTime > 0
                && timeIncrement > 0
                && maxTime >= initialTime
                && currentTimeLeft > 0
                && currentTimeLeft <= maxTime
                && opponentTimeLeft > 0
                && opponentTimeLeft <= maxTime
        )
        return Self(
            timeControl: .Fischer(
                initialTime: initialTime,
                timeIncrement: timeIncrement,
                maxTime: maxTime
            ),
            currentPlayerTime: ThinkingTime(
                thinkingTime: Double(currentTimeLeft),
                thinkingTimeLeft: Double(currentTimeLeft)
            ),
            opponentTime: ThinkingTime(
                thinkingTime: Double(opponentTimeLeft),
                thinkingTimeLeft: Double(opponentTimeLeft)
            )
        )
    }

    static func canadian(
        mainTime: Int,
        periodTime: Int,
        stonesPerPeriod: Int,
        currentMainTimeLeft: Int,
        currentBlockTimeLeft: Int,
        currentMovesLeft: Int,
        opponentMainTimeLeft: Int,
        opponentBlockTimeLeft: Int,
        opponentMovesLeft: Int
    ) -> Self {
        precondition(mainTime >= 0 && periodTime > 0 && stonesPerPeriod > 0)

        func thinkingTime(
            mainTimeLeft: Int,
            blockTimeLeft: Int,
            movesLeft: Int
        ) -> ThinkingTime {
            precondition(
                mainTimeLeft >= 0
                    && mainTimeLeft <= mainTime
                    && blockTimeLeft > 0
                    && blockTimeLeft <= periodTime
                    && movesLeft > 0
                    && movesLeft <= stonesPerPeriod
            )
            return ThinkingTime(
                thinkingTime: Double(mainTimeLeft),
                thinkingTimeLeft: Double(mainTimeLeft),
                movesLeft: movesLeft,
                blockTime: Double(blockTimeLeft),
                blockTimeLeft: Double(blockTimeLeft)
            )
        }

        return Self(
            timeControl: .Canadian(
                mainTime: mainTime,
                periodTime: periodTime,
                stonesPerPeriod: stonesPerPeriod
            ),
            currentPlayerTime: thinkingTime(
                mainTimeLeft: currentMainTimeLeft,
                blockTimeLeft: currentBlockTimeLeft,
                movesLeft: currentMovesLeft
            ),
            opponentTime: thinkingTime(
                mainTimeLeft: opponentMainTimeLeft,
                blockTimeLeft: opponentBlockTimeLeft,
                movesLeft: opponentMovesLeft
            )
        )
    }

    static func simple(
        perMove: Int,
        currentTimeLeft: Int
    ) -> Self {
        precondition(
            perMove > 0
                && currentTimeLeft > 0
                && currentTimeLeft <= perMove
        )
        return Self(
            timeControl: .Simple(perMove: perMove),
            currentPlayerTime: ThinkingTime(
                thinkingTime: Double(currentTimeLeft),
                thinkingTimeLeft: Double(currentTimeLeft)
            ),
            opponentTime: ThinkingTime(
                thinkingTime: Double(perMove),
                thinkingTimeLeft: Double(perMove)
            )
        )
    }

    static func absolute(
        totalTime: Int,
        currentTimeLeft: Int,
        opponentTimeLeft: Int
    ) -> Self {
        precondition(
            totalTime > 0
                && currentTimeLeft > 0
                && currentTimeLeft <= totalTime
                && opponentTimeLeft > 0
                && opponentTimeLeft <= totalTime
        )
        return Self(
            timeControl: .Absolute(totalTime: totalTime),
            currentPlayerTime: ThinkingTime(
                thinkingTime: Double(currentTimeLeft),
                thinkingTimeLeft: Double(currentTimeLeft)
            ),
            opponentTime: ThinkingTime(
                thinkingTime: Double(opponentTimeLeft),
                thinkingTimeLeft: Double(opponentTimeLeft)
            )
        )
    }
}

private struct AppStoreScreenshotActiveClockFixture {
    let timeControl: TimeControlSystem
    let blackTimeRemaining: Int
    let whiteTimeRemaining: Int

    init(
        timeControl: TimeControlSystem,
        blackTimeRemaining: Int,
        whiteTimeRemaining: Int
    ) {
        let maximumTime: Int
        switch timeControl {
        case .Simple(let perMove): maximumTime = perMove
        case .Fischer(_, _, let maxTime): maximumTime = maxTime
        default:
            preconditionFailure("Active-game screenshot clocks require Simple or Fischer timing.")
        }
        precondition(maximumTime > 0)
        precondition(
            (1..<maximumTime).contains(blackTimeRemaining)
                && (1..<maximumTime).contains(whiteTimeRemaining),
            "Active-game clocks must have believable partial time remaining."
        )
        precondition(
            blackTimeRemaining != whiteTimeRemaining
                && !blackTimeRemaining.isMultiple(of: 3_600)
                && !whiteTimeRemaining.isMultiple(of: 3_600),
            "Active-game screenshot clocks must use distinct, non-round times."
        )
        self.timeControl = timeControl
        self.blackTimeRemaining = blackTimeRemaining
        self.whiteTimeRemaining = whiteTimeRemaining
    }

    func timeRemaining(for color: StoneColor) -> Int {
        color == .black ? blackTimeRemaining : whiteTimeRemaining
    }
}

/// Public OGS game data used only by the deterministic App Store screenshot
/// journey. The coordinate sequences come from `/api/v1/games/{id}/`; keeping
/// them in the app bundle makes screenshot capture fully offline and stable.
private struct AppStoreScreenshotProfileGame {
    let id: Int
    let sourceMoveCount: Int
    let gameName: String
    let blackPlayer: OGSUser
    let whitePlayer: OGSUser
    let outcome: String
    let winnerID: Int
    let rules: OGSRule
    let komi: Double
    let handicap: Int
    private let movesJSON: String

    init(
        id: Int,
        sourceMoveCount: Int,
        gameName: String,
        blackPlayer: OGSUser,
        whitePlayer: OGSUser,
        outcome: String,
        winnerID: Int,
        rules: OGSRule = .japanese,
        komi: Double = 6.5,
        handicap: Int = 0,
        movesJSON: String
    ) {
        self.id = id
        self.sourceMoveCount = sourceMoveCount
        self.gameName = gameName
        self.blackPlayer = blackPlayer
        self.whitePlayer = whitePlayer
        self.outcome = outcome
        self.winnerID = winnerID
        self.rules = rules
        self.komi = komi
        self.handicap = handicap
        self.movesJSON = movesJSON

        if gameName.contains(" vs ") {
            precondition(
                gameName.hasSuffix(
                    "(\(whitePlayer.username) vs \(blackPlayer.username))"
                ),
                "Fixture matchup titles must use their generated player usernames."
            )
        }
    }

    var moves: [OGSMove] {
        let moves = try! JSONDecoder().decode(
            [OGSMove].self,
            from: Data(movesJSON.utf8)
        )
        precondition(
            sourceMoveCount > 100 && moves.count <= sourceMoveCount,
            "App Store fixtures must come from profile games with more than 100 moves."
        )
        return moves
    }

    func widgetGameJSON(
        clock: AppStoreScreenshotActiveClockFixture,
        currentPlayerID: Int,
        now: Date
    ) -> [String: Any] {
        precondition(
            currentPlayerID == blackPlayer.id
                || currentPlayerID == whitePlayer.id
        )

        guard let templateURL = Bundle.main.url(
            forResource: "game-26268404",
            withExtension: "json"
        ),
        let templateData = try? Data(contentsOf: templateURL),
        var gameJSON = try? JSONSerialization.jsonObject(
            with: templateData
        ) as? [String: Any] else {
            preconditionFailure(
                "The bundled widget screenshot template could not be loaded."
            )
        }

        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase

        func jsonObject<Value: Encodable>(
            _ value: Value
        ) -> Any {
            let data = try! encoder.encode(value)
            return try! JSONSerialization.jsonObject(with: data)
        }

        gameJSON["game_id"] = id
        gameJSON["game_name"] = gameName
        gameJSON["black_player_id"] = blackPlayer.id
        gameJSON["white_player_id"] = whitePlayer.id
        gameJSON["players"] = jsonObject(
            OGSGame.Players(
                black: blackPlayer,
                white: whitePlayer
            )
        )
        gameJSON["width"] = 19
        gameJSON["height"] = 19
        gameJSON["handicap"] = handicap
        gameJSON["initial_player"] = "black"
        gameJSON["initial_state"] = [
            "black": "",
            "white": "",
        ]
        gameJSON["komi"] = komi
        gameJSON["ranked"] = true
        gameJSON["rules"] = rules.rawValue
        gameJSON["moves"] = try! JSONSerialization.jsonObject(
            with: Data(movesJSON.utf8)
        )
        gameJSON["phase"] = "play"
        gameJSON.removeValue(forKey: "outcome")
        gameJSON.removeValue(forKey: "winner")
        gameJSON.removeValue(forKey: "removed")
        gameJSON.removeValue(forKey: "score")
        gameJSON.removeValue(forKey: "undo_requested")
        gameJSON.removeValue(forKey: "auto_scoring_done")

        gameJSON["time_control"] = jsonObject(
            clock.timeControl.timeControlObject
        )

        let nowMilliseconds = now.timeIntervalSince1970 * 1_000
        let currentPlayerColor: StoneColor =
            currentPlayerID == blackPlayer.id ? .black : .white
        let currentPlayerTimeRemaining = clock.timeRemaining(
            for: currentPlayerColor
        )
        gameJSON["clock"] = [
            "game_id": id,
            "current_player": currentPlayerID,
            "black_player_id": blackPlayer.id,
            "white_player_id": whitePlayer.id,
            "last_move": nowMilliseconds,
            "expiration": nowMilliseconds
                + Double(currentPlayerTimeRemaining) * 1_000,
            "black_time": [
                "thinking_time": Double(clock.blackTimeRemaining),
            ],
            "white_time": [
                "thinking_time": Double(clock.whiteTimeRemaining),
            ],
            "start_mode": false,
        ]

        let validationData = try! JSONSerialization.data(
            withJSONObject: gameJSON
        )
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        _ = try! decoder.decode(OGSGame.self, from: validationData)

        return gameJSON
    }
}

private enum AppStoreScreenshotProfileData {
    static let profileOwner = OGSUser(
        username: "JuniperStone",
        id: 314_459,
        ranking: 28.232_738_093_057_69,
        uiClass: "supporter",
        country: "un",
        professional: false
    )

    private static let copperKoi = OGSUser(
        username: "CopperKoi",
        id: 429_553,
        ranking: 26.913_257_538_591_022,
        country: "zz",
        professional: false
    )

    private static let cobaltFox = OGSUser(
        username: "CobaltFox",
        id: 884_985,
        ranking: 31.788_511_974_807_587,
        country: "us",
        professional: false
    )

    private static let indigoCrane = OGSUser(
        username: "IndigoCrane",
        id: 851_011,
        ranking: 28.105_412_404_704_705,
        country: "un",
        professional: false
    )

    private static let mapleRidge = OGSUser(
        username: "MapleRidge",
        id: 851_012,
        ranking: 27.088_590_439_774_116,
        country: "un",
        professional: false
    )

    private static let cedarWave = OGSUser(
        username: "CedarWave",
        id: 851_001,
        ranking: 25.629_229_229_465_31,
        country: "un",
        professional: false
    )

    private static let jadeLantern = OGSUser(
        username: "JadeLantern",
        id: 851_002,
        ranking: 30.959_438_736_382_154,
        country: "un",
        professional: false
    )

    private static let harborMist = OGSUser(
        username: "HarborMist",
        id: 851_003,
        ranking: 30.953_150_119_443_812,
        country: "un",
        professional: false
    )

    private static let cloudGarden = OGSUser(
        username: "CloudGarden",
        id: 851_004,
        ranking: 23.576_388_538_391_73,
        country: "un",
        professional: false
    )

    private static let silverBamboo = OGSUser(
        username: "SilverBamboo",
        id: 851_005,
        ranking: 17.849_721_836_292_12,
        country: "un",
        professional: false
    )

    private static let quietPine = OGSUser(
        username: "QuietPine",
        id: 851_006,
        ranking: 25.887_438_469_018_903,
        country: "un",
        professional: false
    )

    private static let moonBridge = OGSUser(
        username: "MoonBridge",
        id: 851_007,
        ranking: 27.627_465_096_090_138,
        country: "un",
        professional: false
    )

    private static let autumnPath = OGSUser(
        username: "AutumnPath",
        id: 851_008,
        ranking: 28.713_405_218_456_16,
        country: "un",
        professional: false
    )

    private static let amberKite = OGSUser(
        username: "AmberKite",
        id: 851_009,
        ranking: 30.809_786_803_592_292,
        country: "un",
        professional: false
    )

    private static let riverStone = OGSUser(
        username: "RiverStone",
        id: 851_010,
        ranking: 28.780_294_961_695_336,
        country: "un",
        professional: false
    )

    static var messagesMarketingFriends: [OGSUser] {
        [cedarWave, jadeLantern, harborMist, quietPine]
    }

    private static func matchupTitle(
        _ title: String,
        whitePlayer: OGSUser,
        blackPlayer: OGSUser
    ) -> String {
        "\(title) (\(whitePlayer.username) vs \(blackPlayer.username))"
    }

    /// Game 68301595 has 145 moves. The active fixture intentionally keeps
    /// only its first 101 moves.
    static let copperKoiOpening = AppStoreScreenshotProfileGame(
        id: 68_301_595,
        sourceMoveCount: 145,
        gameName: matchupTitle(
            "Tournament Game: Through the Years: Long Correspondence (59567) R:2",
            whitePlayer: copperKoi,
            blackPlayer: profileOwner
        ),
        blackPlayer: profileOwner,
        whitePlayer: copperKoi,
        outcome: "Resignation",
        winnerID: profileOwner.id,
        movesJSON: #"""
        [
          [15,3],[3,15],[16,15],[3,3],[13,16],[16,2],[16,3],[15,2],
          [14,2],[14,1],[13,2],[13,1],[12,2],[12,1],[11,2],[15,9],
          [15,7],[15,15],[15,16],[16,14],[17,15],[15,14],[16,11],[15,11],
          [16,10],[15,10],[16,9],[15,8],[16,8],[14,7],[14,6],[15,6],
          [16,7],[13,6],[14,5],[13,8],[2,13],[2,14],[3,13],[5,15],
          [3,9],[1,11],[1,12],[3,11],[5,12],[5,11],[6,11],[5,10],
          [6,13],[8,16],[2,5],[2,3],[6,2],[5,2],[5,3],[4,2],
          [6,3],[6,10],[7,11],[5,7],[4,8],[5,8],[8,9],[4,7],
          [3,7],[4,5],[4,4],[3,6],[2,6],[2,7],[3,8],[1,7],
          [1,8],[2,8],[2,9],[1,9],[1,10],[0,8],[2,11],[3,10],
          [2,10],[1,6],[1,5],[0,6],[3,4],[8,6],[8,4],[10,6],
          [6,6],[6,7],[7,6],[7,7],[8,7],[8,8],[9,7],[9,8],
          [9,6],[10,7],[9,5],[10,9],[2,16]
        ]
        """#
    )

    /// Game 62050416 has 215 moves. The active fixture intentionally keeps
    /// only its first 60 moves.
    static let cobaltFoxOpening = AppStoreScreenshotProfileGame(
        id: 62_050_416,
        sourceMoveCount: 215,
        gameName: matchupTitle(
            "Tournament Game: Correspondence 19x19 RoundRobin 2024-02-29 19:00 (113340) R:1",
            whitePlayer: profileOwner,
            blackPlayer: cobaltFox
        ),
        blackPlayer: cobaltFox,
        whitePlayer: profileOwner,
        outcome: "Resignation",
        winnerID: cobaltFox.id,
        movesJSON: #"""
        [
          [16,3],[3,3],[16,15],[3,16],[3,14],[2,14],[2,13],[2,15],
          [3,13],[5,16],[3,9],[14,15],[14,16],[13,16],[15,16],[13,15],
          [16,13],[9,15],[2,5],[5,2],[13,2],[16,8],[16,6],[16,11],
          [1,3],[2,2],[4,5],[9,3],[9,1],[11,2],[11,1],[12,1],
          [10,2],[12,2],[10,3],[15,2],[15,3],[14,2],[14,3],[13,1],
          [13,3],[16,2],[17,2],[17,1],[17,3],[18,1],[1,2],[1,1],
          [2,3],[3,2],[0,1],[3,4],[3,5],[3,11],[2,11],[2,10],
          [3,10],[2,12],[1,11],[1,12]
        ]
        """#
    )

    /// Game 18759438 has 257 moves. The active fixture intentionally keeps
    /// only its first 61 moves.
    static let indigoCraneOpening = AppStoreScreenshotProfileGame(
        id: 18_759_438,
        sourceMoveCount: 257,
        gameName: matchupTitle(
            "Tournament Game: 1st 3 Kyu to 3 Dan Tournament (50283) R:1",
            whitePlayer: profileOwner,
            blackPlayer: indigoCrane
        ),
        blackPlayer: indigoCrane,
        whitePlayer: profileOwner,
        outcome: "56.5 points",
        winnerID: profileOwner.id,
        rules: .korean,
        movesJSON: #"""
        [
          [15,3],[15,15],[2,3],[3,15],[4,2],[3,9],[16,9],[16,2],
          [16,3],[15,2],[14,2],[14,1],[13,1],[13,2],[14,3],[12,1],
          [15,1],[13,0],[16,1],[9,2],[9,15],[5,16],[13,16],[16,13],
          [16,16],[15,16],[15,17],[14,17],[16,17],[13,17],[12,16],[12,17],
          [11,16],[14,16],[17,14],[12,14],[11,17],[15,8],[16,8],[15,6],
          [16,7],[15,7],[16,6],[8,17],[11,13],[11,14],[10,14],[10,13],
          [9,13],[10,12],[9,12],[10,11],[9,11],[12,12],[10,10],[10,15],
          [9,16],[9,14],[8,14],[10,14],[7,15]
        ]
        """#
    )

    /// Game 25089235 has 174 moves. The active and widget fixtures
    /// intentionally keep only its first 68 moves.
    static let mapleRidgeOpening = AppStoreScreenshotProfileGame(
        id: SurroundUITestContract.compatibilityWidgetGameID,
        sourceMoveCount: 174,
        gameName: matchupTitle(
            "Tournament Game: Through the Years: Long Correspondence (59567) R:1",
            whitePlayer: mapleRidge,
            blackPlayer: profileOwner
        ),
        blackPlayer: profileOwner,
        whitePlayer: mapleRidge,
        outcome: "Resignation",
        winnerID: mapleRidge.id,
        movesJSON: #"""
        [
          [15,3],[3,15],[15,16],[3,2],[5,16],[2,13],[9,15],[16,2],
          [16,3],[15,2],[14,2],[14,1],[13,2],[13,1],[12,2],[12,1],
          [11,2],[16,13],[16,9],[16,16],[16,15],[15,15],[17,15],[17,16],
          [15,14],[14,15],[16,14],[14,16],[14,12],[14,14],[15,13],[15,8],
          [15,9],[13,8],[14,7],[14,8],[15,7],[16,8],[11,8],[13,10],
          [14,10],[11,9],[10,9],[11,10],[12,7],[12,8],[11,7],[12,12],
          [13,11],[12,11],[13,9],[14,9],[12,10],[12,9],[13,10],[9,11],
          [3,4],[2,4],[2,5],[2,3],[3,5],[5,2],[3,9],[7,16],
          [7,15],[8,16],[8,15],[6,16]
        ]
        """#
    )

    /// Complete 221-move scored win from profile game 68301601.
    static let cedarWaveFinished = AppStoreScreenshotProfileGame(
        id: 68_301_601,
        sourceMoveCount: 221,
        gameName: matchupTitle(
            "Tournament Game: Through the Years: Long Correspondence (59567) R:2",
            whitePlayer: profileOwner,
            blackPlayer: cedarWave
        ),
        blackPlayer: cedarWave,
        whitePlayer: profileOwner,
        outcome: "8.5 points",
        winnerID: profileOwner.id,
        movesJSON: #"""
        [
          [15,3],[3,3],[2,16],[15,15],[16,13],[13,16],[5,2],[2,5],
          [9,9],[7,2],[5,4],[13,2],[16,5],[10,2],[3,1],[2,2],
          [5,6],[16,11],[14,13],[14,11],[12,13],[16,8],[15,1],[9,15],
          [7,15],[9,13],[11,16],[3,14],[4,15],[4,14],[1,14],[5,15],
          [6,16],[5,16],[7,13],[8,16],[6,15],[6,14],[7,14],[11,15],
          [12,15],[12,16],[10,14],[10,15],[9,14],[3,16],[2,15],[3,15],
          [2,12],[2,8],[2,10],[2,17],[1,17],[2,1],[4,2],[16,14],
          [16,12],[14,1],[16,2],[17,11],[17,14],[17,15],[15,14],[16,15],
          [14,15],[14,16],[13,15],[7,17],[6,17],[5,17],[6,18],[3,17],
          [1,18],[2,18],[11,14],[12,11],[9,3],[9,2],[7,3],[8,3],
          [8,4],[8,2],[9,4],[11,4],[11,5],[12,5],[11,6],[12,6],
          [11,7],[13,8],[12,7],[13,7],[13,6],[13,5],[14,6],[15,7],
          [14,5],[12,4],[4,8],[3,9],[5,10],[5,12],[6,12],[8,11],
          [10,11],[11,9],[10,8],[11,12],[10,12],[10,13],[11,13],[10,10],
          [9,10],[9,11],[11,10],[12,10],[10,9],[10,4],[10,5],[6,3],
          [7,4],[6,2],[4,4],[6,4],[6,5],[15,12],[14,12],[15,11],
          [15,13],[1,9],[1,10],[4,9],[5,9],[17,13],[17,12],[18,14],
          [9,17],[8,17],[8,18],[7,18],[9,16],[8,15],[10,16],[11,17],
          [2,9],[3,8],[4,7],[3,6],[17,7],[17,8],[16,6],[5,1],
          [4,1],[6,1],[14,2],[13,1],[13,3],[12,3],[13,4],[11,8],
          [9,7],[2,13],[1,13],[3,12],[3,11],[6,13],[5,11],[4,12],
          [3,10],[9,18],[8,14],[1,8],[3,4],[2,4],[3,7],[2,7],
          [4,6],[11,11],[10,10],[18,12],[2,0],[1,0],[3,0],[1,1],
          [3,5],[2,6],[10,3],[11,3],[14,0],[11,2],[13,0],[12,0],
          [15,0],[12,1],[14,7],[14,8],[12,8],[12,9],[5,18],[4,18],
          [16,7],[2,14],[15,6],[15,8],[0,9],[0,8],[0,10],[18,7],
          [18,6],[18,8],[13,12],[13,11],[5,0],[6,0],[4,0],[3,2],
          [12,12],[10,17],[4,11],[-1,-1],[-1,-1]
        ]
        """#
    )

    /// Complete 245-move scored loss from profile game 25089254.
    static let jadeLanternFinished = AppStoreScreenshotProfileGame(
        id: 25_089_254,
        sourceMoveCount: 245,
        gameName: matchupTitle(
            "Tournament Game: Through the Years: Long Correspondence (59567) R:1",
            whitePlayer: jadeLantern,
            blackPlayer: profileOwner
        ),
        blackPlayer: profileOwner,
        whitePlayer: jadeLantern,
        outcome: "4.5 points",
        winnerID: jadeLantern.id,
        movesJSON: #"""
        [
          [15,3],[3,15],[15,16],[3,3],[5,16],[2,13],[9,15],[16,14],
          [15,11],[17,16],[16,16],[17,17],[14,14],[17,11],[3,12],[2,12],
          [2,2],[2,3],[3,2],[4,2],[4,1],[5,2],[5,1],[6,2],
          [1,3],[1,4],[1,2],[2,4],[3,9],[3,11],[4,12],[4,11],
          [5,12],[5,11],[4,4],[3,7],[4,7],[4,8],[5,7],[3,8],
          [6,11],[6,10],[7,11],[7,10],[5,8],[5,9],[9,7],[8,11],
          [7,13],[9,9],[4,3],[6,4],[3,6],[2,6],[2,7],[2,8],
          [2,5],[1,6],[3,5],[1,5],[9,3],[5,5],[4,6],[7,7],
          [7,8],[8,8],[8,7],[6,6],[10,9],[9,10],[13,2],[16,9],
          [2,16],[2,15],[3,16],[5,15],[4,15],[4,14],[4,16],[6,14],
          [6,15],[5,14],[6,12],[7,14],[8,14],[7,15],[6,16],[17,3],
          [16,2],[17,2],[17,1],[16,3],[16,1],[15,4],[14,4],[14,3],
          [15,2],[14,5],[13,4],[15,5],[17,12],[17,13],[16,12],[18,12],
          [16,13],[17,14],[15,7],[16,7],[16,6],[15,6],[16,8],[17,7],
          [15,8],[17,8],[16,10],[17,10],[15,9],[17,9],[1,15],[2,14],
          [9,8],[8,9],[11,11],[10,11],[10,12],[9,12],[9,13],[11,12],
          [10,13],[11,10],[12,11],[11,9],[10,8],[10,10],[8,12],[8,6],
          [9,6],[8,5],[9,5],[8,4],[8,2],[6,1],[12,6],[14,18],
          [14,17],[15,18],[13,18],[16,17],[13,17],[5,0],[3,0],[9,4],
          [10,4],[13,5],[12,5],[14,7],[1,14],[1,13],[7,1],[7,2],
          [15,14],[7,16],[9,17],[0,14],[0,16],[8,3],[9,2],[11,8],
          [11,7],[7,17],[6,17],[16,15],[15,17],[16,18],[13,9],[14,8],
          [14,9],[8,1],[9,1],[7,0],[18,2],[18,3],[18,1],[16,4],
          [13,6],[14,6],[9,0],[15,15],[14,15],[12,10],[13,10],[12,7],
          [13,7],[12,8],[11,6],[6,18],[5,18],[7,18],[8,0],[6,0],
          [1,1],[4,0],[3,1],[9,18],[10,18],[8,18],[8,16],[0,3],
          [0,2],[0,4],[16,11],[6,13],[9,11],[8,10],[9,12],[10,17],
          [11,18],[8,17],[9,16],[0,13],[7,1],[0,15],[1,16],[8,1],
          [3,13],[3,14],[7,1],[11,17],[12,18],[8,1],[18,13],[18,14],
          [7,1],[12,4],[13,3],[8,1],[18,11],[18,10],[7,1],[2,11],
          [8,1],[13,8],[7,12],[-1,-1],[-1,-1]
        ]
        """#
    )

    static let harborMistFinished = AppStoreScreenshotProfileGame(
        id: 68_301_602,
        sourceMoveCount: 226,
        gameName: matchupTitle(
            "Tournament Game: Through the Years: Long Correspondence (59567) R:2",
            whitePlayer: harborMist,
            blackPlayer: profileOwner
        ),
        blackPlayer: profileOwner,
        whitePlayer: harborMist,
        outcome: "Resignation",
        winnerID: harborMist.id,
        movesJSON: #"""
        [[15,3],[3,15],[16,15],[3,2],[3,4],[2,4],[2,5],[2,3],[3,5],[5,2],[3,9],[14,16],[15,16],[14,15],[15,13],[10,15],[5,16],[4,16],[5,15],[2,13],[16,5],[16,11],[16,12],[15,11],[16,8],[14,13],[14,12],[15,14],[16,14],[15,12],[16,13],[13,12],[10,2],[7,15],[5,13],[2,11],[2,10],[3,11],[7,17],[5,17],[8,16],[8,15],[10,17],[9,16],[6,17],[4,17],[9,17],[6,12],[5,12],[5,11],[6,11],[4,11],[7,16],[7,12],[14,2],[2,8],[1,10],[3,8],[4,9],[5,7],[6,4],[5,5],[5,4],[7,3],[7,4],[7,6],[8,3],[7,2],[6,9],[8,9],[8,10],[7,10],[7,9],[8,8],[7,11],[9,10],[8,11],[5,10],[6,10],[5,9],[4,8],[4,7],[3,7],[2,7],[3,6],[5,8],[1,6],[2,9],[3,10],[1,9],[0,9],[0,8],[0,10],[1,7],[0,6],[1,11],[0,7],[0,11],[1,8],[15,17],[2,6],[16,17],[17,11],[17,10],[17,12],[16,9],[15,8],[17,16],[17,15],[18,13],[13,8],[17,8],[17,7],[18,7],[18,6],[18,8],[17,6],[13,10],[9,11],[10,10],[9,14],[9,15],[8,13],[6,14],[5,14],[6,15],[13,17],[12,16],[12,17],[14,17],[13,13],[14,11],[6,16],[11,16],[13,14],[14,14],[11,14],[11,17],[8,18],[10,18],[6,18],[10,13],[8,12],[6,13],[10,14],[10,11],[10,8],[9,6],[10,6],[9,5],[10,5],[9,4],[1,2],[1,3],[2,2],[3,3],[3,1],[4,1],[1,1],[2,0],[3,0],[0,2],[0,1],[1,0],[0,3],[0,4],[4,3],[4,2],[8,1],[7,1],[6,1],[5,3],[4,4],[4,0],[2,1],[0,2],[11,15],[10,16],[0,3],[8,2],[9,1],[9,3],[8,4],[9,2],[6,6],[6,5],[7,5],[6,7],[8,6],[7,7],[9,7],[8,7],[8,5],[9,8],[10,7],[11,4],[11,3],[10,4],[12,4],[12,5],[13,4],[11,5],[12,7],[0,2],[11,12],[10,12],[0,3],[12,15],[7,0],[0,2],[18,14],[17,13],[0,3],[11,18],[9,18],[0,2],[18,10],[17,9],[0,3],[6,0],[5,0],[0,2],[13,15],[13,16],[0,3],[6,2]]
        """#
    )

    static let friendlyFinished = AppStoreScreenshotProfileGame(
        id: 67_811_158,
        sourceMoveCount: 151,
        gameName: "Friendly Match",
        blackPlayer: cloudGarden,
        whitePlayer: profileOwner,
        outcome: "Resignation",
        winnerID: profileOwner.id,
        movesJSON: #"""
        [[13,2],[16,5],[5,2],[8,2],[2,2],[2,3],[3,2],[5,3],[4,3],[4,4],[4,2],[5,4],[3,9],[2,13],[2,5],[1,3],[3,6],[3,4],[1,2],[11,2],[16,16],[16,15],[15,16],[14,15],[13,17],[15,11],[16,2],[15,2],[15,1],[14,1],[16,1],[14,2],[17,4],[17,5],[16,4],[15,5],[9,15],[6,16],[12,15],[13,3],[15,8],[14,9],[14,8],[13,8],[13,7],[12,8],[12,7],[11,8],[9,3],[11,7],[12,5],[11,6],[12,3],[12,2],[13,4],[13,1],[15,4],[14,4],[14,5],[17,3],[16,3],[17,8],[16,9],[14,6],[13,5],[14,7],[15,6],[15,7],[16,7],[11,3],[8,3],[9,2],[7,3],[7,2],[7,6],[5,6],[7,8],[5,8],[7,10],[4,9],[2,10],[4,10],[3,12],[2,12],[4,7],[5,7],[4,8],[3,10],[2,9],[7,9],[6,9],[8,9],[6,8],[5,9],[6,10],[4,12],[7,14],[17,10],[17,7],[17,9],[13,6],[13,16],[12,16],[14,17],[14,16],[13,15],[15,17],[12,14],[17,15],[17,14],[17,16],[11,14],[11,17],[9,13],[2,16],[3,16],[3,17],[4,17],[1,17],[3,18],[2,18],[2,17],[14,10],[15,9],[3,17],[1,1],[0,3],[2,17],[15,10],[13,9],[3,17],[18,7],[18,6],[2,17],[6,5],[4,6],[3,17],[8,7],[7,7],[2,17],[17,13],[16,13],[3,17],[17,6],[18,8],[2,17],[18,14],[1,18],[16,14],[15,13],[16,10]]
        """#
    )

    static let silverBambooFinished = AppStoreScreenshotProfileGame(
        id: 62_050_423,
        sourceMoveCount: 193,
        gameName: matchupTitle(
            "Tournament Game: Correspondence 19x19 RoundRobin 2024-02-29 19:00 (113340) R:1",
            whitePlayer: silverBamboo,
            blackPlayer: profileOwner
        ),
        blackPlayer: profileOwner,
        whitePlayer: silverBamboo,
        outcome: "154.5 points",
        winnerID: profileOwner.id,
        movesJSON: #"""
        [[15,3],[3,15],[16,15],[3,2],[14,16],[2,4],[2,13],[5,16],[2,9],[13,2],[16,5],[15,1],[16,2],[9,2],[15,9],[9,15],[12,3],[12,2],[11,3],[10,2],[16,1],[15,0],[1,15],[2,16],[1,16],[2,17],[11,9],[16,13],[16,11],[14,13],[11,15],[12,12],[10,13],[13,10],[13,9],[14,10],[14,9],[15,11],[15,10],[15,12],[7,16],[7,15],[9,16],[10,15],[10,16],[10,12],[8,15],[10,14],[11,14],[9,14],[8,14],[9,13],[11,13],[11,11],[9,12],[8,13],[7,14],[8,12],[9,11],[8,11],[9,10],[8,10],[8,9],[7,9],[8,8],[7,8],[7,10],[6,11],[6,10],[6,13],[5,11],[6,14],[6,15],[5,15],[6,12],[7,12],[7,11],[7,13],[5,14],[6,16],[5,13],[7,17],[8,17],[7,18],[8,18],[5,17],[12,10],[12,11],[13,13],[13,12],[14,11],[13,11],[15,14],[15,13],[17,12],[17,13],[7,7],[6,8],[6,7],[2,7],[4,8],[4,6],[6,3],[6,2],[7,2],[6,1],[7,1],[9,1],[5,3],[5,2],[4,2],[4,1],[4,3],[3,3],[6,0],[5,1],[1,8],[1,7],[1,17],[2,18],[9,4],[14,4],[14,3],[13,3],[13,4],[8,3],[7,3],[8,4],[8,5],[7,4],[5,5],[5,6],[6,5],[5,7],[5,8],[6,6],[7,5],[7,6],[6,9],[12,4],[13,5],[11,4],[11,5],[10,4],[10,5],[9,3],[9,5],[8,6],[9,6],[8,7],[9,7],[4,5],[12,5],[10,3],[14,2],[14,1],[3,7],[3,6],[2,8],[4,7],[3,8],[5,0],[7,0],[2,1],[3,14],[4,15],[16,0],[5,4],[6,4],[4,4],[0,7],[0,6],[1,6],[2,6],[0,5],[1,5],[0,6],[0,4],[0,8],[8,0],[8,1],[9,0],[15,2],[12,1],[1,18],[4,14],[4,13],[2,14],[3,13],[2,15],[1,14],[-1,-1],[-1,-1]]
        """#
    )

    static let quietPineFinished = AppStoreScreenshotProfileGame(
        id: 25_089_220,
        sourceMoveCount: 231,
        gameName: matchupTitle(
            "Tournament Game: Through the Years: Long Correspondence (59567) R:1",
            whitePlayer: profileOwner,
            blackPlayer: quietPine
        ),
        blackPlayer: quietPine,
        whitePlayer: profileOwner,
        outcome: "Resignation",
        winnerID: profileOwner.id,
        movesJSON: #"""
        [[15,3],[3,3],[14,16],[3,15],[5,16],[2,13],[9,15],[16,5],[13,2],[16,9],[17,3],[16,15],[16,13],[15,14],[17,16],[16,16],[17,15],[15,13],[16,17],[16,12],[17,14],[15,17],[17,17],[14,17],[2,16],[3,16],[3,17],[4,17],[2,17],[4,16],[1,14],[1,13],[2,14],[3,14],[2,15],[7,16],[7,15],[8,16],[9,16],[8,15],[8,14],[6,15],[7,14],[9,14],[6,16],[6,17],[5,15],[9,17],[4,13],[10,15],[5,17],[7,17],[3,13],[5,18],[6,14],[2,10],[2,5],[2,7],[2,2],[2,3],[3,2],[4,3],[1,3],[1,4],[1,2],[2,4],[5,2],[6,4],[6,2],[12,3],[13,3],[12,4],[4,10],[3,10],[4,9],[3,8],[16,7],[17,7],[17,6],[16,6],[17,8],[15,7],[16,8],[15,8],[17,9],[16,10],[17,5],[16,4],[17,4],[9,13],[8,11],[10,10],[10,11],[11,11],[10,12],[8,12],[9,10],[11,12],[10,13],[11,14],[10,9],[11,10],[7,12],[6,7],[9,8],[6,9],[5,8],[6,8],[11,13],[12,13],[5,7],[5,6],[4,6],[6,6],[4,7],[4,11],[5,11],[5,10],[3,11],[6,11],[5,12],[7,11],[6,12],[8,9],[9,9],[2,11],[3,12],[9,3],[12,8],[11,6],[10,6],[11,7],[11,9],[14,6],[8,8],[7,9],[12,10],[12,12],[8,5],[8,4],[10,5],[12,2],[11,5],[12,5],[14,9],[14,11],[10,3],[10,2],[9,4],[8,3],[7,5],[6,3],[13,7],[13,6],[10,7],[11,8],[14,8],[13,9],[13,11],[14,10],[13,10],[12,9],[13,12],[13,13],[14,12],[15,12],[9,6],[8,7],[6,5],[5,5],[5,4],[5,3],[4,5],[4,4],[15,10],[15,11],[15,9],[17,10],[14,13],[14,14],[13,8],[12,9],[7,7],[7,6],[9,11],[10,16],[8,13],[9,12],[10,14],[9,15],[12,14],[13,14],[11,15],[13,16],[12,16],[13,17],[17,12],[13,1],[17,11],[16,11],[16,14],[12,17],[14,1],[12,1],[15,2],[4,2],[4,1],[7,2],[7,1],[8,1],[6,1],[1,5],[2,6],[1,6],[1,12],[2,12],[0,13],[1,11],[0,12],[0,11],[0,14],[7,0],[5,0],[8,0],[6,0],[18,9],[18,7],[16,3],[16,2],[4,14],[5,14]]
        """#
    )

    static let moonBridgeFinished = AppStoreScreenshotProfileGame(
        id: 25_089_241,
        sourceMoveCount: 228,
        gameName: matchupTitle(
            "Tournament Game: Through the Years: Long Correspondence (59567) R:1",
            whitePlayer: moonBridge,
            blackPlayer: profileOwner
        ),
        blackPlayer: profileOwner,
        whitePlayer: moonBridge,
        outcome: "Resignation",
        winnerID: moonBridge.id,
        movesJSON: #"""
        [[15,3],[2,16],[15,15],[3,2],[3,15],[3,16],[4,15],[2,15],[3,13],[2,14],[5,12],[6,16],[9,15],[4,16],[6,15],[7,15],[6,14],[8,16],[2,5],[13,2],[16,5],[9,2],[13,16],[16,13],[16,14],[16,7],[14,2],[13,3],[16,9],[14,7],[14,9],[14,11],[12,9],[12,11],[13,5],[12,7],[10,9],[10,11],[11,6],[11,7],[10,6],[10,7],[9,7],[14,5],[13,6],[13,7],[14,6],[15,6],[15,5],[14,4],[11,4],[9,8],[10,8],[9,6],[8,7],[9,5],[11,2],[11,1],[9,4],[8,4],[9,3],[8,3],[10,2],[10,1],[8,5],[12,6],[12,5],[10,5],[11,5],[8,6],[7,5],[7,6],[8,2],[9,1],[7,3],[9,9],[7,7],[6,5],[7,4],[6,7],[7,8],[10,10],[11,10],[13,9],[13,10],[13,8],[9,10],[11,9],[8,9],[11,8],[15,12],[15,11],[16,11],[15,13],[14,12],[13,11],[13,13],[16,12],[17,11],[14,13],[13,12],[13,14],[12,13],[12,14],[11,13],[14,15],[14,16],[11,14],[10,13],[17,14],[17,15],[10,14],[9,14],[9,13],[9,12],[8,13],[10,12],[8,12],[9,11],[10,16],[11,11],[12,10],[10,9],[14,1],[15,1],[7,1],[12,1],[13,1],[12,2],[12,0],[8,1],[8,0],[5,2],[6,2],[5,3],[5,1],[3,3],[2,3],[2,2],[4,3],[4,1],[6,3],[3,4],[5,4],[4,2],[15,4],[16,4],[6,4],[10,4],[6,6],[7,2],[5,11],[5,9],[4,12],[6,12],[6,11],[7,11],[3,11],[8,14],[7,14],[7,13],[9,16],[7,12],[5,8],[4,10],[3,1],[4,4],[4,0],[4,3],[2,1],[1,2],[2,6],[1,1],[1,0],[1,3],[1,6],[4,6],[3,6],[6,0],[6,1],[5,0],[7,0],[5,0],[6,0],[4,7],[4,5],[3,5],[1,5],[5,5],[1,4],[2,4],[4,8],[3,7],[2,8],[2,7],[1,7],[1,8],[2,9],[1,9],[1,10],[0,1],[5,0],[3,8],[3,9],[4,9],[6,9],[6,10],[4,11],[6,8],[5,7],[3,0],[2,0],[0,0],[3,0],[9,0],[10,0],[0,3],[16,2],[15,2],[16,3],[16,1],[17,1],[17,0],[17,4],[17,5],[17,3],[18,1],[17,6]]
        """#
    )

    static let autumnPathFinished = AppStoreScreenshotProfileGame(
        id: 25_089_253,
        sourceMoveCount: 192,
        gameName: matchupTitle(
            "Tournament Game: Through the Years: Long Correspondence (59567) R:1",
            whitePlayer: autumnPath,
            blackPlayer: profileOwner
        ),
        blackPlayer: profileOwner,
        whitePlayer: autumnPath,
        outcome: "Resignation",
        winnerID: autumnPath.id,
        movesJSON: #"""
        [[15,3],[3,15],[15,16],[3,3],[16,10],[3,9],[5,16],[5,15],[6,15],[5,14],[4,16],[3,16],[6,14],[4,15],[9,15],[6,13],[5,2],[4,2],[5,3],[2,5],[9,3],[5,9],[9,9],[7,13],[15,14],[16,2],[16,3],[15,2],[14,2],[14,1],[13,2],[13,1],[12,2],[16,8],[15,7],[15,8],[14,10],[14,8],[14,7],[13,8],[12,6],[13,10],[13,11],[13,7],[13,6],[14,11],[15,10],[16,6],[16,7],[17,7],[14,6],[17,9],[17,10],[17,5],[17,2],[17,1],[17,3],[12,1],[11,2],[12,11],[13,12],[12,9],[11,13],[11,8],[3,6],[2,6],[3,7],[5,5],[4,3],[3,4],[5,7],[7,5],[7,7],[9,5],[4,5],[4,4],[5,4],[6,5],[10,7],[4,6],[4,7],[3,5],[7,10],[4,1],[6,11],[6,16],[7,16],[6,17],[7,15],[7,17],[8,17],[5,12],[4,10],[3,10],[4,11],[3,11],[4,12],[3,12],[4,13],[5,13],[3,13],[2,13],[2,8],[4,9],[18,1],[16,1],[11,10],[12,7],[12,10],[11,7],[11,6],[5,1],[6,1],[6,2],[6,3],[7,2],[7,3],[8,2],[8,3],[8,14],[8,15],[6,10],[9,2],[7,1],[8,1],[6,0],[8,12],[5,11],[8,13],[18,10],[18,11],[18,9],[17,12],[15,5],[14,4],[14,5],[13,5],[10,4],[8,5],[8,6],[8,4],[8,7],[8,8],[7,6],[6,8],[10,6],[10,8],[7,14],[9,14],[7,11],[8,11],[7,9],[7,12],[7,8],[6,9],[6,7],[5,10],[5,8],[2,14],[3,14],[1,11],[1,13],[1,7],[1,9],[2,9],[1,10],[2,10],[2,11],[6,10],[12,4],[13,4],[11,1],[10,1],[10,3],[10,2],[8,0],[9,0],[7,0],[11,5],[10,5],[11,4],[15,4],[17,0],[15,0],[17,4],[16,9],[18,5],[17,6],[18,4],[18,2],[18,7],[18,6]]
        """#
    )

    static let amberKiteFinished = AppStoreScreenshotProfileGame(
        id: 25_089_251,
        sourceMoveCount: 160,
        gameName: matchupTitle(
            "Tournament Game: Through the Years: Long Correspondence (59567) R:1",
            whitePlayer: amberKite,
            blackPlayer: profileOwner
        ),
        blackPlayer: profileOwner,
        whitePlayer: amberKite,
        outcome: "Resignation",
        winnerID: amberKite.id,
        movesJSON: #"""
        [[15,3],[3,2],[15,15],[2,15],[4,16],[3,14],[7,15],[16,2],[16,3],[15,2],[14,2],[14,1],[13,2],[13,1],[12,2],[12,1],[11,2],[16,13],[15,9],[13,16],[15,13],[15,12],[14,13],[16,16],[16,14],[15,16],[17,13],[3,5],[2,9],[2,11],[2,7],[2,5],[4,8],[6,5],[7,2],[3,16],[4,15],[6,8],[4,10],[5,13],[3,12],[3,11],[4,13],[4,14],[4,11],[2,12],[3,17],[2,17],[5,14],[3,13],[4,12],[4,17],[5,17],[3,18],[5,15],[10,15],[6,13],[17,2],[17,3],[18,3],[18,4],[18,2],[17,4],[14,4],[12,5],[14,8],[15,8],[14,6],[15,6],[14,7],[15,5],[14,5],[13,10],[12,7],[9,5],[10,7],[8,7],[15,7],[16,7],[11,10],[11,13],[16,8],[17,8],[16,6],[17,7],[15,4],[16,5],[8,6],[9,6],[9,7],[8,8],[7,6],[8,10],[9,9],[8,9],[9,10],[9,11],[10,11],[9,12],[13,9],[14,9],[12,10],[13,11],[11,12],[12,12],[10,12],[10,9],[10,10],[11,16],[11,15],[10,16],[12,16],[9,16],[9,15],[8,15],[5,2],[6,7],[7,7],[5,6],[5,5],[4,6],[7,8],[4,5],[4,4],[6,3],[5,3],[12,15],[10,13],[13,15],[14,15],[14,14],[14,16],[12,13],[8,11],[7,11],[8,12],[7,12],[9,13],[6,4],[5,4],[12,6],[7,10],[11,7],[11,8],[11,6],[12,8],[17,16],[17,15],[17,17],[16,15],[17,14],[18,16],[18,17],[18,15],[16,17],[15,17],[12,17],[13,17],[13,18],[14,18]]
        """#
    )

    static let riverStoneFinished = AppStoreScreenshotProfileGame(
        id: 35_505_493,
        sourceMoveCount: 244,
        gameName: matchupTitle(
            "Tournament Game: 1st 3 Kyu to 3 Dan Tournament (50283) R:3",
            whitePlayer: riverStone,
            blackPlayer: profileOwner
        ),
        blackPlayer: profileOwner,
        whitePlayer: riverStone,
        outcome: "0.5 points",
        winnerID: riverStone.id,
        rules: .korean,
        movesJSON: #"""
        [[15,3],[3,15],[15,16],[3,3],[15,13],[13,2],[16,5],[10,3],[2,2],[2,3],[3,2],[4,3],[5,1],[5,16],[2,9],[2,7],[2,13],[16,11],[16,12],[15,11],[16,8],[13,15],[13,12],[10,15],[14,9],[2,11],[1,11],[1,12],[2,12],[1,10],[3,11],[2,10],[3,10],[1,9],[2,8],[1,8],[3,7],[3,6],[2,6],[1,7],[4,7],[4,6],[5,7],[13,11],[12,11],[13,10],[12,10],[13,9],[12,9],[14,12],[14,13],[12,12],[13,13],[13,8],[11,13],[15,7],[16,7],[12,8],[10,10],[10,8],[9,9],[16,2],[15,2],[15,1],[16,3],[17,1],[17,2],[16,1],[1,13],[14,16],[15,15],[5,2],[6,1],[1,2],[4,1],[2,1],[7,3],[8,1],[8,2],[9,2],[6,2],[6,13],[2,16],[2,15],[1,15],[3,16],[1,17],[9,13],[12,16],[12,15],[11,16],[10,16],[11,15],[11,14],[12,14],[10,14],[14,17],[13,17],[13,16],[11,17],[14,15],[12,17],[13,14],[6,6],[5,6],[5,5],[6,5],[5,4],[7,6],[6,4],[6,7],[9,8],[7,4],[8,5],[7,5],[17,3],[17,4],[18,2],[3,17],[4,17],[12,4],[12,3],[11,7],[11,8],[10,6],[13,6],[13,4],[11,5],[11,4],[10,5],[9,6],[9,5],[8,6],[11,6],[10,7],[12,7],[7,12],[7,13],[8,12],[6,12],[6,11],[5,11],[5,10],[8,9],[8,8],[7,11],[6,10],[7,8],[8,7],[9,10],[10,9],[9,12],[9,11],[8,11],[8,10],[8,13],[10,12],[3,18],[2,17],[7,10],[7,9],[4,11],[4,10],[0,11],[4,13],[5,14],[5,12],[8,3],[7,2],[17,10],[17,9],[17,12],[17,13],[18,13],[18,14],[18,12],[17,14],[5,13],[4,12],[15,9],[15,8],[14,8],[15,6],[16,9],[17,8],[10,13],[18,10],[17,11],[11,12],[15,12],[16,13],[11,3],[1,3],[1,4],[1,1],[0,3],[0,1],[4,2],[3,1],[6,3],[14,2],[14,1],[8,4],[9,3],[14,6],[14,7],[2,18],[14,18],[4,18],[5,18],[15,18],[13,18],[4,14],[4,15],[13,5],[13,3],[14,3],[11,9],[2,14],[11,10],[11,11],[12,5],[0,2],[1,3],[7,1],[9,1],[0,13],[7,0],[6,0],[8,0],[0,12],[18,4],[18,5],[18,3],[1,11],[0,10],[3,14],[18,11],[18,9],[3,18],[1,12],[4,18],[-1,-1],[-1,-1]]
        """#
    )
}

/// A fixed cross-section of every Quick Match request shape, which the
/// Activity list's rows and their pushed cards show. Keeping the wire-era
/// entry in the same fixture makes the compatibility scene exercise both
/// modern and legacy parsing paths.
private enum CompatibilityWaitingAutomatchFixtures {
    static let exact = OGSQuickMatchDraft(
        mode: .exact,
        boardSize: 13,
        speed: .rapid,
        system: .fischer,
        handicap: .required,
        lowerRankDifference: 2,
        upperRankDifference: 4
    ).makeAutomatchEntry(
        uuid: "f0050bcf-f5fc-46c8-9ed6-01dfd898e0d0"
    )

    static let flexible = OGSQuickMatchDraft(
        mode: .flexible,
        boardSize: 19,
        speed: .live,
        system: .byoyomi,
        handicap: .standard,
        lowerRankDifference: 3,
        upperRankDifference: 3
    ).makeAutomatchEntry(
        uuid: "f0050bcf-f5fc-46c8-9ed6-01dfd898e0d1"
    )

    static let multiple = OGSQuickMatchDraft(
        mode: .multiple,
        multipleBoardSizes: [9, 19],
        multipleClocks: [
            OGSQuickMatchClockSelection(
                speed: .blitz,
                system: .fischer
            ),
            OGSQuickMatchClockSelection(
                speed: .rapid,
                system: .byoyomi
            ),
        ],
        handicap: .disabled,
        lowerRankDifference: 1,
        upperRankDifference: 5
    ).makeAutomatchEntry(
        uuid: "f0050bcf-f5fc-46c8-9ed6-01dfd898e0d2",
        multipleOptionsShuffler: { _ in }
    )

    static let legacyWire: OGSAutomatchEntry = {
        let payload: [String: Any] = [
            "uuid": "f0050bcf-f5fc-46c8-9ed6-01dfd898e0d3",
            "size_speed_options": [
                ["size": "9x9", "speed": "live"],
                ["size": "13x13", "speed": "live"],
            ],
            "time_control": [
                "condition": "no-preference",
                "value": ["speed": "live", "system": "byoyomi"],
            ],
        ]
        return OGSAutomatchEntry(payload)!
    }()

    static let correspondence = OGSQuickMatchDraft(
        mode: .exact,
        boardSize: 19,
        speed: .correspondence,
        system: .fischer,
        handicap: .standard,
        lowerRankDifference: 3,
        upperRankDifference: 3
    ).makeAutomatchEntry(
        uuid: "f0050bcf-f5fc-46c8-9ed6-01dfd898e0d4"
    )

    static let all = [
        exact,
        flexible,
        multiple,
        legacyWire,
        correspondence,
    ]
}
#endif

#if DEBUG
extension OGSService {
    static func previewInstance(
        user: OGSUser? = nil,
        activeGames: [Game] = [],
        publicGames: [Game] = [],
        friends: [OGSUser] = [],
        socketStatus: OGSWebsocketStatus = .connected,
        eligibleOpenChallenges: [OGSSeekgraphChallenge] = [],
        openChallengesSent: [OGSSeekgraphChallenge] = [],
        challengesReceived: [OGSDirectChallenge] = [],
        automatchEntries: [OGSAutomatchEntry] = [],
        cachedUsers: [OGSUser] = [],
        preferredGameSettings: [OGSChallengeTemplate] = [],
        privateMessages: [OGSPrivateMessage] = OGSPrivateMessage.sampleData
    ) -> OGSService {
        var state = BootstrapState()
        state.user = user
        state.isLoggedIn = user != nil

        for game in activeGames {
            state.activeGames[game.ogsID!] = game
        }
        state.sortedPublicGames = publicGames
        state.friends = friends
        state.socketStatus = socketStatus

        for challenge in eligibleOpenChallenges {
            state.eligibleOpenChallengeById[challenge.id] = challenge
        }
        for challenge in openChallengesSent {
            state.openChallengeSentById[challenge.id] = challenge
        }
        for automatchEntry in automatchEntries {
            state.autoMatchEntryById[automatchEntry.uuid] = automatchEntry
        }
        state.challengesReceived = challengesReceived
        state.privateMessages = privateMessages

        if let user = user {
            state.cachedUsersById[user.id] = user
        }
        for user in cachedUsers {
            state.cachedUsersById[user.id] = user
        }

        state.preferredGameSettings = Set(preferredGameSettings)

        return OGSService(previewState: state)
    }

    /// Source-artboard snapshots are deliberately independent of the App Store
    /// games. Setup stones and a legal move-21...38 history preserve the exact
    /// illustrated position while supporting real playback and analysis.
    static func gameDetailDesignFixture(artboard: Int, clockState: String? = nil)
        -> (game: Game, user: OGSUser, readyGames: [Game]) {
        precondition((1...91).contains(artboard))
        let correspondence = Set([6, 7, 8, 9, 10, 15, 18, 19, 20, 27, 28, 29, 30, 31, 33, 34, 35, 41, 42, 43, 44, 45]).contains(artboard)
        // v147: "undo-offered" seats you as Black so the opponent's Undo? badge
        // shares the White card's header with komi (the tightest badge line).
        let localBlack = (artboard == 79 && ["disconnected", "undo-offered"].contains(clockState ?? "")) || Set([4, 5, 6, 7, 8, 9, 10, 13, 14, 15, 18, 19, 20, 21, 25, 26, 27, 28, 29, 30, 31, 33, 34, 35, 39, 40, 41, 42, 43, 44, 45, 54, 55, 58, 59, 62, 63, 70, 71]).contains(artboard)
        let spectator = (46...48).contains(artboard)
        let rengo = (49...52).contains(artboard)
        let longNames = (53...55).contains(artboard)
        let scoring = [64, 65, 66, 83].contains(artboard) || clockState == "stone-removal"
        let user = OGSUser(username: longNames ? "sabaki_and_shinogi_forever" : "kosumi",
                           id: SurroundUITestContract.profileFixtureOwnerID, ranking: longNames ? 30 : 31,
                           uiClass: "supporter", supporter: true)
        let opponent = OGSUser(username: longNames ? "the_extremely_patient_kibitzer" : "tenuki_tom",
                               id: 915_100, ranking: longNames ? 18 : 32)
        var black = localBlack ? user : opponent
        var white = localBlack ? opponent : user
        if spectator {
            black = OGSUser(username: "shusaku_fan", id: 915_110, ranking: 33,
                            uiClass: "moderator", isModerator: true)
            // The source supplies a professional name style but an amateur
            // 5d rank. ui_class preserves both, as lightweight OGS users can.
            white = OGSUser(username: "honinbo_jr", id: 915_111, ranking: 34,
                            uiClass: "professional")
        }
        var blackTeam = [black]
        var whiteTeam = [white]
        if rengo {
            blackTeam = [opponent, OGSUser(username: "dave", id: 915_101, ranking: 30),
                         OGSUser(username: "emma", id: 915_102, ranking: 28)]
            whiteTeam = [OGSUser(username: "bob_k", id: 915_103, ranking: 29),
                         OGSUser(username: "carol", id: 915_104, ranking: 27,
                                 uiClass: "supporter", supporter: true), user]
            black = blackTeam[0]
            white = whiteTeam[0]
        }
        let blackPoints = [[15,3],[3,15],[16,15],[13,2],[2,13],[5,16],[15,9],[16,6],[9,3],[14,15],
                           [13,16],[16,12],[10,15],[3,9],[4,4],[5,3],[6,2],[2,6],[9,10],[8,9]]
        let whitePoints = [[3,3],[15,16],[16,16],[2,4],[3,2],[16,3],[16,2],[17,4],[13,13],[14,12],
                           [11,14],[2,16],[3,16],[4,17],[9,9],[10,10],[2,10],[12,4],[10,9]]
        func encoded(_ points: [[Int]]) -> String {
            points.map { Move.placeStone($0[1], $0[0]).toOGSString() }.joined()
        }
        func makeGame(id: Int, ready: Bool = false) -> Game {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let fixtureURL = Bundle(for: Game.self).url(forResource: "game-27053412", withExtension: "json")!
            var data = try! decoder.decode(OGSGame.self, from: Data(contentsOf: fixtureURL))
            data.gameId = id
            data.gameName = "Friendly Match"
            data.width = 19
            data.height = 19
            data.handicap = 0
            data.freeHandicapPlacement = false
            data.ranked = !correspondence && !rengo
            data.rules = .japanese
            data.komi = 6.5
            data.players = OGSGame.Players(black: ready ? user : black, white: ready ? opponent : white)
            data.blackPlayerId = data.players.black.id
            data.whitePlayerId = data.players.white.id
            data.playerPool = nil
            data.rengo = rengo && !ready
            data.rengoTeams = rengo && !ready ? OGSGame.RengoTeams(black: blackTeam, white: whiteTeam) : nil
            data.rengoCasualMode = rengo && !ready
            data.phase = .play
            data.outcome = nil
            data.winner = nil
            data.undoRequested = nil
            data.removed = nil
            data.score = nil
            data.autoScoringDone = nil
            data.pauseControl = nil
            data.disableAnalysis = false
            data.tournamentId = nil
            data.ladderId = nil
            data.scoreHandicap = false
            data.scorePasses = false
            data.scorePrisoners = true
            data.scoreStones = false
            data.scoreTerritory = true
            data.initialPlayer = .white
            data.initialState = OGSGame.InitialState(black: encoded(Array(blackPoints.prefix(12))),
                                                    white: encoded(Array(whitePoints.prefix(10))))
            let blackSuffix = Array(blackPoints.suffix(8))
            let whiteSuffix = Array(whitePoints.suffix(9))
            let moves = (0..<17).map { index -> [Int] in
                let point = index.isMultiple(of: 2) ? whiteSuffix[index / 2] : blackSuffix[index / 2]
                return [point[0], point[1], 0]
            }
            data.moves = try! JSONDecoder().decode([OGSMove].self, from: JSONSerialization.data(withJSONObject: moves))
            data.timeControl = correspondence
                ? TimeControlSystem.Fischer(initialTime: 259_200, timeIncrement: 86_400, maxTime: 604_800).timeControlObject
                : TimeControlSystem.ByoYomi(mainTime: 600, periods: 5, periodTime: 30).timeControlObject
            data.clock.blackPlayerId = data.players.black.id
            data.clock.whitePlayerId = data.players.white.id
            data.clock.currentPlayerColor = spectator || rengo ? .white : .black
            if ready { data.clock.currentPlayerColor = .black }
            data.clock.currentPlayerId = data.clock.currentPlayerColor == .black ? data.players.black.id : data.players.white.id
            let blackTime: Double = spectator ? 728 : correspondence ? 38_820 : 272
            let whiteTime: Double = spectator ? 591 : correspondence ? 111_600 : 375
            data.clock.blackTime = ThinkingTime(thinkingTime: blackTime, thinkingTimeLeft: blackTime,
                periods: 3, periodsLeft: 3, periodTime: 30, periodTimeLeft: 30)
            data.clock.whiteTime = ThinkingTime(thinkingTime: whiteTime, thinkingTimeLeft: whiteTime,
                periods: spectator ? 3 : 5, periodsLeft: spectator ? 3 : 5, periodTime: 30, periodTimeLeft: 30)
            data.clock.started = true
            data.clock.lastMoveTime = Date().timeIntervalSince1970 * 1_000
            data.clock.expiration = nil
            data.clock.timeUntilExpiration = nil
            data.clock.stoneRemovalExpiration = nil
            data.clock.timeUntilStoneRemovalExpiration = nil
            data.clock.pausedTime = nil
            data.clock.pauseControl = nil
            data.clock.autoResignTime = [:]
            data.clock.blackTimeUntilAutoResign = nil
            data.clock.whiteTimeUntilAutoResign = nil
            let game = Game(width: 19, height: 19, blackName: data.players.black.username,
                            whiteName: data.players.white.username, gameId: .OGS(id))
            game.initialPosition.lastMoveNumber = 21
            game.initialPosition.captures = [.black: spectator ? 4 : 2, .white: spectator ? 2 : 1]
            game.moveTree = MoveTree(position: game.initialPosition)
            game.positionByLastMoveNumber = [21: game.initialPosition]
            game.gameData = data
            game.ogsRawData = [:]
            // The live clock's turn is authoritative for spectator and Rengo
            // examples; their illustrated stone snapshot is otherwise identical.
            game.currentPosition.nextToMove = data.clock.currentPlayerColor
            if let teams = data.rengoTeams {
                game.latestPlayerUpdate = OGSPlayerUpdate(
                    players: .init(black: data.players.black.id, white: data.players.white.id),
                    rengoTeams: .init(black: teams.black.map(\.id), white: teams.white.map(\.id)))
            }
            return game
        }
        let game = makeGame(id: SurroundUITestContract.screenshotPrimaryGameID)
        if let clockState, [78, 79].contains(artboard) {
            applyGameDetailClockReviewState(clockState, to: game)
            var data = game.gameData!
            data.clock.currentPlayerColor = .black
            func byo(_ seconds: Double, periods: Int = 5, period: Double = 30) -> ThinkingTime {
                ThinkingTime(thinkingTime: seconds, thinkingTimeLeft: seconds,
                    periods: periods, periodsLeft: periods, periodTime: 30, periodTimeLeft: period)
            }
            if case .ByoYomi = data.timeControl.system {
                data.timeControl = TimeControlSystem.ByoYomi(mainTime: 600, periods: 5, periodTime: 30).timeControlObject
                if !["not-started", "first-move"].contains(clockState) {
                    data.clock.whiteTime = byo(375)
                }
            }
            switch clockState {
            case "byoyomi-overtime":
                data.clock.blackTime = byo(0, periods: 3, period: artboard == 79 ? 24 : 21)
                if artboard == 79 {
                    data.clock.whiteTime = byo(190)
                    data.undoRequested = OGSUndoRequest(moveNumber: 38, requestedBy: user.id)
                }
            case "undo-offered":
                // Your turn; the opponent (White) asks to take back move 38.
                if artboard == 79 {
                    data.undoRequested = OGSUndoRequest(moveNumber: 38, requestedBy: data.players.white.id)
                }
            case "sudden-death":
                if artboard == 79 {
                    data.clock.blackTime = byo(72, periods: 2)
                    data.clock.whiteTime = byo(0, periods: 1, period: 8)
                    data.clock.currentPlayerColor = .white
                } else { data.clock.blackTime = byo(0, periods: 1, period: 8) }
            case "fischer":
                if artboard == 79 {
                    data.timeControl = TimeControlSystem.Fischer(initialTime: 600, timeIncrement: 10, maxTime: 600).timeControlObject
                    data.clock.currentPlayerColor = .white
                } else { data.clock.whiteTime = ThinkingTime(thinkingTime: 375, thinkingTimeLeft: 375) }
            case "canadian-overtime":
                data.clock.blackTime = ThinkingTime(thinkingTime: 0, thinkingTimeLeft: 0,
                    movesLeft: 7, blockTime: 180, blockTimeLeft: 102)
                data.clock.whiteTime = ThinkingTime(thinkingTime: 350, thinkingTimeLeft: 350,
                    movesLeft: 10, blockTime: 180, blockTimeLeft: 180)
            case "simple", "absolute": data.clock.currentPlayerColor = .white
            case "disconnected":
                data.clock.currentPlayerColor = .white
                if artboard == 79 {
                    data.clock.blackTime = byo(171, periods: 3)
                    data.clock.whiteTimeUntilAutoResign = 252
                    data.clock.autoResignTime[.white] = Date().timeIntervalSince1970 * 1_000 + 252_000
                }
            case "finished-timeout": data.winner = data.players.white.id
            case "draw":
                data.score?.black.total = 60
                data.score?.white.total = 60
            default: break
            }
            data.clock.currentPlayerId = data.clock.currentPlayerColor == .black ? data.players.black.id : data.players.white.id
            game.gameData = data
            applyGameDetailEstimateReviewState(clockState, to: game)
            if clockState == "finished-resignation" { game.currentPosition.lastMoveNumber = 142 }
            if clockState == "finished-timeout" { game.currentPosition.lastMoveNumber = 87 }
            if clockState == "canceled" { game.currentPosition.lastMoveNumber = 2 }
            if artboard == 79 {
                switch clockState {
                case "byoyomi-overtime", "sudden-death": game.currentPosition.captures = [.black: 7, .white: 4]
                case "fischer":
                    game.currentPosition.captures = [.black: 3, .white: 5]
                    game.currentPosition.lastMove = .pass
                    game.currentPosition.lastMoveColor = .black
                case "paused": game.currentPosition.captures = [.black: 12, .white: 9]
                default: break
                }
            }
            if ["not-started", "first-move"].contains(clockState) {
                let empty = BoardPosition(width: 19, height: 19)
                game.initialPosition = empty
                game.currentPosition = empty
                game.positionByLastMoveNumber = [0: empty]
                game.moveTree = MoveTree(position: empty)
            }
        }
        // These are real legal branches, also decoded by the chat model, rather
        // than visual overlays painted onto the board for a screenshot.
        if !spectator && !rengo && ![78, 79].contains(artboard) {
            for moves in [
                [[9,8],[10,8],[11,8],[12,8],[13,8],[14,8],[15,8]],
                [[11,9],[11,10],[12,10]],
                [[11,9],[12,9],[13,9]]
            ] {
                var position = game.currentPosition
                for point in moves {
                    position = try! game.makeMove(move: .placeStone(point[1], point[0]), fromAnalyticsPosition: position)
                }
            }
        }
        let chatOpponent = spectator ? black : opponent
        let chatLocal = spectator ? white : user
        func addChat(id: String, move: Int, body: Any, author: OGSUser) {
            let payload: [String: Any] = ["channel": "main", "line": [
                "body": body, "chat_id": id, "date": 1_720_000_000,
                "move_number": move, "player_id": author.id, "professional": false,
                "ranking": author.ranking ?? 30, "ui_class": "", "username": author.username]]
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            game.addChatLine(try! decoder.decode(OGSChatLine.self, from: JSONSerialization.data(withJSONObject: payload)))
        }
        addChat(id: "app-store-chat-1", move: 1, body: "Good luck, have fun!", author: chatOpponent)
        addChat(id: "app-store-chat-2", move: 1, body: "You too!", author: chatLocal)
        addChat(id: "app-store-chat-variation", move: 38,
                body: ["type": "analysis", "from": 38, "moves": "ljlkmk", "name": "is the 3-3 invasion still alive?"], author: chatOpponent)
        if !localBlack && !spectator && !rengo && !scoring && ![78, 79].contains(artboard) {
            let paths: [[Move]] = [[[11,9],[11,10]], [[9,8],[10,8]]].map { points in
                points.map { .placeStone($0[1], $0[0]) }
            }
            let plan = try! ConditionalMovePlan(gameID: game.ogsID!, ownerID: user.id, rootMoveNumber: 38, paths: paths)
            precondition(game.setConditionalMovePlan(plan, expectedOwnerID: user.id))
        }
        if scoring {
            var data = game.gameData!
            let removed = [[12,4],[9,3]]
            data.phase = .stoneRemoval
            data.autoScoringDone = true
            data.removed = encoded(removed)
            data.players.black.acceptedStones = data.removed
            data.players.white.acceptedStones = nil
            data.clock.timeUntilExpiration = 48
            data.clock.expiration = Date().timeIntervalSince1970 * 1_000 + 48_000
            let blackTerritory = [[8,0],[9,0],[10,0],[8,1],[9,1],[10,1],[7,0]]
            let whiteTerritory = [[0,0],[1,0],[0,1],[1,1],[2,0],[0,2],[18,18],[17,18],[18,17]]
            data.score = GameScores(
                black: PlayerScore(handicap: 0, komi: 0, scoringPositions: Set(blackTerritory.map { [$0[1], $0[0]] }), stones: 0, territory: 58, prisoners: 2, total: 60),
                white: PlayerScore(handicap: 0, komi: 6.5, scoringPositions: Set(whiteTerritory.map { [$0[1], $0[0]] }), stones: 0, territory: 49, prisoners: 1, total: 56.5))
            game.gameData = data
            // The design declares a partial territory illustration and score
            // snapshot, not a fully scored legal endgame. Preserve that supplied
            // snapshot instead of replacing it with a local territory estimate.
            // Updating the scoring input invalidates any queued earlier estimate.
            game.currentPosition.removedStones = Set(removed.map { [$0[1], $0[0]] })
            game.currentPosition.gameScores = data.score
            if artboard == 79 {
                game.removedStonesAccepted = [.white: game.currentPosition.removedStones ?? []]
                game.clock?.expiration = nil
                game.clock?.timeUntilExpiration = nil
            }
        }
        return (game, user, [makeGame(id: SurroundUITestContract.screenshotNextGameID, ready: true),
                             makeGame(id: 915_200, ready: true)])
    }

    /// Applied only after ordinary fixture assertions and widget snapshots, so the
    /// established capture contract is unchanged unless this review flag is supplied.
    private static func applyGameDetailClockReviewState(_ state: String, to game: Game) {
        guard var data = game.gameData else { return }
        let now = Date().timeIntervalSince1970 * 1_000
        data.phase = .play
        data.outcome = nil
        data.winner = nil
        data.pauseControl = nil
        data.clock.started = true
        data.clock.pausedTime = nil
        data.clock.pauseControl = nil
        data.clock.expiration = nil
        data.clock.timeUntilExpiration = nil
        data.clock.autoResignTime = [:]
        data.clock.blackTimeUntilAutoResign = nil
        data.clock.whiteTimeUntilAutoResign = nil
        data.clock.lastMoveTime = now
        data.clock.currentPlayerColor = .white
        data.clock.currentPlayerId = data.players.white.id
        data.timeControl = TimeControlSystem.ByoYomi(mainTime: 600, periods: 3, periodTime: 30).timeControlObject
        data.clock.blackTime = ThinkingTime(thinkingTime: 272, thinkingTimeLeft: 272,
            periods: 3, periodsLeft: 3, periodTime: 30, periodTimeLeft: 30)
        data.clock.whiteTime = ThinkingTime(thinkingTime: 375, thinkingTimeLeft: 375,
            periods: 3, periodsLeft: 3, periodTime: 30, periodTimeLeft: 30)
        switch state {
        case "byoyomi-main", "undo-offered": break
        case "estimate-white", "estimate-black", "estimate-even":
            data.komi = state == "estimate-even" ? 0 : 6.5
            data.clock.currentPlayerColor = .black
            data.clock.currentPlayerId = data.players.black.id
        case "byoyomi-overtime", "sudden-death":
            let last = state == "sudden-death"
            data.clock.whiteTime = ThinkingTime(thinkingTime: 0, thinkingTimeLeft: 0,
                periods: last ? 1 : 3, periodsLeft: last ? 1 : 3,
                periodTime: 30, periodTimeLeft: last ? 8 : 21)
        case "fischer", "paused":
            let paused = state == "paused"
            data.timeControl = TimeControlSystem.Fischer(initialTime: paused ? 259200 : 600,
                timeIncrement: paused ? 86400 : 30, maxTime: paused ? 604800 : 600).timeControlObject
            data.clock.blackTime = ThinkingTime(thinkingTime: paused ? 187200 : 461, thinkingTimeLeft: paused ? 187200 : 461)
            data.clock.whiteTime = ThinkingTime(thinkingTime: paused ? 298800 : 302, thinkingTimeLeft: paused ? 298800 : 302)
            if paused {
                data.pauseControl = try! JSONDecoder().decode(OGSPauseControl.self, from: Data(#"{"weekend":true}"#.utf8))
                data.clock.pausedTime = now
            }
        case "canadian-main", "canadian-overtime":
            data.timeControl = TimeControlSystem.Canadian(mainTime: 600, periodTime: 180, stonesPerPeriod: 10).timeControlObject
            data.clock.blackTime = ThinkingTime(thinkingTime: 492, thinkingTimeLeft: 492, movesLeft: 10, blockTime: 180, blockTimeLeft: 180)
            let overtime = state == "canadian-overtime"
            data.clock.whiteTime = ThinkingTime(thinkingTime: overtime ? 0 : 350, thinkingTimeLeft: overtime ? 0 : 350,
                movesLeft: overtime ? 7 : 10, blockTime: overtime ? 102 : 180, blockTimeLeft: overtime ? 102 : 180)
        case "simple":
            data.timeControl = TimeControlSystem.Simple(perMove: 30).timeControlObject
            data.clock.blackTime = ThinkingTime(thinkingTime: 30, thinkingTimeLeft: 30)
            data.clock.whiteTime = ThinkingTime(thinkingTime: 24, thinkingTimeLeft: 24)
        case "absolute":
            data.timeControl = TimeControlSystem.Absolute(totalTime: 1200).timeControlObject
            data.clock.blackTime = ThinkingTime(thinkingTime: 725, thinkingTimeLeft: 725)
            data.clock.whiteTime = ThinkingTime(thinkingTime: 600, thinkingTimeLeft: 600)
        case "untimed": data.timeControl = TimeControlSystem.None.timeControlObject
        case "not-started", "first-move":
            data.moves = []
            data.clock.started = false
            data.clock.currentPlayerColor = .black
            data.clock.currentPlayerId = data.players.black.id
            data.clock.blackTime = ThinkingTime()
            data.clock.whiteTime = ThinkingTime()
            if state == "first-move" {
                data.clock.expiration = now + 45_000
                data.clock.timeUntilExpiration = 45
            }
        case "disconnected":
            data.clock.whiteTimeUntilAutoResign = 291
            data.clock.autoResignTime[.white] = now + 291_000
        case "stone-removal":
            data.phase = .stoneRemoval
            data.autoScoringDone = true
            data.removed = ""
            data.clock.expiration = now + 48_000
            data.clock.timeUntilExpiration = 48
            data.players.black.acceptedStones = ""
            data.players.white.acceptedStones = nil
        case "finished-points", "finished-resignation", "finished-timeout", "draw", "annulled", "canceled":
            data.phase = .finished
            data.winner = data.players.black.id
            data.outcome = "6.5 points"
            if state == "finished-resignation" { data.outcome = "Resignation" }
            if state == "finished-timeout" { data.outcome = "Timeout" }
            if state == "draw" { data.outcome = "0 points"; data.winner = 0 }
            if state == "canceled" { data.outcome = "Cancellation"; data.moves = Array(data.moves.prefix(2)) }
            if state == "annulled" { game.historyAnnulled = true }
            if state == "finished-points" || state == "draw" {
                data.score = GameScores(
                    black: PlayerScore(handicap: 0, komi: 0, scoringPositions: [], stones: 0, territory: 61, prisoners: 2, total: 63),
                    white: PlayerScore(handicap: 0, komi: 6.5, scoringPositions: [], stones: 0, territory: 49, prisoners: 1, total: state == "draw" ? 63 : 56.5))
            }
        default: preconditionFailure("Unknown game-detail clock review state: \(state)")
        }
        game.gameData = data
        applyGameDetailEstimateReviewState(state, to: game)
    }

    private static func applyGameDetailEstimateReviewState(_ state: String, to game: Game) {
        guard ["estimate-white", "estimate-black", "estimate-even"].contains(state) else { return }
        let black = state == "estimate-black" ? 12 : (state == "estimate-even" ? 5 : 8)
        let white = 5
        var estimate = Array(repeating: Array(repeating: PointState.empty, count: game.width), count: game.height)
        for index in 0..<(black + white) {
            estimate[index / game.width][index % game.width] = .hasStone(index < black ? .black : .white)
        }
        game.currentPosition.estimatedScores = estimate
    }

    #if MAIN_APP
    /// A deterministic, signed-in OGS service for app-driven UI tests.
    ///
    /// Both transports are incapable of reaching OGS. The fixture is loaded
    /// synchronously from the app bundle, and observers, timers, automatic
    /// connection, companion-service access, and app-global side effects are
    /// all disabled.
    @discardableResult
    static func clearAppStoreScreenshotWidgetFixture() -> Bool {
        guard let sharedWidgetDefaults = UserDefaults(
            suiteName: userDefaultsSuite
        ) else {
            return false
        }
        sharedWidgetDefaults[.appStoreScreenshotWidgetFixture] = nil
        let synchronized = sharedWidgetDefaults.synchronize()
        WidgetCenter.shared.reloadTimelines(
            ofKind: SurroundWidgetContract.correspondenceGamesKind
        )
        return synchronized
    }

    private static func makeChatLine(
        id: String,
        moveNumber: Int?,
        channel: OGSChatChannel = .main,
        body: Any,
        user: OGSUser
    ) -> OGSChatLine {
        let encodedMoveNumber: Any
        if let moveNumber {
            encodedMoveNumber = moveNumber
        } else {
            encodedMoveNumber = NSNull()
        }
        let payload: [String: Any] = [
            "channel": channel.rawValue,
            "line": [
                "body": body,
                "chat_id": id,
                "date": 1_720_000_000,
                "move_number": encodedMoveNumber,
                "player_id": user.id,
                "professional": false,
                "ranking": user.ranking ?? 30,
                "ui_class": "",
                "username": user.username,
            ],
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try! decoder.decode(OGSChatLine.self, from: data)
    }

    /// Only the plain offline game, on demand. The first message has a
    /// variation the player can pin. Later messages arrive without taking
    /// the pointer off the board or starting a real connection.
    func receiveGameChatForUITests() {
        guard let game = activeGames[SurroundUITestContract.fixtureGameID],
              let opponent = game.blackPlayer else { return }
        let number = game.chatLog.count
        let body: Any
        if number == 0 {
            body = ["type": "analysis", "from": 0, "moves": "dd", "name": "How about D16?"] as [String: Any]
        } else {
            body = "Thanks for the game!"
        }
        game.addChatLine(Self.makeChatLine(
            id: "incoming-\(number)", moveNumber: number, body: body, user: opponent
        ))
    }

    static func offlineUITestInstance() -> OGSService {
        if previewOpeningEnabled {
            userDefaults[.iPadSidebarHidden] = true
        }
        if previewIntroEnabled {
            userDefaults[.lastQuickMatchDraft] = OGSQuickMatchDraft(boardSize: 19, speed: .live)
        }
        // The first window fixes the launch's reference second before any
        // service exists.
        let launchSecond = ActivityFixtures.launchSecond
        let startsSignedOutOffline = SurroundUITestContract.startsSignedOutOffline
        func makeService(from bootstrapState: BootstrapState) -> OGSService {
            var state = bootstrapState
            if ProcessInfo.processInfo.arguments.contains(SurroundUITestContract.emptyMessagesLaunchArgument) {
                state.privateMessages = []
            }
            if SurroundUITestContract.includesMessagesMarketing {
                let account = AppStoreScreenshotProfileData.profileOwner
                let friends = AppStoreScreenshotProfileData.messagesMarketingFriends
                let peer = friends[0]
                let timestamp: Double = 1_791_568_800 // October 9, 2026, 18:00 UTC.
                let texts = [
                    "gg that was close",
                    "yeah I thought you had me after that ko",
                    "same haha",
                    "one more?",
                    "sure let’s swap colors",
                ]
                state.user = account
                state.friends = friends
                state.friendInvitations = []
                for user in [account] + friends {
                    state.cachedUsersById[user.id] = user
                }
                state.privateMessages = texts.enumerated().map { index, text in
                    let outgoing = !index.isMultiple(of: 2)
                    return OGSPrivateMessage(
                        from: outgoing ? account : peer,
                        to: outgoing ? peer : account,
                        content: OGSPrivateMessageContent(
                            id: "messages-marketing-\(peer.id)-\(index)",
                            message: text,
                            timestamp: timestamp + Double(index * 60)
                        )
                    )
                }
                let previews = [
                    "gg wanna play again later",
                    "oh wow I missed that ladder",
                    "same time tomorrow?",
                ]
                state.privateMessages += zip(friends.dropFirst(), previews).enumerated().map { index, entry in
                    OGSPrivateMessage(
                        from: account,
                        to: entry.0,
                        content: OGSPrivateMessageContent(
                            id: "messages-marketing-\(entry.0.id)-preview",
                            message: entry.1,
                            timestamp: timestamp - Double(index + 1) * 86_400
                        )
                    )
                }
            }
            // Opt-in team fixture for adaptive game-layout journeys. Normal
            // compatibility and App Store captures keep their existing data.
            if ProcessInfo.processInfo.arguments.contains("--surround-rengo-game"),
               let game = state.activeGames[SurroundUITestContract.screenshotPrimaryGameID],
               var data = game.gameData {
                let blackPartner = OGSUser(username: "CedarPartner", id: 913001, ranking: 25)
                let whitePartner = OGSUser(username: "WillowPartner", id: 913002, ranking: 25)
                data.rengo = true
                data.rengoTeams = OGSGame.RengoTeams(
                    black: [data.players.black, blackPartner],
                    white: [data.players.white, whitePartner]
                )
                data.playerPool = Dictionary(uniqueKeysWithValues:
                    [data.players.black, blackPartner, data.players.white, whitePartner]
                        .map { ($0.id, $0) }
                )
                game.gameData = data
                state.cachedUsersById[blackPartner.id] = blackPartner
                state.cachedUsersById[whitePartner.id] = whitePartner
            }
            if SurroundUITestContract.includesFriendshipRequests {
                state.friendInvitations = zip(
                    SurroundUITestContract.friendshipFixtureRequestPlayerIDs,
                    SurroundUITestContract.friendshipFixtureRequestUsernames
                ).enumerated().map { index, identity in
                    let user = OGSUser(username: identity.1, id: identity.0, ranking: Double(24 + index))
                    state.cachedUsersById[user.id] = user
                    return OGSFriendInvitation(
                        fromUser: user,
                        created: Date(timeIntervalSince1970: 1_789_603_200 - Double(index * 86_400))
                    )
                }
                state.friendshipActionDelay = 0.35
                if SurroundUITestContract.simulatesFriendshipFailureOnce {
                    let playerIDs = SurroundUITestContract.friendshipFixtureRequestPlayerIDs + [
                        SurroundUITestContract.profileFixtureOpponentID,
                        SurroundUITestContract.profileFixturePickerFriendID,
                    ]
                    state.friendshipActionFailuresByPlayerID = Dictionary(
                        uniqueKeysWithValues: playerIDs.map { ($0, ["The connection was interrupted. Please try again."]) }
                    )
                }
            }
            // Full profiles use the same generated identities as their entry
            // points. A snapshot also keeps profile and picker searches on
            // the offline side of the service's rejecting HTTP boundary.
            var profileUsers = state.cachedUsersById
            if let user = state.user {
                profileUsers[user.id] = user
            }
            for friend in state.friends {
                profileUsers[friend.id] = friend
            }
            for game in Array(state.activeGames.values) + state.sortedPublicGames
                + (state.finishedGamesSnapshot ?? []) {
                for player in [game.blackPlayer, game.whitePlayer].compactMap({ $0 }) {
                    profileUsers[player.id] = player
                }
                for line in game.chatLog {
                    profileUsers[line.user.id] = line.user
                }
            }
            if SurroundUITestContract.includesMessagesContent, let account = state.user {
                let peers = [OGSUser(username: "hakhoa", id: 765826), OGSUser(username: "khoahong", id: 955348)]
                let now = Date().timeIntervalSince1970
                state.privateMessages = peers.enumerated().map { index, peer in
                    OGSPrivateMessage(from: peer, to: account, content: OGSPrivateMessageContent(
                        id: "messages-fixture-\(index)", message: "Offline message from \(peer.username)",
                        timestamp: now - Double(index * 60)))
                }
            }
            if SurroundUITestContract.includesMessagesShortHistory, let account = state.user,
               let latest = state.privateMessages.first(where: { $0.from.id == 765826 }) {
                let peer = latest.from
                let videoTextShape = ProcessInfo.processInfo.environment["SURROUND_UI_MESSAGES_VIDEO_TEXT_SHAPE"] == "1"
                let texts = [
                    "Hello", "Hi",
                    videoTextShape
                        ? "[surround qa surround-e2e-browser-msg-20261002t123634z-def9830c 1/2] phone to duo/ipad delivery check."
                        : "Short conversation reference 1/2. This longer outgoing message wraps to several lines while the whole history still fits above the composer.",
                    videoTextShape ? SurroundUITestContract.messagesVideoHistoryLatestText : SurroundUITestContract.messagesShortHistoryLatestText,
                ]
                state.privateMessages.removeAll { $0.from.id == peer.id || $0.to.id == peer.id }
                let requestedCount = Int(ProcessInfo.processInfo.environment["SURROUND_UI_MESSAGES_SHORT_COUNT"] ?? "") ?? 4
                state.privateMessages += texts.prefix(min(4, max(1, requestedCount))).enumerated().map { index, text in
                    let outgoing = index == 1 || index == 2
                    let age = index < 2 ? 3 * 86_400 : 86_400
                    return OGSPrivateMessage(from: outgoing ? account : peer, to: outgoing ? peer : account,
                        content: OGSPrivateMessageContent(id: "messages-short-history-\(index)", message: text,
                            timestamp: latest.content.timestamp - Double(age) + Double(index * 60)))
                }
            }
            if SurroundUITestContract.includesMessagesOverflow, let account = state.user {
                // Keep the existing profiles, latest two messages, unread
                // conversations and ordering intact. Only this opt-in fixture
                // adds enough content to exercise actual scrolling.
                precondition(
                    Set(SurroundUITestContract.messagesOverflowFriendIDs).isDisjoint(with: profileUsers.keys),
                    "Messages overflow friends must not replace existing fixture profiles."
                )
                for (index, id) in SurroundUITestContract.messagesOverflowFriendIDs.enumerated() {
                    let friend = OGSUser(
                        username: SurroundUITestContract.messagesOverflowFriendUsername(index: index + 1),
                        id: id,
                        ranking: Double(22 + index % 8)
                    )
                    state.friends.append(friend)
                    state.cachedUsersById[id] = friend
                    profileUsers[id] = friend
                }
                let historyCount = SurroundUITestContract.messagesOverflowHistoryCount
                let olderMessages = state.privateMessages.flatMap { latest in
                    let peer = latest.from.id == account.id ? latest.to : latest.from
                    return (1...historyCount).map { index in
                        let isOutgoing = index.isMultiple(of: 2)
                        return OGSPrivateMessage(
                            from: isOutgoing ? account : peer,
                            to: isOutgoing ? peer : account,
                            content: OGSPrivateMessageContent(
                                id: SurroundUITestContract.messagesOverflowHistoryID(peerID: peer.id, index: index),
                                message: SurroundUITestContract.messagesOverflowHistoryText(username: peer.username, index: index),
                                timestamp: latest.content.timestamp - Double(historyCount - index + 1) * 3_600
                            )
                        )
                    }
                }
                if let friend = state.friends.first(where: { $0.id == SurroundUITestContract.messagesOverflowRecentFriendID }),
                   let latestTimestamp = state.privateMessages.map(\.content.timestamp).min() {
                    // The recent friend leads Friends without becoming the
                    // latest conversation or creating another unread thread.
                    state.privateMessages.append(OGSPrivateMessage(from: account, to: friend,
                        content: OGSPrivateMessageContent(id: "messages-fixture-recent-friend",
                            message: "Offline earlier conversation with \(friend.username)",
                            timestamp: latestTimestamp - 3_600)))
                }
                state.privateMessages = olderMessages + state.privateMessages
            }
            for message in state.privateMessages {
                for participant in [message.from, message.to]
                    where profileUsers[participant.id] == nil {
                    profileUsers[participant.id] = participant
                }
            }
            // Keep every offline profile's friendship state known, including
            // the older journeys that do not opt into incoming invitations.
            state.friendshipByPlayerID = profileUsers.mapValues { _ in OGSProfileFriendship.none }
            for friend in state.friends {
                state.friendshipByPlayerID[friend.id] = .friends
            }
            for invitation in state.friendInvitations {
                state.friendshipByPlayerID[invitation.fromUser.id] = .requestReceived
            }
            state.playerProfilesById = SurroundUITestContract.simulatesUnavailableProfile
                ? [:]
                : profileUsers.mapValues { originalUser in
                    var user = originalUser
                    if SurroundUITestContract.includesProfileContent {
                        if user.id == SurroundUITestContract.profileFixtureOwnerID {
                            // /full can provide role flags without a ui_class.
                            user.uiClass = nil
                            user.supporter = true
                        }
                        let stableOverall = user.id != SurroundUITestContract.profileFixturePickerFriendID
                        user.ratings = OGSRating(ratingByCategory: [
                            .overall: OGSCategoryRating(rating: 1875, deviation: stableOverall ? 45 : 200, volatility: 0.06),
                            .overall_19x19: OGSCategoryRating(rating: 1900, deviation: 55, volatility: 0.06),
                            .overall_9x9: OGSCategoryRating(rating: 1650, deviation: 160, volatility: 0.06),
                            .live_overall: OGSCategoryRating(rating: 1800, deviation: 60, volatility: 0.06),
                            .blitz_overall: OGSCategoryRating(rating: 1525, deviation: 175, volatility: 0.06),
                            .correspondence_overall: OGSCategoryRating(rating: 1950, deviation: 75, volatility: 0.06),
                        ])
                    }
                    let biographyBrowserLink = ProcessInfo.processInfo.environment["SURROUND_UI_BIOGRAPHY_BROWSER_URL"]
                        .map { "[Open local biography page](\($0))\n" } ?? ""
                    return OGSPlayerProfile(
                        user: user,
                        about: SurroundUITestContract.includesProfileBiography ? """
                        Weekend player from **Hà Nội**. Mostly correspondence — happy to play a teaching game.

                        ## About my Go
                        I enjoy *thoughtful games* and [JuniperStone](/player/314459).
                        [View a game](/game/68301595) · [OGS page](https://online-go.com/player/314459/?tab=games)
                        [Unavailable game](/game/999999999)
                        [Jump to escaped heading](#study%20%26%20review)
                        [Jump to text anchor](#text-anchor)
                        [Jump to empty anchor](#empty-anchor)

                        <div style="color:white;background:black;font-size:1px" onclick="alert('unsafe')">Readable biography</div>
                        <script>document.body.innerHTML = 'Unsafe script ran';</script>
                        <img src="https://example.invalid/biography.png" alt="Go board photograph">
                        <img src="https://example.invalid/biography2.png" alt="Second Go photograph">
                        <img src="javascript:alert('unsafe-image')" alt="Sanitizer-rejected Go photograph">
                        <audio src="https://example.invalid/audio.mp3"></audio>
                        <video src="https://example.invalid/video.mp4"></video>
                        [date=2026-10-04 time=09:30:00 timezone=Asia/Ho_Chi_Minh format=YYYY/MM/DD]
                        [date=2026-10-04 time=09:30:00 timezone=Asia/Ho_Chi_Minh format=unsupported]

                        <h2 id="study &amp; review">Escaped fragment destination</h2>
                        <p><a id="text-anchor">Text anchor destination</a></p>
                        <a id="empty-anchor"></a><p>Empty anchor destination</p>

                        ## Study notes
                        \(String(repeating: "I review my correspondence games slowly, compare ideas, and enjoy learning from other players.\n\n", count: 16))
                        \(biographyBrowserLink)
                        [More about JuniperStone](/player/314459)
                        """ : nil,
                        registrationDate: Date(timeIntervalSince1970: 1_443_657_600),
                        activeGames: SurroundUITestContract.simulatesUnavailableProfileSections ? nil : [],
                        versus: SurroundUITestContract.simulatesUnavailableProfileSections
                            ? nil : OGSProfileVersus(wins: 0, losses: 0, draws: 0),
                        friendship: state.friendshipByPlayerID[user.id]
                    )
                }
            if SurroundUITestContract.includesProfileContent,
               !SurroundUITestContract.simulatesUnavailableProfile,
               !SurroundUITestContract.simulatesUnavailableProfileSections,
               let profile = state.playerProfilesById?[SurroundUITestContract.profileFixtureOpponentID],
               let viewer = state.user,
               let source = state.activeGames[SurroundUITestContract.screenshotPrimaryGameID]?.gameData {
                func profileGame(id: Int, index: Int, finished: Bool) -> OGSGame {
                    var game = source
                    game.gameId = id
                    game.gameName = finished ? "Profile history \(index + 1)" : "Profile active game \(index + 1)"
                    let opponent = index == 5
                        ? OGSUser(username: "HistoryOtter", id: 910_001, ranking: 22)
                        : viewer
                    game.players.black = index.isMultiple(of: 2) ? profile.user : opponent
                    game.players.white = index.isMultiple(of: 2) ? opponent : profile.user
                    game.blackPlayerId = game.players.black.id
                    game.whitePlayerId = game.players.white.id
                    game.playerPool = [game.players.black.id: game.players.black, game.players.white.id: game.players.white]
                    game.clock.currentPlayerId = game.players.black.id
                    game.clock.currentPlayerColor = .black
                    game.phase = finished ? .finished : .play
                    game.outcome = finished ? (index == 2 ? "0 points" : "Resignation") : nil
                    // Recent outcomes are W/L/D/W/L from the viewer's
                    // perspective, reversing the profile's result on W/L.
                    game.winner = finished ? (index == 2 ? 0 : ([0, 3].contains(index) ? viewer.id : profile.id)) : nil
                    return game
                }
                let activeGames = SurroundUITestContract.profileFixtureActiveGameIDs.enumerated().map {
                    OGSProfileActiveGame(gameData: profileGame(id: $0.element, index: $0.offset, finished: false))
                }
                let historyIDs = SurroundUITestContract.usesShortProfileHistory
                    ? Array(SurroundUITestContract.profileFixtureHistoryGameIDs.prefix(2))
                    : SurroundUITestContract.profileFixtureHistoryGameIDs
                let historyGames = historyIDs.enumerated().map {
                    let game = Game(ogsGame: profileGame(id: $0.element, index: $0.offset, finished: true))
                    game.ogsRawData = [:]
                    if SurroundUITestContract.simulatesUnavailableHistoryPreview,
                       $0.offset == 0, let data = game.gameData {
                        // The rejecting offline transport makes this replay
                        // fail only when its row actually requests a preview.
                        // The other rows retain their real boards.
                        game.historySummary = FinishedGameSummary(
                            gameID: data.gameId,
                            blackPlayerID: data.players.black.id,
                            whitePlayerID: data.players.white.id,
                            width: data.width, height: data.height,
                            outcome: data.outcome,
                            blackLost: data.winner == data.players.white.id,
                            whiteLost: data.winner == data.players.black.id,
                            annulled: false, name: data.gameName,
                            handicap: data.handicap, komi: data.komi,
                            rules: data.rules, rengo: false, ranked: data.ranked,
                            speed: .rapid
                        )
                        game.gameData = nil
                        game.ogsRawData = nil
                        game.historyDetailState = .notRequested
                    }
                    return game
                }
                let recentResults: [OGSProfileVersusGame.Result] = [.win, .loss, .draw, .win, .loss]
                let recent = Array(zip(SurroundUITestContract.profileFixtureHistoryGameIDs, recentResults)).map {
                    OGSProfileVersusGame(gameID: $0.0, result: $0.1)
                }
                // Totals deliberately differ from the five recent results:
                // the profile must display the server record, not recount it.
                state.playerProfilesById?[profile.id] = OGSPlayerProfile(
                    user: profile.user,
                    about: profile.about,
                    registrationDate: profile.registrationDate,
                    activeGames: activeGames,
                    versus: OGSProfileVersus(wins: 14, losses: 9, draws: 1, history: recent),
                    friendship: profile.friendship
                )
                state.finishedGamesByPlayerId = [
                    profile.id: historyGames,
                    SurroundUITestContract.profileFixturePickerFriendID: [],
                ]
                #if targetEnvironment(macCatalyst)
                // The replay payloads have no listing timestamps. Supply
                // the summary a Mac profile row normally gets from /games
                // only in the opt-in profile fixture.
                for (index, game) in (state.finishedGamesSnapshot ?? []).enumerated() {
                    guard let data = game.gameData, game.historySummary == nil else { continue }
                    game.historySummary = FinishedGameSummary(
                        gameID: data.gameId,
                        blackPlayerID: data.players.black.id, whitePlayerID: data.players.white.id,
                        width: data.width, height: data.height, outcome: data.outcome,
                        blackLost: data.winner == data.players.white.id,
                        whiteLost: data.winner == data.players.black.id,
                        annulled: false, name: data.gameName,
                        ended: Date(timeIntervalSince1970: 1_791_568_800 - Double(index * 86_400)),
                        handicap: data.handicap, komi: data.komi, rules: data.rules,
                        rengo: data.rengo, ranked: data.ranked, speed: game.resolvedSpeed
                    )
                }
                #endif
            }
            if SurroundUITestContract.simulatesUnavailableProfileSections {
                // Reuse the rejecting transport to exercise independent
                // history failure without breaking the loaded identity.
                state.finishedGamesSnapshot = nil
                state.finishedGamesByPlayerId = nil
            }
            if SurroundUITestContract.simulatesAutomatchRestoration {
                // The no-op websocket never answers `automatch/list`, so the
                // window stays open for the whole test.
                state.isReconcilingAutomatches = true
            }
            var delayedHistory = SurroundUITestContract.includesMessagesDelayedHistory
                ? state.privateMessages.filter { $0.from.id == 765826 || $0.to.id == 765826 }
                : []
            if !delayedHistory.isEmpty {
                let mode = ProcessInfo.processInfo.environment["SURROUND_UI_MESSAGES_REPLAY_MODE"] ?? "backfill"
                let initial = mode == "empty" ? []
                    : mode == "append" ? Array(delayedHistory.prefix(2)) : Array(delayedHistory.suffix(1))
                state.privateMessages.removeAll { $0.from.id == 765826 || $0.to.id == 765826 }
                state.privateMessages += initial
                if mode == "empty", let peer = delayedHistory.first?.from {
                    state.friends.insert(peer, at: 0)
                    state.friendshipByPlayerID[peer.id] = .friends
                }
            }
            if SurroundUITestContract.includesMessagesIncoming, let account = state.user,
               let latest = state.privateMessages.last(where: { $0.from.id == 765826 || $0.to.id == 765826 }) {
                let peer = latest.from.id == account.id ? latest.to : latest.from
                delayedHistory = [SurroundUITestContract.messagesIncomingFirstText,
                                  SurroundUITestContract.messagesIncomingLatestText].enumerated().map { index, text in
                    OGSPrivateMessage(from: peer, to: account, content: OGSPrivateMessageContent(
                        id: "messages-incoming-\(index)", message: text,
                        timestamp: latest.content.timestamp + Double(index + 1) * 60))
                }
            }
            if SurroundUITestContract.includesMessagesLoading,
               ProcessInfo.processInfo.environment["SURROUND_UI_MESSAGES_LOADING_EMPTY"] == "1" {
                state.friends = []
                state.friendInvitations = []
                state.privateMessages = []
            }
            // What OGS's `me/blocks` would list for the fixture account. The
            // service filters the state above by it; no fixture leaves out a
            // blocked player's lines, messages or requests by itself.
            state.blockedPlayers = SurroundUITestContract.blockedPlayerIDs.map {
                OGSBlockedPlayer(playerID: $0, blockChat: true, blockGames: true)
            }
            // Captures keep their own data: no Activity state or superchat, and
            // no Debug commands, unless player searches are held (below).
            let isCapture = SurroundUITestContract.isCapturingAppStoreScreenshots
                || SurroundUITestContract.isCapturingCompatibilityScreenshots
            let startsOffline = !isCapture
                && (ActivityFixtures.selected?.connection == .offline || startsSignedOutOffline)
            if startsOffline {
                state.socketStatus = .reconnecting
            }
            let rehearsesScoring = !isCapture && ProcessInfo.processInfo.arguments.contains(
                SurroundUITestContract.scoringReviewLaunchArgument
            )
            let service = OGSService(
                environment: .current,
                httpClient: SurroundUITestRejectingHTTPClient(),
                preferences: userDefaults,
                ogsWebsocket: SurroundUITestNoOpWebsocket(
                    status: startsOffline ? .reconnecting : .connected,
                    scoringMarks: rehearsesScoring ? state.activeGames.compactMapValues {
                        $0.gamePhase == .stoneRemoval ? $0.currentPosition.removedStones : nil
                    } : [:]
                ),
                connectsAutomatically: false,
                usesSurroundOverviewService: false,
                enablesAppSideEffects: false,
                startsTimers: false,
                installsObservers: false,
                remoteSettings: OGSRemoteSetting(preferences: userDefaults),
                initialState: state
            )
            if !isCapture {
                // Every window reports to, and is covered from, the app's one
                // superchat store, and hears the Debug superchat commands.
                service.superchatStore = .shared
                SuperchatDebugCommands.register(service)
            } else if SurroundUITestContract.includesMessagesLoading {
                SuperchatDebugCommands.startListening()
            }
            if SurroundUITestContract.ticksFixtureClocks {
                FixtureClockTicker.start(Array(state.activeGames.values) + Array(state.publicGames.values))
            }
            if SurroundUITestContract.includesMessagesMarketing {
                for friend in state.friends {
                    service.markPrivateMessageThreadAsRead(peerId: friend.id)
                }
            }
            if !delayedHistory.isEmpty {
                MessagesHistoryReplayUITestGate.pending[ObjectIdentifier(service)] = delayedHistory
            }
            if SurroundUITestContract.includesMessagesLoading,
               ProcessInfo.processInfo.environment["SURROUND_UI_MESSAGES_LOADING_INITIAL"] == "1" {
                service.applyMessagesLoadingUITestAction(.beginRead)
            }
            return service
        }

        var state = BootstrapState()

        if !SurroundUITestContract.isCapturingAppStoreScreenshots
            && !SurroundUITestContract.isCapturingCompatibilityScreenshots
        {
            if !previewOpeningEnabled && !SurroundUITestContract.isClearingAppStoreScreenshotWidgetFixture {
                clearAppStoreScreenshotWidgetFixture()
            }

            func makeGeneratedGame(
                from source: Game,
                blackUsername: String,
                whiteUsername: String
            ) -> Game {
                guard var gameData = source.gameData else {
                    preconditionFailure("The bundled UI-test fixture must contain game data.")
                }

                gameData.players.black.username = blackUsername
                gameData.players.white.username = whiteUsername
                if var playerPool = gameData.playerPool {
                    playerPool[gameData.players.black.id] = gameData.players.black
                    playerPool[gameData.players.white.id] = gameData.players.white
                    gameData.playerPool = playerPool
                }

                let game = Game(ogsGame: gameData)
                game.ogsRawData = [:]
                return game
            }

            let fixtureGame: Game
            if previewOpeningEnabled {
                fixtureGame = makePreviewOpening()
            } else {
                fixtureGame = makeGeneratedGame(
                    from: TestData.Ongoing19x19wBot2,
                    blackUsername: "OrbitFox",
                    whiteUsername: "PuzzleHeron"
                )
                // Its bundled clock would read 0:00, low on time: a frozen 30
                // minutes on the user's move, from the launch's second.
                ActivityFixtures.startPlainJourneyTurn(of: fixtureGame, at: launchSecond)
            }
            precondition(fixtureGame.ogsID == SurroundUITestContract.fixtureGameID)

            guard let fixtureUser = fixtureGame.whitePlayer else {
                preconditionFailure("The bundled UI-test fixture must contain a white player.")
            }
            state.user = fixtureUser
            state.isLoggedIn = true
            state.socketStatus = .connected
            state.isLoadingOverview = false

            if !SurroundUITestContract.simulatesHomeFinishedOnly {
                state.activeGames[SurroundUITestContract.fixtureGameID] = fixtureGame
            }

            if SurroundUITestContract.simulatesLiveGameBannerNavigation {
                for gameID in SurroundUITestContract.liveBannerCorrespondenceGameIDs {
                    var gameData = fixtureGame.gameData!
                    gameData.gameId = gameID
                    gameData.timeControl = TimeControlSystem.Fischer(
                        initialTime: 3 * 86_400,
                        timeIncrement: 86_400,
                        maxTime: 7 * 86_400
                    ).timeControlObject
                    let correspondenceGame = Game(ogsGame: gameData)
                    correspondenceGame.ogsRawData = [:]
                    state.activeGames[gameID] = correspondenceGame
                }

                // Game history needs one openable row so the journey can cover
                // the two-level pop out of a finished game's detail.
                guard var historyData = TestData.Scored19x19Korean.gameData else {
                    preconditionFailure("The bundled history fixture must contain game data.")
                }
                historyData.gameId = SurroundUITestContract.liveBannerHistoryGameID
                historyData.phase = .finished
                // A finished game still reports this user as a participant.
                // Realtime history must not claim to own the live-game picker
                // for a different, currently active game.
                historyData.timeControl = TimeControlSpeed.live.defaultTimeOptions[0].timeControlObject
                // Like OGS's game_history endpoint, the fixture feed lists only
                // games the requested player took part in.
                if var playerPool = historyData.playerPool {
                    playerPool[historyData.players.white.id] = nil
                    playerPool[fixtureUser.id] = fixtureUser
                    historyData.playerPool = playerPool
                }
                historyData.players.white = fixtureUser
                historyData.whitePlayerId = fixtureUser.id
                let historyGame = Game(ogsGame: historyData)
                historyGame.ogsRawData = [:]
                state.finishedGamesSnapshot = [historyGame]

                if SurroundUITestContract.ticksFixtureClocks {
                    // Its clock last moved years ago and would read 0:00.
                    startTurnAtLaunch(fixtureGame, seconds: 1_800)
                }
                if SurroundUITestContract.gameControlDrivers.addsConditionalMovesGame {
                    let game = liveBannerConditionalMovesGame(from: fixtureGame, user: fixtureUser)
                    state.activeGames[SurroundUITestContract.conditionalMovesFixtureGameID] = game
                    let opponent = AppStoreScreenshotProfileData.cobaltFoxOpening.blackPlayer
                    state.cachedUsersById[opponent.id] = opponent
                }
            }

            if SurroundUITestContract.simulatesWidgetDeepLinkRouting {
                let replacementGame = makeGeneratedGame(
                    from: TestData.Ongoing19x19wBot1,
                    blackUsername: "CedarPanda",
                    whiteUsername: "CloudBadger"
                )
                precondition(
                    replacementGame.ogsID
                        == SurroundUITestContract.widgetRoutingSecondGameID
                )
                state.activeGames[
                    SurroundUITestContract.widgetRoutingSecondGameID
                ] = replacementGame
            }

            if SurroundUITestContract.simulatesHomeStates {
                // Home rows in states the plain fixture lacks. The user plays
                // White; clocks count down from launch.
                func makeHomeStateGame(
                    _ gameID: Int,
                    system: TimeControlSystem,
                    tagsSpeed: Bool = true,
                    userToMove: Bool,
                    userTime: Double,
                    opponentTime: Double,
                    pauseControlJSON: String? = nil,
                    phase: OGSGamePhase = .play
                ) -> Game {
                    var gameData = fixtureGame.gameData!
                    gameData.gameId = gameID
                    var timeControl = system.timeControlObject
                    if !tagsSpeed {
                        timeControl.codingData.speed = nil
                    }
                    gameData.timeControl = timeControl
                    gameData.phase = phase
                    if gameID == SurroundUITestContract.homeStatesStoneRemovalGameID,
                       ProcessInfo.processInfo.arguments.contains(SurroundUITestContract.scoringReviewLaunchArgument) {
                        // White E2 and F2 are dead. A1 is a neutral point.
                        gameData.removed = BoardPosition.positionString(fromPoints: [[17, 4], [17, 5], [18, 0]])
                        gameData.autoScoringDone = true
                    }
                    let toMove: StoneColor = userToMove ? .white : .black
                    gameData.clock.currentPlayerColor = toMove
                    gameData.clock.currentPlayerId = toMove == .white
                        ? gameData.players.white.id : gameData.players.black.id
                    gameData.clock.whiteTime = ThinkingTime(thinkingTime: userTime, thinkingTimeLeft: userTime)
                    gameData.clock.blackTime = ThinkingTime(thinkingTime: opponentTime, thinkingTimeLeft: opponentTime)
                    let now = Date().timeIntervalSince1970 * 1_000
                    let remaining = userToMove ? userTime : opponentTime
                    gameData.clock.lastMoveTime = now
                    gameData.clock.expiration = now + remaining * 1_000
                    gameData.clock.timeUntilExpiration = remaining
                    gameData.clock.pausedTime = nil
                    gameData.clock.started = true
                    gameData.pauseControl = pauseControlJSON.map {
                        try! JSONDecoder().decode(OGSPauseControl.self, from: Data($0.utf8))
                    }
                    gameData.clock.pauseControl = gameData.pauseControl
                    let game = Game(ogsGame: gameData)
                    game.ogsRawData = [:]
                    return game
                }

                let correspondence = TimeControlSystem.Fischer(
                    initialTime: 3 * 86_400, timeIncrement: 86_400, maxTime: 7 * 86_400
                )
                for game in [
                    makeHomeStateGame(SurroundUITestContract.homeStatesLowTimeGameID,
                                      system: correspondence, userToMove: true,
                                      userTime: 22_320, opponentTime: 410_400),
                    makeHomeStateGame(SurroundUITestContract.homeStatesPausedGameID,
                                      system: correspondence, userToMove: true,
                                      userTime: 190_020, opponentTime: 301_380,
                                      pauseControlJSON: #"{"weekend": true}"#),
                    makeHomeStateGame(SurroundUITestContract.homeStatesStoneRemovalGameID,
                                      system: correspondence, userToMove: false,
                                      userTime: 160_440, opponentTime: 98_220,
                                      phase: .stoneRemoval),
                    makeHomeStateGame(SurroundUITestContract.homeStatesNoSpeedGameID,
                                      system: .Simple(perMove: 2 * 86_400), tagsSpeed: false,
                                      userToMove: false, userTime: 120_660, opponentTime: 90_180),
                    makeHomeStateGame(SurroundUITestContract.homeStatesUnknownClockGameID,
                                      system: .Unknown("future-clock"),
                                      userToMove: true, userTime: 86_400, opponentTime: 86_400),
                    // Scoring waits on the user's acceptance whoever's clock
                    // ran last, so Home lists it under Your move.
                    makeHomeStateGame(SurroundUITestContract.homeStatesUnknownClockScoringGameID,
                                      system: .Unknown("future-clock"),
                                      userToMove: false, userTime: 86_400, opponentTime: 86_400,
                                      phase: .stoneRemoval),
                ] {
                    state.activeGames[game.ogsID!] = game
                }
            }

            if SurroundUITestContract.simulatesHomeFinishedOnly {
                guard var historyData = TestData.Scored19x19Korean.gameData else {
                    preconditionFailure("The bundled history fixture must contain game data.")
                }
                historyData.gameId = SurroundUITestContract.homeFinishedOnlyHistoryGameID
                historyData.phase = .finished
                if var playerPool = historyData.playerPool {
                    playerPool[historyData.players.white.id] = nil
                    playerPool[fixtureUser.id] = fixtureUser
                    historyData.playerPool = playerPool
                }
                historyData.players.white = fixtureUser
                historyData.whitePlayerId = fixtureUser.id
                let historyGame = Game(ogsGame: historyData)
                historyGame.ogsRawData = [:]
                state.finishedGamesSnapshot = [historyGame]
            }

            let publicGame = makeGeneratedGame(
                from: TestData.Ongoing19x19HandicappedWithNoInitialState,
                blackUsername: "WillowKnight",
                whiteUsername: "EmberRook"
            )
            state.publicGames[publicGame.ogsID!] = publicGame
            state.sortedPublicGames = [publicGame]
            for player in [
                fixtureGame.blackPlayer,
                fixtureGame.whitePlayer,
                publicGame.blackPlayer,
                publicGame.whitePlayer,
            ].compactMap({ $0 }) {
                state.cachedUsersById[player.id] = player
            }

            if state.finishedGamesSnapshot == nil {
                // Default to a deterministic empty history. A journey that
                // installed its own rows above keeps them.
                state.finishedGamesSnapshot = []
            }
            if startsSignedOutOffline {
                // No account: the public games, which OGS shows anyone, and
                // nothing of the user's. makeService starts the socket down.
                var signedOut = BootstrapState()
                signedOut.isLoadingOverview = false
                signedOut.publicGames = state.publicGames
                signedOut.sortedPublicGames = state.sortedPublicGames
                signedOut.cachedUsersById = state.cachedUsersById
                signedOut.finishedGamesSnapshot = []
                state = signedOut
            }
            if let service = ActivityFixtures.selectedService(from: state, make: { makeService(from: $0) }) {
                return service
            }
            return makeService(from: state)
        }

        let fixtureUser = AppStoreScreenshotProfileData.profileOwner
        state.user = fixtureUser
        state.isLoggedIn = true
        state.cachedUsersById[fixtureUser.id] = fixtureUser
        if SurroundUITestContract.isCapturingCompatibilityScreenshots {
            state.privateMessages = OGSPrivateMessage.sampleData
        }
        state.socketStatus = .connected
        state.isLoadingOverview = false

        if SurroundUITestContract.isCapturingCompatibilityScreenshots,
           (SurroundUITestContract.compatibilityScene == .quickMatch || previewIntroEnabled) {
            let available = OGSAutomatchAvailableEntry([
                "uuid": "f0050bcf-f5fc-46c8-9ed6-01dfd898e100",
                "player": [
                    "id": 814_459,
                    "bounded_rank": fixtureUser.ranking!,
                ],
                "preferences": [
                    "lower_rank_diff": 3,
                    "upper_rank_diff": 3,
                    "size_speed_options": [[
                        "size": "9x9",
                        "speed": "rapid",
                        "system": "fischer",
                    ]],
                ],
            ])!
            state.automatchAvailableEntryByID[available.uuid] = available
            state.quickMatchPopularityStats =
                OGSQuickMatchPopularityStats(jsonObject: [
                    "9x9": [
                        "rapid": ["fischer": 1, "byoyomi": 3],
                        "live": ["fischer": 6],
                    ],
                    "13x13": ["rapid": ["fischer": 40]],
                    "19x19": ["rapid": ["fischer": 50]],
                ])!
        }

        var correspondenceTimeControl =
            TimeControlSpeed.correspondence.defaultTimeOptions[0]
                .timeControlObject
        correspondenceTimeControl.pauseOnWeekends = true
        let preferredSettings = [
            OGSChallengeTemplate(
                game: OGSChallengeTemplate.GameDetail(
                    width: 9,
                    height: 9,
                    ranked: true,
                    handicap: -1,
                    disableAnalysis: false,
                    name: "Live 9×9",
                    rules: .japanese,
                    timeControl:
                        TimeControlSpeed.live.defaultTimeOptions[0]
                            .timeControlObject
                )
            ),
            OGSChallengeTemplate(
                game: OGSChallengeTemplate.GameDetail(
                    width: 19,
                    height: 19,
                    ranked: true,
                    handicap: -1,
                    disableAnalysis: false,
                    name: "Correspondence 19×19",
                    rules: .japanese,
                    timeControl: correspondenceTimeControl
                )
            ),
        ]
        precondition(
            preferredSettings.count == 2
                && preferredSettings.map { $0.game.timeControl.speed }
                    == [.live, .correspondence],
            "The App Store fixture must contain one live and one correspondence preferred setting."
        )
        state.preferredGameSettings = Set(preferredSettings)

        let preferredSettingsEncoder = JSONEncoder()
        preferredSettingsEncoder.keyEncodingStrategy = .convertToSnakeCase
        let preferredSettingsData = try! preferredSettingsEncoder.encode(
            preferredSettings
        )
        guard let preferredSettingsJSON = try! JSONSerialization.jsonObject(
            with: preferredSettingsData
        ) as? [[String: Any]] else {
            preconditionFailure(
                "The App Store preferred settings could not be encoded."
            )
        }
        precondition(
            OGSRemoteSettingKey<[OGSChallengeTemplate]>
                .preferredGameSettings
                .saveIfValid(
                    settings: preferredSettingsJSON,
                    replication: .RemoteOverwritesLocal,
                    modified: Date(timeIntervalSince1970: 1_720_000_000),
                    preferences: userDefaults
                ),
            "The App Store preferred settings could not be persisted."
        )

        func applyProfileData(
            _ fixture: AppStoreScreenshotProfileGame,
            to gameData: inout OGSGame
        ) {
            gameData.gameId = fixture.id
            gameData.gameName = fixture.gameName
            gameData.players = OGSGame.Players(
                black: fixture.blackPlayer,
                white: fixture.whitePlayer
            )
            gameData.blackPlayerId = fixture.blackPlayer.id
            gameData.whitePlayerId = fixture.whitePlayer.id
            gameData.width = 19
            gameData.height = 19
            gameData.handicap = fixture.handicap
            gameData.initialPlayer = .black
            gameData.initialState = OGSGame.InitialState(black: "", white: "")
            gameData.komi = fixture.komi
            gameData.ranked = true
            gameData.rules = fixture.rules
            gameData.moves = fixture.moves

            gameData.playerPool = nil
            gameData.rengo = false
            gameData.rengoTeams = nil
            gameData.rengoCasualMode = nil
            gameData.tournamentId = nil
            gameData.ladderId = nil
            gameData.pauseControl = nil
            gameData.undoRequested = nil
            gameData.removed = nil
            gameData.score = nil
            gameData.autoScoringDone = nil
            for moveIndex in gameData.moves.indices {
                gameData.moves[moveIndex].extra = nil
            }

            gameData.clock.blackPlayerId = fixture.blackPlayer.id
            gameData.clock.whitePlayerId = fixture.whitePlayer.id
            gameData.clock.pausedTime = nil
            gameData.clock.pauseControl = nil
            gameData.clock.blackTimeUntilAutoResign = nil
            gameData.clock.whiteTimeUntilAutoResign = nil
            gameData.clock.autoResignTime = [:]

            for player in [fixture.blackPlayer, fixture.whitePlayer] {
                state.cachedUsersById[player.id] = player
            }
        }

        func makeFixtureGame(
            from fixture: AppStoreScreenshotProfileGame,
            clock: AppStoreScreenshotActiveClockFixture,
            disableAnalysis: Bool = false,
            prefixMoveCount: Int? = nil
        ) -> Game {
            guard var gameData = TestData.Ongoing19x19wBot2.gameData else {
                preconditionFailure("The bundled UI-test game fixture must contain game data.")
            }

            applyProfileData(fixture, to: &gameData)
            if let prefixMoveCount {
                precondition(
                    prefixMoveCount > 0
                        && prefixMoveCount < gameData.moves.count,
                    "Active compatibility fixtures must use an early position."
                )
                gameData.moves = Array(
                    gameData.moves.prefix(prefixMoveCount)
                )
            }
            precondition(
                gameData.moves.count < fixture.sourceMoveCount,
                "Active App Store fixtures must use an early position from a finished profile game."
            )
            gameData.phase = .play
            gameData.outcome = nil
            gameData.winner = nil
            gameData.disableAnalysis = disableAnalysis

            gameData.timeControl = clock.timeControl.timeControlObject

            let currentPlayerColor: StoneColor = gameData.moves.count.isMultiple(of: 2)
                ? .black
                : .white
            gameData.clock.currentPlayerColor = currentPlayerColor
            gameData.clock.currentPlayerId = currentPlayerColor == .black
                ? gameData.players.black.id
                : gameData.players.white.id
            gameData.clock.blackPlayerId = gameData.players.black.id
            gameData.clock.whitePlayerId = gameData.players.white.id

            gameData.clock.blackTime = ThinkingTime(
                thinkingTime: Double(clock.blackTimeRemaining),
                thinkingTimeLeft: Double(clock.blackTimeRemaining)
            )
            gameData.clock.whiteTime = ThinkingTime(
                thinkingTime: Double(clock.whiteTimeRemaining),
                thinkingTimeLeft: Double(clock.whiteTimeRemaining)
            )
            let currentPlayerTimeRemaining = Double(
                clock.timeRemaining(for: currentPlayerColor)
            )
            let now = Date().timeIntervalSince1970 * 1_000
            gameData.clock.lastMoveTime = now
            gameData.clock.expiration =
                now + currentPlayerTimeRemaining * 1_000
            gameData.clock.timeUntilExpiration = currentPlayerTimeRemaining
            gameData.clock.pausedTime = nil
            gameData.clock.pauseControl = nil
            gameData.clock.started = true

            let game = Game(ogsGame: gameData)
            game.ogsRawData = [:]
            return game
        }

        func move(
            fromGoCoordinate coordinate: String,
            boardSize: Int = 19
        ) -> Move {
            let columns = Array("ABCDEFGHJKLMNOPQRST")
            let normalizedCoordinate = coordinate.uppercased()
            guard
                let columnLabel = normalizedCoordinate.first,
                let column = columns.firstIndex(of: columnLabel),
                let rowNumber = Int(normalizedCoordinate.dropFirst()),
                column < boardSize,
                (1...boardSize).contains(rowNumber)
            else {
                preconditionFailure(
                    "Invalid \(boardSize)x\(boardSize) Go coordinate: \(coordinate)"
                )
            }
            return .placeStone(boardSize - rowNumber, column)
        }

        @discardableResult
        func addAnalysisVariation(
            to game: Game,
            fromMoveNumber: Int,
            coordinates: [String]
        ) -> BoardPosition {
            guard var position = game.positionByLastMoveNumber[fromMoveNumber] else {
                preconditionFailure(
                    "Missing analysis base position at move \(fromMoveNumber)."
                )
            }
            for coordinate in coordinates {
                do {
                    position = try game.makeMove(
                        move: move(fromGoCoordinate: coordinate),
                        fromAnalyticsPosition: position
                    )
                } catch {
                    preconditionFailure(
                        "Illegal analysis move \(coordinate): \(error)"
                    )
                }
            }
            return position
        }

        guard let correspondenceClock = OGSQuickMatchClockPreset.preset(
            boardSize: 19, speed: .correspondence, system: .fischer
        )?.timeControl else {
            preconditionFailure("The primary screenshot game requires the correspondence Quick Match preset.")
        }
        let copperKoiClock = AppStoreScreenshotActiveClockFixture(
            timeControl: correspondenceClock,
            blackTimeRemaining: 211_620,  // 2d 10h 47m, including the last move's 1-day increment
            whiteTimeRemaining: 198_720  // 2d 7h 12m
        )
        // Home sorts opponent-turn cards by the user's remaining time. The
        // alignment journey needs CopperKoi, IndigoCrane, then CobaltFox so
        // the two planned games occupy neighboring columns before the no-plan game.
        let alignsHomeBoards = SurroundUITestContract.simulatesHomeBoardAlignment
        let cobaltFoxClock = AppStoreScreenshotActiveClockFixture(
            timeControl: .Simple(perMove: 3 * 86_400),
            blackTimeRemaining: 66_360,  // 18h 26m
            whiteTimeRemaining: alignsHomeBoards ? 241_680 : 184_080  // 67h 08m / 51h 08m
        )
        let indigoCraneClock = AppStoreScreenshotActiveClockFixture(
            timeControl: .Simple(perMove: 3 * 86_400),
            blackTimeRemaining: 207_780,  // 57h 43m
            whiteTimeRemaining: alignsHomeBoards ? 224_340 : 80_340  // 62h 19m / 22h 19m
        )
        let mapleRidgeClock = AppStoreScreenshotActiveClockFixture(
            timeControl: .Simple(perMove: 4 * 86_400),
            blackTimeRemaining: 276_540,  // 76h 49m
            whiteTimeRemaining: 129_960  // 36h 06m
        )
        let fixtureGame = makeFixtureGame(
            from: AppStoreScreenshotProfileData.copperKoiOpening,
            clock: copperKoiClock,
            disableAnalysis: SurroundUITestContract.simulatesAnalysisDisabled,
            prefixMoveCount: SurroundUITestContract
                .simulatesHomeBoardAlignment ? 47 : nil
        )
        precondition(
            fixtureGame.ogsID == SurroundUITestContract.screenshotPrimaryGameID
        )
        if !SurroundUITestContract.simulatesHomeBoardAlignment {
            precondition(
                fixtureGame.currentPosition.lastMoveNumber
                    == SurroundUITestContract
                        .screenshotConditionalMoveRootMoveNumber
                    && fixtureGame.currentPosition.lastMove?.toOGSString()
                        == "cq"
                    && fixtureGame.stoneColor(of: fixtureUser) == .black
                    && fixtureGame.currentPosition.nextToMove == .white,
                "The primary screenshot fixture must end at move 101 (cq) with White to move."
            )
        }
        if SurroundUITestContract.simulatesAnalysisDisabled {
            precondition(
                fixtureGame.positionByLastMoveNumber[
                    SurroundUITestContract.screenshotAnalysisSelectedMoveNumber
                ] != nil,
                "The playback fixture must include its selected main-line move."
            )
        } else {
            let analysisBaseMoveNumber =
                SurroundUITestContract.screenshotAnalysisBaseMoveNumber
            addAnalysisVariation(
                to: fixtureGame,
                fromMoveNumber: analysisBaseMoveNumber,
                coordinates: ["C14", "C12"]
            )
            addAnalysisVariation(
                to: fixtureGame,
                fromMoveNumber: analysisBaseMoveNumber,
                coordinates: ["B6", "B7", "B5", "C8"]
            )
            let selectedAnalysisPosition = addAnalysisVariation(
                to: fixtureGame,
                fromMoveNumber: analysisBaseMoveNumber,
                coordinates: ["B6", "B7", "B5", "C14", "F17"]
            )
            precondition(
                selectedAnalysisPosition.lastMoveNumber
                    == SurroundUITestContract.screenshotAnalysisSelectedMoveNumber
            )
            precondition(
                selectedAnalysisPosition.lastMove == .placeStone(
                    SurroundUITestContract.screenshotAnalysisSelectedRow,
                    SurroundUITestContract.screenshotAnalysisSelectedColumn
                )
            )
        }
        fixtureGame.addChatLine(
            makeChatLine(
                id: "app-store-chat-1",
                moveNumber: 0,
                body: "Good luck — have a great game!",
                user: fixtureUser
            )
        )
        fixtureGame.addChatLine(
            makeChatLine(
                id: "app-store-chat-2",
                moveNumber: 1,
                body: "Thanks, you too.",
                user: fixtureGame.whitePlayer!
            )
        )
        precondition(
            fixtureGame.chatLog.map(\.id) == [
                "app-store-chat-1",
                "app-store-chat-2",
            ]
                && fixtureGame.chatLog[0].moveNumber == 0
                && fixtureGame.chatLog[0].user.id == fixtureUser.id
                && fixtureGame.chatLog[1].moveNumber == 1
                && fixtureGame.chatLog[1].user.id
                    == fixtureGame.whitePlayer?.id,
            "The primary screenshot fixture must preserve its opening chat exchange."
        )
        if SurroundUITestContract.simulatesHomeBoardAlignment {
            let topConditionalMovePlan = try! ConditionalMovePlan(
                gameID: fixtureGame.ogsID!,
                ownerID: fixtureUser.id,
                rootMoveNumber: fixtureGame.currentPosition.lastMoveNumber,
                paths: [[.pass, .pass]]
            )
            precondition(
                fixtureGame.stoneColor(of: fixtureUser) == .black
                    && fixtureGame.currentPosition.nextToMove == .white
                    && fixtureGame.setConditionalMovePlan(
                        topConditionalMovePlan,
                        expectedOwnerID: fixtureUser.id
                    )
                    && !fixtureGame.conditionalMoveBranches.isEmpty,
                "The board-alignment fixture must show a conditional-moves button above its board."
            )
        } else {
            fixtureGame.addChatLine(
                makeChatLine(
                    id: "app-store-chat-variation",
                    moveNumber: 91,
                    channel: .personal,
                    body: [
                        "type": "analysis",
                        "from": 91,
                        "moves": "iihhhicq",
                        "name": "Get back to bottom left after this",
                    ] as [String: Any],
                    user: fixtureUser
                )
            )
            precondition(
                fixtureGame.chatLog.map(\.id) == [
                    "app-store-chat-1",
                    "app-store-chat-2",
                    "app-store-chat-variation",
                ]
                    && fixtureGame.chatLog[2].moveNumber == 91
                    && fixtureGame.chatLog[2].channel.rawValue == "personal"
                    && fixtureGame.chatLog[2].user.id == fixtureUser.id
                    && fixtureGame.chatLog[2].variationData
                        == OGSChatLineVariation(
                            fromMoveNumber: 91,
                            moves: "iihhhicq",
                            name: "Get back to bottom left after this"
                        )
                    && fixtureGame.chatLog[2].variation != nil,
                "The primary screenshot fixture must materialize its Personal shared variation."
            )
            let screenshotConditionalMovePaths =
                SurroundUITestContract.screenshotConditionalMovePaths.map {
                    try! Move.fromMoveString(
                        moveString: $0.joined(),
                        boardWidth: fixtureGame.width,
                        boardHeight: fixtureGame.height
                    )
                }
            let screenshotConditionalMovePlan = try! ConditionalMovePlan(
                gameID: fixtureGame.ogsID!,
                ownerID: fixtureUser.id,
                rootMoveNumber:
                    SurroundUITestContract
                        .screenshotConditionalMoveRootMoveNumber,
                paths: screenshotConditionalMovePaths
            )
            guard let validatedScreenshotConditionalMovePlan =
                screenshotConditionalMovePlan.validated(
                    width: fixtureGame.width,
                    height: fixtureGame.height
                )
            else {
                preconditionFailure(
                    "The root-101 screenshot conditional plan must validate."
                )
            }
            let orderedPathStrings = validatedScreenshotConditionalMovePlan
                .orderedPaths()
                .map { $0.moves.map { $0.toOGSString() } }
            precondition(
                orderedPathStrings.count == 2
                    && Set(orderedPathStrings)
                        == Set(
                            SurroundUITestContract
                                .screenshotConditionalMovePaths
                        ),
                "Both screenshot conditional paths must survive plan validation."
            )
            precondition(
                fixtureGame.setConditionalMovePlan(
                    validatedScreenshotConditionalMovePlan,
                    expectedOwnerID: fixtureUser.id
                )
                    && fixtureGame.conditionalMoveBranches.count == 2
                    && Set(fixtureGame.conditionalMoveBranches.map(\.id))
                        == Set(
                            SurroundUITestContract
                                .screenshotConditionalMoveBranchIDs
                        ),
                "The primary screenshot fixture must project exactly two root-101 conditional branches."
            )
        }

        if SurroundUITestContract
            .addsStructuredChatFormatsToCompatibilityFixture
        {
            var botUser = fixtureGame.whitePlayer!
            botUser.id = 0
            botUser.username = "DangoApp"
            botUser.uiClass = "bot"

            fixtureGame.addChatLine(
                makeChatLine(
                    id: SurroundUITestContract
                        .structuredChatTranslatedLineID,
                    moveNumber: nil,
                    body: [
                        "type": "translated",
                        "en": SurroundUITestContract
                            .structuredChatTranslatedText,
                        "ja": "翻訳済みのシステム通知",
                    ] as [String: Any],
                    user: botUser
                )
            )
            fixtureGame.addChatLine(
                makeChatLine(
                    id: SurroundUITestContract.structuredChatReviewLineID,
                    moveNumber: nil,
                    body: [
                        "type": "review",
                        "review_id": SurroundUITestContract
                            .structuredChatReviewID,
                    ] as [String: Any],
                    user: fixtureUser
                )
            )
            fixtureGame.addChatLine(
                makeChatLine(
                    id: SurroundUITestContract.structuredChatHiddenLineID,
                    moveNumber: nil,
                    channel: .hidden,
                    body: SurroundUITestContract.structuredChatHiddenText,
                    user: fixtureUser
                )
            )
            fixtureGame.addChatLine(
                makeChatLine(
                    id: SurroundUITestContract
                        .structuredChatThirdPersonLineID,
                    moveNumber: nil,
                    body: "/me " + SurroundUITestContract
                        .structuredChatThirdPersonText,
                    user: fixtureGame.whitePlayer!
                )
            )
            fixtureGame.addChatLine(
                makeChatLine(
                    id: SurroundUITestContract
                        .structuredChatAnalysisLineID,
                    moveNumber: 91,
                    body: [
                        "type": "analysis",
                        "name": SurroundUITestContract
                            .structuredChatAnalysisText,
                    ] as [String: Any],
                    user: fixtureGame.whitePlayer!
                )
            )
            precondition(
                fixtureGame.chatLog.suffix(5).map(\.id) == [
                    SurroundUITestContract.structuredChatTranslatedLineID,
                    SurroundUITestContract.structuredChatReviewLineID,
                    SurroundUITestContract.structuredChatHiddenLineID,
                    SurroundUITestContract.structuredChatThirdPersonLineID,
                    SurroundUITestContract.structuredChatAnalysisLineID,
                ]
                    && fixtureGame.chatLog.suffix(5).dropLast().allSatisfy {
                        $0.moveNumber == nil
                    }
                    && fixtureGame.chatLog.last?.moveNumber == 91
                    && ChatLogRow.snapshot(of: fixtureGame.chatLog)
                        .filter { $0.moveDividerNumber == 91 }.count == 1,
                "The structured-chat fixture must preserve move-less formats and avoid repeating its move-91 divider."
            )
        }

        if SurroundUITestContract.addsLongChatToCompatibilityFixture {
            for number in 1...SurroundUITestContract.longChatLineCount {
                // One to four lines of text, so the rows differ in height.
                fixtureGame.addChatLine(
                    makeChatLine(
                        id: SurroundUITestContract.longChatLineID(number),
                        moveNumber: 91,
                        body: "Message \(number)." + String(
                            repeating: " More words to wrap.",
                            count: number * 7 % 5
                        ),
                        user: number / 3 % 2 == 0
                            ? fixtureUser : fixtureGame.whitePlayer!
                    )
                )
            }
        }

        let waitingGame1 = makeFixtureGame(
            from: AppStoreScreenshotProfileData.cobaltFoxOpening,
            clock: cobaltFoxClock
        )
        precondition(
            waitingGame1.ogsID
                == SurroundUITestContract.conditionalMovesFixtureGameID
                && waitingGame1.currentPosition.lastMoveNumber
                    == SurroundUITestContract
                        .conditionalMovesFixtureRootMoveNumber
                && waitingGame1.clock?.currentPlayerId != fixtureUser.id,
            "Conditional-move previews require an opponent-turn game at the official root."
        )
        let conditionalMovePlan = try! ConditionalMovePlan(
            gameID: SurroundUITestContract.conditionalMovesFixtureGameID,
            ownerID: fixtureUser.id,
            rootMoveNumber:
                SurroundUITestContract.conditionalMovesFixtureRootMoveNumber,
            paths: [
                [.pass, .placeStone(11, 11)],
                [
                    .placeStone(9, 9),
                    .placeStone(9, 10),
                    .placeStone(8, 9),
                    .placeStone(8, 10),
                ],
                [
                    .placeStone(9, 9),
                    .placeStone(9, 10),
                    .placeStone(10, 9),
                    .placeStone(10, 10),
                ],
            ]
        )
        if SurroundUITestContract.simulatesHomeBoardAlignment {
            precondition(
                waitingGame1.conditionalMoveBranches.isEmpty,
                "The board-alignment fixture must include a no-plan game."
            )
        } else {
            precondition(
                waitingGame1.setConditionalMovePlan(
                    conditionalMovePlan,
                    expectedOwnerID: fixtureUser.id
                ) && waitingGame1.conditionalMoveBranches.count == 3,
                "The screenshot fixture must expose three conditional branches."
            )
        }
        let conflictingConditionalPosition = addAnalysisVariation(
            to: waitingGame1,
            fromMoveNumber:
                SurroundUITestContract.conditionalMovesFixtureRootMoveNumber,
            coordinates: ["K10", "M10"]
        )
        let conflictingConditionalMoves = waitingGame1.moveTree
            .variation(to: conflictingConditionalPosition)?
            .moves ?? []
        precondition(
            conflictingConditionalMoves.map { $0.toOGSString() }
                == SurroundUITestContract
                    .conditionalMovesFixtureConflictingPath,
            "The conditional-move fixture must expose its conflicting analysis path."
        )
        precondition(
            conditionalMovePlan.additionEffect(
                byAddingCompleteVariation: conflictingConditionalMoves
            ) == .replacesExistingVariations,
            "The alternate response must replace the existing conditional variations."
        )
        let additionalYourMoveGame = makeFixtureGame(
            from: AppStoreScreenshotProfileData.indigoCraneOpening,
            clock: indigoCraneClock,
            prefixMoveCount: SurroundUITestContract
                .simulatesHomeBoardAlignment ? 60 : nil
        )
        precondition(
            additionalYourMoveGame.ogsID
                == SurroundUITestContract.screenshotNextGameID,
            "The Next-game fixture must retain its semantic OGS game id."
        )
        let compatibilityWidgetGame = makeFixtureGame(
            from: AppStoreScreenshotProfileData.mapleRidgeOpening,
            clock: mapleRidgeClock
        )
        if SurroundUITestContract.simulatesHomeBoardAlignment {
            let bottomConditionalMovePlan = try! ConditionalMovePlan(
                gameID: additionalYourMoveGame.ogsID!,
                ownerID: fixtureUser.id,
                rootMoveNumber:
                    additionalYourMoveGame.currentPosition.lastMoveNumber,
                paths: [[.pass, .pass]]
            )
            precondition(
                fixtureGame.clock?.currentPlayerId != fixtureUser.id
                    && additionalYourMoveGame.clock?.currentPlayerId
                        != fixtureUser.id
                    && additionalYourMoveGame.stoneColor(of: fixtureUser)
                        == .white
                    && additionalYourMoveGame.setConditionalMovePlan(
                        bottomConditionalMovePlan,
                        expectedOwnerID: fixtureUser.id
                    )
                    && !additionalYourMoveGame
                        .conditionalMoveBranches.isEmpty
                    && waitingGame1.conditionalMoveBranches.isEmpty,
                "The board-alignment fixture must expose top, bottom, and no-plan opponent-turn games."
            )
        } else {
            precondition(
                additionalYourMoveGame.clock?.currentPlayerId == fixtureUser.id,
                "The Next-game fixture must be active on the user's turn."
            )
        }
        precondition(
            additionalYourMoveGame.gameData?.timeControl.speed
                == .correspondence
        )
        precondition(
            compatibilityWidgetGame.ogsID
                == SurroundUITestContract.compatibilityWidgetGameID
                && compatibilityWidgetGame.clock?.currentPlayerId
                    == fixtureUser.id
                && compatibilityWidgetGame.gameData?.timeControl.speed
                    == .correspondence
        )
        var activeFixtureGames = [
            fixtureGame,
            additionalYourMoveGame,
            waitingGame1,
        ]
        if SurroundUITestContract.isCapturingCompatibilityScreenshots {
            activeFixtureGames.append(compatibilityWidgetGame)
        }
        if SurroundUITestContract.isCapturingCompatibilityScreenshots
            && !SurroundUITestContract.simulatesHomeBoardAlignment
        {
            func userThinkingTimeLeft(in game: Game) -> Double? {
                guard let clock = game.clock else { return nil }
                switch game.stoneColor(of: fixtureUser) {
                case .black:
                    return clock.blackTime.thinkingTimeLeft
                case .white:
                    return clock.whiteTime.thinkingTimeLeft
                case nil:
                    return nil
                }
            }

            let userTurnGames = activeFixtureGames.filter {
                $0.clock?.currentPlayerId == fixtureUser.id
            }
            guard let nextGameTimeLeft = userThinkingTimeLeft(
                in: additionalYourMoveGame
            ) else {
                preconditionFailure(
                    "The Next-game fixture must expose the user's thinking time."
                )
            }
            precondition(
                userTurnGames.count == 2
                    && userTurnGames.allSatisfy { game in
                        if game.ogsID
                            == SurroundUITestContract.screenshotNextGameID
                        {
                            return true
                        }
                        guard let timeLeft = userThinkingTimeLeft(in: game) else {
                            return false
                        }
                        return timeLeft > nextGameTimeLeft
                    },
                "The Next-game fixture must be the unique first active game on the user's turn."
            )
        }
        for game in activeFixtureGames {
            state.activeGames[game.ogsID!] = game
        }
        let expectedUserTurnGameCount =
            SurroundUITestContract.isCapturingCompatibilityScreenshots
                ? (SurroundUITestContract.simulatesHomeBoardAlignment ? 1 : 2)
                : 1
        precondition(
            state.activeGames.count
                == (
                    SurroundUITestContract
                        .isCapturingCompatibilityScreenshots
                            ? SurroundUITestContract
                                .compatibilityWidgetGameCount
                            : 3
                )
                && state.activeGames.values.filter {
                    $0.clock?.currentPlayerId == fixtureUser.id
                }.count == expectedUserTurnGameCount,
            "The screenshot fixture must contain deterministic correspondence games."
        )

        let widgetNow = Date()
        var widgetActiveGames: [[String: Any]] = [
            [
                "id": AppStoreScreenshotProfileData.copperKoiOpening.id,
                "json": AppStoreScreenshotProfileData.copperKoiOpening
                    .widgetGameJSON(
                        clock: copperKoiClock,
                        currentPlayerID: fixtureGame.clock!.currentPlayerId,
                        now: widgetNow
                    ),
            ],
            [
                "id": AppStoreScreenshotProfileData.indigoCraneOpening.id,
                "json": AppStoreScreenshotProfileData.indigoCraneOpening
                    .widgetGameJSON(
                        clock: indigoCraneClock,
                        currentPlayerID:
                            additionalYourMoveGame.clock!.currentPlayerId,
                        now: widgetNow
                    ),
            ],
            [
                "id": AppStoreScreenshotProfileData.cobaltFoxOpening.id,
                "json": AppStoreScreenshotProfileData.cobaltFoxOpening
                    .widgetGameJSON(
                        clock: cobaltFoxClock,
                        currentPlayerID: waitingGame1.clock!.currentPlayerId,
                        now: widgetNow
                    ),
            ],
        ]
        if SurroundUITestContract.isCapturingCompatibilityScreenshots {
            widgetActiveGames.append(
                [
                    "id": AppStoreScreenshotProfileData.mapleRidgeOpening.id,
                    "json": AppStoreScreenshotProfileData
                        .mapleRidgeOpening
                        .widgetGameJSON(
                            clock: mapleRidgeClock,
                            currentPlayerID: fixtureUser.id,
                            now: widgetNow
                        ),
                ]
            )
        }
        let baseWidgetGameCount = widgetActiveGames.count
        precondition(
            baseWidgetGameCount > 0,
            "The widget fixture needs at least one source game."
        )
        let expectedWidgetGameCount =
            SurroundUITestContract.isCapturingCompatibilityScreenshots
                ? SurroundUITestContract.compatibilityWidgetFixtureGameCount
                : SurroundUITestContract.appStoreScreenshotWidgetGameCount
        if widgetActiveGames.count > expectedWidgetGameCount {
            widgetActiveGames = Array(
                widgetActiveGames.prefix(expectedWidgetGameCount)
            )
        }
        while widgetActiveGames.count < expectedWidgetGameCount {
            let sourceIndex = widgetActiveGames.count % baseWidgetGameCount
            var duplicate = widgetActiveGames[sourceIndex]
            let duplicateID = 99_000_000 + widgetActiveGames.count
            duplicate["id"] = duplicateID
            if var gameJSON = duplicate["json"] as? [String: Any] {
                gameJSON["game_id"] = duplicateID
                duplicate["json"] = gameJSON
            }
            widgetActiveGames.append(duplicate)
        }
        precondition(
            widgetActiveGames.count == expectedWidgetGameCount,
            "The compatibility fixture must populate every widget family."
        )
        if expectedWidgetGameCount == state.activeGames.count {
            precondition(
                Set(widgetActiveGames.compactMap { $0["id"] as? Int })
                    == Set(state.activeGames.keys),
                "The app and widget screenshot fixtures must use the same active game ids."
            )
        }
        let widgetOverviewData = try! JSONSerialization.data(
            withJSONObject: [
                "active_games": widgetActiveGames,
            ]
        )
        let widgetFixture = AppStoreScreenshotWidgetFixture(
            schemaVersion: AppStoreScreenshotWidgetFixture
                .currentSchemaVersion,
            validUntil: widgetNow.addingTimeInterval(6 * 60 * 60),
            userID: fixtureUser.id,
            localeIdentifier: Locale.current.identifier,
            overviewData: widgetOverviewData,
            expectedGameCount: expectedWidgetGameCount,
            appStoreProofToken:
                SurroundUITestContract.appStoreScreenshotWidgetProofToken,
            compatibilityProofToken:
                SurroundUITestContract.compatibilityWidgetProofToken
        )
        // The preview reuses Home only. Leave any seeded widget untouched.
        if !previewIntroEnabled {
            guard let sharedWidgetDefaults = UserDefaults(
                suiteName: userDefaultsSuite
            ) else {
                preconditionFailure(
                    "The widget screenshot app-group preferences are unavailable."
                )
            }
            sharedWidgetDefaults[.appStoreScreenshotWidgetFixture] = widgetFixture
            WidgetCenter.shared.reloadTimelines(
                ofKind: SurroundWidgetContract.correspondenceGamesKind
            )
        }

        func makeHistoryGame(
            from fixture: AppStoreScreenshotProfileGame
        ) -> Game {
            guard var gameData = TestData.Scored19x19Korean.gameData else {
                preconditionFailure("The bundled history fixture must contain game data.")
            }

            applyProfileData(fixture, to: &gameData)
            precondition(
                gameData.moves.count == fixture.sourceMoveCount,
                "Finished App Store fixtures must retain the complete profile game."
            )
            gameData.phase = .finished
            gameData.outcome = fixture.outcome
            gameData.winner = fixture.winnerID
            if SurroundUITestContract.simulatesAnalysisDisabled,
               fixture.id == SurroundUITestContract.screenshotHistoryGameIDs[0] {
                gameData.disableAnalysis = true
            }

            let nextPlayerColor: StoneColor = gameData.moves.count.isMultiple(of: 2)
                ? .black
                : .white
            gameData.clock.currentPlayerColor = nextPlayerColor
            gameData.clock.currentPlayerId = nextPlayerColor == .black
                ? gameData.players.black.id
                : gameData.players.white.id

            let game = Game(ogsGame: gameData)
            game.ogsRawData = [:]
            return game
        }

        let finishedGames = [
            makeHistoryGame(
                from: AppStoreScreenshotProfileData.cedarWaveFinished
            ),
            makeHistoryGame(
                from: AppStoreScreenshotProfileData.harborMistFinished
            ),
            makeHistoryGame(
                from: AppStoreScreenshotProfileData.friendlyFinished
            ),
            makeHistoryGame(
                from: AppStoreScreenshotProfileData.silverBambooFinished
            ),
            makeHistoryGame(
                from: AppStoreScreenshotProfileData.jadeLanternFinished
            ),
            makeHistoryGame(
                from: AppStoreScreenshotProfileData.quietPineFinished
            ),
            makeHistoryGame(
                from: AppStoreScreenshotProfileData.moonBridgeFinished
            ),
            makeHistoryGame(
                from: AppStoreScreenshotProfileData.autumnPathFinished
            ),
            makeHistoryGame(
                from: AppStoreScreenshotProfileData.amberKiteFinished
            ),
            makeHistoryGame(
                from: AppStoreScreenshotProfileData.riverStoneFinished
            ),
        ]
        precondition(
            finishedGames.count == 10,
            "The App Store home fixture must contain ten finished games."
        )
        precondition(
            Set(state.activeGames.keys).isDisjoint(
                with: Set(finishedGames.compactMap { $0.ogsID })
            ),
            "Active and finished screenshot fixtures must use distinct OGS game ids."
        )
        state.finishedGamesSnapshot = finishedGames

        func makeOpenChallenge(
            id: Int,
            playerID: Int,
            username: String,
            rank: Double,
            gameName: String,
            daysPerMove: Int,
            rengo: Bool = false
        ) -> OGSSeekgraphChallenge {
            var challenge = rengo
                ? OGSChallengeSampleData.sampleRengoChallenge
                : OGSChallengeSampleData.sampleOpenChallenge
            challenge.id = id
            challenge.challenger = OGSUser(
                username: username,
                id: playerID,
                ranking: rank
            )
            challenge.game.id = id + 10_000
            challenge.game.name = gameName
            challenge.game.timeControl = TimeControlSystem
                .Simple(perMove: daysPerMove * 86_400)
                .timeControlObject
            challenge.game.rengo = rengo
            challenge.game.ranked = !rengo
            challenge.game.minRank = 0
            challenge.game.maxRank = 40
            if rengo {
                challenge.game.rengoCasualMode = true
                challenge.game.rengoAutoStart = 6
                challenge.game.rengoBlackTeam = [playerID]
                challenge.game.rengoWhiteTeam = []
                challenge.game.rengoNominees = []
                challenge.game.rengoParticipants = [playerID]
            }
            return challenge
        }

        let standardChallengePlayers = [
            "BambooPath", "MistyMountain", "QuietPond", "GoldenReed",
            "PineNeedle", "RainyGrove", "StoneHarbor", "MapleTrail",
            "CloudValley", "WillowBrook",
        ]
        let rengoChallengePlayers = [
            "TeamKoi", "FourCorners", "SharedLiberty", "TwinDragons",
            "RiverTeam", "MoonAlliance", "BambooCircle", "CloudPartners",
            "StoneChorus", "GardenRengo", "FriendlyTeam", "KoCollaborative",
            "TeaHouseTeam", "LanternCircle", "PineCollective", "JadePartners",
            "HarborRengo", "MountainTeam", "AutumnCircle", "QuietAlliance",
        ]

        let standardChallenges = standardChallengePlayers.enumerated().map {
            index, username in
            makeOpenChallenge(
                id: 91_001 + index,
                playerID: 801_001 + index,
                username: username,
                rank: Double(23 + index),
                gameName: [
                    "Relaxed 19×19", "Friendly Match", "Thoughtful 19×19",
                    "Evening Game", "Long Correspondence",
                ][index % 5],
                daysPerMove: 2 + index % 4
            )
        }
        let rengoChallenges = rengoChallengePlayers.enumerated().map {
            index, username in
            makeOpenChallenge(
                id: 92_001 + index,
                playerID: 802_001 + index,
                username: username,
                rank: Double(20 + index % 13),
                gameName: [
                    "Casual Rengo", "Team 19×19", "Rengo Gathering",
                    "Friendly Team Game", "Correspondence Rengo",
                ][index % 5],
                daysPerMove: 1 + index % 5,
                rengo: true
            )
        }
        let openChallenges = standardChallenges + rengoChallenges
        precondition(
            standardChallenges.count == 10
                && rengoChallenges.count == 20
                && openChallenges.count == 30,
            "The App Store fixture must resemble the OGS waiting-game pool."
        )
        for challenge in openChallenges {
            state.eligibleOpenChallengeById[challenge.id] = challenge
            if let challenger = challenge.challenger {
                state.cachedUsersById[challenger.id] = challenger
            }
        }
        if SurroundUITestContract.simulatesAutomatchRestoration {
            // The pool above is correspondence only. Add one realtime game so
            // the restoration journey can check that accepting someone else's
            // live game stays blocked while a live restore is in flight.
            var liveChallenge = standardChallenges[0]
            liveChallenge.id = SurroundUITestContract.restorationLiveChallengeID
            liveChallenge.game.id = liveChallenge.id + 10_000
            liveChallenge.game.name = "Live 9×9"
            // 9×9 is selected by default, so the suggestion does not depend on
            // whichever board size the journey toggles to prove it can edit.
            liveChallenge.game.width = 9
            liveChallenge.game.height = 9
            liveChallenge.game.timeControl = TimeControlSystem
                .ByoYomi(mainTime: 900, periods: 1, periodTime: 15)
                .timeControlObject
            state.eligibleOpenChallengeById[liveChallenge.id] = liveChallenge
            if let challenger = liveChallenge.challenger {
                state.cachedUsersById[challenger.id] = challenger
            }
        }
        if SurroundUITestContract.isCapturingCompatibilityScreenshots {
            var hostedStandardChallenge = standardChallenges[0]
            hostedStandardChallenge.id = 93_001
            hostedStandardChallenge.challenger = fixtureUser
            hostedStandardChallenge.game.id = 103_001
            hostedStandardChallenge.game.name = "Weekend 19×19"

            // The Activity list reads these dictionaries directly. Its own
            // compatibility scene covers every request shape; other scenes
            // retain a single request so their established state is stable.
            // The App Store Messages scene shows no waiting request either:
            // the iPad sidebar's Activity panel would show it beside Messages.
            let showsIdleQuickMatch =
                SurroundUITestContract.compatibilityScene == .quickMatch || previewIntroEnabled
            let showsNoWaitingRequests = showsIdleQuickMatch
                || SurroundUITestContract.includesMessagesMarketing
            if !showsNoWaitingRequests {
                state.openChallengeSentById[hostedStandardChallenge.id] =
                    hostedStandardChallenge
                let automatchEntries =
                    SurroundUITestContract.compatibilityScene == .waitingGames
                    ? CompatibilityWaitingAutomatchFixtures.all
                    : [CompatibilityWaitingAutomatchFixtures.exact]
                for automatchEntry in automatchEntries {
                    state.autoMatchEntryById[automatchEntry.uuid] = automatchEntry
                }
            }
            state.friends = standardChallenges.prefix(6).compactMap(
                \.challenger
            )
            let expectedAutomatchCount: Int
            if showsNoWaitingRequests {
                expectedAutomatchCount = 0
            } else if SurroundUITestContract.compatibilityScene == .waitingGames {
                expectedAutomatchCount =
                    CompatibilityWaitingAutomatchFixtures.all.count
            } else {
                expectedAutomatchCount = 1
            }
            precondition(
                state.openChallengeSentById.count
                    == (showsNoWaitingRequests ? 0 : 1)
                    && state.autoMatchEntryById.count
                        == expectedAutomatchCount
                    && state.friends.count == 6,
                "Compatibility secondary routes require stable waiting games and friends."
            )
        }

        func makePublicGame(
            from source: Game,
            prefixMoveCount: Int,
            gameID: Int,
            gameName: String,
            blackName: String,
            blackRank: Double,
            whiteName: String,
            whiteRank: Double,
            playerIDBase: Int,
            clock: AppStoreScreenshotPublicClockFixture
        ) -> Game {
            guard var gameData = source.gameData else {
                preconditionFailure("The bundled public-game fixture must contain game data.")
            }
            precondition(
                source.width == 19
                    && source.height == 19
                    && gameData.handicap == 0
                    && gameData.initialPlayer == .black
                    && prefixMoveCount > 0
                    && prefixMoveCount < gameData.moves.count,
                "Public games must use an early position from a standard 19×19 profile game."
            )
            gameData.gameId = gameID
            gameData.moves = Array(gameData.moves.prefix(prefixMoveCount))
            while gameData.moves.last?.move == .pass {
                gameData.moves.removeLast()
            }
            let currentPlayerColor: StoneColor = gameData.moves.count.isMultiple(of: 2)
                ? .black
                : .white

            let blackPlayer = OGSUser(
                username: blackName,
                id: playerIDBase,
                ranking: blackRank
            )
            let whitePlayer = OGSUser(
                username: whiteName,
                id: playerIDBase + 1,
                ranking: whiteRank
            )
            gameData.players = OGSGame.Players(
                black: blackPlayer,
                white: whitePlayer
            )
            gameData.blackPlayerId = blackPlayer.id
            gameData.whitePlayerId = whitePlayer.id
            gameData.gameName = gameName
            gameData.playerPool = nil
            gameData.rengo = false
            gameData.rengoTeams = nil
            gameData.rengoCasualMode = nil
            for moveIndex in gameData.moves.indices {
                gameData.moves[moveIndex].extra = nil
            }

            gameData.phase = .play
            gameData.outcome = nil
            gameData.winner = nil
            gameData.removed = nil
            gameData.score = nil
            gameData.autoScoringDone = nil
            gameData.undoRequested = nil
            gameData.pauseControl = nil

            gameData.timeControl = clock.timeControl.timeControlObject
            let currentPlayerID = currentPlayerColor == .black
                ? blackPlayer.id
                : whitePlayer.id
            if currentPlayerColor == .black {
                gameData.clock.blackTime = clock.currentPlayerTime
                gameData.clock.whiteTime = clock.opponentTime
            } else {
                gameData.clock.blackTime = clock.opponentTime
                gameData.clock.whiteTime = clock.currentPlayerTime
            }
            let now = Date().timeIntervalSince1970 * 1_000
            gameData.clock.currentPlayerColor = currentPlayerColor
            gameData.clock.currentPlayerId = currentPlayerID
            gameData.clock.blackPlayerId = blackPlayer.id
            gameData.clock.whitePlayerId = whitePlayer.id
            gameData.clock.lastMoveTime = now
            gameData.clock.pausedTime = nil
            gameData.clock.started = true
            gameData.clock.pauseControl = nil
            let currentTimeLeft = clock.currentPlayerTime.timeLeft!
            gameData.clock.expiration = now + currentTimeLeft * 1_000
            gameData.clock.timeUntilExpiration = currentTimeLeft
            gameData.clock.blackTimeUntilAutoResign = nil
            gameData.clock.whiteTimeUntilAutoResign = nil
            gameData.clock.autoResignTime = [:]

            state.cachedUsersById[blackPlayer.id] = blackPlayer
            state.cachedUsersById[whitePlayer.id] = whitePlayer

            let game = Game(ogsGame: gameData)
            precondition(game.currentPosition.nextToMove == currentPlayerColor)
            game.ogsRawData = [:]
            return game
        }

        let publicGames = [
            makePublicGame(
                from: finishedGames[0],
                prefixMoveCount: 47,
                gameID: SurroundUITestContract.screenshotPublicGameID,
                gameName: "Friendly 19×19",
                blackName: "MapleLeaf",
                blackRank: 31,
                whiteName: "SilverPine",
                whiteRank: 25,
                playerIDBase: 901_001,
                clock: .byoYomi(
                    mainTime: 10 * 60,
                    periods: 5,
                    periodTime: 30,
                    currentMainTimeLeft: 6 * 60 + 47,
                    currentPeriodsLeft: 5,
                    currentPeriodTimeLeft: 30,
                    opponentMainTimeLeft: 8 * 60 + 12,
                    opponentPeriodsLeft: 5,
                    opponentPeriodTimeLeft: 30
                )
            ),
            makePublicGame(
                from: finishedGames[1],
                prefixMoveCount: 62,
                gameID: 95_100_002,
                gameName: "Creative 19×19",
                blackName: "DuskBridge",
                blackRank: 27,
                whiteName: "QuietHarbor",
                whiteRank: 29,
                playerIDBase: 901_003,
                clock: .fischer(
                    initialTime: 2 * 60,
                    timeIncrement: 30,
                    maxTime: 5 * 60,
                    currentTimeLeft: 3 * 60 + 42,
                    opponentTimeLeft: 2 * 60 + 7
                )
            ),
            makePublicGame(
                from: finishedGames[2],
                prefixMoveCount: 75,
                gameID: 95_100_003,
                gameName: "Fast 19×19",
                blackName: "StoneLantern",
                blackRank: 23,
                whiteName: "CloudPath",
                whiteRank: 26,
                playerIDBase: 901_005,
                clock: .byoYomi(
                    mainTime: 5 * 60,
                    periods: 3,
                    periodTime: 20,
                    currentMainTimeLeft: 0,
                    currentPeriodsLeft: 2,
                    currentPeriodTimeLeft: 13,
                    opponentMainTimeLeft: 0,
                    opponentPeriodsLeft: 1,
                    opponentPeriodTimeLeft: 7
                )
            ),
            makePublicGame(
                from: finishedGames[3],
                prefixMoveCount: 88,
                gameID: 95_100_004,
                gameName: "Life & Death 19×19",
                blackName: "JadeGarden",
                blackRank: 30,
                whiteName: "BlueHeron",
                whiteRank: 28,
                playerIDBase: 901_007,
                clock: .canadian(
                    mainTime: 10 * 60,
                    periodTime: 3 * 60,
                    stonesPerPeriod: 10,
                    currentMainTimeLeft: 0,
                    currentBlockTimeLeft: 2 * 60 + 11,
                    currentMovesLeft: 7,
                    opponentMainTimeLeft: 1 * 60 + 34,
                    opponentBlockTimeLeft: 3 * 60,
                    opponentMovesLeft: 10
                )
            ),
            makePublicGame(
                from: finishedGames[4],
                prefixMoveCount: 101,
                gameID: 95_100_005,
                gameName: "Evening 19×19",
                blackName: "CedarGate",
                blackRank: 26,
                whiteName: "MorningStar",
                whiteRank: 30,
                playerIDBase: 901_009,
                clock: .absolute(
                    totalTime: 15 * 60,
                    currentTimeLeft: 4 * 60 + 53,
                    opponentTimeLeft: 7 * 60 + 28
                )
            ),
            makePublicGame(
                from: finishedGames[5],
                prefixMoveCount: 114,
                gameID: 95_100_006,
                gameName: "Open Board",
                blackName: "RiverPebble",
                blackRank: 24,
                whiteName: "PineShadow",
                whiteRank: 27,
                playerIDBase: 901_011,
                clock: .fischer(
                    initialTime: 5 * 60,
                    timeIncrement: 10,
                    maxTime: 10 * 60,
                    currentTimeLeft: 6 * 60 + 14,
                    opponentTimeLeft: 4 * 60 + 39
                )
            ),
            makePublicGame(
                from: finishedGames[6],
                prefixMoveCount: 127,
                gameID: 95_100_007,
                gameName: "Quick Lunch Game",
                blackName: "TeaGarden",
                blackRank: 20,
                whiteName: "KoiPond",
                whiteRank: 22,
                playerIDBase: 901_013,
                clock: .simple(
                    perMove: 60,
                    currentTimeLeft: 23
                )
            ),
            makePublicGame(
                from: finishedGames[7],
                prefixMoveCount: 140,
                gameID: 95_100_008,
                gameName: "Serious 19×19",
                blackName: "GranitePeak",
                blackRank: 32,
                whiteName: "WhiteCrane",
                whiteRank: 31,
                playerIDBase: 901_015,
                clock: .canadian(
                    mainTime: 5 * 60,
                    periodTime: 2 * 60,
                    stonesPerPeriod: 10,
                    currentMainTimeLeft: 0,
                    currentBlockTimeLeft: 1 * 60 + 6,
                    currentMovesLeft: 4,
                    opponentMainTimeLeft: 0,
                    opponentBlockTimeLeft: 38,
                    opponentMovesLeft: 2
                )
            ),
            makePublicGame(
                from: finishedGames[8],
                prefixMoveCount: 149,
                gameID: 95_100_009,
                gameName: "Tesuji Practice",
                blackName: "LotusStone",
                blackRank: 25,
                whiteName: "NorthWind",
                whiteRank: 29,
                playerIDBase: 901_017,
                clock: .byoYomi(
                    mainTime: 30,
                    periods: 5,
                    periodTime: 5,
                    currentMainTimeLeft: 18,
                    currentPeriodsLeft: 5,
                    currentPeriodTimeLeft: 5,
                    opponentMainTimeLeft: 0,
                    opponentPeriodsLeft: 3,
                    opponentPeriodTimeLeft: 3
                )
            ),
            makePublicGame(
                from: finishedGames[9],
                prefixMoveCount: 163,
                gameID: 95_100_010,
                gameName: "Weekend Match",
                blackName: "BlueSpruce",
                blackRank: 28,
                whiteName: "RedMaple",
                whiteRank: 27,
                playerIDBase: 901_019,
                clock: .absolute(
                    totalTime: 10 * 60,
                    currentTimeLeft: 1 * 60 + 41,
                    opponentTimeLeft: 3 * 60 + 16
                )
            ),
        ]
        let publicTimeControls = publicGames.compactMap {
            $0.gameData?.timeControl
        }
        precondition(
            publicGames.count == 10
                && Set(publicGames.compactMap(\.ogsID)).count == 10
                && publicGames.allSatisfy {
                    $0.width == 19 && $0.height == 19
                }
                && Set(publicTimeControls).count == 10
                && Set(publicTimeControls.map { $0.timeControl }).count == 5
                && publicTimeControls.allSatisfy {
                    $0.speed != .correspondence
                }
                && publicTimeControls.contains {
                    $0.speed == .blitz
                },
            "The App Store fixture must contain ten unique public games with varied clocks."
        )
        precondition(
            publicGames.first?.ogsID == SurroundUITestContract.screenshotPublicGameID
        )
        for publicGame in publicGames {
            state.publicGames[publicGame.ogsID!] = publicGame
        }
        state.sortedPublicGames = publicGames

        if let artboard = SurroundUITestContract.gameDetailDesignArtboard {
            let fixture = gameDetailDesignFixture(artboard: artboard, clockState: SurroundUITestContract.gameDetailClockState)
            // Opt-in identity variants apply to design boards as well.
            let artboardPlayerVariants = SurroundUITestContract.gameDetailPlayers
            if !artboardPlayerVariants.isEmpty {
                applyGameDetailPlayerReviewVariants(artboardPlayerVariants, to: fixture.game)
            }
            state.user = fixture.user
            state.activeGames = Dictionary(uniqueKeysWithValues: ([fixture.game] + fixture.readyGames).map { ($0.ogsID!, $0) })
            state.publicGames = [fixture.game.ogsID!: fixture.game]
            state.sortedPublicGames = [fixture.game]
            for game in [fixture.game] + fixture.readyGames {
                for player in game.playerByOGSId.values { state.cachedUsersById[player.id] = player }
                for player in [game.blackPlayer, game.whitePlayer].compactMap({ $0 }) { state.cachedUsersById[player.id] = player }
            }
            state.cachedUsersById[fixture.user.id] = fixture.user
            if SurroundUITestContract.simulatesGameDetailSocketDown {
                state.socketStatus = .reconnecting
            }
            let service = makeService(from: state)
            if SurroundUITestContract.simulatesGameDetailSocketDown {
                GameDetailSocketDownUITestClock.start(fixture.game)
            }
            return service
        }

        if let clockState = SurroundUITestContract.gameDetailClockState {
            applyGameDetailClockReviewState(clockState, to: fixtureGame)
        }

        let playerVariants = SurroundUITestContract.gameDetailPlayers
        if !playerVariants.isEmpty {
            applyGameDetailPlayerReviewVariants(playerVariants, to: fixtureGame)
            for player in fixtureGame.playerByOGSId.values {
                state.cachedUsersById[player.id] = player
            }
        }

        if SurroundUITestContract.compatibilityScene == .welcome {
            state.user = nil
            state.isLoggedIn = false
        }

        return makeService(from: state)
    }

    // MARK: - Offline App Store preview takes
    //
    // Explicit opt-in on a simulator. All other UI tests and screenshot
    // launches keep their ordinary fixture, navigation and frozen spinner.
    private static let previewDevice: String? = {
        #if os(iOS) && targetEnvironment(simulator)
        let arguments = ProcessInfo.processInfo.arguments
        guard SurroundUITestContract.isEnabled,
              let flag = arguments.firstIndex(of: "--surround-preview-device"),
              arguments.indices.contains(flag + 1),
              ["phone", "pad", "duo"].contains(arguments[flag + 1]) else { return nil }
        return arguments[flag + 1]
        #else
        return nil
        #endif
    }()

    static let previewOpeningEnabled = previewDevice != nil
        && ProcessInfo.processInfo.arguments.contains("--surround-preview-opening")
        && !SurroundUITestContract.isCapturingAppStoreScreenshots
        && !SurroundUITestContract.isCapturingCompatibilityScreenshots

    static let previewIntroEnabled = previewDevice != nil
        && ProcessInfo.processInfo.arguments.contains("--surround-preview-intro")
        && !SurroundUITestContract.isCapturingAppStoreScreenshots
        && SurroundUITestContract.compatibilityScene == .home

    static func previewMark(_ cue: String) {
        FileHandle.standardOutput.write(Data("[Preview] \(cue) \(Date().timeIntervalSince1970)\n".utf8))
    }

    private static var previewHomeStarted = false
    static var previewSheetStarted = false

    // Book and Open can have identical screen dimensions. Require a real,
    // inactive division on the window for an Open recording.
    @MainActor
    private static func previewGeometryMatches() -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }),
              let window = scene.windows.first(where: { $0.isKeyWindow }) else { return false }
        let size = window.bounds.size
        switch previewDevice {
        case "phone":
            return UIDevice.current.userInterfaceIdiom == .phone && size.width < size.height
        case "pad":
            return UIDevice.current.userInterfaceIdiom == .pad && size.width > size.height
                && size == scene.screen.bounds.size
        case "duo":
            #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(SwiftUI, _version: 8.0.85)
            if #available(iOS 27.1, *) {
                let divisions = window.reservedRegions(kind: .division, options: .includeInactive)
                return size.width > size.height && !divisions.isEmpty && !divisions.contains(where: \.isActive)
            }
            #endif
            return false
        default:
            return false
        }
    }

    @MainActor
    static func previewHome(_ action: @escaping () -> Void) {
        guard !previewHomeStarted else { return }
        previewHomeStarted = true
        func checkWindow(_ attempt: Int) {
            if previewGeometryMatches() {
                previewMark("Home")
                DispatchQueue.main.asyncAfter(deadline: .now() + (previewIntroEnabled ? 2.25 : 0.10)) {
                    action()
                }
            } else if attempt < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { checkWindow(attempt + 1) }
            } else {
                previewMark("OrientationFailed")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (previewIntroEnabled ? 0.65 : 0.40)) {
            checkWindow(0)
        }
    }

    @MainActor
    static func finishPreview() {
        previewMark(previewGeometryMatches() ? "End" : "OrientationFailed")
    }

    private static func makePreviewOpening() -> Game {
        userDefaults.set(true, forKey: SettingKey<Bool>.soundOnStonePlacement.name)
        userDefaults.set(true, forKey: SettingKey<Bool>.autoSubmitForLiveGames.name)
        var data = TestData.Ongoing19x19wBot2.gameData!
        let black = OGSUser(username: "Indigo", id: 915_106, ranking: 28, country: "un")
        let white = OGSUser(username: "Juniper", id: 915_105, ranking: 28, country: "un")
        data.players = OGSGame.Players(black: black, white: white)
        data.blackPlayerId = black.id
        data.whitePlayerId = white.id
        data.playerPool = nil
        data.gameName = "Quick match"
        data.rules = .japanese
        data.komi = 6.5
        data.handicap = 0
        data.freeHandicapPlacement = false
        data.initialPlayer = .black
        data.initialState = OGSGame.InitialState(black: "", white: "")
        data.moves = []
        data.phase = .play
        data.outcome = nil
        data.winner = nil
        data.score = nil
        data.undoRequested = nil
        data.removed = nil
        data.pauseControl = nil
        data.timeControl = OGSQuickMatchClockPreset.preset(
            boardSize: 19, speed: .live, system: .fischer
        )!.timeControl.timeControlObject
        let initial = ThinkingTime(thinkingTime: 600, thinkingTimeLeft: 600)
        data.clock = OGSClock(blackTime: initial, whiteTime: initial, currentPlayerColor: .black,
                              lastMoveTime: Date().timeIntervalSince1970 * 1000,
                              currentPlayerId: black.id, blackPlayerId: black.id, whitePlayerId: white.id)
        let game = Game(ogsGame: data)
        game.ogsRawData = [:]
        return game
    }

    // Advance only when the model actually commits the previous move, so
    // slow first layouts or theme loads cannot make a later move run early.
    private static var previewConfirmed: ((Int) -> Void)?

    static func beginPreviewOpening(_ game: Game, pendingMove: Binding<Move?>,
                                    pendingPosition: Binding<BoardPosition?>, zen: Binding<Bool>) {
        guard previewOpeningEnabled, game.ogsID == SurroundUITestContract.fixtureGameID,
              game.currentPosition.lastMoveNumber == 0, previewConfirmed == nil else { return }
        game.clock?.lastMoveTime = Date().timeIntervalSince1970 * 1000
        FixtureClockTicker.start([game])
        let themes: [SurroundTheme] = [.rakedGarden, .surroundStudio, .nebulaPearl, .flowingInk,
                                        .frostPine, .feltMeadow, .christmasKeepsakes, .flowingInkJade]

        func play(_ index: Int, after delay: Double) {
            let offset = delay - (index.isMultiple(of: 2) ? 0 : 0.06)
            DispatchQueue.main.asyncAfter(deadline: .now() + offset) {
                guard game.currentPosition.lastMoveNumber == index else {
                    Self.previewMark("PositionMismatch")
                    return
                }
                let move = AppStoreScreenshotProfileData.indigoCraneOpening.moves[index].move
                if index.isMultiple(of: 2) {
                    Self.confirmPreviewMove(game, move: move)
                } else if let position = try? game.position(after: move, from: game.currentPosition) {
                    pendingPosition.wrappedValue = position
                    pendingMove.wrappedValue = move
                } else {
                    Self.previewMark("IllegalMove")
                }
            }
        }

        func changeTheme(_ n: Int, after delay: Double) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if n == 0 {
                    // Start the independent themes take with a reproducible clock.
                    game.clock?.blackTime = ThinkingTime(thinkingTime: 642, thinkingTimeLeft: 642)
                    game.clock?.lastMoveTime = Date().timeIntervalSince1970 * 1000
                }
                userDefaults[.gameTheme] = themes[n].rawValue
                Self.previewMark("Theme\(n + 1)")
                play(18 + n, after: 1.72)
            }
        }

        previewConfirmed = { count in
            Self.previewMark("Move\(count)")
            switch count {
            case 1:
                play(count, after: 1.70)
            case 2:
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.90) {
                    withAnimation { zen.wrappedValue = true }
                    Self.previewMark("Zen")
                    play(count, after: 1.45)
                }
            case 3...15:
                play(count, after: 0.60)
            case 16:
                play(count, after: 1.10)
            case 17:
                play(count, after: 1.65)
            case 18:
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) {
                    withAnimation { zen.wrappedValue = false }
                    Self.previewMark("Reveal")
                    changeTheme(0, after: 3.00)
                }
            case 19...25:
                changeTheme(count - 18, after: 1.10)
            case 26:
                Self.previewConfirmed = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.60) { Self.finishPreview() }
            default:
                Self.previewMark("BadCount")
            }
        }
        previewMark("Game")
        play(0, after: 1.50)
    }

    static func confirmPreviewMove(_ game: Game, move: Move) {
        let index = game.currentPosition.lastMoveNumber
        let spent: [Double] = [4, 2, 3, 4, 6, 8, 4, 9, 6, 8, 5, 11, 6, 9, 8, 12, 2, 2]
        guard index < 26, AppStoreScreenshotProfileData.indigoCraneOpening.moves[index].move == move,
              var clock = game.clock, let next = try? game.makeMove(move: move) else { return }
        let previous = index.isMultiple(of: 2) ? clock.blackTime : clock.whiteTime
        let remaining = (previous.thinkingTime ?? 600) - (index < 18 ? spent[index] : 4) + 10
        let updated = ThinkingTime(thinkingTime: remaining, thinkingTimeLeft: remaining)
        if index.isMultiple(of: 2) { clock.blackTime = updated } else { clock.whiteTime = updated }
        clock.currentPlayerColor = next.nextToMove
        clock.currentPlayerId = clock.nextPlayerId(with: next.nextToMove)
        clock.lastMoveTime = Date().timeIntervalSince1970 * 1000
        game.clock = clock
        previewConfirmed?(index + 1)
    }

    // MARK: - Fixture clocks

    /// Both players of `game` have `seconds` left, and the player to move
    /// starts the turn now, so the clock counts down from the launch.
    private static func startTurnAtLaunch(_ game: Game, seconds: TimeInterval) {
        guard var clock = game.clock else { return }
        let now = Date().timeIntervalSince1970 * 1_000
        clock.blackTime = ThinkingTime(thinkingTime: seconds, thinkingTimeLeft: seconds)
        clock.whiteTime = ThinkingTime(thinkingTime: seconds, thinkingTimeLeft: seconds)
        clock.lastMoveTime = now
        clock.expiration = now + seconds * 1_000
        clock.timeUntilExpiration = seconds
        game.clock = clock
    }

    /// The capture fixture's conditional-moves game as the live-banner
    /// fixture's user plays it: White, waiting on a correspondence clock for
    /// Black's reply after move 60, with the capture's three branches.
    private static func liveBannerConditionalMovesGame(from template: Game, user: OGSUser) -> Game {
        let opening = AppStoreScreenshotProfileData.cobaltFoxOpening
        guard var data = template.gameData else {
            preconditionFailure("The live-banner fixture must contain game data.")
        }
        let opponent = opening.blackPlayer
        data.gameId = opening.id
        data.players = OGSGame.Players(black: opponent, white: user)
        data.blackPlayerId = opponent.id
        data.whitePlayerId = user.id
        data.playerPool = nil
        data.handicap = opening.handicap
        data.komi = opening.komi
        data.rules = opening.rules
        data.initialPlayer = .black
        data.initialState = OGSGame.InitialState(black: "", white: "")
        data.moves = opening.moves
        data.phase = .play
        data.outcome = nil
        data.winner = nil
        data.removed = nil
        data.score = nil
        data.pauseControl = nil
        data.undoRequested = nil
        data.timeControl = TimeControlSystem.Fischer(
            initialTime: 3 * 86_400, timeIncrement: 86_400, maxTime: 7 * 86_400
        ).timeControlObject
        let now = Date().timeIntervalSince1970 * 1_000
        let blackLeft: TimeInterval = 66_360   // 18h 26m, as the capture's
        data.clock.blackPlayerId = opponent.id
        data.clock.whitePlayerId = user.id
        data.clock.currentPlayerColor = .black
        data.clock.currentPlayerId = opponent.id
        data.clock.blackTime = ThinkingTime(thinkingTime: blackLeft, thinkingTimeLeft: blackLeft)
        data.clock.whiteTime = ThinkingTime(thinkingTime: 184_080, thinkingTimeLeft: 184_080)
        data.clock.lastMoveTime = now
        data.clock.expiration = now + blackLeft * 1_000
        data.clock.timeUntilExpiration = blackLeft
        data.clock.pausedTime = nil
        data.clock.pauseControl = nil
        data.clock.started = true
        let game = Game(ogsGame: data)
        game.ogsRawData = [:]
        let plan = try! ConditionalMovePlan(
            gameID: opening.id, ownerID: user.id,
            rootMoveNumber: SurroundUITestContract.conditionalMovesFixtureRootMoveNumber,
            paths: [
                [.pass, .placeStone(11, 11)],
                [.placeStone(9, 9), .placeStone(9, 10), .placeStone(8, 9), .placeStone(8, 10)],
                [.placeStone(9, 9), .placeStone(9, 10), .placeStone(10, 9), .placeStone(10, 10)],
            ]
        )
        precondition(
            game.currentPosition.lastMoveNumber == SurroundUITestContract.conditionalMovesFixtureRootMoveNumber
                && game.setConditionalMovePlan(plan, expectedOwnerID: user.id)
                && game.conditionalMoveBranches.count == 3,
            "The live-banner conditional-moves game must wait at its root with three branches."
        )
        return game
    }

    /// Performance runs: every fixture game's clock moves as OGSService's 1 s
    /// timer moves a connected game's, the timer the offline service turns off.
    private enum FixtureClockTicker {
        private static var timer: Timer?

        static func start(_ games: [Game]) {
            timer?.invalidate()
            let games = games.map { WeakGame(game: $0) }
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                for case let game? in games.map(\.game) {
                    guard game.gameData?.outcome == nil,
                          let system = game.gameData?.timeControl.system else { continue }
                    if game.gamePhase == .stoneRemoval || !(game.pauseControl?.isPaused() ?? false) {
                        game.clock?.calculateTimeLeft(with: system, pauseControl: game.pauseControl)
                    }
                }
            }
        }

        private struct WeakGame {
            weak var game: Game?
        }
    }

    /// The socket-down review switch keeps the design game's clock moving as
    /// OGSService's 1 s timer does for a connected game, so a test can tell a
    /// display frozen at the disconnect from one that follows the local clock.
    private enum GameDetailSocketDownUITestClock {
        private static var timer: Timer?

        static func start(_ game: Game) {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak game] _ in
                guard let game, game.gameData?.outcome == nil,
                      let system = game.gameData?.timeControl.system else { return }
                if game.gamePhase == .stoneRemoval || !(game.pauseControl?.isPaused() ?? false) {
                    game.clock?.calculateTimeLeft(with: system, pauseControl: game.pauseControl)
                }
            }
        }
    }

    /// Opt-in layout audit data. Identities and roles change together; the board,
    /// branch fixtures, normal captures, and offline transport contract stay intact.
    private static func applyGameDetailPlayerReviewVariants(_ variants: Set<String>, to game: Game) {
        precondition(variants.isSubset(of: ["rengo", "rengo-live", "long-names", "user-white", "spectator"]),
                     "Unknown game-detail player review variant")
        guard var data = game.gameData else { return }
        let winnerColor: StoneColor? = data.winner == data.players.black.id ? .black
            : data.winner == data.players.white.id ? .white : nil
        if variants.contains("user-white") {
            let black = data.players.black
            data.players.black = data.players.white
            data.players.white = black
        }
        if variants.contains("spectator") {
            if data.players.black.id == AppStoreScreenshotProfileData.profileOwner.id {
                data.players.black.id = 915_100
                data.players.black.username = "ObsidianWing"
            } else {
                data.players.white.id = 915_100
                data.players.white.username = "ObsidianWing"
            }
        }
        if variants.contains("long-names") {
            data.players.black.username = "JuniperStoneAcrossTheQuietMountain"
            data.players.white.username = "CopperKoiSwimmingUnderAutumnMoonlight"
        }
        data.blackPlayerId = data.players.black.id
        data.whitePlayerId = data.players.white.id
        data.clock.blackPlayerId = data.players.black.id
        data.clock.whitePlayerId = data.players.white.id
        data.clock.currentPlayerId = data.clock.currentPlayerColor == .black
            ? data.players.black.id : data.players.white.id
        if let winnerColor {
            data.winner = winnerColor == .black ? data.players.black.id : data.players.white.id
        }
        if variants.contains("rengo") {
            data.rengo = true
            data.rengoCasualMode = true
            data.ranked = false
            let black = [data.players.black,
                         OGSUser(username: "SilverHeron", id: 915_101, ranking: 31),
                         OGSUser(username: "RiverWillow", id: 915_102, ranking: 29)]
            let white = [data.players.white,
                         OGSUser(username: "CloudPebble", id: 915_103, ranking: 30),
                         OGSUser(username: "MossCrane", id: 915_104, ranking: 32)]
            data.rengoTeams = OGSGame.RengoTeams(black: black, white: white)
            data.playerPool = Dictionary(uniqueKeysWithValues: (black + white).map { ($0.id, $0) })
        }
        if variants.contains("rengo-live") {
            // Live Beta game 22238's shape: two-player teams of provisional
            // ("?") accounts whose names differ only in their last character.
            data.rengo = true
            data.rengoCasualMode = true
            data.ranked = false
            func live(_ user: OGSUser, _ name: String) -> OGSUser {
                var user = user
                user.username = name
                user.uiClass = "provisional"
                return user
            }
            let ownerIsBlack = data.players.black.id == SurroundUITestContract.profileFixtureOwnerID
            data.players.black = live(data.players.black, ownerIsBlack ? "hakhoa3" : "hakhoa")
            data.players.white = live(data.players.white, ownerIsBlack ? "hakhoa" : "hakhoa3")
            let black = [data.players.black,
                         live(OGSUser(username: "", id: 915_101, ranking: 31), ownerIsBlack ? "hakhoa2" : "hakhoa4")]
            let white = [data.players.white,
                         live(OGSUser(username: "", id: 915_103, ranking: 30), ownerIsBlack ? "hakhoa4" : "hakhoa2")]
            data.rengoTeams = OGSGame.RengoTeams(black: black, white: white)
            data.playerPool = Dictionary(uniqueKeysWithValues: (black + white).map { ($0.id, $0) })
        }
        // The ordinary metadata merge deliberately preserves live player names.
        // These new audit identities must therefore be installed explicitly.
        game.blackPlayer = data.players.black
        game.whitePlayer = data.players.white
        game.gameData = data
        if let teams = data.rengoTeams {
            game.latestPlayerUpdate = OGSPlayerUpdate(
                players: OGSPlayerUpdate.Players(black: data.players.black.id, white: data.players.white.id),
                rengoTeams: OGSPlayerUpdate.RengoTeams(black: teams.black.map(\.id), white: teams.white.map(\.id)))
        }
    }

    #endif
}
#endif

#if DEBUG && MAIN_APP
/// `--surround-game-control-cycle`: in the live-banner fixture, game
/// 26268404, the challenges the user received and the socket of every
/// window's service step to the next `GameControlCycleState` each time a
/// game's screen leaves, or opens, and once more as one leaves whose board
/// (`SingleGameView`, everything between the bars) went before it. The screens
/// tell the driver; nothing is posted, so devices run it as simulators do.
enum GameControlCycleDriver {
    private typealias State = SurroundUITestContract.GameControlCycleState
    private static let log = Logger(subsystem: "com.honganhkhoa.Surround", category: "GameControlCycle")
    /// The state the windows show, the launch's first.
    private static var state = State.chip
    /// One time a game's screen shows its game, until the screen leaves.
    private final class Visit { var keptItsBoard = true }
    private static var visits = [UUID: Visit]()

    /// A screen's game came on screen: a step when the screen has just
    /// opened, not when the game comes back while the screen stays.
    static func gameAppeared(on screen: UUID) {
        guard visits[screen] == nil else { return }
        visits[screen] = Visit()
        step(on: .onAppear)
    }

    /// A screen's board left, as it does with its screen, in the same pass,
    /// in either order. A turn later the visit still goes on only if the
    /// board left alone.
    static func boardLeft(_ screen: UUID) {
        guard let visit = visits[screen] else { return }
        DispatchQueue.main.async { visit.keptItsBoard = false }
    }

    /// A screen left. If its board went before it, the page slid away blank,
    /// said "Loading game…" or was built again on the way, which
    /// `GameRouteScreen` and `LastShownGame` prevent. That takes one step
    /// more, whichever way the cycle goes, so the journey's check of Home
    /// fails. A page that goes too early together with its screen takes one
    /// step only.
    static func screenLeft(_ screen: UUID) {
        step(on: .onDisappear)
        guard let visit = visits.removeValue(forKey: screen), !visit.keptItsBoard else { return }
        log.error("GAME-CONTROL-CYCLE a game's board left before its screen")
        step()
    }

    private static func step(on event: SurroundUITestContract.GameControlCycle) {
        guard SurroundUITestContract.gameControlDrivers.cycle == event else { return }
        step()
    }

    private static func step() {
        state = state.next
        let services = SuperchatDebugCommands.registeredServices
        for service in services {
            apply(state, to: service)
        }
        log.notice("GAME-CONTROL-CYCLE \(String(describing: state), privacy: .public) services=\(services.count, privacy: .public)")
    }

    /// The whole state, whatever the service showed before. The socket
    /// comes back before the turn changes, and goes down after it, so a
    /// clock the outage freezes is the user's turn.
    private static func apply(_ state: State, to service: OGSService) {
        if !state.isSocketDown {
            service.setSocketStatusForUITests(.connected)
        }
        service.setTurnForUITests(gameID: SurroundUITestContract.fixtureGameID, userToMove: state.isUserToMove)
        if state.hasReceivedChallenge, let user = service.user {
            service.receiveChallengeForUITests(ActivityFixtures.usualChallenge(to: user))
        } else {
            service.removeReceivedChallengeForUITests(id: SurroundUITestContract.ActivityFixtureID.usualChallengeID)
        }
        if state.isSocketDown {
            service.setSocketStatusForUITests(.reconnecting)
        }
    }
}
#endif
