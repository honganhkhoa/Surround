//
//  ChallengeTests.swift
//  SurroundTests
//
//  Created by Anh Khoa Hong on 2024/3/18.
//

import XCTest

final class ChallengeTests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testParsingSeekgraphChallenge() throws {
        let seekgraphChallenge = #"""
            {
                "challenge_id": 28448023,
                "user_id": 655163,
                "username": "Spidermonkey",
                "rank": 25.223410705952766,
                "pro": 0,
                "min_rank": 23,
                "max_rank": 27,
                "game_id": 62661221,
                "name": "Friendly Match",
                "ranked": true,
                "handicap": 0,
                "komi": null,
                "rules": "japanese",
                "width": 9,
                "height": 9,
                "challenger_color": "white",
                "disable_analysis": false,
                "time_control": "simple",
                "time_control_parameters": {
                    "per_move": 20,
                    "pause_on_weekends": false,
                    "speed": "live",
                    "system": "simple",
                    "time_control": "simple"
                },
                "time_per_move": 20,
                "rengo": false,
                "rengo_nominees": [],
                "rengo_black_team": [],
                "rengo_white_team": [],
                "rengo_participants": [],
                "rengo_casual_mode": false,
                "rengo_auto_start": 0,
                "invite_only": false,
                "uuid": "3tiGdpJSds8kbo3ZBCbqv6",
                "created": "2024-03-21T02:58:09"
            }
            """#

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let challenge = try! decoder.decode(OGSSeekgraphChallenge.self, from: seekgraphChallenge.data(using: .utf8)!)
        
        XCTAssertEqual(challenge.id, 28448023)
        XCTAssertEqual(challenge.createdAt, Date(timeIntervalSince1970: 1_710_989_889),
                       "\"2024-03-21T02:58:09\" has no zone, and OGS means UTC.")
        XCTAssertEqual(challenge.challenger?.id, 655163)
        XCTAssertEqual(challenge.challenger?.username, "Spidermonkey")
        XCTAssertEqual(challenge.game.minRank, 23)
        XCTAssertEqual(challenge.game.maxRank, 27)
        XCTAssertEqual(challenge.game.id, 62661221)
        XCTAssertEqual(challenge.game.name, "Friendly Match")
        XCTAssertEqual(challenge.game.ranked, true)
        XCTAssertEqual(challenge.game.handicap, 0)
        XCTAssertEqual(challenge.game.komi, nil)
        XCTAssertEqual(challenge.game.rules, .japanese)
        XCTAssertEqual(challenge.game.width, 9)
        XCTAssertEqual(challenge.game.height, 9)
        XCTAssertEqual(challenge.challengerColor, .white)
        XCTAssertEqual(challenge.game.disableAnalysis, false)
        XCTAssertEqual(challenge.game.timeControl.system, TimeControlSystem.Simple(perMove: 20))
        XCTAssertEqual(challenge.rengo, false)
    }
    
    func testParsingSeekgraphRengoChallenge() throws {
        let seekgraphRengoChallenge = #"""
            {
                "challenge_id": 28445989,
                "user_id": 1523852,
                "username": "zzbaebae",
                "rank": 27.878894400082505,
                "pro": 0,
                "min_rank": -1000,
                "max_rank": 1000,
                "game_id": 62656196,
                "name": "친선 대국",
                "ranked": false,
                "handicap": 0,
                "komi": null,
                "rules": "korean",
                "width": 19,
                "height": 19,
                "challenger_color": "automatic",
                "disable_analysis": false,
                "time_control": "simple",
                "time_control_parameters": {
                    "per_move": 72000,
                    "pause_on_weekends": false,
                    "speed": "correspondence",
                    "system": "simple",
                    "time_control": "simple"
                },
                "time_per_move": 72000,
                "rengo": true,
                "rengo_nominees": [],
                "rengo_black_team": [
                    1523852
                ],
                "rengo_white_team": [],
                "rengo_participants": [
                    1523852
                ],
                "rengo_casual_mode": true,
                "rengo_auto_start": 6,
                "invite_only": false,
                "uuid": "34kAuPtdo3yVCws573W3u3",
                "created": "2024-03-20T22:26:56"
            }
            """#
        
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let challenge = try! decoder.decode(OGSSeekgraphChallenge.self, from: seekgraphRengoChallenge.data(using: .utf8)!)
        
        XCTAssertEqual(challenge.id, 28445989)
        XCTAssertEqual(challenge.challenger?.id, 1523852)
        XCTAssertEqual(challenge.challenger?.username, "zzbaebae")
        XCTAssertEqual(challenge.game.minRank, -1000)
        XCTAssertEqual(challenge.game.maxRank, 1000)
        XCTAssertEqual(challenge.game.id, 62656196)
        XCTAssertEqual(challenge.game.name, "친선 대국")
        XCTAssertEqual(challenge.game.ranked, false)
        XCTAssertEqual(challenge.game.handicap, 0)
        XCTAssertEqual(challenge.game.komi, nil)
        XCTAssertEqual(challenge.game.rules, .korean)
        XCTAssertEqual(challenge.game.width, 19)
        XCTAssertEqual(challenge.game.height, 19)
        XCTAssertEqual(challenge.challengerColor, nil)
        XCTAssertEqual(challenge.game.disableAnalysis, false)
        XCTAssertEqual(challenge.game.timeControl.system, .Simple(perMove: 72000))
        XCTAssertEqual(challenge.game.timeControl.pauseOnWeekends, false)
        XCTAssertEqual(challenge.rengo, true)
        XCTAssertEqual(challenge.game.rengoCasualMode, true)
        XCTAssertEqual(challenge.game.rengoAutoStart, 6)
        XCTAssertEqual(challenge.game.rengoBlackTeam?.count, 1)
        XCTAssertEqual(challenge.game.rengoParticipants?.count, 1)
    }
    
    func testParskingSeekgraphChallenge2() throws {
        let seekgraphChallenge = #"""
            {
                "challenge_id": 28497213,
                "user_id": 1494583,
                "username": "janeeyree23",
                "rank": 24.303382182144386,
                "pro": 0,
                "min_rank": -1000,
                "max_rank": 1000,
                "game_id": 62789185,
                "name": "ryo",
                "ranked": false,
                "handicap": 0,
                "komi": 7.5,
                "rules": "chinese",
                "width": 9,
                "height": 9,
                "challenger_color": "black",
                "disable_analysis": false,
                "time_control": "byoyomi",
                "time_control_parameters": {
                    "main_time": 604800,
                    "period_time": 86400,
                    "periods": 5,
                    "periods_min": 1,
                    "periods_max": 300,
                    "pause_on_weekends": true,
                    "speed": "correspondence",
                    "system": "byoyomi",
                    "time_control": "byoyomi"
                },
                "time_per_move": 107733,
                "rengo": false,
                "rengo_nominees": [],
                "rengo_black_team": [],
                "rengo_white_team": [],
                "rengo_participants": [],
                "rengo_casual_mode": false,
                "rengo_auto_start": 0,
                "invite_only": false,
                "uuid": "3GTMb7PkW2tVYR2s9rXv2t",
                "created": "2024-03-25T08:35:02"
            }
            """#
        
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let challenge = try! decoder.decode(OGSSeekgraphChallenge.self, from: seekgraphChallenge.data(using: .utf8)!)

        XCTAssertEqual(challenge.game.komi, 7.5)
    }

    func testParsingDirectChallenge() throws {
        let directChallenge = #"""
            {
              "id": 10813,
              "challenger": {
                "id": 1768,
                "username": "hakhoa3",
                "country": "un",
                "icon": "https://secure.gravatar.com/avatar/db29450c3f5e97f97846693611f98c15?s=64&d=retro",
                "ratings": {
                  "version": 5,
                  "overall": {
                    "rating": 1003.5976036531721,
                    "deviation": 350,
                    "volatility": 0.06
                  }
                },
                "ranking": 15,
                "professional": false,
                "ui_class": "provisional"
              },
              "challenged": {
                "id": 1765,
                "username": "hakhoa",
                "country": "un",
                "icon": "https://secure.gravatar.com/avatar/8698ff92115213ab187d31d4ee5da8ea?s=64&d=retro",
                "ratings": {
                  "version": 5,
                  "overall": {
                    "rating": 1510.3007606332371,
                    "deviation": 243.59651454189097,
                    "volatility": 0.060002852579482076
                  }
                },
                "ranking": 24.46181388604712,
                "professional": false,
                "ui_class": "provisional"
              },
              "game": {
                "related": {
                  "detail": "/api/v1/games/16896"
                },
                "players": {
                  "black": {
                    "username": null,
                    "ranking": 0,
                    "professional": false
                  },
                  "white": {
                    "username": null,
                    "ranking": 0,
                    "professional": false
                  }
                },
                "id": 16896,
                "name": "Friendly Match",
                "creator": 1768,
                "mode": "game",
                "source": "play",
                "black": null,
                "white": null,
                "width": 19,
                "height": 19,
                "rules": "japanese",
                "ranked": true,
                "handicap_rank_difference": null,
                "handicap": -1,
                "komi": null,
                "time_control": "byoyomi",
                "black_player_rank": 0,
                "black_player_rating": "0.000",
                "white_player_rank": 0,
                "white_player_rating": "0.000",
                "time_per_move": 91187,
                "time_control_parameters": "{\"system\": \"byoyomi\", \"time_control\": \"byoyomi\", \"speed\": \"correspondence\", \"pause_on_weekends\": true, \"main_time\": 604800, \"period_time\": 86400, \"periods\": 5}",
                "disable_analysis": false,
                "tournament": null,
                "tournament_round": 0,
                "ladder": null,
                "pause_on_weekends": true,
                "outcome": "",
                "black_lost": true,
                "white_lost": true,
                "annulled": false,
                "started": null,
                "ended": null,
                "sgf_filename": null,
                "historical_ratings": {},
                "rengo": false,
                "rengo_black_team": null,
                "rengo_white_team": null,
                "rengo_casual_mode": true,
                "flags": null,
                "bot_detection_results": null
              },
              "group": null,
              "challenger_color": "white",
              "aga_rated": false
            }
            """#
        
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let challenge = try! decoder.decode(OGSDirectChallenge.self, from: directChallenge.data(using: .utf8)!)
        
        XCTAssertEqual(challenge.challenger?.username, "hakhoa3")
        XCTAssertEqual(challenge.challenged?.username, "hakhoa")
        XCTAssertEqual(challenge.game.rules, .japanese)
        XCTAssertEqual(challenge.game.handicap, -1)
        XCTAssertEqual(challenge.challengerColor, .white)
        XCTAssertEqual(challenge.game.timeControl.system, .ByoYomi(mainTime: 604800, periods: 5, periodTime: 86400))
    }
    
    private func reloaded(_ challenge: OGSChallengeTemplate) throws -> ChallengeDraft {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data = try encoder.encode(challenge)
        return ChallengeDraft(initialChallenge: try decoder.decode(OGSChallengeTemplate.self, from: data))
    }

    func testSavedAutomaticKomiAndRandomColorYieldToExplicitChoices() throws {
        var saved = ChallengeDraft.defaultChallengeTemplate
        saved.game.ranked = false
        saved.game.komiAuto = "automatic"
        saved.game.komi = 5.5
        saved.randomColor = true
        let editor = try reloaded(saved)
        XCTAssertTrue(editor.standardKomi)
        XCTAssertEqual(editor.komi, 6.5)
        XCTAssertFalse(editor.automaticColor)
        XCTAssertNil(editor.yourColor)
        XCTAssertTrue(editor.challenge.randomColor)

        editor.standardKomi = false
        editor.komi = 7
        editor.yourColor = .white
        let preview = editor.challenge
        XCTAssertTrue(preview.useCustomKomi)
        XCTAssertEqual(preview.game.komiAuto, "custom")
        XCTAssertEqual(preview.game.komi, 7)
        XCTAssertEqual(preview.challengerColor, .white)
        XCTAssertFalse(preview.randomColor)

        let reopened = try reloaded(preview)
        XCTAssertFalse(reopened.standardKomi)
        XCTAssertEqual(reopened.komi, 7)
        XCTAssertEqual(reopened.yourColor, .white)
        reopened.automaticColor = true
        reopened.standardKomi = true
        let automatic = try reloaded(reopened.challenge)
        XCTAssertTrue(automatic.automaticColor)
        XCTAssertFalse(automatic.challenge.randomColor)
        XCTAssertNil(automatic.challenge.challengerColor)
        XCTAssertTrue(automatic.standardKomi)
        XCTAssertNil(automatic.challenge.game.komi)
    }

    func testFixedKomiSurvivesReopeningAndChangingTheRulesEvenAtTheDefaultValue() throws {
        for rule in OGSRule.allCases {
            let draft = ChallengeDraft()
            draft.rulesSet = rule
            draft.isRanked = false
            draft.standardKomi = false
            XCTAssertEqual(draft.komi, rule.defaultKomi)
            XCTAssertTrue(draft.challenge.useCustomKomi)
            let saved = try reloaded(draft.challenge)
            XCTAssertFalse(saved.standardKomi)
            saved.rulesSet = rule == .nz ? .japanese : .nz
            XCTAssertEqual(saved.komi, rule.defaultKomi)
            saved.standardKomi = true
            XCTAssertEqual(saved.komi, saved.rulesSet.defaultKomi)
            XCTAssertFalse(saved.challenge.useCustomKomi)
        }
    }

    func testHandicapAndRankedGamesKeepKomiConsistentAcrossTheFormAndPreview() throws {
        for rules in OGSRule.allCases {
            let draft = ChallengeDraft()
            draft.rulesSet = rules
            draft.isRanked = false
            draft.handicap = 3
            XCTAssertEqual(draft.komi, rules == .nz ? 0 : 0.5)
            XCTAssertTrue(draft.standardKomi)
            draft.komi = 3.5
            XCTAssertTrue(draft.challenge.useCustomKomi)

            draft.handicap = -1
            draft.standardKomi = false
            draft.komi = 4.5
            XCTAssertTrue(draft.standardKomi)
            XCTAssertFalse(draft.allowsCustomKomi)
            XCTAssertNil(draft.challenge.game.komi)
            draft.handicap = 0
            XCTAssertEqual(draft.komi, rules.defaultKomi)
            XCTAssertTrue(draft.allowsCustomKomi)

            draft.handicap = 12
            draft.isPrivate = true
            draft.standardBoardSize = false
            draft.boardHeight = 18
            draft.komi = 3.5
            draft.isRanked = true
            XCTAssertEqual(draft.handicap, 9)
            XCTAssertFalse(draft.isPrivate)
            XCTAssertTrue(draft.standardBoardSize)
            XCTAssertEqual(draft.boardHeight, 19)
            XCTAssertFalse(draft.allowsCustomKomi)
            XCTAssertTrue(draft.standardKomi)
            XCTAssertEqual(draft.challenge.game.komiAuto, "automatic")
            XCTAssertNil(try reloaded(draft.challenge).challenge.game.komi)
        }
    }

    func testPreviewIncludesEditsWhileAnAdvancedPageCoversTheForm() throws {
        let draft = ChallengeDraft()
        draft.isRanked = false
        draft.gameName = "Local settings"
        draft.standardBoardSize = false
        draft.boardWidth = 20
        draft.boardHeight = 18
        draft.rankRestricted = true
        draft.minRank = 6
        draft.maxRank = 17
        draft.timeControlSpeed = .correspondence
        draft.pauseOnWeekend = false
        draft.analysisDisabled = true
        draft.automaticColor = false
        draft.yourColor = nil

        let saved = try reloaded(draft.challenge)
        XCTAssertEqual(saved.gameName, draft.gameName)
        XCTAssertEqual(saved.boardWidth, 20)
        XCTAssertEqual(saved.boardHeight, 18)
        XCTAssertFalse(saved.standardBoardSize)
        XCTAssertEqual(saved.timeControlSpeed, .correspondence)
        XCTAssertFalse(saved.pauseOnWeekend)
        XCTAssertTrue(saved.analysisDisabled)
        XCTAssertTrue(saved.challenge.randomColor)
        XCTAssertTrue(saved.rankRestricted)
        XCTAssertEqual(saved.minRank, 6)
        XCTAssertEqual(saved.maxRank, 17)

        saved.opponent = OGSUser(username: "Opponent", id: 123)
        saved.isOpen = false
        XCTAssertEqual(saved.challenge.challenged?.id, 123)
        XCTAssertEqual(saved.challenge.game.minRank, -1000)
        XCTAssertEqual(saved.challenge.game.maxRank, 1000)
        saved.isOpen = true
        XCTAssertNil(saved.challenge.challenged)
        XCTAssertEqual(saved.challenge.game.minRank, 6)
        XCTAssertEqual(saved.challenge.game.maxRank, 17)
    }

    func testBoardDimensionsIgnoreLateRepeatsFromThePreviousSizeMode() {
        let draft = ChallengeDraft()
        draft.setSizeStep(1, for: .height, standard: true)
        XCTAssertEqual([draft.boardWidth, draft.boardHeight], [13, 13])
        draft.isRanked = false
        draft.standardBoardSize = false
        draft.setSizeStep(2, for: .width, standard: true)
        XCTAssertEqual([draft.boardWidth, draft.boardHeight], [13, 13])

        draft.setSizeStep(20, for: .width, standard: false)
        draft.setSizeStep(18, for: .height, standard: false)
        draft.setSizeStep(26, for: .height, standard: false)
        XCTAssertEqual([draft.boardWidth, draft.boardHeight], [20, 18])

        draft.standardBoardSize = true
        XCTAssertEqual([draft.boardWidth, draft.boardHeight], [19, 19])
        draft.setSizeStep(0, for: .height, standard: true)
        draft.setSizeStep(2, for: .width, standard: false)
        draft.setSizeStep(20, for: .height, standard: false)
        draft.setSizeStep(3, for: .height, standard: true)
        XCTAssertEqual([draft.boardWidth, draft.boardHeight], [9, 9])
    }

    func testClockEditsSurviveSwitchingSystemsAndResetOnlyTheCurrentSpeed() throws {
        let draft = ChallengeDraft()
        let live = TimeControlSpeed.live.defaultTimeOptions
        var byoYomi = draft.finalTimeControl
        byoYomi.periods = 6
        draft.updateClock(byoYomi, for: .live)
        draft.selectClock(live[0])
        draft.selectClock(.None)
        XCTAssertEqual(draft.finalTimeControl.periods, 6)

        draft.selectClock(live[1])
        var fischer = draft.finalTimeControl
        fischer.timeIncrement = 35
        draft.updateClock(fischer, for: .live)
        draft.updateClock(byoYomi, for: .live)
        XCTAssertEqual(draft.finalTimeControl.timeIncrement, 35)
        draft.selectClock(live[0])
        XCTAssertEqual(draft.finalTimeControl, byoYomi)

        draft.isBlitz = true
        draft.selectClock(TimeControlSpeed.blitz.defaultTimeOptions[1])
        draft.updateClock(fischer, for: .live)
        XCTAssertEqual(draft.finalTimeControl.timeIncrement, 10)
        let blitz = try reloaded(draft.challenge)
        XCTAssertEqual(blitz.finalTimeControlSpeed, .blitz)
        XCTAssertEqual(blitz.finalTimeControl.system, draft.finalTimeControl.system)

        draft.timeControlSpeed = .correspondence
        var slow = draft.finalTimeControl
        slow.maxTime = 10 * 86400
        draft.updateClock(slow, for: .correspondence)
        draft.timeControlSpeed = .live
        draft.isBlitz = false
        draft.selectClock(live[1])
        XCTAssertEqual(draft.finalTimeControl, fischer)
        XCTAssertEqual(try reloaded(draft.challenge).finalTimeControl.system, fischer.system)

        draft.revertToStandardClock()
        XCTAssertEqual(draft.finalTimeControl.system, live[0])
        draft.selectClock(live[1])
        XCTAssertEqual(draft.finalTimeControl.system, live[1])
        XCTAssertEqual(draft.clock(for: .correspondence), slow)
        XCTAssertEqual(draft.clock(for: .blitz).system, blitz.finalTimeControl.system)
        XCTAssertEqual(ChallengeDraft().clock(for: .correspondence).maxTime, 7 * 86400)
    }

    func testOutgoingClockSteppersCannotEditTheNewSystem() {
        let draft = ChallengeDraft()
        let japanese = draft.editableClock
        japanese.wrappedValue.periods = 6
        japanese.wrappedValue.periodTime = 25
        let edited = draft.finalTimeControl
        XCTAssertEqual(edited.periods, 6)
        XCTAssertEqual(edited.periodTime, 25)

        let options = TimeControlSpeed.live.defaultTimeOptions
        draft.selectClock(options[2])
        let canadian = draft.editableClock
        let before = draft.finalTimeControl
        XCTAssertEqual(before.stonesPerPeriod, 10)
        japanese.wrappedValue.periodTime = 20
        japanese.wrappedValue.periods = 7
        XCTAssertEqual(draft.finalTimeControl, before)

        canadian.wrappedValue.periodTime = 150
        draft.selectClock(options[0])
        canadian.wrappedValue.periodTime = 120
        XCTAssertEqual(draft.finalTimeControl, edited)
        draft.selectClock(options[2])
        XCTAssertEqual(draft.finalTimeControl.periodTime, 150)
    }

    func testFischerMaximumCoversInitialTimeAndIncrementWhenEditing() throws {
        let draft = ChallengeDraft()
        draft.selectClock(TimeControlSpeed.live.defaultTimeOptions[1])
        var clock = draft.finalTimeControl
        clock.initialTime = 360
        draft.updateClock(clock, for: .live)
        XCTAssertEqual(draft.finalTimeControl.maxTime, 360)
        clock.timeIncrement = 420
        draft.updateClock(clock, for: .live)
        XCTAssertEqual(draft.finalTimeControl.maxTime, 420)
        clock.maxTime = 30
        draft.updateClock(clock, for: .live)
        XCTAssertEqual(try reloaded(draft.challenge).finalTimeControl.system,
                       .Fischer(initialTime: 360, timeIncrement: 420, maxTime: 420))
    }

    func testEffectiveClockSpeedHintFollowsTheBoardWithoutChangingTheChoice() {
        let draft = ChallengeDraft()
        draft.isBlitz = true
        draft.selectClock(.Absolute(totalTime: 300))
        XCTAssertNil(draft.differentEstimatedSpeed)
        draft.setSizeStep(0, for: .width, standard: true)
        XCTAssertEqual(draft.differentEstimatedSpeed, .live)
        XCTAssertEqual(draft.finalTimeControlSpeed, .blitz)
        XCTAssertEqual(draft.challenge.game.timeControl.system, .Absolute(totalTime: 300))
        draft.setSizeStep(1, for: .height, standard: true)
        XCTAssertNil(draft.differentEstimatedSpeed)
        draft.timeControlSpeed = .correspondence
        draft.selectClock(.None)
        XCTAssertNil(draft.differentEstimatedSpeed)
    }

    func testEditorDetectsUntaggedCorrespondenceClocksWithoutRewritingTheTag() throws {
        var setting = ChallengeDraft.defaultChallengeTemplate
        let clock = TimeControlSpeed.correspondence.defaultTimeOptions[0].timeControlObject
        setting.game.timeControl = clock
        setting.game.timeControl.codingData.speed = nil
        let draft = try reloaded(setting)
        XCTAssertEqual(draft.timeControlSpeed, .correspondence)
        XCTAssertEqual(draft.finalTimeControl.system, clock.system)
        XCTAssertNil(draft.challenge.game.timeControl.speed)
        draft.selectClock(TimeControlSpeed.correspondence.defaultTimeOptions[1])
        draft.selectClock(TimeControlSpeed.correspondence.defaultTimeOptions[0])
        XCTAssertNil(draft.challenge.game.timeControl.speed)
        XCTAssertEqual(draft.finalTimeControl.system, clock.system)
        draft.pauseOnWeekend = false
        XCTAssertEqual(draft.challenge.game.timeControl.pauseOnWeekends, false)
    }

    func testQuickMatchSuggestionsUseTheSameSpeedAsOpenGames() {
        var game = ChallengeDraft.defaultChallengeTemplate.game
        game.timeControl = TimeControlSystem.Absolute(totalTime: 200_000).timeControlObject
        game.timeControl.codingData.speed = nil
        game.width = 9
        game.height = 9
        XCTAssertTrue(game.matchesQuickMatch(sizes: [9], speeds: [.correspondence]))
        XCTAssertFalse(game.matchesQuickMatch(sizes: [9], speeds: [.rapid, .live]))
        XCTAssertFalse(game.matchesQuickMatch(sizes: [19], speeds: [.correspondence]))
        game.width = 19
        XCTAssertFalse(game.matchesQuickMatch(sizes: [9, 19], speeds: [.live, .correspondence]))
        game.height = 19
        XCTAssertTrue(game.matchesQuickMatch(sizes: [19], speeds: [.live]))
        XCTAssertTrue(game.matchesQuickMatch(sizes: [19], speeds: [.rapid]))
        XCTAssertFalse(game.matchesQuickMatch(sizes: [19], speeds: [.blitz, .correspondence]))
        XCTAssertNil(game.timeControl.codingData.speed)

        game.timeControl.codingData.speed = "rapid"
        XCTAssertTrue(game.matchesQuickMatch(sizes: [19], speeds: [.live]))
        game.rengo = true
        XCTAssertFalse(game.matchesQuickMatch(sizes: [19], speeds: [.live]))
        game.rengo = false
        game.timeControl = TimeControlSystem.None.timeControlObject
        XCTAssertTrue(game.matchesQuickMatch(sizes: [19], speeds: [.correspondence]))
        game.timeControl = TimeControlSystem.Unknown("future").timeControlObject
        XCTAssertFalse(game.matchesQuickMatch(sizes: [19], speeds: [.blitz, .rapid, .live, .correspondence]))
    }

    func testPreferredSettingSummaryKeepsTheNameAndShowsTheSizeExactlyOnce() {
        var setting = ChallengeDraft.defaultChallengeTemplate
        setting.game.width = 9
        setting.game.height = 9
        setting.game.name = "  Live 9×9 "
        let details = " · " + setting.game.rules.fullName + " · " + setting.game.timeControl.system.shortDescription
        XCTAssertEqual(setting.preferredSettingSummary, "Live 9×9" + details)
        setting.game.name = "9X9"
        XCTAssertEqual(setting.preferredSettingSummary, "9X9" + details)
        setting.game.name = "  "
        XCTAssertEqual(setting.preferredSettingSummary, "9×9" + details)
        setting.game.name = "Old 19×9"
        XCTAssertEqual(setting.preferredSettingSummary, "Old 19×9 · 9×9" + details)
        setting.game.height = 13
        XCTAssertEqual(setting.preferredSettingSummary, "Old 19×9 · 9×13" + details)
    }

    func testParsingChallengeTemplate() {
        let challengeTemplate = #"""
            {
              "initialized": false,
              "min_ranking": 10,
              "max_ranking": 33,
              "challenger_color": "white",
              "game": {
                "name": "Test",
                "rules": "ing",
                "ranked": true,
                "width": 19,
                "height": 19,
                "handicap": 0,
                "komi_auto": "automatic",
                "komi": 5.5,
                "disable_analysis": true,
                "initial_state": null,
                "private": false,
                "rengo": false,
                "time_control": "absolute",
                "time_control_parameters": {
                  "system": "absolute",
                  "speed": "correspondence",
                  "total_time": 2419200,
                  "pause_on_weekends": true,
                  "time_control": "absolute"
                },
                "pause_on_weekends": true
              },
              "rengo_auto_start": 0,
              "aga_ranked": false
            }
            """#
        
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let challenge = try! decoder.decode(OGSChallengeTemplate.self, from: challengeTemplate.data(using: .utf8)!)
        
        XCTAssertNil(challenge.challenger)
        XCTAssertNil(challenge.challenged)
        XCTAssertEqual(challenge.challengerColor, .white)
        XCTAssertEqual(challenge.game.rules, .ing)
        XCTAssertEqual(challenge.game.minRank, 10)
        XCTAssertEqual(challenge.game.maxRank, 33)
        XCTAssertEqual(challenge.game.timeControl.system, .Absolute(totalTime: 2419200))
        XCTAssertEqual(challenge.game.timeControl.pauseOnWeekends, true)
        
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let encodedChallenge = try! encoder.encode(challenge)
        
        let redecodedChallenge = try! decoder.decode(OGSChallengeTemplate.self, from: encodedChallenge)
        
        // Surround overrides komiAuto and komi when decoding, which is a different behavior than OGS, so no need to check these
//        redecodedChallenge.game.komi = challenge.game.komi
//        redecodedChallenge.game.komiAuto = challenge.game.komiAuto
        XCTAssertEqual(redecodedChallenge, challenge)
    }
    
    func testParsingChallengeTemplateRandomColor() {
        let challengeTemplate = #"""
            {
              "initialized": false,
              "min_ranking": 10,
              "max_ranking": 33,
              "challenger_color": "random",
              "game": {
                "name": "Test",
                "rules": "ing",
                "ranked": true,
                "width": 19,
                "height": 19,
                "handicap": 0,
                "komi_auto": "automatic",
                "komi": 5.5,
                "disable_analysis": true,
                "initial_state": null,
                "private": false,
                "rengo": false,
                "time_control": "absolute",
                "time_control_parameters": {
                  "system": "absolute",
                  "speed": "correspondence",
                  "total_time": 2419200,
                  "pause_on_weekends": true,
                  "time_control": "absolute"
                },
                "pause_on_weekends": true
              },
              "rengo_auto_start": 0,
              "aga_ranked": false
            }
            """#
        
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let challenge = try! decoder.decode(OGSChallengeTemplate.self, from: challengeTemplate.data(using: .utf8)!)
        
        XCTAssertEqual(challenge.challengerColor, nil)
        XCTAssertEqual(challenge.randomColor, true)
        
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let encodedChallenge = try! encoder.encode(challenge)
        
        let redecodedChallenge = try! JSONSerialization.jsonObject(with: encodedChallenge) as! [String: Any]
        XCTAssertEqual(redecodedChallenge["challenger_color"] as? String, "random")
    }

    func testTheSeekGraphsCreationTimeIsReadAsUTCAndNeverFailsAChallenge() throws {
        let sent = Date(timeIntervalSince1970: 1_710_989_889)
        XCTAssertEqual(OGSSeekgraphChallenge.createdDate(from: "2024-03-21T02:58:09"), sent)
        XCTAssertEqual(OGSSeekgraphChallenge.createdDate(from: "2024-03-21T02:58:09Z"), sent)
        XCTAssertEqual(OGSSeekgraphChallenge.createdDate(from: "2024-03-21T04:58:09+02:00"), sent)
        XCTAssertEqual(OGSSeekgraphChallenge.createdDate(from: "2024-03-21T02:58:09.250")?.timeIntervalSince1970,
                       1_710_989_889.25)
        XCTAssertNil(OGSSeekgraphChallenge.createdDate(from: "before 2023-05-26"))
        XCTAssertNil(OGSSeekgraphChallenge.createdDate(from: ""))

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        for created in [#""created": "yesterday","#, #""created": null,"#, #""created": 5,"#, ""] {
            let challenge = try decoder.decode(OGSSeekgraphChallenge.self, from: Data("""
                {\(created) "challenge_id": 7, "user_id": 2, "username": "player", "rank": 25.0,
                 "game_id": 1007, "name": "Created", "ranked": false, "handicap": 0, "komi": null,
                 "rules": "japanese", "width": 9, "height": 9, "challenger_color": "black",
                 "disable_analysis": false,
                 "time_control_parameters": {"per_move": 20, "pause_on_weekends": false,
                                             "speed": "live", "system": "simple", "time_control": "simple"}}
                """.utf8))
            XCTAssertEqual(challenge.id, 7, "A challenge with \(created.isEmpty ? "no created" : created) still decodes.")
            XCTAssertNil(challenge.createdAt)
        }
    }
}
