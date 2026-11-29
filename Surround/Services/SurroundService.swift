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
}

class SurroundService: NSObject, ObservableObject {
    static var shared = SurroundService(allowsRemoteActivity: true)

    #if DEBUG && MAIN_APP
    static let offlineUITestInstance = SurroundService(allowsRemoteActivity: false)
    #endif

    /// The companion service only supports accounts from the production OGS site.
    private static var isAvailableForCurrentOGSEnvironment: Bool {
        OGSEnvironment.current == .production
    }
    
//    static let sgsRoot = "http://192.168.1.118:8000"
    static let sgsRoot = "https://surround.honganhkhoa.com"
    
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
            if SurroundTheme.sellsPaidThemes {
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
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { await self?.refreshThemeEntitlements() }
            }
            #endif
        }
    }
    
    func isProductionEnvironment() -> Bool {
        if let provisionPath = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision") {
            if let provisionData = try? Data(contentsOf: URL(fileURLWithPath: provisionPath)) {
                if let provisionString = String(data: provisionData, encoding: .ascii) {
                    let noBlankProvisionString = provisionString.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\t", with: "")
//                    print(noBlankProvisionString)
                    return !noBlankProvisionString.contains("<key>aps-environment</key><string>development</string>")
                }
            }
        }
        return true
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
                "production": isProductionEnvironment(),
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
                    if case .failure(let error) = response.result {
                        promise(.failure(error))
                        return
                    }
                    if let responseValue = response.value, let json = try? JSONSerialization.jsonObject(with: responseValue) as? [String: Any] {
                        
                        promise(.success(json))
                    } else {
                        promise(.failure(OGSServiceError.invalidJSON))
                    }
                })
            } else {
                promise(.failure(SurroundServiceError.notLoggedIn))
            }
        }.eraseToAnyPublisher()
    }
    
    // - Subscriptions
    static let supporterProductIds = Set([1, 2, 3, 4].map { "com.honganhkhoa.Surround.SurroundSupporter\($0)" })
    private var supporterProductIds: Set<String> { Self.supporterProductIds }
    @Published private(set) var supporterProducts: [SupporterProduct] = []
    @Published private(set) var fetchingProducts = false
    @Published private(set) var fetchError: Error?
    @Published private(set) var processingProductIds = Set<String>()
    @Published private(set) var processingTransaction = false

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
                    break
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
    
    func restorePurchases() {
        guard allowsRemoteActivity else { return }
        processingTransaction = true
        Task {
            do {
                try await AppStore.sync()
                await refreshSupporterEntitlements()
                #if MAIN_APP || TESTING
                await refreshThemeEntitlements()
                await MainActor.run {
                    // Today a restore that finds nothing says nothing.
                    self.restoreFoundNothing = self.supporterProductId == nil && self.themeEntitlements.isEmpty
                }
                #endif
            } catch {
                await MainActor.run {
                    self.processingTransaction = false
                }
            }
        }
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
            self.processingTransaction = false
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
            self.processingProductIds.removeAll()
            self.processingTransaction = false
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
    /// Set when Restore Purchases finished and found neither a tier nor a
    /// theme. The screen that shows the alert clears it.
    @Published var restoreFoundNothing = false
    /// The last step of the entitlement queue (`inThemeEntitlementsQueue`).
    @MainActor private var themeEntitlementsQueue: Task<Void, Never>?

    /// Whether purchases are allowed on this device at all.
    var canMakePayments: Bool { AppStore.canMakePayments }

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
        userDefaults[.supporterProductId] = transaction.productID
        userDefaults[.supporterProductExpiryDate] = transaction.expirationDate
    }
}
