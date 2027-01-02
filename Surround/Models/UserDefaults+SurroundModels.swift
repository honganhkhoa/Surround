//
//  UserDefaults+SurroundModels.swift
//  Surround
//
//  Created by Anh Khoa Hong on 4/24/20.
//

import Foundation
import Combine
import SwiftUI

#if SURROUND_MAC_PUSH_TEST && MAIN_APP
let userDefaultsSuite = "com.honganhkhoa.Surround.Beta.LocalPushTest"

/// The signed Beta Debug fixture has its own account and preferences.
/// An ordinary Beta build never reads this configuration.
enum MacPushTest {
    /// Only the decision and a synthetic game ID or count go to the
    /// loopback runner. No notification content or device data.
    static func report(_ decision: String, number: Int? = nil) {
        let url = LocalPushTestServers.saved.environment.rootURL
            .appendingPathComponent("push-test")
            .appendingPathComponent(decision)
        let id = URLQueryItem(name: "kind", value: number.map { String($0) })
        var request = URLRequest(url: url.appending(queryItems: [id]))
        request.httpMethod = "POST"
        URLSession.shared.dataTask(with: request).resume()
    }

    static let fixture: [String: Any] = {
        guard Bundle.main.bundleIdentifier == "com.honganhkhoa.Surround.Beta",
              let fixture = Bundle.main.infoDictionary?["SurroundMacPushTest"] as? [String: Any],
              let expires = fixture["expires"] as? Double, Date().timeIntervalSince1970 < expires,
              SurroundService.isProductionEnvironment() == false else {
            fatalError("The Mac push test requires a current fixture and sandbox signing.")
        }
        return fixture
    }()

    static func preferences() -> UserDefaults {
        guard let defaults = UserDefaults(suiteName: userDefaultsSuite),
              let config = fixture["config"] as? Data,
              let account = try? JSONDecoder().decode(OGSUIConfig.self, from: config),
              let session = fixture["session"] as? String, !session.isEmpty,
              let csrf = account.csrfToken, !csrf.isEmpty, account.user.anonymous == false else {
            fatalError("The Mac push test needs its own signed-in fixture account.")
        }
        defaults.removePersistentDomain(forName: userDefaultsSuite)
        defaults[.ogsUIConfig] = account
        defaults[.ogsSessionId] = session
        defaults[.ogsCsrfCookie] = csrf
        defaults[.notificationEnabled] = true
        return defaults
    }
}
#elseif OGS_BETA
let userDefaultsSuite = "group.com.honganhkhoa.Surround.Beta"
#else
let userDefaultsSuite = "group.com.honganhkhoa.Surround"
#endif

enum SurroundWidgetContract {
    static let correspondenceGamesKind =
        "com.honganhkhoa.Surround.CorrespondenceWidget"
}

private func makeSurroundUserDefaults() -> UserDefaults {
    #if SURROUND_MAC_PUSH_TEST && MAIN_APP
    return MacPushTest.preferences()
    #else
    #if DEBUG && MAIN_APP
    if SurroundUITestContract.isEnabled {
        let suiteName = SurroundUITestContract.preferencesSuite
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            fatalError("Unable to create the isolated Surround UI-test preferences suite.")
        }
        defaults.removePersistentDomain(forName: suiteName)
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains(SurroundUITestContract.hidesRankLaunchArgument) {
            defaults.set(true, forKey: SettingKey<Bool>.hidesRank.name)
        }
        if let index = arguments.firstIndex(of: SurroundUITestContract.themeLaunchArgument),
           arguments.indices.contains(index + 1) {
            defaults.set(arguments[index + 1], forKey: SettingKey<String>.gameTheme.name)
        }
        if arguments.contains(SurroundUITestContract.themeGamesOnlyLaunchArgument) {
            defaults.set(false, forKey: SettingKey<Bool>.themeAppliesToWholeApp.name)
        }
        ThemeAccess.seedUITesting(defaults, arguments: arguments)
        if let index = arguments.firstIndex(of: SurroundUITestContract.homeDisplayModeLaunchArgument),
           arguments.indices.contains(index + 1) {
            defaults.set(arguments[index + 1], forKey: SettingKey<String>.homeViewDisplayMode.name)
        }
        ThemeNews.seedIfNeeded(
            defaults, inUseBefore: arguments.contains(SurroundUITestContract.newThemesLaunchArgument)
        )
        return defaults
    }
    #endif

    let defaults = UserDefaults(suiteName: userDefaultsSuite) ?? UserDefaults.standard
    #if MAIN_APP
    // Before anything else is written: what an install already in use has seen.
    ThemeNews.seedIfNeeded(defaults, inUseBefore: ThemeNews.wasInUse(defaults, suiteName: userDefaultsSuite))
    #endif
    return defaults
    #endif
}

let userDefaults = makeSurroundUserDefaults()

#if DEBUG
struct AppStoreScreenshotWidgetFixture: Codable {
    static let currentSchemaVersion = 2

    let schemaVersion: Int
    let validUntil: Date
    let userID: Int
    let localeIdentifier: String
    let overviewData: Data
    let expectedGameCount: Int
    let appStoreProofToken: String?
    let compatibilityProofToken: String?

    var isValid: Bool {
        schemaVersion == Self.currentSchemaVersion && validUntil > Date()
    }
}
#endif

// From https://www.swiftbysundell.com/articles/the-power-of-subscripts-in-swift/
struct SettingKey<Value> {
    var name: String
    var _defaultValue: Value?
    var encoded: Bool = false
    var defaultValue: Value {
        _defaultValue!
    }
    var mainName: String {
        if let lastPart = name.split(separator: ".").last {
            return String(lastPart)
        }
        return name
    }
    
    internal init(name: String, encoded: Bool = false, defaultValue: Value? = nil) {
        self.name = "com.honganhkhoa.Surround.\(name)"
        self.encoded = encoded
        self._defaultValue = defaultValue
    }
}

// Cannot make this conforms to `ObservableObject` when testing because if will not compile...,
// so we include two implementation here
//
// Related: https://stackoverflow.com/questions/56169303/redundant-conformance-to-protocol-in-unit-test-only
//
#if !TESTING
extension UserDefaults: @retroactive ObservableObject {
    subscript<T>(key: SettingKey<T>) -> T? where T: Codable {
        get {
            if !key.encoded {
                return value(forKey: key.name) as? T ?? key._defaultValue
            } else {
                if let result = data(forKey: key.name) {
                    return try? JSONDecoder().decode(T.self, from: result)
                } else {
                    return key._defaultValue
                }
            }
        }
        set {
            if newValue == nil {
                removeObject(forKey: key.name)
            } else {
                if !key.encoded {
                    setValue(newValue, forKey: key.name)
                } else {
                    if let json = try? JSONEncoder().encode(newValue) {
                        setValue(json, forKey: key.name)
                    }
                }
            }
            self.objectWillChange.send()
        }
    }
    
    func updateLatestOGSOverview(overviewData: Data) {
        self[.latestOGSOverview] = overviewData
        self[.latestOGSOverviewTime] = Date()
        self[.latestOGSOverviewOutdated] = false
    }
    
    func reset<T>(_ setting: SettingKey<T>) where T: Codable {
        if setting._defaultValue != nil {
            self[setting] = setting._defaultValue
        } else {
            self[setting] = nil
        }
    }
}
#else
extension UserDefaults {
    subscript<T>(key: SettingKey<T>) -> T? where T: Codable {
        get {
            if !key.encoded {
                return value(forKey: key.name) as? T ?? key._defaultValue
            } else {
                if let result = data(forKey: key.name) {
                    return try? JSONDecoder().decode(T.self, from: result)
                } else {
                    return key._defaultValue
                }
            }
        }
        set {
            if newValue == nil {
                removeObject(forKey: key.name)
            } else {
                if !key.encoded {
                    setValue(newValue, forKey: key.name)
                } else {
                    if let json = try? JSONEncoder().encode(newValue) {
                        setValue(json, forKey: key.name)
                    }
                }
            }
        }
    }
    
    func updateLatestOGSOverview(overviewData: Data) {
        self[.latestOGSOverview] = overviewData
        self[.latestOGSOverviewTime] = Date()
        self[.latestOGSOverviewOutdated] = false
    }
    
    func reset<T>(_ setting: SettingKey<T>) where T: Codable {
        if setting._defaultValue != nil {
            self[setting] = setting._defaultValue
        } else {
            self[setting] = nil
        }
    }
}
#endif

/// Shared with the app extensions. An account ID alone cannot distinguish
/// signing out and signing back in as the same player. Keep only this
/// non-secret generation in pending tasks, never a copy of the credentials.
struct OverviewAccount: Equatable {
    let playerID: Int
    private let generation: String?

    init?(_ preferences: UserDefaults) {
        guard let config = preferences[.ogsUIConfig],
              config.user.id > 0, config.user.anonymous != true,
              (preferences[.ogsCsrfCookie] ?? config.csrfToken) != nil,
              preferences[.ogsSessionId] != nil else { return nil }
        playerID = config.user.id
        generation = preferences[.overviewLogin]
    }

    func cachedOverview(in preferences: UserDefaults, allowStale: Bool) -> [String: Any]? {
        guard OverviewAccount(preferences) == self else { return nil }
        if !allowStale {
            guard preferences[.latestOGSOverviewOutdated] != true,
                  let updated = preferences[.latestOGSOverviewTime],
                  Date().timeIntervalSince(updated) < 60 else { return nil }
        }
        guard let data = preferences[.latestOGSOverview] else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

extension UserDefaults {
    /// Whether an overview, which doesn't say whose it is, lists the signed-in
    /// account's games and challenges; nil if it lists none, and false for any
    /// while nobody is signed in.
    ///
    /// The account is one of the two in each game but a Rengo game, and in
    /// each challenge to a player. OGS also lists Rengo games that the account
    /// was dropped from. Beside its own they tell nothing; alone they count as
    /// another's.
    func isAccountsOverview(_ overview: [String: Any]) -> Bool? {
        guard let accountID = self[.ogsUIConfig]?.user.id else { return false }
        func ids(_ users: [Any?]) -> [Int] { users.compactMap { ($0 as? [String: Any])?["id"] as? Int } }
        func entries(_ name: String) -> [[String: Any]] { overview[name] as? [[String: Any]] ?? [] }
        let games = entries("active_games").map { entry in
            let game = entry["json"] as? [String: Any]
            let teams = (game?["rengo_teams"] as? [String: Any] ?? [:]).values.flatMap { $0 as? [Any] ?? [] }
            return (players: ids([entry["black"], entry["white"]]) + ids(teams), isRengo: game?["rengo"] as? Bool == true)
        }
        let challenges = entries("challenges").map { entry in
            (players: ids([entry["challenger"], entry["challenged"]]), isRengo: false)
        }
        let all = games + challenges
        if all.isEmpty { return nil }
        let isAnothers = all.contains { !$0.isRengo && $0.players.count == 2 && !$0.players.contains(accountID) }
        return !isAnothers && all.contains { $0.players.contains(accountID) }
    }

    /// Saves a game that a notification is about, from OGS's answer about it:
    /// for the board that the notification shows, and for the app, which
    /// opens a finished game from here (`OGSService.gameAtHand(gameID:)`), as
    /// no overview lists it any more.
    func saveNotifiedGame(_ gameID: Int, from detail: [String: Any]) {
        guard var game = detail["gamedata"] as? [String: Any] else { return }
        // OGS tells this beside the game.
        if let annulled = detail["annulled"] as? Bool { game["annulled"] = annulled }
        guard let data = try? JSONSerialization.data(withJSONObject: game) else { return }
        var games = self[.cachedOGSGames] ?? [:]
        games[gameID] = data
        self[.cachedOGSGames] = games
    }
}

extension SettingKey {
    static var overviewLogin: SettingKey<String> {
        .init(name: "overviewLogin")
    }

#if DEBUG
    static var appStoreScreenshotWidgetFixture: SettingKey<AppStoreScreenshotWidgetFixture> {
        return .init(name: "appStoreScreenshotWidgetFixture", encoded: true)
    }
#endif

    static var ogsUIConfig: SettingKey<OGSUIConfig> {
        return .init(name: "ogsUIConfig", encoded: true)
    }
    
    static var ogsSessionId: SettingKey<String> {
        return .init(name: "ogsSessionId")
    }
    
    static var ogsCsrfCookie: SettingKey<String> {
        return .init(name: "ogsCsrfCookie")
    }
    
    static var latestOGSOverview: SettingKey<Data> {
        return .init(name: "latestOGSOverview")
    }
    
    static var latestOGSOverviewTime: SettingKey<Date> {
        return .init(name: "latestOGSOverviewTime")
    }
    
    static var latestOGSOverviewOutdated: SettingKey<Bool> {
        return .init(name: "latestOGSOverviewOutdated", defaultValue: false)
    }
    
#if MAIN_APP || TESTING
    static var homeViewDisplayMode: SettingKey<String> {
        return .init(name: "homeViewDisplayMode")
    }

    /// The theme (`SurroundTheme`) games wear, and every other screen that
    /// supports themes too while `themeAppliesToWholeApp` is on.
    static var gameTheme: SettingKey<String> {
        return .init(name: "gameTheme", defaultValue: "standard")
    }

    /// Whole app (on) or Games only (off).
    static var themeAppliesToWholeApp: SettingKey<Bool> {
        return .init(name: "themeAppliesToWholeApp", defaultValue: true)
    }

    /// Where the iPad sidebar sits beside content (landscape), whether the
    /// person folded it into the top tab bar.
    static var iPadSidebarHidden: SettingKey<Bool> {
        return .init(name: "iPadSidebarHidden", defaultValue: false)
    }
#endif
    
    static var hapticsFeedback: SettingKey<Bool> {
        return .init(name: "hapticsFeedback", defaultValue: true)
    }
    
    static var showsBoardCoordinates: SettingKey<Bool> {
        return .init(name: "showsBoardCoordinates", defaultValue: false)
    }

    /// The last chat-panel choice made in a regular Game Detail layout.
    static var regularGameChatVisible: SettingKey<Bool> {
        #if targetEnvironment(macCatalyst)
        return .init(name: "regularGameChatVisible", defaultValue: true)
        #else
        return .init(name: "regularGameChatVisible", defaultValue: false)
        #endif
    }
    
    static var hasUsedAddToConditionalMoves: SettingKey<Bool> {
        return .init(
            name: "hasUsedAddToConditionalMoves",
            defaultValue: false
        )
    }
    
    static var autoSubmitForLiveGames: SettingKey<Bool> {
        return .init(name: "autoSubmitForLiveGames", defaultValue: false)
    }
    
    static var autoSubmitForCorrespondenceGames: SettingKey<Bool> {
        return .init(name: "autoSubmitForCorrespondenceGames", defaultValue: false)
    }
    
    static var voiceCountdown: SettingKey<Bool> {
        return .init(name: "voiceCountdown", defaultValue: false)
    }
    
    static var soundOnStonePlacement: SettingKey<Bool> {
        return .init(name: "soundOnStonePlacement", defaultValue: false)
    }
    
    static var notificationEnabled: SettingKey<Bool> {
        return .init(name: "notification.enabled", defaultValue: false)
    }
    
    static var notificationOnUserTurn: SettingKey<Bool> {
        return .init(name: "notification.onUserTurn", defaultValue: true)
    }
    
    static var notificationOnNewGame: SettingKey<Bool> {
        return .init(name: "notification.onNewGame", defaultValue: true)
    }
    
    static var notiticationOnGameEnd: SettingKey<Bool> {
        return .init(name: "notification.onGameEnd", defaultValue: true)
    }
    
    static var notificationOnTimeRunningOut: SettingKey<Bool> {
        return .init(name: "notification.onTimeRunningOut", defaultValue: true)
    }
    
    static var notificationOnChallengeReceived: SettingKey<Bool> {
        return .init(name: "notification.onChallengeReceived", defaultValue: true)
    }
    
    static var hidesRank: SettingKey<Bool> {
        return .init(name: "hidesRank", defaultValue: false)
    }

    static var profileShowsRatings: SettingKey<Bool> {
        return .init(name: "profileShowsRatings", defaultValue: false)
    }
    
    static var pushPreferencePending: SettingKey<Bool> {
        .init(name: "pushPreferencePending", defaultValue: false)
    }

    static var sgsAccessToken: SettingKey<String> {
        return .init(name: "sgsAccessToken")
    }
    
    /// The environment originally used to create this registration.
    static var sgsProductionPush: SettingKey<Bool> {
        .init(name: "sgsProductionPush")
    }

    static var cachedOGSGames: SettingKey<[Int: Data]> {
        return .init(name: "cachedOGSGames", encoded: true, defaultValue: [Int: Data]())
    }
    
    static var lastSeenChatIdByOGSGameId: SettingKey<[Int: String]> {
        return .init(name: "lastSeenChatIdByOGSGameId", encoded: true, defaultValue: [Int: String]())
    }
    
    static var lastAutomatchEntry: SettingKey<OGSAutomatchEntry> {
        return .init(name: "lastAutomatchEntry", encoded: true)
    }

    static var lastQuickMatchDraft: SettingKey<OGSQuickMatchDraft> {
        return .init(name: "lastQuickMatchDraft", encoded: true)
    }
    
    static var lastSeenPrivateMessageByOGSUserId: SettingKey<[Int: Double]> {
        return .init(name: "lastSeenPrivateMessageByOGSUserId", encoded: true, defaultValue: [Int: Double]())
    }

    static var lastSeenPrivateMessageByOGSAccountAndPeerID: SettingKey<[Int: [Int: Double]]> {
        return .init(name: "lastSeenPrivateMessageByOGSAccountAndPeerID", encoded: true, defaultValue: [Int: [Int: Double]]())
    }

    static var recentPrivateMessagePeerIDsByOGSAccountID: SettingKey<[Int: [Int]]> {
        return .init(name: "recentPrivateMessagePeerIDsByOGSAccountID", encoded: true, defaultValue: [Int: [Int]]())
    }

    static var latestPrivateMessageTimestampByOGSAccountAndPeerID: SettingKey<[Int: [Int: Double]]> {
        return .init(name: "latestPrivateMessageTimestampByOGSAccountAndPeerID", encoded: true, defaultValue: [Int: [Int: Double]]())
    }

    /// Each account's last `me/blocks`, so a launch hides what a blocked
    /// player wrote before the list has been read again.
    static var blockedPlayersByOGSAccountID: SettingKey<[Int: [OGSBlockedPlayer]]> {
        return .init(name: "blockedPlayersByOGSAccountID", encoded: true, defaultValue: [Int: [OGSBlockedPlayer]]())
    }
    
    static var supporterProductId: SettingKey<String> {
        return .init(name: "supporterProductId")
    }
    
    static var lastSentReceiptData: SettingKey<String> {
        return .init(name: "lastSentReceiptData")
    }
    
    static var supporterProductExpiryDate: SettingKey<Date> {
        return .init(name: "supporterProductExpiryDate")
    }
    
    static var ogsRemoteStorageLastSync: SettingKey<Date> {
        return .init(name: "ogsRemoteStorageLastSync", defaultValue: Date(timeIntervalSince1970: 946684800)) // 2000/01/01 00:00 GMT
    }
    
    // Reminder: When adding a key, check if it needs to be reset on logout.
}

/// Observe this key in every window using the same suite and default
/// as Setting. A view reading Setting directly only updates on its next draw.
extension AppStorage where Value == Bool {
    init(_ key: SettingKey<Bool>) {
        self.init(wrappedValue: key.defaultValue, key.name, store: userDefaults)
    }
}

@propertyWrapper
struct OptionalSetting<Value> where Value: Codable {
    var settingKey: SettingKey<Value>
    
    init(_ key: SettingKey<Value>) {
        self.settingKey = key
    }
    
    var wrappedValue: Value? {
        get {
            return userDefaults[settingKey]
        }
        set {
            userDefaults[settingKey] = newValue
        }
    }
}

@propertyWrapper
struct Setting<Value> where Value: Codable {
    var settingKey: SettingKey<Value>
    
    init(_ key: SettingKey<Value>) {
        self.settingKey = key
    }
    
    var wrappedValue: Value {
        get {
            return userDefaults[settingKey]!
        }
        set {
            userDefaults[settingKey] = newValue
        }
    }
    
    var binding: Binding<Value> {
        return Binding<Value>(
            get: {
                return self.wrappedValue
            },
            set: { newValue in
                userDefaults[settingKey] = newValue
            }
        )
    }
}
