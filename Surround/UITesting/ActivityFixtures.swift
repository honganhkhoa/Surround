//
//  ActivityFixtures.swift
//  Surround
//
//  Opt-in offline states for Activity, the moderator cover and rematches:
//  `--surround-ui-testing --surround-activity-state <state>` (TESTING.md).
//  Every time is an offset from one reference second shared by all windows,
//  so a state reads the same in every run. With `--surround-activity-actions`
//  the state's service also answers Accept, Reject and Withdraw itself.
//

import Foundation

#if DEBUG
enum ActivityFixtures {
    typealias State = SurroundUITestContract.ActivityFixtureState
    private typealias Contract = SurroundUITestContract
    private typealias ID = SurroundUITestContract.ActivityFixtureID

    // MARK: Time

    struct Clock: Equatable {
        var reference: TimeInterval   // a whole second; every fixture time is an offset from it
        var isFrozen = true           // frozen: `now` stays at `reference`; running: the wall clock
        var now: TimeInterval { isFrozen ? reference : Date().timeIntervalSince1970 }
        func ago(_ seconds: TimeInterval) -> TimeInterval { reference - seconds }
    }

    /// What Activity's caller adds to OGSService state.
    struct Seed: Equatable {
        var startedGames: [Int: TimeInterval] = [:]
        var firstSeen: [String: TimeInterval] = [:]   // keyed by ActivityModel.Waiting.id
    }

    /// As the app's input, every read conversation counts as recent.
    static func input(_ ogs: OGSService, place: ActivityModel.Place, seed: Seed,
                      clock: Clock) -> ActivityModel.Input {
        ActivityModel.Input(ogs: ogs, place: place, startedGames: seed.startedGames,
                            firstSeen: seed.firstSeen, sessionStart: 0, now: clock.now)
    }

    // MARK: Launch arguments

    struct Launch: Equatable {
        var state: State
        var clock: Clock
        /// `offline` starts the window's socket down.
        var connection = SurroundUITestContract.ActivityFixtureConnection.online
    }

    enum LaunchError: Error, Equatable, CustomStringConvertible {
        case missingValue(String), unknownState(String), unknownClock(String), unknownConnection(String)
        case cannotCombine(String)
        /// A state that only does what it's for with other flags.
        case stateNeeds(String, String)

        var description: String {
            switch self {
            case .missingValue(let flag): "\(flag) needs a value."
            case .unknownState(let raw):
                "Unknown Activity state '\(raw)'. Use one of: " + State.allCases.map(\.rawValue).joined(separator: ", ")
            case .unknownClock(let raw): "Unknown Activity clock '\(raw)'. Use frozen or running."
            case .unknownConnection(let raw): "Unknown Activity connection '\(raw)'. Use online or offline."
            case .cannotCombine(let flag): "\(Contract.activityStateLaunchArgument) can't be combined with \(flag)."
            case .stateNeeds(let state, let flags): "The Activity state \(state) needs \(flags)."
            }
        }
    }

    /// Captures, other roots, and flags that rewrite the data a state owns,
    /// the signed-out launch's user included.
    static let conflictingArguments: [String] = [
        Contract.screenshotLaunchArgument, Contract.compatibilityScreenshotLaunchArgument,
        Contract.appReviewPresentationLaunchArgument,
        Contract.homeStatesLaunchArgument, Contract.homeFinishedOnlyLaunchArgument,
        Contract.liveGameBannerNavigationLaunchArgument, Contract.widgetDeepLinkRoutingLaunchArgument,
        Contract.emptyMessagesLaunchArgument, Contract.messagesContentLaunchArgument,
        Contract.messagesMarketingLaunchArgument, Contract.messagesOverflowLaunchArgument,
        Contract.messagesShortHistoryLaunchArgument, Contract.messagesDelayedHistoryLaunchArgument,
        Contract.messagesIncomingLaunchArgument, Contract.messagesLoadingLaunchArgument,
        Contract.signedOutOfflineLaunchArgument,
    ]

    /// Nil without `--surround-activity-state`. The reference is floored to a second.
    static func parse(_ arguments: [String], reference: TimeInterval) throws -> Launch? {
        func value(after flag: String) throws -> String? {
            guard let index = arguments.firstIndex(of: flag) else { return nil }
            guard arguments.indices.contains(index + 1) else { throw LaunchError.missingValue(flag) }
            return arguments[index + 1]
        }
        guard let raw = try value(after: Contract.activityStateLaunchArgument) else { return nil }
        guard let state = State(rawValue: raw) else { throw LaunchError.unknownState(raw) }
        var isFrozen = true
        if let rawClock = try value(after: Contract.activityClockLaunchArgument) {
            guard let mode = Contract.ActivityFixtureClock(rawValue: rawClock) else {
                throw LaunchError.unknownClock(rawClock)
            }
            isFrozen = mode == .frozen
        }
        var connection = Contract.ActivityFixtureConnection.online
        if let rawConnection = try value(after: Contract.activityConnectionLaunchArgument) {
            guard let mode = Contract.ActivityFixtureConnection(rawValue: rawConnection) else {
                throw LaunchError.unknownConnection(rawConnection)
            }
            connection = mode
        }
        if let flag = conflictingArguments.first(where: { arguments.contains($0) }) {
            throw LaunchError.cannotCombine(flag)
        }
        let ticks = arguments.contains(Contract.fixtureClockTicksLaunchArgument)
        if isFrozen, ticks {
            throw LaunchError.cannotCombine(Contract.fixtureClockTicksLaunchArgument)
        }
        // HarborMist's clock crosses 10 s only while it runs and ticks.
        if state == .lowTimeCrossing, isFrozen || !ticks {
            throw LaunchError.stateNeeds(raw, "\(Contract.activityClockLaunchArgument) running and "
                                         + Contract.fixtureClockTicksLaunchArgument)
        }
        return Launch(state: state, clock: Clock(reference: reference.rounded(.down), isFrozen: isFrozen),
                      connection: connection)
    }

    // MARK: Plain journeys

    /// Game 26268404 as plain journeys show it: still live and on the
    /// user's move, both players with the 30 minutes its Fischer clock
    /// starts with, and the turn starting at `reference`, recomputed there
    /// as a state's games are, so it reads 30:00 and stands still. Its
    /// bundled clock last moved in 2020, so it read 0:00, low on time. The
    /// live-game banner fixture's ticking clocks and the Activity states
    /// time it again themselves.
    static func startPlainJourneyTurn(of game: Game, at reference: TimeInterval) {
        guard var clock = game.clock, let system = game.gameData?.timeControl.system,
              case .Fischer(let initialTime, _, _) = system else { return }
        let seconds = TimeInterval(initialTime)
        let start = reference.rounded(.down) * 1_000
        clock.blackTime = ThinkingTime(thinkingTime: seconds, thinkingTimeLeft: seconds)
        clock.whiteTime = ThinkingTime(thinkingTime: seconds, thinkingTimeLeft: seconds)
        clock.lastMoveTime = start
        clock.expiration = start + seconds * 1_000
        clock.timeUntilExpiration = nil
        game.clock = clock
        game.clock?.calculateTimeLeft(with: system, pauseControl: game.pauseControl, now: start)
    }

    /// Where the time searched stands still (`ActivityElapsed.stopsAt`): in
    /// UI-test runs, at the launch's reference second, as they show search
    /// spinners stopped (`SearchSpinner`), so a screen that shows it never
    /// redraws for it; but it moves in an Activity state whose clock runs,
    /// and outside UI tests.
    static func timeSearchedStop(isUITesting: Bool, selected: Launch?, launchSecond: TimeInterval) -> TimeInterval? {
        guard isUITesting else { return nil }
        guard let selected else { return launchSecond }
        return selected.clock.isFrozen ? selected.clock.reference : nil
    }

    // MARK: Building

    /// Applies `selected` to the plain offline journey's bootstrap state
    /// (`OGSService.offlineUITestInstance()`: game 26268404, the user as White).
    @discardableResult
    static func apply(_ selected: State, to state: inout OGSService.BootstrapState,
                      clock: Clock) -> Seed {
        var build = Builder(state: state, clock: clock)
        switch selected {
        case .nothingWaiting: build.baseGame(.correspondenceTheirMove)
        case .liveYourMove: build.baseGame(.liveTheirMove); build.harborMist(.yourMove)
        case .liveTheirMove: build.baseGame(.correspondenceTheirMove); build.harborMist(.theirMove)
        case .lowTime: build.baseGame(.liveTheirMove); build.harborMist(.lastPeriod)
        case .lowTimeCrossing: build.baseGame(.liveTheirMove); build.harborMist(.lastPeriodAboveTen)
        case .stoneRemoval: build.baseGame(.liveTheirMove); build.stoneRemoval()
        case .gameStarted: build.baseGame(.liveTheirMove); build.startedGame()
        case .gameStartedCorrespondence: build.baseGame(.correspondenceTheirMove); build.startedGame()
        case .challengeReceived: build.baseGame(.liveTheirMove); build.receive(.usual)
        case .unusualChallenge: build.baseGame(.liveTheirMove); build.receive(.unusual)
        case .searching: build.baseGame(.correspondenceTheirMove); build.quickMatch(.live)
        case .hostingRengo: build.baseGame(.correspondenceTheirMove); build.hostRengo()
        case .waiting:
            build.baseGame(.correspondenceTheirMove)
            build.quickMatch(.live); build.quickMatch(.correspondence)
            build.openChallenge(); build.send(.quietPine); build.joinRengo()
        case .correspondenceYourMove: build.baseGame(.correspondenceTheirMove); build.correspondenceGames()
        case .nothingLeads:
            build.baseGame(.correspondenceTheirMove); build.receive(.correspondence); build.conversations()
        case .several:
            build.baseGame(.liveTheirMove); build.harborMist(.yourMove); build.receive(.usual)
            build.quickMatch(.live); build.quickMatch(.correspondence); build.openChallenge()
            build.correspondenceGames(); build.conversations()
        case .superchat: build.baseGame(.liveTheirMove); build.harborMist(.yourMove); build.moderatorMessage()
        case .rematchOffered: build.baseGame(.finished); build.receive(.rematch)
        case .rematchBothAsked: build.baseGame(.finished); build.receive(.rematch); build.send(.rematch)
        case .unusualRematch: build.baseGame(.finished); build.receive(.unusualRematch)
        }
        state = build.state
        return build.seed
    }

    /// After the service exists: the live waiting count, read markers, then
    /// the moderator's superchat, unless `startsSuperchat` is false (the app
    /// starts it once per process).
    static func finish(_ selected: State, service: OGSService, startsSuperchat: Bool = true) {
        service.countWaitingLiveGamesForActivityFixture()
        // No-ops where the state has no such conversation.
        service.markPrivateMessageThreadAsRead(peerId: Cast.mossLantern.id)
        service.markPrivateMessageThreadAsRead(peerId: Cast.cedarWave.id)
        if startsSuperchat, selected == .superchat, let user = service.user {
            service.handleSuperchat(config: superchatPayload(for: user, enable: true))
        }
    }

    // MARK: Answering actions

    /// How a state's service answers Accept, Reject and Withdraw itself
    /// (`--surround-activity-actions`): `delay` after each is sent, with the
    /// change OGS's next update would bring, except that under `fail-once`
    /// each challenge's first action fails, and under `succeed-listed` the
    /// item stays in the service's lists, as OGS keeps it until that update.
    /// Quick Match searches keep the socket.
    struct Actions: Equatable {
        var mode: SurroundUITestContract.ActivityActions
        /// The state's clock. A game an accepted challenge starts begins at its now.
        var clock: Clock
        var delay: TimeInterval = 0.35
    }

    /// The active game OGS starts when the user accepts `challenge`: the
    /// challenger plays Black and moves first, on an empty board with the
    /// challenge's settings and clock, so it is live or correspondence as the
    /// challenge is. Its id is `ActivityFixtureID.acceptedGameID`. Nil
    /// without a challenger, or when `template` isn't a state's game 26268404.
    static func acceptedGame(_ challenge: any OGSSubmittedChallenge, user: OGSUser, template: Game,
                             clock: Clock) -> Game? {
        guard let challenger = challenge.challenger, template.gameData?.players.white.id == user.id else {
            return nil
        }
        var state = OGSService.BootstrapState()
        state.user = user
        state.activeGames[Contract.fixtureGameID] = template
        // The game starts now, also on a running clock.
        var build = Builder(state: state, clock: Clock(reference: clock.now.rounded(.down), isFrozen: clock.isFrozen))
        let id = ID.acceptedGameID(challenge.id)
        build.accepted(challenge, from: challenger, id: id)
        return build.state.activeGames[id]
    }

    /// OGS's `private-superchat` event, as Goban's ServerToClient protocol declares it.
    static func superchatPayload(for user: OGSUser, enable: Bool,
                                 moderator: OGSUser = Cast.moderator) -> [String: Any] {
        ["moderator_id": moderator.id, "moderator_username": moderator.username,
         "player_id": user.id, "player_username": user.username, "enable": enable]
    }

    /// The moderator's own copy of a superchat, as OGS sends it to every
    /// connection of the moderator: `moderator_id` is the user's id, so it never covers.
    static func superchatEchoPayload(for user: OGSUser, enable: Bool) -> [String: Any] {
        superchatPayload(for: user, enable: enable, moderator: user)
    }

    /// CedarWave's live challenge in `challenge-received`, which the in-game
    /// control's state cycle also sends in the live-banner fixture.
    static func usualChallenge(to user: OGSUser) -> OGSDirectChallenge {
        direct(ID.usualChallengeID, from: Cast.cedarWave, to: user, Builder.liveByoyomi, ranked: true)
    }

    /// A direct challenge built on the sample one. Its game, which OGS
    /// makes with the challenge, is `gameID`, by default `id + 10_000`.
    private static func direct(_ id: Int, from challenger: OGSUser, to challenged: OGSUser,
                               _ system: TimeControlSystem, ranked: Bool, rules: OGSRule = .japanese,
                               komi: Double? = 6.5, gameID: Int? = nil) -> OGSDirectChallenge {
        var challenge = OGSChallengeSampleData.sampleChallenge
        challenge.id = id
        challenge.challenger = challenger
        challenge.challenged = challenged
        challenge.game.id = gameID ?? id + 10_000
        challenge.game.name = "Friendly Match"
        challenge.game.width = 19
        challenge.game.height = 19
        challenge.game.ranked = ranked
        challenge.game.isPrivate = false
        challenge.game.handicap = 0
        challenge.game.komi = komi
        challenge.game.rules = rules
        challenge.game.disableAnalysis = false
        challenge.game.timeControl = system.timeControlObject
        return challenge
    }

    /// Names, ids and ranks as AppStoreScreenshotProfileData's in
    /// OGSService+Fixtures.swift, plus the design fixture's tenuki_tom.
    enum Cast {
        static let cedarWave = OGSUser(username: "CedarWave", id: 851_001, ranking: 25.629_229_229_465_31)
        static let jadeLantern = OGSUser(username: "JadeLantern", id: 851_002, ranking: 30.959_438_736_382_154)
        static let harborMist = OGSUser(username: "HarborMist", id: 851_003, ranking: 30.953_150_119_443_812)
        static let quietPine = OGSUser(username: "QuietPine", id: 851_006, ranking: 25.887_438_469_018_903)
        static let amberKite = OGSUser(username: "AmberKite", id: 851_009, ranking: 30.809_786_803_592_292)
        static let indigoCrane = OGSUser(username: "IndigoCrane", id: 851_011, ranking: 28.105_412_404_704_705)
        static let mapleRidge = OGSUser(username: "MapleRidge", id: 851_012, ranking: 27.088_590_439_774_116)
        static let tenukiTom = OGSUser(username: "tenuki_tom", id: 915_100, ranking: 32)
        static let mossLantern = OGSUser(username: "MossLantern", id: 916_001, ranking: 27)
        static let moderator = OGSUser(username: "WardenKestrel", id: SurroundUITestContract.ActivityFixtureID.moderatorID,
                                       ranking: 29, uiClass: "moderator", isModerator: true)
        /// The Debug commands' second moderator. Not in `all`, so no state
        /// caches a profile or history for it: the cover names it from the event.
        static let secondModerator = OGSUser(
            username: "SentinelHeron", id: SurroundUITestContract.ActivityFixtureID.secondModeratorID,
            ranking: 29, uiClass: "moderator", isModerator: true)
        static let all = [cedarWave, jadeLantern, harborMist, quietPine, amberKite, indigoCrane,
                          mapleRidge, tenukiTom, mossLantern, moderator]
    }

    private struct Builder {
        var state: OGSService.BootstrapState
        var seed: Seed
        let clock: Clock
        let user: OGSUser
        /// Game 26268404 as the journey built it.
        let template: OGSGame

        static let liveFischer = TimeControlSystem.Fischer(initialTime: 1_800, timeIncrement: 30, maxTime: 1_800)
        static let liveByoyomi = TimeControlSystem.ByoYomi(mainTime: 600, periods: 5, periodTime: 30)
        static let correspondence = TimeControlSystem.Fischer(initialTime: 259_200, timeIncrement: 86_400,
                                                              maxTime: 604_800)

        enum BaseRole { case liveTheirMove, correspondenceTheirMove, finished }
        enum Turn { case yourMove, theirMove, lastPeriod, lastPeriodAboveTen }
        enum Received { case usual, unusual, correspondence, rematch, unusualRematch }
        enum Sent { case quietPine, rematch }
        enum Search { case live, correspondence }

        init(state: OGSService.BootstrapState, clock: Clock) {
            guard let user = state.user,
                  let template = state.activeGames[SurroundUITestContract.fixtureGameID]?.gameData,
                  template.players.white.id == user.id else {
                preconditionFailure("Activity states build on the offline journey: game 26268404, the user as White.")
            }
            self.state = state
            self.clock = clock
            self.user = user
            self.template = template
            seed = Seed()
            for player in Cast.all { self.state.cachedUsersById[player.id] = player }
        }

        /// 26268404 against OrbitFox, on its own 30 min Fischer clock or on a
        /// correspondence one.
        mutating func baseGame(_ role: BaseRole) {
            let id = Contract.fixtureGameID
            switch role {
            case .liveTheirMove:      // OrbitFox 4:05, you 12:34
                addGame(id, vs: nil, Self.liveFischer, toMove: .black,
                        black: fischer(251), white: fischer(754), thinking: 6)
            case .finished:           // you won by resignation
                addGame(id, vs: nil, Self.liveFischer, toMove: .black,
                        black: fischer(251), white: fischer(754), thinking: 6, phase: .finished)
            case .correspondenceTheirMove:   // OrbitFox 2d 3h, you 4d 1h
                addGame(id, vs: nil, Self.correspondence, toMove: .black,
                        black: fischer(201_600), white: fischer(349_200), thinking: 18_000)
            }
        }

        mutating func harborMist(_ turn: Turn) {
            let id = ID.harborMistGameID
            switch turn {
            case .yourMove:      // 0:42 of main time, then 5×30 s
                addGame(id, vs: Cast.harborMist, Self.liveByoyomi, toMove: .white,
                        black: byoyomi(238, periods: 5), white: byoyomi(60, periods: 5), thinking: 18)
            case .theirMove:     // HarborMist has 3:10 of main time
                addGame(id, vs: Cast.harborMist, Self.liveByoyomi, toMove: .black,
                        black: byoyomi(197, periods: 5), white: byoyomi(495, periods: 5), thinking: 7)
            case .lastPeriod:    // 22 s into the last 30 s period: 0:08 left
                addGame(id, vs: Cast.harborMist, Self.liveByoyomi, toMove: .white,
                        black: byoyomi(0, periods: 3), white: byoyomi(0, periods: 1), thinking: 22)
            case .lastPeriodAboveTen:   // 18 s into the last period: 0:12, so it falls through 10 s 2 s later
                addGame(id, vs: Cast.harborMist, Self.liveByoyomi, toMove: .white,
                        black: byoyomi(0, periods: 3), white: byoyomi(0, periods: 1), thinking: 18)
            }
        }

        /// CedarWave to play on an empty board, 5 s after the game started.
        mutating func startedGame() {
            let id = ID.startedGameID
            addGame(id, vs: Cast.cedarWave, Self.liveByoyomi, toMove: .black,
                    black: byoyomi(600, periods: 5), white: byoyomi(600, periods: 5), thinking: 5,
                    emptyBoard: true)
            seed.startedGames[id] = clock.ago(5)
        }

        /// The game the user accepted from `challenge`, just started.
        mutating func accepted(_ challenge: any OGSSubmittedChallenge, from challenger: OGSUser, id: Int) {
            let system = challenge.game.timeControl.system
            addGame(id, vs: challenger, system, toMove: .black, black: start(of: system), white: start(of: system),
                    thinking: 0, emptyBoard: true, settings: challenge.game)
        }

        /// A stone removal MapleRidge has accepted and the user hasn't, so
        /// the game offers Accept. Scoring found no dead stones.
        mutating func stoneRemoval() {
            addGame(ID.stoneRemovalGameID, vs: Cast.mapleRidge, Self.liveByoyomi, toMove: .white,
                    black: byoyomi(130, periods: 5), white: byoyomi(210, periods: 5), thinking: 0,
                    phase: .stoneRemoval, removed: "")
        }

        /// Your move in three: 22h 19m, 2d 3h, and 1d 2h paused for the weekend.
        mutating func correspondenceGames() {
            let ids = ID.correspondenceGameIDs
            addGame(ids[0], vs: Cast.indigoCrane, Self.correspondence, toMove: .white,
                    black: fischer(205_200), white: fischer(91_140), thinking: 10_800)
            addGame(ids[1], vs: Cast.quietPine, Self.correspondence, toMove: .white,
                    black: fischer(259_200), white: fischer(190_800), thinking: 7_200)
            addGame(ids[2], vs: Cast.jadeLantern, Self.correspondence, toMove: .white,
                    black: fischer(172_800), white: fischer(93_600), thinking: 0, paused: true)
        }

        mutating func receive(_ kind: Received) {
            let challenge: OGSDirectChallenge
            switch kind {
            case .usual:
                challenge = ActivityFixtures.usualChallenge(to: user)
            case .unusual:   // 0.5 komi under Japanese rules is custom komi (OGSChallenge.useCustomKomi)
                challenge = direct(ID.unusualChallengeID, from: Cast.jadeLantern, to: user,
                                   .ByoYomi(mainTime: 300, periods: 3, periodTime: 20), ranked: false, komi: 0.5)
            case .correspondence:
                challenge = direct(ID.correspondenceChallengeID, from: Cast.cedarWave, to: user,
                                   Self.correspondence, ranked: true)
            case .rematch, .unusualRematch:
                // Sent after 26268404 ended, so its game is the newer one. The
                // unusual one asks for 0.5 komi, custom under 26268404's rules.
                challenge = direct(ID.rematchChallengeID, from: template.players.black, to: user, Self.liveFischer,
                                   ranked: template.ranked, rules: template.rules,
                                   komi: kind == .unusualRematch ? 0.5 : nil,
                                   gameID: ID.rematchGameID(ID.rematchChallengeID))
            }
            state.challengesReceived.append(challenge)
        }

        mutating func send(_ kind: Sent) {
            let challenge: OGSDirectChallenge
            switch kind {
            case .quietPine:     // sent 45 s ago
                challenge = direct(ID.sentChallengeID, from: user, to: Cast.quietPine, Self.liveByoyomi, ranked: true)
                seed.firstSeen["sent-\(challenge.id)"] = clock.ago(45)
            case .rematch:       // sent from 26268404's Rematch button 30 s ago
                challenge = direct(ID.rematchSentChallengeID, from: user, to: template.players.black,
                                   Self.liveFischer, ranked: template.ranked, rules: template.rules, komi: nil,
                                   gameID: ID.rematchGameID(ID.rematchSentChallengeID))
                seed.firstSeen["sent-\(challenge.id)"] = clock.ago(30)
            }
            state.challengesSent.append(challenge)
        }

        mutating func quickMatch(_ search: Search) {
            let entry: OGSAutomatchEntry
            switch search {
            case .live:              // searching for 1:12
                entry = OGSAutomatchEntry(
                    sizeSpeedOptions: [OGSAutomatchSizeSpeedOption(size: 19, speed: .live, system: .byoyomi)],
                    uuid: ID.liveQuickMatchUUID, creationTimestamp: clock.ago(72))
            case .correspondence:    // searching for 1 h
                entry = OGSAutomatchEntry(
                    sizeSpeedOptions: [OGSAutomatchSizeSpeedOption(size: 19, speed: .correspondence, system: .fischer),
                                       OGSAutomatchSizeSpeedOption(size: 13, speed: .correspondence, system: .fischer)],
                    uuid: ID.correspondenceQuickMatchUUID, creationTimestamp: clock.ago(3_600))
            }
            state.autoMatchEntryById[entry.uuid] = entry
        }

        /// The user's live 9×9 open challenge, open for 3:40.
        mutating func openChallenge() {
            var challenge = OGSChallengeSampleData.sampleOpenChallenge   // byo-yomi, tagged live
            challenge.id = ID.openChallengeID
            challenge.challenger = user
            challenge.game.id = ID.openChallengeID + 10_000
            challenge.game.width = 9
            challenge.game.height = 9
            state.openChallengeSentById[challenge.id] = challenge
            seed.firstSeen["open-\(challenge.id)"] = clock.ago(220)
        }

        /// The organizer is not playing. Assign the nominee to make
        /// three assigned players, then Start becomes available.
        mutating func hostRengo() {
            var challenge = OGSChallengeSampleData.sampleRengoChallenge
            challenge.id = ID.rengoChallengeID
            challenge.challenger = user
            challenge.game.id = ID.rengoChallengeID + 10_000
            challenge.game.rengoAutoStart = 0
            challenge.game.rengoBlackTeam = [Cast.cedarWave.id]
            challenge.game.rengoWhiteTeam = [Cast.quietPine.id]
            challenge.game.rengoNominees = [Cast.amberKite.id]
            challenge.game.rengoParticipants = [Cast.cedarWave.id, Cast.quietPine.id, Cast.amberKite.id]
            state.hostingRengoChallengeById[challenge.id] = challenge
            seed.firstSeen["rengo-\(challenge.id)"] = clock.ago(600)
        }

        /// AmberKite's casual correspondence Rengo, which the user joined 10 min ago.
        mutating func joinRengo() {
            var challenge = OGSChallengeSampleData.sampleRengoChallenge
            challenge.id = ID.rengoChallengeID
            challenge.challenger = Cast.amberKite
            challenge.game.id = ID.rengoChallengeID + 10_000
            challenge.game.rengoNominees = [user.id]
            challenge.game.rengoWhiteTeam = [Cast.amberKite.id]
            challenge.game.rengoParticipants = [Cast.amberKite.id, user.id]
            state.participatingRengoChallengeById[challenge.id] = challenge
            seed.firstSeen["rengo-\(challenge.id)"] = clock.ago(600)
        }

        /// Two unread, then two read: MossLantern 40 min ago and CedarWave
        /// 25 h ago, before the app launched, which the list shows too, as
        /// the app does (`ActivityFixtures.finish` reads them).
        mutating func conversations() {
            message(from: Cast.tenukiTom, "gg! Rematch tomorrow?", ago: 120)
            message(from: Cast.quietPine, "Thanks for the review of our last game", ago: 1_500)
            message(from: Cast.mossLantern, "See you at the club on Sunday", ago: 2_400)
            message(from: Cast.cedarWave, "Good game yesterday!", ago: 90_000)
        }

        mutating func moderatorMessage() {
            message(from: Cast.moderator, "Hello, I'm a moderator. Please reply here before you play on.", ago: 60)
        }

        private mutating func message(from peer: OGSUser, _ text: String, ago seconds: TimeInterval) {
            state.privateMessages.append(OGSPrivateMessage(from: peer, to: user, content: OGSPrivateMessageContent(
                id: "activity-fixture-\(peer.id)", message: text, timestamp: clock.ago(seconds))))
        }

        private func direct(_ id: Int, from challenger: OGSUser, to challenged: OGSUser, _ system: TimeControlSystem,
                            ranked: Bool, rules: OGSRule = .japanese, komi: Double? = 6.5,
                            gameID: Int? = nil) -> OGSDirectChallenge {
            ActivityFixtures.direct(id, from: challenger, to: challenged, system, ranked: ranked, rules: rules,
                                    komi: komi, gameID: gameID)
        }

        private func fischer(_ seconds: TimeInterval) -> ThinkingTime {
            ThinkingTime(thinkingTime: seconds, thinkingTimeLeft: seconds)
        }

        private func byoyomi(_ main: TimeInterval, periods: Int) -> ThinkingTime {
            ThinkingTime(thinkingTime: main, thinkingTimeLeft: main, periods: periods, periodsLeft: periods,
                         periodTime: 30, periodTimeLeft: 30)
        }

        /// A player's time when a game on `system` starts.
        private func start(of system: TimeControlSystem) -> ThinkingTime {
            switch system {
            case .ByoYomi(let main, let periods, let periodTime):
                ThinkingTime(thinkingTime: TimeInterval(main), thinkingTimeLeft: TimeInterval(main), periods: periods,
                             periodsLeft: periods, periodTime: TimeInterval(periodTime),
                             periodTimeLeft: TimeInterval(periodTime))
            case .Canadian(let main, let periodTime, let stones):
                ThinkingTime(thinkingTime: TimeInterval(main), thinkingTimeLeft: TimeInterval(main), movesLeft: stones,
                             blockTime: TimeInterval(periodTime), blockTimeLeft: TimeInterval(periodTime))
            case .Fischer(let initial, _, _): fischer(TimeInterval(initial))
            case .Simple(let perMove): fischer(TimeInterval(perMove))
            case .Absolute(let total): fischer(TimeInterval(total))
            case .None, .Unknown: ThinkingTime()
            }
        }

        /// A started clock as OGS sends it: `toMove` has thought `thinking` seconds
        /// since the last move; `black` and `white` are the times at that move.
        /// `settings`, from the challenge an empty board came from, replace the
        /// template's board, rules and komi. `removed`, in stone removal, is the
        /// removal the opponent, Black, has accepted and the user hasn't.
        private mutating func addGame(
            _ id: Int, vs opponent: OGSUser?, _ system: TimeControlSystem, toMove: StoneColor,
            black: ThinkingTime, white: ThinkingTime, thinking: TimeInterval,
            phase: OGSGamePhase = .play, paused: Bool = false, emptyBoard: Bool = false,
            settings: (any OGSChallengeGameDetail)? = nil, removed: String? = nil
        ) {
            var data = template
            data.gameId = id
            if let opponent {
                data.players.black = opponent
                data.blackPlayerId = opponent.id
            }
            if let removed {
                data.removed = removed
                data.players.black.acceptedStones = removed
                data.players.white.acceptedStones = nil
            }
            data.timeControl = system.timeControlObject
            data.phase = phase
            data.outcome = phase == .finished ? "Resignation" : nil
            data.winner = phase == .finished ? user.id : nil
            if emptyBoard {
                data.moves = []
                data.handicap = 0
                data.freeHandicapPlacement = false
                data.komi = 6.5
                data.rules = .japanese
                if let settings {
                    data.gameName = settings.name
                    data.width = settings.width
                    data.height = settings.height
                    data.ranked = settings.ranked
                    data.handicap = settings.handicap
                    data.komi = settings.komi ?? data.komi
                    data.rules = settings.rules
                }
            } else if phase == .play && toMove == .black {
                data.moves = Array(template.moves.dropLast())   // 185 moves leave White to play
            }
            var gameClock = data.clock
            gameClock.blackPlayerId = data.players.black.id
            gameClock.whitePlayerId = data.players.white.id
            gameClock.currentPlayerColor = toMove
            gameClock.currentPlayerId = toMove == .black ? data.players.black.id : data.players.white.id
            gameClock.blackTime = black
            gameClock.whiteTime = white
            gameClock.started = true
            gameClock.lastMoveTime = clock.ago(thinking) * 1_000
            gameClock.timeUntilExpiration = nil
            // The acceptance countdown differs from both players' paused clocks.
            gameClock.stoneRemovalExpiration = phase == .stoneRemoval ? (clock.reference + 297) * 1_000 : nil
            if case .ByoYomi = system {
                gameClock.expiration = nil
            } else {
                let moving = toMove == .black ? black : white
                gameClock.expiration = gameClock.lastMoveTime + (moving.thinkingTime ?? 0) * 1_000
            }
            data.pauseControl = paused
                ? try! JSONDecoder().decode(OGSPauseControl.self, from: Data(#"{"weekend": true}"#.utf8))
                : nil
            if phase == .stoneRemoval {
                data.pauseControl = try! JSONDecoder().decode(OGSPauseControl.self, from: Data(#"{"stone-removal": true}"#.utf8))
            }
            gameClock.pauseControl = data.pauseControl
            gameClock.pausedTime = data.pauseControl == nil ? nil : gameClock.lastMoveTime
            data.clock = gameClock
            let game = Game(ogsGame: data)
            game.ogsRawData = [:]
            // Game(ogsGame:) measured from the wall clock, and calculateTimeLeft leaves a
            // clock alone until a whole second has passed (stone removal's thinking 0),
            // so start again from the clock at the last move.
            game.clock = gameClock
            game.clock?.calculateTimeLeft(with: system, pauseControl: game.pauseControl,
                                          now: clock.reference * 1_000)
            state.activeGames[id] = game
        }
    }
}

#if MAIN_APP
extension ActivityFixtures {
    /// The launch's state and reference second, read once so every window shares them.
    static let selected: Launch? = {
        guard SurroundUITestContract.isEnabled else { return nil }
        do {
            return try ActivityFixtures.parse(ProcessInfo.processInfo.arguments,
                                              reference: Date().timeIntervalSince1970)
        } catch {
            preconditionFailure("\(error)")
        }
    }()

    /// The launch's reference second, shared by every window: the selected
    /// state's own, or else the second the first offline service was made
    /// in (`OGSService.offlineUITestInstance()` reads it first). Plain
    /// journeys time game 26268404 from it, and UI tests stop the time
    /// searched there.
    static let launchSecond: TimeInterval = selected?.clock.reference ?? Date().timeIntervalSince1970.rounded(.down)

    /// Where this launch stops the time searched; nil where it moves.
    static var timeSearchedStopsAt: TimeInterval? {
        timeSearchedStop(isUITesting: SurroundUITestContract.isEnabled, selected: selected, launchSecond: launchSecond)
    }

    /// The selected state's seed, once a window has built it.
    private(set) static var selectedSeed: Seed?

    /// Set once the first service is made. The superchat store is app-wide,
    /// so only that service starts the state's superchat: re-made root
    /// services and new windows join the store as it is, Done included.
    private static var hasStartedSuperchat = false

    /// The plain offline journey's service in the selected state; nil without one.
    static func selectedService(from state: OGSService.BootstrapState,
                                make: (OGSService.BootstrapState) -> OGSService) -> OGSService? {
        guard let selected = Self.selected else { return nil }
        var state = state
        selectedSeed = apply(selected.state, to: &state, clock: selected.clock)
        state.activityActions = SurroundUITestContract.activityActions.map { Actions(mode: $0, clock: selected.clock) }
        let service = make(state)
        finish(selected.state, service: service, startsSuperchat: !hasStartedSuperchat)
        hasStartedSuperchat = true
        return service
    }

    /// Activity's input in the selected state, for Debug probes that draw real rows.
    static func selectedInput(_ ogs: OGSService, place: ActivityModel.Place) -> ActivityModel.Input? {
        guard let selected = Self.selected, let seed = selectedSeed else { return nil }
        return input(ogs, place: place, seed: seed, clock: selected.clock)
    }
}
#endif
#endif
