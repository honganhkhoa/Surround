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

    /// The companion service only supports accounts from the production OGS site.
    private static var isAvailableForCurrentOGSEnvironment: Bool {
        OGSEnvironment.current.hasCompanionService
    }
    
//    static let sgsRoot = "http://192.168.1.118:8000"
    #if DEBUG && targetEnvironment(simulator) && !OGS_BETA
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
    }
    
    /// Whether this build's push token belongs to Apple's production push
    /// service. The companion server sends to the service named here.
    static func isProductionEnvironment() -> Bool {
        #if targetEnvironment(simulator)
        // A simulator build has no embedded profile to read, and Apple gives
        // simulators tokens for the sandbox push service only.
        return false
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
    
    func registerDeviceIfLoggedIn(pushToken: Data) {
        guard allowsRemoteActivity else { return }
        guard Self.isAvailableForCurrentOGSEnvironment else { return }

        if let uiconfig = userDefaults[.ogsUIConfig],
           let ogsSessionId = userDefaults[.ogsSessionId],
           let ogsCsrfToken = uiconfig.csrfToken {
            let ogsUserId = uiconfig.user.id
            let ogsUsername = uiconfig.user.username
            var headers = HTTPHeaders()
            if let accessToken = userDefaults[.sgsAccessToken] {
                headers = [.authorization(accessToken)]
            }
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-1"
            let pushSettings = getPushSettingsString()
            var parameters: Parameters = [
                "ogsUserId": ogsUserId,
                "ogsUsername": ogsUsername,
                "ogsCsrfToken": ogsCsrfToken,
                "ogsSessionId": ogsSessionId,
                "pushToken": pushToken.map { String(format: "%02hhx", $0) }.joined(),
                "production": Self.isProductionEnvironment(),
                "version": version,
                "pushSettings": pushSettings,
                "deviceModelIdentifier": self.deviceModelIdentifier()
            ]
            if let ogsCsrfCookie = userDefaults[.ogsCsrfCookie] {
                parameters["ogsCsrfCookie"] = ogsCsrfCookie
            }
            Task {
                var parametersWithStoreKit2Data = parameters
                if let renewalInfo = await self.supporterRenewalInfoJSONString() {
                    parametersWithStoreKit2Data["renewalInfo"] = renewalInfo
                }
                AF.request(
                    "\(self.sgsRoot)/register",
                    method: .post,
                    parameters: parametersWithStoreKit2Data,
                    headers: headers
                ).validate().responseJSON { response in
                    switch response.result {
                    case .success:
                        if let responseData = response.value as? [String: Any] {
                            if let accessToken = responseData["accessToken"] as? String {
                                userDefaults[.sgsAccessToken] = accessToken
                                if let receiptData = parametersWithStoreKit2Data["receiptData"] as? String {
                                    userDefaults[.lastSentReceiptData] = receiptData
                                }
                            }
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
        guard allowsRemoteActivity else { return }
        guard Self.isAvailableForCurrentOGSEnvironment else { return }

        if let accessToken = userDefaults[.sgsAccessToken] {
            AF.request(
                "\(self.sgsRoot)/unregister",
                method: .post,
                headers: [.authorization(accessToken)]
            ).validate().responseJSON(completionHandler: { _ in
                
            })
        }
    }
    
    func setPushEnabled(enabled: Bool) {
        guard allowsRemoteActivity else { return }
        guard Self.isAvailableForCurrentOGSEnvironment else { return }

        if let accessToken = userDefaults[.sgsAccessToken] {
            AF.request(
                "\(self.sgsRoot)/enable_push",
                method: .post,
                parameters: [
                    "enabled": enabled
                ],
                headers: [.authorization(accessToken)]
            ).validate().responseJSON(completionHandler: { _ in
                
            })
        }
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

        return Future<[String: Any], Error> { promise in
            if let accessToken = userDefaults[.sgsAccessToken] {
                AF.request(
                    "\(self.sgsRoot)/ogs_overview",
                    parameters: ["allows_cache": allowsCache],
                    headers: [.authorization(accessToken)]
                ).validate().responseData(completionHandler: { response in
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
