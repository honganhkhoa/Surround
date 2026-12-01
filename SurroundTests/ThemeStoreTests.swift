import XCTest

final class ThemeStoreTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    private let tier = "com.honganhkhoa.Surround.SurroundSupporter2"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        suiteName = "ThemeStoreTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    // MARK: Which themes are sold

    func testThePaidThemesAndTheNextReleaseArePinned() {
        XCTAssertEqual(SurroundTheme.paid, [.frostPine, .feltMeadow, .christmasKeepsakes])
        XCTAssertEqual(SurroundTheme.nextRelease, [.flowingInk, .frostPine, .feltMeadow, .christmasKeepsakes])
        for theme in SurroundTheme.allCases {
            XCTAssertEqual(theme.isPaid, SurroundTheme.paid.contains(theme), "\(theme)")
        }
    }

    func testTheNextReleaseShipsAndItsPaidThemesNeedAnEntitlement() {
        // The switch is on: the four themes ship, after the free ones that
        // shipped before, and only the paid ones are locked.
        XCTAssertTrue(SurroundTheme.shipsNextRelease)
        XCTAssertTrue(SurroundTheme.sellsPaidThemes)
        XCTAssertEqual(SurroundTheme.released, [.standard, .surroundStudio, .rakedGarden, .nebulaPearl,
                                                .flowingInk, .frostPine, .feltMeadow, .christmasKeepsakes])
        for theme in SurroundTheme.nextRelease {
            XCTAssertFalse(theme.isDebugOnly, "\(theme)")
            XCTAssertEqual(theme.needsEntitlement, theme.isPaid, "\(theme)")
        }
        for theme in SurroundTheme.allCases where !theme.isPaid {
            XCTAssertFalse(theme.needsEntitlement, "\(theme)")
            XCTAssertTrue(ThemeEntitlements().unlocks(theme), "\(theme)")
        }
        for theme in SurroundTheme.paid {
            XCTAssertFalse(ThemeEntitlements().unlocks(theme), "\(theme)")
            XCTAssertTrue(ThemeEntitlements(hasSupporterTier: true).unlocks(theme), "\(theme)")
            XCTAssertTrue(ThemeEntitlements(ownedThemeIDs: [theme.rawValue]).unlocks(theme), "\(theme)")
        }
        // Flowing Ink's four looks ship, or stay behind, together.
        for look: SurroundTheme in [.flowingInk, .flowingInkJade, .flowingInkJadePlain, .flowingInkPlain] {
            XCTAssertEqual(look.isDebugOnly, SurroundTheme.flowingInk.isDebugOnly, "\(look)")
            XCTAssertFalse(look.isPaid, "\(look)")
        }
    }

    func testEachPaidThemeHasItsAppStoreProduct() {
        XCTAssertEqual(SurroundTheme.christmasKeepsakes.storeProductID, "com.honganhkhoa.Surround.theme.christmasKeepsakes")
        XCTAssertEqual(SurroundTheme.frostPine.storeProductID, "com.honganhkhoa.Surround.theme.frostPine")
        XCTAssertEqual(SurroundTheme.feltMeadow.storeProductID, "com.honganhkhoa.Surround.theme.feltMeadow")
        XCTAssertEqual(SurroundTheme.storeProductIDs.count, 3)
        for theme in SurroundTheme.paid {
            let productID = try? XCTUnwrap(theme.storeProductID)
            XCTAssertEqual(productID.flatMap(SurroundTheme.init(storeProductID:)), theme)
        }
        for theme in SurroundTheme.allCases where !theme.isPaid {
            XCTAssertNil(theme.storeProductID, "\(theme)")
        }
    }

    func testOnlyAPaidThemesProductNamesATheme() {
        XCTAssertNil(SurroundTheme(storeProductID: tier))
        XCTAssertNil(SurroundTheme(storeProductID: "com.honganhkhoa.Surround.theme.nightGarden"))
        XCTAssertNil(SurroundTheme(storeProductID: "com.honganhkhoa.Surround.theme.standard"))
        XCTAssertNil(SurroundTheme(storeProductID: "com.honganhkhoa.Surround.theme.flowingInk"))
        XCTAssertNil(SurroundTheme(storeProductID: "com.honganhkhoa.Surround.theme."))
        XCTAssertNil(SurroundTheme(storeProductID: "frostPine"))
    }

    func testAThemesProductIsNeverASupporterTier() {
        // The transaction listener stores a transaction as the Supporter
        // state only when its product is one of these.
        XCTAssertEqual(SurroundService.supporterProductIds.count, 4)
        XCTAssertTrue(SurroundService.supporterProductIds.contains(tier))
        XCTAssertTrue(SurroundService.supporterProductIds.isDisjoint(with: SurroundTheme.storeProductIDs))
    }

    // MARK: Reading StoreKit's entitlements

    func testAnActiveTierAndBoughtThemesAreRead() {
        let entitlements = ThemeEntitlements(
            records: [
                StoreEntitlementRecord(productID: tier),
                StoreEntitlementRecord(productID: "com.honganhkhoa.Surround.theme.feltMeadow")
            ],
            supporterProductIDs: SurroundService.supporterProductIds
        )
        XCTAssertTrue(entitlements.hasSupporterTier)
        XCTAssertEqual(entitlements.ownedThemeIDs, ["feltMeadow"])
        XCTAssertTrue(entitlements.owns(.feltMeadow))
        XCTAssertFalse(entitlements.owns(.frostPine))
        XCTAssertFalse(entitlements.isEmpty)
    }

    func testATierThatStoreKitStillListsCountsThroughItsBillingGracePeriod() {
        // StoreKit lists a tier in its billing grace period after the paid
        // period's own expiry date. The rules read no date, so a Supporter in
        // grace keeps a paid theme in use.
        let inGrace = ThemeEntitlements(
            records: [StoreEntitlementRecord(productID: tier)],
            supporterProductIDs: SurroundService.supporterProductIds
        )
        XCTAssertTrue(inGrace.hasSupporterTier)

        defaults[.gameTheme] = "frostPine"
        XCTAssertNil(ThemeAccess.settle(
            defaults, previous: ThemeEntitlements(hasSupporterTier: true), current: inGrace, enforcing: true
        ))
        XCTAssertEqual(defaults[.gameTheme], "frostPine")
        XCTAssertNil(defaults[.lostTheme])
    }

    func testATierThatStoreKitNoLongerListsOrThatWasRefundedCountsForNothing() {
        let ended = ThemeEntitlements(records: [], supporterProductIDs: SurroundService.supporterProductIds)
        XCTAssertFalse(ended.hasSupporterTier)

        let refunded = ThemeEntitlements(
            records: [StoreEntitlementRecord(productID: tier, revocationDate: now)],
            supporterProductIDs: SurroundService.supporterProductIds
        )
        XCTAssertFalse(refunded.hasSupporterTier)
        XCTAssertTrue(refunded.isEmpty)
    }

    func testARefundedOrNoLongerSharedThemeIsNotOwned() {
        let entitlements = ThemeEntitlements(
            records: [
                StoreEntitlementRecord(productID: "com.honganhkhoa.Surround.theme.frostPine", revocationDate: now),
                StoreEntitlementRecord(productID: "com.honganhkhoa.Surround.theme.christmasKeepsakes")
            ],
            supporterProductIDs: SurroundService.supporterProductIds
        )
        XCTAssertEqual(entitlements.ownedThemeIDs, ["christmasKeepsakes"])
    }

    func testABoughtThemeIsNotReadAsATier() {
        // The bug this replaces: any transaction became the Supporter state.
        let entitlements = ThemeEntitlements(
            records: [StoreEntitlementRecord(productID: "com.honganhkhoa.Surround.theme.frostPine")],
            supporterProductIDs: SurroundService.supporterProductIds
        )
        XCTAssertFalse(entitlements.hasSupporterTier)
        XCTAssertTrue(entitlements.unlocks(.frostPine, enforcing: true))
        XCTAssertFalse(entitlements.unlocks(.feltMeadow, enforcing: true))
    }

    func testUnknownProductsAreIgnored() {
        let entitlements = ThemeEntitlements(
            records: [StoreEntitlementRecord(productID: "com.example.other")],
            supporterProductIDs: SurroundService.supporterProductIds
        )
        XCTAssertTrue(entitlements.isEmpty)
    }

    // MARK: May this person use this theme

    func testFreeThemesNeedNothing() {
        let nothing = ThemeEntitlements()
        for theme in SurroundTheme.allCases where !theme.isPaid {
            XCTAssertTrue(nothing.unlocks(theme, enforcing: true), "\(theme)")
        }
    }

    func testAPaidThemeNeedsItsPurchaseOrASupporterTier() {
        let nothing = ThemeEntitlements()
        let supporter = ThemeEntitlements(hasSupporterTier: true)
        let owner = ThemeEntitlements(ownedThemeIDs: ["feltMeadow"])
        for theme in SurroundTheme.paid {
            XCTAssertFalse(nothing.unlocks(theme, enforcing: true), "\(theme)")
            XCTAssertTrue(supporter.unlocks(theme, enforcing: true), "\(theme)")
            XCTAssertEqual(owner.unlocks(theme, enforcing: true), theme == .feltMeadow, "\(theme)")
        }
    }

    /// A theme's page calls it theirs only when it stays: bought, or shared
    /// by a family member. A theme that only comes with a tier locks again
    /// when the tier ends.
    func testAThemeThatOnlyComesWithATierIsNotCalledTheirs() {
        let supporter = ThemeEntitlements(hasSupporterTier: true)
        for theme in SurroundTheme.paid {
            XCTAssertTrue(supporter.comesOnlyWithTier(theme), "\(theme)")
        }
        for theme in SurroundTheme.allCases where !theme.isPaid {
            XCTAssertFalse(supporter.comesOnlyWithTier(theme), "\(theme) is free, with a tier or without")
        }

        // Bought, it is theirs, whether a tier is active as well or not.
        let both = ThemeEntitlements(hasSupporterTier: true, ownedThemeIDs: ["feltMeadow"])
        XCTAssertFalse(both.comesOnlyWithTier(.feltMeadow))
        XCTAssertTrue(both.comesOnlyWithTier(.frostPine))
        XCTAssertFalse(ThemeEntitlements(ownedThemeIDs: ["feltMeadow"]).comesOnlyWithTier(.feltMeadow))

        // Locked: its page says neither.
        XCTAssertFalse(ThemeEntitlements().comesOnlyWithTier(.feltMeadow))
    }

    #if DEBUG
    func testALaunchArgumentNamesItsTheme() {
        let page = SurroundUITestContract.themePageLaunchArgument
        XCTAssertEqual(SurroundTheme.uiTesting(named: page, in: ["Surround", page, "feltMeadow"]), .feltMeadow)
        XCTAssertNil(SurroundTheme.uiTesting(named: page, in: ["Surround", "feltMeadow"]))
        XCTAssertNil(SurroundTheme.uiTesting(named: page, in: ["Surround", page]))
        // The demo's argument stands alone too: what follows is another argument.
        let demo = SurroundUITestContract.demoGameLaunchArgument
        XCTAssertNil(SurroundTheme.uiTesting(
            named: demo, in: ["Surround", demo, SurroundUITestContract.themeAccessLaunchArgument, "supporter"]
        ))
        XCTAssertEqual(SurroundTheme.uiTesting(named: demo, in: ["Surround", demo, "frostPine"]), .frostPine)
    }
    #endif

    func testNothingIsLockedWhilePaidThemesAreNotSold() {
        // The rule for a build with the next release's switch off.
        let nothing = ThemeEntitlements()
        for theme in SurroundTheme.allCases {
            XCTAssertTrue(nothing.unlocks(theme, enforcing: false), "\(theme)")
        }
    }

    // MARK: A theme in use that locks again

    func testAnEndedTierReturnsTheThemeInUseToClassicOnce() {
        defaults[.gameTheme] = "frostPine"
        let lost = ThemeAccess.settle(
            defaults,
            previous: ThemeEntitlements(hasSupporterTier: true),
            current: ThemeEntitlements(),
            enforcing: true
        )
        XCTAssertEqual(lost, LostTheme(themeID: "frostPine", reason: .tierEnded))
        XCTAssertEqual(defaults[.gameTheme], "standard")
        XCTAssertEqual(defaults[.lostTheme], LostTheme(themeID: "frostPine", reason: .tierEnded))
        XCTAssertEqual(defaults[.lostTheme]?.announced, false)

        // The next reading finds Classic in use and leaves the record alone,
        // also once Home has shown its card.
        var announced = try? XCTUnwrap(defaults[.lostTheme])
        announced?.announced = true
        defaults[.lostTheme] = announced
        XCTAssertNil(ThemeAccess.settle(defaults, previous: ThemeEntitlements(), current: ThemeEntitlements(), enforcing: true))
        XCTAssertEqual(defaults[.gameTheme], "standard")
        XCTAssertEqual(defaults[.lostTheme], LostTheme(themeID: "frostPine", reason: .tierEnded, announced: true))
    }

    func testAPurchaseThatIsGoneSaysSo() {
        defaults[.gameTheme] = "christmasKeepsakes"
        let lost = ThemeAccess.settle(
            defaults,
            previous: ThemeEntitlements(ownedThemeIDs: ["christmasKeepsakes"]),
            current: ThemeEntitlements(),
            enforcing: true
        )
        XCTAssertEqual(lost?.reason, .purchaseGone)
        XCTAssertEqual(defaults[.gameTheme], "standard")
    }

    func testABoughtThemeOutlastsTheTier() {
        defaults[.gameTheme] = "feltMeadow"
        let lost = ThemeAccess.settle(
            defaults,
            previous: ThemeEntitlements(hasSupporterTier: true, ownedThemeIDs: ["feltMeadow"]),
            current: ThemeEntitlements(ownedThemeIDs: ["feltMeadow"]),
            enforcing: true
        )
        XCTAssertNil(lost)
        XCTAssertEqual(defaults[.gameTheme], "feltMeadow")
        XCTAssertNil(defaults[.lostTheme])
    }

    func testAFreeThemeInUseIsLeftAlone() {
        for theme in ["standard", "nebulaPearl", "flowingInkJade", "nightGarden", "unknown"] {
            defaults[.gameTheme] = theme
            XCTAssertNil(ThemeAccess.settle(
                defaults, previous: ThemeEntitlements(hasSupporterTier: true), current: ThemeEntitlements(), enforcing: true
            ), theme)
            XCTAssertEqual(defaults[.gameTheme], theme)
            XCTAssertNil(defaults[.lostTheme])
        }
    }

    func testARenewalClearsTheRecordButDoesNotBringTheThemeBack() {
        defaults[.gameTheme] = "frostPine"
        ThemeAccess.settle(defaults, previous: ThemeEntitlements(hasSupporterTier: true), current: ThemeEntitlements(), enforcing: true)
        XCTAssertNotNil(defaults[.lostTheme])

        let lost = ThemeAccess.settle(
            defaults, previous: ThemeEntitlements(), current: ThemeEntitlements(hasSupporterTier: true), enforcing: true
        )
        XCTAssertNil(lost)
        XCTAssertNil(defaults[.lostTheme])
        XCTAssertEqual(defaults[.gameTheme], "standard")
    }

    func testBuyingTheLostThemeClearsTheRecordToo() {
        defaults[.gameTheme] = "frostPine"
        ThemeAccess.settle(defaults, previous: ThemeEntitlements(hasSupporterTier: true), current: ThemeEntitlements(), enforcing: true)
        ThemeAccess.settle(
            defaults, previous: ThemeEntitlements(), current: ThemeEntitlements(ownedThemeIDs: ["feltMeadow"]), enforcing: true
        )
        XCTAssertNotNil(defaults[.lostTheme], "another theme's purchase does not unlock the lost one")
        ThemeAccess.settle(
            defaults, previous: ThemeEntitlements(), current: ThemeEntitlements(ownedThemeIDs: ["frostPine"]), enforcing: true
        )
        XCTAssertNil(defaults[.lostTheme])
    }

    func testNothingIsTakenAwayWhilePaidThemesAreNotSold() {
        // The rule for a build with the next release's switch off.
        defaults[.gameTheme] = "frostPine"
        XCTAssertNil(ThemeAccess.settle(defaults, previous: ThemeEntitlements(hasSupporterTier: true),
                                        current: ThemeEntitlements(), enforcing: false))
        XCTAssertEqual(defaults[.gameTheme], "frostPine")
        XCTAssertNil(defaults[.lostTheme])
    }

    func testAThemeInUseLocksAgainByDefaultNowThatThemesAreSold() {
        // With the switch on, the rules apply without being asked for.
        defaults[.gameTheme] = "frostPine"
        let lost = ThemeAccess.settle(defaults, previous: ThemeEntitlements(hasSupporterTier: true),
                                      current: ThemeEntitlements())
        XCTAssertEqual(lost, LostTheme(themeID: "frostPine", reason: .tierEnded))
        XCTAssertEqual(defaults[.gameTheme], "standard")
        // Flowing Ink is free and stays.
        defaults[.gameTheme] = "flowingInkJade"
        XCTAssertNil(ThemeAccess.settle(defaults, previous: ThemeEntitlements(), current: ThemeEntitlements()))
        XCTAssertEqual(defaults[.gameTheme], "flowingInkJade")
    }

    // MARK: Storage

    func testEntitlementsAndTheLostThemeSurviveStorage() {
        let entitlements = ThemeEntitlements(hasSupporterTier: true, ownedThemeIDs: ["feltMeadow", "frostPine"])
        defaults[.themeEntitlements] = entitlements
        XCTAssertEqual(defaults[.themeEntitlements], entitlements)
        XCTAssertNil(defaults[.lostTheme])

        let lost = LostTheme(themeID: "feltMeadow", reason: .purchaseGone, announced: true)
        defaults[.lostTheme] = lost
        XCTAssertEqual(defaults[.lostTheme], lost)
        XCTAssertEqual(lost.theme, .feltMeadow)
    }

    // MARK: Themes an update added

    func testAnInstallInUseHasSeenTheOriginalFourAndAFreshOneEverything() {
        let nextCatalog: [SurroundTheme] = [.standard, .surroundStudio, .rakedGarden, .nebulaPearl,
                                            .flowingInk, .frostPine, .feltMeadow, .christmasKeepsakes]
        ThemeNews.seedIfNeeded(defaults, inUseBefore: true)
        let seen = defaults.string(forKey: SettingKey<String>.seenThemes.name) ?? ""
        XCTAssertEqual(seen, "standard,surroundStudio,rakedGarden,nebulaPearl")
        XCTAssertEqual(ThemeNews.unseen(seen, in: nextCatalog), [.flowingInk, .frostPine, .feltMeadow, .christmasKeepsakes])

        // Seeding happens once: a later launch does not forget what was seen.
        ThemeNews.seedIfNeeded(defaults, inUseBefore: false)
        XCTAssertEqual(defaults.string(forKey: SettingKey<String>.seenThemes.name), seen)

        // Opening All themes ends the count.
        ThemeNews.markAllSeen(defaults)
        let after = defaults.string(forKey: SettingKey<String>.seenThemes.name) ?? ""
        XCTAssertEqual(ThemeNews.unseen(after), [])
    }

    func testAFreshInstallCountsNothingAsNew() {
        ThemeNews.seedIfNeeded(defaults, inUseBefore: false)
        let seen = defaults.string(forKey: SettingKey<String>.seenThemes.name) ?? ""
        XCTAssertFalse(seen.isEmpty)
        XCTAssertEqual(ThemeNews.unseen(seen), [])
        // Nothing stored at all, as in a preview: nothing is new either.
        XCTAssertEqual(ThemeNews.unseen("", in: SurroundTheme.allCases), [])
    }

    func testOnlyPreferencesThatHoldSomethingOfSurroundsCountAsInUse() {
        XCTAssertFalse(ThemeNews.wasInUse(defaults, suiteName: suiteName))
        defaults.set(true, forKey: "com.example.other")
        XCTAssertFalse(ThemeNews.wasInUse(defaults, suiteName: suiteName))
        defaults[.gameTheme] = "rakedGarden"
        XCTAssertTrue(ThemeNews.wasInUse(defaults, suiteName: suiteName))
    }

    func testTheNewThemesCatalogLeavesOutDebugOnlyThemes() {
        // The eight that ship count, Flowing Ink once; an unreleased theme
        // that a Debug build offers does not.
        XCTAssertEqual(ThemeNews.catalog, [.standard, .surroundStudio, .rakedGarden, .nebulaPearl,
                                           .flowingInk, .frostPine, .feltMeadow, .christmasKeepsakes])
        // An install that was in use before the release has four new themes.
        ThemeNews.seedIfNeeded(defaults, inUseBefore: true)
        XCTAssertEqual(ThemeNews.unseen(defaults[.seenThemes] ?? ""), SurroundTheme.nextRelease)
    }

    // MARK: The local StoreKit configuration

    func testTheLocalStoreListsExactlyTheAppsProducts() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "SurroundStore", withExtension: "storekit"))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])

        let products = try XCTUnwrap(document["products"] as? [[String: Any]])
        XCTAssertEqual(Set(products.compactMap { $0["productID"] as? String }), SurroundTheme.storeProductIDs)
        for product in products {
            XCTAssertEqual(product["type"] as? String, "NonConsumable")
            XCTAssertEqual(product["familyShareable"] as? Bool, true)
        }

        let groups = try XCTUnwrap(document["subscriptionGroups"] as? [[String: Any]])
        let tiers = groups.flatMap { $0["subscriptions"] as? [[String: Any]] ?? [] }
        XCTAssertEqual(Set(tiers.compactMap { $0["productID"] as? String }), SurroundService.supporterProductIds)
        XCTAssertEqual((document["nonRenewingSubscriptions"] as? [Any])?.count, 0)
    }

    // MARK: UI-test starting states

    func testAUITestRunStartsFreeUnlessToldOtherwise() {
        let access = SurroundUITestContract.themeAccessLaunchArgument
        XCTAssertEqual(ThemeEntitlements.uiTesting(arguments: ["app"]), ThemeEntitlements())
        XCTAssertEqual(ThemeEntitlements.uiTesting(arguments: ["app", access, "free"]), ThemeEntitlements())
        XCTAssertEqual(ThemeEntitlements.uiTesting(arguments: ["app", access, "supporter"]), ThemeEntitlements(hasSupporterTier: true))
        XCTAssertEqual(
            ThemeEntitlements.uiTesting(arguments: ["app", access, "owns:feltMeadow,frostPine"]),
            ThemeEntitlements(ownedThemeIDs: ["feltMeadow", "frostPine"])
        )
    }

    func testTheThemeAUITestRunStartsInCountsAsOwned() {
        let theme = SurroundUITestContract.themeLaunchArgument
        XCTAssertEqual(
            ThemeEntitlements.uiTesting(arguments: ["app", theme, "christmasKeepsakes"]),
            ThemeEntitlements(ownedThemeIDs: ["christmasKeepsakes"])
        )
        XCTAssertEqual(ThemeEntitlements.uiTesting(arguments: ["app", theme, "nebulaPearl"]), ThemeEntitlements())
        XCTAssertEqual(ThemeEntitlements.uiTesting(arguments: ["app", theme, "nightGarden"]), ThemeEntitlements())
    }

    func testALapsedUITestRunStartsOnClassicWithTheRecord() {
        let arguments = [
            "app",
            SurroundUITestContract.themeLaunchArgument, "frostPine",
            SurroundUITestContract.themeAccessLaunchArgument, "lapsed:frostPine"
        ]
        defaults[.gameTheme] = "frostPine"
        ThemeAccess.seedUITesting(defaults, arguments: arguments)
        XCTAssertEqual(defaults[.gameTheme], "standard")
        XCTAssertEqual(defaults[.lostTheme], LostTheme(themeID: "frostPine", reason: .tierEnded))
        XCTAssertEqual(ThemeEntitlements.uiTesting(arguments: arguments), ThemeEntitlements())

        // Any other starting state writes nothing.
        defaults[.lostTheme] = nil
        ThemeAccess.seedUITesting(defaults, arguments: ["app", SurroundUITestContract.themeAccessLaunchArgument, "supporter"])
        XCTAssertNil(defaults[.lostTheme])
    }

    // MARK: Restore Purchases

    func testARestoreSaysWhetherItFoundAnything() {
        typealias Outcome = SurroundService.RestoreOutcome
        XCTAssertEqual(Outcome(hasSupporterTier: false, hasThemes: false), .foundNothing)
        XCTAssertEqual(Outcome(hasSupporterTier: true, hasThemes: false), .found)
        XCTAssertEqual(Outcome(hasSupporterTier: false, hasThemes: true), .found)
        XCTAssertEqual(Outcome(hasSupporterTier: true, hasThemes: true), .found)
    }

    func testARestoreThatCannotRunAnswersSoAndLeavesNoSpinner() async {
        // A service with no App Store, as previews and offline UI tests have.
        let service = SurroundService.previewInstance()
        let outcome = await service.restorePurchases()
        XCTAssertEqual(outcome, .notCompleted)
        XCTAssertFalse(service.processingTransaction)
    }

    // MARK: Supporter tiers

    func testATiersNumberIsTheLastCharacterOfItsProductID() {
        for id in SurroundService.supporterProductIds {
            let number = SupporterProduct.tierNumber(ofProductID: id)
            XCTAssertTrue(["1", "2", "3", "4"].contains(number), id)
            XCTAssertEqual(SupporterProduct(id: id, displayPrice: "$0.49").tierNumber, number)
        }
        XCTAssertEqual(Set(SurroundService.supporterProductIds.map(SupporterProduct.tierNumber(ofProductID:))).count, 4)
    }

    func testAPreviewSupporterHasTheirTierAmongTheListedOnes() {
        let service = SurroundService.previewInstance(supporterProductId: "com.honganhkhoa.Surround.SurroundSupporter2")
        XCTAssertEqual(service.supporterProductId, "com.honganhkhoa.Surround.SurroundSupporter2")
        XCTAssertEqual(service.supporterProducts.first { $0.id == service.supporterProductId }?.displayPrice, "$1.99")
        XCTAssertEqual(service.supporterProducts.first?.displayPrice, "$0.49", "The lowest tier is listed first.")
    }

    @MainActor
    func testATierWaitingForApprovalHoldsNoLock() {
        // Ask to Buy: an approval comes later as a transaction, a refusal
        // never comes. Nothing may stay locked for the answer.
        let service = SurroundService.previewInstance()
        let tier = "com.honganhkhoa.Surround.SurroundSupporter2"
        service.tierPurchaseBecamePending(tier)
        XCTAssertEqual(service.tiersWaitingForApproval, [tier])
        XCTAssertFalse(service.processingTransaction)
        XCTAssertTrue(service.processingProductIds.isEmpty)
    }
}
