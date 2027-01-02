//
//  OGSService.swift
//  Surround
//
//  Created by Anh Khoa Hong on 4/24/20.
//

import Foundation
import Combine
import Alamofire
import CoreFoundation
import DictionaryCoding
import WebKit
import WidgetKit

struct FinishedGamePreviewRateLimitError: Error {
    let retryNotBefore: Date
}

/// Shared by a service's history views. The fallback is a client retry policy,
/// not an estimate of the server's request quota.
final class FinishedGamePreviewCooldown {
    private let lock = NSRecursiveLock()
    private let now: () -> Date
    private let fallbackInterval: TimeInterval
    private var deadline: Date?
    private let subject = CurrentValueSubject<Date?, Never>(nil)

    init(now: @escaping () -> Date = Date.init, fallbackInterval: TimeInterval = 60) {
        self.now = now
        self.fallbackInterval = fallbackInterval.isFinite && fallbackInterval > 0 ? fallbackInterval : 60
    }

    var changes: AnyPublisher<Date?, Never> {
        subject.removeDuplicates().eraseToAnyPublisher()
    }

    var retryNotBefore: Date? { refresh() }

    var remainingInterval: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        let currentTime = now()
        return refresh(at: currentTime).map { max(0, $0.timeIntervalSince(currentTime)) }
    }

    @discardableResult
    func refresh() -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return refresh(at: now())
    }

    @discardableResult
    func record(retryAfter: String?) -> Date {
        lock.lock()
        defer { lock.unlock() }
        let currentTime = now()
        let candidate = Self.headerDeadline(retryAfter, now: currentTime)
            ?? currentTime.addingTimeInterval(fallbackInterval)
        return record(candidate, now: currentTime)
    }

    /// Typed request errors already contain a parsed deadline. Keep its bounds
    /// when another view or an injected publisher delivers the same response.
    @discardableResult
    func record(retryNotBefore candidate: Date) -> Date {
        lock.lock()
        defer { lock.unlock() }
        let currentTime = now()
        let safeCandidate = candidate.timeIntervalSinceReferenceDate.isFinite
            ? max(candidate, currentTime) : currentTime.addingTimeInterval(fallbackInterval)
        return record(safeCandidate, now: currentTime)
    }

    private func refresh(at currentTime: Date) -> Date? {
        if let deadline, deadline <= currentTime {
            self.deadline = nil
            subject.send(nil)
        }
        return deadline
    }

    private func record(_ candidate: Date, now currentTime: Date) -> Date {
        let next = max(deadline ?? currentTime, candidate)
        if deadline != next {
            deadline = next
            subject.send(next)
        }
        return next
    }

    private static func headerDeadline(_ header: String?, now currentTime: Date) -> Date? {
        guard let header = header?.trimmingCharacters(in: .whitespacesAndNewlines), !header.isEmpty else {
            return nil
        }
        // A zero or elapsed bound provides no useful pause after a 429. Apply
        // the same client fallback as an absent header rather than draining
        // pending visible rows into another immediate burst.
        if header.utf8.allSatisfy({ (48...57).contains($0) }),
           let seconds = TimeInterval(header), seconds.isFinite, seconds > 0 {
            let candidate = currentTime.addingTimeInterval(seconds)
            return candidate.timeIntervalSinceReferenceDate.isFinite ? candidate : nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.isLenient = false
        formatter.twoDigitStartDate = formatter.calendar.date(byAdding: .year, value: -50, to: currentTime)
        for format in ["EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'",
                       "EEEE',' dd-MMM-yy HH':'mm':'ss 'GMT'",
                       "EEE MMM d HH':'mm':'ss yyyy"] {
            formatter.dateFormat = format
            if let candidate = formatter.date(from: header), candidate > currentTime { return candidate }
        }
        return nil
    }
}

enum OGSServiceError: Error {
    case invalidJSON
    case notLoggedIn
    case loginError(error: String)
    case staleAuthenticationContext
    case variationSharingUnavailable
    case invalidVariation
    case challengeActionUnavailable
    case conditionalMovesUpdateUnavailable
    case conditionalMovesUpdateTimedOut
    case conditionalMovesUpdateInterrupted
}

/// A move whose answer never came: the connection dropped, or the wait timed
/// out, after it was sent. OGS may have taken it, and even echoed it.
struct OGSMoveUnansweredError: Error {}

/// The server rejected a PM or it failed locally before a WebSocket frame was sent.
/// Connection failures and missing acknowledgements remain delivery-uncertain.
enum OGSPrivateMessageSendError: Error {
    case notSent
}

enum PrivateMessageSendFailure: Equatable {
    case notSent
    case deliveryUnconfirmed

    static func classify(_ error: Error) -> Self {
        if error is OGSPrivateMessageSendError {
            return .notSent
        }
        if let serviceError = error as? OGSServiceError,
           case .notLoggedIn = serviceError {
            return .notSent
        }
        return .deliveryUnconfirmed
    }
}

/// The decoded and sanitized pieces of `/api/v1/games/{id}` needed to turn a
/// lightweight history-list model into a complete, offline-reusable game.
struct FinishedGameDetail {
    let ogsGame: OGSGame
    let rawData: [String: Any]
}

/// A profile retains wire entries for its complete active list, but replays
/// boards only as rows appear. The preview and full list share resolved models.
final class ProfileActiveGames: ObservableObject {
    let playerID: Int
    @Published private(set) var entries: [OGSProfileActiveGame]
    private(set) var resolvedGames: [Int: Game] = [:]
    private weak var service: OGSService?

    fileprivate init(playerID: Int, entries: [OGSProfileActiveGame], service: OGSService) {
        self.playerID = playerID
        self.service = service
        var seenIDs = Set<Int>()
        self.entries = entries.filter {
            $0.id > 0 && $0.gameData.gameId == $0.id && seenIDs.insert($0.id).inserted
        }
        refreshMembership()
    }

    func game(for entry: OGSProfileActiveGame) -> Game {
        let game = service?.knownProfileGame(gameID: entry.id)
            ?? resolvedGames[entry.id]
            ?? Game(ogsGame: entry.gameData)
        // A summary can precede its detail response. Never replace an existing
        // live snapshot or undo a finished phase received before full detail.
        if game.gameData == nil, game.gamePhase != .finished {
            game.gameData = entry.gameData
        }
        if let service, game.ogs !== service {
            game.ogs = service
        }
        resolvedGames[entry.id] = game
        return game
    }

    /// The window's account changes, also to none. Only the games known to be
    /// public stay, without their chat lines.
    func keepPublicGames() {
        entries.removeAll { $0.gameData.private != false }
        let ids = Set(entries.map(\.id))
        resolvedGames = resolvedGames.filter { ids.contains($0.key) }
        resolvedGames.values.forEach { $0.removeChatOfEarlierAccount() }
    }

    /// Returning from a game can reveal a finished game or changed Rengo team.
    /// Unseen rows remain cheap: only their decoded membership fields are read.
    func refreshMembership() {
        let currentEntries = entries.filter { entry in
            let data = entry.gameData
            guard data.phase != .finished else { return false }
            if let known = service?.knownProfileGame(gameID: entry.id) ?? resolvedGames[entry.id] {
                guard known.gamePhase != .finished else { return false }
                if known.gameData != nil {
                    return known.stoneColor(ofPlayerWithId: playerID) != nil
                }
            }
            if data.rengo == true {
                return data.rengoTeams?.black.contains(where: { $0.id == playerID }) == true
                    || data.rengoTeams?.white.contains(where: { $0.id == playerID }) == true
            }
            return data.players.black.id == playerID || data.players.white.id == playerID
        }
        let currentIDs = Set(currentEntries.map(\.id))
        resolvedGames = resolvedGames.filter { currentIDs.contains($0.key) }
        if currentEntries.map(\.id) != entries.map(\.id) {
            entries = currentEntries
        }
    }
}

/// The HTTP and WebSocket endpoints that make up one OGS environment.
///
/// Pass the same value to every dependency owned by an `OGSService`. Keeping
/// the destination explicit prevents tests and non-production clients from
/// silently falling back to the production server. If `websocketURL` is not
/// supplied, it is derived from `rootURL` by mapping HTTP to WS and HTTPS to
/// WSS.
struct OGSEnvironment: Equatable {
    /// The origin used for REST requests and anonymous UI configuration.
    let rootURL: URL

    /// The endpoint used for the live OGS socket protocol.
    let websocketURL: URL

    /// The shipping OGS service.
    static let production = OGSEnvironment(rootURL: URL(string: "https://online-go.com")!)

    /// The isolated OGS beta service used by opt-in beta builds and integration tests.
    static let beta = OGSEnvironment(rootURL: URL(string: "https://beta.online-go.com")!)

    /// The environment selected by the active app build configuration.
    #if (DEBUG && targetEnvironment(simulator) && !OGS_BETA) || (SURROUND_MAC_PUSH_TEST && MAIN_APP)
    static let current = LocalPushTestServers.saved.environment
    #elseif OGS_BETA
    static let current = beta
    #else
    static let current = production
    #endif

    /// Whether the Surround companion service (device registration, cached
    /// overviews, pushes) serves this environment's accounts: OGS itself, and
    /// the stand-in that the push notification test runs beside its own
    /// companion server.
    var hasCompanionService: Bool {
        #if (DEBUG && targetEnvironment(simulator) && !OGS_BETA) || (SURROUND_MAC_PUSH_TEST && MAIN_APP)
        return LocalPushTestServers.saved.hasCompanionService(for: self)
        #else
        return self == .production
        #endif
    }

    /// Creates an endpoint pair without validating that either URL is trusted.
    /// Callers are responsible for supplying credential-free, expected origins.
    init(rootURL: URL, websocketURL: URL? = nil) {
        self.rootURL = rootURL
        if let websocketURL {
            self.websocketURL = websocketURL
        } else {
            var components = URLComponents(url: rootURL, resolvingAgainstBaseURL: false)!
            components.scheme = rootURL.scheme == "http" ? "ws" : "wss"
            self.websocketURL = components.url!
        }
    }
}

#if (DEBUG && targetEnvironment(simulator) && !OGS_BETA) || (SURROUND_MAC_PUSH_TEST && MAIN_APP)
/// The servers on this Mac that stand in for OGS and the companion service
/// during a push test. The simulator shares them with its notification
/// extension. A dedicated Mac test build reads them from its signed fixture,
/// including when a notification launches a new process.
enum LocalPushTestServers: Equatable {
    /// No address is saved: the real services, as in every other build.
    case unused
    /// One address is missing or not on this Mac. The app then uses the real
    /// OGS without any companion service, so that no account is registered
    /// with a server that belongs to the other OGS.
    case incomplete
    case running(ogs: URL, companion: URL)

    static let ogsKey = "com.honganhkhoa.Surround.pushTest.ogs"
    static let companionKey = "com.honganhkhoa.Surround.pushTest.companion"

    #if SURROUND_MAC_PUSH_TEST && MAIN_APP
    #if !DEBUG || !OGS_BETA || !targetEnvironment(macCatalyst)
    #error("SURROUND_MAC_PUSH_TEST requires a Mac Catalyst Beta Debug app.")
    #endif
    static let saved: LocalPushTestServers = {
        let servers = LocalPushTestServers(ogs: MacPushTest.fixture["ogs"] as? String,
                                           companion: MacPushTest.fixture["companion"] as? String)
        guard case let .running(ogs, companion) = servers, ogs != companion else {
            fatalError("The Mac push test requires two distinct loopback servers.")
        }
        return servers
    }()
    #else
    static let saved = LocalPushTestServers(
        ogs: userDefaults.string(forKey: ogsKey),
        companion: userDefaults.string(forKey: companionKey)
    )
    #endif

    init(ogs: String?, companion: String?) {
        if ogs == nil, companion == nil {
            self = .unused
        } else if let ogs = Self.address(ogs), let companion = Self.address(companion) {
            self = .running(ogs: ogs, companion: companion)
        } else {
            self = .incomplete
        }
    }

    var environment: OGSEnvironment {
        if case .running(let ogs, _) = self { return OGSEnvironment(rootURL: ogs) }
        return .production
    }

    var companion: URL? {
        if case .running(_, let companion) = self { return companion }
        return nil
    }

    func hasCompanionService(for environment: OGSEnvironment) -> Bool {
        switch self {
        case .unused: return environment == .production
        case .incomplete: return false
        case .running: return environment == self.environment
        }
    }

    /// `http://127.0.0.1:<port>` and nothing else: a saved session must not
    /// be sent anywhere but this Mac.
    static func address(_ string: String?) -> URL? {
        guard let string, let components = URLComponents(string: string),
              components.scheme == "http", components.host == "127.0.0.1",
              let port = components.port, (1...65535).contains(port),
              components.string == "http://127.0.0.1:\(port)" else { return nil }
        return components.url
    }
}
#endif

/// Supplies the Alamofire session and cookie jar used by an `OGSService`.
///
/// Login cookies are part of a player's identity, so the session and
/// `cookieStorage` must come from the same URL session configuration. A
/// multi-player test should inject a different client for every player.
protocol OGSHTTPClient: AnyObject {
    /// The session through which all OGS REST requests are sent.
    var session: Session { get }

    /// The session's cookie jar, used to inspect and clear OGS login cookies.
    var cookieStorage: HTTPCookieStorage? { get }
}

/// The production `OGSHTTPClient` implementation backed by Alamofire.
///
/// Use `shared` for the app's historical global session. Tests and secondary
/// OGS accounts should use a new `isolated()` instance instead.
final class AlamofireOGSHTTPClient: OGSHTTPClient {
    let session: Session
    let cookieStorage: HTTPCookieStorage?

    #if SURROUND_MAC_PUSH_TEST && MAIN_APP
    static let shared = isolated()
    #else
    /// Preserves the app's existing shared-session and persistent-cookie behavior.
    static let shared = AlamofireOGSHTTPClient(
        session: .default,
        cookieStorage: Session.default.sessionConfiguration.httpCookieStorage
    )
    #endif

    init(session: Session, cookieStorage: HTTPCookieStorage?) {
        self.session = session
        self.cookieStorage = cookieStorage
    }

    /// Creates an ephemeral client with its own cookie jar.
    ///
    /// The returned client does not share authentication state with `shared`
    /// or with other isolated clients. Create one instance per simulated
    /// player and retain it for that player's complete session. This isolates
    /// only HTTP state; preferences, remote settings, and sockets must also be
    /// scoped separately.
    static func isolated() -> AlamofireOGSHTTPClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = true
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        return AlamofireOGSHTTPClient(
            session: Session(configuration: configuration),
            cookieStorage: configuration.httpCookieStorage
        )
    }
}

#if DEBUG
/// Rejects every request made by a deterministic preview or UI-test service
/// before it can reach the network.
final class OGSOfflineRejectingURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        client?.urlProtocol(
            self,
            didFailWithError: URLError(
                .notConnectedToInternet,
                userInfo: [
                    NSURLErrorFailingURLErrorKey: request.url as Any,
                    NSLocalizedDescriptionKey: "Network access is disabled in deterministic Surround clients."
                ]
            )
        )
    }

    override func stopLoading() {}
}

final class OGSOfflineRejectingHTTPClient: OGSHTTPClient {
    let session: Session
    let cookieStorage: HTTPCookieStorage? = nil

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OGSOfflineRejectingURLProtocol.self]
        configuration.httpCookieStorage = nil
        session = Session(configuration: configuration)
    }
}

/// Provides configurable fixture readiness while making every socket lifecycle
/// operation and command incapable of network access.
final class OGSOfflineNoOpWebsocket: OGSWebsocketProtocol {
    var serverEventCallback: ((String, Any?) -> Void)?
    var onConnectTasks: [() -> Void] = []
    var onStatusChanged: (() -> Void)?
    var authenticationConfigProvider: () -> OGSUIConfig? = { nil }

    let authenticated: Bool
    let opened: Bool
    let status: OGSWebsocketStatus
    var drift = 0.0
    var latency = 0.0

    private var scoringMarks: [Int: Set<[Int]>]

    init(status: OGSWebsocketStatus = .connected, scoringMarks: [Int: Set<[Int]>] = [:]) {
        self.scoringMarks = scoringMarks
        self.status = status
        opened = status == .connected
        authenticated = status == .connected
    }

    func connect() {}
    func close() {}
    func reconnectIfNeeded() {}
    func closeThenReconnect() {}

    func emit(
        command: String,
        data: Any?,
        resultCallback: OGSWebsocketResultCallback?
    ) {
        // Only games explicitly seeded for offline scoring get an echo.
        // The live client receives the complete proposal after each edit.
        if command == "game/removed_stones/set", let payload = data as? [String: Any],
           let gameID = payload["game_id"] as? Int, var marks = scoringMarks[gameID],
           let removed = payload["removed"] as? Int, (0...1).contains(removed),
           let stones = payload["stones"] as? String {
            let points = BoardPosition.points(fromPositionString: stones)
            if removed == 1 { marks.formUnion(points) } else { marks.subtract(points) }
            scoringMarks[gameID] = marks
            let all = BoardPosition.positionString(fromPoints: marks)
            DispatchQueue.main.async { [weak self] in
                self?.serverEventCallback?("game/\(gameID)/removed_stones", ["all_removed": all])
            }
            return
        }
        if command == "game/conditional_moves/set",
           let payload = data as? [String: Any],
           let gameID = payload["game_id"] as? Int,
           let moveNumber = payload["move_number"] as? Int,
           let root = payload["conditional_moves"] {
            DispatchQueue.main.async { [weak self] in
                self?.serverEventCallback?(
                    "game/\(gameID)/conditional_moves",
                    [
                        "game_id": gameID,
                        "move_number": moveNumber,
                        "moves": root,
                    ]
                )
            }
            return
        }
        resultCallback?(
            nil,
            [
                "type": "connection",
                "message": "Network access is disabled in deterministic Surround clients."
            ]
        )
    }
}
#endif

extension OGSServiceError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return String(localized: "Cannot decode server's response")
        case .notLoggedIn:
            return String(localized: "Login required")
        case .loginError(let error):
            return error
        case .staleAuthenticationContext:
            return String(localized: "Discarded a response from a previous account")
        case .variationSharingUnavailable:
            return String(localized: "This variation cannot be shared right now")
        case .invalidVariation:
            return String(localized: "This variation is no longer available")
        case .challengeActionUnavailable:
            return String(localized: "Check your games and challenges before trying again.",
                          comment: "An action on an existing challenge may already have started a game.")
        case .conditionalMovesUpdateUnavailable:
            return String(localized: "Conditional moves cannot be updated right now")
        case .conditionalMovesUpdateTimedOut:
            return String(localized: "Updating conditional moves timed out")
        case .conditionalMovesUpdateInterrupted:
            return String(localized: "Updating conditional moves was interrupted")
        }
    }
}

struct OGSGameChatAnalysisPayload: Encodable {
    let body: OGSChatAnalysisBody
    let gameID: Int
    let moveNumber: Int
    let type: OGSChatSendChannel

    enum CodingKeys: String, CodingKey {
        case body
        case gameID = "game_id"
        case moveNumber = "move_number"
        case type
    }
}

struct OGSAutomatchLifecycleEvent: Equatable {
    enum Kind: Equatable {
        case entry(uuid: String)
        case started(
            uuid: String,
            gameID: Int?,
            requestedLocally: Bool
        )
        case cancelled(uuid: String?, removedCount: Int)
        case notFoundAfterReconciliation(uuid: String)
    }

    let kind: Kind
}

enum OGSQuickMatchActivityStatus: Int, Equatable {
    case none
    case popular
    case playersWaiting
}

/// One public search advertised through `automatch/available/add`.
///
/// OGS controls this payload and its declared web-client protocol currently
/// omits fields that production sends (notably `player.bounded_rank`). Keep the
/// parser deliberately tolerant and retain only the pieces needed to compute
/// Quick Match activity.
struct OGSAutomatchAvailableEntry: Equatable {
    let uuid: String
    let sizeSpeedOptions: Set<OGSAutomatchSizeSpeedOption>
    let lowerRankDifference: Int?
    let upperRankDifference: Int?
    let playerID: Int?
    let playerBoundedRank: Double?

    init?(_ jsonObject: [String: Any]) {
        guard
            let uuid = jsonObject["uuid"] as? String,
            !uuid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }

        let preferencesObject = jsonObject["preferences"] as? [String: Any]
        let player = jsonObject["player"] as? [String: Any]
        self.uuid = uuid
        // Activity should be conservative. Unlike the waiting-request parser,
        // do not infer a legacy clock system or rank range here: a guessed
        // value could advertise a green "players waiting" badge for a match
        // the server cannot actually make.
        sizeSpeedOptions = Set(
            (preferencesObject?["size_speed_options"] as? [Any] ?? [])
                .compactMap { value in
                guard let option = value as? [String: Any] else { return nil }
                return Self.sizeSpeedOption(option)
            }
        )
        lowerRankDifference = Self.integer(
            preferencesObject?["lower_rank_diff"],
            minimum: 0
        )
        upperRankDifference = Self.integer(
            preferencesObject?["upper_rank_diff"],
            minimum: 0
        )
        playerID = Self.integer(player?["id"], minimum: 1)
        playerBoundedRank = Self.double(
            player?["bounded_rank"],
            range: 5...38
        )
    }

    private static func sizeSpeedOption(
        _ object: [String: Any]
    ) -> OGSAutomatchSizeSpeedOption? {
        guard
            let sizeName = object["size"] as? String,
            let size = boardSize(from: sizeName),
            let speedName = object["speed"] as? String,
            let speed = TimeControlSpeed(rawValue: speedName),
            let systemName = object["system"] as? String,
            let system = OGSAutomatchClockSystem(rawValue: systemName)
        else {
            return nil
        }
        return OGSAutomatchSizeSpeedOption(
            size: size,
            speed: speed,
            system: system
        )
    }

    private static func boardSize(from value: String) -> Int? {
        let components = value.split(separator: "x")
        guard
            components.count == 2,
            components[0] == components[1],
            let size = Int(components[0]),
            OGSQuickMatchClockPreset.supportedBoardSizes.contains(size)
        else {
            return nil
        }
        return size
    }

    private static func integer(_ value: Any?, minimum: Int) -> Int? {
        guard let number = numericValue(value) else { return nil }
        let double = number.doubleValue
        let integer = number.int64Value
        guard
            double.isFinite,
            double.rounded(.towardZero) == double,
            Double(integer) == double,
            integer >= Int64(minimum),
            integer <= Int64(Int.max)
        else {
            return nil
        }
        return Int(integer)
    }

    private static func double(
        _ value: Any?,
        range: ClosedRange<Double>
    ) -> Double? {
        guard let number = numericValue(value) else { return nil }
        let result = number.doubleValue
        guard result.isFinite, range.contains(result) else {
            return nil
        }
        return result
    }

    private static func numericValue(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        return number
    }
}

/// Recent match counts returned by `/termination-api/automatch-stats`.
struct OGSQuickMatchPopularityStats: Equatable {
    private(set) var countByOption = [OGSAutomatchSizeSpeedOption: Int]()
    private(set) var totalByBoardSize = [Int: Int]()
    private(set) var realtimeTotalByBoardSize = [Int: Int]()
    private var totalAcrossBoardSizesValue = 0

    static let empty = OGSQuickMatchPopularityStats()

    static func rankQueryParameter(
        userRank: Double,
        lowerRankDifference: Int,
        upperRankDifference: Int
    ) -> String? {
        guard
            userRank.isFinite,
            (0...9).contains(lowerRankDifference),
            (0...9).contains(upperRankDifference)
        else {
            return nil
        }
        let firstRank = userRank - Double(lowerRankDifference)
        return (0...(lowerRankDifference + upperRankDifference))
            .map { Self.rankQueryValue(firstRank + Double($0)) }
            .joined(separator: ",")
    }

    init() {}

    init?(jsonObject: Any?) {
        guard let sizes = jsonObject as? [String: Any] else { return nil }

        for (sizeName, rawSpeeds) in sizes {
            guard
                let size = Self.boardSize(from: sizeName),
                let speeds = rawSpeeds as? [String: Any]
            else {
                continue
            }
            for (speedName, rawSystems) in speeds {
                guard let systems = rawSystems as? [String: Any] else {
                    continue
                }
                for (systemName, rawCount) in systems {
                    guard let count = Self.integer(rawCount) else {
                        continue
                    }

                    let (newBoardTotal, boardOverflow) =
                        totalByBoardSize[size, default: 0]
                            .addingReportingOverflow(count)
                    let (newOverallTotal, overallOverflow) =
                        totalAcrossBoardSizesValue
                            .addingReportingOverflow(count)
                    guard !boardOverflow, !overallOverflow else {
                        return nil
                    }

                    let speed = TimeControlSpeed(rawValue: speedName)
                    let system = OGSAutomatchClockSystem(rawValue: systemName)
                    var newRealtimeTotal: Int?
                    if speed?.isRealtime == true, system != nil {
                        let (total, overflow) =
                            realtimeTotalByBoardSize[size, default: 0]
                                .addingReportingOverflow(count)
                        guard !overflow else { return nil }
                        newRealtimeTotal = total
                    }

                    totalByBoardSize[size] = newBoardTotal
                    totalAcrossBoardSizesValue = newOverallTotal
                    if let newRealtimeTotal {
                        realtimeTotalByBoardSize[size] = newRealtimeTotal
                    }
                    guard
                        let speed,
                        let system
                    else {
                        // Future enums still belong in the web client's board
                        // popularity denominator, but cannot describe a known
                        // native clock button.
                        continue
                    }
                    let option = OGSAutomatchSizeSpeedOption(
                        size: size,
                        speed: speed,
                        system: system
                    )
                    countByOption[option] = count
                }
            }
        }
    }

    func count(
        boardSize: Int,
        speed: TimeControlSpeed,
        system: OGSAutomatchClockSystem
    ) -> Int {
        countByOption[
            OGSAutomatchSizeSpeedOption(
                size: boardSize,
                speed: speed,
                system: system
            ),
            default: 0
        ]
    }

    var totalAcrossBoardSizes: Int {
        totalAcrossBoardSizesValue
    }

    func total(boardSize: Int) -> Int {
        totalByBoardSize[boardSize, default: 0]
    }

    func realtimeTotal(boardSize: Int) -> Int {
        realtimeTotalByBoardSize[boardSize, default: 0]
    }

    private static func boardSize(from value: String) -> Int? {
        let components = value.split(separator: "x")
        guard
            components.count == 2,
            components[0] == components[1],
            let size = Int(components[0]),
            OGSQuickMatchClockPreset.supportedBoardSizes.contains(size)
        else {
            return nil
        }
        return size
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        let double = number.doubleValue
        let integer = number.int64Value
        guard
            double.isFinite,
            double.rounded(.towardZero) == double,
            Double(integer) == double,
            integer >= 0,
            integer <= Int64(Int.max)
        else {
            return nil
        }
        return Int(integer)
    }

    private static func rankQueryValue(_ value: Double) -> String {
        if value.rounded(.towardZero) == value,
           value >= Double(Int.min),
           value <= Double(Int.max) {
            return String(Int(value))
        }
        return String(value)
    }
}

/// Activity derived from current public searches and recent match counts.
/// Player-waiting activity always takes precedence over recent popularity.
struct OGSQuickMatchActivitySnapshot: Equatable {
    private var availableCountByOption = [OGSAutomatchSizeSpeedOption: Int]()
    private var availableCountByBoardSize = [Int: Int]()
    private let popularity: OGSQuickMatchPopularityStats

    init(
        availableEntries: some Sequence<OGSAutomatchAvailableEntry>,
        popularity: OGSQuickMatchPopularityStats,
        currentUserID: Int?,
        currentRank: Double?,
        lowerRankDifference: Int,
        upperRankDifference: Int
    ) {
        self.popularity = popularity
        for entry in availableEntries where Self.isEligible(
            entry,
            currentUserID: currentUserID,
            currentRank: currentRank,
            lowerRankDifference: lowerRankDifference,
            upperRankDifference: upperRankDifference
        ) {
            for option in entry.sizeSpeedOptions
            where option.speed != .correspondence {
                availableCountByOption[option, default: 0] += 1
                availableCountByBoardSize[option.size, default: 0] += 1
            }
        }
    }

    func status(forBoardSize boardSize: Int) -> OGSQuickMatchActivityStatus {
        if availableCountByBoardSize[boardSize, default: 0] > 0 {
            return .playersWaiting
        }
        let total = popularity.totalAcrossBoardSizes
        guard total > 0 else { return .none }
        return Double(popularity.total(boardSize: boardSize))
            / Double(total) > 0.33
            ? .popular
            : .none
    }

    func status(
        for speed: TimeControlSpeed,
        system: OGSAutomatchClockSystem,
        boardSizes: some Sequence<Int>
    ) -> OGSQuickMatchActivityStatus {
        // Correspondence searches take longer to match and the web client
        // intentionally presents them as generally popular, never as someone
        // waiting right now.
        if speed == .correspondence { return .popular }

        let sizes = Array(Set(boardSizes))
        if sizes.contains(where: { size in
            availableCountByOption[
                OGSAutomatchSizeSpeedOption(
                    size: size,
                    speed: speed,
                    system: system
                ),
                default: 0
            ] > 0
        }) {
            return .playersWaiting
        }

        if sizes.contains(where: { size in
            let total = popularity.realtimeTotal(boardSize: size)
            guard total > 0 else { return false }
            return Double(
                popularity.count(
                    boardSize: size,
                    speed: speed,
                    system: system
                )
            ) / Double(total) > 0.2
        }) {
            return .popular
        }
        return .none
    }

    private static func isEligible(
        _ entry: OGSAutomatchAvailableEntry,
        currentUserID: Int?,
        currentRank: Double?,
        lowerRankDifference: Int,
        upperRankDifference: Int
    ) -> Bool {
        guard
            lowerRankDifference >= 0,
            upperRankDifference >= 0,
            let currentUserID,
            let currentRank,
            currentRank.isFinite,
            (5...38).contains(currentRank),
            let opponentID = entry.playerID,
            let opponentRank = entry.playerBoundedRank,
            let entryLowerRankDifference = entry.lowerRankDifference,
            let entryUpperRankDifference = entry.upperRankDifference,
            opponentID != currentUserID
        else {
            return false
        }

        let lowerDifference = Double(max(0, lowerRankDifference))
        let upperDifference = Double(max(0, upperRankDifference))
        guard
            opponentRank >= currentRank - lowerDifference,
            opponentRank <= currentRank + upperDifference
        else {
            return false
        }

        let opponentLowerDifference = Double(
            max(0, entryLowerRankDifference)
        )
        let opponentUpperDifference = Double(
            max(0, entryUpperRankDifference)
        )
        return currentRank >= opponentRank - opponentLowerDifference
            && currentRank <= opponentRank + opponentUpperDifference
    }
}

#if targetEnvironment(macCatalyst)
/// The Dock can create an empty tile on relaunch even though the notification
/// service remembers a nonzero badge. Writing that same number again can
/// succeed without updating the tile. Reset it once, with the first real count.
@MainActor
final class MacDockBadge {
    typealias Write = (Int, @escaping @MainActor () -> Void) -> Void
    private let write: Write
    private var firstWrite = true
    private var writing = false
    private var pending: Int?

    init(write: @escaping Write) {
        self.write = write
    }

    func update(_ count: Int) {
        pending = count
        writeNext()
    }

    private func writeNext() {
        guard !writing, let count = pending else { return }
        let reset = firstWrite && count > 0
        firstWrite = false
        // Keep only the latest count while the system is writing. A move
        // or logout during the reset must supersede the original count.
        if !reset { pending = nil }
        writing = true
        write(reset ? 0 : count) { [weak self] in
            guard let self else { return }
            writing = false
            writeNext()
        }
    }

    #if MAIN_APP
    static let shared = MacDockBadge { count, finished in
        UNUserNotificationCenter.current().setBadgeCount(count) { error in
            #if SURROUND_MAC_PUSH_TEST
            MacPushTest.report(error == nil ? "badge-set" : "badge-error", number: count)
            #endif
            DispatchQueue.main.async { finished() }
        }
    }
    #endif
}
#endif

class OGSService: ObservableObject {
    /// Optional state supplied by previews and deterministic clients at
    /// construction time. The service applies this snapshot internally so its
    /// state setters can remain private.
    struct BootstrapState {
        var user: OGSUser?
        var isLoggedIn = false
        var socketStatus = OGSWebsocketStatus.disconnected
        var isLoadingOverview = true
        var activeGames = [Int: Game]()
        var publicGames = [Int: Game]()
        var sortedPublicGames = [Game]()
        var friends = [OGSUser]()
        var friendshipByPlayerID = [Int: OGSProfileFriendship]()
        var friendInvitations = [OGSFriendInvitation]()
        /// What the account has blocked, as `me/blocks` would list it. The
        /// state's games, messages, friend requests and open challenges are
        /// filtered by it.
        var blockedPlayers = [OGSBlockedPlayer]()
        var friendshipActionDelay: TimeInterval = 0
        var friendshipActionFailuresByPlayerID = [Int: [String]]()
        var eligibleOpenChallengeById = [Int: OGSSeekgraphChallenge]()
        var openChallengeSentById = [Int: OGSSeekgraphChallenge]()
        var challengesReceived = [OGSDirectChallenge]()
        var autoMatchEntryById = [String: OGSAutomatchEntry]()
        var challengesSent = [OGSDirectChallenge]()
        var hostingRengoChallengeById = [Int: OGSSeekgraphChallenge]()
        var participatingRengoChallengeById = [Int: OGSSeekgraphChallenge]()
        var automatchAvailableEntryByID =
            [String: OGSAutomatchAvailableEntry]()

        /// Whether the service starts inside an automatch restoration window.
        /// Previews and offline tests use this to render the in-flight state
        /// without a transport that could answer `automatch/list`.
        var isReconcilingAutomatches = false

        var quickMatchPopularityStats = OGSQuickMatchPopularityStats.empty
        var cachedUsersById = [Int: OGSUser]()
        var preferredGameSettings = Set<OGSChallengeTemplate>()
        var privateMessages = [OGSPrivateMessage]()

        /// A complete deterministic history feed, filtered and paginated locally.
        /// A non-nil value suppresses network-backed history loading.
        var finishedGamesSnapshot: [Game]?

        /// Optional per-player feeds keep profile fixtures independent of Home.
        var finishedGamesByPlayerId: [Int: [Game]]? = nil

        /// A non-nil dictionary makes every profile lookup deterministic,
        /// including missing profiles, without falling back to HTTP.
        var playerProfilesById: [Int: OGSPlayerProfile]? = nil

        #if DEBUG && (MAIN_APP || TESTING)
        /// An Activity state's own answers to Accept, Reject and Withdraw
        /// (`--surround-activity-actions`); nil sends them to OGS.
        var activityActions: ActivityFixtures.Actions?
        #endif
    }

    static let ogsRoot = OGSEnvironment.current.rootURL.absoluteString
    private let environment: OGSEnvironment
    private var ogsRoot: String { environment.rootURL.absoluteString }
    // Fixture and preview services may share defaults with the running app.
    // Only an account-backed service owns persistent per-player state.
    private let usesStoredAccount: Bool
    private static let privateMessageReadMarkersChanged = Notification.Name(
        "Surround.privateMessageReadMarkersChanged"
    )
    private static let privateMessageAccountChanged = Notification.Name(
        "Surround.privateMessageAccountChanged"
    )
    private let privateMessageInstanceID = UUID()
    private var privateMessageReadMarkersCancellable: AnyCancellable?
    private var privateMessageAccountCancellable: AnyCancellable?

    private let httpClient: OGSHTTPClient
    private var playerProfilesById: [Int: OGSPlayerProfile]?
    private let gameResynchronizationTimeout: TimeInterval
    private let conditionalMoveSubmissionTimeout: TimeInterval
    private let automatchReconciliationTimeout: TimeInterval
    private let automatchConfirmationTimeout: TimeInterval
    private let currentTime: () -> TimeInterval
    private let keepAliveScheduler: OGSWebsocketScheduling

    private struct PendingConditionalMoveSubmission {
        let expectedPlan: ConditionalMovePlan
        let promise: (Result<Void, Error>) -> Void
        let timeout: DispatchWorkItem
    }

    private var pendingConditionalMoveSubmissions =
        [Int: PendingConditionalMoveSubmission]()
    @Published private(set) var conditionalMoveSubmissionGameIDs = Set<Int>()

    /// All windows on this account share the same live turn. Neither a
    /// cancelled view subscription nor an acknowledgement by itself means
    /// the board is ready for another move.
    private final class PendingMoveSubmission {
        let id = UUID()
        let fromMoveNumber: Int
        var waitingForSnapshot = false
        var timeout: DispatchWorkItem?

        init(fromMoveNumber: Int) { self.fromMoveNumber = fromMoveNumber }
        deinit { timeout?.cancel() }
    }
    private struct MoveAlreadySubmitted: Error {}
    @Published private var pendingMoveSubmissions = [Int: PendingMoveSubmission]()

    #if MAIN_APP || TESTING
    /// Screens keep the session alive, so closing one window leaves the
    /// other able to recover without retaining closed screens or old games.
    private struct ScoringEntry {
        weak var session: GameScoringSession?
    }
    private var scoringSessions = [GameID: ScoringEntry]()

    @MainActor
    func scoringSession(for id: GameID) -> GameScoringSession {
        if let session = scoringSessions[id]?.session, session.accountID == user?.id { return session }
        scoringSessions = scoringSessions.filter { $0.value.session != nil }
        let session = GameScoringSession(accountID: user?.id)
        scoringSessions[id] = ScoringEntry(session: session)
        return session
    }
    #endif

    /// Account-scoped configuration, session metadata, caches, and read state.
    let preferences: UserDefaults
    private let remoteSettingStore: OGSRemoteSetting
    private let usesSurroundOverviewService: Bool
    private let enablesAppSideEffects: Bool
    private let setApplicationBadge: (Int) -> Void
    private var badgePlayerID: Int?

    /// An inactive scene can return without loading an overview. Do not
    /// replace a restored Dock badge with a launch-time placeholder zero.
    func reapplyKnownBadge() {
        guard let player = user?.id, player == badgePlayerID else { return }
        setApplicationBadge(sortedActiveCorrespondenceGamesOnUserTurn.count)
    }

    func refreshAfterNotification() {
        guard isLoggedIn, overviewRequestID == nil else { return }
        loadOverview(allowsCache: false)
    }
    private let startsTimers: Bool

    private let ogsWebsocket: OGSWebsocketProtocol
    private var timerCancellable: AnyCancellable?
    private var pingCancellale: AnyCancellable?
    private var drift : Double {
        get { return ogsWebsocket.drift }
    }
    private var latency : Double {
        get { return ogsWebsocket.latency }
    }
    var serverTimeOffset: Double {
        return drift - latency
    }

    /// Test-visible local authentication readiness, not a server acknowledgement.
    var isWebsocketAuthenticated: Bool {
        return ogsWebsocket.authenticated
    }

    /// Keeps a composer's fallback later than this service's socket deadline.
    var privateMessageAcknowledgementTimeout: TimeInterval {
        ogsWebsocket.callbackTimeout
    }

    @Published var isLoggedIn: Bool = false
    @Published var user: OGSUser? = nil
    @Published private(set) public var socketStatus = OGSWebsocketStatus.disconnected {
        didSet {
            if socketStatus != oldValue { updateDisconnectedClocks() }
        }
    }
    /// Games holding a `disconnectedClock`, cleared together on reconnection.
    private var gamesWithDisconnectedClock = [ObjectIdentifier: Game]()
    private let authoritativeGameSnapshots = PassthroughSubject<Game, Never>()
    private let authoritativeGamePhases = PassthroughSubject<(game: Game, phase: OGSGamePhase), Never>()

    /// The independent app features that may need the same game subscription.
    ///
    /// Owners are aggregated per game id so, for example, a public-list refresh
    /// cannot tear down a visible detail view and an active game can finish
    /// without disconnecting a detail view that is still showing its chat.
    enum GameConnectionOwner: Hashable {
        case explicit(UUID)
        case activeGames
        case publicGames
        case detail(UUID)
    }

    /// Connections requested by app state or a visible game-detail view.
    ///
    /// This is deliberately separate from `connectedGames`, which represents
    /// subscriptions on the currently open socket. A socket close clears only
    /// actual subscriptions; release and account identity changes clear intent.
    /// Reconnection therefore cannot resurrect a game that no longer has an
    /// owner.
    private struct DesiredGameConnection {
        let game: Game
        var chatByOwner: [GameConnectionOwner: Bool]

        var withChat: Bool {
            chatByOwner.values.contains(true)
        }
    }

    private var desiredGameConnections = [Int: DesiredGameConnection]()
    private var connectedGames = [Int: Game]()
    private var connectedWithChat = [Int: Bool]()
    /// Games whose subscription ended. Their disconnection deadlines, kept
    /// across clock updates, may have gone stale meanwhile; the next gamedata
    /// drops them, after the offline snapshot has stopped showing them.
    private var gamesAwaitingAutoResignReset = Set<Int>()
    private var locallyReservedVariationNumbersByGameID = [Int: Set<Int>]()
    private enum GameResynchronizationState {
        case awaitingTargetedSnapshot
        case awaitingSharedSocketSnapshot
    }

    private var gameResynchronizationStates = [Int: GameResynchronizationState]()
    private var gameResynchronizationTimeouts = [Int: DispatchWorkItem]()
    private var unresolvedRengoPlayersAfterSnapshot = [Int: Set<Int>]()
    private var publicGameConnectionIDs = Set<Int>()
    private var publicGameViewers = [UUID: PublicGameFeed]()
    private var publicGameQuery: UUID?
    enum PublicGameLoad: Equatable { case idle, loading, loaded, failed }
    @Published private(set) var publicGameLoad = PublicGameLoad.idle
    private var wantsGameCount = false
    private var receivesGameCount = false
    private let authenticationGenerationLock = NSLock()
    private var authenticationGenerationStorage: UInt = 0

    /// Account identity can change on the UI thread while detail responses are
    /// decoded on a background queue. Keep the generation snapshot synchronized
    /// so stale-response checks do not introduce a data race of their own.
    var authenticationGeneration: UInt {
        authenticationGenerationLock.lock()
        defer { authenticationGenerationLock.unlock() }
        return authenticationGenerationStorage
    }

    /// Match both the player and this sign-in. Logging out and back in
    /// as the same player must invalidate work from the earlier session.
    struct AccountIdentity: Hashable {
        let userID: Int?
        let generation: UInt
    }

    var accountIdentity: AccountIdentity {
        AccountIdentity(userID: user?.id, generation: authenticationGeneration)
    }

    /// Preview queues use the same identity fence as their detail requests.
    var finishedGamePreviewAuthenticationGeneration: UInt { authenticationGeneration }

    /// Optional history previews share one cooldown across all history surfaces.
    /// Metadata pagination and active-game requests do not use this gate.
    let finishedGamePreviewCooldown: FinishedGamePreviewCooldown

    func finishedGamePreviewCanStart(gameID: Int) -> Bool {
        finishedGamePreviewCooldown.retryNotBefore == nil
            || FinishedGameCache.shared.contains(gameID: gameID)
    }

    private func advanceAuthenticationGeneration() {
        authenticationGenerationLock.lock()
        authenticationGenerationStorage &+= 1
        authenticationGenerationLock.unlock()
    }

    /// The account a request is for, as this window knows it and as the
    /// sign-in that all windows share does: another window can sign out too.
    /// An answer that finds another one was for an earlier account, and
    /// nothing it holds is taken.
    private struct RequestAccount: Equatable {
        let generation: UInt
        let storedID: Int?
    }
    private var requestAccount: RequestAccount {
        RequestAccount(generation: authenticationGeneration, storedID: ogsUIConfig?.user.id)
    }

    @Published private(set) public var activeGames = [Int: Game]()
    @Published private(set) public var sortedActiveCorrespondenceGamesOnUserTurn: [Game] = []
    @Published private(set) public var sortedActiveCorrespondenceGamesNotOnUserTurn: [Game] = []
    @Published private(set) public var sortedActiveCorrespondenceGames: [Game] = []
    @Published private(set) public var liveGames: [Game] = []
    @Published private(set) var unclassifiedActiveGames: [Game] = []
    @Published private(set) public var publicGames: [Int: Game] = [:]
    @Published private(set) public var sortedPublicGames: [Game] = []
    private var finishedGamesSnapshot: [Game]?
    private var finishedGamesByPlayerId: [Int: [Game]]?
    #if DEBUG && MAIN_APP
    var offlineUITestFinishedGames: [Game] {
        Self.mergingFinishedGames(
            finishedGamesSnapshot ?? [],
            with: finishedGamesByPlayerId?.values.flatMap { $0 } ?? []
        )
    }

    /// Lets the fetches held for a UI test answer.
    private let heldFetchesAnswer = PassthroughSubject<Void, Never>()
    /// Games that accepted challenges started, which only such a fetch finds.
    private var gamesToFetchForUITests = [Int: Game]()

    /// The offline stand-in for a game's REST detail while a UI test holds
    /// it (`SurroundUITestContract.holdsGameFetches`): one of the fixture's
    /// finished games, the game an accepted challenge started, or an error.
    /// It ends as the test says, or by itself after the launch's delay.
    func heldFetchForUITests(gameID: Int) -> AnyPublisher<Game, Error> {
        let byItself = SurroundUITestContract.gameFetchAnswerDelay.map {
            Just(()).delay(for: .seconds($0), scheduler: DispatchQueue.main).eraseToAnyPublisher()
        } ?? Empty(completeImmediately: false).eraseToAnyPublisher()
        return heldFetchesAnswer.merge(with: byItself).first().tryMap { [weak self] _ in
            guard let self, let game = gamesToFetchForUITests[gameID]
                ?? offlineUITestFinishedGames.first(where: { $0.ogsID == gameID }) else {
                throw OGSServiceError.invalidJSON
            }
            return game
        }.eraseToAnyPublisher()
    }

    func answerHeldFetchesForUITests() { heldFetchesAnswer.send() }
    #endif
    private var activeGamesSortingCancellable: AnyCancellable?
    
    @Published private(set) public var challengesReceived = [OGSDirectChallenge]()
    @Published private(set) public var challengesSent = [OGSDirectChallenge]()
    @Published private(set) public var openChallengeSentById = [Int: OGSSeekgraphChallenge]()
    @Published private(set) public var autoMatchEntryById = [String: OGSAutomatchEntry]()
    @Published private(set) var automatchAvailableEntryByID =
        [String: OGSAutomatchAvailableEntry]()
    @Published private(set) var quickMatchPopularityByOwner = [UUID: OGSQuickMatchPopularityStats]()
    private var initialPopularity = OGSQuickMatchPopularityStats.empty
    let automatchLifecycleEvents = PassthroughSubject<
        OGSAutomatchLifecycleEvent,
        Never
    >()
    @Published private(set) var isReconcilingAutomatches = false
    private var automatchReconciliationGeneration = UUID()
    private var automatchIDsAwaitingReplay = Set<String>()
    private var unconfirmedAutomatchEntryIDs = Set<String>()
    private var automatchIDsPendingReconciliation = Set<String>()
    /// Search state is account-wide. Only the originating window receives
    /// the one-shot opener, which holds that window weakly.
    private var locallyRequestedLiveAutomatch: (uuid: String, found: ((Int) -> Void)?)?
    private var handledGameStartedNotificationIDs = Set<String>()
    private var latestSocketAuthenticationTime: TimeInterval?
    private var hasFreshServerClockSample = false
    private var socketAuthenticationGeneration = UUID()
    private var completedRealtimeGameIDsSinceAuthentication = Set<Int>()

    private struct LocalAutomatchSubmissionTiming {
        let clientTimestamp: TimeInterval
        let serverTimestampAtSubmission: TimeInterval?
    }
    private var localAutomatchSubmissionTimingByUUID =
        [String: LocalAutomatchSubmissionTiming]()

    private struct PendingRealtimeGameStartedNotification {
        let gameID: Int?
        let timestamp: TimeInterval?
        let receivedAtClientTime: TimeInterval
    }

    private enum RealtimeGameStartedDisposition {
        case cancelAutomatch
        case ignore
        case awaitMoreEvidence
    }

    private struct OrphanRealtimeGameStartedNotification {
        static let maximumAge: TimeInterval = 60
        static let maximumCount = 16

        let start: PendingRealtimeGameStartedNotification
        let socketAuthenticationGeneration: UUID
    }
    private var orphanRealtimeGameStartedNotificationsByID =
        [String: OrphanRealtimeGameStartedNotification]()

    /// Reconnect notification replay, active games, and `automatch/list`
    /// entries can arrive in any order. Keep them inside one authenticated
    /// generation, then correlate starts with completions and the automatch's
    /// server creation time before cancelling a restored search.
    private struct PendingRealtimeGameStartedNotifications {
        let reconciliationGeneration: UUID
        var startsByID = [String: PendingRealtimeGameStartedNotification]()
        var completedGameIDs = Set<Int>()

        static let recencyTolerance: TimeInterval = 60
    }
    private var pendingRealtimeGameStartedNotifications:
        PendingRealtimeGameStartedNotifications?
    // Each mounted form owns its rank range and request. The live feed is
    // shared until the last form closes, including across reconnects.
    private var automatchAvailabilityOwners = Set<UUID>()
    private var wantsAutomatchAvailability: Bool { !automatchAvailabilityOwners.isEmpty }
    private var automatchAvailabilitySubscribed = false
    private var popularityRequests = [UUID: (generation: UUID, request: DataRequest)]()
    var waitingGames: Int {
        return challengesSent.count + openChallengeSentById.count + autoMatchEntryById.count
    }
    var activeLiveAutomatchEntry: OGSAutomatchEntry? {
        autoMatchEntryById.values
            .filter { $0.timeControlSpeed != .correspondence }
            .min { $0.uuid < $1.uuid }
    }
    @Published private(set) public var waitingLiveGames: Int = 0
    private var waitingLiveGamesCancellable: AnyCancellable?
    /// Whether a challenge the user waits on counts as live, for the live
    /// count and an open challenge's keepalive: by OGS's speed tag, or by the
    /// clock and board size when the tag is missing. A clock system the
    /// client does not know counts as live, so an open challenge with one is
    /// still kept alive.
    static func isWaitingLive<Detail: OGSChallengeGameDetail>(_ game: Detail) -> Bool {
        !game.isCorrespondence
    }
    #if DEBUG && (MAIN_APP || TESTING)
    /// An Activity state's service installs no observers, so it counts its
    /// own live searches and challenges once, as the observer counts them,
    /// for display sleep and App Review.
    func countWaitingLiveGamesForActivityFixture() {
        waitingLiveGames = challengesSent.filter { OGSService.isWaitingLive($0.game) }.count
            + openChallengeSentById.values.filter { OGSService.isWaitingLive($0.game) }.count
            + autoMatchEntryById.values.filter { $0.timeControlSpeed != .correspondence }.count
    }

    /// An Activity state's answers to Accept, Reject and Withdraw, when its
    /// launch asks for them; nil sends them to OGS.
    private var activityActions: ActivityFixtures.Actions?
    /// Challenges whose first action `fail-once` has failed.
    private var activityActionFailures = Set<Int>()

    /// The fixture's answer to an action on `challenge`, a delay after it is
    /// sent: under `fail-once`, a failure the first time. Otherwise `change`
    /// makes the service what OGS's next update would, and its value answers.
    private func answerForActivityFixture<Value>(
        _ challenge: any OGSSubmittedChallenge, actions: ActivityFixtures.Actions,
        change: @escaping (OGSService) -> Value?
    ) -> AnyPublisher<Value, Error> {
        let challengeID = challenge.id
        return Future<Value, Error> { [weak self] promise in
            DispatchQueue.main.asyncAfter(deadline: .now() + actions.delay) {
                guard let self else { return promise(.failure(OGSServiceError.staleAuthenticationContext)) }
                if actions.mode == .failOnce, self.activityActionFailures.insert(challengeID).inserted {
                    promise(.failure(URLError(.networkConnectionLost)))
                } else if let value = change(self) {
                    promise(.success(value))
                } else {
                    promise(.failure(OGSServiceError.invalidJSON))
                }
            }
        }.eraseToAnyPublisher()
    }

    /// A challenge the user withdrew, rejected or accepted leaves its list,
    /// as OGS's next update takes it, but under `succeed-listed`, where it
    /// stays listed, as OGS keeps it until then.
    private func removeChallengeForActivityFixture(_ id: Int, actions: ActivityFixtures.Actions) {
        guard actions.mode.removesTheItem else { return }
        if challengesReceived.contains(where: { $0.id == id }) { challengesReceived.removeAll { $0.id == id } }
        if challengesSent.contains(where: { $0.id == id }) { challengesSent.removeAll { $0.id == id } }
        if openChallengeSentById[id] != nil { openChallengeSentById[id] = nil }
        if hostingRengoChallengeById[id] != nil { hostingRengoChallengeById[id] = nil }
        if participatingRengoChallengeById[id] != nil { participatingRengoChallengeById[id] = nil }
        countWaitingLiveGamesForActivityFixture()
    }

    /// The game an accepted challenge starts joins the active games, or waits
    /// to be fetched (`SurroundUITestContract.heldGameFetchesLaunchArgument`),
    /// and the challenge goes, but under `succeed-listed`; the game's id
    /// answers.
    private func startGameForActivityFixture(from challenge: any OGSSubmittedChallenge,
                                             actions: ActivityFixtures.Actions) -> Int? {
        guard let user, let template = activeGames[SurroundUITestContract.fixtureGameID],
              let game = ActivityFixtures.acceptedGame(challenge, user: user, template: template, clock: actions.clock),
              let gameID = game.ogsID else { return nil }
        game.ogs = self
        #if MAIN_APP
        let isFetched = SurroundUITestContract.holdsGameFetches
        if isFetched { gamesToFetchForUITests[gameID] = game }
        #else
        let isFetched = false
        #endif
        if !isFetched {
            activeGames[gameID] = game
            sortActiveGames(activeGames: activeGames.values)
        }
        removeChallengeForActivityFixture(challenge.id, actions: actions)
        return gameID
    }
    #endif
    #if DEBUG && MAIN_APP
    /// The Debug connection commands and the in-game control's state cycle
    /// (SuperchatDebugCommands.swift, OGSService+Fixtures.swift): this
    /// window's socket goes down, which freezes the clocks of the games it
    /// shows, or comes back, as a lost and restored connection would.
    func setSocketStatusForUITests(_ status: OGSWebsocketStatus) {
        guard socketStatus != status else { return }
        socketStatus = status
    }

    /// The state cycle's turns: `gameID`'s move goes to the user or to the
    /// opponent, as if the other side had just moved. Each side keeps the
    /// time it had, the side to move starts its turn at `now`, in
    /// milliseconds, and the games are sorted again as OGS's update would.
    func setTurnForUITests(gameID: Int, userToMove: Bool, now: Double = Date().timeIntervalSince1970 * 1_000) {
        guard let game = activeGames[gameID], var clock = game.clock, let user,
              let userColor = game.stoneColor(of: user),
              let system = game.gameData?.timeControl.system else { return }
        let toMove = userToMove ? userColor : userColor.opponentColor()
        guard clock.currentPlayerColor != toMove else { return }
        clock.calculateTimeLeft(with: system, pauseControl: game.pauseControl, now: now)
        var moved = toMove == .black ? clock.whiteTime : clock.blackTime
        moved.thinkingTime = moved.thinkingTimeLeft ?? moved.thinkingTime
        var next = toMove == .black ? clock.blackTime : clock.whiteTime
        next.thinkingTime = next.thinkingTimeLeft ?? next.thinkingTime
        next.thinkingTimeLeft = next.thinkingTime
        clock.blackTime = toMove == .black ? next : moved
        clock.whiteTime = toMove == .black ? moved : next
        clock.currentPlayerColor = toMove
        clock.currentPlayerId = clock.nextPlayerId(with: toMove)
        clock.lastMoveTime = now
        if case .ByoYomi = system {
            clock.expiration = nil
            clock.timeUntilExpiration = nil
        } else {
            clock.expiration = now + (next.thinkingTime ?? 0) * 1_000
            clock.timeUntilExpiration = next.thinkingTime
        }
        game.clock = clock
        sortActiveGames(activeGames: activeGames.values)
    }

    /// The state cycle's received challenge: it arrives, as OGS's
    /// notification of it would add it, and later goes.
    func receiveChallengeForUITests(_ challenge: OGSDirectChallenge) {
        guard !challengesReceived.contains(where: { $0.id == challenge.id }) else { return }
        challengesReceived.append(challenge)
    }

    func removeReceivedChallengeForUITests(id: Int) {
        guard challengesReceived.contains(where: { $0.id == id }) else { return }
        challengesReceived.removeAll { $0.id == id }
    }
    #endif
    /// One decision per challenge across Home, Activity and New Game.
    /// The account keeps receiving the reply even if the card closes.
    private final class ChallengeChange {
        let challengeID: Int
        let account: UInt
        var subscription: AnyCancellable?
        var rosterChanged = false

        init(challengeID: Int, account: UInt) {
            self.challengeID = challengeID
            self.account = account
        }
    }
    @Published private var pendingChallengeChanges = [UUID: ChallengeChange]()

    func hasPendingChallengeAction(_ id: Int) -> Bool {
        let account = authenticationGeneration
        return pendingChallengeChanges.values.contains { $0.challengeID == id && $0.account == account }
    }

    @Published private(set) public var hostingRengoChallengeById = [Int: OGSSeekgraphChallenge]()
    @Published private(set) public var participatingRengoChallengeById = [Int: OGSSeekgraphChallenge]()
    
    var pendingRengoGames: Int {
        Set(participatingRengoChallengeById.keys).union(hostingRengoChallengeById.keys).count
    }

    @Published private(set) public var isLoadingOverview = true
    /// How many overviews the service has applied, so a follower can tell a
    /// load that listed the user's games from one that failed. A bootstrap
    /// state that isn't loading counts as one.
    @Published private(set) var appliedOverviewCount = 0
    
    private var openChallengeById: [Int: OGSSeekgraphChallenge] = [:]
    @Published private(set) public var eligibleOpenChallengeById: [Int: OGSSeekgraphChallenge] = [:]
    
    @Published private var cachedUserIds = Set<Int>()
    @Published private(set) public var cachedUsersById = [Int: OGSUser]()
    private var cachedUsersFetchingCancellable: AnyCancellable?
    
    @Published private(set) public var friends = [OGSUser]()
    @Published private(set) var friendsLoading = false
    @Published private(set) var friendsError: String?
    @Published private(set) var friendshipByPlayerID = [Int: OGSProfileFriendship]()
    @Published private(set) var friendInvitations = [OGSFriendInvitation]()
    @Published private(set) var friendshipActionPlayerIDs = Set<Int>()
    @Published private(set) var friendInvitationsLoading = false
    @Published private(set) var friendInvitationsError: String?
    @Published private(set) var friendshipNotice: OGSFriendshipNotice?
    #if MAIN_APP || TESTING
    let friendshipConfirmations = FriendshipConfirmations()
    #endif
    @Published private(set) var friendshipFailuresByPlayerID = [Int: OGSFriendshipFailure]()
    @Published private(set) var friendshipRefreshRevision: UInt = 0

    // Mutations invalidate earlier reads; read ordering is separate so an
    // earlier list response cannot invalidate a later profile request.
    private var friendshipRevisions = [Int: UInt]()
    private var friendshipReadOrder: UInt = 0
    private var friendshipAppliedReadOrders = [Int: UInt]()
    private var friendshipOutgoingReadOrders = [Int: UInt]()
    private var friendshipAbsentFriendsReadOrders = [Int: UInt]()
    private var friendshipAbsentInvitationsReadOrders = [Int: UInt]()
    private var friendshipProfileRequestIDs = [Int: UUID]()
    // Automatic reentry/foreground reads briefly reuse authoritative profile
    // flags. The monotonic clock is replaceable for deterministic expiry tests.
    var friendshipRefreshTime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var friendshipLastRefresh = [Int: TimeInterval]()
    private var friendshipRefreshGeneration: UInt = 0
    private struct FriendshipRefresh {
        let id: UUID
        let authentication: UInt
        let revision: UInt
        let publisher: AnyPublisher<OGSProfileFriendship, Error>
    }
    private var friendshipRefreshes = [Int: FriendshipRefresh]()
    private var friendshipListRevision: UInt = 0
    private var friendshipListRequestID: UUID?
    private var friendshipListCancellable: AnyCancellable?
    private var friendshipInvalidationWork: DispatchWorkItem?
    private var friendshipActionDelay: TimeInterval = 0
    private var friendshipActionFailuresByPlayerID = [Int: [String]]()
    private var friendshipNotificationIDs = Set<String>()
    private struct PendingFriendshipAction {
        let id: UUID
        let promise: (Result<Void, Error>) -> Void
        var request: DataRequest?
    }
    private var pendingFriendshipActions = [Int: PendingFriendshipAction]()

    /// What the signed-in account has blocked, by player (OGS's `me/blocks`).
    /// People block from the web client; the app reads the list when its
    /// socket authenticates, with each overview, which every return to the
    /// foreground loads, and when another of the account's connections says
    /// the list changed (`itc`, `update-blocks`). OGS filters nothing by it:
    /// like the web client, the app hides what a blocked player wrote.
    @Published private(set) var blockedPlayersByID = [Int: OGSBlockedPlayer]()
    /// Players whose game chat the account ignores (`block_chat`). Every game
    /// of this service follows it (`Game.ogs`), so a change shows at once.
    @Published private(set) var chatBlockedPlayerIDs = Set<Int>()
    private var blockedPlayersRequestID: UUID?
    private var blockedPlayersRequest: DataRequest?
    /// The account whose list `blockedPlayersByID` holds, or nil.
    private var blockedPlayersListAccountID: Int?
    /// The moderators whose superchat this window's connection has heard
    /// start and not end. While one is on, its conversation is shown
    /// whatever the block list says. A connection that closes forgets them:
    /// OGS sends a superchat that is still on to the next one.
    private var superchatModeratorIDs = Set<Int>()

    /// Friend requests to show and count: `friendInvitations` less those of
    /// players the account ignores, as the web client's friend list and
    /// notifications leave them out. A player's profile still says that a
    /// request waits.
    var visibleFriendInvitations: [OGSFriendInvitation] {
        chatBlockedPlayerIDs.isEmpty
            ? friendInvitations
            : friendInvitations.filter { !chatBlockedPlayerIDs.contains($0.id) }
    }
    
    @Published private(set) public var privateMessagesByPeerId = [Int: [OGSPrivateMessage]]()
    @Published private(set) public var privateMessagesUnreadCount: Int = 0
    @Published private(set) public var privateMessagesUnreadPeerIds = Set<Int>()
    @Published private(set) public var privateMessagesActivePeerIds = Set<Int>()

    #if MAIN_APP || TESTING
    /// The app-wide superchat record this window reports to and is covered
    /// from: SuperchatStore.shared in production and offline UI-test windows,
    /// nil in previews, a test's own store in SurroundTests.
    var superchatStore: SuperchatStore? {
        didSet { observeSuperchatStore() }
    }
    /// This window's account's cover, or nil.
    @Published private(set) var superchatCover: SuperchatCover?
    /// This session's superchat ends for this window's account, by moderator.
    @Published private(set) var superchatEndings: [Int: SuperchatEnding] = [:]
    private var superchatSubscriptions = Set<AnyCancellable>()
    /// This service's socket in the store's waits: its own UUID, which no
    /// later service reuses.
    private var superchatConnection: UUID { privateMessageInstanceID }

    private func observeSuperchatStore() {
        superchatSubscriptions.removeAll()
        // @Published sends before the value is stored: use the value sent.
        superchatStore?.$covers
            .sink { [weak self] covers in self?.refreshSuperchatMirror(covers: covers) }
            .store(in: &superchatSubscriptions)
        superchatStore?.$endings
            .sink { [weak self] endings in self?.refreshSuperchatMirror(endings: endings) }
            .store(in: &superchatSubscriptions)
        refreshSuperchatMirror()
    }

    func refreshSuperchatMirror(
        covers: [Int: SuperchatCover]? = nil, endings: [Int: [Int: SuperchatEnding]]? = nil
    ) {
        let account = superchatCoverAccountID
        let cover = account.flatMap { (covers ?? superchatStore?.covers)?[$0] }
        if superchatCover != cover {
            // A superchat the cover no longer holds as on has ended, though
            // this window's connection may not have heard it end itself.
            let stillOn = Set(cover?.moderators.filter(\.isOn).map(\.id) ?? [])
            for moderator in superchatCover?.moderators ?? [] where moderator.isOn && !stillOn.contains(moderator.id) {
                superchatModeratorIDs.remove(moderator.id)
            }
            superchatCover = cover
            // Done, or a cover lifted without it: an ignored moderator's
            // conversation, kept while the cover showed it, goes with it.
            removeHiddenPrivateMessageConversations()
        }
        let ends = account.flatMap { (endings ?? superchatStore?.endings)?[$0] } ?? [:]
        if superchatEndings != ends { superchatEndings = ends }
    }

    /// Whether the conversation with `peerID` says that the moderator ended
    /// the chat: this session has that peer's end, live or missed, and no
    /// message in the conversation is newer than it.
    func showsSuperchatEndedLine(peerID: Int) -> Bool {
        guard let ending = superchatEndings[peerID] else { return false }
        return !(privateMessagesByPeerId[peerID] ?? []).contains { $0.content.timestamp > ending.at }
    }

    deinit {
        // Production services never go away. Fixture, preview and test
        // services can, and a wait they left could otherwise still lift a cover.
        guard let store = superchatStore else { return }
        let connection = superchatConnection
        if Thread.isMainThread {
            store.connectionEnded(connection)
        } else {
            // The store is main thread only, and the last release can come
            // from a closure on another queue. Capture the store, never self.
            DispatchQueue.main.async { store.connectionEnded(connection) }
        }
    }
    #endif

    @Published private(set) public var chatMessagesByChannel = [String: [OGSChatMessage]]()
    
    /// Account-scoped view of OGS remote settings.
    var remoteSettings: OGSRemoteSetting {
        remoteSettingStore
    }
    @Published private(set) public var preferredGameSettings = Set<OGSChallengeTemplate>()
    
    var dictionaryDecoder: DictionaryDecoder = {
        let decoder = DictionaryDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private func sortActiveGames<T>(activeGames: T) where T: Sequence, T.Element == Game {
        var gamesOnUserTurn: [Game] = []
        var gamesOnOpponentTurn: [Game] = []
        var liveGames: [Game] = []
        var unclassifiedGames: [Game] = []
        for game in activeGames {
            guard let gameData = game.gameData else { continue }
            // OGS sometimes omits the speed tag. Classify those games from
            // their clock, as the web client does; only unknown clock
            // systems stay unclassified.
            let speed = gameData.timeControl.speed ?? gameData.timeControl.inferredSpeed(
                boardWidth: gameData.width, boardHeight: gameData.height
            )
            if speed == .correspondence {
                if isOnUserTurn(game: game) {
                    gamesOnUserTurn.append(game)
                } else {
                    gamesOnOpponentTurn.append(game)
                }
            } else if speed?.isRealtime == true {
                liveGames.append(game)
            } else {
                unclassifiedGames.append(game)
            }
        }
        let thinkingTimeLeft: (Game) -> Double = { game in
            guard let clock = game.clock, let user = self.user else {
                return .infinity
            }
            let time = game.stoneColor(of: user) == .black ? clock.blackTime : clock.whiteTime
            return time.thinkingTimeLeft ?? .infinity
        }
        let thinkingTimeLeftIncreasing: (Game, Game) -> Bool = { game1, game2 in
            let timeLeft1 = thinkingTimeLeft(game1)
            let timeLeft2 = thinkingTimeLeft(game2)
            if timeLeft1 != timeLeft2 {
                return timeLeft1 < timeLeft2
            }
            return (game1.ogsID ?? .max) < (game2.ogsID ?? .max)
        }
        self.sortedActiveCorrespondenceGamesOnUserTurn = gamesOnUserTurn.sorted(by: thinkingTimeLeftIncreasing)
        self.sortedActiveCorrespondenceGamesNotOnUserTurn = gamesOnOpponentTurn.sorted(by: thinkingTimeLeftIncreasing)
        self.sortedActiveCorrespondenceGames = self.sortedActiveCorrespondenceGamesOnUserTurn + self.sortedActiveCorrespondenceGamesNotOnUserTurn
        self.liveGames = liveGames
        self.unclassifiedActiveGames = unclassifiedGames.sorted {
            ($0.ogsID ?? .max) < ($1.ogsID ?? .max)
        }
        
        // A push can change the Dock or Home Screen between refreshes,
        // even when our own count hasn't changed. Reapply it each time.
        badgePlayerID = user?.id
        setApplicationBadge(sortedActiveCorrespondenceGamesOnUserTurn.count)
    }
    
    private func apply(_ state: BootstrapState) {
        user = state.user
        isLoggedIn = state.isLoggedIn
        socketStatus = state.socketStatus
        isLoadingOverview = state.isLoadingOverview
        // A state that isn't loading is complete, with no transport to load
        // it: it stands for a load that applied its overview.
        appliedOverviewCount = state.isLoadingOverview ? 0 : 1
        activeGames = state.activeGames
        publicGames = state.publicGames
        sortedPublicGames = state.sortedPublicGames
        friends = state.friends
        friendshipByPlayerID = state.friendshipByPlayerID
        friendInvitations = state.friendInvitations.filter { !$0.accepted }
        friendshipActionDelay = state.friendshipActionDelay
        friendshipActionFailuresByPlayerID = state.friendshipActionFailuresByPlayerID
        for friend in friends {
            friendshipByPlayerID[friend.id] = .friends
        }
        for invitation in friendInvitations where friendshipByPlayerID[invitation.id] != .friends {
            friendshipByPlayerID[invitation.id] = .requestReceived
        }
        eligibleOpenChallengeById = state.eligibleOpenChallengeById
        openChallengeSentById = state.openChallengeSentById
        challengesReceived = state.challengesReceived
        autoMatchEntryById = state.autoMatchEntryById
        challengesSent = state.challengesSent
        hostingRengoChallengeById = state.hostingRengoChallengeById
        participatingRengoChallengeById = state.participatingRengoChallengeById
        automatchAvailableEntryByID = state.automatchAvailableEntryByID
        isReconcilingAutomatches = state.isReconcilingAutomatches
        initialPopularity = state.quickMatchPopularityStats
        cachedUsersById = state.cachedUsersById
        preferredGameSettings = state.preferredGameSettings
        finishedGamesSnapshot = state.finishedGamesSnapshot
        finishedGamesByPlayerId = state.finishedGamesByPlayerId
        playerProfilesById = state.playerProfilesById
        #if DEBUG && (MAIN_APP || TESTING)
        activityActions = state.activityActions
        #endif

        // Before the games and messages below, which are filtered by it.
        applyBlockedPlayers(state.blockedPlayers, for: blockedPlayersAccountID, persists: false)

        for game in activeGames.values {
            game.ogs = self
            game.ogsRawData = game.ogsRawData ?? [:]
        }
        for game in publicGames.values {
            game.ogs = self
            game.ogsRawData = game.ogsRawData ?? [:]
        }
        for game in (state.finishedGamesSnapshot ?? [])
            + (state.finishedGamesByPlayerId?.values.flatMap { $0 } ?? []) {
            game.ogs = self
            game.ogsRawData = game.ogsRawData ?? [:]
        }
        sortActiveGames(activeGames: activeGames.values)

        for message in state.privateMessages {
            handlePrivateMessage(message)
        }
    }

    convenience init() {
        self.init(
            environment: .current,
            httpClient: AlamofireOGSHTTPClient.shared,
            preferences: userDefaults,
            ogsWebsocket: OGSWebsocket(
                rootURL: OGSEnvironment.current.rootURL,
                websocketURL: OGSEnvironment.current.websocketURL
            ),
            connectsAutomatically: true,
            usesSurroundOverviewService: OGSEnvironment.current.hasCompanionService,
            enablesAppSideEffects: true,
            setApplicationBadge: { count in
                #if MAIN_APP && targetEnvironment(macCatalyst)
                DispatchQueue.main.async { MacDockBadge.shared.update(count) }
                #elseif MAIN_APP
                UNUserNotificationCenter.current().setBadgeCount(count)
                #endif
            },
            startsTimers: true,
            installsObservers: true,
            remoteSettings: .shared,
            initialState: nil
        )
    }

    #if DEBUG
    convenience init(previewState: BootstrapState) {
        self.init(
            environment: .current,
            httpClient: OGSOfflineRejectingHTTPClient(),
            preferences: userDefaults,
            ogsWebsocket: OGSOfflineNoOpWebsocket(
                status: previewState.socketStatus
            ),
            connectsAutomatically: false,
            usesSurroundOverviewService: false,
            enablesAppSideEffects: false,
            startsTimers: false,
            installsObservers: false,
            remoteSettings: .shared,
            initialState: previewState
        )
    }
    #endif

    /// Creates an OGS service from explicitly scoped dependencies.
    ///
    /// This initializer is the composition point for previews, deterministic
    /// tests, and live beta players. LiveAccount owns the production service
    /// for all scenes, including its socket, timers and badge updates.
    /// For a multi-player test, create a separate HTTP client, preferences
    /// suite, remote-setting store, and WebSocket instance for every player.
    /// Automatic connection and observers default to enabled, so deterministic
    /// tests should explicitly disable either behavior they do not exercise.
    ///
    /// - Parameters:
    ///   - environment: Destination for all REST and WebSocket traffic.
    ///   - httpClient: Session and matching cookie jar for this identity.
    ///   - preferences: Storage for this identity's UI configuration, cached
    ///     overview, chat state, and session metadata. Use a unique suite in
    ///     tests and remove its persistent domain during teardown.
    ///   - ogsWebsocket: Socket owned by this identity. Its endpoints must
    ///     match `environment`; the service installs its scoped authentication
    ///     provider and event callbacks.
    ///   - connectsAutomatically: Whether to call `connect()` during
    ///     initialization. Deterministic tests normally disable this.
    ///   - usesSurroundOverviewService: Whether overview loading may use the
    ///     private Surround companion service. Keep this false for OGS-only
    ///     tests so requests go directly to the selected environment.
    ///   - enablesAppSideEffects: Enables app-global behavior such as device
    ///     registration, widgets, and remote-setting synchronization.
    ///     Tests should keep this false.
    ///   - setApplicationBadge: The shared live account writes to the system.
    ///     Isolated clients can observe the counts without touching the Dock.
    ///   - startsTimers: Subscribes to the app clock timer to continuously
    ///     update live game clocks. Deterministic tests normally keep this
    ///     false and drive clock inputs themselves.
    ///   - installsObservers: Installs the debounced model observers and runs
    ///     the initial login check. Set this false for synchronous previews or
    ///     narrowly scoped tests that must not initiate follow-up requests.
    ///   - gameResynchronizationTimeout: Time to wait for authoritative game
    ///     data after a targeted recovery before reconnecting the socket.
    ///   - currentTime: Epoch-seconds provider used to classify replayed game
    ///     notifications. Tests can inject a stable value.
    ///   - remoteSettings: Store for this identity's OGS remote settings. When
    ///     omitted, a store scoped to `preferences` is created automatically.
    ///   - initialState: Optional synchronous state for previews or injected
    ///     deterministic clients. Production callers leave this nil.
    init(
        environment: OGSEnvironment,
        httpClient: OGSHTTPClient,
        preferences: UserDefaults,
        ogsWebsocket: OGSWebsocketProtocol,
        connectsAutomatically: Bool = true,
        usesSurroundOverviewService: Bool = false,
        enablesAppSideEffects: Bool = false,
        setApplicationBadge: @escaping (Int) -> Void = { _ in },
        startsTimers: Bool = false,
        installsObservers: Bool = true,
        gameResynchronizationTimeout: TimeInterval = 15,
        conditionalMoveSubmissionTimeout: TimeInterval = 10,
        automatchReconciliationTimeout: TimeInterval = 5,
        automatchConfirmationTimeout: TimeInterval = 8,
        currentTime: @escaping () -> TimeInterval = {
            Date().timeIntervalSince1970
        },
        keepAliveScheduler: OGSWebsocketScheduling = OGSMainQueueWebsocketScheduler.shared,
        remoteSettings: OGSRemoteSetting? = nil,
        finishedGamePreviewCooldown: FinishedGamePreviewCooldown = FinishedGamePreviewCooldown(),
        initialState: BootstrapState? = nil
    ) {
        self.environment = environment
        self.usesStoredAccount = initialState == nil
        self.httpClient = httpClient
        self.gameResynchronizationTimeout = gameResynchronizationTimeout
        self.conditionalMoveSubmissionTimeout = conditionalMoveSubmissionTimeout
        self.automatchReconciliationTimeout = automatchReconciliationTimeout
        self.automatchConfirmationTimeout = automatchConfirmationTimeout
        self.currentTime = currentTime
        self.keepAliveScheduler = keepAliveScheduler
        self.finishedGamePreviewCooldown = finishedGamePreviewCooldown
        self.preferences = preferences
        self.remoteSettingStore = remoteSettings ?? OGSRemoteSetting(preferences: preferences)
        self.ogsWebsocket = ogsWebsocket
        self.usesSurroundOverviewService = usesSurroundOverviewService
        self.enablesAppSideEffects = enablesAppSideEffects
        self.setApplicationBadge = setApplicationBadge
        self.startsTimers = startsTimers

        if initialState == nil {
            migrateLegacyPrivateMessageReadMarkers(
                for: preferences[.ogsUIConfig]?.user.id
            )
            // The stored sign-in's last block list, so nothing a blocked
            // player wrote shows before `me/blocks` has been read again.
            followBlockedPlayersAccount()
            privateMessageReadMarkersCancellable = NotificationCenter.default.publisher(
                for: Self.privateMessageReadMarkersChanged,
                object: preferences
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self,
                      let accountID = notification.userInfo?["accountID"] as? Int,
                      self.currentPrivateMessageAccountID == accountID else { return }
                self._calculatePrivateMessageUnreadCount()
            }
            privateMessageAccountCancellable = NotificationCenter.default.publisher(
                for: Self.privateMessageAccountChanged,
                object: preferences
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self,
                      let sourceID = notification.userInfo?["source"] as? UUID,
                      sourceID != self.privateMessageInstanceID else { return }
                self.followStoredSignIn()
            }
        }

        ogsWebsocket.authenticationConfigProvider = { [weak self] in self?.ogsUIConfig }
        // The service holds its socket, so the socket's callbacks hold the
        // service weakly: a service nothing else keeps can go away.
        ogsWebsocket.serverEventCallback = { [weak self] name, data in
            self?.onWebsocketServerEvent(name: name, data: data)
        }
        ogsWebsocket.onStatusChanged = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.socketStatus = self.ogsWebsocket.status
            }
        }
        
        if connectsAutomatically {
            ogsWebsocket.connect()
        }

        if startsTimers {
            timerCancellable = TimeUtilities.shared.timer.receive(on: RunLoop.main).sink { [self] _ in
                for game in connectedGames.values {
                    if game.gameData?.outcome == nil {
                        let isPaused = game.pauseControl?.isPaused() ?? false
                        if game.gamePhase == .stoneRemoval || !isPaused {
                            if let timeControlSystem = game.gameData?.timeControl.system {
                                game.clock?.calculateTimeLeft(with: timeControlSystem, serverTimeOffset: drift - latency, pauseControl: game.pauseControl)
                            }
                        }
                    }
                }
            }
        }

        if let initialState {
            apply(initialState)
        }

        // Bootstrap instances are populated synchronously and normally disable
        // observers so sample players cannot trigger follow-up requests.
        guard installsObservers else { return }
        
        activeGamesSortingCancellable = self.$activeGames
            #if targetEnvironment(macCatalyst)
            // The initial empty dictionary is not an overview. A restored
            // account can already have a Dock badge while OGS reconnects.
            .dropFirst(initialState == nil && OverviewAccount(preferences) != nil ? 1 : 0)
            #endif
            .map { _ in () }
            .collect(.byTime(DispatchQueue.main, 1.0))
            .receive(on: RunLoop.main)
            .sink { [weak self] changes in
                guard let self, !changes.isEmpty else { return }
                // A sign-out or a newer overview can land between collecting
                // a batch and handling it on the next run-loop turn.
                let games = self.activeGames.values
                self.sortActiveGames(activeGames: games)
                for game in games {
                    self.cachedUserIds.formUnion(game.playerByOGSId.keys)
                }
                self.fetchCachedPlayersIfNecessary()
            }
        
        cachedUsersFetchingCancellable = self.$cachedUserIds.collect(.byTime(DispatchQueue.main, 3.0)).receive(on: RunLoop.main).sink(receiveValue: { values in
            if values.last != nil {
                self.fetchCachedPlayersIfNecessary()
            }
        })
        
        waitingLiveGamesCancellable = Publishers.CombineLatest3($challengesSent, $openChallengeSentById, $autoMatchEntryById).receive(on: DispatchQueue.main).sink(receiveValue: { challengesSent, openChallengeSentById, autoMatchEntryById in
            self.waitingLiveGames =
                challengesSent.filter {
                    OGSService.isWaitingLive($0.game)
                }.count
                +
                openChallengeSentById.values.filter {
                    OGSService.isWaitingLive($0.game)
                }.count
                +
                autoMatchEntryById.values.filter {
                    $0.timeControlSpeed != .correspondence
                }.count
        })
        
        self.checkLoginStatus()
        if ogsWebsocket.authenticated {
            reloadRecentPrivateMessageSessions()
        }
    }

    private func onWebsocketServerEvent(name eventName: String, data: Any?) {
        switch eventName {
        case "surround/socketClosed":
            // Reconnecting restores a snapshot for each desired game.
            for pending in pendingMoveSubmissions.values {
                pending.timeout?.cancel()
                pending.waitingForSnapshot = true
            }
            receivesGameCount = false
            publicGameQuery = nil
            publicGameLoad = .idle
            cancelPublicGamesCycling()
            failAllConditionalMoveSubmissions(
                with: OGSServiceError.conditionalMovesUpdateInterrupted
            )
            automatchAvailabilitySubscribed = false
            automatchAvailableEntryByID.removeAll()
            seekGraphReconnectRequiresSnapshot =
                seekGraphReconnectRequiresSnapshot
                || seekGraphAwaitingInitialSnapshot
                || hasPendingSeekGraphChallenges
            seekGraphAwaitingInitialSnapshot = false
            seekGraphConnected = false
            clearSeekGraphSnapshot()
            stopKeepAliveForOpenLiveChallenges()
            automatchReconciliationGeneration = UUID()
            automatchIDsAwaitingReplay.removeAll()
            pendingRealtimeGameStartedNotifications = nil
            latestSocketAuthenticationTime = nil
            hasFreshServerClockSample = false
            socketAuthenticationGeneration = UUID()
            cancelPreferredSettingChanges()
            handledGameStartedNotificationIDs.removeAll()
            orphanRealtimeGameStartedNotificationsByID.removeAll()
            completedRealtimeGameIDsSinceAuthentication.removeAll()
            isReconcilingAutomatches = false
            markPendingGameResynchronizationsAsEscalated()
            // The transport has gone away, so none of these subscriptions are
            // currently active. Keep only explicit desired state for reconnect.
            gamesAwaitingAutoResignReset.formUnion(connectedGames.keys)
            connectedGames.values.forEach { $0.chatConnectionEnded() }
            self.connectedGames.removeAll()
            self.connectedWithChat.removeAll()
            #if MAIN_APP || TESTING
            // A closed connection can no longer show that a superchat ended.
            superchatStore?.connectionEnded(superchatConnection)
            #endif
            // Nor which superchats are on: the cover remembers those, and
            // OGS sends them again to the next connection.
            superchatModeratorIDs.removeAll()
        case "surround/socketOpened":
            if enablesAppSideEffects { SurroundService.shared.retryPendingPushUpdates() }
            if wantsGameCount { subscribeToGameCount() }
            refreshVisiblePublicGames()
            hasFreshServerClockSample = false
            socketAuthenticationGeneration = UUID()
            cancelPreferredSettingChanges()
            orphanRealtimeGameStartedNotificationsByID.removeAll()
            self.reconcileDesiredGameConnections()
        case "surround/socketAuthenticated":
            // Player chat waits for authentication so Malkovich lines are not
            // exposed through an anonymous subscription.
            self.reconcileDesiredGameConnections()
            self.reloadRecentPrivateMessageSessions()
            latestSocketAuthenticationTime = currentTime()
            socketAuthenticationGeneration = UUID()
            cancelPreferredSettingChanges()
            handledGameStartedNotificationIDs.removeAll()
            orphanRealtimeGameStartedNotificationsByID.removeAll()
            completedRealtimeGameIDsSinceAuthentication.removeAll()
            // Match the official OGS client by listing automatches for every
            // socket identity, including anonymous configurations. Keep this
            // in the service as the single owner of list reconciliation.
            beginAutomatchReconciliation(
                candidates: Set(autoMatchEntryById.keys),
                queuesRealtimeGameStartedNotifications: true
            )
            reconcileAutomatchAvailabilitySubscription()
            reconcileSeekGraphSubscription()
            // After a drop the reconnect snapshot restarts it; this covers
            // challenges the seek graph still lists.
            startKeepAliveForOpenLiveChallengesIfNeeded()
            invalidateFriendshipSnapshots()
            fetchBlockedPlayers()
            if enablesAppSideEffects {
                self.syncRemoteStorage()
            }
            #if MAIN_APP || TESTING
            // OGS re-sends every superchat still on to a new connection. The
            // conversations it replays were asked for above, with the
            // authentication; a superchat it doesn't re-send ended unseen.
            if let accountID = superchatAccountID {
                superchatStore?.connectionAuthenticating(
                    superchatConnection, accountID: accountID, endTime: superchatEndTimer)
            }
            #endif
        case "user/jwt":
            // OGS rotates this token independently of the account identity.
            // Keep it for the next natural socket authentication without
            // disturbing the live connection or its game/chat subscriptions.
            if let update = data as? OGSWebsocketJWTUpdate,
               var config = preferences[.ogsUIConfig],
               update.authenticatedUserID == config.user.id {
                config.userJwt = update.userJwt
                preferences[.ogsUIConfig] = config
            }
        case "net/pong":
            if let data = data as? [String: Any],
               let clientTime = numericJSONDouble(data["client"]),
               let serverTime = numericJSONDouble(data["server"]) {
                let now = currentTime() * 1_000
                let latency = now - clientTime
                let drift = (now - latency / 2) - serverTime
                if latency.isFinite, drift.isFinite {
                    ogsWebsocket.latency = latency
                    ogsWebsocket.drift = drift
                    hasFreshServerClockSample = true
                    #if MAIN_APP || TESTING
                    superchatStore?.connectionAnsweredPing(superchatConnection)
                    #endif
                    if let activeLiveAutomatchEntry {
                        reconsiderOrphanRealtimeGameStartedNotifications(
                            for: activeLiveAutomatchEntry
                        )
                    }
                }
            }
        case "active_game":
            if let activeGameData = data as? [String: Any] {
                if let gameID = positiveInteger(activeGameData["id"]) {
                    if activeGameData["phase"] as? String
                        == OGSGamePhase.finished.rawValue {
                        recordCompletedRealtimeGame(gameID)
                    }
                }
                updateActiveGames(withShortGameData: activeGameData)
            }
        case "notification":
            if let notification = data as? [String: Any] {
                handleAutomatchGameLifecycleNotification(notification)
                handleFriendshipNotification(notification)
            }
        case "ui-push":
            if let data = data as? [String: Any] {
                if let event = data["event"] as? String {
                    if event == "challenge-list-updated" {
                        self.loadOverview()
                    } else if event == "update-friend-list" {
                        invalidateFriendshipSnapshots()
                    }
                }
            }
        case "itc":
            // "Inter tab communication": OGS relays it to the account's other
            // connections, whatever client sent it (Goban ServerToClient.ts).
            // After a block changes, the web client sends `update-blocks`
            // (BlockPlayer.ts, cached.ts); OGS itself pushes nothing.
            if (data as? [String: Any])?["event"] as? String == "update-blocks" {
                fetchBlockedPlayers()
            }
        case "automatch/entry":
            if let data = data as? [String: Any] {
                if let automatchEntry = OGSAutomatchEntry(data) {
                    var mergedEntry = automatchEntry
                    if mergedEntry.creationTimestamp == nil {
                        mergedEntry.creationTimestamp = self
                            .autoMatchEntryById[automatchEntry.uuid]?
                            .creationTimestamp
                    }
                    self.autoMatchEntryById[automatchEntry.uuid] = mergedEntry
                    if !mergedEntry.isCorrespondence {
                        self.reconsiderOrphanRealtimeGameStartedNotifications(
                            for: mergedEntry
                        )
                    }
                    self.automatchIDsAwaitingReplay.remove(automatchEntry.uuid)
                    self.unconfirmedAutomatchEntryIDs.remove(automatchEntry.uuid)
                    self.automatchIDsPendingReconciliation.remove(
                        automatchEntry.uuid
                    )
                    self.publishAutomatchLifecycleEvent(
                        .entry(uuid: automatchEntry.uuid)
                    )
                }
            }
        case "automatch/available/add":
            guard wantsAutomatchAvailability,
                  let payload = data as? [String: Any],
                  let entry = OGSAutomatchAvailableEntry(payload) else {
                break
            }
            automatchAvailableEntryByID[entry.uuid] = entry
        case "automatch/available/remove":
            guard wantsAutomatchAvailability else { break }
            let uuid = data as? String
                ?? (data as? [String: Any])?["uuid"] as? String
            if let uuid {
                automatchAvailableEntryByID.removeValue(forKey: uuid)
            }
        case "automatch/cancel":
            if let payload = data as? [String: Any] {
                if let uuid = payload["uuid"] as? String {
                    let removedCount = self.autoMatchEntryById.removeValue(
                        forKey: uuid
                    ) == nil ? 0 : 1
                    if self.locallyRequestedLiveAutomatch?.uuid == uuid {
                        self.locallyRequestedLiveAutomatch = nil
                    }
                    self.localAutomatchSubmissionTimingByUUID.removeValue(
                        forKey: uuid
                    )
                    self.automatchIDsAwaitingReplay.remove(uuid)
                    self.unconfirmedAutomatchEntryIDs.remove(uuid)
                    self.automatchIDsPendingReconciliation.remove(uuid)
                    self.publishAutomatchLifecycleEvent(
                        .cancelled(uuid: uuid, removedCount: removedCount)
                    )
                } else if payload["uuid"] is NSNull {
                    let removedCount = self.autoMatchEntryById.count
                    self.autoMatchEntryById.removeAll()
                    self.locallyRequestedLiveAutomatch = nil
                    self.localAutomatchSubmissionTimingByUUID.removeAll()
                    self.automatchIDsAwaitingReplay.removeAll()
                    self.unconfirmedAutomatchEntryIDs.removeAll()
                    self.automatchIDsPendingReconciliation.removeAll()
                    self.publishAutomatchLifecycleEvent(
                        .cancelled(uuid: nil, removedCount: removedCount)
                    )
                }
            }
        case "automatch/start":
            if let uuid = (data as? [String: Any] ?? [:])["uuid"] as? String {
                self.autoMatchEntryById.removeValue(forKey: uuid)
                let search = self.locallyRequestedLiveAutomatch
                let requestedLocally = search?.uuid == uuid
                let gameID = (data as? [String: Any])?["game_id"] as? Int
                if requestedLocally {
                    self.locallyRequestedLiveAutomatch = nil
                }
                self.localAutomatchSubmissionTimingByUUID.removeValue(
                    forKey: uuid
                )
                self.automatchIDsAwaitingReplay.remove(uuid)
                self.unconfirmedAutomatchEntryIDs.remove(uuid)
                self.automatchIDsPendingReconciliation.remove(uuid)
                self.publishAutomatchLifecycleEvent(
                    .started(
                        uuid: uuid,
                        gameID: gameID,
                        requestedLocally: requestedLocally
                    )
                )
                if requestedLocally, let gameID, gameID > 0 { search?.found?(gameID) }
            }
        case "private-message":
            if let messageData = data as? [String: Any] {
                let decoder = DictionaryDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                if let message = try? decoder.decode(OGSPrivateMessage.self, from: messageData) {
                    self.handlePrivateMessage(message)
                }
            }
        case "private-superchat":
            if let superchatConfig = data as? [String: Any] {
                self.handleSuperchat(config: superchatConfig)
            }
        case "chat-message":
            if let messageData = data as? [String: Any] {
                if let message = try? self.dictionaryDecoder.decode(OGSChatMessage.self, from: messageData) {
                    print(message)
                }
            }
        case "gamelist-count":
            if let gamesCount = data as? [String: Int?] {
                self.sitewiseLiveGamesCount = gamesCount[TimeControlSpeed.live.rawValue, default: nil]
                self.sitewiseCorrespondenceGamesCount = gamesCount[TimeControlSpeed.correspondence.rawValue, default: nil]
            }
        case "seekgraph/global":
            onSeekGraphEvent(data: data)
        case "remote_storage/update":
            processRemoteStorageUpdate(data: data)
        case "remote_storage/sync_complete":
            finishRemoteStorageSync()
        case _ where eventName.starts(with: "game/"):
            let components = eventName.split(separator: "/")
            if components.count == 3, let ogsGameId = Int(components[1]) {
                let gameEvent = String(components[2])
                self.onWebsocketServerGameEvent(ogsGameId: ogsGameId, eventName: gameEvent, data: data)
            }
        case "surround/socketAuthenticationAnswered":
            #if MAIN_APP || TESTING
            // OGS's answer to this connection's authenticate starts its
            // re-send deadline, or closes its wait (OGSWebsocket).
            if let answer = data as? OGSWebsocketAuthenticationAnswer,
               let accountID = superchatAccountID, answer.userID == accountID {
                superchatStore?.connectionAnswered(superchatConnection, accountID: accountID, answer.outcome)
            }
            #endif
        default:
            break
        }
    }
    
    /// Publishes the active games again after an event that can change who
    /// must act with no clock event after it: a game's snapshot; whether it
    /// is played, scored or over; the stones each player accepted; and the
    /// stones marked dead. As after a clock event, the lists sort again, and
    /// what reads who must act, such as the Activity bar, reads the game anew.
    private func republishActiveGame(_ game: Game, id: Int) {
        guard activeGames[id] != nil else { return }
        activeGames[id] = game
    }

    private func onWebsocketServerGameEvent(ogsGameId: Int, eventName: String, data: Any?) {
        guard let connectedGame = self.connectedGames[ogsGameId] else {
            return
        }
        
        switch eventName {
        case "gamedata":
            guard let gameData = data as? [String: Any] else {
                print("Invalid gamedata shape for game \(ogsGameId)")
                return
            }
            do {
                var ogsGame = try dictionaryDecoder.decode(OGSGame.self, from: gameData)
                // A snapshot's clock stands as of the last move. As for a clock
                // event, take off the time since then before the game shows it,
                // unless the game is over, whose clock stays as it ended.
                if ogsGame.outcome == nil {
                    ogsGame.clock.calculateTimeLeft(
                        with: ogsGame.timeControl.system,
                        serverTimeOffset: self.drift - self.latency,
                        pauseControl: ogsGame.pauseControl
                    )
                }
                let connectionWasAway = gamesAwaitingAutoResignReset.remove(ogsGameId) != nil
                if connectionWasAway {
                    connectedGame.clearAllAutoResign()
                }
                connectedGame.gameData = ogsGame
                let missingPlayers = connectedGame.unresolvedRengoPlayerIDs
                unresolvedRengoPlayersAfterSnapshot[ogsGameId] = missingPlayers.isEmpty
                    ? nil : missingPlayers
                // The board is authoritative even when optional roster metadata
                // is incomplete. Finish transport recovery so later move gaps
                // can recover independently of these missing player records.
                finishGameResynchronization(gameID: ogsGameId)
                if let pending = pendingMoveSubmissions[ogsGameId],
                   pending.waitingForSnapshot || connectedGame.currentPosition.lastMoveNumber != pending.fromMoveNumber {
                    pendingMoveSubmissions[ogsGameId] = nil
                }
                if self.activeGames[ogsGameId] != nil {
                    preferences[.latestOGSOverviewOutdated] = true
                }
                if connectionWasAway, ogsGame.phase == .finished {
                    // It ended meanwhile, perhaps without an `active_game` event.
                    endActiveGame(ogsGameId)
                } else {
                    republishActiveGame(connectedGame, id: ogsGameId)
                }
                failConditionalMoveSubmissionIfStale(
                    gameID: ogsGameId,
                    game: connectedGame
                )
                authoritativeGameSnapshots.send(connectedGame)
            } catch {
                print("Error decoding gamedata for game \(ogsGameId): \(error)")
            }
        case "move":
            // A newly connected game always receives an authoritative
            // `gamedata` snapshot. Incremental events that arrive before it
            // cannot be applied safely, and reconnecting cannot repair a
            // snapshot that this client is unable to decode.
            guard connectedGame.gameData != nil else {
                return
            }
            guard let movedata = data as? [String: Any],
                  let moveNumber = movedata["move_number"] as? Int,
                  moveNumber == connectedGame.currentPosition.lastMoveNumber + 1,
                  let move = movedata["move"] as? [Any],
                  move.count >= 2,
                  let column = move[0] as? Int,
                  let row = move[1] as? Int else {
                requestGameResynchronization(
                    gameID: ogsGameId,
                    reason: "missing or out-of-sequence move data"
                )
                return
            }
            do {
                try connectedGame.makeMove(
                    move: column == -1 ? .pass : .placeStone(row, column)
                )
                finishSubmittedMove(gameID: ogsGameId)
            } catch {
                requestGameResynchronization(
                    gameID: ogsGameId,
                    reason: "move application failed"
                )
                return
            }
            if move.count > 4, let playerUpdate = move[4] as? [String: Any] {
                let update = try? dictionaryDecoder.decode(
                    OGSMoveExtra.self,
                    from: playerUpdate
                ).playerUpdate
                connectedGame.clearAutoResign(droppedIn: update)
                if !connectedGame.rengo || update?.rengoTeams != nil {
                    connectedGame.latestPlayerUpdate = update
                } else {
                    connectedGame.latestPlayerUpdate = nil
                }
            } else {
                connectedGame.latestPlayerUpdate = nil
            }

            resynchronizeRengoPlayersIfNeeded(gameID: ogsGameId, game: connectedGame)

            if let _ = self.activeGames[ogsGameId] {
                preferences[.latestOGSOverviewOutdated] = true
            }
            failConditionalMoveSubmissionIfStale(
                gameID: ogsGameId,
                game: connectedGame
            )
        case "clock":
            if let clockdata = data as? [String: Any] {
                do {
                    var clock = try dictionaryDecoder.decode(OGSClock.self, from: clockdata)
                    clock.keepAutoResign(from: connectedGame.clock)
                    if let pauseControl = clock.pauseControl {
                        connectedGame.pauseControl = pauseControl
                    }
                    if let timeControlSystem = connectedGame.gameData?.timeControl.system {
                        clock.calculateTimeLeft(with: timeControlSystem, serverTimeOffset: self.drift - self.latency, pauseControl: connectedGame.pauseControl)
                    }
                    // One assignment, after the pause state: `$clock`
                    // observers such as the voice countdown see only the
                    // finished clock, never the raw decoded one.
                    connectedGame.clock = clock
                    if let _ = self.activeGames[ogsGameId] {
                        // Trigger active games publisher to re-sort if necessary
                        self.activeGames[ogsGameId] = connectedGame
                    }
                } catch {
                    print(ogsGameId, error)
                    print(clockdata)
                }
            }
        case "undo_accepted":
            failConditionalMoveSubmission(
                gameID: ogsGameId,
                with: OGSServiceError.conditionalMovesUpdateInterrupted
            )
            connectedGame.clearConditionalMoves()
            guard let undoRequest = connectedGame.undoRequest else {
                requestGameResynchronization(
                    gameID: ogsGameId,
                    reason: "undo accepted without a matching request"
                )
                return
            }
            let moveCount = OGSUndoRequest.positiveMoveCount(from: data) ?? undoRequest.moveCount
            connectedGame.undoLastMoves(count: moveCount)
            finishSubmittedMove(gameID: ogsGameId)
        case "undo_requested":
            if let data, let undoRequest = OGSUndoRequest(payload: data) {
                connectedGame.undoRequest = undoRequest
            } else {
                print("Invalid undo request for game \(ogsGameId): \(data ?? "")")
            }
        case "undo_canceled":
            connectedGame.undoRequest = nil
        case "removed_stones":
            if let removedStoneData = data as? [String: Any] {
                if let removedString = removedStoneData["all_removed"] as? String {
                    connectedGame.setRemovedStones(removedString: removedString)
                    republishActiveGame(connectedGame, id: ogsGameId)
                }
            }
        case "removed_stones_accepted":
            if let removedStoneAcceptedData = data as? [String: Any] {
                if let playerId = removedStoneAcceptedData["player_id"] as? Int, let color = connectedGame.stoneColor(ofPlayerWithId: playerId),
                   let stones = removedStoneAcceptedData["stones"] as? String {
                    connectedGame.removedStonesAccepted[color] = BoardPosition.points(fromPositionString: stones)
                    republishActiveGame(connectedGame, id: ogsGameId)
                }
            }
        case "phase":
            if let phase = OGSGamePhase(rawValue: data as? String ?? "") {
                connectedGame.gamePhase = phase
                if phase != .play { finishSubmittedMove(gameID: ogsGameId) }
                failConditionalMoveSubmissionIfStale(
                    gameID: ogsGameId,
                    game: connectedGame
                )
                if let _ = self.activeGames[ogsGameId] {
                    preferences[.latestOGSOverviewOutdated] = true
                }
                republishActiveGame(connectedGame, id: ogsGameId)
                authoritativeGamePhases.send((game: connectedGame, phase: phase))
            }
        case "conditional_moves":
            guard let currentUserID = user?.id,
                  connectedGame.isUserPlaying,
                  !(connectedGame.rengo),
                  let payload = data as? [String: Any] else {
                return
            }
            do {
                let update = try OGSConditionalMovesUpdate(payload: payload)
                if !connectedGame.applyConditionalMoves(
                    update,
                    expectedOwnerID: currentUserID
                ) {
                    print("Ignoring invalid conditional moves for game \(ogsGameId)")
                } else {
                    finishConditionalMoveSubmissionIfAcknowledged(
                        gameID: ogsGameId,
                        game: connectedGame
                    )
                }
            } catch {
                print("Error parsing conditional moves for game \(ogsGameId): \(error)")
            }
        case "auto_resign":
            if let autoResignData = data as? [String: Any] {
                if let playerId = autoResignData["player_id"] as? Int, let expiration = autoResignData["expiration"] as? Double {
                    connectedGame.setAutoResign(
                        playerId: playerId,
                        time: expiration // / 1000 + (serverTimeOffset)
                        // serverTimeOffset = drift - latency
                    )
                }
            }
        case "clear_auto_resign":
            if let clearAutoResignData = data as? [String: Any] {
                if let playerId = clearAutoResignData["player_id"] as? Int {
                    connectedGame.clearAutoResign(playerId: playerId)
                }
            }
        case "chat":
            if let chatData = data as? [String: Any] {
                let decoder = DictionaryDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                if let chatLine = try? decoder.decode(OGSChatLine.self, from: chatData) {
                    connectedGame.addChatLine(chatLine)
                }
            }
        case "reset-chats":
            // One can be on its way as the chat is turned off. No line comes
            // after it.
            if connectedWithChat[ogsGameId] == true {
                connectedGame.resetChats()
            }
        case "player_update":
            if let update = data as? [String: Any] {
                let decoder = DictionaryDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                if let playerUpdate = try? decoder.decode(OGSPlayerUpdate.self, from: update) {
                    connectedGame.clearAutoResign(droppedIn: playerUpdate)
                    guard !connectedGame.rengo || playerUpdate.rengoTeams != nil else { return }
                    connectedGame.latestPlayerUpdate = playerUpdate
                    resynchronizeRengoPlayersIfNeeded(gameID: ogsGameId, game: connectedGame)
                }
            }
        default:
            break
        }
    }
    
    var ogsUIConfig: OGSUIConfig? {
        get {
            return preferences[.ogsUIConfig]
        }
        set {
            let previousConfig = preferences[.ogsUIConfig]
            let accountIdentityChanged = newValue?.user.id != previousConfig?.user.id
            if accountIdentityChanged {
                migrateLegacyPrivateMessageReadMarkers(for: previousConfig?.user.id)
                if previousConfig == nil, newValue != nil {
                    // An unowned legacy marker cannot safely be assigned to a new login.
                    preferences.reset(.lastSeenPrivateMessageByOGSUserId)
                }
                if previousConfig != nil, newValue != nil {
                    // Direct switches do not go through logout(). Clear
                    // the old fallback too, or it will seed the new draft.
                    preferences.reset(.lastAutomatchEntry)
                    preferences.reset(.lastQuickMatchDraft)
                }
                // A fresh identity cannot reuse the previous player's widget,
                // game snapshot, registration or in-flight overview.
                forgetShownAccount()
                forgetStoredGames()
                if enablesAppSideEffects {
                    SurroundService.shared.unregisterDevice()
                }
            }

            // Login requests have just established a fresh cookie session, so
            // retaining those cookies is essential when switching identities.
            // Clearing the cookie jar belongs to logout (or the beginning of a
            // new login request), not to assigning the returned UI config.
            if newValue == nil {
                httpClient.cookieStorage?.removeCookies(since: Date.distantPast)
            }
            preferences[.ogsUIConfig] = newValue
            if accountIdentityChanged { resetRemoteStorage() }
            self.updateSessionId()
            checkLoginStatus()
            followBlockedPlayersAccount()
            if accountIdentityChanged {
                if enablesAppSideEffects {
                    WidgetCenter.shared.reloadAllTimelines()
                    #if MAIN_APP
                    UNUserNotificationCenter.current().removeAllDeliveredNotifications()
                    #endif
                }
                NotificationCenter.default.post(
                    name: Self.privateMessageAccountChanged,
                    object: preferences,
                    userInfo: ["source": privateMessageInstanceID]
                )
            }
            if accountIdentityChanged {
                // Reconnect after storing the config so the new socket sends
                // the matching JWT instead of authenticating anonymously or
                // with the previous account.
                ogsWebsocket.closeThenReconnect()
            }
            #if MAIN_APP
            if enablesAppSideEffects, OGSEnvironment.current.hasCompanionService,
               isLoggedIn, preferences[.notificationEnabled] == true {
                SystemPlatformServices.shared.registerForRemoteNotifications()
            }
            #endif
        }
    }

    /// Another window has signed the account out, or somebody else in. The
    /// windows share the stored sign-in and OGS's cookies, so this one goes
    /// the same way at once. It resets nothing that is stored: the other
    /// window has seen to that, and a new sign-in may have stored more since.
    private func followStoredSignIn() {
        // It can be there already, by a sign-in of its own.
        guard user?.id != ogsUIConfig?.user.id else { return }
        forgetShownAccount()
        // Clear only this service's state. The new account may already
        // have synchronized its own settings in the shared store.
        unreadableSettingsDate = nil
        remoteStorageSync = .current
        cancelPreferredSettingChanges()
        preferredGameSettings.removeAll()
        checkLoginStatus()
        followBlockedPlayersAccount()
        ogsWebsocket.closeThenReconnect()
        loadOverview()
    }

    /// Forgets what this window has in memory of the account it shows, as
    /// another takes its place, or nobody. It comes before `user` changes, as
    /// the window's pages look here for their games then
    /// (`NavigationService.attach(_:)`), and before the socket reconnects.
    private func forgetShownAccount() {
        advanceAuthenticationGeneration()
        endOverviewLoad()
        resetPrivateMessageState()
        resetFriendships()
        resetBlockedPlayers()
        automatchAvailabilitySubscribed = false
        automatchAvailableEntryByID.removeAll()
        for item in popularityRequests.values { item.request.cancel() }
        popularityRequests.removeAll()
        quickMatchPopularityByOwner.removeAll()
        initialPopularity = .empty
        locallyRequestedLiveAutomatch = nil
        localAutomatchSubmissionTimingByUUID.removeAll()
        handledGameStartedNotificationIDs.removeAll()
        latestSocketAuthenticationTime = nil
        hasFreshServerClockSample = false
        socketAuthenticationGeneration = UUID()
        orphanRealtimeGameStartedNotificationsByID.removeAll()
        completedRealtimeGameIDsSinceAuthentication.removeAll()
        isReconcilingAutomatches = false
        automatchReconciliationGeneration = UUID()
        automatchIDsAwaitingReplay.removeAll()
        pendingRealtimeGameStartedNotifications = nil
        unconfirmedAutomatchEntryIDs.removeAll()
        automatchIDsPendingReconciliation.removeAll()
        autoMatchEntryById.removeAll()
        seekGraphConnected = false
        seekGraphAwaitingInitialSnapshot = false
        seekGraphReconnectRequiresSnapshot = false
        clearSeekGraphSnapshot()
        challengesReceived.removeAll()
        challengesSent.removeAll()
        waitingLiveGames = 0
        badgePlayerID = nil
        // An in-place account change is equivalent to destroying every
        // game controller in the official client. Remove intent before
        // the socket closes so its close/open cycle cannot repopulate
        // finished-game or chat subscriptions under the new identity.
        invalidateAllGameConnections()
        activeGames.removeAll()
        // The lists go with them, not a second later (`endActiveGame(_:)`).
        sortActiveGames(activeGames: activeGames.values)
        // OGS may have listed a private game for one of its players.
        sortedPublicGames.removeAll { $0.gameData?.private == true }
        publicGames = publicGames.filter { $0.value.gameData?.private != true }
        #if MAIN_APP || TESTING
        // The socket no longer speaks for the previous account, so its
        // wait can't show that a superchat ended. Ended before the
        // socket reconnects.
        superchatStore?.connectionEnded(superchatConnection)
        #endif
    }

    var uiConfigCancellable: AnyCancellable?
    func updateUIConfig() {
        if uiConfigCancellable == nil {
            uiConfigCancellable = self.fetchUIConfig().sink(
                receiveCompletion: { _ in
                    self.uiConfigCancellable = nil
                },
                receiveValue: { _ in }
            )
        }
    }
    
    func updateSessionId() {
        if let cookies = httpClient.cookieStorage?.cookies(for: environment.rootURL) {
            for cookie in cookies {
                if cookie.name == "sessionid" {
                    preferences[.ogsSessionId] = cookie.value
                }
                if cookie.name == "csrftoken" {
                    preferences[.ogsCsrfCookie] = cookie.value
                }
            }
        }
    }
    
    func login(username: String, password: String) -> AnyPublisher<OGSUIConfig, Error> {
        let jsonDecoder = JSONDecoder()
        jsonDecoder.keyDecodingStrategy = .convertFromSnakeCase
        // A login attempt is an authentication boundary. Clearing the old
        // identity up front avoids leaving the UI and WebSocket authenticated
        // as one account after the REST credentials for that account are gone.
        self.ogsUIConfig = nil
        self.preferences.reset(.ogsSessionId)
        self.preferences.reset(.ogsCsrfCookie)
        return Future<Data, Error> { promise in
            self.httpClient.session.request("\(self.ogsRoot)/api/v0/login",
                method: .post,
                parameters: ["username": username, "password": password],
                encoder: JSONParameterEncoder.default
            ).validate().responseData { response in
                switch response.result {
                case .success:
                    promise(.success(response.value!))
                case .failure(let error):
                    promise(.failure(error))
                }
            }
        }.decode(type: OGSUIConfig.self, decoder: jsonDecoder).receive(on: RunLoop.main).map({ config in
            self.ogsUIConfig = config
            self.loadOverview()
            return config
        }).eraseToAnyPublisher()
    }
    
    #if DEBUG && OGS_BETA && MAIN_APP && targetEnvironment(simulator)
    var acceptsBetaSimulatorLoginCredentials: Bool { environment == .beta }

    /// The ordinary readiness flag only records a local send. This opt-in
    /// simulator probe requires the server's authenticated identity callback.
    func verifyBetaSimulatorSocketIdentity(username: String, completion: @escaping (Bool) -> Void) {
        guard environment == .beta, let config = ogsUIConfig,
              config.user.username == username, config.user.anonymous == false,
              let jwt = config.userJwt, !jwt.isEmpty, ogsWebsocket.opened else {
            completion(false)
            return
        }
        let userID = config.user.id
        ogsWebsocket.emit(command: "authenticate", data: ["jwt": jwt]) { response, error in
            guard error == nil, let identity = response as? [String: Any] else {
                completion(false)
                return
            }
            completion(identity["id"] as? Int == userID && identity["username"] as? String == username)
        }
    }
    #endif

    func logout() {
        if ogsUIConfig == nil {
            // Also invalidate requests made while establishing a session.
            advanceAuthenticationGeneration()
            endOverviewLoad()
            forgetStoredGames()
            if enablesAppSideEffects { SurroundService.shared.unregisterDevice() }
            resetRemoteStorage()
        }
        self.ogsUIConfig = nil

        preferences.reset(.ogsSessionId)
        preferences.reset(.ogsCsrfCookie)
        preferences.reset(.lastSeenChatIdByOGSGameId)
        preferences.reset(.lastAutomatchEntry)
        preferences.reset(.lastQuickMatchDraft)
        preferences.reset(.lastSeenPrivateMessageByOGSUserId)
        FinishedGameCache.shared.clear()
        if enablesAppSideEffects {
            // On a Mac's desktop they stand beside the app's window.
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Empties what the app and its extensions store of an account's games.
    private func forgetStoredGames() {
        preferences[.overviewLogin] = UUID().uuidString
        preferences.reset(.latestOGSOverview)
        preferences.reset(.latestOGSOverviewTime)
        preferences.reset(.latestOGSOverviewOutdated)
        preferences.reset(.cachedOGSGames)
    }
    
    func fetchUIConfig() -> AnyPublisher<OGSUIConfig, Error> {
        let jsonDecoder = JSONDecoder()
        jsonDecoder.keyDecodingStrategy = .convertFromSnakeCase
        // Stored after a sign-out, the answer would bring that account's
        // sign-in back, and the socket would use it.
        let account = requestAccount
        return Future<Data, Error> { promise in
            self.httpClient.session.request("\(self.ogsRoot)/api/v1/ui/config").validate().responseData { response in
                switch response.result {
                case .success:
                    promise(.success(response.value!))
                case .failure(let error):
                    promise(.failure(error))
                }
            }
        }.decode(type: OGSUIConfig.self, decoder: jsonDecoder).receive(on: RunLoop.main).tryMap({ config in
            guard self.requestAccount == account else {
                throw OGSServiceError.staleAuthenticationContext
            }
            if config.user.anonymous == false {
                self.ogsUIConfig = config
            }
            return config
        }).eraseToAnyPublisher()
    }
    
    private func checkLoginStatus() {
        isLoggedIn = {
            if let ogsUIConfig = self.ogsUIConfig {
                var hasCSRFToken = false
                var hasSessionId = false
                if let cookies = httpClient.cookieStorage?.cookies(for: environment.rootURL) {
                    for cookie in cookies {
                        if cookie.name == "csrftoken" {
                            hasCSRFToken = true
                        }
                        if cookie.name == "sessionid" {
                            hasSessionId = true
                        }
                    }
                }
                if (!hasCSRFToken && ogsUIConfig.csrfToken == nil) || (!hasSessionId && preferences[.ogsSessionId] == nil) {
                    return false
                }
                let domain = URL(string: ogsRoot)!.host!
                if let csrfToken = preferences[.ogsCsrfCookie] ?? ogsUIConfig.csrfToken {
                    if !hasCSRFToken {
                        if let cookie = HTTPCookie(properties: [
                            .name: "csrftoken",
                            .value: csrfToken,
                            .domain: domain,
                            .path: "/"
                        ]) {
                            httpClient.cookieStorage?.setCookie(cookie)
                            hasCSRFToken = true
                        }
                    }
                }
                if let sessionId = preferences[.ogsSessionId] {
                    if !hasSessionId {
                        if let cookie = HTTPCookie(properties: [
                            .name: "sessionid",
                            .value: sessionId,
                            .domain: domain,
                            .path: "/"
                        ]) {
                            httpClient.cookieStorage?.setCookie(cookie)
                            hasSessionId = true
                        }
                    }
                }
                return hasCSRFToken && hasSessionId
            }
            return false
        }()
        if isLoggedIn {
            user = self.ogsUIConfig?.user
            if let user = user {
                self.cachedUserIds.insert(user.id)
                self.cachedUsersById[user.id] = user
            }
        } else {
            user = nil
        }
        #if MAIN_APP || TESTING
        refreshSuperchatMirror()
        #endif
    }
    
    /// Loads one profile without changing the logged-in user or shared game state.
    /// Each subscriber owns its request, so leaving a profile cancels its HTTP work.
    func fetchPlayerProfile(playerId: Int) -> AnyPublisher<OGSPlayerProfile, Error> {
        Deferred { () -> AnyPublisher<OGSPlayerProfile, Error> in
            guard playerId > 0 else {
                return Fail<OGSPlayerProfile, Error>(error: OGSServiceError.invalidJSON)
                    .eraseToAnyPublisher()
            }

            if let profiles = self.playerProfilesById {
                guard let profile = profiles[playerId], profile.id == playerId else {
                    return Fail<OGSPlayerProfile, Error>(error: OGSServiceError.invalidJSON)
                        .eraseToAnyPublisher()
                }
                if self.friendshipByPlayerID[playerId] == nil,
                   let friendship = profile.friendship {
                    self.applyFriendship(friendship, user: profile.user)
                }
                if self.friendship(for: playerId) != nil {
                    self.friendshipLastRefresh[playerId] = self.friendshipRefreshTime()
                }
                return Just(profile)
                    .setFailureType(to: Error.self)
                    .eraseToAnyPublisher()
            }

            let requestAuthenticationGeneration = self.authenticationGeneration
            let friendshipRevision = self.friendshipRevisions[playerId, default: 0]
            let refreshGeneration = self.friendshipRefreshGeneration
            self.friendshipLastRefresh.removeValue(forKey: playerId)
            let friendshipReadOrder = self.nextFriendshipReadOrder()
            let friendshipRequestID = UUID()
            self.friendshipProfileRequestIDs[playerId] = friendshipRequestID
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase

            return self.httpClient.session.request(
                "\(self.ogsRoot)/api/v1/players/\(playerId)/full"
            )
                .validate()
                .publishData()
                .tryMap { response in
                    guard self.authenticationGeneration == requestAuthenticationGeneration else {
                        throw OGSServiceError.staleAuthenticationContext
                    }
                    let data = try response.result.get()
                    guard let profile = try? decoder.decode(OGSPlayerProfile.self, from: data),
                          profile.id == playerId else {
                        throw OGSServiceError.invalidJSON
                    }
                    // Empty friend/invitation lists cannot resolve an outgoing
                    // request. A full response can fill that missing fact while
                    // preserving the newer lists' negative membership result.
                    let resolvesOutgoingState =
                        (profile.friendship == OGSProfileFriendship.none || profile.friendship == .requestSent)
                        && (self.friendship(for: playerId) == OGSProfileFriendship.none
                            || self.friendship(for: playerId) == .requestSent)
                        && self.friendshipOutgoingReadOrders[playerId, default: 0] <= friendshipReadOrder
                    let newerListExcludesRelationship =
                        (profile.friendship == .friends
                            && self.friendshipAbsentFriendsReadOrders[playerId, default: 0] > friendshipReadOrder)
                        || (profile.friendship == .requestReceived
                            && self.friendshipAbsentInvitationsReadOrders[playerId, default: 0] > friendshipReadOrder)
                    if self.isLoggedIn, profile.id != self.user?.id,
                       !newerListExcludesRelationship,
                       self.friendshipRevisions[playerId, default: 0] == friendshipRevision,
                       (self.friendshipAppliedReadOrders[playerId, default: 0] <= friendshipReadOrder
                            || resolvesOutgoingState),
                       self.friendshipProfileRequestIDs[playerId] == friendshipRequestID,
                       !self.friendshipActionPlayerIDs.contains(playerId),
                       let friendship = profile.friendship {
                        self.applyFriendship(friendship, user: profile.user)
                        self.friendshipAppliedReadOrders[playerId] = max(
                            self.friendshipAppliedReadOrders[playerId, default: 0], friendshipReadOrder
                        )
                        self.friendshipOutgoingReadOrders[playerId] = friendshipReadOrder
                        if self.friendshipRefreshGeneration == refreshGeneration {
                            self.friendshipLastRefresh[playerId] = self.friendshipRefreshTime()
                        }
                    }
                    return profile
                }
                .eraseToAnyPublisher()
        }
        .eraseToAnyPublisher()
    }

    /// Keeps profile thumbnails lazy without acquiring realtime connections.
    func profileActiveGames(from profile: OGSPlayerProfile) -> ProfileActiveGames? {
        guard let entries = profile.activeGames else { return nil }
        return ProfileActiveGames(playerID: profile.id, entries: entries, service: self)
    }

    func knownProfileGame(gameID: Int) -> Game? {
        desiredGameConnections[gameID]?.game
            ?? connectedGames[gameID]
            ?? activeGames[gameID]
            ?? publicGames[gameID]
    }

    /// The app's own copy of a game, with its data, for a page that opens it
    /// by its number: the known model (`knownProfileGame(gameID:)`), or else
    /// a finished one that its notification saved, or the stored overview's.
    /// Nil where OGS has to be asked.
    ///
    /// The known model is the one that the game's connection keeps, whatever
    /// copy a page brings. So it takes a stored copy that says more: the end
    /// of a game that the app was suspended with in play, and everything of
    /// one whose data has not come.
    func gameAtHand(gameID: Int) -> Game? {
        let ended = finishedGameFromNotification(gameID: gameID)
        guard let known = knownProfileGame(gameID: gameID) else {
            return ended ?? cachedOverviewGame(gameID: gameID)
        }
        if let ended, known.gameData?.phase != .finished {
            take(ended, into: known)
        } else if known.gameData == nil, known.gamePhase != .finished,
                  let listed = cachedOverviewGame(gameID: gameID) {
            take(listed, into: known)
        }
        return known.gameData == nil ? nil : known
    }

    /// Gives a known game the data of a stored copy, as an overview that lists
    /// it does (`processOverview(overview:)`). What waits for a snapshot from
    /// the socket, such as a game that recovers its connection, still waits.
    private func take(_ stored: Game, into known: Game) {
        guard let gameID = known.ogsID, var gameData = stored.gameData else { return }
        if gameData.phase != .finished {
            gameData.clock.calculateTimeLeft(
                with: gameData.timeControl.system,
                serverTimeOffset: serverTimeOffset,
                pauseControl: gameData.pauseControl
            )
        }
        known.gameData = gameData
        if stored.historyAnnulled == true { known.historyAnnulled = true }
        if gameData.phase == .finished {
            endActiveGame(gameID)
        } else {
            republishActiveGame(known, id: gameID)
        }
    }

    func fetchPlayerInfo(userIds: [Int]) -> AnyPublisher<[OGSUser], Error> {
        guard userIds.count > 0 else {
            return Just([OGSUser]()).setFailureType(to: Error.self).eraseToAnyPublisher()
        }
        print("Fetching player info: \(userIds)")
        return Future<[OGSUser], Error> { promise in
            self.httpClient.session.request(
                "\(self.ogsRoot)/termination-api/players",
                parameters: ["ids": userIds.map { String($0) }.joined(separator: ".")]
            ).validate().responseJSON { response in
                switch response.result {
                case .success:
                    let decoder = DictionaryDecoder()
                    decoder.keyDecodingStrategy = .convertFromSnakeCase
                    if let usersData = response.value as? [[String: Any]] {
                        do {
                            let users = try usersData.map { try decoder.decode(OGSUser.self, from: $0) }
                            promise(.success(users))
                        } catch {
                            promise(.failure(OGSServiceError.invalidJSON))
                        }
                    } else {
                        promise(.failure(OGSServiceError.invalidJSON))
                    }
                case .failure(let error):
                    print(error)
                    promise(.failure(error))
                }
            }
        }.eraseToAnyPublisher()
    }
    
    private var playerInfoFetchingCancellable: AnyCancellable?
    func fetchCachedPlayersIfNecessary() {
        guard playerInfoFetchingCancellable == nil else {
            DispatchQueue.main.asyncAfter(deadline: DispatchTime.now().advanced(by: .seconds(1))) {
                self.fetchCachedPlayersIfNecessary()
            }
            return
        }
        let userIdsToFetch = Array(cachedUserIds.subtracting(Set(cachedUsersById.keys)))
        self.performFetchCachedPlayers(withIds: userIdsToFetch)
    }
    
    func performFetchCachedPlayers(withIds ids: [Int]) {
        guard ids.count > 0 else {
            return
        }
        let userIdsBatch = ids.count > 100 ? Array(ids[0..<100]) : ids
        let remainingIds = Array(ids[userIdsBatch.count...])
        playerInfoFetchingCancellable = self.fetchPlayerInfo(userIds: userIdsBatch).receive(on: RunLoop.main).sink(
            receiveCompletion: { _ in
                DispatchQueue.main.async {
                    self.playerInfoFetchingCancellable = nil
                    if remainingIds.count > 0 {
                        self.performFetchCachedPlayers(withIds: remainingIds)
                    }
                }
            },
            receiveValue: { users in
                var cachedUsersById = self.cachedUsersById
                for user in users {
                    cachedUsersById[user.id] = user
                }
                self.cachedUsersById = cachedUsersById
                print("Cached users: ", cachedUsersById.keys)
            })
    }
    
    func processOverview(overview: [String: Any]) {
        if let activeGames = overview["active_games"] as? [[String: Any]] {
            let previouslyActiveGameIDs = Set(self.activeGames.keys)
            var newActiveGames = [Int:Game]()
            let decoder = DictionaryDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            for gameData in activeGames {
                if let gameId = gameData["id"] as? Int {
                    let candidate = self.activeGames[gameId]
                        ?? self.desiredGameConnections[gameId]?.game
                        ?? self.createGame(fromShortGameData: gameData)
                    if let candidate {
                        newActiveGames[gameId] = self.connect(
                            to: candidate,
                            withChat: true,
                            owner: .activeGames
                        )
                    }
                    if let gameData = gameData["json"] as? [String: Any] {
                        if var ogsGame = try? decoder.decode(OGSGame.self, from: gameData) {
                            // Finish the clock before the game stores it, as
                            // a socket snapshot does: observers such as the
                            // voice countdown see only the time left now.
                            ogsGame.clock.calculateTimeLeft(with: ogsGame.timeControl.system, serverTimeOffset: self.serverTimeOffset, pauseControl: ogsGame.pauseControl)
                            newActiveGames[gameId]?.gameData = ogsGame
                        }
                    }
                }
            }
            self.activeGames = newActiveGames
            for gameID in previouslyActiveGameIDs.subtracting(Set(newActiveGames.keys)) {
                releaseConnection(gameID: gameID, owner: .activeGames)
            }
            self.sortActiveGames(activeGames: self.activeGames.values)
            if let lastSeenChatIdByOGSGameId = preferences[.lastSeenChatIdByOGSGameId] {
                var lastSeenChatIdByOGSGameId = lastSeenChatIdByOGSGameId
                var toBeRemovedOGSIds = [Int]()
                for ogsId in lastSeenChatIdByOGSGameId.keys {
                    if newActiveGames[ogsId] == nil {
                        toBeRemovedOGSIds.append(ogsId)
                    }
                }
                for ogsId in toBeRemovedOGSIds {
                    lastSeenChatIdByOGSGameId.removeValue(forKey: ogsId)
                }
                if toBeRemovedOGSIds.count > 0 {
                    preferences[.lastSeenChatIdByOGSGameId] = lastSeenChatIdByOGSGameId
                }
            }
        }
        if let challenges = overview["challenges"] as? [[String: Any]] {
            let decoder = DictionaryDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            var challengesSent = [OGSDirectChallenge]()
            var challengesReceived = [OGSDirectChallenge]()
            for challengeData in challenges {
                do {
                    let challenge = try decoder.decode(OGSDirectChallenge.self, from: challengeData)
                    if challenge.challenged == nil {
                        // These will be processed in seekgraph
                        continue
                    }
                    if challenge.challenger?.id == self.user?.id {
                        challengesSent.append(challenge)
                    } else {
                        challengesReceived.append(challenge)
                    }
                } catch {
                    print("Error: ", error)
                }
            }
            self.challengesReceived = challengesReceived
            self.challengesSent = challengesSent
        }
    }
    
    private var overviewLoadingCancellable: AnyCancellable?
    private var overviewRequestID: UUID?
    private var overviewCompletions: [() -> Void] = []

    /// A new load supersedes the network request. Each scene still gets
    /// its completion, including a background task waiting to end.
    private func endOverviewLoad() {
        guard overviewRequestID != nil else { return }
        let completions = overviewCompletions
        overviewCompletions.removeAll()
        overviewRequestID = nil
        overviewLoadingCancellable = nil
        isLoadingOverview = false
        DispatchQueue.main.async { completions.forEach { $0() } }
    }

    private func fetchOverviewDirectlyFromOGS() -> AnyPublisher<[String: Any], Error> {
        Future<[String: Any], Error> { promise in
            self.httpClient.session.request("\(self.ogsRoot)/api/v1/ui/overview").validate().responseData { response in
                switch response.result {
                case .success:
                    guard let responseValue = response.value,
                          let data = try? JSONSerialization.jsonObject(with: responseValue) as? [String: Any] else {
                        promise(.failure(OGSServiceError.invalidJSON))
                        return
                    }
                    promise(.success(data))
                case .failure(let error):
                    promise(.failure(error))
                }
            }
        }.eraseToAnyPublisher()
    }

    private func applyOverview(_ overviewValue: [String: Any]) {
        if let overviewData = try? JSONSerialization.data(withJSONObject: overviewValue) {
            preferences.updateLatestOGSOverview(overviewData: overviewData)
            if enablesAppSideEffects {
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
        processOverview(overview: overviewValue)
        appliedOverviewCount += 1
    }

    /// Direct, error-propagating overview refresh used by live integration tests.
    ///
    /// This bypasses the private Surround backend, applies the returned
    /// overview to the service, and caches it only in the injected preferences.
    /// Unlike the UI-oriented `loadOverview`, a failed request remains
    /// observable so cleanup cannot mistake an unavailable OGS backend for an
    /// empty artifact list.
    func refreshOverviewFromOGS() -> AnyPublisher<Void, Error> {
        let account = requestAccount
        return fetchOverviewDirectlyFromOGS()
            .receive(on: RunLoop.main)
            .tryMap { overview in
                guard self.requestAccount == account else {
                    throw OGSServiceError.staleAuthenticationContext
                }
                self.applyOverview(overview)
            }
            .eraseToAnyPublisher()
    }

    func loadOverview(allowsCache: Bool = false, finishCallback: (() -> ())? = nil) {
        guard isLoggedIn else {
            finishCallback?()
            return
        }
        
        self.fetchFriends()
        self.fetchBlockedPlayers()
        
        let requestID = UUID()
        let account = requestAccount
        overviewRequestID = requestID
        if let finishCallback { overviewCompletions.append(finishCallback) }
        isLoadingOverview = true
        let overviewPublisher: AnyPublisher<[String: Any], Error>
        if usesSurroundOverviewService {
            overviewPublisher = SurroundService.shared.getOGSOverview(allowsCache: allowsCache)
                .catch { _ -> AnyPublisher<[String: Any], Error> in
                    guard self.requestAccount == account else {
                        return Fail(error: OGSServiceError.staleAuthenticationContext).eraseToAnyPublisher()
                    }
                    return self.fetchOverviewDirectlyFromOGS()
                }
                .eraseToAnyPublisher()
        } else {
            overviewPublisher = fetchOverviewDirectlyFromOGS()
        }

        // After a sign-out the answer lists that account's games, which the
        // next one, or a guest, doesn't take.
        overviewLoadingCancellable = overviewPublisher.receive(on: RunLoop.main).sink(receiveCompletion: { result in
            guard self.overviewRequestID == requestID else { return }
            self.endOverviewLoad()
            if case .failure(let error) = result {
                print(error)
                // Another window can have signed the account out for the same
                // reason, and somebody else in since.
                if let error = error as? AFError, case .responseValidationFailed(.unacceptableStatusCode(403)) = error,
                   self.requestAccount == account {
                    self.logout()
                }
            }
        }, receiveValue: { overviewValue in
            guard self.overviewRequestID == requestID, self.requestAccount == account else { return }
            self.applyOverview(overviewValue)
        })
    }
    
    /// Shows what the stored overview lists until OGS answers, for a launch.
    /// The widget, or an earlier version of the app, can have stored an earlier
    /// account's after its sign-out.
    func showStoredOverview() {
        guard let data = preferences[.latestOGSOverview],
              let overview = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              preferences.isAccountsOverview(overview) == true else { return }
        processOverview(overview: overview)
    }

    /// Reconstructs a game from the same cached overview snapshot used by the
    /// correspondence widget. This gives deep links an immediate offline path
    /// while the canonical active-game collection and REST detail are loading.
    func cachedOverviewGame(gameID: Int) -> Game? {
        guard gameID > 0,
              let overviewData = preferences[.latestOGSOverview],
              let overview = try? JSONSerialization.jsonObject(
                with: overviewData
              ) as? [String: Any],
              let activeGames = overview["active_games"] as? [[String: Any]] else {
            return nil
        }

        for activeGame in activeGames {
            guard let gameJSON = activeGame["json"] as? [String: Any],
                  gameJSON["game_id"] as? Int == gameID,
                  let ogsGame = try? dictionaryDecoder.decode(
                    OGSGame.self,
                    from: gameJSON
                  ) else {
                continue
            }
            return storedGame(ogsGame)
        }
        return nil
    }

    /// A game of the stored overview, or one that its notification saved, if
    /// the signed-in account plays in it. Anybody else has to ask OGS: the
    /// stores don't say whose games they hold, and a request that a
    /// notification's extension or the widget began before a sign-out can
    /// fill them again after it.
    ///
    /// The stored sign-in says who that is. `user` is still the earlier
    /// account while a change of account loads the window's pages again
    /// (`NavigationService.attach(_:)`).
    private func storedGame(_ ogsGame: OGSGame) -> Game? {
        guard isLoggedIn, let accountID = ogsUIConfig?.user.id else { return nil }
        let game = Game(ogsGame: ogsGame)
        game.ogs = self
        return game.stoneColor(ofPlayerWithId: accountID) == nil ? nil : game
    }

    /// A game that has just ended is in no overview. The notification that
    /// told of its end fetched it, for the board it shows, and saved it. One
    /// saved in play has moved on since, so only a finished one counts.
    private func finishedGameFromNotification(gameID: Int) -> Game? {
        guard let data = preferences[.cachedOGSGames]?[gameID],
              let gameJSON = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ogsGame = try? dictionaryDecoder.decode(OGSGame.self, from: gameJSON),
              ogsGame.gameId == gameID, ogsGame.phase == .finished,
              let game = storedGame(ogsGame) else {
            return nil
        }
        // Only a yes: a no would outlast an annulment that OGS tells later.
        if gameJSON["annulled"] as? Bool == true { game.historyAnnulled = true }
        return game
    }

    /// Fetches and decodes one game's REST detail without changing WebSocket
    /// connection state. If that game already has connection intent, enriches
    /// and returns its canonical model so WebSocket events and the caller
    /// continue observing the same object. The caller owns any subsequent
    /// connection intent. Each subscriber owns a request, so cancelling a
    /// destination's task or subscription also stops its HTTP transport.
    func getGameDetail(gameID: Int) -> AnyPublisher<Game, Error> {
        let requestAuthenticationGeneration = authenticationGeneration
        return Deferred {
            self.httpClient.session.request("\(self.ogsRoot)/api/v1/games/\(gameID)")
                .validate()
                .publishResponse(using: JSONResponseSerializer())
                .tryMap { response -> Game in
                    guard self.authenticationGeneration == requestAuthenticationGeneration else {
                        throw OGSServiceError.staleAuthenticationContext
                    }
                    guard let data = try response.result.get() as? [String: Any],
                          let gameData = data["gamedata"] as? [String: Any] else {
                        throw OGSServiceError.invalidJSON
                    }
                    let decoder = DictionaryDecoder()
                    decoder.keyDecodingStrategy = .convertFromSnakeCase
                    let ogsGame = try decoder.decode(OGSGame.self, from: gameData)
                    guard ogsGame.gameId == gameID else {
                        throw OGSServiceError.invalidJSON
                    }
                    let game: Game
                    if let existingGame = self.desiredGameConnections[gameID]?.game
                        ?? self.connectedGames[gameID] {
                        existingGame.ogsRawData = data
                        if existingGame.gameData == nil {
                            existingGame.gameData = ogsGame
                        }
                        game = existingGame
                    } else {
                        game = Game(ogsGame: ogsGame)
                        game.ogsRawData = data
                        game.ogs = self
                    }
                    return game
                }
        }.eraseToAnyPublisher()
    }

    /// Fetches one page of the given player's finished games.
    ///
    /// Hits OGS's `players/{id}/game_history` listing
    /// (most-recently-finished first), matching the official web client.
    /// Valid results carry their listing summaries without waiting for replay
    /// detail. Views can load optional boards through `FinishedGamePreviewLoader`.
    /// `hasNextPage` reflects the endpoint's `next` cursor.
    /// - Parameter reusing: already-built rows keyed by OGS game id. A game
    ///   present here is returned as-is instead of being rebuilt, so repeated
    ///   refreshes do not pile up duplicate `Game` objects (each of which owns
    ///   a board-position tree and a player-cache subscription).
    func fetchFinishedGames(
        playerId: Int,
        page: Int,
        pageSize: Int = 50,
        opponentId: Int? = nil,
        botGames: Bool = false,
        reusing existingGames: [Int: Game] = [:]
    ) -> AnyPublisher<(games: [Game], hasNextPage: Bool), Error> {
        Deferred { () -> AnyPublisher<(games: [Game], hasNextPage: Bool), Error> in
            guard playerId > 0, page > 0, pageSize > 0,
                  opponentId.map({ $0 > 0 }) ?? true else {
                return Fail(error: OGSServiceError.invalidJSON).eraseToAnyPublisher()
            }
            let offset = (page - 1).multipliedReportingOverflow(by: pageSize)
            guard !offset.overflow else {
                return Fail(error: OGSServiceError.invalidJSON).eraseToAnyPublisher()
            }
            if let snapshot = self.finishedGamesByPlayerId?[playerId] ?? self.finishedGamesSnapshot {
                let matchingGames = snapshot.filter { game in
                    guard game.stoneColor(ofPlayerWithId: playerId) != nil,
                          opponentId.map({ game.stoneColor(ofPlayerWithId: $0) != nil }) ?? true else {
                        return false
                    }
                    let hasBot = game.playerByOGSId.values.contains {
                        $0.isBot == true || $0.uiClass?.contains("bot") == true
                    }
                    return hasBot == botGames
                }
                let games = Array(matchingGames.dropFirst(offset.partialValue).prefix(pageSize))
                return Just((
                    games: games,
                    hasNextPage: offset.partialValue < matchingGames.count
                        && games.count < matchingGames.count - offset.partialValue
                ))
                .setFailureType(to: Error.self)
                .eraseToAnyPublisher()
            }

            let requestAuthenticationGeneration = self.authenticationGeneration
            var parameters: [String: Any] = [
                "bot_game": botGames ? "true" : "false",
                "ordering": "-ended",
                "page": page,
                "page_size": pageSize
            ]
            if let opponentId {
                parameters["opponent"] = opponentId
            }
            return self.httpClient.session.request(
                "\(self.ogsRoot)/api/v1/players/\(playerId)/game_history",
                parameters: parameters
            )
            .validate()
            .publishData()
            .tryMap { response in
                guard self.authenticationGeneration == requestAuthenticationGeneration else {
                    throw OGSServiceError.staleAuthenticationContext
                }
                let responseValue = try response.result.get()
                guard let data = try JSONSerialization.jsonObject(with: responseValue) as? [String: Any],
                      let results = data["results"] as? [Any] else {
                    throw OGSServiceError.invalidJSON
                }
                let hasNextPage = (data["next"] as? String) != nil
                var games = [Game]()
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                for entry in results {
                    guard var result = entry as? [String: Any],
                          let summaryData = try? JSONSerialization.data(withJSONObject: result),
                          let summary = try? decoder.decode(FinishedGameSummary.self, from: summaryData) else {
                        continue
                    }
                    if let existing = self.desiredGameConnections[summary.gameID]?.game
                        ?? self.connectedGames[summary.gameID]
                        ?? existingGames[summary.gameID] {
                        existing.historySummary = summary
                        Self.refreshHistoryListingPlayers(for: existing, from: result)
                        if let annulled = summary.annulled {
                            existing.historyAnnulled = annulled
                        }
                        games.append(existing)
                        continue
                    }
                    // History nests players; the overview-shaped constructor
                    // takes black and white at the top level.
                    if let players = result["players"] as? [String: Any] {
                        result["black"] = players["black"]
                        result["white"] = players["white"]
                    }
                    if let game = self.createGame(fromShortGameData: result) {
                        game.historySummary = summary
                        game.historyAnnulled = summary.annulled
                        games.append(game)
                    }
                }
                return (games: games, hasNextPage: hasNextPage)
            }
            .eraseToAnyPublisher()
        }
        .eraseToAnyPublisher()
    }

    private static func refreshHistoryListingPlayers(for game: Game, from data: [String: Any]) {
        guard let players = data["players"] as? [String: Any] else { return }
        let decoder = DictionaryDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let black = players["black"] as? [String: Any],
           var player = try? decoder.decode(OGSUser.self, from: black) {
            if player.id == game.blackPlayer?.id, player.acceptedStones == nil {
                player.acceptedStones = game.blackPlayer?.acceptedStones
            }
            game.blackPlayer = player
        }
        if let white = players["white"] as? [String: Any],
           var player = try? decoder.decode(OGSUser.self, from: white) {
            if player.id == game.whitePlayer?.id, player.acceptedStones == nil {
                player.acceptedStones = game.whitePlayer?.acceptedStones
            }
            game.whitePlayer = player
        }
    }

    /// Enriches one history preview without coupling it to the other rows.
    func loadFinishedGamePreview(for game: Game) -> AnyPublisher<Void, Error> {
        let requestAuthenticationGeneration = authenticationGeneration
        return Deferred { () -> AnyPublisher<Void, Error> in
            guard self.authenticationGeneration == requestAuthenticationGeneration else {
                return Fail(error: OGSServiceError.staleAuthenticationContext).eraseToAnyPublisher()
            }
            guard let gameID = game.ogsID, gameID > 0 else {
                return Fail(error: OGSServiceError.invalidJSON).eraseToAnyPublisher()
            }
            if game.hasCompleteFinishedGameDetail {
                game.historyDetailState = .ready
                return Just(()).setFailureType(to: Error.self).eraseToAnyPublisher()
            }
            return self.loadFinishedGameData(gameID: gameID)
                .receive(on: RunLoop.main)
                .tryMap { detail in
                    guard self.authenticationGeneration == requestAuthenticationGeneration else {
                        throw OGSServiceError.staleAuthenticationContext
                    }
                    guard detail.ogsGame.phase == .finished,
                          detail.ogsGame.width == game.width, detail.ogsGame.height == game.height else {
                        throw OGSServiceError.invalidJSON
                    }
                    let preview = Game(ogsGame: detail.ogsGame)
                    preview.ogsRawData = detail.rawData
                    guard let finalPosition = preview.finishedHistoryPosition else {
                        throw OGSServiceError.invalidJSON
                    }
                    if game.gameData != nil || self.desiredGameConnections[gameID] != nil
                        || self.connectedGames[gameID] != nil {
                        // A history thumbnail must not change a live or selected
                        // replay position, analysis branch, or draft.
                        game.historyPreviewPosition = finalPosition
                    } else {
                        Self.applyFinishedGameDetail(detail, to: game)
                    }
                    game.historyDetailState = .ready
                    return ()
                }
                .eraseToAnyPublisher()
        }
        .eraseToAnyPublisher()
    }

    /// Fetches a history page and fills every row with full game detail before
    /// emitting it. Detail requests are bounded so a page cannot turn into an
    /// unrestrained request burst, and the original server ordering is retained
    /// even when individual requests finish out of order.
    ///
    /// This strict batch API fails if any detail is unavailable. Presentation
    /// uses `fetchFinishedGames` with independent optional preview requests.
    func fetchHydratedFinishedGames(
        playerId: Int,
        page: Int,
        pageSize: Int,
        opponentId: Int? = nil,
        botGames: Bool = false,
        reusing existingGames: [Int: Game] = [:],
        maximumConcurrentDetailRequests: Int = 4
    ) -> AnyPublisher<(games: [Game], hasNextPage: Bool), Error> {
        let requestAuthenticationGeneration = authenticationGeneration
        return fetchFinishedGames(
            playerId: playerId,
            page: page,
            pageSize: pageSize,
            opponentId: opponentId,
            botGames: botGames,
            reusing: existingGames
        )
        .flatMap { page in
            Self.loadingFinishedGameDetails(
                for: page.games,
                maximumConcurrentRequests: maximumConcurrentDetailRequests,
                loadDetail: { self.loadFinishedGameData(gameID: $0) }
            )
            .receive(on: RunLoop.main)
            .tryMap { loadedGames in
                guard self.authenticationGeneration == requestAuthenticationGeneration else {
                    throw OGSServiceError.staleAuthenticationContext
                }
                for loadedGame in loadedGames {
                    if let detail = loadedGame.detail {
                        Self.applyFinishedGameDetail(detail, to: loadedGame.game)
                    }
                }
                return (
                    games: loadedGames.map { $0.game },
                    hasNextPage: page.hasNextPage
                )
            }
        }
        .eraseToAnyPublisher()
    }

    /// Loads detail without mutating the games, then emits the complete ordered
    /// set at once. Keeping this seam pure makes bounded concurrency and atomic
    /// page publication deterministic to test.
    static func loadingFinishedGameDetails(
        for games: [Game],
        maximumConcurrentRequests: Int,
        loadDetail: @escaping (Int) -> AnyPublisher<FinishedGameDetail, Error>
    ) -> AnyPublisher<[(game: Game, detail: FinishedGameDetail?)], Error> {
        let indexedGames = games.enumerated().map { (offset: $0.offset, game: $0.element) }
        return indexedGames.publisher
            .setFailureType(to: Error.self)
            .flatMap(maxPublishers: .max(max(1, maximumConcurrentRequests))) { indexedGame
                -> AnyPublisher<(offset: Int, game: Game, detail: FinishedGameDetail?), Error> in
                if let gameData = indexedGame.game.gameData,
                   gameData.phase == .finished,
                   let outcome = gameData.outcome,
                   !outcome.isEmpty,
                   gameData.winner != nil,
                   indexedGame.game.ogsRawData != nil {
                    return Just((
                        offset: indexedGame.offset,
                        game: indexedGame.game,
                        detail: nil
                    ))
                    .setFailureType(to: Error.self)
                    .eraseToAnyPublisher()
                }
                guard let gameID = indexedGame.game.ogsID else {
                    return Fail(error: OGSServiceError.invalidJSON)
                        .eraseToAnyPublisher()
                }
                return loadDetail(gameID)
                    .map { detail in
                        (
                            offset: indexedGame.offset,
                            game: indexedGame.game,
                            detail: Optional(detail)
                        )
                    }
                    .eraseToAnyPublisher()
            }
            .collect()
            .map { loadedGames in
                loadedGames
                    .sorted { $0.offset < $1.offset }
                    .map { (game: $0.game, detail: $0.detail) }
            }
            .eraseToAnyPublisher()
    }

    /// Replays detail before restoring the fresher player/rank values supplied
    /// by the history listing, so archived player updates cannot replace them.
    static func applyFinishedGameDetail(_ detail: FinishedGameDetail, to game: Game) {
        var listedPlayersByID: [Int: OGSUser] = [:]
        for player in [game.blackPlayer, game.whitePlayer].compactMap({ $0 }) {
            listedPlayersByID[player.id] = player
        }
        var rawData = detail.rawData
        if let listedAnnulled = game.historyAnnulled {
            // A newly fetched listing can postdate the cached game detail.
            rawData["annulled"] = listedAnnulled
        }
        game.ogsRawData = rawData
        game.gameData = detail.ogsGame
        var players = game.playerByOGSId
        for player in listedPlayersByID.values {
            players[player.id] = player
        }
        game.playerByOGSId = players
        // Replay can change the active player IDs, particularly in Rengo.
        // Restore metadata by identity without undoing those player changes.
        if let id = game.blackPlayer?.id, let player = listedPlayersByID[id] {
            game.blackPlayer = player
        }
        if let id = game.whitePlayer?.id, let player = listedPlayersByID[id] {
            game.whitePlayer = player
        }
    }

    /// Appends history pages without allowing mutable page boundaries to
    /// introduce duplicate SwiftUI identities. The first instance wins so a
    /// row that already contains replayed detail remains canonical.
    static func mergingFinishedGames(_ existing: [Game], with incoming: [Game]) -> [Game] {
        var seenGameIDs = Set<Int>()
        return (existing + incoming).filter { game in
            guard let gameID = game.ogsID else {
                return false
            }
            return seenGameIDs.insert(gameID).inserted
        }
    }

    /// Loads full game detail for a finished game, cache-first, without
    /// connecting to the realtime socket.
    ///
    /// On a cache miss the raw `/api/v1/games/{id}` JSON is persisted to
    /// `FinishedGameCache` so revisiting the game (and re-rendering its final
    /// board) is instant and offline-capable. Like `getGameDetail`, this does
    /// not change websocket state; this variant additionally uses the cache and
    /// is meant for list thumbnails.
    ///
    /// Returns the decoded game *and* the raw endpoint payload. Callers should
    /// apply both to their `Game` (`ogsRawData` as well as `gameData`), so that
    /// opening the game's detail view later finds it already populated instead
    /// of issuing a second request through `getGameDetail`.
    ///
    /// The decode/file read happens on `queue` rather than the caller's thread,
    /// so a cache hit does not parse JSON on the main thread. Applying the
    /// decoded detail to an observable `Game` remains the caller's job.
    ///
    /// Cancel previews on the main thread to serialize cancellation with
    /// request setup.
    func loadFinishedGameData(gameID: Int, on queue: DispatchQueue = .global(qos: .userInitiated)) -> AnyPublisher<FinishedGameDetail, Error> {
        let decode: (Data) -> FinishedGameDetail? = { data in
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let gameData = json["gamedata"] as? [String: Any] else {
                return nil
            }
            let decoder = DictionaryDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            // Reject an entry that decodes but describes a different game, so a
            // stale or corrupt cache file cannot render as the wrong game.
            guard let ogsGame = try? decoder.decode(OGSGame.self, from: gameData),
                  ogsGame.gameId == gameID else {
                return nil
            }
            return FinishedGameDetail(
                ogsGame: ogsGame,
                rawData: FinishedGameCache.sanitized(json)
            )
        }

        // Captured before the request starts: a sign-out while it is in flight
        // bumps the generation, and the late response is then not written back.
        let generation = FinishedGameCache.shared.currentGeneration
        let requestAuthenticationGeneration = authenticationGeneration

        let cacheLookup = Deferred {
            Future<FinishedGameDetail?, Error> { promise in
                guard let cached = FinishedGameCache.shared.data(forGameID: gameID) else {
                    promise(.success(nil))
                    return
                }
                promise(.success(decode(cached)))
            }
        }.subscribe(on: queue)

        // `Deferred` matters: a bare `Future` runs its closure when it is
        // *created*, which would fire this request on every cache hit too.
        let fetchFromOGS = Deferred { () -> AnyPublisher<FinishedGameDetail, Error> in
            guard self.authenticationGeneration == requestAuthenticationGeneration else {
                return Fail(error: OGSServiceError.staleAuthenticationContext).eraseToAnyPublisher()
            }
            if let retryNotBefore = self.finishedGamePreviewCooldown.retryNotBefore {
                return Fail(error: FinishedGamePreviewRateLimitError(retryNotBefore: retryNotBefore))
                    .eraseToAnyPublisher()
            }
            let request = self.httpClient.session.request("\(self.ogsRoot)/api/v1/games/\(gameID)").validate()
            return Future<FinishedGameDetail, Error> { promise in
                request.responseData(queue: queue) { response in
                    guard !request.isCancelled else {
                        promise(.failure(AFError.explicitlyCancelled))
                        return
                    }
                    guard self.authenticationGeneration == requestAuthenticationGeneration else {
                        promise(.failure(OGSServiceError.staleAuthenticationContext))
                        return
                    }
                    switch response.result {
                    case .success:
                        guard let responseValue = response.value, let decoded = decode(responseValue) else {
                            promise(.failure(OGSServiceError.invalidJSON))
                            return
                        }
                        if let sanitizedData = try? JSONSerialization.data(withJSONObject: decoded.rawData) {
                            FinishedGameCache.shared.store(sanitizedData, forGameID: gameID, ifGeneration: generation)
                        }
                        promise(.success(decoded))
                    case .failure(let error):
                        if response.response?.statusCode == 429 {
                            let retryNotBefore = self.finishedGamePreviewCooldown.record(
                                retryAfter: response.response?.value(forHTTPHeaderField: "Retry-After")
                            )
                            promise(.failure(FinishedGamePreviewRateLimitError(retryNotBefore: retryNotBefore)))
                            return
                        }
                        promise(.failure(error))
                    }
                }
            }
            .handleEvents(receiveCancel: { request.cancel() })
            .eraseToAnyPublisher()
        }

        return cacheLookup
            // A preview loader can cancel while flatMap is setting up the
            // request, before it holds the inner subscription to cancel.
            // Use the same queue as the loaders so setup finishes first.
            .receive(on: DispatchQueue.main)
            .flatMap { cached -> AnyPublisher<FinishedGameDetail, Error> in
                if let cached {
                    return Just(cached).setFailureType(to: Error.self).eraseToAnyPublisher()
                }
                return fetchFromOGS.eraseToAnyPublisher()
            }
            .tryMap { detail in
                guard self.authenticationGeneration == requestAuthenticationGeneration else {
                    throw OGSServiceError.staleAuthenticationContext
                }
                return detail
            }
            .eraseToAnyPublisher()
    }

    var gameDetailCancellable = [Int: AnyCancellable]()
    func updateDetailsOfConnectedGame(game: Game) {
        guard let gameId = game.ogsID,
              desiredGameConnections[gameId]?.game === game,
              gameDetailCancellable[gameId] == nil else {
            return
        }
        gameDetailCancellable[gameId] = self.getGameDetail(gameID: gameId).receive(on: RunLoop.main).sink(
            receiveCompletion: { [weak self] _ in
                self?.gameDetailCancellable.removeValue(forKey: gameId)
            },
            receiveValue: { [weak self, weak game] detail in
                guard let self,
                      let game,
                      self.desiredGameConnections[gameId]?.game === game else {
                    return
                }
                game.ogsRawData = detail.ogsRawData
                if game.gameData == nil {
                    game.gameData = detail.gameData
                }
            }
        )
    }
    
    /// One of the user's games is over: it leaves the active games. A page
    /// that shows it keeps it, by a connection of its own.
    private func endActiveGame(_ gameID: Int) {
        guard activeGames[gameID] != nil else { return }
        activeGames.removeValue(forKey: gameID)
        releaseConnection(gameID: gameID, owner: .activeGames)
        // Keep the presentation projections in lockstep with the source
        // dictionary. History reloads as soon as `activeGames` changes;
        // waiting for the one-second batching observer would leave the
        // finished game in an active section during that handoff.
        sortActiveGames(activeGames: activeGames.values)
    }

    func updateActiveGames(withShortGameData gameData: [String: Any]) {
        if let gameId = gameData["id"] as? Int {
            if gameData["phase"] as? String == OGSGamePhase.finished.rawValue {
                let finishingGame = self.activeGames[gameId]
                    ?? self.desiredGameConnections[gameId]?.game
                    ?? self.connectedGames[gameId]
                failConditionalMoveSubmission(
                    gameID: gameId,
                    with: OGSServiceError.conditionalMovesUpdateInterrupted
                )
                finishingGame?.gamePhase = .finished
                endActiveGame(gameId)
                return
            }
            if let game = self.activeGames[gameId] {
                // Trigger $activeGames publisher
                self.activeGames[gameId] = game
            } else {
                if let game = self.createGame(fromShortGameData: gameData) {
                    self.activeGames[gameId] = self.connect(
                        to: game,
                        owner: .activeGames
                    )
                }
            }
        }
    }

    private func handleAutomatchGameLifecycleNotification(
        _ notification: [String: Any]
    ) {
        switch notification["type"] as? String {
        case "gameStarted":
            cancelLiveAutomatchForGameStartedNotification(notification)
        case "gameEnded":
            if let gameID = realtimeGameNotificationGameID(notification) {
                recordCompletedRealtimeGame(gameID)
            }
        default:
            break
        }
    }

    /// Match the official Quick Match client: a new non-correspondence game
    /// retires the current live automatch even when that game started outside
    /// this screen, such as by accepting a direct challenge. During an
    /// authenticated replay, however, defer the decision until the bounded
    /// reconciliation window has also observed matching completion events.
    private func cancelLiveAutomatchForGameStartedNotification(
        _ notification: [String: Any]
    ) {
        let notificationID = gameStartedNotificationID(notification)
        if let notificationID,
           handledGameStartedNotificationIDs.contains(notificationID) {
            return
        }

        guard notification["speed"] as? String
                != TimeControlSpeed.correspondence.rawValue else {
            if let notificationID {
                handledGameStartedNotificationIDs.insert(notificationID)
            }
            return
        }

        if let notificationID,
           queueRealtimeGameStartedNotificationIfReconciling(
            notification,
            id: notificationID
           ) {
            return
        }

        // An unidentifiable notification inside authenticated replay cannot be
        // correlated with a completion or safely deduplicated. Ignore it rather
        // than applying historical server state to a restored search. A local
        // confirmation reconciliation has no notification replay and must not
        // suppress a genuine start arriving at the same time.
        guard !isReplayingAutomatchNotifications else { return }

        if let activeLiveAutomatchEntry {
            let start = realtimeGameStartedNotification(notification)
            switch gameStartedDisposition(
                start,
                relativeTo: activeLiveAutomatchEntry
            ) {
            case .cancelAutomatch:
                if let notificationID {
                    handledGameStartedNotificationIDs.insert(notificationID)
                }
                cancelAutomatch(entry: activeLiveAutomatchEntry)
            case .ignore:
                if let notificationID {
                    handledGameStartedNotificationIDs.insert(notificationID)
                }
            case .awaitMoreEvidence:
                if let notificationID {
                    retainOrphanRealtimeGameStartedNotification(
                        start,
                        id: notificationID
                    )
                    handledGameStartedNotificationIDs.insert(notificationID)
                }
            }
            return
        }

        if let notificationID {
            retainOrphanRealtimeGameStartedNotification(
                realtimeGameStartedNotification(notification),
                id: notificationID
            )
            handledGameStartedNotificationIDs.insert(notificationID)
        }
    }

    private func queueRealtimeGameStartedNotificationIfReconciling(
        _ notification: [String: Any],
        id notificationID: String
    ) -> Bool {
        guard isReconcilingAutomatches,
              var pending = pendingRealtimeGameStartedNotifications,
              pending.reconciliationGeneration
                == automatchReconciliationGeneration else {
            return false
        }
        pending.startsByID[notificationID] =
            realtimeGameStartedNotification(notification)
        pendingRealtimeGameStartedNotifications = pending
        return true
    }

    private var isReplayingAutomatchNotifications: Bool {
        guard isReconcilingAutomatches,
              let pending = pendingRealtimeGameStartedNotifications else {
            return false
        }
        return pending.reconciliationGeneration
            == automatchReconciliationGeneration
    }

    private func recordCompletedRealtimeGame(_ gameID: Int) {
        if latestSocketAuthenticationTime != nil {
            completedRealtimeGameIDsSinceAuthentication.insert(gameID)
        }
        orphanRealtimeGameStartedNotificationsByID =
            orphanRealtimeGameStartedNotificationsByID.filter {
                $0.value.start.gameID != gameID
            }
        guard var pending = pendingRealtimeGameStartedNotifications,
              pending.reconciliationGeneration
                == automatchReconciliationGeneration else {
            return
        }
        pending.completedGameIDs.insert(gameID)
        pendingRealtimeGameStartedNotifications = pending
    }

    private func resolvePendingRealtimeGameStartedNotifications(
        for reconciliationGeneration: UUID
    ) {
        guard let pending = pendingRealtimeGameStartedNotifications,
              pending.reconciliationGeneration == reconciliationGeneration
        else {
            return
        }

        pendingRealtimeGameStartedNotifications = nil
        handledGameStartedNotificationIDs.formUnion(pending.startsByID.keys)

        guard let activeLiveAutomatchEntry else {
            for (notificationID, start) in pending.startsByID {
                guard start.gameID.map({
                    !pending.completedGameIDs.contains($0)
                }) ?? true else {
                    continue
                }
                retainOrphanRealtimeGameStartedNotification(
                    start,
                    id: notificationID
                )
            }
            return
        }

        var inconclusiveStarts =
            [String: PendingRealtimeGameStartedNotification]()
        let shouldCancel = pending.startsByID.contains {
            notificationID, start in
            if let gameID = start.gameID {
                if pending.completedGameIDs.contains(gameID) {
                    return false
                }
            }

            // Server timestamps share one timebase, so their relative order is
            // stronger evidence than device-clock recency or active-game
            // membership. Missing ordering remains conservative during replay.
            let applies = gameStartAppliesToAutomatch(
                start,
                entry: activeLiveAutomatchEntry
            )
            if applies == nil {
                inconclusiveStarts[notificationID] = start
            }
            return applies == true
        }

        if shouldCancel {
            cancelAutomatch(entry: activeLiveAutomatchEntry)
        } else {
            for (notificationID, start) in inconclusiveStarts {
                retainOrphanRealtimeGameStartedNotification(
                    start,
                    id: notificationID
                )
            }
        }
    }

    private func realtimeGameStartedNotification(
        _ notification: [String: Any]
    ) -> PendingRealtimeGameStartedNotification {
        PendingRealtimeGameStartedNotification(
            gameID: realtimeGameNotificationGameID(notification),
            timestamp: realtimeGameNotificationTimestamp(notification),
            receivedAtClientTime: currentTime()
        )
    }

    private func retainOrphanRealtimeGameStartedNotification(
        _ start: PendingRealtimeGameStartedNotification,
        id notificationID: String
    ) {
        // Without a game ID and server start timestamp, a later entry cannot
        // establish safe ordering and completion precedence. Keep these only
        // within an authenticated connection.
        guard latestSocketAuthenticationTime != nil,
              start.gameID != nil,
              start.timestamp != nil else {
            return
        }
        pruneOrphanRealtimeGameStartedNotifications()
        orphanRealtimeGameStartedNotificationsByID[notificationID] =
            OrphanRealtimeGameStartedNotification(
                start: start,
                socketAuthenticationGeneration:
                    socketAuthenticationGeneration
            )

        let overflow =
            orphanRealtimeGameStartedNotificationsByID.count
            - OrphanRealtimeGameStartedNotification.maximumCount
        if overflow > 0 {
            let oldestIDs = orphanRealtimeGameStartedNotificationsByID
                .sorted {
                    $0.value.start.receivedAtClientTime
                        < $1.value.start.receivedAtClientTime
                }
                .prefix(overflow)
                .map(\.key)
            for id in oldestIDs {
                orphanRealtimeGameStartedNotificationsByID.removeValue(
                    forKey: id
                )
            }
        }
    }

    private func reconsiderOrphanRealtimeGameStartedNotifications(
        for entry: OGSAutomatchEntry
    ) {
        pruneOrphanRealtimeGameStartedNotifications()
        var consumedIDs = Set<String>()
        var shouldCancel = false

        for (notificationID, orphan) in
            orphanRealtimeGameStartedNotificationsByID {
            if let gameID = orphan.start.gameID,
               completedRealtimeGameIDsSinceAuthentication.contains(gameID) {
                consumedIDs.insert(notificationID)
                continue
            }
            switch gameStartedDisposition(
                orphan.start,
                relativeTo: entry
            ) {
            case .cancelAutomatch:
                consumedIDs.insert(notificationID)
                shouldCancel = true
            case .ignore:
                consumedIDs.insert(notificationID)
            case .awaitMoreEvidence:
                continue
            }
        }

        for notificationID in consumedIDs {
            orphanRealtimeGameStartedNotificationsByID.removeValue(
                forKey: notificationID
            )
        }
        if shouldCancel {
            cancelAutomatch(entry: entry)
        }
    }

    private func pruneOrphanRealtimeGameStartedNotifications() {
        let now = currentTime()
        orphanRealtimeGameStartedNotificationsByID =
            orphanRealtimeGameStartedNotificationsByID.filter { orphan in
                guard orphan.value.socketAuthenticationGeneration
                        == socketAuthenticationGeneration else {
                    return false
                }
                let age = now - orphan.value.start.receivedAtClientTime
                return age >= 0
                    && age
                        <= OrphanRealtimeGameStartedNotification.maximumAge
            }
    }

    private func gameStartedDisposition(
        _ start: PendingRealtimeGameStartedNotification,
        relativeTo entry: OGSAutomatchEntry
    ) -> RealtimeGameStartedDisposition {
        if let gameID = start.gameID,
           completedRealtimeGameIDsSinceAuthentication.contains(gameID) {
            return .ignore
        }

        if let applies = gameStartAppliesToAutomatch(start, entry: entry) {
            return applies ? .cancelAutomatch : .ignore
        }

        // Preserve direct-challenge behavior for a timestamp-less live push
        // tied to a request submitted by this process. A timestamped push still
        // has to pass relative ordering or adjusted recency checks.
        if start.timestamp == nil {
            return locallyRequestedLiveAutomatch?.uuid == entry.uuid
                    || latestSocketAuthenticationTime == nil
                ? .cancelAutomatch
                : .ignore
        }

        // Outside the bounded replay window, use recency only as a fallback.
        // Authentication time is a client wall-clock value, so it is comparable
        // with a server notification only after a pong from this connection has
        // supplied the raw client-minus-server drift.
        guard hasFreshServerClockSample,
              let latestSocketAuthenticationTime else {
            return .awaitMoreEvidence
        }
        return gameStartedTimestampIsRecent(
            start.timestamp,
            sinceClientTimestamp: latestSocketAuthenticationTime
        ) ? .cancelAutomatch : .ignore
    }

    /// Returns whether a start is ordered at or after the automatch boundary.
    /// `nil` means the ordering cannot be established safely.
    private func gameStartAppliesToAutomatch(
        _ start: PendingRealtimeGameStartedNotification,
        entry: OGSAutomatchEntry
    ) -> Bool? {
        guard let startTimestamp = start.timestamp,
              let creationTimestamp = automatchCreationTimestamp(for: entry)
        else {
            return nil
        }
        return startTimestamp >= creationTimestamp
    }

    private func automatchCreationTimestamp(
        for entry: OGSAutomatchEntry
    ) -> TimeInterval? {
        if let serverEntryTimestamp = entry.creationTimestamp {
            return serverEntryTimestamp
        }
        guard let localTiming =
                localAutomatchSubmissionTimingByUUID[entry.uuid] else {
            return nil
        }
        if let serverTimestampAtSubmission =
                localTiming.serverTimestampAtSubmission {
            return serverTimestampAtSubmission
        }
        return serverTime(forClientTimestamp: localTiming.clientTimestamp)
    }

    private func currentServerTime() -> TimeInterval? {
        serverTime(forClientTimestamp: currentTime())
    }

    private func gameStartedTimestampIsRecent(
        _ timestamp: TimeInterval?,
        sinceClientTimestamp lowerBound: TimeInterval
    ) -> Bool {
        guard let timestamp,
              let lowerBoundServerTime = serverTime(
                forClientTimestamp: lowerBound
              ),
              let currentServerTime = currentServerTime() else {
            return false
        }
        let tolerance =
            PendingRealtimeGameStartedNotifications.recencyTolerance
        return timestamp >= lowerBoundServerTime - tolerance
            && timestamp <= currentServerTime + tolerance
    }

    private func serverTime(
        forClientTimestamp clientTimestamp: TimeInterval
    ) -> TimeInterval? {
        guard hasFreshServerClockSample else { return nil }
        return clientTimestamp - ogsWebsocket.drift / 1_000
    }

    private func realtimeGameNotificationGameID(
        _ notification: [String: Any]
    ) -> Int? {
        positiveInteger(notification["game_id"])
    }

    /// Notification IDs may also arrive as decimal strings.
    func positiveInteger(_ rawValue: Any?) -> Int? {
        if let value = rawValue as? String, let id = Int(value), id > 0 { return id }
        return Self.positiveJSONID(rawValue)
    }

    /// Foundation bridges true to 1. Only a positive, exactly representable
    /// JSON number can identify a challenge or game in these replies.
    private static func positiveJSONID(_ rawValue: Any?) -> Int? {
        guard let number = rawValue as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let id = Int(exactly: number), id > 0 else { return nil }
        return id
    }

    private func realtimeGameNotificationTimestamp(
        _ notification: [String: Any]
    ) -> TimeInterval? {
        for key in ["timestamp", "time"] {
            let rawValue: Double?
            if let number = notification[key] as? NSNumber,
               CFGetTypeID(number) != CFBooleanGetTypeID() {
                rawValue = number.doubleValue
            } else if let string = notification[key] as? String {
                rawValue = Double(string)
            } else {
                rawValue = nil
            }

            guard var timestamp = rawValue,
                  timestamp.isFinite,
                  timestamp > 0 else {
                continue
            }

            // OGS notifications have used both seconds and milliseconds. Be
            // tolerant of still-higher precision without accepting a future
            // seconds value as an ancient notification.
            while timestamp > 10_000_000_000 {
                timestamp /= 1_000
            }
            return timestamp
        }
        return nil
    }

    private func numericJSONDouble(_ rawValue: Any?) -> Double? {
        guard let number = rawValue as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else {
            return nil
        }
        return number.doubleValue
    }

    private func gameStartedNotificationID(
        _ notification: [String: Any]
    ) -> String? {
        if let identifier = notification["id"] as? String,
           !identifier.isEmpty {
            return identifier
        }
        if let identifier = notification["id"] as? NSNumber,
           CFGetTypeID(identifier) != CFBooleanGetTypeID() {
            return identifier.stringValue
        }
        return nil
    }
        
    func ensureConnect(thenExecute callback: (() -> ())? = nil) {
        if ogsWebsocket.opened {
            callback?()
            return
        }
        if let callback {
            ogsWebsocket.onConnectTasks.append(callback)
        }
        // If the socket is dead (e.g. a reconnect that got stuck), revive it so
        // the queued callbacks actually get a chance to run.
        ogsWebsocket.reconnectIfNeeded()
    }

    /// Starts a fresh connection attempt now, with the reconnect backoff
    /// reset (`OGSWebsocket.connect()`), for Retry and for a network that
    /// came back. It acts only while the socket waits in its reconnect loop:
    /// on an open socket `connect()` would swap the transport without
    /// `surround/socketClosed`, leaving game subscriptions stale, and during
    /// an attempt `connect()` started it would throw that attempt away.
    func retryConnection() {
        guard ogsWebsocket.status == .reconnecting else { return }
        ogsWebsocket.connect()
    }

    /// Invalidates all model and chat subscriptions owned by the previous
    /// authentication context. This must run before closing the socket.
    private func invalidateAllGameConnections() {
        pendingMoveSubmissions.removeAll()
        #if MAIN_APP || TESTING
        scoringSessions.removeAll()
        #endif
        failAllConditionalMoveSubmissions(
            with: OGSServiceError.conditionalMovesUpdateInterrupted
        )
        var invalidatedGameIDs = Set<ObjectIdentifier>()
        let invalidate: (Game) -> Void = { game in
            guard invalidatedGameIDs.insert(ObjectIdentifier(game)).inserted else {
                return
            }
            game.clearConditionalMoves()
            game.removeChatOfEarlierAccount()
        }
        desiredGameConnections.values.map(\.game).forEach(invalidate)
        connectedGames.values.forEach(invalidate)
        activeGames.values.forEach(invalidate)
        publicGames.values.forEach(invalidate)
        finishedGamesSnapshot?.forEach(invalidate)
        finishedGamesByPlayerId?.values.flatMap { $0 }.forEach(invalidate)

        desiredGameConnections.removeAll()
        locallyReservedVariationNumbersByGameID.removeAll()
        unresolvedRengoPlayersAfterSnapshot.removeAll()
        cancelAllGameResynchronizations()
        publicGameConnectionIDs.removeAll()
        publicGameQuery = nil
        publicGameLoad = .idle

        for cancellable in gameDetailCancellable.values {
            cancellable.cancel()
        }
        gameDetailCancellable.removeAll()

        for gameID in Array(connectedGames.keys) {
            disconnectActualGame(gameID: gameID)
        }
        connectedGames.removeAll()
        connectedWithChat.removeAll()
    }

    func disconnect(from game: Game, owner: GameConnectionOwner) {
        guard case .OGS(let ogsID) = game.ID else {
            return
        }

        releaseConnection(gameID: ogsID, owner: owner)
    }

    func releaseConnection(gameID: Int, owner: GameConnectionOwner) {
        guard var desired = desiredGameConnections[gameID],
              desired.chatByOwner.removeValue(forKey: owner) != nil else {
            return
        }

        // Remove intent before actual state. Any socket-open/authentication
        // callback that follows will then see the remaining owners, if any.
        if desired.chatByOwner.isEmpty {
            desiredGameConnections[gameID] = nil
            finishSubmittedMove(gameID: gameID)
            unresolvedRengoPlayersAfterSnapshot[gameID] = nil
            finishGameResynchronization(gameID: gameID)
            gameDetailCancellable.removeValue(forKey: gameID)?.cancel()
            disconnectActualGame(gameID: gameID)
        } else {
            desiredGameConnections[gameID] = desired
            // This also downgrades a chat subscription when its last chat owner
            // leaves while a board-only owner remains.
            connectIfReady(gameID: gameID)
        }
    }

    private func resynchronizeRengoPlayersIfNeeded(gameID: Int, game: Game) {
        let missingPlayers = game.unresolvedRengoPlayerIDs
        guard !missingPlayers.isEmpty else {
            unresolvedRengoPlayersAfterSnapshot[gameID] = nil
            return
        }
        // Reconnecting cannot supply metadata that the latest authoritative
        // snapshot itself omitted. Retry only for newly missing players, while
        // keeping this suppression separate from board/transport recovery.
        guard !missingPlayers.isSubset(
            of: unresolvedRengoPlayersAfterSnapshot[gameID] ?? []
        ) else {
            return
        }
        requestGameResynchronization(
            gameID: gameID,
            reason: "Rengo player update references missing players"
        )
    }

    /// Recovery for an unconfirmed scoring action must observe fresh gamedata,
    /// not retry a toggle against a potentially stale removed-stone set. The
    /// caller subscribes to the next snapshot before requesting this refresh.
    func refreshScoringState(game: Game) {
        guard let gameID = game.ogsID,
              desiredGameConnections[gameID]?.game === game else { return }
        // An explicit retry starts a new bounded recovery episode even when a
        // previous socket fallback never produced usable gamedata. Automatic
        // recovery keeps its coalescing limit until a valid snapshot arrives.
        finishGameResynchronization(gameID: gameID)
        requestGameResynchronization(
            gameID: gameID, reason: "scoring action needs an authoritative snapshot"
        )
    }

    /// Cached overviews and REST enrichment can also assign gameData. Only a
    /// decoded realtime gamedata snapshot settles explicit scoring recovery.
    func scoringSnapshots(game: Game) -> AnyPublisher<Void, Error> {
        authoritativeGameSnapshots.filter { $0 === game }
            .map { _ in () }.setFailureType(to: Error.self)
            .eraseToAnyPublisher()
    }

    /// Overview enrichment also assigns gamePhase. Only a decoded realtime
    /// phase event can settle scoring without a replacement gamedata snapshot.
    func scoringPhaseExits(game: Game) -> AnyPublisher<Void, Never> {
        authoritativeGamePhases
            .filter { $0.game === game && $0.phase != .stoneRemoval }
            .map { _ in () }.eraseToAnyPublisher()
    }

    /// Requests a fresh authoritative snapshot for one game without disturbing
    /// the shared WebSocket or any other game subscriptions. Duplicate recovery
    /// requests are coalesced until replacement `gamedata` arrives. A recovery
    /// episode can escalate to the shared socket only once; an incompatible
    /// snapshot therefore cannot create a reconnect loop.
    private func requestGameResynchronization(gameID: Int, reason: String) {
        guard let desiredConnection = desiredGameConnections[gameID],
              desiredConnection.game.gameData != nil,
              gameResynchronizationStates[gameID] == nil else {
            return
        }
        gameResynchronizationStates[gameID] = .awaitingTargetedSnapshot

        print("Resynchronizing game \(gameID): \(reason)")
        disconnectActualGame(gameID: gameID)
        connectIfReady(gameID: gameID)

        let timeout = DispatchWorkItem { [weak self] in
            guard let self,
                  self.gameResynchronizationStates[gameID] == .awaitingTargetedSnapshot else {
                return
            }
            print("Game resynchronization timed out for game \(gameID); reconnecting the socket")
            self.markPendingGameResynchronizationsAsEscalated()
            if self.ogsWebsocket.opened {
                self.ogsWebsocket.closeThenReconnect()
            } else {
                self.ogsWebsocket.reconnectIfNeeded()
            }
        }
        gameResynchronizationTimeouts[gameID] = timeout
        DispatchQueue.main.asyncAfter(
            deadline: .now() + gameResynchronizationTimeout,
            execute: timeout
        )
    }

    private func finishGameResynchronization(gameID: Int) {
        gameResynchronizationStates.removeValue(forKey: gameID)
        gameResynchronizationTimeouts.removeValue(forKey: gameID)?.cancel()
    }

    /// One shared reconnect already refreshes every desired game subscription.
    /// Promote every targeted recovery together and cancel their individual
    /// timers so one transport interruption cannot be multiplied by the number
    /// of public games on screen.
    private func markPendingGameResynchronizationsAsEscalated() {
        let targetedGameIDs = gameResynchronizationStates.compactMap { gameID, state in
            state == .awaitingTargetedSnapshot ? gameID : nil
        }
        for gameID in targetedGameIDs {
            gameResynchronizationStates[gameID] = .awaitingSharedSocketSnapshot
        }
        for timeout in gameResynchronizationTimeouts.values {
            timeout.cancel()
        }
        gameResynchronizationTimeouts.removeAll()
    }

    private func cancelAllGameResynchronizations() {
        gameResynchronizationStates.removeAll()
        for timeout in gameResynchronizationTimeouts.values {
            timeout.cancel()
        }
        gameResynchronizationTimeouts.removeAll()
    }

    private func disconnectActualGame(gameID: Int) {
        failConditionalMoveSubmission(
            gameID: gameID,
            with: OGSServiceError.conditionalMovesUpdateInterrupted
        )
        let connectedGame = connectedGames.removeValue(forKey: gameID)
        connectedGame?.chatConnectionEnded()
        let wasConnected = connectedGame != nil
        let wasConnectedWithChat = connectedWithChat.removeValue(forKey: gameID) ?? false
        if wasConnected { gamesAwaitingAutoResignReset.insert(gameID) }

        guard wasConnected, ogsWebsocket.opened else {
            return
        }
        ogsWebsocket.emit(command: "game/disconnect", data: ["game_id": gameID])
        if wasConnectedWithChat {
            ogsWebsocket.emit(command: "chat/part", data: ["channel": "game-\(gameID)"])
        }
    }
    
    func disconnectChat(from game: Game) {
        guard case .OGS(let ogsID) = game.ID else {
            return
        }

        self.ogsWebsocket.emit(command: "chat/part", data: ["channel": "game-\(ogsID)"])
    }
    
    func connectChat(in game: Game) {
        guard case .OGS(let ogsID) = game.ID else {
            return
        }
        
        self.ogsWebsocket.emit(command: "chat/join", data: ["channel": "game-\(ogsID)"])
    }
    
    /// The account that the socket is connected as, nil for a guest. Another
    /// window can have signed in with the next one already.
    var connectionAccountID: Int? {
        ogsWebsocket.authenticatedUserID.flatMap { $0 > 0 ? $0 : nil }
    }

    @discardableResult
    func connect(
        to game: Game,
        withChat: Bool = false,
        owner: GameConnectionOwner
    ) -> Game {
        guard case .OGS(let ogsID) = game.ID else {
            return game
        }

        if var desired = desiredGameConnections[ogsID] {
            desired.chatByOwner[owner] = (desired.chatByOwner[owner] ?? false) || withChat
            desiredGameConnections[ogsID] = desired
        } else {
            desiredGameConnections[ogsID] = DesiredGameConnection(
                game: game,
                chatByOwner: [owner: withChat]
            )
        }
        connectIfReady(gameID: ogsID)
        let canonicalGame = desiredGameConnections[ogsID]?.game ?? game
        // Other windows' models of this game hear the moves committed here.
        canonicalGame.joinLiveGames()
        // A game opened while the socket is down freezes at its known clock.
        freezeClockIfDisconnected(canonicalGame)
        return canonicalGame
    }

    /// One snapshot per game while the socket is not `.connected`. The 1 s
    /// timer and other updates may still change `game.clock` locally; every
    /// clock view reads this snapshot instead, so they all keep one value.
    /// It is taken once (when the socket leaves `.connected`, or when a game
    /// or its first clock appears while disconnected) and cleared on return.
    func freezeClockIfDisconnected(_ game: Game) {
        guard socketStatus != .connected, game.disconnectedClock == nil,
              let clock = game.clock else { return }
        game.disconnectedClock = clock
        gamesWithDisconnectedClock[ObjectIdentifier(game)] = game
    }

    private func updateDisconnectedClocks() {
        if socketStatus == .connected {
            for game in gamesWithDisconnectedClock.values {
                game.disconnectedClock = nil
            }
            gamesWithDisconnectedClock.removeAll()
        } else {
            for game in desiredGameConnections.values.map(\.game) + Array(connectedGames.values) {
                freezeClockIfDisconnected(game)
            }
        }
    }

    private func reconcileDesiredGameConnections() {
        for gameID in Array(desiredGameConnections.keys) {
            connectIfReady(gameID: gameID)
        }
    }

    private func connectIfReady(gameID: Int) {
        guard let desired = desiredGameConnections[gameID] else {
            return
        }

        guard self.ogsWebsocket.opened else {
            // The desired registry is the reconnect callback. Revive a socket
            // that is disconnected, then reconcile when socketOpened arrives.
            self.ogsWebsocket.reconnectIfNeeded()
            return
        }

        guard !(desired.game.isUserPlaying && desired.withChat && !self.ogsWebsocket.authenticated) else {
            // socketAuthenticated will reconcile again. Do not leave an
            // uncancellable polling closure behind.
            return
        }

        if connectedGames[gameID] != nil {
            // A subscription is keyed by game id on the server. Route future
            // events into the canonical model even if another feature supplied
            // a different `Game` instance while this socket was connected.
            connectedGames[gameID] = desired.game

            let wasConnectedWithChat = connectedWithChat[gameID] ?? false
            if wasConnectedWithChat != desired.withChat {
                desired.game.chatConnectionEnded()
                connectedWithChat[gameID] = desired.withChat
                self.ogsWebsocket.emit(command: "game/disconnect", data: ["game_id": gameID])
                if wasConnectedWithChat {
                    self.ogsWebsocket.emit(command: "chat/part", data: ["channel": "game-\(gameID)"])
                }
                self.ogsWebsocket.emit(
                    command: "game/connect",
                    data: ["game_id": gameID, "chat": desired.withChat]
                )
                if desired.withChat {
                    self.ogsWebsocket.emit(command: "chat/join", data: ["channel": "game-\(gameID)"])
                }
            }
            return
        }

        connectedWithChat[gameID] = desired.withChat
        connectedGames[gameID] = desired.game
        self.ogsWebsocket.emit(
            command: "game/connect",
            data: ["game_id": gameID, "chat": desired.withChat]
        )
        if desired.withChat {
            self.ogsWebsocket.emit(command: "chat/join", data: ["channel": "game-\(gameID)"])
        }
    }
    
    func createGame(fromShortGameData gameData: [String: Any]) -> Game? {
        if let black = gameData["black"] as? [String: Any],
                let white = gameData["white"] as? [String: Any],
                let width = gameData["width"] as? Int,
                let height = gameData["height"] as? Int,
                let gameId = gameData["id"] as? Int {
            let game = Game(
                width: width,
                height: height,
                blackName: black["username"] as? String ?? "",
                whiteName: white["username"] as? String ?? "",
                gameId: .OGS(gameId)
            )
            let decoder = DictionaryDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            if let blackPlayer = try? decoder.decode(OGSUser.self, from: black),
               let whitePlayer = try? decoder.decode(OGSUser.self, from: white) {
                game.blackPlayer = blackPlayer
                game.whitePlayer = whitePlayer
            }
            game.ogs = self
            return game
        }
        return nil
    }
    
    func isConditionalMoveSubmissionPending(gameID: Int?) -> Bool {
        guard let gameID else {
            return false
        }
        return conditionalMoveSubmissionGameIDs.contains(gameID)
    }

    /// Sends a complete replacement tree and resolves only after the server's
    /// authoritative conditional-moves push matches it. This command has no
    /// request callback in the OGS protocol.
    func submitConditionalMovePlan(
        _ plan: ConditionalMovePlan,
        for game: Game
    ) -> AnyPublisher<Void, Error> {
        Future<Void, Error> { [weak self, weak game] promise in
            DispatchQueue.main.async {
                guard let self, let game else {
                    promise(.failure(
                        OGSServiceError.conditionalMovesUpdateUnavailable
                    ))
                    return
                }
                self.beginConditionalMoveSubmission(
                    plan,
                    for: game,
                    promise: promise
                )
            }
        }
        .eraseToAnyPublisher()
    }

    private func beginConditionalMoveSubmission(
        _ plan: ConditionalMovePlan,
        for game: Game,
        promise: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let gameID = game.ogsID,
              let currentUserID = user?.id,
              plan.gameID == gameID,
              plan.ownerID == currentUserID,
              plan.rootMoveNumber == game.currentPosition.lastMoveNumber,
              game.gamePhase == .play,
              game.gameData?.outcome == nil,
              game.analysisAvailable,
              game.isUserPlaying,
              !game.rengo,
              let userStoneColor = game.userStoneColor,
              game.currentPosition.nextToMove
                == userStoneColor.opponentColor(),
              plan.validated(width: game.width, height: game.height) == plan,
              ogsWebsocket.opened,
              ogsWebsocket.authenticated,
              connectedGames[gameID] === game,
              pendingConditionalMoveSubmissions[gameID] == nil else {
            promise(.failure(
                OGSServiceError.conditionalMovesUpdateUnavailable
            ))
            return
        }

        let encodedRoot: Any
        do {
            encodedRoot = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(plan.encodedRoot)
            )
        } catch {
            promise(.failure(error))
            return
        }

        let timeout = DispatchWorkItem { [weak self] in
            self?.failConditionalMoveSubmission(
                gameID: gameID,
                with: OGSServiceError.conditionalMovesUpdateTimedOut
            )
        }
        pendingConditionalMoveSubmissions[gameID] =
            PendingConditionalMoveSubmission(
                expectedPlan: plan,
                promise: promise,
                timeout: timeout
            )
        conditionalMoveSubmissionGameIDs.insert(gameID)
        DispatchQueue.main.asyncAfter(
            deadline: .now() + conditionalMoveSubmissionTimeout,
            execute: timeout
        )

        ogsWebsocket.emit(
            command: "game/conditional_moves/set",
            data: [
                "game_id": gameID,
                "move_number": plan.rootMoveNumber,
                "conditional_moves": encodedRoot,
            ]
        )
    }

    private func finishConditionalMoveSubmissionIfAcknowledged(
        gameID: Int,
        game: Game
    ) {
        guard let submission = pendingConditionalMoveSubmissions[gameID] else {
            return
        }
        let isAcknowledged = submission.expectedPlan.root.children.isEmpty
            ? game.conditionalMovePlan == nil
            : game.conditionalMovePlan == submission.expectedPlan
        guard isAcknowledged else {
            return
        }
        finishConditionalMoveSubmission(gameID: gameID, result: .success(()))
    }

    private func failConditionalMoveSubmissionIfStale(
        gameID: Int,
        game: Game
    ) {
        guard let submission = pendingConditionalMoveSubmissions[gameID],
              submission.expectedPlan.rootMoveNumber
                != game.currentPosition.lastMoveNumber
                || game.gamePhase != .play else {
            return
        }
        failConditionalMoveSubmission(
            gameID: gameID,
            with: OGSServiceError.conditionalMovesUpdateInterrupted
        )
    }

    private func failConditionalMoveSubmission(
        gameID: Int,
        with error: Error
    ) {
        finishConditionalMoveSubmission(gameID: gameID, result: .failure(error))
    }

    private func failAllConditionalMoveSubmissions(with error: Error) {
        for gameID in Array(pendingConditionalMoveSubmissions.keys) {
            failConditionalMoveSubmission(gameID: gameID, with: error)
        }
    }

    private func finishConditionalMoveSubmission(
        gameID: Int,
        result: Result<Void, Error>
    ) {
        guard let submission = pendingConditionalMoveSubmissions.removeValue(
            forKey: gameID
        ) else {
            return
        }
        submission.timeout.cancel()
        conditionalMoveSubmissionGameIDs.remove(gameID)
        submission.promise(result)
    }

    func hasPendingMove(in game: Game) -> Bool {
        guard let id = game.ogsID else { return false }
        return pendingMoveSubmissions[id] != nil
    }

    private func finishSubmittedMove(gameID: Int, id: UUID? = nil) {
        guard let pending = pendingMoveSubmissions[gameID], id == nil || id == pending.id else { return }
        pendingMoveSubmissions[gameID] = nil
    }

    /// A successful acknowledgement can arrive without a move event.
    /// A fresh realtime snapshot settles that wait even if the game did
    /// not advance. Cached overviews assigning gameData cannot do that.
    func positionAfterSubmission(in game: Game, from moveNumber: Int) -> AnyPublisher<BoardPosition, Error> {
        let recovered = authoritativeGameSnapshots
            .filter { [weak self] in $0 === game && self?.hasPendingMove(in: game) == false }
            .map { $0.currentPosition }
        let ended = authoritativeGamePhases
            .filter { $0.game === game && $0.phase != .play }
            .map { $0.game.currentPosition }
        return game.$currentPosition.filter { $0.lastMoveNumber != moveNumber }
            .merge(with: recovered, ended)
            .prefix(1).setFailureType(to: Error.self).eraseToAnyPublisher()
    }

    private func recoverSubmittedMove(gameID: Int, id: UUID) {
        guard let pending = pendingMoveSubmissions[gameID], pending.id == id,
              !pending.waitingForSnapshot else { return }
        pending.waitingForSnapshot = true
        // The next connection already requests a fresh board.
        guard ogsWebsocket.opened else { return }
        requestGameResynchronization(gameID: gameID, reason: "waiting for a submitted move")
    }

    func submitMove(move: Move, forGame game: Game) -> AnyPublisher<Void, Error> {
        return Future<Void, Error> { [self] promise in
            #if DEBUG && MAIN_APP
            if Self.previewOpeningEnabled, game.ogsID == SurroundUITestContract.fixtureGameID {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    Self.confirmPreviewMove(game, move: move)
                    promise(.success(()))
                }
                return
            }
            #endif
            guard let gameId = game.gameData?.gameId else {
                promise(.failure(OGSServiceError.invalidJSON))
                return
            }
            guard self.pendingMoveSubmissions[gameId] == nil else {
                promise(.failure(MoveAlreadySubmitted()))
                return
            }
            let pending = PendingMoveSubmission(fromMoveNumber: game.currentPosition.lastMoveNumber)
            let id = pending.id
            if self.desiredGameConnections[gameId] != nil, self.socketStatus == .connected {
                self.pendingMoveSubmissions[gameId] = pending
            }
            self.ogsWebsocket.emit(command: "game/move", data: ["game_id": gameId, "move": move.toOGSString()]) { [weak self] _, error in
                if let error {
                    if error["not_sent"] == nil, error["encoding"] == nil,
                       error["connection"] != nil || error["timeout"] != nil {
                        self?.recoverSubmittedMove(gameID: gameId, id: id)
                        promise(.failure(OGSMoveUnansweredError()))
                        return
                    }
                    self?.finishSubmittedMove(gameID: gameId, id: id)
                    let message = error.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
                    promise(.failure(OGSServiceError.loginError(error: message)))
                } else {
                    if let self, let pending = self.pendingMoveSubmissions[gameId], pending.id == id,
                       !pending.waitingForSnapshot {
                        let timeout = DispatchWorkItem { [weak self] in
                            self?.recoverSubmittedMove(gameID: gameId, id: id)
                        }
                        pending.timeout = timeout
                        DispatchQueue.main.asyncAfter(deadline: .now() + self.gameResynchronizationTimeout,
                                                      execute: timeout)
                    }
                    promise(.success(()))
                }
            }
        }.eraseToAnyPublisher()
    }
    
    func toggleRemovedStones(stones: Set<[Int]>, forGame game: Game) -> AnyPublisher<Void, Error> {
        return Future<Void, Error> { promise in
            guard let gameId = game.gameData?.gameId else {
                promise(.failure(OGSServiceError.invalidJSON))
                return
            }
            var toBeAdded = Set<[Int]>()
            var toBeRemoved = Set<[Int]>()
            for point in stones {
                if game.currentPosition.removedStones?.contains(point) ?? false {
                    toBeAdded.insert(point)
                } else {
                    toBeRemoved.insert(point)
                }
            }
            if toBeAdded.count > 0 {
                self.ogsWebsocket.emit(command: "game/removed_stones/set", data: ["game_id": gameId, "removed": 0, "stones": BoardPosition.positionString(fromPoints: toBeAdded)])
            }
            if toBeRemoved.count > 0 {
                self.ogsWebsocket.emit(command: "game/removed_stones/set", data: ["game_id": gameId, "removed": 1, "stones": BoardPosition.positionString(fromPoints: toBeRemoved)])
            }
            promise(.success(()))
        }.eraseToAnyPublisher()
    }
    
    func acceptRemovedStone(game: Game) {
        if let ogsID = game.ogsID {
            self.ogsWebsocket.emit(command: "game/removed_stones/accept", data: [
                "game_id": ogsID,
                "stones": BoardPosition.positionString(fromPoints: game.currentPosition.removedStones ?? Set<[Int]>()),
                // OGS keeps this legacy field in the wire contract even
                // though current clients no longer expose strict seki mode.
                "strict_seki_mode": false
            ])
        }
    }
    
    func resumeGameFromStoneRemoval(game: Game) {
        if let ogsID = game.ogsID {
            self.ogsWebsocket.emit(command: "game/removed_stones/reject", data: ["game_id": ogsID])
        }
    }
    
    func requestUndo(game: Game) {
        if let ogsID = game.ogsID {
            self.ogsWebsocket.emit(command: "game/undo/request", data: ["game_id": ogsID, "move_number": game.currentPosition.lastMoveNumber])
        }
    }
    
    func acceptUndo(game: Game) {
        if let ogsID = game.ogsID {
            self.ogsWebsocket.emit(command: "game/undo/accept", data: ["game_id": ogsID, "move_number": game.currentPosition.lastMoveNumber])
        }
    }

    func cancelUndo(game: Game) {
        if let ogsID = game.ogsID {
            self.ogsWebsocket.emit(command: "game/undo/cancel", data: ["game_id": ogsID, "move_number": game.currentPosition.lastMoveNumber])
        }
    }
    
    func resign(game: Game) {
        if let ogsID = game.ogsID {
            self.ogsWebsocket.emit(command: "game/resign", data: ["game_id": ogsID])
        }
    }

    func cancel(game: Game) {
        if let ogsID = game.ogsID {
            self.ogsWebsocket.emit(command: "game/cancel", data: ["game_id": ogsID])
        }
    }

    func pause(game: Game) {
        if let ogsID = game.ogsID {
            self.ogsWebsocket.emit(command: "game/pause", data: ["game_id": ogsID])
        }
    }
    
    func resume(game: Game) {
        if let ogsID = game.ogsID {
            self.ogsWebsocket.emit(command: "game/resume", data: ["game_id": ogsID])
        }
    }
    
    enum PublicGameFeed {
        case welcome, list
    }

    /// A visible full list takes precedence over Welcome's rotating sample.
    /// Welcome can use the first four boards from either response.
    private var publicGameFeed: PublicGameFeed? {
        if publicGameViewers.values.contains(.list) { return .list }
        return publicGameViewers.isEmpty ? nil : .welcome
    }

    func showPublicGames(_ feed: PublicGameFeed?, for owner: UUID) {
        guard publicGameViewers[owner] != feed else { return }
        let previous = publicGameFeed
        let wasCounting = publicGameViewers.values.contains(.welcome)
        publicGameViewers[owner] = feed
        let counts = publicGameViewers.values.contains(.welcome)
        if counts != wasCounting {
            if counts { subscribeToGameCount() } else { unsubscribeFromGameCount() }
        }
        guard publicGameFeed != previous else { return }
        publicGameQuery = nil
        publicGameLoad = .idle
        cancelPublicGamesCycling()
        if publicGameFeed == nil {
            for id in publicGameConnectionIDs {
                releaseConnection(gameID: id, owner: .publicGames)
            }
            publicGameConnectionIDs.removeAll()
        } else if ogsWebsocket.opened {
            refreshVisiblePublicGames()
        } else {
            // socketOpened reads the current viewers, even if the original
            // requester has gone away while the connection was in flight.
            ogsWebsocket.reconnectIfNeeded()
        }
    }

    func refreshVisiblePublicGames() {
        guard ogsWebsocket.opened else { return }
        switch publicGameFeed {
        case .list: fetchPublicGames()
        case .welcome: cyclePublicGames()
        case nil: break
        }
    }

    /// Refresh the visible list once, even when two windows ask together.
    /// A stale toolbar must never restart the list after its last viewer left.
    func refreshPublicGameList() {
        guard publicGameFeed == .list, publicGameQuery == nil, ogsWebsocket.opened else { return }
        fetchPublicGames()
    }

    func fetchPublicGames(from: Int = 0, limit: Int = 30) {
        let query = UUID()
        publicGameQuery = query
        if publicGameFeed == .list { publicGameLoad = .loading }
        ogsWebsocket.emit(command: "gamelist/query", data: ["list": "live", "sort_by": "rank", "from": from, "limit": limit]) { [weak self] data, error in
            // A late sample must never replace a full list, or re-acquire
            // the public connections after the final window closed.
            guard let self, self.publicGameQuery == query else { return }
            self.publicGameQuery = nil
            if error == nil, let publicGamesData = (data as? [String: Any])?["results"] as? [[String: Any]] {
                var newPublicGames: [Game] = []
                var newPublicGameIds = Set<Int>()
                for publicGameData in publicGamesData {
                    if let gameId = publicGameData["id"] as? Int, gameId > 0, !newPublicGameIds.contains(gameId),
                       let newGame = self.createGame(fromShortGameData: publicGameData) {
                        newPublicGameIds.insert(gameId)
                        let candidate = self.desiredGameConnections[gameId]?.game
                            ?? self.connectedGames[gameId]
                            ?? self.publicGames[gameId]
                            ?? newGame
                        let canonicalGame = self.connect(
                            to: candidate,
                            owner: .publicGames
                        )
                        newPublicGames.append(canonicalGame)
                    }
                }
                guard publicGamesData.isEmpty || !newPublicGames.isEmpty else {
                    if self.publicGameFeed == .list { self.publicGameLoad = .failed }
                    return
                }
                self.sortedPublicGames = newPublicGames
                self.publicGames = Dictionary(
                    newPublicGames.compactMap { game in
                        game.ogsID.map { ($0, game) }
                    },
                    uniquingKeysWith: { first, _ in first }
                )
                for game in newPublicGames {
                    self.cachedUserIds.formUnion(Set(game.playerByOGSId.keys))
                }
                self.fetchCachedPlayersIfNecessary()
                // Release only the public-list claim. Active games and visible
                // detail views own their connections independently.
                for gameID in self.publicGameConnectionIDs.subtracting(newPublicGameIds) {
                    self.releaseConnection(gameID: gameID, owner: .publicGames)
                }
                self.publicGameConnectionIDs = newPublicGameIds
                if self.publicGameFeed == .list { self.publicGameLoad = .loaded }
            } else if self.publicGameFeed == .list {
                self.publicGameLoad = .failed
            }
        }
    }
    
    private var publicGamesCyclingCancellable: AnyCancellable?
    private var publicGamesCyclingFrom = 0
    private func cyclePublicGames() {
        if publicGamesCyclingCancellable == nil {
            self.fetchPublicGames(from: publicGamesCyclingFrom, limit: 10)
            publicGamesCyclingFrom = 15 - publicGamesCyclingFrom
            publicGamesCyclingCancellable = Timer.publish(every: 20, on: .main, in: .common).autoconnect().sink { [weak self] _ in
                guard let self, self.publicGameFeed == .welcome, self.ogsWebsocket.opened else { return }
                self.fetchPublicGames(from: self.publicGamesCyclingFrom, limit: 10)
                self.publicGamesCyclingFrom = 15 - self.publicGamesCyclingFrom
            }
        }
    }
    
    private func cancelPublicGamesCycling() {
        self.publicGamesCyclingCancellable?.cancel()
        self.publicGamesCyclingCancellable = nil
        self.publicGamesCyclingFrom = 0
    }
    
    func isOGSDomain(url: URL) -> Bool {
        return url.absoluteString.lowercased().starts(with: ogsRoot)
    }
    
    func isOGSDomain(cookie: HTTPCookie) -> Bool {
        return cookie.domain == URL(string: ogsRoot)!.host
    }
    
    func thirdPartyLogin(cookieStore: WKHTTPCookieStore) -> AnyPublisher<OGSUIConfig, Error> {
        return Future<[HTTPCookie], Error> { promise in
            cookieStore.getAllCookies { cookies in
                promise(.success(cookies))
            }
        }.map { cookies -> AnyPublisher<OGSUIConfig, Error> in
            let host = URL(string: self.ogsRoot)!.host
            for cookie in cookies {
                if cookie.domain == host {
                    self.httpClient.cookieStorage?.setCookie(cookie)
                    if cookie.name == "sessionid" {
                        self.preferences[.ogsSessionId] = cookie.value
                    }
                    if cookie.name == "csrftoken" {
                        self.preferences[.ogsCsrfCookie] = cookie.value
                    }
                }
            }
            return self.fetchUIConfig()
        }
        .switchToLatest()
        .map { config in
            self.loadOverview()
            return config
        }
        .eraseToAnyPublisher()
    }
    
    #if MAIN_APP
    static func thirdPartyLoginURL(type: ThirdPartyLoginWebView.ThirdParty) -> URL {
        switch type {
        case .facebook:
            return URL(string: "\(OGSService.ogsRoot)/login/facebook/")!
        case .google:
            return URL(string: "\(OGSService.ogsRoot)/login/google-oauth2/")!
        case .twitter:
            return URL(string: "\(OGSService.ogsRoot)/login/twitter/")!
        }
    }
    #endif
    
    func withdrawOrDeclineChallenge(challenge: any OGSSubmittedChallenge) -> AnyPublisher<Void, Error> {
        if let rengo = challenge as? OGSSeekgraphChallenge, rengo.rengo {
            // Withdrawal targets the host's challenge ID, even if the teams
            // changed or the first DELETE succeeded but its reply was lost.
            guard let userID = user?.id, rengo.challenger?.id == userID else {
                return Fail(error: OGSServiceError.challengeActionUnavailable).eraseToAnyPublisher()
            }
        }
        return performChallengeAction(challenge.id) { _ in self.sendChallengeRemoval(challenge) }
    }

    private func sendChallengeRemoval(_ challenge: any OGSSubmittedChallenge) -> AnyPublisher<Void, Error> {
        #if DEBUG && (MAIN_APP || TESTING)
        if let actions = activityActions {
            let id = challenge.id
            return answerForActivityFixture(challenge, actions: actions) {
                $0.removeChallengeForActivityFixture(id, actions: actions)
            }
        }
        #endif
        return Future<Void, Error> { promise in
            let url = challenge.challenged == nil ?
                "\(self.ogsRoot)/api/v1/challenges/\(challenge.id)" :
                "\(self.ogsRoot)/api/v1/me/challenges/\(challenge.id)"
            if let csrfToken = self.ogsUIConfig?.csrfToken {
                self.httpClient.session.request(
                    url,
                    method: .delete,
                    headers: ["x-csrftoken": csrfToken, "referer": "\(self.ogsRoot)/overview"]
                ).validate().response { response in
                    switch response.result {
                    case .success:
                        promise(.success(()))
                    case .failure(let error):
                        promise(.failure(error))
                    }
                }
            } else {
                promise(.failure(OGSServiceError.notLoggedIn))
            }
        }.eraseToAnyPublisher()
    }
    
    func acceptChallenge(challenge: any OGSSubmittedChallenge) -> AnyPublisher<Int, Error> {
        performChallengeAction(challenge.id) { _ in self.sendChallengeAcceptance(challenge) }
    }

    private func sendChallengeAcceptance(_ challenge: any OGSSubmittedChallenge) -> AnyPublisher<Int, Error> {
        #if DEBUG && (MAIN_APP || TESTING)
        if let actions = activityActions {
            return answerForActivityFixture(challenge, actions: actions) {
                $0.startGameForActivityFixture(from: challenge, actions: actions)
            }
        }
        #endif
        return Future<Int, Error> { promise in
            let url = challenge.challenged == nil ?
                "\(self.ogsRoot)/api/v1/challenges/\(challenge.id)/accept" :
                "\(self.ogsRoot)/api/v1/me/challenges/\(challenge.id)/accept"
            if let csrfToken = self.ogsUIConfig?.csrfToken {
                self.httpClient.session.request(
                    url,
                    method: .post,
                    headers: ["x-csrftoken": csrfToken, "referer": "\(self.ogsRoot)/overview"]
                ).validate().responseJSON { response in
                    switch response.result {
                    case .success:
                        if let data = response.value as? [String: Any],
                           let newGameId = Self.gameID(inChallengeResponse: data) {
                            promise(.success(newGameId))
                        } else {
                            promise(.failure(OGSServiceError.invalidJSON))
                        }
                    case .failure(let error):
                        promise(.failure(error))
                    }
                }
            } else {
                promise(.failure(OGSServiceError.notLoggedIn))
            }
        }.eraseToAnyPublisher()
    }

    /// The new game's id in a reply to sending or accepting a challenge. OGS
    /// sends the game as an id or as an object with one; the web client
    /// reads both.
    static func gameID(inChallengeResponse response: [String: Any]) -> Int? {
        let game = response["game"]
        return positiveJSONID((game as? [String: Any])?["id"] ?? game)
    }

    func joinRengoChallenge(challenge: OGSSeekgraphChallenge) -> AnyPublisher<Void, Error> {
        performChallengeAction(challenge.id) { _ in self.sendRengoJoin(challenge) }
    }

    private func sendRengoJoin(_ challenge: OGSSeekgraphChallenge) -> AnyPublisher<Void, Error> {
        return Future<Void, Error> { promise in
            let url = "\(self.ogsRoot)/api/v1/challenges/\(challenge.id)/join"
            if let csrfToken = self.ogsUIConfig?.csrfToken {
                self.httpClient.session.request(
                    url, method: .put,
                    headers: ["x-csrftoken": csrfToken, "referer": "\(self.ogsRoot)/play"]
                ).validate().response { response in
                    switch response.result {
                    case .success:
                        promise(.success(()))
                    case .failure(let error):
                        promise(.failure(error))
                    }
                }
            } else {
                promise(.failure(OGSServiceError.notLoggedIn))
            }
        }.eraseToAnyPublisher()
    }
    
    func leaveRengoChallenge(challenge: OGSSeekgraphChallenge) -> AnyPublisher<Void, Error> {
        performChallengeAction(challenge.id) { _ in self.sendRengoDeparture(challenge) }
    }

    private func sendRengoDeparture(_ challenge: OGSSeekgraphChallenge) -> AnyPublisher<Void, Error> {
        return Future<Void, Error> { promise in
            let url = "\(self.ogsRoot)/api/v1/challenges/\(challenge.id)/join"
            if let csrfToken = self.ogsUIConfig?.csrfToken {
                self.httpClient.session.request(
                    url, method: .delete,
                    headers: ["x-csrftoken": csrfToken, "referer": "\(self.ogsRoot)/play"]
                ).validate().response { response in
                    switch response.result {
                    case .success:
                        promise(.success(()))
                    case .failure(let error):
                        promise(.failure(error))
                    }
                }
            } else {
                promise(.failure(OGSServiceError.notLoggedIn))
            }
        }.eraseToAnyPublisher()
    }
    
    private func organizeRengo<Value>(
        _ challenge: OGSSeekgraphChallenge,
        send: (ChallengeChange) -> AnyPublisher<Value, Error>
    ) -> AnyPublisher<Value, Error> {
        let id = challenge.id
        guard let current = hostingRengoChallengeById[id], current.rengo, current.game == challenge.game,
              let userID = user?.id, current.challenger?.id == userID, challenge.challenger?.id == userID else {
            return Fail(error: OGSServiceError.challengeActionUnavailable).eraseToAnyPublisher()
        }
        return performChallengeAction(id, send: send)
    }

    private func performChallengeAction<Value>(
        _ id: Int, send: (ChallengeChange) -> AnyPublisher<Value, Error>
    ) -> AnyPublisher<Value, Error> {
        guard id > 0, !hasPendingChallengeAction(id) else {
            return Fail(error: OGSServiceError.challengeActionUnavailable).eraseToAnyPublisher()
        }
        let token = UUID()
        let change = ChallengeChange(challengeID: id, account: authenticationGeneration)
        pendingChallengeChanges[token] = change
        let reply = send(change)
        return Future<Value, Error> { [weak self] finish in
            change.subscription = reply
                .timeout(.seconds(60), scheduler: DispatchQueue.main, customError: { URLError(.timedOut) })
                .first()
                .map { Result<Value, Error>.success($0) }
                .catch { Just(.failure($0)) }
                .replaceEmpty(with: .failure(OGSServiceError.invalidJSON))
                .receive(on: DispatchQueue.main)
                .sink { [weak self] result in
                    guard let self, let pending = self.pendingChallengeChanges.removeValue(forKey: token),
                          pending.account == self.authenticationGeneration else {
                        return finish(.failure(OGSServiceError.staleAuthenticationContext))
                    }
                    finish(result)
                }
        }.eraseToAnyPublisher()
    }

    func assignRengoTeam(challenge: OGSSeekgraphChallenge, player: OGSUser, color: StoneColor?) -> AnyPublisher<Void, Error> {
        guard player.id > 0, challenge.game.rengoParticipants?.contains(player.id) == true,
              !challenge.hasRengoAssignment(player: player.id, color: color) else {
            return Fail(error: OGSServiceError.challengeActionUnavailable).eraseToAnyPublisher()
        }
        return organizeRengo(challenge) { change in
            self.sendTeamAssignment(challenge, player: player, color: color, change: change)
        }
    }

    private func sendTeamAssignment(
        _ challenge: OGSSeekgraphChallenge, player: OGSUser, color: StoneColor?, change: ChallengeChange
    ) -> AnyPublisher<Void, Error> {
        #if DEBUG && (MAIN_APP || TESTING)
        if let actions = activityActions {
            let id = challenge.id
            return answerForActivityFixture(challenge, actions: actions) { service -> Void? in
                guard change.account == service.authenticationGeneration,
                      var current = service.hostingRengoChallengeById[id],
                      current.game.rengoParticipants?.contains(player.id) == true else { return nil }
                // Apply just this move to the latest roster, as a server
                // update would. A lost reply leaves all teams untouched.
                current.game.rengoBlackTeam?.removeAll { $0 == player.id }
                current.game.rengoWhiteTeam?.removeAll { $0 == player.id }
                current.game.rengoNominees?.removeAll { $0 == player.id }
                switch color {
                case .black: current.game.rengoBlackTeam?.append(player.id)
                case .white: current.game.rengoWhiteTeam?.append(player.id)
                case nil: current.game.rengoNominees?.append(player.id)
                }
                service.hostingRengoChallengeById[id] = current
                if service.participatingRengoChallengeById[id] != nil {
                    service.participatingRengoChallengeById[id] = current
                }
                return ()
            }
        }
        #endif
        return Future<Void, Error> { [self] promise in
            let url = "\(self.ogsRoot)/api/v1/challenges/\(challenge.id)/team"
            let assignParameter = color == .black ? "assign_black" : color == .white ? "assign_white" : "unassign"
            if let csrfToken = self.ogsUIConfig?.csrfToken {
                self.httpClient.session.request(
                    url, method: .put,
                    parameters: [assignParameter: [player.id]],
                    encoder: JSONParameterEncoder(),
                    headers: ["x-csrftoken": csrfToken, "referer": "\(self.ogsRoot)/play"]
                ).validate().response { [weak self] response in
                    guard let self, self.authenticationGeneration == change.account,
                          self.pendingChallengeChanges.values.contains(where: { $0 === change }) else {
                        return promise(.failure(OGSServiceError.staleAuthenticationContext))
                    }
                    do {
                        let data = try response.result.get()
                        try self.confirmTeamChange(change, for: challenge, player: player.id, color: color, data: data)
                        promise(.success(()))
                    } catch {
                        promise(.failure(error))
                    }
                }
            } else {
                promise(.failure(OGSServiceError.notLoggedIn))
            }
        }.eraseToAnyPublisher()
    }

    private func confirmTeamChange(
        _ change: ChallengeChange, for challenge: OGSSeekgraphChallenge, player: Int, color: StoneColor?, data: Data?
    ) throws {
        let id = challenge.id
        guard let current = hostingRengoChallengeById[id] else { throw OGSServiceError.challengeActionUnavailable }
        // A seek-graph update may beat the reply. Even if the roster
        // has since returned to its old shape, keep the newer snapshot.
        if change.rosterChanged || current.game != challenge.game {
            guard current.hasRengoAssignment(player: player, color: color) else {
                throw OGSServiceError.challengeActionUnavailable
            }
            return
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let data, let reply = try? decoder.decode(OGSRengoTeamReply.self, from: data),
              let updated = reply.applying(to: current, player: player, color: color) else {
            throw OGSServiceError.invalidJSON
        }
        hostingRengoChallengeById[id] = updated
        if participatingRengoChallengeById[id] != nil { participatingRengoChallengeById[id] = updated }
        if openChallengeById[id] != nil { openChallengeById[id] = updated }
        if eligibleOpenChallengeById[id] != nil { eligibleOpenChallengeById[id] = updated }
    }

    func startRengoGame(challenge: OGSSeekgraphChallenge) -> AnyPublisher<Int, Error> {
        guard challenge.game.rengoReadyToStart else {
            return Fail(error: OGSServiceError.challengeActionUnavailable).eraseToAnyPublisher()
        }
        return organizeRengo(challenge) { _ in self.sendRengoStart(challenge) }
    }

    private func sendRengoStart(_ challenge: OGSSeekgraphChallenge) -> AnyPublisher<Int, Error> {
        return Future<Int, Error> { promise in
            let url = "\(self.ogsRoot)/api/v1/challenges/\(challenge.id)/start"
            if let csrfToken = self.ogsUIConfig?.csrfToken {
                self.httpClient.session.request(
                    url, method: .post,
                    headers: ["x-csrftoken": csrfToken, "referer": "\(self.ogsRoot)/play"]
                ).validate().responseJSON { response in
                    switch response.result {
                    case .success:
                        // The reply may name the game, as an id or as an
                        // object, or name nothing: an empty object, or a 204.
                        // The seek graph's challenge already names the game
                        // it starts, which is what the web client opens.
                        let reply = response.value as? [String: Any]
                        let gameID = reply.flatMap(Self.gameID(inChallengeResponse:)) ?? challenge.game.id
                        guard gameID > 0 else { return promise(.failure(OGSServiceError.invalidJSON)) }
                        promise(.success(gameID))
                    case .failure(let error):
                        promise(.failure(error))
                    }
                }
            } else {
                promise(.failure(OGSServiceError.notLoggedIn))
            }
        }.eraseToAnyPublisher()
    }
    
    func sendChat(in game: Game, channel: OGSChatSendChannel, body: String) -> AnyPublisher<Void, Error> {
        return Future<Void, Error> { promise in
            if let gameId = game.ogsID {
                self.ogsWebsocket.emit(command: "game/chat", data: [
                    "body": body,
                    "game_id": gameId,
                    "move_number": game.currentPosition.lastMoveNumber,
                    "type": channel.rawValue
                ])
            }
            promise(.success(()))
        }.eraseToAnyPublisher()
    }

    func shareVariation(
        _ variation: Variation,
        in game: Game,
        channel: OGSChatSendChannel,
        name: String
    ) throws {
        guard isLoggedIn,
              user != nil,
              ogsWebsocket.opened,
              ogsWebsocket.authenticated,
              let gameID = game.ogsID,
              connectedGames[gameID] === game,
              connectedWithChat[gameID] == true else {
            throw OGSServiceError.variationSharingUnavailable
        }

        let encodedMarks = variation.markups.ogsMarks(
            boardWidth: game.width,
            boardHeight: game.height
        )
        let currentVariation = game.moveTree.variation(to: variation.position)
        let isRegisteredVariation: Bool
        if let currentVariation {
            isRegisteredVariation = currentVariation.basePosition
                === variation.basePosition
                && currentVariation.moves == variation.moves
        } else {
            isRegisteredVariation = false
        }
        let isMarksOnlyMainBranchPosition = variation.moves.isEmpty
            && variation.position === variation.basePosition
            && game.moveTree.indexByBoardPosition[
                ObjectIdentifier(variation.position)
            ] == 0
            && !encodedMarks.isEmpty
        guard game.moveTree.contains(variation.position),
              isRegisteredVariation || isMarksOnlyMainBranchPosition else {
            throw OGSServiceError.invalidVariation
        }

        let encodedMoves: String
        do {
            encodedMoves = try Move.moveString(
                from: variation.moves,
                boardWidth: game.width,
                boardHeight: game.height
            )
        } catch {
            throw OGSServiceError.invalidVariation
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName: String
        if trimmedName.isEmpty {
            effectiveName = try nextVariationName(in: game, gameID: gameID)
        } else {
            effectiveName = trimmedName
        }

        let payload = OGSGameChatAnalysisPayload(
            body: OGSChatAnalysisBody(
                fromMoveNumber: variation.basePosition.lastMoveNumber,
                moves: encodedMoves,
                name: effectiveName,
                marks: encodedMarks.isEmpty ? nil : encodedMarks
            ),
            gameID: gameID,
            moveNumber: game.currentPosition.lastMoveNumber,
            type: channel.resolved(isUserPlaying: game.isUserPlaying)
        )
        let payloadObject: [String: Any]
        do {
            let data = try JSONEncoder().encode(payload)
            guard let object = try JSONSerialization.jsonObject(with: data)
                    as? [String: Any] else {
                throw OGSServiceError.invalidJSON
            }
            payloadObject = object
        } catch let error as OGSServiceError {
            throw error
        } catch {
            throw OGSServiceError.invalidJSON
        }

        reserveVariationNumber(in: effectiveName, gameID: gameID)
        ogsWebsocket.emit(command: "game/chat", data: payloadObject)
    }

    private func nextVariationName(in game: Game, gameID: Int) throws -> String {
        var usedNumbers = locallyReservedVariationNumbersByGameID[gameID] ?? []
        usedNumbers.formUnion(game.chatLog.compactMap { line in
            guard let name = line.variationData?.name else {
                return nil
            }
            return variationNumber(in: name)
        })
        guard let highestNumber = usedNumbers.max() else {
            return "1"
        }
        guard highestNumber < Int.max else {
            throw OGSServiceError.variationSharingUnavailable
        }
        return String(highestNumber + 1)
    }

    private func reserveVariationNumber(in name: String, gameID: Int) {
        guard let number = variationNumber(in: name) else {
            return
        }
        locallyReservedVariationNumbersByGameID[gameID, default: []].insert(
            number
        )
    }

    private func variationNumber(in name: String) -> Int? {
        let bytes = Array(name.utf8)
        guard let firstDigit = bytes.firstIndex(where: { byte in
            byte >= Character("0").asciiValue!
                && byte <= Character("9").asciiValue!
        }) else {
            return nil
        }

        let digitBytes = bytes[firstDigit...].prefix { byte in
            byte >= Character("0").asciiValue!
                && byte <= Character("9").asciiValue!
        }
        guard let number = Int(String(decoding: digitBytes, as: UTF8.self)),
              number > 0 else {
            return nil
        }
        return number
    }
    
    var playerCacheObservingCancellable: AnyCancellable?
    private var seekGraphSubscriberCount = 0
    private var seekGraphConnected = false
    private var seekGraphAwaitingInitialSnapshot = false
    private var seekGraphReconnectRequiresSnapshot = false
    /// Whether the seek graph has sent its listing since the current
    /// `seek_graph/connect`. The service empties its seek graph rows when
    /// the socket closes and again before it reconnects to the seek graph,
    /// so until this is true an empty row says nothing about the user's
    /// challenges.
    @Published private(set) var seekGraphHasListed = false
    
    func subscribeToSeekGraph() {
        seekGraphSubscriberCount += 1
        if seekGraphUnsubscribeCancellable != nil {
            seekGraphUnsubscribeCancellable?.cancel()
            seekGraphUnsubscribeCancellable = nil
        }
        reconcileSeekGraphSubscription()
    }
    
    func onSeekGraphEvent(data: Any?) {
        guard let user = self.user else {
            return
        }

        if let challenges = data as? [[String: Any]] {
            let decoder = DictionaryDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            for row in challenges {
                guard let id = Self.positiveJSONID(row["challenge_id"]) else { continue }
                let ended = (row["delete"] as? NSNumber)?.boolValue == true
                    || (row["game_started"] as? NSNumber)?.boolValue == true
                // A replacement carries all the terms. Never leave the old
                // offer available for acceptance if its new terms are unreadable.
                guard !ended, var challenge = try? decoder.decode(OGSSeekgraphChallenge.self, from: row) else {
                    for pending in pendingChallengeChanges.values where pending.challengeID == id { pending.rosterChanged = true }
                    if openChallengeById.removeValue(forKey: id) != nil {
                        eligibleOpenChallengeById.removeValue(forKey: id)
                        openChallengeSentById.removeValue(forKey: id)
                        hostingRengoChallengeById.removeValue(forKey: id)
                        participatingRengoChallengeById.removeValue(forKey: id)
                    }
                    continue
                }

                if let previous = hostingRengoChallengeById[id], previous.game != challenge.game {
                    for pending in pendingChallengeChanges.values where pending.challengeID == id {
                        pending.rosterChanged = true
                    }
                }
                let mine = challenge.challenger?.id == user.id
                if challenge.rengo {
                    cachedUserIds.formUnion(challenge.game.rengoParticipants ?? [])
                } else if let player = challenge.challenger, let cached = cachedUsersById[player.id] {
                    challenge.challenger = OGSUser.mergeUserInfoFromCache(user: player, cachedUser: cached)
                }

                // A replacement describes the current roles in full. The
                // organizer can manage a Rengo game without joining a team.
                if mine && !challenge.rengo {
                    openChallengeSentById[id] = challenge
                } else if openChallengeSentById[id] != nil {
                    openChallengeSentById[id] = nil
                }
                if mine && challenge.rengo {
                    hostingRengoChallengeById[id] = challenge
                } else if hostingRengoChallengeById[id] != nil {
                    hostingRengoChallengeById[id] = nil
                }
                if challenge.rengo && challenge.game.rengoParticipants?.contains(user.id) == true {
                    participatingRengoChallengeById[id] = challenge
                } else if participatingRengoChallengeById[id] != nil {
                    participatingRengoChallengeById[id] = nil
                }
                openChallengeById[id] = challenge
                if challenge.isUserEligible(user: user), !hidesOpenChallenge(challenge) {
                    eligibleOpenChallengeById[id] = challenge
                    if let challengerID = challenge.challenger?.id {
                        cachedUserIds.insert(challengerID)
                    }
                } else {
                    eligibleOpenChallengeById.removeValue(forKey: id)
                }
            }

            if seekGraphAwaitingInitialSnapshot {
                seekGraphAwaitingInitialSnapshot = false
                seekGraphReconnectRequiresSnapshot = false
                // Before the reconcile, which may disconnect a seek graph
                // that nothing needs any more.
                seekGraphHasListed = true
                reconcileSeekGraphSubscription()
            }
            // The seek graph is the only source of openChallengeSentById, so
            // this covers a new send, a reconnect, a relaunch and other windows.
            startKeepAliveForOpenLiveChallengesIfNeeded()
        }
    }
    
    var seekGraphUnsubscribeCancellable: AnyCancellable?
    func unsubscribeFromSeekGraphWhenDone() {
        seekGraphSubscriberCount = max(0, seekGraphSubscriberCount - 1)
        reconcileSeekGraphSubscription()
    }

    private var needsSeekGraphSubscription: Bool {
        seekGraphSubscriberCount > 0
            || seekGraphAwaitingInitialSnapshot
            || seekGraphReconnectRequiresSnapshot
            || hasPendingSeekGraphChallenges
    }

    private var hasPendingSeekGraphChallenges: Bool {
        !openChallengeSentById.isEmpty
            || !participatingRengoChallengeById.isEmpty
            || !hostingRengoChallengeById.isEmpty
    }

    private func reconcileSeekGraphSubscription() {
        guard needsSeekGraphSubscription else {
            if seekGraphConnected && ogsWebsocket.opened {
                ogsWebsocket.emit(
                    command: "seek_graph/disconnect",
                    data: ["channel": "global"]
                )
            }
            seekGraphConnected = false
            seekGraphAwaitingInitialSnapshot = false
            seekGraphReconnectRequiresSnapshot = false
            clearSeekGraphSnapshot()
            playerCacheObservingCancellable?.cancel()
            playerCacheObservingCancellable = nil
            seekGraphUnsubscribeCancellable?.cancel()
            seekGraphUnsubscribeCancellable = nil
            return
        }

        installSeekGraphPlayerCacheObserverIfNeeded()
        if seekGraphSubscriberCount == 0,
           seekGraphUnsubscribeCancellable == nil {
            seekGraphUnsubscribeCancellable = $openChallengeSentById
                .combineLatest($participatingRengoChallengeById, $hostingRengoChallengeById)
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.reconcileSeekGraphSubscription()
                }
        }

        guard ogsWebsocket.opened,
              ogsWebsocket.authenticated,
              !seekGraphConnected else {
            return
        }
        clearSeekGraphSnapshot()
        seekGraphAwaitingInitialSnapshot = true
        ogsWebsocket.emit(
            command: "seek_graph/connect",
            data: ["channel": "global"]
        )
        seekGraphConnected = true
    }

    /// Empties the seek graph's rows, which then say nothing until the seek
    /// graph lists again.
    private func clearSeekGraphSnapshot() {
        for pending in pendingChallengeChanges.values { pending.rosterChanged = true }
        if seekGraphHasListed { seekGraphHasListed = false }
        openChallengeById.removeAll()
        eligibleOpenChallengeById.removeAll()
        openChallengeSentById.removeAll()
        participatingRengoChallengeById.removeAll()
        hostingRengoChallengeById.removeAll()
    }

    private func installSeekGraphPlayerCacheObserverIfNeeded() {
        guard playerCacheObservingCancellable == nil else { return }
        playerCacheObservingCancellable = $cachedUsersById
            .collect(.byTime(DispatchQueue.main, 0.2))
            .sink { [weak self] values in
                guard let self, let cachedUsersById = values.last else {
                    return
                }
                for (id, challenge) in self.eligibleOpenChallengeById {
                    guard let challengerID = challenge.challenger?.id,
                          let cachedUser = cachedUsersById[challengerID] else {
                        continue
                    }
                    var challenge = challenge
                    challenge.challenger = OGSUser.mergeUserInfoFromCache(
                        user: challenge.challenger,
                        cachedUser: cachedUser
                    )
                    self.eligibleOpenChallengeById[id] = challenge
                }
            }
    }
    
    func fetchFriends() {
        guard isLoggedIn else { return }
        #if DEBUG && MAIN_APP
        if SurroundUITestContract.includesMessagesLoading {
            applyMessagesLoadingUITestAction(.beginRead)
            return
        }
        #endif
        friendshipListCancellable = refreshFriendships().sink(
            receiveCompletion: { _ in }, receiveValue: { _ in }
        )
    }

    #if DEBUG && MAIN_APP
    /// Drives existing view state only; deterministic clients keep their
    /// rejecting transports and unchanged friendship snapshots.
    func applyMessagesLoadingUITestAction(_ action: SurroundUITestContract.MessagesLoadingUITestAction) {
        guard SurroundUITestContract.includesMessagesLoading else { return }
        switch action {
        case .beginRead:
            friendsError = nil
            friendInvitationsError = nil
            friendsLoading = true
            friendInvitationsLoading = true
        case .finishFriends:
            friendsLoading = false
            friendsError = nil
        case .finishRequests:
            friendInvitationsLoading = false
            friendInvitationsError = nil
        case .failRead:
            friendsLoading = false
            friendInvitationsLoading = false
            friendsError = "Offline friends read failed. Please try again."
            friendInvitationsError = "Offline friend requests read failed. Please try again."
        }
    }
    #endif

    func friendship(for playerID: Int) -> OGSProfileFriendship? {
        friendshipByPlayerID[playerID]
    }

    func dismissFriendshipNotice(id: UUID) {
        if friendshipNotice?.id == id { friendshipNotice = nil }
    }

    func dismissFriendshipFailure(playerID: Int, failureID: UUID) {
        if friendshipFailuresByPlayerID[playerID]?.id == failureID {
            friendshipFailuresByPlayerID.removeValue(forKey: playerID)
        }
    }

    /// Automatic reads reuse recent authoritative flags; explicit retries bypass
    /// freshness. Concurrent callers share only this relationship read, leaving
    /// visible profile loads independently cancellable.
    func refreshFriendship(playerID: Int, force: Bool = true) -> AnyPublisher<OGSProfileFriendship, Error> {
        Deferred { [self] () -> AnyPublisher<OGSProfileFriendship, Error> in
            guard self.isLoggedIn, playerID != self.user?.id else {
                return Fail(error: OGSServiceError.notLoggedIn).eraseToAnyPublisher()
            }
            let authentication = self.authenticationGeneration
            let revision = self.friendshipRevisions[playerID, default: 0]
            if let refresh = self.friendshipRefreshes[playerID],
               refresh.authentication == authentication, refresh.revision == revision {
                return refresh.publisher
            }
            if !force, let refreshedAt = self.friendshipLastRefresh[playerID],
               self.friendshipRefreshTime() - refreshedAt < 5,
               let friendship = self.friendship(for: playerID) {
                return Just(friendship).setFailureType(to: Error.self).eraseToAnyPublisher()
            }
            let requestID = UUID()
            let clearRefresh = { [weak self] in
                guard let self, self.friendshipRefreshes[playerID]?.id == requestID else { return }
                self.friendshipRefreshes.removeValue(forKey: playerID)
            }
            let publisher = self.fetchPlayerProfile(playerId: playerID)
                .tryMap { profile in
                    guard self.playerProfilesById != nil || profile.friendship != nil else {
                        throw OGSServiceError.invalidJSON
                    }
                    guard let friendship = self.friendship(for: playerID) else {
                        throw OGSServiceError.invalidJSON
                    }
                    return friendship
                }
                .handleEvents(receiveCompletion: { _ in clearRefresh() }, receiveCancel: clearRefresh)
                .share()
                .eraseToAnyPublisher()
            self.friendshipRefreshes[playerID] = FriendshipRefresh(
                id: requestID, authentication: authentication, revision: revision, publisher: publisher
            )
            return publisher
        }.eraseToAnyPublisher()
    }

    /// Each list updates independently; an unavailable or incomplete list cannot
    /// erase its previously known members or prevent the other list from loading.
    func refreshFriendships() -> AnyPublisher<Void, Error> {
        Deferred { () -> AnyPublisher<Void, Error> in
            guard self.isLoggedIn else {
                return Fail(error: OGSServiceError.notLoggedIn).eraseToAnyPublisher()
            }
            if self.playerProfilesById != nil {
                return Just(()).setFailureType(to: Error.self).eraseToAnyPublisher()
            }
            let authentication = self.authenticationGeneration
            let revision = self.friendshipListRevision
            let playerRevisions = self.friendshipRevisions
            let readOrder = self.nextFriendshipReadOrder()
            let requestID = UUID()
            self.friendshipListRequestID = requestID
            self.friendsLoading = true
            self.friendsError = nil
            self.friendInvitationsLoading = true
            self.friendInvitationsError = nil
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            struct FriendsResponse: Decodable { let friends: OGSFriendshipList<OGSUser> }
            let friendsRequest = self.httpClient.session.request(
                "\(self.ogsRoot)/api/v1/ui/friends"
            ).validate().publishData().tryMap { response in
                try decoder.decode(FriendsResponse.self, from: response.result.get()).friends
                    .validating { $0.id > 0 }
            }
                .map { Result<OGSFriendshipList<OGSUser>, Error>.success($0) }
                .catch { Just(Result<OGSFriendshipList<OGSUser>, Error>.failure($0)) }
                .handleEvents(receiveOutput: { result in
                    guard self.authenticationGeneration == authentication,
                          self.friendshipListRequestID == requestID else { return }
                    if self.friendshipListRevision == revision {
                        switch result {
                        case .success(let friends):
                            self.applyFriendshipLists(
                                friends: friends, invitations: nil,
                                startingRevisions: playerRevisions, readOrder: readOrder
                            )
                            self.friendsError = friends.isComplete ? nil : OGSServiceError.invalidJSON.localizedDescription
                        case .failure(let error): self.friendsError = error.localizedDescription
                        }
                    }
                    self.friendsLoading = false
                })
            let invitationsRequest = self.httpClient.session.request(
                "\(self.ogsRoot)/api/v1/me/friends/invitations/"
            ).validate().publishData().tryMap { response in
                try decoder.decode(OGSFriendshipList<OGSFriendInvitation>.self, from: response.result.get())
            }
                .map { Result<OGSFriendshipList<OGSFriendInvitation>, Error>.success($0) }
                .catch { Just(Result<OGSFriendshipList<OGSFriendInvitation>, Error>.failure($0)) }
                .handleEvents(receiveOutput: { result in
                    guard self.authenticationGeneration == authentication,
                          self.friendshipListRequestID == requestID else { return }
                    if self.friendshipListRevision == revision {
                        switch result {
                        case .success(let invitations):
                            self.applyFriendshipLists(
                                friends: nil, invitations: invitations,
                                startingRevisions: playerRevisions, readOrder: readOrder
                            )
                            self.friendInvitationsError = invitations.isComplete ? nil : OGSServiceError.invalidJSON.localizedDescription
                        case .failure(let error): self.friendInvitationsError = error.localizedDescription
                        }
                    }
                    self.friendInvitationsLoading = false
                })
            return friendsRequest.zip(invitationsRequest)
                .tryMap { friends, invitations in
                    guard self.authenticationGeneration == authentication else {
                        throw OGSServiceError.staleAuthenticationContext
                    }
                    guard self.friendshipListRequestID == requestID,
                          self.friendshipListRevision == revision else { return }
                    let friendList = try friends.get()
                    let invitationList = try invitations.get()
                    // Reconcile the two completed reads together too: confirmed
                    // absence from both supersedes older profile membership data.
                    self.applyFriendshipLists(
                        friends: friendList, invitations: invitationList,
                        startingRevisions: playerRevisions, readOrder: readOrder
                    )
                    guard friendList.isComplete, invitationList.isComplete else {
                        throw OGSServiceError.invalidJSON
                    }
                }
                .handleEvents(receiveCancel: {
                    guard self.friendshipListRequestID == requestID,
                          self.authenticationGeneration == authentication else { return }
                    self.friendsLoading = false
                    self.friendInvitationsLoading = false
                })
                .eraseToAnyPublisher()
        }.eraseToAnyPublisher()
    }

    /// The service retains each operation after the initiating view disappears.
    /// Only a successful server response changes the shared relationship state.
    func performFriendshipAction(
        _ action: OGSFriendshipAction, user player: OGSUser
    ) -> AnyPublisher<Void, Error> {
        Deferred {
            Future<Void, Error> { promise in
                guard self.isLoggedIn, let viewer = self.user, viewer.id > 0,
                      viewer.anonymous != true,
                      player.id > 0, player.id != viewer.id else {
                    promise(.failure(OGSServiceError.notLoggedIn))
                    return
                }
                guard self.pendingFriendshipActions[player.id] == nil,
                      action.isAvailable(for: self.friendship(for: player.id)) else {
                    promise(.failure(OGSServiceError.invalidJSON))
                    return
                }
                let isFixture = self.playerProfilesById != nil
                let csrfToken = self.preferences[.ogsCsrfCookie] ?? self.ogsUIConfig?.csrfToken
                guard isFixture || csrfToken != nil else {
                    promise(.failure(OGSServiceError.notLoggedIn))
                    return
                }
                let authentication = self.authenticationGeneration
                let operationID = UUID()
                self.pendingFriendshipActions[player.id] = PendingFriendshipAction(
                    id: operationID, promise: promise
                )
                self.friendshipActionPlayerIDs.insert(player.id)
                self.friendshipFailuresByPlayerID.removeValue(forKey: player.id)
                self.advanceFriendshipRevision(player.id)

                let finish: (Result<Void, Error>) -> Void = { result in
                    guard self.pendingFriendshipActions[player.id]?.id == operationID else { return }
                    self.pendingFriendshipActions.removeValue(forKey: player.id)
                    self.friendshipActionPlayerIDs.remove(player.id)
                    self.advanceFriendshipRevision(player.id)
                    guard self.authenticationGeneration == authentication else {
                        promise(.failure(OGSServiceError.staleAuthenticationContext))
                        return
                    }
                    if case .success = result {
                        let relationship: OGSProfileFriendship
                        switch action {
                        case .send: relationship = .requestSent
                        case .accept: relationship = .friends
                        case .reject, .remove: relationship = .none
                        }
                        self.applyFriendship(relationship, user: player)
                        self.friendshipFailuresByPlayerID.removeValue(forKey: player.id)
                    } else if case .failure(let error) = result {
                        self.friendshipFailuresByPlayerID[player.id] = OGSFriendshipFailure(
                            action: action, user: player,
                            message: (error as? OGSFriendshipError)?.message
                                ?? String(localized: "Check your connection and try again.")
                        )
                    }
                    promise(result)
                    if case .success = result {
                        // After the action's own subscribers have its result,
                        // so the row that shows it is there when the notice
                        // arrives.
                        self.friendshipNotice = OGSFriendshipNotice(action: action, user: player)
                    }
                    if !isFixture, case .success = result {
                        self.fetchFriends()
                        self.friendshipRefreshRevision &+= 1
                    }
                }

                if isFixture {
                    var failures = self.friendshipActionFailuresByPlayerID[player.id] ?? []
                    let error = failures.isEmpty ? nil : failures.removeFirst()
                    self.friendshipActionFailuresByPlayerID[player.id] = failures
                    let respond = {
                        finish(error.map { .failure(OGSFriendshipError(message: $0)) } ?? .success(()))
                    }
                    #if DEBUG && MAIN_APP
                    if FriendshipResponseUITestGate.shared.holdIfNeeded(respond) { return }
                    #endif
                    DispatchQueue.main.asyncAfter(deadline: .now() + self.friendshipActionDelay, execute: respond)
                    return
                }

                let path: String
                let parameters: [String: Any]
                switch action {
                case .send:
                    path = "me/friends"
                    parameters = ["player_id": player.id]
                case .remove:
                    path = "me/friends"
                    parameters = ["player_id": player.id, "delete": true]
                case .accept:
                    path = "me/friends/invitations/"
                    parameters = ["from_user": player.id]
                case .reject(let notifyRequestor):
                    path = "me/friends/invitations/"
                    parameters = [
                        "from_user": player.id, "delete": true,
                        "notify_requestor": notifyRequestor
                    ]
                }
                let request = self.httpClient.session.request(
                    "\(self.ogsRoot)/api/v1/\(path)", method: .post,
                    parameters: parameters, encoding: JSONEncoding.default,
                    headers: ["X-CSRFToken": csrfToken!, "Referer": "\(self.ogsRoot)/player/\(player.id)"]
                ).validate().response { response in
                    switch response.result {
                    case .success:
                        finish(.success(()))
                    case .failure(let error):
                        let body = response.data.flatMap {
                            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
                        }
                        let message = ["error", "detail", "message"].compactMap {
                            body?[$0] as? String
                        }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        if let message {
                            finish(.failure(OGSFriendshipError(message: message)))
                        } else {
                            finish(.failure(error))
                        }
                    }
                }
                self.pendingFriendshipActions[player.id]?.request = request
            }
        }.eraseToAnyPublisher()
    }

    private func advanceFriendshipRevision(_ playerID: Int) {
        friendshipLastRefresh.removeValue(forKey: playerID)
        friendshipRefreshes.removeValue(forKey: playerID)
        friendshipRevisions[playerID, default: 0] &+= 1
        friendshipListRevision &+= 1
    }

    private func nextFriendshipReadOrder() -> UInt {
        friendshipReadOrder &+= 1
        return friendshipReadOrder
    }

    private func applyFriendship(_ relationship: OGSProfileFriendship, user player: OGSUser) {
        friendshipByPlayerID[player.id] = relationship
        if let failure = friendshipFailuresByPlayerID[player.id],
           !failure.action.isAvailable(for: relationship) {
            friendshipFailuresByPlayerID.removeValue(forKey: player.id)
        }
        if relationship == .friends {
            if !friends.contains(where: { $0.id == player.id }) { friends.append(player) }
        } else {
            friends.removeAll { $0.id == player.id }
        }
        if relationship == .requestReceived {
            if !friendInvitations.contains(where: { $0.id == player.id }) {
                friendInvitations.append(OGSFriendInvitation(fromUser: player))
            }
        } else {
            friendInvitations.removeAll { $0.id == player.id }
        }
    }

    private func applyFriendshipLists(
        friends friendList: OGSFriendshipList<OGSUser>?,
        invitations invitationList: OGSFriendshipList<OGSFriendInvitation>?,
        startingRevisions: [Int: UInt], readOrder: UInt
    ) {
        let removesMissingFriends = friendList?.isComplete == true
        let removesMissingInvitations = invitationList?.isComplete == true
        let receivedFriends = Dictionary((friendList?.elements ?? []).filter { $0.id != user?.id }.map {
            ($0.id, $0)
        }, uniquingKeysWith: { first, _ in first })
        let receivedInvitations = Dictionary((invitationList?.elements ?? []).filter { $0.id != user?.id }.map {
            ($0.id, $0)
        }, uniquingKeysWith: { first, _ in first })
        var friendsByID = receivedFriends
        if !removesMissingFriends {
            for friend in friends where friendsByID[friend.id] == nil {
                friendsByID[friend.id] = friend
            }
        }
        var invitationsByID = receivedInvitations.filter { !$0.value.accepted }
        if !removesMissingInvitations {
            for invitation in friendInvitations where receivedInvitations[invitation.id] == nil {
                invitationsByID[invitation.id] = invitation
            }
        }
        invitationsByID = invitationsByID.filter { friendsByID[$0.key] == nil }
        let oldIDs = Set(friends.map(\.id) + friendInvitations.map(\.id))
        let allIDs = oldIDs.union(friendshipByPlayerID.keys)
            .union(friendshipProfileRequestIDs.keys)
            .union(friendsByID.keys).union(invitationsByID.keys)
        let protectedIDs = friendshipActionPlayerIDs.union(allIDs.filter {
            friendshipRevisions[$0, default: 0] != startingRevisions[$0, default: 0]
                || friendshipAppliedReadOrders[$0, default: 0] > readOrder
        })
        for id in allIDs where !protectedIDs.contains(id) {
            // Absence only says something about the list that actually loaded.
            // Incomplete lists preserve missing members and carry no negatives.
            if removesMissingFriends, receivedFriends[id] == nil {
                friendshipAbsentFriendsReadOrders[id] = readOrder
            }
            if (removesMissingInvitations && receivedInvitations[id] == nil)
                || receivedInvitations[id]?.accepted == true {
                friendshipAbsentInvitationsReadOrders[id] = readOrder
            }
            var establishedRelationship = false
            if let friend = receivedFriends[id] {
                applyFriendship(.friends, user: friend)
                friendshipOutgoingReadOrders[id] = readOrder
                establishedRelationship = true
            } else if let invitation = receivedInvitations[id], !invitation.accepted,
                      friendsByID[id] == nil {
                applyFriendship(.requestReceived, user: invitation.fromUser)
                friendshipOutgoingReadOrders[id] = readOrder
                establishedRelationship = true
            } else if (friendshipByPlayerID[id] == .friends && removesMissingFriends && friendsByID[id] == nil)
                || (friendshipByPlayerID[id] == .requestReceived && invitationsByID[id] == nil
                    && (removesMissingInvitations || receivedInvitations[id]?.accepted == true)) {
                if let friend = friendsByID[id] {
                    applyFriendship(.friends, user: friend)
                } else if let invitation = invitationsByID[id] {
                    applyFriendship(.requestReceived, user: invitation.fromUser)
                } else {
                    friendshipByPlayerID[id] = OGSProfileFriendship.none
                    friendshipFailuresByPlayerID.removeValue(forKey: id)
                }
            }
            if establishedRelationship || (removesMissingFriends && removesMissingInvitations) {
                // Neither list can disprove an outgoing request.
                friendshipAppliedReadOrders[id] = readOrder
            }
        }
        friends = friendsByID.values.filter { !protectedIDs.contains($0.id) }
            + friends.filter { protectedIDs.contains($0.id) }
        friends.sort { $0.username.localizedStandardCompare($1.username) == .orderedAscending }
        friendInvitations = invitationsByID.values.filter { !protectedIDs.contains($0.id) }
            + friendInvitations.filter { protectedIDs.contains($0.id) }
        friendInvitations.sort { $0.fromUser.username.localizedStandardCompare($1.fromUser.username) == .orderedAscending }
    }

    private func invalidateFriendshipSnapshots() {
        guard isLoggedIn else { return }
        clearFriendshipRefreshes()
        guard friendshipInvalidationWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.friendshipInvalidationWork = nil
            guard self.isLoggedIn else { return }
            self.friendshipRefreshRevision &+= 1
            self.fetchFriends()
        }
        friendshipInvalidationWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    private func handleFriendshipNotification(_ notification: [String: Any]) {
        guard isLoggedIn, let type = notification["type"] as? String else { return }
        let id = (notification["id"] as? String)
            ?? (notification["id"] as? NSNumber)?.stringValue
        if ["friendRequest", "friendAccepted", "friendDeclined"].contains(type) {
            if let id, !friendshipNotificationIDs.insert(id).inserted { return }
            invalidateFriendshipSnapshots()
        } else if type == "delete", let id, friendshipNotificationIDs.remove(id) != nil {
            invalidateFriendshipSnapshots()
        }
    }

    private func resetFriendships() {
        clearFriendshipRefreshes()
        friendshipInvalidationWork?.cancel()
        friendshipInvalidationWork = nil
        friendshipListRequestID = nil
        friendshipListCancellable?.cancel()
        friendshipListCancellable = nil
        let pending = pendingFriendshipActions.values
        pendingFriendshipActions.removeAll()
        for operation in pending {
            operation.request?.cancel()
            operation.promise(.failure(OGSServiceError.staleAuthenticationContext))
        }
        friendshipActionPlayerIDs.removeAll()
        friends.removeAll()
        friendInvitations.removeAll()
        friendshipByPlayerID.removeAll()
        friendshipRevisions.removeAll()
        friendshipAppliedReadOrders.removeAll()
        friendshipOutgoingReadOrders.removeAll()
        friendshipAbsentFriendsReadOrders.removeAll()
        friendshipAbsentInvitationsReadOrders.removeAll()
        friendshipProfileRequestIDs.removeAll()
        friendshipListRevision &+= 1
        friendshipNotificationIDs.removeAll()
        friendsLoading = false
        friendsError = nil
        friendInvitationsLoading = false
        friendInvitationsError = nil
        friendshipNotice = nil
        friendshipFailuresByPlayerID.removeAll()
        friendshipRefreshRevision &+= 1
    }

    private func clearFriendshipRefreshes() {
        friendshipLastRefresh.removeAll()
        friendshipRefreshes.removeAll()
        friendshipRefreshGeneration &+= 1
    }

    // MARK: - Blocked players

    /// The account whose block list this window holds, reads and stores:
    /// the sign-in every window shares, whose cookies a read goes out with.
    /// A deterministic client, with no stored sign-in, holds its user's.
    private var blockedPlayersAccountID: Int? {
        let accountID = usesStoredAccount ? ogsUIConfig?.user.id : user?.id
        guard let accountID, accountID > 0 else { return nil }
        return accountID
    }

    /// Reads `me/blocks` (cached.ts in the web client). A read that fails,
    /// or whose answer is not a list, leaves the list as it was: hiding too
    /// much for a while is the smaller error. A deterministic client with
    /// its own profiles keeps the list its state gave it.
    func fetchBlockedPlayers() {
        guard isLoggedIn, user?.anonymous != true, playerProfilesById == nil,
              let accountID = blockedPlayersAccountID else { return }
        let authentication = authenticationGeneration
        let requestID = UUID()
        blockedPlayersRequestID = requestID
        blockedPlayersRequest?.cancel()
        // A socket event starts this read, so a test's or a preview's service
        // can be released with it in flight. The answer's handler holds the
        // client until the read ends: Alamofire stops a Debug build when data
        // arrives for a task whose session has been released.
        let client = httpClient
        blockedPlayersRequest = client.session.request("\(ogsRoot)/api/v1/me/blocks")
            .validate()
            .responseData { [weak self] response in
                withExtendedLifetime(client) {}
                // A later read, or a reset, supersedes this one.
                guard let self, self.blockedPlayersRequestID == requestID else { return }
                self.blockedPlayersRequestID = nil
                self.blockedPlayersRequest = nil
                do {
                    let players = try OGSBlockedPlayer.list(from: response.result.get())
                    // Another account's sign-in supersedes it too, also in
                    // another window that this one is about to follow.
                    guard self.authenticationGeneration == authentication,
                          self.blockedPlayersAccountID == accountID else { return }
                    self.applyBlockedPlayers(players, for: accountID, persists: true)
                } catch {
                    print("Could not read the block list: \(error)")
                }
            }
    }

    /// Makes `players` the block list of `accountID`, the account that read
    /// it, and takes out of the service what the list now hides:
    /// conversations with ignored players, with what was stored of them, and
    /// blocked players' open challenges. Game chat and friend requests are
    /// filtered where they are read, so they come back when a player is no
    /// longer blocked. A list for an account this window no longer follows
    /// is only stored.
    private func applyBlockedPlayers(_ players: [OGSBlockedPlayer], for accountID: Int?, persists: Bool) {
        let blocked = Dictionary(
            players.filter { $0.playerID > 0 && $0.playerID != accountID }.map { ($0.playerID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        if persists, usesStoredAccount, let accountID {
            let list = blocked.values.sorted { $0.playerID < $1.playerID }
            var stored = preferences[.blockedPlayersByOGSAccountID] ?? [:]
            if (stored[accountID] ?? []) != list {
                stored[accountID] = list.isEmpty ? nil : list
                preferences[.blockedPlayersByOGSAccountID] = stored
            }
        }
        guard accountID == blockedPlayersAccountID else { return }
        blockedPlayersListAccountID = accountID
        if blockedPlayersByID != blocked { blockedPlayersByID = blocked }
        let chatBlocked = Set(blocked.values.lazy.filter(\.blockChat).map(\.playerID))
        if chatBlockedPlayerIDs != chatBlocked { chatBlockedPlayerIDs = chatBlocked }
        // A player no longer ignored loses the exemption of what was sent to
        // them meanwhile, so blocking them again empties their thread as any
        // new block does.
        localIgnoredMessageSends = localIgnoredMessageSends.filter { chatBlocked.contains($0.key) }
        removeHiddenPrivateMessageConversations()
        applyBlockedPlayersToOpenChallenges()
    }

    /// Makes the list in memory that of the account this window follows,
    /// as stored at that account's last read, until the next one. Another
    /// account's sign-in, here or in another window, and a sign-out, leave
    /// nothing of the earlier account's list. Only a service that keeps its
    /// account's state in `preferences` has a stored list.
    private func followBlockedPlayersAccount() {
        guard usesStoredAccount else { return }
        let accountID = blockedPlayersAccountID
        guard accountID != blockedPlayersListAccountID else { return }
        resetBlockedPlayers()
        let stored = accountID.flatMap { preferences[.blockedPlayersByOGSAccountID]?[$0] } ?? []
        applyBlockedPlayers(stored, for: accountID, persists: false)
    }

    /// Forgets the list a sign-out or another account's sign-in leaves
    /// behind, and any read still under way. What was stored stays, by
    /// account, for that account's next sign-in.
    private func resetBlockedPlayers() {
        blockedPlayersRequestID = nil
        blockedPlayersRequest?.cancel()
        blockedPlayersRequest = nil
        blockedPlayersListAccountID = nil
        superchatModeratorIDs.removeAll()
        if !blockedPlayersByID.isEmpty { blockedPlayersByID.removeAll() }
        if !chatBlockedPlayerIDs.isEmpty { chatBlockedPlayerIDs.removeAll() }
    }

    /// Whether the conversation with `peerID` is hidden: the account ignores
    /// the player (`block_chat`). The web client drops such a conversation
    /// in both directions (PrivateChat.tsx), a moderator's included. A
    /// moderator is exempt only while their superchat is on: OGS says a
    /// superchat must not be ignored (Goban ServerToClient.ts,
    /// `private-message`), and a new connection learns of one only from the
    /// replay of the moderator's conversation. On means one this window's
    /// connection heard start and not end, or one the account's cover holds
    /// as on, a later launch included. After its end the moderator is
    /// ignored again like anyone else.
    private func hidesPrivateMessages(withPeer peerID: Int) -> Bool {
        guard chatBlockedPlayerIDs.contains(peerID) else { return false }
        if superchatModeratorIDs.contains(peerID) { return false }
        #if MAIN_APP || TESTING
        // The window's mirror of the cover, which is current while the
        // store is still publishing a change.
        if superchatCover?.moderators.contains(where: { $0.id == peerID && $0.isOn }) == true {
            return false
        }
        #endif
        return true
    }

    /// Whether the account's cover still shows the conversation with
    /// `peerID`: a superchat that is on, or one that ended and waits for
    /// Done. The conversation of an ignored moderator stays that long, so
    /// the end card has it to show, and goes when the cover does.
    private func superchatCoverShowsConversation(withPeer peerID: Int) -> Bool {
        #if MAIN_APP || TESTING
        return superchatCover?.moderators.contains(where: { $0.id == peerID }) == true
        #else
        return false
        #endif
    }

    /// Whether the end card of the superchat with `peerID` shows `message`:
    /// one written before the superchat ended, as a replay of the
    /// conversation brings it. Each window's card shows the conversation as
    /// it stood at the end, a window opened after the end included.
    private func superchatCoverShowsMessage(_ message: OGSPrivateMessage, withPeer peerID: Int) -> Bool {
        #if MAIN_APP || TESTING
        guard superchatCoverShowsConversation(withPeer: peerID),
              let ending = superchatEndings[peerID] else { return false }
        return message.content.timestamp <= ending.at
        #else
        return false
        #endif
    }

    /// Drops every hidden conversation the service holds, and its place
    /// among the stored recent peers, so the next launch does not ask OGS
    /// for it again. Read markers stay: a player who is no longer blocked
    /// comes back with nothing old marked unread.
    private func removeHiddenPrivateMessageConversations() {
        let hidden = chatBlockedPlayerIDs.filter {
            hidesPrivateMessages(withPeer: $0) && !superchatCoverShowsConversation(withPeer: $0)
        }
        guard !hidden.isEmpty else { return }
        var removedPeers = hidden
        var retainedTimestamps = [Int: Double]()
        for peerID in hidden {
            // A superchat can temporarily add the moderator's whole history to a
            // thread that already showed a local send. At Done keep only those sends.
            if let keys = localIgnoredMessageSends[peerID]?.messageKeys, !keys.isEmpty,
               let messages = privateMessagesByPeerId[peerID] {
                removedPeers.remove(peerID)
                let retained = messages.filter { keys.contains($0.messageKey) }
                if retained.count != messages.count {
                    privateMessagesByPeerId[peerID] = retained
                    _receivedMessagesKeysByPeerId[peerID] = Set(retained.map(\.messageKey))
                    _privateMessagePeersMissingMessages.insert(peerID)
                    retainedTimestamps[peerID] = retained.last?.content.timestamp
                }
                continue
            }
            _receivedMessagesKeysByPeerId.removeValue(forKey: peerID)
            _privateMessagesUIDByPeerId.removeValue(forKey: peerID)
            _privateMessagePeersMissingMessages.remove(peerID)
        }
        if privateMessagesByPeerId.keys.contains(where: removedPeers.contains) {
            privateMessagesByPeerId = privateMessagesByPeerId.filter { !removedPeers.contains($0.key) }
        }
        if !privateMessagesActivePeerIds.isDisjoint(with: removedPeers) {
            privateMessagesActivePeerIds.subtract(removedPeers)
        }
        _calculatePrivateMessageUnreadCount()

        guard usesStoredAccount,
              let accountID = currentPrivateMessageAccountID, accountID > 0 else { return }
        var allPeers = preferences[.recentPrivateMessagePeerIDsByOGSAccountID] ?? [:]
        if let peers = allPeers[accountID], peers.contains(where: removedPeers.contains) {
            allPeers[accountID] = peers.filter { !removedPeers.contains($0) }
            preferences[.recentPrivateMessagePeerIDsByOGSAccountID] = allPeers
        }
        var allTimestamps = preferences[.latestPrivateMessageTimestampByOGSAccountAndPeerID] ?? [:]
        let removedTimestamps = removedPeers.union(retainedTimestamps.keys)
        if let timestamps = allTimestamps[accountID], timestamps.keys.contains(where: removedTimestamps.contains) {
            allTimestamps[accountID] = timestamps.filter { !removedTimestamps.contains($0.key) }
            preferences[.latestPrivateMessageTimestampByOGSAccountAndPeerID] = allTimestamps
        }
        for (peerID, timestamp) in retainedTimestamps {
            rememberRecentPrivateMessagePeer(peerID, timestamp: timestamp)
        }
    }

    /// Whether an open challenge is left out of the list of those the user
    /// can accept: its challenger's games are blocked (`block_games`;
    /// `shouldDisplayChallenge` in the web client's challenge_utils.tsx).
    /// The user's own challenges and the rengo challenges they have joined
    /// are kept in other lists, which this leaves alone, and challenges sent
    /// to the user directly are not filtered, on the web client or here.
    private func hidesOpenChallenge(_ challenge: OGSSeekgraphChallenge) -> Bool {
        guard let challengerID = challenge.challenger?.id else { return false }
        return blockedPlayersByID[challengerID]?.blockGames == true
    }

    /// Takes newly blocked players' open challenges out of the eligible
    /// list, and puts back those of players no longer blocked that the seek
    /// graph still lists.
    private func applyBlockedPlayersToOpenChallenges() {
        var eligible = eligibleOpenChallengeById.filter { !hidesOpenChallenge($0.value) }
        for (id, challenge) in openChallengeById {
            // The window may have adopted a different account since these rows were listed.
            guard let user, challenge.isUserEligible(user: user) else {
                eligible.removeValue(forKey: id)
                continue
            }
            guard eligible[id] == nil, !hidesOpenChallenge(challenge) else { continue }
            var challenge = challenge
            // The challenger may have been cached while the challenge was hidden.
            if let challengerID = challenge.challenger?.id {
                if let cachedUser = cachedUsersById[challengerID] {
                    challenge.challenger = OGSUser.mergeUserInfoFromCache(user: challenge.challenger,
                                                                         cachedUser: cachedUser)
                }
                cachedUserIds.insert(challengerID)
            }
            eligible[id] = challenge
        }
        if eligible.count != eligibleOpenChallengeById.count
            || Set(eligible.keys) != Set(eligibleOpenChallengeById.keys) {
            eligibleOpenChallengeById = eligible
        }
    }
    
    func searchByUsername(keyword: String) -> AnyPublisher<[OGSUser], Error> {
        if let profiles = playerProfilesById {
            let matches = profiles.values.map(\.user).filter {
                $0.username.range(of: keyword, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }.sorted {
                $0.username.localizedStandardCompare($1.username) == .orderedAscending
            }
            return Just(matches).setFailureType(to: Error.self).eraseToAnyPublisher()
        }
        return Future<[OGSUser], Error> { promise in
            self.httpClient.session.request("\(self.ogsRoot)/api/v1/ui/omniSearch", parameters: ["q": keyword])
                .validate().responseJSON { response in
                    switch response.result {
                    case .success(let data):
                        if let players = (data as? [String: Any] ?? [:])["players"] as? [[String: Any]] {
                            let decoder = DictionaryDecoder()
                            decoder.keyDecodingStrategy = .convertFromSnakeCase
                            var result = [OGSUser]()
                            for player in players {
                                if let user = try? decoder.decode(OGSUser.self, from: player) {
                                    result.append(user)
                                }
                            }
                            promise(.success(result))
                        } else {
                            promise(.failure(OGSServiceError.invalidJSON))
                        }
                    case .failure(let error):
                        promise(.failure(error))
                    }
                }
        }.eraseToAnyPublisher()
    }
    
    /// The next keepalive tick for this account's open live challenges. At
    /// most one is pending, so a service never runs two loops; nil means the
    /// loop is stopped.
    private var openLiveChallengeKeepAlive: Cancellable?

    /// Starts the keepalive loop if it is stopped. Safe to call from any
    /// event that may list an open live challenge.
    func startKeepAliveForOpenLiveChallengesIfNeeded() {
        guard openLiveChallengeKeepAlive == nil else {
            return
        }
        sendKeepAliveSignalForOpenLiveChallenges()
    }

    private func stopKeepAliveForOpenLiveChallenges() {
        openLiveChallengeKeepAlive?.cancel()
        openLiveChallengeKeepAlive = nil
    }

    /// Sends one keepalive per open live challenge and schedules the next
    /// tick. Every exit leaves the loop either scheduled or stopped, so a
    /// later event can always start it again.
    private func sendKeepAliveSignalForOpenLiveChallenges() {
        stopKeepAliveForOpenLiveChallenges()
        // Socket authentication starts the loop again.
        guard ogsWebsocket.opened, ogsWebsocket.authenticated else {
            return
        }

        let challenges = openChallengeSentById.values.filter { OGSService.isWaitingLive($0.game) }
        // The next seek graph event that lists one starts the loop again.
        guard !challenges.isEmpty else {
            return
        }

        for challenge in challenges {
            ogsWebsocket.emit(command: "challenge/keepalive", data: ["challenge_id": challenge.id, "game_id": challenge.game.id])
        }
        openLiveChallengeKeepAlive = keepAliveScheduler.schedule(after: 1) { [weak self] in
            self?.sendKeepAliveSignalForOpenLiveChallenges()
        }
    }
    
    /// Publishes the new challenge's id, which an open challenge also carries
    /// once it arrives through the seek graph. Until then an open send holds
    /// the seek graph, so the challenge is listed, and a live one kept alive,
    /// even if the screen that sent it closes first.
    func sendChallenge(opponent: OGSUser?, challenge: OGSChallengeTemplate) -> AnyPublisher<Int, Error> {
        var challenge = challenge
        if !challenge.useCustomKomi {
            challenge.game.komi = nil
        }
        return Future<Int, Error> { [self] promise in
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            var url = "\(self.ogsRoot)/api/v1/challenges"
            if let opponentId = opponent?.id {
                url = "\(self.ogsRoot)/api/v1/players/\(opponentId)/challenge"
            }
            if let csrfToken = self.ogsUIConfig?.csrfToken {
                // Taken before the request, so the hold sees the challenge even
                // if the seek graph lists it before the response arrives.
                let account = self.authenticationGeneration
                let settleHold = self.holdSeekGraph(forChallengeTo: opponent)
                let finish: (Result<Int, Error>) -> Void = { [weak self] result in
                    let answer: Result<Int, Error> = self?.authenticationGeneration == account
                        ? result : .failure(OGSServiceError.staleAuthenticationContext)
                    settleHold?(answer)
                    promise(answer)
                }
                self.httpClient.session.request(
                    url,
                    method: .post,
                    parameters: challenge,
                    encoder: JSONParameterEncoder(encoder: encoder),
                    headers: ["x-csrftoken": csrfToken, "referer": "\(self.ogsRoot)/play"]
                ).validate().responseJSON { response in
                    switch response.result {
                    case .success(let data):
                        guard let result = data as? [String: Any],
                              result["status"] as? String == "ok",
                              let challengeID = Self.positiveJSONID(result["challenge"]),
                              Self.gameID(inChallengeResponse: result) != nil else {
                            finish(.failure(OGSServiceError.invalidJSON))
                            return
                        }
                        finish(.success(challengeID))
                    case .failure(let error):
                        finish(.failure(error))
                    }
                }
            } else {
                promise(.failure(OGSServiceError.notLoggedIn))
            }
        }.eraseToAnyPublisher()
    }
    
    /// An open challenge reaches the waiting list, and a live one its
    /// keepalive, only through the seek graph, which the screen that sent it
    /// may release before the challenge is listed. So each open send holds
    /// the seek graph itself (see `SeekGraphSendHold`), and the returned
    /// closure tells the hold how the send ended. A direct challenge never
    /// appears in the seek graph, and extensions never send challenges, so
    /// neither holds it.
    private func holdSeekGraph(forChallengeTo opponent: OGSUser?) -> ((Result<Int, Error>) -> Void)? {
        #if MAIN_APP || TESTING
        guard opponent == nil else { return nil }
        let hold = SeekGraphSendHold(service: self)
        return { result in
            switch result {
            case .success(let challengeID):
                hold.challengeSent(id: challengeID, isOpen: true)
            case .failure:
                hold.release()
            }
        }
        #else
        return nil
        #endif
    }

    private enum PreferredSettingEdit {
        case add(OGSChallengeTemplate)
        case remove(OGSChallengeTemplate)
        case replace(OGSChallengeTemplate, with: OGSChallengeTemplate)

        /// Compare templates as the store reads them. The editor also has
        /// transient player information and omits several wire defaults.
        private func stored(_ challenge: OGSChallengeTemplate) throws -> OGSChallengeTemplate {
            var setting = challenge
            if !setting.useCustomKomi { setting.game.komi = nil }
            return try JSONDecoder().decode(OGSChallengeTemplate.self, from: JSONEncoder().encode(setting))
        }

        func applying(to record: OGSRemoteSettingValue<[OGSChallengeTemplate]>?) throws
            -> (settings: [OGSChallengeTemplate], value: [[String: Any]])? {
            var settings = record?.value ?? []
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            let source = try record?.sourceJSON ?? encoder.encode(settings)
            guard var rows = try JSONSerialization.jsonObject(with: source) as? [[String: Any]],
                  rows.count == settings.count else { throw OGSServiceError.invalidJSON }

            func row(_ setting: OGSChallengeTemplate) throws -> [String: Any] {
                let data = try encoder.encode(setting)
                guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw OGSServiceError.invalidJSON
                }
                return value
            }

            // An older row may retain a number with automatic komi.
            // Normalize for comparison only. Keep the original JSON, with
            // any fields this client does not understand, on a no-op.
            func contains(_ setting: OGSChallengeTemplate) throws -> Bool {
                try settings.contains { try stored($0) == setting }
            }

            switch self {
            case .add(let challenge):
                let setting = try stored(challenge)
                guard try !contains(setting) else { return nil }
                settings.append(setting)
                rows.append(try row(setting))
            case .remove(let original):
                guard let index = settings.firstIndex(of: original) else { return nil }
                settings.remove(at: index)
                rows.remove(at: index)
            case .replace(let original, let challenge):
                // A stale editor must not bring back a deleted or renamed setup.
                guard let index = settings.firstIndex(of: original) else {
                    throw PreferredSettingError.changed
                }
                let replacement = try stored(challenge)
                guard try stored(original) != replacement else { return nil }
                guard try !contains(replacement) else { throw PreferredSettingError.alreadySaved }
                settings[index] = replacement
                rows[index] = try row(replacement)
            }
            return (settings, rows)
        }
    }

    private enum RemoteStorageSync: Equatable {
        case current
        case loading(UUID)
        case retry
        case unreadable
    }

    private var remoteStorageSync: RemoteStorageSync = .current
    private var unreadableSettingsDate: Date?

    enum PreferredSettingError: Error, Equatable {
        case loading
        case unreadable
        case changed
        case alreadySaved
        case unconfirmed
    }

    private struct PreferredSettingRequest {
        let id = UUID()
        let edit: PreferredSettingEdit
        let accountID: Int
        let authentication: UInt
        let socket: UUID
        let finish: (Result<Void, Error>) -> Void
    }

    // OGS replaces the entire list. All windows of a LiveAccount share this
    // queue, and each edit starts from the preceding acknowledged list.
    private var preferredSettingRequests: [PreferredSettingRequest] = []

    private var remoteStorageAccountID: Int? {
        guard usesStoredAccount, isLoggedIn, let user, user.id > 0, user.anonymous != true,
              ogsUIConfig?.user.id == user.id, ogsWebsocket.authenticated,
              ogsWebsocket.authenticatedUserID == user.id else { return nil }
        return user.id
    }

    func addPreferredGameSetting(challenge: OGSChallengeTemplate) -> AnyPublisher<Void, Error> {
        enqueuePreferredSetting(.add(challenge))
    }

    func removePreferredGameSetting(challenge: OGSChallengeTemplate) -> AnyPublisher<Void, Error> {
        enqueuePreferredSetting(.remove(challenge))
    }

    func replacePreferredGameSetting(oldChallenge: OGSChallengeTemplate, newChallenge: OGSChallengeTemplate) -> AnyPublisher<Void, Error> {
        enqueuePreferredSetting(.replace(oldChallenge, with: newChallenge))
    }

    private func enqueuePreferredSetting(_ edit: PreferredSettingEdit) -> AnyPublisher<Void, Error> {
        guard let accountID = remoteStorageAccountID else {
            return Fail(error: OGSServiceError.notLoggedIn).eraseToAnyPublisher()
        }
        switch remoteStorageSync {
        case .current:
            break
        case .unreadable:
            return Fail(error: PreferredSettingError.unreadable).eraseToAnyPublisher()
        case .retry:
            syncRemoteStorage()
            fallthrough
        case .loading:
            return Fail(error: PreferredSettingError.loading).eraseToAnyPublisher()
        }
        return Future<Void, Error> { promise in
            self.preferredSettingRequests.append(PreferredSettingRequest(
                edit: edit, accountID: accountID, authentication: self.authenticationGeneration,
                socket: self.socketAuthenticationGeneration, finish: promise
            ))
            if self.preferredSettingRequests.count == 1 { self.sendNextPreferredSetting() }
        }.eraseToAnyPublisher()
    }

    private func isCurrent(_ request: PreferredSettingRequest) -> Bool {
        request.accountID == remoteStorageAccountID && request.authentication == authenticationGeneration
            && request.socket == socketAuthenticationGeneration
    }

    private func sendNextPreferredSetting() {
        guard let request = preferredSettingRequests.first else { return }
        guard isCurrent(request) else {
            cancelPreferredSettingChanges()
            return
        }

        let before = remoteSettings.record(for: .preferredGameSettings)
        let proposed: [OGSChallengeTemplate]
        let value: [[String: Any]]
        do {
            guard let change = try request.edit.applying(to: before) else {
                finishPreferredSetting(.success(()))
                return
            }
            (proposed, value) = change
        } catch {
            finishPreferredSetting(.failure(error))
            return
        }

        let key = remoteSettings.remoteName(key: .preferredGameSettings)
        let id = request.id
        ogsWebsocket.emit(command: "remote_storage/set", data: [
            "key": key, "value": value, "replication": OGSRemoteReplication.RemoteOverwritesLocal.rawValue
        ]) { [weak self] response, error in
            guard let self, let active = self.preferredSettingRequests.first, active.id == id else { return }
            guard self.isCurrent(active) else {
                self.cancelPreferredSettingChanges()
                return
            }
            // The server can report error/retry in the payload even when
            // the socket reports no transport error.
            guard error == nil, let reply = response as? [String: Any],
                  reply["success"] as? Bool == true, reply["error"] == nil, reply["retry"] as? Bool != true else {
                // A transport timeout can race a successful server write.
                // Refresh the list before accepting another whole-list edit.
                if self.enablesAppSideEffects { self.syncRemoteStorage() }
                self.cancelPreferredSettingChanges(PreferredSettingError.unconfirmed)
                return
            }

            let current = self.remoteSettings.record(for: .preferredGameSettings)
            if current?.value != proposed {
                guard current?.value == before?.value, current?.sourceJSON == before?.sourceJSON else {
                    self.cancelPreferredSettingChanges(PreferredSettingError.changed)
                    return
                }
                guard self.remoteSettings.saveIfValid(
                    settings: value, remoteName: key, replication: .RemoteOverwritesLocal, modified: Date()
                ) else {
                    self.remoteStorageSync = .retry
                    self.cancelPreferredSettingChanges(PreferredSettingError.unconfirmed)
                    return
                }
            }
            self.preferredGameSettings = Set(self.remoteSettings[.preferredGameSettings] ?? [])
            guard self.preferredSettingRequests.first?.id == id else { return }
            self.finishPreferredSetting(.success(()))
        }
    }

    private func finishPreferredSetting(_ result: Result<Void, Error>) {
        let completed = preferredSettingRequests.removeFirst()
        let nextID = preferredSettingRequests.first?.id
        completed.finish(result)
        // A subscriber can sign out or start a new queue synchronously.
        if let nextID, preferredSettingRequests.first?.id == nextID { sendNextPreferredSetting() }
    }

    private func cancelPreferredSettingChanges(_ error: Error = OGSServiceError.staleAuthenticationContext) {
        let pending = preferredSettingRequests
        preferredSettingRequests.removeAll()
        for request in pending { request.finish(.failure(error)) }
    }

    func isOnUserTurn(game: Game) -> Bool {
        guard let userId = user?.id else {
            return false
        }
        return game.requiresUserAction(forPlayerWithId: userId)
    }
    
    func subscribeToAutomatchAvailability(for owner: UUID) {
        automatchAvailabilityOwners.insert(owner)
        reconcileAutomatchAvailabilitySubscription()
    }

    func unsubscribeFromAutomatchAvailability(for owner: UUID) {
        guard automatchAvailabilityOwners.remove(owner) != nil else { return }
        popularityRequests.removeValue(forKey: owner)?.request.cancel()
        quickMatchPopularityByOwner[owner] = nil
        guard !wantsAutomatchAvailability else { return }
        automatchAvailableEntryByID.removeAll()

        guard automatchAvailabilitySubscribed else { return }
        if ogsWebsocket.opened {
            ogsWebsocket.emit(
                command: "automatch/available/unsubscribe"
            )
        }
        automatchAvailabilitySubscribed = false
    }

    func quickMatchPopularityStats(for owner: UUID) -> OGSQuickMatchPopularityStats {
        quickMatchPopularityByOwner[owner] ?? initialPopularity
    }

    func refreshQuickMatchPopularityStats(
        for owner: UUID,
        userRank: Double,
        lowerRankDifference: Int,
        upperRankDifference: Int
    ) {
        guard
            automatchAvailabilityOwners.contains(owner),
            let ranks = OGSQuickMatchPopularityStats.rankQueryParameter(
                userRank: userRank,
                lowerRankDifference: lowerRankDifference,
                upperRankDifference: upperRankDifference
            )
        else {
            return
        }
        let generation = UUID()
        popularityRequests.removeValue(forKey: owner)?.request.cancel()
        let request = httpClient.session.request(
            "\(ogsRoot)/termination-api/automatch-stats",
            parameters: [
                "ranks": ranks
            ]
        )
        .validate()
        popularityRequests[owner] = (generation, request)
        request.responseJSON { [weak self] response in
            guard let self,
                  self.popularityRequests[owner]?.generation == generation else {
                return
            }
            self.popularityRequests[owner] = nil
            guard case .success(let object) = response.result,
                  let stats = OGSQuickMatchPopularityStats(
                    jsonObject: object
                  ) else {
                // Preserve the last valid snapshot through transient or
                // malformed responses. A valid empty object still clears it.
                return
            }
            self.quickMatchPopularityByOwner[owner] = stats
        }
    }

    private func reconcileAutomatchAvailabilitySubscription() {
        guard
            wantsAutomatchAvailability,
            ogsWebsocket.opened,
            ogsWebsocket.authenticated,
            !automatchAvailabilitySubscribed
        else {
            return
        }
        automatchAvailableEntryByID.removeAll()
        ogsWebsocket.emit(command: "automatch/available/subscribe")
        automatchAvailabilitySubscribed = true
    }

    func findAutomatch(entry: OGSAutomatchEntry, found: ((Int) -> Void)? = nil) -> Bool {
        guard ogsWebsocket.opened, ogsWebsocket.authenticated else {
            return false
        }

        let isLiveSearch = entry.timeControlSpeed != .correspondence
        // OGS permits several correspondence searches, but a new live UUID
        // replaces the user's current live search. Recheck the reconciled
        // collection here so a stale UI tap cannot perform that replacement.
        guard !isLiveSearch
                || (!isReconcilingAutomatches
                    && activeLiveAutomatchEntry == nil) else {
            return false
        }

        if isLiveSearch {
            locallyRequestedLiveAutomatch = (entry.uuid, found)
        }
        let submissionClientTime = currentTime()
        localAutomatchSubmissionTimingByUUID[entry.uuid] =
            LocalAutomatchSubmissionTiming(
                clientTimestamp: submissionClientTime,
                serverTimestampAtSubmission: serverTime(
                    forClientTimestamp: submissionClientTime
                )
            )
        // Keep outbound entries in the same source used by banners and the
        // management screen. A missing server echo is not proof of rejection;
        // the entry remains until an explicit event or a bounded list replay
        // confirms that OGS no longer knows the UUID.
        autoMatchEntryById[entry.uuid] = entry
        unconfirmedAutomatchEntryIDs.insert(entry.uuid)
        ogsWebsocket.emit(command: "automatch/find_match", data: entry.jsonObject)
        scheduleAutomatchConfirmationCheck(for: entry.uuid)
        return true
    }

    private func scheduleAutomatchConfirmationCheck(for uuid: String) {
        let confirmationTimeout = automatchConfirmationTimeout
        Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(confirmationTimeout))
            } catch {
                return
            }
            self?.handleAutomatchConfirmationTimeout(for: uuid)
        }
    }

    /// Handles one request's confirmation deadline. Keeping the UUID explicit
    /// prevents an older request's timer from acting on a newer request that
    /// happens to be the current member of the global unconfirmed set.
    ///
    /// Internal visibility provides a clock-free seam for lifecycle tests.
    func handleAutomatchConfirmationTimeout(for uuid: String) {
        guard unconfirmedAutomatchEntryIDs.contains(uuid),
              autoMatchEntryById[uuid] != nil,
              ogsWebsocket.opened,
              ogsWebsocket.authenticated else {
            return
        }
        automatchIDsPendingReconciliation.insert(uuid)
        beginPendingAutomatchReconciliationIfPossible()
    }

    private func beginPendingAutomatchReconciliationIfPossible() {
        guard ogsWebsocket.opened,
              ogsWebsocket.authenticated,
              !isReconcilingAutomatches else {
            return
        }

        automatchIDsPendingReconciliation.formIntersection(
            unconfirmedAutomatchEntryIDs
        )
        automatchIDsPendingReconciliation.formIntersection(
            Set(autoMatchEntryById.keys)
        )
        guard !automatchIDsPendingReconciliation.isEmpty else { return }

        let candidates = automatchIDsPendingReconciliation
        automatchIDsPendingReconciliation.removeAll()
        beginAutomatchReconciliation(candidates: candidates)
    }

    private func beginAutomatchReconciliation(
        candidates: Set<String>,
        queuesRealtimeGameStartedNotifications: Bool = false
    ) {
        let reconciliationGeneration = UUID()
        automatchReconciliationGeneration = reconciliationGeneration
        pendingRealtimeGameStartedNotifications =
            queuesRealtimeGameStartedNotifications
            ? PendingRealtimeGameStartedNotifications(
                reconciliationGeneration: reconciliationGeneration
            )
            : nil
        automatchIDsAwaitingReplay = candidates.intersection(
            Set(autoMatchEntryById.keys)
        )
        isReconcilingAutomatches = true
        ogsWebsocket.emit(
            command: "automatch/list",
            data: [String: Any]()
        )

        let reconciliationTimeout = automatchReconciliationTimeout
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(reconciliationTimeout))
            guard let self,
                  self.automatchReconciliationGeneration
                    == reconciliationGeneration else {
                return
            }

            let missingIDs = self.automatchIDsAwaitingReplay.sorted()
            self.automatchIDsAwaitingReplay.removeAll()
            self.isReconcilingAutomatches = false
            for uuid in missingIDs {
                guard self.autoMatchEntryById.removeValue(forKey: uuid)
                        != nil else {
                    continue
                }
                self.unconfirmedAutomatchEntryIDs.remove(uuid)
                self.automatchIDsPendingReconciliation.remove(uuid)
                self.localAutomatchSubmissionTimingByUUID.removeValue(
                    forKey: uuid
                )
                if self.locallyRequestedLiveAutomatch?.uuid == uuid {
                    self.locallyRequestedLiveAutomatch = nil
                }
                self.publishAutomatchLifecycleEvent(
                    .notFoundAfterReconciliation(uuid: uuid)
                )
            }
            self.resolvePendingRealtimeGameStartedNotifications(
                for: reconciliationGeneration
            )
            self.beginPendingAutomatchReconciliationIfPossible()
        }
    }
    
    @discardableResult
    func cancelAutomatch(entry: OGSAutomatchEntry) -> Bool {
        guard ogsWebsocket.opened, ogsWebsocket.authenticated else {
            return false
        }
        
        ogsWebsocket.emit(command: "automatch/cancel", data: ["uuid": entry.uuid])
        return true
    }

    private func publishAutomatchLifecycleEvent(
        _ kind: OGSAutomatchLifecycleEvent.Kind
    ) {
        let event = OGSAutomatchLifecycleEvent(kind: kind)
        automatchLifecycleEvents.send(event)
    }
    
    private static let maximumRecentPrivateMessagePeers = 50

    private var currentPrivateMessageAccountID: Int? {
        if usesStoredAccount {
            guard let accountID = ogsUIConfig?.user.id,
                  accountID > 0, user?.id == accountID else { return nil }
            return accountID
        }
        return user?.id
    }

    /// The account whose cover this window shows: the stored sign-in every
    /// window shares, also before this one has followed a change of it. A
    /// fixture or preview service uses its own user, while it is signed in.
    var superchatCoverAccountID: Int? {
        let id = usesStoredAccount ? ogsUIConfig?.user.id : (isLoggedIn ? user?.id : nil)
        return id.flatMap { $0 > 0 ? $0 : nil }
    }

    /// The account this window hears and answers superchats for: its own,
    /// when its socket last authenticated as it. Fixture and preview
    /// services have no real socket, so their user stands in.
    var superchatAccountID: Int? {
        guard let accountID = currentPrivateMessageAccountID, accountID > 0 else { return nil }
        guard usesStoredAccount else { return accountID }
        return ogsWebsocket.authenticatedUserID == accountID ? accountID : nil
    }

    private func migrateLegacyPrivateMessageReadMarkers(for accountID: Int?) {
        guard let accountID, accountID > 0,
              let legacyMarkers = preferences[.lastSeenPrivateMessageByOGSUserId],
              !legacyMarkers.isEmpty else { return }
        var allMarkers = preferences[.lastSeenPrivateMessageByOGSAccountAndPeerID] ?? [:]
        var accountMarkers = allMarkers[accountID] ?? [:]
        for (peerID, timestamp) in legacyMarkers {
            accountMarkers[peerID] = max(accountMarkers[peerID] ?? 0, timestamp)
        }
        allMarkers[accountID] = accountMarkers
        preferences[.lastSeenPrivateMessageByOGSAccountAndPeerID] = allMarkers
        preferences.reset(.lastSeenPrivateMessageByOGSUserId)
    }

    private func resetPrivateMessageState() {
        _receivedMessagesKeysByPeerId.removeAll()
        _privateMessagesUIDByPeerId.removeAll()
        _privateMessagePeersMissingMessages.removeAll()
        localIgnoredMessageSends.removeAll()
        privateMessagesByPeerId.removeAll()
        privateMessagesActivePeerIds.removeAll()
        privateMessagesUnreadPeerIds.removeAll()
        privateMessagesUnreadCount = 0
    }

    private func rememberRecentPrivateMessagePeer(_ peerID: Int, timestamp: Double) {
        guard usesStoredAccount,
              let accountID = currentPrivateMessageAccountID, accountID > 0,
              peerID > 0 else { return }
        var allPeers = preferences[.recentPrivateMessagePeerIDsByOGSAccountID] ?? [:]
        var accountPeers = allPeers[accountID] ?? []
        var allTimestamps = preferences[.latestPrivateMessageTimestampByOGSAccountAndPeerID] ?? [:]
        var accountTimestamps = allTimestamps[accountID] ?? [:]
        let wasKnown = accountPeers.contains(peerID)
        let previousTimestamp = accountTimestamps[peerID]
        if wasKnown, let previousTimestamp, timestamp <= previousTimestamp { return }

        if !wasKnown {
            accountPeers.insert(peerID, at: 0)
        }
        accountTimestamps[peerID] = max(previousTimestamp ?? timestamp, timestamp)

        // Older installations have an ordered peer list without timestamps.
        // Preserve that order until all retained peers have supplied history;
        // evicting during a partial replay would discard an arbitrary peer.
        if accountPeers.allSatisfy({ accountTimestamps[$0] != nil }) {
            let previousRanks = Dictionary(uniqueKeysWithValues: accountPeers.enumerated().map { ($0.element, $0.offset) })
            accountPeers.sort { lhs, rhs in
                let lhsTimestamp = accountTimestamps[lhs] ?? 0
                let rhsTimestamp = accountTimestamps[rhs] ?? 0
                if lhsTimestamp != rhsTimestamp {
                    return lhsTimestamp > rhsTimestamp
                }
                return (previousRanks[lhs] ?? Int.max) < (previousRanks[rhs] ?? Int.max)
            }
        }
        if accountPeers.count > Self.maximumRecentPrivateMessagePeers {
            let evictedPeers = accountPeers.suffix(accountPeers.count - Self.maximumRecentPrivateMessagePeers)
            for evictedPeer in evictedPeers {
                accountTimestamps.removeValue(forKey: evictedPeer)
            }
            accountPeers.removeLast(evictedPeers.count)
        }
        allPeers[accountID] = accountPeers
        allTimestamps[accountID] = accountTimestamps
        preferences[.recentPrivateMessagePeerIDsByOGSAccountID] = allPeers
        preferences[.latestPrivateMessageTimestampByOGSAccountAndPeerID] = allTimestamps
    }

    private func reloadRecentPrivateMessageSessions() {
        guard usesStoredAccount,
              let accountID = currentPrivateMessageAccountID else { return }
        let recentPeers = preferences[.recentPrivateMessagePeerIDsByOGSAccountID]?[accountID] ?? []
        var peerIDs = privateMessagesActivePeerIds.union(recentPeers).filter { $0 > 0 }
        #if MAIN_APP || TESTING
        // OGS re-sends a superchat only as the last frame of its
        // conversation's replay, so ask for every moderator still on the
        // account's cover, even one this window never loaded.
        if let moderators = superchatStore?.covers[accountID]?.moderators {
            peerIDs.formUnion(moderators.filter(\.isOn).map(\.id))
        }
        #endif
        for peerID in peerIDs.sorted() where !hidesPrivateMessages(withPeer: peerID) {
            if _receivedMessagesKeysByPeerId[peerID] == nil {
                setUpNewPeerIfNecessary(peerId: peerID)
            } else {
                ogsWebsocket.emit(command: "chat/pm/load", data: ["player_id": peerID])
            }
        }
    }

    private var _receivedMessagesKeysByPeerId = [Int: Set<String>]()
    private var _privateMessagesUIDByPeerId = [Int: [Int]]()
    /// Peers whose conversation was set up here when the block list dropped
    /// a message of it: what a superchat's start asks OGS for again.
    private var _privateMessagePeersMissingMessages = Set<Int>()
    /// Messages acknowledged for sends from an ordinary thread while this peer
    /// was ignored. Unblocking or changing account detaches the record, so a
    /// delayed acknowledgement from that period cannot exempt a later message.
    private final class LocalIgnoredMessageSends {
        var messageKeys = Set<String>()
    }
    private var localIgnoredMessageSends = [Int: LocalIgnoredMessageSends]()

    func handlePrivateMessage(_ message: OGSPrivateMessage) {
        guard let accountID = currentPrivateMessageAccountID, accountID > 0,
              message.from.id == accountID || message.to.id == accountID else { return }
        let otherPlayerId = message.from.id == accountID ? message.to.id : message.from.id

        if hidesPrivateMessages(withPeer: otherPlayerId) {
            let isOwn = message.from.id == accountID
            let sentHere = isOwn && localIgnoredMessageSends[otherPlayerId]?.messageKeys.contains(message.messageKey) == true
            let shownOnCover = superchatCoverShowsMessage(message, withPeer: otherPlayerId)
                || (isOwn && superchatCoverShowsConversation(withPeer: otherPlayerId))
            if !sentHere && !shownOnCover {
                if _receivedMessagesKeysByPeerId[otherPlayerId] != nil {
                    _privateMessagePeersMissingMessages.insert(otherPlayerId)
                }
                return
            }
        }

        setUpNewPeerIfNecessary(peerId: otherPlayerId)
                
        guard _receivedMessagesKeysByPeerId[otherPlayerId]?.contains(message.messageKey) == false else {
            return
        }
        
        _receivedMessagesKeysByPeerId[otherPlayerId]?.insert(message.messageKey)
        privateMessagesByPeerId[otherPlayerId]?.append(message)
        privateMessagesByPeerId[otherPlayerId]?.sort {
            if $0.content.timestamp == $1.content.timestamp {
                return $0.messageKey < $1.messageKey
            }
            return $0.content.timestamp < $1.content.timestamp
        }
        rememberRecentPrivateMessagePeer(otherPlayerId, timestamp: message.content.timestamp)
        
        _calculatePrivateMessageUnreadCount()
    }
    
    func setUpNewPeerIfNecessary(peerId: Int) {
        guard !usesStoredAccount
            || currentPrivateMessageAccountID != nil else { return }
        if _receivedMessagesKeysByPeerId[peerId] == nil {
            _receivedMessagesKeysByPeerId[peerId] = Set<String>()
            privateMessagesByPeerId[peerId] = [OGSPrivateMessage]()
            _privateMessagesUIDByPeerId[peerId] = [Int.random(in: 0..<100000), 0]
            privateMessagesActivePeerIds.insert(peerId)
            cachedUserIds.insert(peerId)
            ogsWebsocket.emit(command: "chat/pm/load", data: ["player_id": peerId])
        }
    }
    
    /// A moderator's `private-superchat` (Goban ServerToClient.ts:348-365).
    /// Start and end share one shape. OGS sends it to every open connection
    /// and re-sends an active one to each new connection, so the app-wide
    /// store merges copies from every window.
    func handleSuperchat(config: [String: Any]) {
        guard let accountID = superchatAccountID,
              let moderatorID = positiveInteger(config["moderator_id"]),
              let enable = config["enable"] as? Bool else { return }
        // The moderator's own connections hear it too (PrivateChat.tsx:935-941).
        guard moderatorID != accountID else { return }
        // A copy for another account, from a socket still speaking for it.
        if config["player_id"] != nil, positiveInteger(config["player_id"]) != accountID { return }
        // Before the conversation is asked for: while the superchat is on,
        // its replay is never hidden, whatever the account's block list says
        // of the moderator.
        let wasHidden = hidesPrivateMessages(withPeer: moderatorID)
        let wasSetUp = _receivedMessagesKeysByPeerId[moderatorID] != nil
        // Another window's copy can reach the shared cover first, so the
        // moderator need not be hidden any more for this window to have
        // dropped what its replay sent.
        let missedMessages = wasSetUp
            && (wasHidden || _privateMessagePeersMissingMessages.contains(moderatorID))
        if enable {
            superchatModeratorIDs.insert(moderatorID)
        } else {
            superchatModeratorIDs.remove(moderatorID)
        }
        if !hidesPrivateMessages(withPeer: moderatorID) {
            setUpNewPeerIfNecessary(peerId: moderatorID)
            if missedMessages {
                // The conversation was set up while the moderator was still
                // ignored, so what its replay sent was dropped. Ask again:
                // the superchat is the replay's last frame.
                _privateMessagePeersMissingMessages.remove(moderatorID)
                ogsWebsocket.emit(command: "chat/pm/load", data: ["player_id": moderatorID])
            }
        }
        if !enable {
            // An ignored moderator is ignored again from the end on. Where a
            // cover shows the conversation it stays until Done (the store
            // hears of this end below); with no cover it goes now.
            removeHiddenPrivateMessageConversations()
        }
        // Superusers are exempt by is_superuser alone (PrivateChat.tsx:921-934).
        guard user?.isSuperuser != true else { return }
        #if MAIN_APP || TESTING
        superchatStore?.receive(
            enable: enable, moderatorID: moderatorID,
            username: config["moderator_username"] as? String, accountID: accountID,
            endedAt: enable ? nil : superchatEndTime(moderatorID: moderatorID))
        #else
        // The widget and the notification extensions keep no superchat state.
        _ = enable
        #endif
    }

    #if MAIN_APP || TESTING
    /// When a superchat ends now by OGS's clock, which stamps every message,
    /// so Messages can tell which messages came after the end: one this
    /// window hears, or one its connection's wait infers when no re-send
    /// came. Once a pong on this connection has given a sample, the device's
    /// clock is moved by its drift. The end is never before the
    /// conversation's newest message, since every message the window has
    /// came before it.
    private func superchatEndTime(moderatorID: Int) -> TimeInterval {
        // `drift` is the device's clock minus OGS's, in milliseconds.
        let now = currentTime() - (hasFreshServerClockSample ? drift / 1_000 : 0)
        let newest = privateMessagesByPeerId[moderatorID]?.map(\.content.timestamp).max() ?? now
        return max(now, newest)
    }

    /// `superchatEndTime(moderatorID:)` for the store to time an end this
    /// connection's wait infers; nil once this window's service has gone.
    private var superchatEndTimer: (Int) -> TimeInterval? {
        { [weak self] moderatorID in self?.superchatEndTime(moderatorID: moderatorID) }
    }
    #endif

    #if DEBUG && MAIN_APP
    /// Stands in for a reconnect in offline UI-test runs: this window's
    /// socket authenticates again and OGS confirms it, with no re-send, so
    /// the cover lifts after the re-send window (SuperchatDebugCommands).
    func simulateSuperchatReconnectForUITests() {
        guard let accountID = superchatAccountID else { return }
        superchatStore?.connectionAuthenticating(superchatConnection, accountID: accountID, endTime: superchatEndTimer)
        superchatStore?.connectionAnswered(superchatConnection, accountID: accountID, .confirmed)
    }
    #endif

    private func _calculatePrivateMessageUnreadCount() {
        guard let accountID = currentPrivateMessageAccountID, accountID > 0 else {
            if !privateMessagesUnreadPeerIds.isEmpty {
                privateMessagesUnreadPeerIds.removeAll()
            }
            if privateMessagesUnreadCount != 0 {
                privateMessagesUnreadCount = 0
            }
            return
        }
        let readMarkers = preferences[.lastSeenPrivateMessageByOGSAccountAndPeerID]?[accountID] ?? [:]
        var unreadPeerIDs = Set<Int>()
        for (peerID, messages) in privateMessagesByPeerId {
            let lastSeen = readMarkers[peerID] ?? 0
            if messages.contains(where: {
                $0.to.id == accountID && $0.from.id != accountID
                    && $0.content.timestamp > lastSeen
            }) {
                unreadPeerIDs.insert(peerID)
            }
        }
        if privateMessagesUnreadPeerIds != unreadPeerIDs {
            privateMessagesUnreadPeerIds = unreadPeerIDs
        }
        if privateMessagesUnreadCount != unreadPeerIDs.count {
            privateMessagesUnreadCount = unreadPeerIDs.count
        }
    }
    
    func sendPrivateMessage(to peer: OGSUser, message: String) -> AnyPublisher<OGSPrivateMessage, Error> {
        guard let accountID = currentPrivateMessageAccountID else {
            return Fail(error: OGSServiceError.notLoggedIn).eraseToAnyPublisher()
        }
        if _privateMessagesUIDByPeerId[peer.id] == nil {
            _privateMessagesUIDByPeerId[peer.id] = [Int.random(in: 0..<100000), 0]
        }

        return Future<OGSPrivateMessage, Error> { promise in
            var uid = self._privateMessagesUIDByPeerId[peer.id]!
            uid[1] += 1
            self._privateMessagesUIDByPeerId[peer.id] = uid
            // Capture the ordinary thread at submission. An acknowledgement
            // for the cover can arrive after Done, when no cover is visible.
            let localSends: LocalIgnoredMessageSends?
            if self.hidesPrivateMessages(withPeer: peer.id) && !self.superchatCoverShowsConversation(withPeer: peer.id) {
                localSends = self.localIgnoredMessageSends[peer.id] ?? LocalIgnoredMessageSends()
                self.localIgnoredMessageSends[peer.id] = localSends
            } else {
                localSends = nil
            }
            self.ogsWebsocket.emit(command: "chat/pm", data: [
                "player_id": peer.id,
                "username": peer.username,
                "uid": "\(String(uid[0], radix: 36)).\(uid[1])",
                "message": message
            ]) { data, error in
                if let error {
                    let wasDefinitelyNotSent = error["not_sent"] != nil
                        || error["encoding"] != nil
                        || (error["connection"] == nil && error["timeout"] == nil)
                    if wasDefinitelyNotSent {
                        promise(.failure(OGSPrivateMessageSendError.notSent))
                        return
                    }
                }
                if let messageData = data as? [String: Any] {
                    if let message = try? self.dictionaryDecoder.decode(OGSPrivateMessage.self, from: messageData),
                       self.currentPrivateMessageAccountID == accountID,
                       message.from.id == accountID, message.to.id == peer.id {
                        if let localSends, self.localIgnoredMessageSends[peer.id] === localSends {
                            localSends.messageKeys.insert(message.messageKey)
                        }
                        self.handlePrivateMessage(message)
                        promise(.success(message))
                        return
                    }
                }
                promise(.failure(OGSServiceError.invalidJSON))
            }
        }.eraseToAnyPublisher()
    }
    
    func markPrivateMessageThreadAsRead(peerId: Int) {
        guard let accountID = currentPrivateMessageAccountID, accountID > 0,
              let latestIncomingTimestamp = privateMessagesByPeerId[peerId]?
                .filter({ $0.to.id == accountID && $0.from.id != accountID })
                .map(\.content.timestamp).max() else { return }
        var allMarkers = preferences[.lastSeenPrivateMessageByOGSAccountAndPeerID] ?? [:]
        var accountMarkers = allMarkers[accountID] ?? [:]
        guard latestIncomingTimestamp > (accountMarkers[peerId] ?? 0) else {
            _calculatePrivateMessageUnreadCount()
            return
        }
        accountMarkers[peerId] = latestIncomingTimestamp
        allMarkers[accountID] = accountMarkers
        preferences[.lastSeenPrivateMessageByOGSAccountAndPeerID] = allMarkers
        _calculatePrivateMessageUnreadCount()
        NotificationCenter.default.post(
            name: Self.privateMessageReadMarkersChanged,
            object: preferences,
            userInfo: ["accountID": accountID]
        )
    }
    
    func joinChatChannel(_ channel: String) {
        guard ogsWebsocket.opened else {
            ogsWebsocket.onConnectTasks.append {
                self.joinChatChannel(channel)
            }
            return
        }
        
        ogsWebsocket.emit(command: "chat/join", data: ["channel": channel])
    }
    
    func leaveChatChannel(_ channel: String) {
        guard ogsWebsocket.opened else {
            return
        }
        
        ogsWebsocket.emit(command: "chat/part", data: ["channel": channel])
    }
    
    @Published private(set) public var sitewiseLiveGamesCount: Int?
    @Published private(set) public var sitewiseCorrespondenceGamesCount: Int?
    
    func subscribeToGameCount() {
        wantsGameCount = true
        guard ogsWebsocket.opened, !receivesGameCount else { return }
        receivesGameCount = true
        ogsWebsocket.emit(command: "gamelist/count/subscribe", data: ["channel": ""])
    }
    
    func unsubscribeFromGameCount() {
        wantsGameCount = false
        if ogsWebsocket.opened, receivesGameCount {
            ogsWebsocket.emit(command: "gamelist/count/unsubscribe", data: ["channel": ""])
        }
        receivesGameCount = false
        sitewiseLiveGamesCount = nil
        sitewiseCorrespondenceGamesCount = nil
    }
    
    private func resetRemoteStorage() {
        unreadableSettingsDate = nil
        remoteStorageSync = .current
        cancelPreferredSettingChanges()
        guard usesStoredAccount else { return }
        remoteSettingStore.resetAllSettings()
        preferences.reset(.ogsRemoteStorageLastSync)
        preferredGameSettings.removeAll()
    }

    func syncRemoteStorage() {
        guard remoteStorageAccountID != nil else { return }
        // Once after an upgrade, fetch the original server entries for
        // typed-only caches before editing a list of web-created setups.
        let stored = remoteSettings.record(for: .preferredGameSettings)
        if stored != nil && stored?.sourceJSON == nil { preferences.reset(.ogsRemoteStorageLastSync) }
        let since = preferences[.ogsRemoteStorageLastSync]!
        let request = UUID()
        remoteStorageSync = .loading(request)
        ogsWebsocket.emit(command: "remote_storage/sync", data: [
            "since": since.ISO8601Format(.iso8601
                .year()
                .month()
                .day()
                .time(includingFractionalSeconds: true)
                .timeZone(separator: .colon))
        ]) { [weak self] reply, error in
            guard let self, self.remoteStorageSync == .loading(request) else { return }
            let data = reply as? [String: Any]
            if error != nil || data?["error"] != nil || data?["retry"] as? Bool == true {
                self.remoteStorageSync = .retry
            }
        }

        preferredGameSettings = Set(remoteSettings[.preferredGameSettings] ?? [])
    }

    private func finishRemoteStorageSync() {
        // A successful request alone does not say that all rows arrived.
        // An unreadable row must keep protecting the remote list.
        guard remoteStorageAccountID != nil, case .loading = remoteStorageSync else { return }
        remoteStorageSync = unreadableSettingsDate == nil ? .current : .unreadable
    }

    func processRemoteStorageUpdate(data: Any?) {
        guard remoteStorageAccountID != nil, let data = data as? [String: Any],
              let key = data["key"] as? String,
              key == remoteSettings.remoteName(key: .preferredGameSettings) else { return }

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let timestamp = data["modified"] as? String,
              let modified = isoFormatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp),
              modified > preferences[.ogsRemoteStorageLastSync]!,
              modified >= (unreadableSettingsDate ?? .distantPast) else { return }

        guard let value = data["value"] as? [[String: Any]],
              data["replication"] as? Int == OGSRemoteReplication.RemoteOverwritesLocal.rawValue,
              remoteSettings.saveIfValid(
                settings: value, remoteName: key, replication: .RemoteOverwritesLocal, modified: modified
              ) else {
            unreadableSettingsDate = modified
            remoteStorageSync = .unreadable
            cancelPreferredSettingChanges(PreferredSettingError.unreadable)
            return
        }
        unreadableSettingsDate = nil
        if remoteStorageSync == .unreadable { remoteStorageSync = .current }
        preferences[.ogsRemoteStorageLastSync] = modified
        preferredGameSettings = Set(remoteSettings[.preferredGameSettings] ?? [])
    }
}

/// On-device JSON cache for finished-game detail payloads.
///
/// Each game's raw `/api/v1/games/{id}` response is written to its own
/// `{id}.json` file under a dedicated folder in the Caches directory (which is
/// regenerable and excluded from iCloud backup). The whole folder is removed on
/// sign-out via `OGSService.logout()`. Successful writes make a best-effort prune
/// of older cache files to 50,000,000 logical JSON bytes (decimal 50 MB), excluding
/// filesystem overhead and unrelated files. Payloads larger than the budget are
/// not stored and leave existing entries intact. Reads do not refresh dates.
final class FinishedGameCache {
    #if SURROUND_MAC_PUSH_TEST && MAIN_APP
    static let shared = FinishedGameCache(directoryURL: nil)
    #else
    static let shared = FinishedGameCache()
    #endif

    /// Serializes payload reads, writes, pruning, and deletion. Generation and
    /// advisory existence checks do not wait for these potentially long operations.
    private let queue = DispatchQueue(label: "com.honganhkhoa.Surround.FinishedGameCache")
    private let generationLock = NSLock()
    private let fileManager = FileManager.default
    private let directoryURL: URL?
    private let maximumBytes: Int

    /// Bumped by `clear()`. A response that began before a sign-out carries the
    /// older generation and is dropped rather than recreating the cache.
    private var generation = 0

    private convenience init() {
        self.init(directoryURL: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FinishedGames", isDirectory: true))
    }

    init(directoryURL: URL?, maximumBytes: Int = 50_000_000) {
        precondition(maximumBytes > 0)
        self.directoryURL = directoryURL
        self.maximumBytes = maximumBytes
    }

    /// Capture this when a request starts, and hand it back to `store`.
    var currentGeneration: Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generation
    }

    private func fileURL(forGameID gameID: Int) -> URL? {
        return directoryURL?.appendingPathComponent("\(gameID).json")
    }

    func data(forGameID gameID: Int) -> Data? {
        return queue.sync {
            guard let fileURL = fileURL(forGameID: gameID) else {
                return nil
            }
            return try? Data(contentsOf: fileURL)
        }
    }

    /// Advisory only: payload reads validate the entry on the serialized queue.
    func contains(gameID: Int) -> Bool {
        guard let fileURL = fileURL(forGameID: gameID) else { return false }
        return fileManager.fileExists(atPath: fileURL.path)
    }

    func store(_ data: Data, forGameID gameID: Int, ifGeneration expectedGeneration: Int) {
        queue.sync {
            guard data.count <= maximumBytes,
                  expectedGeneration == currentGeneration,
                  let directoryURL,
                  let fileURL = fileURL(forGameID: gameID) else {
                return
            }
            do {
                if !fileManager.fileExists(atPath: directoryURL.path) {
                    try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                }
                try data.write(to: fileURL, options: .atomic)
                prune(protecting: fileURL)
            } catch {
                return
            }
        }
    }

    private func prune(protecting writtenURL: URL) {
        guard let directoryURL else { return }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directoryURL, includingPropertiesForKeys: Array(keys)
        ) else { return }
        var files: [(url: URL, bytes: UInt64, modified: Date)] = []
        var totalBytes: UInt64 = 0
        for url in contents {
            let stem = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "json", let id = Int(stem), String(id) == stem else { continue }
            guard let values = try? url.resourceValues(forKeys: keys),
                  let isRegularFile = values.isRegularFile,
                  let isSymbolicLink = values.isSymbolicLink else { return }
            guard isRegularFile, !isSymbolicLink else { continue }
            guard let size = values.fileSize, size >= 0 else { return }
            let bytes = UInt64(size)
            files.append((url, bytes, values.contentModificationDate ?? .distantPast))
            let sum = totalBytes.addingReportingOverflow(bytes)
            guard !sum.overflow else { return }
            totalBytes = sum.partialValue
        }
        guard totalBytes > UInt64(maximumBytes) else { return }
        files.sort {
            if $0.modified != $1.modified { return $0.modified < $1.modified }
            return $0.url.lastPathComponent < $1.url.lastPathComponent
        }
        for file in files where file.url.lastPathComponent != writtenURL.lastPathComponent {
            guard totalBytes > UInt64(maximumBytes) else { break }
            do {
                try fileManager.removeItem(at: file.url)
                totalBytes -= file.bytes
            } catch {
                continue
            }
        }
    }

    /// Invalidates in-flight stores immediately; physical deletion is queued.
    func clear() {
        generationLock.lock()
        generation += 1
        // Enqueue deletion before exposing the new generation, so subsequent
        // reads and writes cannot run ahead of this clear on the I/O queue.
        queue.async {
            if let directoryURL = self.directoryURL {
                try? self.fileManager.removeItem(at: directoryURL)
            }
        }
        generationLock.unlock()
    }

    /// Strips credential-bearing fields before a payload is persisted.
    ///
    /// An authenticated `/api/v1/games/{id}` response carries a per-game `auth`
    /// token (confirmed against a live server). Nothing in the app reads it, so
    /// it is dropped instead of being written to the caches directory.
    static func sanitized(_ json: [String: Any]) -> [String: Any] {
        var result = strippingSensitiveKeys(json)
        if let gameData = result["gamedata"] as? [String: Any] {
            result["gamedata"] = strippingSensitiveKeys(gameData)
        }
        return result
    }

    private static func strippingSensitiveKeys(_ dictionary: [String: Any]) -> [String: Any] {
        var result = dictionary
        for key in dictionary.keys {
            let lowercased = key.lowercased()
            if lowercased == "auth" || lowercased.hasSuffix("_auth") || lowercased.hasSuffix("_token") {
                result.removeValue(forKey: key)
            }
        }
        return result
    }
}
