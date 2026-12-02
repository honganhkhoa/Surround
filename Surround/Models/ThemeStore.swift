import Foundation

// Paid themes: which products unlock them, what this Apple Account may use,
// and what happens to a theme in use when it locks again. These are the rules
// only; `SurroundService` feeds them from StoreKit.

// MARK: - Products

extension SurroundTheme {
    static let storeProductIDPrefix = "com.honganhkhoa.Surround.theme."

    /// The one-time purchase that unlocks this theme, if it is sold.
    var storeProductID: String? {
        isPaid ? Self.storeProductIDPrefix + pickerTheme.rawValue : nil
    }

    /// The paid theme a product unlocks. Nil for a Supporter tier and for
    /// anything else.
    init?(storeProductID: String) {
        guard storeProductID.hasPrefix(Self.storeProductIDPrefix),
              let theme = SurroundTheme(rawValue: String(storeProductID.dropFirst(Self.storeProductIDPrefix.count))),
              theme.isPaid, theme.pickerTheme == theme else {
            return nil
        }
        self = theme
    }

    /// Every theme product, to load beside the Supporter tiers.
    static var storeProductIDs: Set<String> { Set(paid.compactMap(\.storeProductID)) }

    /// Whether paid themes are sold, and so locked, in this run: they are,
    /// now that the next release's themes ship. With the switch off, a Debug
    /// UI-test run that names a starting state
    /// (`SurroundUITestContract.themeAccessLaunchArgument`) still sells them,
    /// so the screens for a locked theme can be tested either way.
    static let sellsPaidThemes: Bool = {
        if shipsNextRelease { return true }
        #if DEBUG
        return SurroundUITestContract.isEnabled
            && ProcessInfo.processInfo.arguments.contains(SurroundUITestContract.themeAccessLaunchArgument)
        #else
        return false
        #endif
    }()
}

/// A paid theme as the App Store lists it. The price is the App Store's own
/// text; the app never shows a number of its own.
struct ThemeProduct: Identifiable, Equatable {
    let id: String
    let theme: SurroundTheme
    let displayPrice: String
}

// MARK: - Entitlements

/// One entry of StoreKit's current entitlements, reduced to what the rules read.
struct StoreEntitlementRecord: Equatable {
    var productID: String
    var revocationDate: Date?
}

/// What this Apple Account may use beyond the free themes, as StoreKit last
/// reported it. A copy is stored, so the answer is there before StoreKit is.
struct ThemeEntitlements: Codable, Equatable {
    /// An active Supporter tier, which includes every theme.
    var hasSupporterTier = false
    /// The themes bought one at a time, or shared by a family member, by raw value.
    var ownedThemeIDs: Set<String> = []

    init(hasSupporterTier: Bool = false, ownedThemeIDs: Set<String> = []) {
        self.hasSupporterTier = hasSupporterTier
        self.ownedThemeIDs = ownedThemeIDs
    }

    /// Reads StoreKit's current entitlements. A tier that StoreKit lists
    /// counts, whatever its expiry date says: the list is where Apple's
    /// billing grace period reaches the app, and a tier in grace is listed
    /// past the end of its paid period. A refunded or revoked purchase counts
    /// for nothing.
    init(records: [StoreEntitlementRecord], supporterProductIDs: Set<String>) {
        self.init()
        for record in records where record.revocationDate == nil {
            if supporterProductIDs.contains(record.productID) {
                hasSupporterTier = true
            } else if let theme = SurroundTheme(storeProductID: record.productID) {
                ownedThemeIDs.insert(theme.rawValue)
            }
        }
    }

    /// Whether this theme was bought on its own (the pickers mark it Purchased).
    func owns(_ theme: SurroundTheme) -> Bool {
        ownedThemeIDs.contains(theme.pickerTheme.rawValue)
    }

    /// Whether this person may use the theme: it is free, they own it, or a
    /// Supporter tier is active. While paid themes are not sold
    /// (`enforcing` false) nothing is locked.
    func unlocks(_ theme: SurroundTheme, enforcing: Bool = SurroundTheme.sellsPaidThemes) -> Bool {
        !(enforcing && theme.isPaid) || hasSupporterTier || owns(theme)
    }

    /// Whether the theme is this person's only for as long as their Supporter
    /// tier lasts: a paid theme they have not bought. Its page then says that
    /// it comes with the tier, not that it is theirs, because it locks again
    /// when the tier ends.
    func comesOnlyWithTier(_ theme: SurroundTheme) -> Bool {
        hasSupporterTier && theme.isPaid && !owns(theme)
    }

    var isEmpty: Bool { !hasSupporterTier && ownedThemeIDs.isEmpty }
}

// MARK: - A theme that locked again

/// A theme that was in use when it locked again. Home says so once in a card
/// and the pickers keep one line while it stays locked.
struct LostTheme: Codable, Equatable {
    enum Reason: String, Codable {
        /// The Supporter tier that included it ended.
        case tierEnded
        /// Its own purchase is no longer on this account: a refund, or Family
        /// Sharing ending.
        case purchaseGone
    }

    /// The picker theme's raw value.
    var themeID: String
    var reason: Reason
    /// Whether Home has shown its card.
    var announced = false

    var theme: SurroundTheme? { SurroundTheme(rawValue: themeID) }
}

extension SettingKey {
    static var themeEntitlements: SettingKey<ThemeEntitlements> {
        return .init(name: "themeEntitlements", encoded: true)
    }

    static var lostTheme: SettingKey<LostTheme> {
        return .init(name: "lostTheme", encoded: true)
    }
}

enum ThemeAccess {
    /// Brings the stored theme in line with a fresh entitlement reading.
    ///
    /// When the theme in use is no longer unlocked, Classic is written once and
    /// the loss is recorded; every screen follows, because they all read the
    /// same stored theme. The theme does not come back by itself: when it is
    /// unlocked again only the record is cleared, and the person picks it again.
    @discardableResult
    static func settle(
        _ defaults: UserDefaults,
        previous: ThemeEntitlements,
        current: ThemeEntitlements,
        enforcing: Bool = SurroundTheme.sellsPaidThemes
    ) -> LostTheme? {
        if let lost = defaults[.lostTheme],
           lost.theme.map({ current.unlocks($0, enforcing: enforcing) }) ?? true {
            defaults[.lostTheme] = nil
        }

        let storedID = defaults[.gameTheme] ?? SurroundTheme.standard.rawValue
        guard let theme = SurroundTheme(rawValue: storedID),
              !current.unlocks(theme, enforcing: enforcing) else {
            return nil
        }
        let themeID = theme.pickerTheme.rawValue
        let lost = LostTheme(
            themeID: themeID,
            reason: previous.ownedThemeIDs.contains(themeID) ? .purchaseGone : .tierEnded
        )
        defaults[.gameTheme] = SurroundTheme.standard.rawValue
        defaults[.lostTheme] = lost
        return lost
    }
}

// MARK: - Themes an update added

extension SettingKey {
    /// The themes the person has had in front of them in All themes, as raw
    /// values joined by commas.
    static var seenThemes: SettingKey<String> {
        return .init(name: "seenThemes")
    }
}

/// Counts the themes an update added, until All themes has been opened once.
/// With more free themes than a row shows, no locked tile is in the row's
/// first view, so the link to All themes says that there is more.
enum ThemeNews {
    /// The themes every install had before new ones were first counted.
    private static let original: [SurroundTheme] = [.standard, .surroundStudio, .rakedGarden, .nebulaPearl]

    /// The themes that count: the ones that ship, not Debug-only ones.
    static var catalog: [SurroundTheme] {
        SurroundTheme.pickerThemes.filter {
            !$0.isDebugOnly || (SurroundTheme.sellsPaidThemes && SurroundTheme.nextRelease.contains($0))
        }
    }

    private static func joined(_ themes: [SurroundTheme]) -> String {
        themes.map(\.rawValue).joined(separator: ",")
    }

    /// Run once, before anything else writes preferences. A fresh install has
    /// seen everything it starts with and shows no count; an install that was
    /// already in use has seen the original four.
    static func seedIfNeeded(_ defaults: UserDefaults, inUseBefore: Bool) {
        guard defaults.string(forKey: SettingKey<String>.seenThemes.name) == nil else { return }
        defaults.set(joined(inUseBefore ? original : catalog), forKey: SettingKey<String>.seenThemes.name)
    }

    /// Whether these preferences already hold anything of Surround's.
    static func wasInUse(_ defaults: UserDefaults, suiteName: String) -> Bool {
        let stored = defaults.persistentDomain(forName: suiteName) ?? [:]
        return stored.keys.contains { $0.hasPrefix("com.honganhkhoa.Surround.") }
    }

    static func unseen(_ seenThemes: String, in catalog: [SurroundTheme] = ThemeNews.catalog) -> [SurroundTheme] {
        // Nothing stored yet (a preview): nothing is new.
        guard !seenThemes.isEmpty else { return [] }
        let seen = Set(seenThemes.split(separator: ",").map(String.init))
        return catalog.filter { !seen.contains($0.rawValue) }
    }

    static func markAllSeen(_ defaults: UserDefaults) {
        defaults.set(joined(catalog), forKey: SettingKey<String>.seenThemes.name)
    }
}

// MARK: - Buying one theme

/// Where the one-time purchase of a theme stands, for its page. A cancelled
/// purchase goes back to `idle`; a bought theme is read from the entitlements.
enum ThemePurchaseState: Equatable {
    case idle
    /// The App Store sheet is up, or the purchase is being checked.
    case buying
    /// The purchase could not be completed.
    case failed
    /// Ask to Buy: waiting for approval. It lasts until the purchase is
    /// approved or the app closes; the App Store never reports a refusal.
    case waitingForApproval
}

// MARK: - UI testing

#if DEBUG
extension ThemeEntitlements {
    /// What an offline UI-test run starts with, from
    /// `SurroundUITestContract.themeAccessLaunchArgument`:
    /// `free` (the default), `supporter`, `owns:<id>[,<id>]`, or
    /// `lapsed:<id>` (free, after a tier that included `<id>` ended).
    /// The theme a run starts in (`themeLaunchArgument`) counts as owned, so
    /// captures and journeys that set a theme keep it.
    static func uiTesting(arguments: [String]) -> ThemeEntitlements {
        var entitlements = ThemeEntitlements()
        let access = value(after: SurroundUITestContract.themeAccessLaunchArgument, in: arguments) ?? "free"
        if access == "supporter" {
            entitlements.hasSupporterTier = true
        } else if access.hasPrefix("owns:") {
            entitlements.ownedThemeIDs = Set(access.dropFirst("owns:".count).split(separator: ",").map(String.init))
        }
        if !access.hasPrefix("lapsed:"),
           let startID = value(after: SurroundUITestContract.themeLaunchArgument, in: arguments),
           let start = SurroundTheme(rawValue: startID), start.isPaid {
            entitlements.ownedThemeIDs.insert(start.pickerTheme.rawValue)
        }
        return entitlements
    }

    fileprivate static func value(after argument: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }
}

extension SurroundTheme {
    /// The theme a launch argument names, as in
    /// `--surround-ui-theme-page feltMeadow`: nil without the argument, and
    /// where no theme follows it.
    static func uiTesting(named argument: String, in arguments: [String]) -> SurroundTheme? {
        ThemeEntitlements.value(after: argument, in: arguments).flatMap(SurroundTheme.init(rawValue:))
    }
}

extension ThemeAccess {
    /// Writes what `lapsed:<id>` stands for into a UI-test run's preferences:
    /// Classic in use, and the record of the theme that locked again.
    static func seedUITesting(_ defaults: UserDefaults, arguments: [String]) {
        guard let access = ThemeEntitlements.value(after: SurroundUITestContract.themeAccessLaunchArgument, in: arguments),
              access.hasPrefix("lapsed:"),
              let theme = SurroundTheme(rawValue: String(access.dropFirst("lapsed:".count))), theme.isPaid else {
            return
        }
        defaults[.gameTheme] = SurroundTheme.standard.rawValue
        defaults[.lostTheme] = LostTheme(themeID: theme.pickerTheme.rawValue, reason: .tierEnded)
    }
}
#endif
