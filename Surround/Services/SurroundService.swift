//
//  SurroundService.swift
//  Surround
//
//  Created by Anh Khoa Hong on 10/28/20.
//

import Foundation
import Alamofire
import Combine
import StoreKit
import Security
#if MAIN_APP
import UIKit
#endif

enum SurroundServiceError: Error {
    case notLoggedIn
    case failedVerification
    case unavailableForOGSEnvironment
}

struct SupporterProduct: Identifiable {
    let id: String
    let displayPrice: String

    /// A tier's number, 1 to 4: the last character of its product id.
    static func tierNumber(ofProductID id: String) -> String {
        String(id.last ?? "1")
    }

    var tierNumber: String { Self.tierNumber(ofProductID: id) }
}

/// Registering without an existing login replaces the server's previous
/// login for this device. Serialize writes even if two windows request a
/// token together, and retain only the latest request while one is running.
struct PushRegistrationQueue {
    private var active: UUID?
    private var cancelled = false
    private var pending: Data?

    mutating func begin(_ token: Data) -> UUID? {
        guard active == nil else {
            pending = token
            return nil
        }
        return reserve()
    }

    var isBusy: Bool { active != nil }

    mutating func reserve() -> UUID {
        precondition(!isBusy)
        let id = UUID()
        active = id
        cancelled = false
        return id
    }

    func accepts(_ id: UUID) -> Bool { active == id && !cancelled }

    mutating func invalidate() {
        // A reply can still arrive after logout. Wait for it before
        // registering a subsequent account, but never adopt its login.
        cancelled = true
        pending = nil
    }

    mutating func finish(_ id: UUID) -> Data? {
        guard active == id else { return nil }
        active = nil
        defer { pending = nil }
        return pending
    }
}

/// Only pending sign-outs go here. Their device-only Keychain entry is
/// separate from the login shared with the widget and notification extensions.
struct PushRevocationStore {
    let load: () -> Set<String>?
    let save: (Set<String>) -> Bool

    // A paired test server has a temporary login and no persistent secrets.
    static let transient = Self(load: { [] }, save: { _ in true })

    static func device(for server: String) -> Self {
        #if MAIN_APP && !SURROUND_MAC_PUSH_TEST
        guard server == "https://surround.honganhkhoa.com", let bundle = Bundle.main.bundleIdentifier else {
            return .transient
        }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: bundle + ".pendingPushRevocations",
            kSecAttrAccount: server
        ]
        return Self(load: {
            var match = query
            match[kSecReturnData] = true
            var item: CFTypeRef?
            let status = SecItemCopyMatching(match as CFDictionary, &item)
            if status == errSecItemNotFound { return [] }
            guard status == errSecSuccess, let data = item as? Data else { return nil }
            return try? JSONDecoder().decode(Set<String>.self, from: data)
        }, save: { tokens in
            if tokens.isEmpty {
                let status = SecItemDelete(query as CFDictionary)
                return status == errSecSuccess || status == errSecItemNotFound
            }
            guard let data = try? JSONEncoder().encode(tokens) else { return false }
            let attributes: [CFString: Any] = [
                kSecValueData: data,
                kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ]
            let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard status == errSecItemNotFound else { return status == errSecSuccess }
            return SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil) == errSecSuccess
        })
        #else
        return .transient
        #endif
    }
}

/// Main-queue writes to a single device registration. Re-registration can
/// return the same login. Do not revoke it while a new request is adopting it.
final class PushRegistrationUpdates {
    enum Change: Equatable {
        case revoke(String)
        case enabled(String, Bool)
    }

    enum Reply: Equatable {
        case accepted, missingRegistration, failed

        init(status: Int?, body: Data?, sentAuthorization: Bool) {
            if let status, (200..<300).contains(status) {
                self = .accepted
            } else if status == 400, sentAuthorization, body?.isEmpty != false {
                // Both endpoints return an empty 400 for a missing header
                // or an absent registration. Keep other bad requests retryable.
                self = .missingRegistration
            } else {
                self = .failed
            }
        }
    }

    private let preferences: UserDefaults
    private let store: PushRevocationStore
    private let register: (Data) -> Void
    private let send: (Change, @escaping (Reply) -> Void) -> Void
    private var queue = PushRegistrationQueue()
    private var pendingRevocations = Set<String>()
    private var loaded = false
    private var needsSave = false
    private var attempts = Set<String>()
    private var sendPreference = false
    private var confirmedPreference = false

    init(preferences: UserDefaults, store: PushRevocationStore, register: @escaping (Data) -> Void,
         send: @escaping (Change, @escaping (Reply) -> Void) -> Void) {
        self.preferences = preferences
        self.store = store
        self.register = register
        self.send = send
    }

    func beginRegistration(_ token: Data) -> UUID? { queue.begin(token) }
    func accepts(_ id: UUID) -> Bool { queue.accepts(id) }

    func finish(_ id: UUID) {
        if let next = queue.finish(id) { register(next) }
        drain()
    }

    // With an authenticated update, a successful response can omit the
    // access token and preserve a previously disabled server preference.
    func registered(_ issued: String?) {
        if let issued {
            let old = preferences[.sgsAccessToken]
            preferences[.sgsAccessToken] = issued
            forget(issued)
            if old != issued {
                confirmedPreference = false
                if let old { revoke(old) }
            }
        }
        if !confirmedPreference { preferenceChanged() }
    }

    func signOut() {
        queue.invalidate()
        let old = preferences[.sgsAccessToken]
        preferences.reset(.sgsAccessToken)
        preferences.reset(.sgsProductionPush)
        preferences.reset(.pushPreferencePending)
        confirmedPreference = false
        sendPreference = false
        if let old { revoke(old) } else { retry() }
    }

    func revoke(_ token: String) {
        guard token != preferences[.sgsAccessToken] else { return }
        if pendingRevocations.insert(token).inserted { needsSave = true }
        retry()
    }

    func preferenceChanged() {
        confirmedPreference = false
        if preferences[.sgsAccessToken] != nil { preferences[.pushPreferencePending] = true }
        retry()
    }

    /// A failed write waits for the next foreground, connection or user
    /// action. A foreground with no pending work makes no request.
    func retry() {
        persist()
        attempts.formUnion(pendingRevocations)
        if preferences[.pushPreferencePending] == true { sendPreference = true }
        drain()
    }

    private func persist() {
        if !loaded, let saved = store.load() {
            loaded = true
            pendingRevocations.formUnion(saved)
            if let current = preferences[.sgsAccessToken], pendingRevocations.remove(current) != nil { needsSave = true }
        }
        if loaded, needsSave, store.save(pendingRevocations) { needsSave = false }
    }

    private func forget(_ token: String) {
        attempts.remove(token)
        if pendingRevocations.remove(token) != nil {
            needsSave = true
            persist()
        }
    }

    private func drain() {
        guard !queue.isBusy else { return }
        let current = preferences[.sgsAccessToken]
        if let current { forget(current) }
        if sendPreference, let current {
            sendPreference = false
            let enabled = preferences[.notificationEnabled] == true
            let id = queue.reserve()
            send(.enabled(current, enabled)) { [weak self] reply in
                guard let self else { return }
                if self.queue.accepts(id), self.preferences[.sgsAccessToken] == current,
                   (self.preferences[.notificationEnabled] == true) == enabled,
                   reply == .accepted || (!enabled && reply == .missingRegistration) {
                    // An absent login cannot deliver a push. A later
                    // registration still needs the current preference.
                    self.confirmedPreference = reply == .accepted
                    self.sendPreference = false
                    self.preferences.reset(.pushPreferencePending)
                }
                self.finish(id)
            }
        } else if let token = attempts.popFirst() {
            let id = queue.reserve()
            send(.revoke(token)) { [weak self] reply in
                guard let self else { return }
                if reply == .accepted || reply == .missingRegistration { self.forget(token) }
                self.finish(id)
            }
        }
    }
}

class SurroundService: NSObject, ObservableObject {
    static var shared = SurroundService(allowsRemoteActivity: true)

    #if DEBUG && MAIN_APP
    /// A run that starts as a Supporter
    /// (`SurroundUITestContract.themeAccessLaunchArgument`) is on Tier 2.
    static let offlineUITestInstance: SurroundService = {
        let isSupporter = SurroundUITestContract.isEnabled
            && ThemeEntitlements.uiTesting(arguments: ProcessInfo.processInfo.arguments).hasSupporterTier
        return SurroundService(
            allowsRemoteActivity: false,
            supporterProductIdOverride: isSupporter ? "com.honganhkhoa.Surround.SurroundSupporter2" : nil,
            usesSupporterProductIdOverride: isSupporter
        )
    }()
    #endif

    /// Production OGS and the paired push-test servers each have their own companion.
    private static var isAvailableForCurrentOGSEnvironment: Bool {
        OGSEnvironment.current.hasCompanionService
    }
    
    #if SURROUND_MAC_PUSH_TEST && MAIN_APP
    static let sgsRoot = LocalPushTestServers.saved.companion!.absoluteString
    #elseif DEBUG && targetEnvironment(simulator) && !OGS_BETA
    static let sgsRoot = LocalPushTestServers.saved.companion?.absoluteString ?? "https://surround.honganhkhoa.com"
    #else
    static let sgsRoot = "https://surround.honganhkhoa.com"
    #endif
    
    private var sgsRoot = SurroundService.sgsRoot
    private var transactionUpdatesTask: Task<Void, Never>?
    private var storeProductsById = [String: Product]()
    private let allowsRemoteActivity: Bool
    private let usesSupporterProductIdOverride: Bool
    private let supporterProductIdOverride: String?
    #if MAIN_APP
    private var foregroundObserver: NSObjectProtocol?
    #endif
    
    private init(
        allowsRemoteActivity: Bool,
        supporterProductIdOverride: String? = nil,
        usesSupporterProductIdOverride: Bool = false
    ) {
        self.allowsRemoteActivity = allowsRemoteActivity
        self.usesSupporterProductIdOverride = usesSupporterProductIdOverride
        self.supporterProductIdOverride = supporterProductIdOverride
        super.init()
        #if DEBUG && MAIN_APP
        if !allowsRemoteActivity, SurroundUITestContract.isEnabled {
            themeEntitlements = .uiTesting(arguments: ProcessInfo.processInfo.arguments)
            // A run can start with a tier's purchase waiting for approval.
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: SurroundUITestContract.tierWaitingForApprovalLaunchArgument),
               arguments.indices.contains(index + 1) {
                tiersWaitingForApproval = ["com.honganhkhoa.Surround.SurroundSupporter\(arguments[index + 1])"]
            }
            if SurroundTheme.sellsPaidThemes,
               !arguments.contains(SurroundUITestContract.storeUnreachableLaunchArgument) {
                // The offline run reaches no App Store: the prices are the previews'.
                initializeProductsForPreview()
            }
        }
        #endif
        #if !(SURROUND_MAC_PUSH_TEST && MAIN_APP)
        if allowsRemoteActivity {
            transactionUpdatesTask = observeTransactionUpdates()
            #if MAIN_APP
            // What this account owns is read at launch and again on every
            // return to the app, not only when a purchase is made here.
            Task { await self.refreshThemeEntitlements() }
            foregroundObserver = NotificationCenter.default.addObserver(
                forName: Self.returnToAppNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshThemeEntitlementsOnReturn() }
            }
            #endif
        }
        #endif
    }
    
    /// Use the signed Mac value first. Some builds also carry the iOS
    /// spelling. Never register a token with a guessed environment.
    static func productionPush(mac: String?, iOS: String?) -> Bool? {
        switch mac ?? iOS {
        case "production": true
        case "development": false
        default: nil
        }
    }

    /// Whether this build's push token belongs to Apple's production push
    /// service. The companion server sends to the service named here.
    static func isProductionEnvironment() -> Bool? {
        #if targetEnvironment(simulator)
        // A simulator build has no embedded profile to read, and Apple gives
        // simulators tokens for the sandbox push service only.
        return false
        #elseif targetEnvironment(macCatalyst)
        // A Catalyst bundle has no embedded.mobileprovision. Read the
        // entitlement signed into this process, including in TestFlight.
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        func entitlement(_ key: String) -> String? {
            SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? String
        }
        return productionPush(mac: entitlement("com.apple.developer.aps-environment"),
                              iOS: entitlement("aps-environment"))
        #else
        // An App Store or TestFlight build has no embedded profile.
        guard let profileURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let profile = try? Data(contentsOf: profileURL) else {
            return true
        }
        return !isForSandboxPushService(profile: profile)
        #endif
    }

    /// Whether a build signed with this provisioning profile gets its push
    /// tokens from Apple's sandbox, as one that Xcode installs does.
    static func isForSandboxPushService(profile: Data) -> Bool {
        // The profile is a property list inside a binary signature. Latin-1 can
        // read any byte. ASCII can't: since iOS 18 it gives no text at all.
        guard let text = String(data: profile, encoding: .isoLatin1) else { return false }
        return text.filter { !$0.isWhitespace }
            .contains("<key>aps-environment</key><string>development</string>")
    }
    
    func deviceModelIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let identifierData = Mirror(reflecting: systemInfo.machine).children
        let identifierUnicodes: [UnicodeScalar] = identifierData.compactMap {
            guard let value = $0.value as? Int8, value > 0 else {
                return nil
            }
            let unicode = UnicodeScalar(UInt8(value))
            return unicode.isASCII ? unicode : nil
        }
        return String(String.UnicodeScalarView(identifierUnicodes))
    }
    
    func getPushSettingsString() -> String {
        let pushSettingsKey: [SettingKey<Bool>] = [
            .notificationOnUserTurn,
            .notificationOnTimeRunningOut,
            .notificationOnNewGame,
            .notiticationOnGameEnd,
            .notificationOnChallengeReceived
        ]
        var pushSettings = [String: Bool]()
        for settingKey in pushSettingsKey {
            pushSettings[settingKey.mainName] = userDefaults[settingKey]
        }
        if let pushSettingsData = try? JSONSerialization.data(withJSONObject: pushSettings) {
            return String(data: pushSettingsData, encoding: .utf8) ?? ""
        }
        return ""
    }
    
    /// The server preserves the environment on authenticated updates.
    /// Legacy Catalyst clients always registered as production. Keep their
    /// registration until a corrected replacement has succeeded.
    static func shouldReplacePushRegistration(saved: Bool?, production: Bool, catalyst: Bool) -> Bool {
        if let saved { return saved != production }
        return catalyst && !production
    }

    private lazy var registrations = PushRegistrationUpdates(
        preferences: userDefaults, store: .device(for: sgsRoot),
        register: { [weak self] in self?.registerDeviceIfLoggedIn(pushToken: $0) },
        send: { [weak self] change, completed in
            guard let self else { return }
            let request: DataRequest
            switch change {
            case .revoke(let token):
                request = AF.request("\(self.sgsRoot)/unregister", method: .post, headers: [.authorization(token)])
            case .enabled(let token, let enabled):
                request = AF.request("\(self.sgsRoot)/enable_push", method: .post,
                                     parameters: ["enabled": enabled], headers: [.authorization(token)])
            }
            request.response { response in
                let authorized = response.request?.value(forHTTPHeaderField: "Authorization")?.isEmpty == false
                    && response.request?.url == response.response?.url
                completed(.init(status: response.error == nil ? response.response?.statusCode : nil,
                                body: response.data, sentAuthorization: authorized))
            }
        }
    )

    func registerDeviceIfLoggedIn(pushToken: Data) {
        guard allowsRemoteActivity else { return }
        guard Self.isAvailableForCurrentOGSEnvironment else { return }
        guard userDefaults[.notificationEnabled] == true,
              let production = Self.isProductionEnvironment() else { return }

        if let uiconfig = userDefaults[.ogsUIConfig],
           let ogsSessionId = userDefaults[.ogsSessionId],
           let ogsCsrfToken = uiconfig.csrfToken {
            let ogsUserId = uiconfig.user.id
            let ogsUsername = uiconfig.user.username
            guard let requestID = registrations.beginRegistration(pushToken) else { return }
            func finish() { self.registrations.finish(requestID) }
            let previous = userDefaults[.sgsAccessToken]
            let replacing = Self.shouldReplacePushRegistration(
                saved: userDefaults[.sgsProductionPush], production: production,
                catalyst: ProcessInfo.processInfo.isMacCatalystApp
            )
            var headers = HTTPHeaders()
            if let previous, !replacing { headers = [.authorization(previous)] }
            func stillCurrent() -> Bool {
                self.registrations.accepts(requestID) &&
                    userDefaults[.ogsUIConfig]?.user.id == ogsUserId &&
                    userDefaults[.ogsSessionId] == ogsSessionId
            }
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-1"
            let pushSettings = getPushSettingsString()
            var parameters: Parameters = [
                "ogsUserId": ogsUserId,
                "ogsUsername": ogsUsername,
                "ogsCsrfToken": ogsCsrfToken,
                "ogsSessionId": ogsSessionId,
                "pushToken": pushToken.map { String(format: "%02hhx", $0) }.joined(),
                "production": production,
                "version": version,
                "pushSettings": pushSettings,
                "deviceModelIdentifier": self.deviceModelIdentifier()
            ]
            if let ogsCsrfCookie = userDefaults[.ogsCsrfCookie] {
                parameters["ogsCsrfCookie"] = ogsCsrfCookie
            }
            Task { @MainActor in
                #if SURROUND_MAC_PUSH_TEST && MAIN_APP
                // Fixture accounts never read or forward this Mac's purchases.
                let parametersWithStoreKit2Data = parameters
                #else
                var parametersWithStoreKit2Data = parameters
                if let renewalInfo = await self.supporterRenewalInfoJSONString() {
                    parametersWithStoreKit2Data["renewalInfo"] = renewalInfo
                }
                #endif
                guard stillCurrent(), userDefaults[.notificationEnabled] == true else { finish(); return }
                AF.request(
                    "\(self.sgsRoot)/register",
                    method: .post,
                    parameters: parametersWithStoreKit2Data,
                    headers: headers
                ).validate().responseJSON { response in
                    defer { finish() }
                    switch response.result {
                    case .success:
                        if let responseData = response.value as? [String: Any] {
                            guard stillCurrent() else {
                                // A newly created login must not survive a logout
                                // while the server was responding to this request.
                                if let issued = responseData["accessToken"] as? String,
                                   userDefaults[.sgsAccessToken] != issued {
                                    self.registrations.revoke(issued)
                                }
                                return
                            }
                            self.registrations.registered(responseData["accessToken"] as? String)
                            if let receiptData = parametersWithStoreKit2Data["receiptData"] as? String {
                                userDefaults[.lastSentReceiptData] = receiptData
                            }
                            userDefaults[.sgsProductionPush] = production
                            if let supporterExpiryTimestamp = responseData["supporterExpires"] as? Double {
                                userDefaults[.supporterProductExpiryDate] = Date(timeIntervalSince1970: supporterExpiryTimestamp)
                            }
                        }
                    case .failure(let error):
                        print(error)
                    }
                }
            }
        }
    }
    
    func unregisterDevice() {
        guard allowsRemoteActivity, Self.isAvailableForCurrentOGSEnvironment else { return }
        registrations.signOut()
    }

    func pushPreferenceChanged() {
        guard allowsRemoteActivity, Self.isAvailableForCurrentOGSEnvironment else { return }
        registrations.preferenceChanged()
    }

    func retryPendingPushUpdates() {
        guard allowsRemoteActivity, Self.isAvailableForCurrentOGSEnvironment else { return }
        registrations.retry()
    }

    func getOGSOverview(allowsCache: Bool = false) -> AnyPublisher<[String: Any], Error> {
        guard allowsRemoteActivity else {
            return Fail(error: SurroundServiceError.unavailableForOGSEnvironment)
                .eraseToAnyPublisher()
        }
        guard Self.isAvailableForCurrentOGSEnvironment else {
            return Fail(error: SurroundServiceError.unavailableForOGSEnvironment)
                .eraseToAnyPublisher()
        }

        guard let account = OverviewAccount(userDefaults) else {
            return Fail(error: SurroundServiceError.notLoggedIn).eraseToAnyPublisher()
        }

        return Future<[String: Any], Error> { promise in
            if let accessToken = userDefaults[.sgsAccessToken] {
                AF.request(
                    "\(self.sgsRoot)/ogs_overview",
                    parameters: ["allows_cache": allowsCache],
                    headers: [.authorization(accessToken)]
                ).validate().responseData(completionHandler: { response in
                    guard OverviewAccount(userDefaults) == account else {
                        promise(.failure(SurroundServiceError.notLoggedIn))
                        return
                    }
                    promise(Result { try Self.overview(in: response.result.get(), for: userDefaults) })
                })
            } else {
                promise(.failure(SurroundServiceError.notLoggedIn))
            }
        }.eraseToAnyPublisher()
    }
    
    /// The overview in the server's answer. The server goes by the account
    /// that this device was registered for, which can have signed out since,
    /// also while it answered. This throws where the overview lists another
    /// account's games: the app and the widget then ask OGS itself, and a
    /// notification's extension stores nothing. One that lists none, or only
    /// games with the signed-in account, doesn't tell, and counts. While nobody
    /// is signed in, none counts.
    static func overview(in answer: Data, for preferences: UserDefaults) throws -> [String: Any] {
        guard let overview = try? JSONSerialization.jsonObject(with: answer) as? [String: Any] else {
            throw OGSServiceError.invalidJSON
        }
        guard preferences.isAccountsOverview(overview) != false else {
            throw OGSServiceError.staleAuthenticationContext
        }
        return overview
    }

    // - Subscriptions
    static let supporterProductIds = Set([1, 2, 3, 4].map { "com.honganhkhoa.Surround.SurroundSupporter\($0)" })
    private var supporterProductIds: Set<String> { Self.supporterProductIds }
    @Published private(set) var supporterProducts: [SupporterProduct] = []
    @Published private(set) var fetchingProducts = false
    @Published private(set) var fetchError: Error?
    @Published private(set) var processingProductIds = Set<String>()
    @Published private(set) var processingTransaction = false
    /// A restore is under way; it alone ends `processingTransaction` then.
    @MainActor private var isRestoring = false
    /// Tiers whose purchase waits for a family organizer's approval (Ask to
    /// Buy), by product id. Nothing is processing meanwhile: the App Store
    /// reports an approval as a transaction and a refusal not at all, so a
    /// lock held for the answer would never be released. The mark lasts
    /// until a tier becomes active or the app closes.
    @Published private(set) var tiersWaitingForApproval = Set<String>()

    var supporterProductId: String? {
        if usesSupporterProductIdOverride {
            return supporterProductIdOverride
        }

        guard let productId = userDefaults[.supporterProductId] else {
            return nil
        }
        
        if let expiryDate = userDefaults[.supporterProductExpiryDate] {
            if expiryDate < Date() {
                return nil
            }
        }
        
        return productId
    }
    
    func fetchProducts() {
        guard allowsRemoteActivity else { return }
        // One request at a time: a second one would end the first one's
        // "loading" early. Two screens can both ask as they appear.
        guard !fetchingProducts else { return }
        fetchingProducts = true
        fetchError = nil
        Task {
            do {
                // Tiers and themes load together: a theme's page shows both prices.
                var productIds = supporterProductIds
                #if MAIN_APP || TESTING
                productIds.formUnion(SurroundTheme.storeProductIDs)
                #endif
                let products = try await Product.products(for: productIds)
                let productsById = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0) })
                // The tier list holds tiers only: the Supporter screen reads a
                // tier's number from its product id.
                let productsForDisplay = products
                    .filter { self.supporterProductIds.contains($0.id) }
                    .sorted { $0.price < $1.price }
                    .map { SupporterProduct(id: $0.id, displayPrice: $0.displayPrice) }
                #if MAIN_APP || TESTING
                let themesForDisplay = products.compactMap { product in
                    SurroundTheme(storeProductID: product.id).map {
                        ThemeProduct(id: product.id, theme: $0, displayPrice: product.displayPrice)
                    }
                }
                #endif
                await MainActor.run {
                    self.storeProductsById = productsById
                    self.supporterProducts = productsForDisplay
                    #if MAIN_APP || TESTING
                    self.themeProducts = Dictionary(uniqueKeysWithValues: themesForDisplay.map { ($0.theme.rawValue, $0) })
                    #endif
                    self.fetchingProducts = false
                }
            } catch {
                await MainActor.run {
                    self.fetchError = error
                    self.fetchingProducts = false
                }
            }
        }
    }
    
    #if DEBUG
    func initializeProductsForPreview() {
        supporterProducts = [
            SupporterProduct(id: "com.honganhkhoa.Surround.SurroundSupporter1", displayPrice: "$0.49"),
            SupporterProduct(id: "com.honganhkhoa.Surround.SurroundSupporter2", displayPrice: "$1.99"),
            SupporterProduct(id: "com.honganhkhoa.Surround.SurroundSupporter3", displayPrice: "$4.99"),
            SupporterProduct(id: "com.honganhkhoa.Surround.SurroundSupporter4", displayPrice: "$9.99")
        ]
        #if MAIN_APP || TESTING
        themeProducts = Dictionary(uniqueKeysWithValues: SurroundTheme.paid.compactMap { theme in
            theme.storeProductID.map { (theme.rawValue, ThemeProduct(id: $0, theme: theme, displayPrice: "$2.99")) }
        })
        #endif
    }

    static func previewInstance(
        supporterProductId: String? = nil
    ) -> SurroundService {
        let service = SurroundService(
            allowsRemoteActivity: false,
            supporterProductIdOverride: supporterProductId,
            usesSupporterProductIdOverride: true
        )
        service.initializeProductsForPreview()
        #if MAIN_APP || TESTING
        service.themeEntitlements = ThemeEntitlements(hasSupporterTier: supporterProductId != nil)
        #endif
        return service
    }
    #endif

    func subscribe(to product: SupporterProduct) {
        guard allowsRemoteActivity else { return }
        guard let storeProduct = storeProductsById[product.id] else {
            return
        }
        // One purchase or restore at a time, whatever the screen allows.
        guard !processingTransaction else { return }
        processingTransaction = true
        processingProductIds.insert(product.id)
        Task {
            do {
                let result = try await storeProduct.purchase()
                switch result {
                case .success(let verificationResult):
                    let transaction = try self.verify(verificationResult)
                    guard transaction.revocationDate == nil else {
                        // StoreKit can hand back a tier that was refunded:
                        // whatever is still entitled decides.
                        await transaction.finish()
                        await self.refreshSupporterEntitlements()
                        #if MAIN_APP || TESTING
                        await self.refreshThemeEntitlements()
                        #endif
                        await MainActor.run {
                            self.processingProductIds.remove(product.id)
                            self.processingTransaction = false
                        }
                        return
                    }
                    await MainActor.run {
                        self.updateSupporterState(with: transaction)
                        self.processingProductIds.remove(transaction.productID)
                        self.processingTransaction = false
                    }
                    #if MAIN_APP || TESTING
                    // A new Supporter has every theme at once, not only after
                    // the next reading of StoreKit.
                    await self.inThemeEntitlementsQueue {
                        await MainActor.run {
                            var entitlements = self.themeEntitlements
                            entitlements.hasSupporterTier = true
                            self.applyThemeEntitlements(entitlements)
                        }
                    }
                    #endif
                    await transaction.finish()
                case .pending:
                    await MainActor.run {
                        self.tierPurchaseBecamePending(product.id)
                    }
                case .userCancelled:
                    await MainActor.run {
                        self.processingProductIds.remove(product.id)
                        self.processingTransaction = false
                    }
                @unknown default:
                    await MainActor.run {
                        self.processingProductIds.remove(product.id)
                        self.processingTransaction = false
                    }
                }
            } catch {
                await MainActor.run {
                    self.processingProductIds.remove(product.id)
                    self.processingTransaction = false
                }
            }
        }
    }
    
    /// A tier's purchase now waits for approval. The purchase itself is
    /// over, so its lock is released and every tier can be chosen again.
    @MainActor
    func tierPurchaseBecamePending(_ productID: String) {
        processingProductIds.remove(productID)
        processingTransaction = false
        tiersWaitingForApproval.insert(productID)
    }

    /// How Restore Purchases ended, for the screen that asked for it. The
    /// answer goes to that screen alone: a shared flag would also raise its
    /// alert on every other screen that offers Restore.
    enum RestoreOutcome: Equatable {
        /// A Supporter tier or a theme is on this Apple Account.
        case found
        /// The App Store answered, and there is nothing to restore.
        case foundNothing
        /// The App Store could not be reached, the person cancelled its
        /// sign-in, or a restore or a tier's purchase was already under way.
        case notCompleted

        init(hasSupporterTier: Bool, hasThemes: Bool) {
            self = hasSupporterTier || hasThemes ? .found : .foundNothing
        }
    }

    /// Asks the App Store again for what this Apple Account owns.
    /// `processingTransaction` is true from the tap until everything has been
    /// read, themes included, so the screen's spinner covers all of it and a
    /// second restore cannot start meanwhile.
    @discardableResult
    func restorePurchases() async -> RestoreOutcome {
        guard allowsRemoteActivity else { return .notCompleted }
        let started = await MainActor.run { () -> Bool in
            guard !self.processingTransaction else { return false }
            self.processingTransaction = true
            self.isRestoring = true
            return true
        }
        guard started else { return .notCompleted }

        var outcome = RestoreOutcome.notCompleted
        do {
            try await AppStore.sync()
            await refreshSupporterEntitlements()
            #if MAIN_APP || TESTING
            await refreshThemeEntitlements()
            #endif
            outcome = await MainActor.run {
                #if MAIN_APP || TESTING
                let hasThemes = !self.themeEntitlements.isEmpty
                #else
                let hasThemes = false
                #endif
                return RestoreOutcome(hasSupporterTier: self.supporterProductId != nil, hasThemes: hasThemes)
            }
        } catch {
            // Nothing was read: the screen keeps what it showed.
        }
        await MainActor.run {
            self.isRestoring = false
            self.processingProductIds.removeAll()
            self.processingTransaction = false
        }
        return outcome
    }
    
    private func observeTransactionUpdates() -> Task<Void, Never> {
        Task.detached { [weak self] in
            guard let self else {
                return
            }
            for await verificationResult in Transaction.updates {
                guard let transaction = try? self.verify(verificationResult) else {
                    continue
                }
                await self.handleUpdated(transaction)
                await transaction.finish()
            }
        }
    }

    /// A transaction that arrived outside a purchase made here: a renewal, a
    /// purchase on another device, an approved Ask to Buy, a refund. Only a
    /// Supporter tier may become the Supporter state; a theme's purchase
    /// stored there would count as a tier with no end.
    private func handleUpdated(_ transaction: Transaction) async {
        if Self.supporterProductIds.contains(transaction.productID) {
            if transaction.revocationDate == nil {
                await MainActor.run {
                    self.updateSupporterState(with: transaction)
                }
            } else {
                // A refunded tier: whatever is still entitled decides.
                await refreshSupporterEntitlements()
            }
        }
        #if MAIN_APP || TESTING
        // Themes are never taken from one transaction: what is owned is
        // read again in full, so a refund or the end of Family Sharing counts.
        await refreshThemeEntitlements()
        #endif
        await MainActor.run {
            self.processingProductIds.remove(transaction.productID)
            // Only a tier's purchase raises this flag outside a restore (a
            // theme's has its own state), and a restore ends its own.
            if Self.supporterProductIds.contains(transaction.productID), !self.isRestoring {
                self.processingTransaction = false
            }
            #if MAIN_APP || TESTING
            // A purchase that was waiting (Ask to Buy) stops waiting once
            // the theme is owned, and not before.
            if let theme = SurroundTheme(storeProductID: transaction.productID),
               self.themeEntitlements.owns(theme) {
                self.themePurchaseStates[theme.rawValue] = nil
            }
            #endif
        }
    }
    
    /// Reads the Supporter state from what is still entitled. It leaves
    /// `processingTransaction` to its caller, which may have more to read.
    private func refreshSupporterEntitlements() async {
        var latestSupporterTransaction: Transaction?
        for await verificationResult in Transaction.currentEntitlements {
            guard let transaction = try? verify(verificationResult) else {
                continue
            }
            guard supporterProductIds.contains(transaction.productID) else {
                continue
            }
            if latestSupporterTransaction == nil || transaction.purchaseDate > latestSupporterTransaction!.purchaseDate {
                latestSupporterTransaction = transaction
            }
        }
        let latestTransaction = latestSupporterTransaction
        await MainActor.run {
            if let transaction = latestTransaction {
                self.updateSupporterState(with: transaction)
            } else {
                userDefaults[.supporterProductId] = nil
                userDefaults[.supporterProductExpiryDate] = nil
            }
        }
    }
    
    private func supporterRenewalInfoJSONString() async -> String? {
        var renewalInfoObjects = [[String: Any]]()
        for await verificationResult in Transaction.currentEntitlements {
            guard let transaction = try? verify(verificationResult) else {
                continue
            }
            guard supporterProductIds.contains(transaction.productID) else {
                continue
            }
            guard let status = await transaction.subscriptionStatus else {
                continue
            }
            guard let renewalInfo = try? verify(status.renewalInfo) else {
                continue
            }
            guard var renewalInfoObject = try? JSONSerialization.jsonObject(with: renewalInfo.jsonRepresentation) as? [String: Any] else {
                continue
            }
            renewalInfoObject["renewalState"] = String(describing: status.state)
            renewalInfoObjects.append(renewalInfoObject)
        }
        guard renewalInfoObjects.count > 0 else {
            return nil
        }
        if let data = try? JSONSerialization.data(withJSONObject: renewalInfoObjects) {
            return String(data: data, encoding: .utf8)
        }
        return nil
    }
    
    // - Themes
    #if MAIN_APP || TESTING
    /// The paid themes the App Store listed, by theme raw value. Empty until
    /// `fetchProducts()` succeeds; `fetchError` says when it could not.
    @Published private(set) var themeProducts = [String: ThemeProduct]()
    /// What this Apple Account may use beyond the free themes.
    @Published private(set) var themeEntitlements = userDefaults[.themeEntitlements] ?? ThemeEntitlements()
    /// Where each theme's one-time purchase stands, by theme raw value.
    @Published private(set) var themePurchaseStates = [String: ThemePurchaseState]()
    /// The last step of the entitlement queue (`inThemeEntitlementsQueue`).
    @MainActor private var themeEntitlementsQueue: Task<Void, Never>?

    /// Whether purchases are allowed on this device at all. Restoring is
    /// not a purchase, and stays where this is false.
    var canMakePayments: Bool {
        #if DEBUG && MAIN_APP
        if !allowsRemoteActivity, SurroundUITestContract.isEnabled,
           ProcessInfo.processInfo.arguments.contains(SurroundUITestContract.purchasesNotAllowedLaunchArgument) {
            return false
        }
        #endif
        return AppStore.canMakePayments
    }

    func purchaseState(for theme: SurroundTheme) -> ThemePurchaseState {
        themePurchaseStates[theme.pickerTheme.rawValue] ?? .idle
    }

    /// Buys one theme for good. On success it becomes the theme in use at once.
    func buy(_ theme: SurroundTheme) {
        guard allowsRemoteActivity else { return }
        let theme = theme.pickerTheme
        guard let productId = theme.storeProductID, let storeProduct = storeProductsById[productId] else {
            return
        }
        // Not while this theme's purchase is under way or waits for approval,
        // whatever the screen's button allows.
        switch purchaseState(for: theme) {
        case .buying, .waitingForApproval: return
        case .idle, .failed: break
        }
        themePurchaseStates[theme.rawValue] = .buying
        Task {
            do {
                let result = try await storeProduct.purchase()
                switch result {
                case .success(let verificationResult):
                    let transaction = try self.verify(verificationResult)
                    guard transaction.revocationDate == nil else {
                        // StoreKit can hand back a purchase that was refunded:
                        // nothing is owned.
                        await transaction.finish()
                        await self.refreshThemeEntitlements()
                        await MainActor.run {
                            self.themePurchaseStates[theme.rawValue] = .failed
                        }
                        return
                    }
                    // Queued behind any reading already under way: one begun
                    // before this purchase must not land after it and undo it.
                    await self.inThemeEntitlementsQueue {
                        await MainActor.run {
                            var entitlements = self.themeEntitlements
                            entitlements.ownedThemeIDs.insert(theme.rawValue)
                            self.applyThemeEntitlements(entitlements)
                            userDefaults[.gameTheme] = theme.rawValue
                            self.themePurchaseStates[theme.rawValue] = nil
                        }
                    }
                    // StoreKit's own list is read again at the next launch,
                    // return to the app or transaction update, not here: a
                    // list that lagged behind must not undo this purchase.
                    await transaction.finish()
                case .pending:
                    await MainActor.run {
                        self.themePurchaseStates[theme.rawValue] = .waitingForApproval
                    }
                case .userCancelled:
                    await MainActor.run {
                        self.themePurchaseStates[theme.rawValue] = nil
                    }
                @unknown default:
                    await MainActor.run {
                        self.themePurchaseStates[theme.rawValue] = nil
                    }
                }
            } catch {
                await MainActor.run {
                    self.themePurchaseStates[theme.rawValue] = .failed
                }
            }
        }
    }

    /// Forgets a purchase that failed, once its page has been left: the page
    /// must not open later still saying so. A purchase under way or waiting
    /// for approval stays.
    func clearFailedPurchase(of theme: SurroundTheme) {
        let id = theme.pickerTheme.rawValue
        if themePurchaseStates[id] == .failed {
            themePurchaseStates[id] = nil
        }
    }

    #if MAIN_APP
    /// What says the person came back to the app. On iPhone and iPad the app
    /// re-enters the foreground. On Mac, switching to another app and back
    /// posts only the scenes' notifications (checked on macOS 27.2:
    /// `UIApplication`'s own are posted at launch and not again).
    private static var returnToAppNotification: Notification.Name {
        #if targetEnvironment(macCatalyst)
        UIScene.willEnterForegroundNotification
        #else
        UIApplication.willEnterForegroundNotification
        #endif
    }

    @MainActor private var isRefreshingOnReturn = false

    /// One reading for one return, however many windows came back with it.
    @MainActor
    private func refreshThemeEntitlementsOnReturn() {
        guard !isRefreshingOnReturn else { return }
        isRefreshingOnReturn = true
        Task {
            await self.refreshThemeEntitlements()
            await MainActor.run { self.isRefreshingOnReturn = false }
        }
    }
    #endif

    /// Reads what this account is entitled to from StoreKit and brings the
    /// stored theme in line with it.
    func refreshThemeEntitlements() async {
        guard allowsRemoteActivity else { return }
        await inThemeEntitlementsQueue {
            await self.readThemeEntitlements()
        }
    }

    /// Runs entitlement changes one at a time, in the order they were asked
    /// for, and returns when this one is done. A return to the app, a restore,
    /// a transaction update and a purchase can overlap; without the queue an
    /// older reading could land after a newer one and undo it.
    private func inThemeEntitlementsQueue(_ step: @escaping () async -> Void) async {
        let task = await MainActor.run { () -> Task<Void, Never> in
            let previous = self.themeEntitlementsQueue
            let task = Task {
                await previous?.value
                await step()
            }
            self.themeEntitlementsQueue = task
            return task
        }
        await task.value
    }

    private func readThemeEntitlements() async {
        var records = [StoreEntitlementRecord]()
        for await verificationResult in Transaction.currentEntitlements {
            guard let transaction = try? verify(verificationResult) else {
                continue
            }
            records.append(StoreEntitlementRecord(
                productID: transaction.productID,
                revocationDate: transaction.revocationDate
            ))
        }
        let entitlements = ThemeEntitlements(records: records, supporterProductIDs: Self.supporterProductIds)
        await MainActor.run {
            self.applyThemeEntitlements(entitlements)
        }
    }

    @MainActor
    private func applyThemeEntitlements(_ entitlements: ThemeEntitlements) {
        let previous = themeEntitlements
        if entitlements != previous {
            themeEntitlements = entitlements
            userDefaults[.themeEntitlements] = entitlements
        }
        ThemeAccess.settle(userDefaults, previous: previous, current: entitlements)
    }
    #endif

    private func verify<T>(_ verificationResult: VerificationResult<T>) throws -> T {
        switch verificationResult {
        case .verified(let value):
            return value
        case .unverified:
            throw SurroundServiceError.failedVerification
        }
    }
    
    @MainActor
    private func updateSupporterState(with transaction: Transaction) {
        // A tier is active: nothing waits for approval any more.
        tiersWaitingForApproval.removeAll()
        userDefaults[.supporterProductId] = transaction.productID
        userDefaults[.supporterProductExpiryDate] = transaction.expirationDate
    }
}
