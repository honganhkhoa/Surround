//
//  NotificationService.swift
//  Surround
//
//  Created by Anh Khoa Hong on 10/19/20.
//

import Foundation
import Combine
import UIKit
import DictionaryCoding
import Alamofire
import UserNotifications

/// WidgetKit can ask one provider for another timeline before the first
/// finishes. Share the overview and its notification checks for one login.
/// Nil completes every displaced caller without handing it another login's games.
@MainActor
final class WidgetTimelineRequests<Entry> {
    private final class Request {
        let account: OverviewAccount
        var receivers: [(Entry?) -> Void]
        var subscription: AnyCancellable?

        init(account: OverviewAccount, receive: @escaping (Entry?) -> Void) {
            self.account = account
            receivers = [receive]
        }

        func finish(_ value: Entry?) {
            subscription = nil
            let waiting = receivers
            receivers.removeAll()
            for receive in waiting { receive(value) }
        }
    }

    private var active: Request?
    nonisolated init() {}

    func request(for account: OverviewAccount?, receive: @escaping (Entry?) -> Void,
                 start: (OverviewAccount, @escaping (Entry) -> Void) -> AnyCancellable?) {
        if let active, active.account == account {
            active.receivers.append(receive)
            return
        }
        let previous = active
        let next = account.map { Request(account: $0, receive: receive) }
        active = next
        previous?.finish(nil)
        guard let next else { receive(nil); return }
        // A receiver can ask again synchronously. A cache hit or a
        // publisher that already has a result can finish synchronously too.
        guard active === next else { return }
        let subscription = start(next.account) { [weak self, weak next] value in
            guard let self, let next, self.active === next else { return }
            self.active = nil
            next.finish(value)
        }
        if active === next { next.subscription = subscription }
    }
}

/// The overview and every asynchronous game check belong to the login
/// that started this timeline. A newer login can have the same player ID.
struct SurroundNotificationService {
    let account: OverviewAccount
    let preferences: UserDefaults

    private var userId: Int { account.playerID }
    private var isCurrent: Bool { OverviewAccount(preferences) == account }

    static func activeOGSGamesById(from data: [String: Any]) -> [Int: Game] {
        var result = [Int: Game]()
        if let activeGamesData = data["active_games"] as? [[String: Any]] {
            let decoder = DictionaryDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            for gameData in activeGamesData {
                if let jsonData = gameData["json"] as? [String: Any] {
                    if let ogsGame = try? decoder.decode(OGSGame.self, from: jsonData) {
                        let game = Game(ogsGame: ogsGame)
                        if let id = game.ogsID { result[id] = game }
                    }
                }
            }
        }
        return result
    }

    private func scheduleNotification(title: String, message: String, game: Game, setting: SettingKey<Bool>) {
        guard isCurrent, preferences[.notificationEnabled] == true, preferences[setting] == true,
              let gameID = game.ogsID, gameID > 0 else {
            return
        }

        UNUserNotificationCenter.current().getDeliveredNotifications(completionHandler: { notifications in
            var toBeRemovedNotificationIdentifiers = [String]()
            for notification in notifications {
                let userInfo = notification.request.content.userInfo
                if let ogsGameId = userInfo["ogsGameId"] as? Int, let notificationCategory = userInfo["notificationCategory"] as? String {
                    if ogsGameId == gameID && notificationCategory == setting.mainName {
                        toBeRemovedNotificationIdentifiers.append(notification.request.identifier)
                    }
                }
            }
            if !toBeRemovedNotificationIdentifiers.isEmpty, self.isCurrent {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: toBeRemovedNotificationIdentifiers)
            }
        })

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = message
        content.categoryIdentifier = "GAME"
        content.sound = .default
        content.userInfo = [
            "rootView": RootView.home.rawValue,
            "ogsGameId": gameID,
            "notificationCategory": setting.mainName
        ]

        let uuidString = UUID().uuidString
        let request = UNNotificationRequest(
            identifier: uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { (error) in
           if let error = error {
              print(error)
           }
        }
    }

    private func scheduleNewMoveNotificationIfNecessary(oldGame: Game, newGame: Game) {
        let opponentName = newGame.stoneColor(ofPlayerWithId: userId) == .black ? newGame.whiteName : newGame.blackName
        if oldGame.clock?.currentPlayerId != newGame.clock?.currentPlayerId
            && newGame.clock?.currentPlayerId == userId {
            scheduleNotification(
                title: String(localized: "Your turn", comment: "Notification title"),
                message: String(localized: "It is your turn in the game with \(opponentName).", comment: "Notification body"),
                game: newGame,
                setting: .notificationOnUserTurn
            )
        }
    }

    private func scheduleTimeRunningOutNotificationIfNecessary(oldGame: Game, newGame: Game) {
        if let lastCheck = preferences[.latestOGSOverviewTime] {
            if oldGame.clock?.currentPlayerId == userId
                && newGame.clock?.currentPlayerId == userId
                && !(newGame.pauseControl?.isPaused() ?? false) {
                let thinkingTime = newGame.stoneColor(ofPlayerWithId: userId) == .black ? newGame.clock?.blackTime : newGame.clock?.whiteTime
                if let timeLeft = thinkingTime?.timeLeft {
                    let lastTimeLeft = timeLeft + Date().timeIntervalSince(lastCheck)
                    let twelveHours = Double(12 * 3600)
                    let threeHours = Double(3 * 3600)
                    let opponentName = newGame.stoneColor(ofPlayerWithId: userId) == .black ? newGame.whiteName : newGame.blackName
                    if lastTimeLeft > twelveHours && timeLeft <= twelveHours {
                        scheduleNotification(
                            title: String(localized: "Time running out", comment: "Notification title"),
                            message: String(localized: "You have \(12) hours to make your move in the game with \(opponentName).", comment: "Notification body"),
                            game: newGame,
                            setting: .notificationOnTimeRunningOut
                        )
                    } else if lastTimeLeft > threeHours && timeLeft <= threeHours {
                        scheduleNotification(
                            title: String(localized: "Time running out", comment: "Notification title"),
                            message: String(localized: "You have \(3) hours to make your move in the game with \(opponentName).", comment: "Notification body"),
                            game: newGame,
                            setting: .notificationOnTimeRunningOut
                        )
                    }
                }
            }
        }
    }

    private func scheduleGameEndNotificationIfNecessary(oldGame: Game, newGame: Game) {
        if newGame.gameData?.outcome != nil, oldGame.gameData?.outcome == nil {
            let opponentName = newGame.stoneColor(ofPlayerWithId: userId) == .black ? newGame.whiteName : newGame.blackName
            scheduleNotification(
                title: String(localized: "Game ended", comment: "Notification title"),
                message: String(localized: "Your game with \(opponentName) has ended.", comment: "Notification body"),
                game: newGame,
                setting: .notiticationOnGameEnd
            )
        }
    }

    private func scheduleNewGameNotificationIfNecessary(newGame: Game) {
        let opponentName = newGame.stoneColor(ofPlayerWithId: userId) == .black ? newGame.whiteName : newGame.blackName
        scheduleNotification(
            title: String(localized: "Game started", comment: "Notification title. Also the Activity bar's first line when a live game that started elsewhere leads, and an Activity row's result once its game starts"),
            message: String(localized: "Your game with \(opponentName) has started.", comment: "Notification body"),
            game: newGame,
            setting: .notificationOnNewGame
        )
    }

    private func checkGameEnd(_ oldGame: Game, completion: @escaping () -> Void) {
        guard let id = oldGame.ogsID, isCurrent else { completion(); return }
        AF.request("\(OGSService.ogsRoot)/api/v1/games/\(id)").validate().responseJSON { response in
            defer { completion() }
            guard self.isCurrent, let data = response.value as? [String: Any],
                  let gameData = data["gamedata"] as? [String: Any] else { return }
            let decoder = DictionaryDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let game = try? decoder.decode(OGSGame.self, from: gameData), game.gameId == id else { return }
            let newGame = Game(ogsGame: game)
            if newGame.gameData?.outcome != nil, oldGame.gameData?.outcome == nil, self.isCurrent {
                self.preferences.saveNotifiedGame(id, from: data)
            }
            self.scheduleGameEndNotificationIfNecessary(oldGame: oldGame, newGame: newGame)
        }
    }

    func scheduleNotificationsIfNecessary(withOldOverviewData oldData: Data, newOverviewData newData: Data,
                                          completion: @escaping () -> Void) {
        guard isCurrent, preferences[.notificationEnabled] == true,
              let old = try? JSONSerialization.jsonObject(with: oldData) as? [String: Any],
              let new = try? JSONSerialization.jsonObject(with: newData) as? [String: Any] else {
            completion()
            return
        }
        compareGames(previous: Self.activeOGSGamesById(from: old), current: Self.activeOGSGamesById(from: new),
                     checkEnd: checkGameEnd, completion: completion)
    }

    func compareGames(previous: [Int: Game], current: [Int: Game],
                      checkEnd: (Game, @escaping () -> Void) -> Void, completion: @escaping () -> Void) {
        let checks = DispatchGroup()
        for (id, oldGame) in previous {
            if let game = current[id] {
                scheduleNewMoveNotificationIfNecessary(oldGame: oldGame, newGame: game)
                scheduleTimeRunningOutNotificationIfNecessary(oldGame: oldGame, newGame: game)
                scheduleGameEndNotificationIfNecessary(oldGame: oldGame, newGame: game)
            } else {
                checks.enter()
                checkEnd(oldGame) { checks.leave() }
            }
        }
        for (id, game) in current where previous[id] == nil {
            scheduleNewGameNotificationIfNecessary(newGame: game)
        }
        // A check can finish synchronously on logout. Only start listening
        // after all games have joined this particular timeline's group.
        checks.notify(queue: .main, execute: completion)
    }
}
