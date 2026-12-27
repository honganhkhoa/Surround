import Foundation
import XCTest
@testable import ASCReleaseCore

extension ASCReleaseCoreTests {
    private func macInput(_ root: URL, languages: [String: String] = ["ja": "ja-JP"]) throws -> URL {
        let config = LocaleConfiguration(
            bundleId: "com.example.Surround",
            localizations: languages.keys.sorted().map {
                LocaleMapping(appStoreLocale: $0, screenshotConfiguration: languages[$0]!)
            }
        )
        let url = root.appendingPathComponent("ios.json")
        try FileIO.writeJSON(config, to: url)
        return url
    }

    func testMacPilotIsOnlyForReviewAndFullSetPreservesTheOriginalMappings() throws {
        try withTemporaryDirectory { root in
            let input = try macInput(root, languages: ["ja": "ja-JP", "zh-Hant": "zh-Hant-TW"])
            let image = try png(width: 1_280, height: 800)
            let pilot = root.appendingPathComponent("pilot")
            let output = root.appendingPathComponent("full")
            try FileIO.write(data: image, to: root.appendingPathComponent("ja-JP/mac/01-home.png"))
            XCTAssertThrowsError(try MacScreenshotReview.prepare(
                configurationURL: input, screenshotsRoot: root, locale: "ja-JP", output: pilot
            ))
            XCTAssertEqual(try MacScreenshotReview.prepare(
                configurationURL: input, screenshotsRoot: root, locale: "ja", output: pilot
            ), 1)
            XCTAssertEqual(try FileIO.readJSON(at: pilot.appendingPathComponent("pilot.json"))["pilot"], .bool(true))
            XCTAssertFalse(FileManager.default.fileExists(atPath: pilot.appendingPathComponent("mac-locales.json").path))
            func check() throws -> Int {
                try MacScreenshotReview.prepare(configurationURL: input, screenshotsRoot: root, output: output)
            }
            XCTAssertThrowsError(try check())
            let other = root.appendingPathComponent("zh-Hant-TW/mac/01-game.png")
            try FileIO.write(data: image, to: other)
            XCTAssertThrowsError(try check(), "The same ordered scenes are required")
            try FileManager.default.moveItem(at: other, to: root.appendingPathComponent("zh-Hant-TW/mac/01-home.png"))
            XCTAssertEqual(try check(), 2)
            let ios = try LocaleConfiguration.load(from: input)
            let mac = try LocaleConfiguration.load(from: output.appendingPathComponent("mac-locales.json"))
            XCTAssertEqual(ios.platform, "IOS")
            XCTAssertEqual(ios.screenshotFamilies, LocaleConfiguration.defaultScreenshotFamilies)
            XCTAssertEqual(mac.platform, "MAC_OS")
            XCTAssertEqual(mac.localizations, ios.localizations)
            XCTAssertEqual(mac.screenshotFamilies.map(\.displayType), ["APP_DESKTOP"])
            XCTAssertEqual(mac.screenshotFamilies.map(\.expectedCount), [1])
            let review = try FileIO.readJSON(at: output.appendingPathComponent("capture-metadata.json"))
            XCTAssertEqual(review["files"]?["ja"]?.arrayValue?.first?["sha256"], .string(FileIO.sha256(image)))
            XCTAssertThrowsError(try check(), "Existing reviews must never be overwritten")
            XCTAssertNoThrow(try MacScreenshotReview.validateMetadata(review, mappings: mac.localizations.reversed()))
            let swapped = [
                LocaleMapping(appStoreLocale: "ja", screenshotConfiguration: "zh-Hant-TW"),
                LocaleMapping(appStoreLocale: "zh-Hant", screenshotConfiguration: "ja-JP")
            ]
            XCTAssertThrowsError(try MacScreenshotReview.validateMetadata(review, mappings: swapped),
                                 "Identical images do not make locale folders interchangeable")
            var mixed = try XCTUnwrap(review.objectValue)
            mixed["devices"] = .object(["mac": try XCTUnwrap(review["devices"]?["mac"]), "ipad-13": .object([:])])
            XCTAssertThrowsError(try MacScreenshotReview.validateMetadata(.object(mixed), mappings: mac.localizations))
        }
    }

    func testMacReviewChecksExporterReceiptBeforePilotAndFullReview() throws {
        try withTemporaryDirectory { root in
            let input = try macInput(root)
            let folder = root.appendingPathComponent("ja-JP")
            let receipt = folder.appendingPathComponent("source.json")
            let review = root.appendingPathComponent("review")
            let image = try png(width: 1_280, height: 800)
            let scenes = ["01-home.png", "02-game.png", "03-analysis.png", "04-public-games.png", "05-messages.png"]
            var files: [String: JSONValue] = [:]
            for scene in scenes {
                try FileIO.write(data: image, to: folder.appendingPathComponent("mac/\(scene)"))
                files[scene] = .object(["attachment": .string("original-\(scene)"), "sha256": .string(FileIO.sha256(image))])
            }
            let original: [String: JSONValue] = [
                "schemaVersion": .number(1), "resultBundle": .string("ja-JP.xcresult"),
                "test": .string("CompatibilityScreenshotTests/testMacNativeListingScreenshots"),
                "appStoreLocale": .string("ja"), "screenshotConfiguration": .string("ja-JP"), "files": .object(files)
            ]
            func prepare(_ locale: String? = nil) throws -> Int {
                try MacScreenshotReview.prepare(
                    configurationURL: input, screenshotsRoot: root, locale: locale, output: review
                )
            }
            func reject(_ key: String, _ value: JSONValue) throws {
                var invalid = original
                invalid[key] = value
                try FileIO.writeJSONValue(.object(invalid), to: receipt)
                XCTAssertThrowsError(try prepare("ja"), key)
                XCTAssertThrowsError(try prepare(), key)
                XCTAssertFalse(FileManager.default.fileExists(atPath: review.path))
            }
            try reject("schemaVersion", .number(2))
            try reject("appStoreLocale", .string("fr-FR"))
            try reject("screenshotConfiguration", .string("fr-FR"))
            try reject("test", .string("AnotherTest"))
            try reject("resultBundle", .string("../ja-JP.xcresult"))
            var altered = files
            altered["01-home.png"] = .object(["attachment": .string("home.png"), "sha256": .string(FileIO.sha256(Data()))])
            try reject("files", .object(altered))
            altered["01-home.png"] = files["02-game.png"]
            try reject("files", .object(altered))
            altered["01-home.png"] = nil
            try reject("files", .object(altered))
            altered["01-renamed.png"] = files["01-home.png"]
            try reject("files", .object(altered))

            let saved = root.appendingPathComponent("receipt.json")
            try FileIO.writeJSONValue(.object(original), to: saved)
            try FileManager.default.removeItem(at: receipt)
            try FileManager.default.createSymbolicLink(at: receipt, withDestinationURL: saved)
            XCTAssertThrowsError(try prepare())
            try FileManager.default.removeItem(at: receipt)
            try FileManager.default.moveItem(at: saved, to: receipt)
            XCTAssertEqual(try prepare("ja"), scenes.count)
            XCTAssertEqual(try MacScreenshotReview.prepare(
                configurationURL: input, screenshotsRoot: root, output: root.appendingPathComponent("full")
            ), scenes.count)
        }
    }

    func testMacReviewRejectsAliasesOnCaseInsensitiveVolumes() throws {
        try withTemporaryDirectory { root in
            let input = try macInput(root, languages: ["en-US": "en-US", "en-GB": "en-us"])
            let output = root.appendingPathComponent("review")
            try FileIO.write(data: png(width: 1_280, height: 800), to: root.appendingPathComponent("en-US/mac/01-home.png"))
            XCTAssertThrowsError(try MacScreenshotReview.prepare(
                configurationURL: input, screenshotsRoot: root, output: output
            )) { error in
                XCTAssertTrue(String(describing: error).contains("duplicate Mac"))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
    }

    func testMacReviewRejectsTransposedAlphaMixedMissingAndLinkedScreenshots() throws {
        try withTemporaryDirectory { root in
            let input = try macInput(root)
            let output = root.appendingPathComponent("review")
            let home = root.appendingPathComponent("ja-JP/mac/01-home.png")
            let game = root.appendingPathComponent("ja-JP/mac/02-game.png")
            func check() throws -> Int {
                try MacScreenshotReview.prepare(configurationURL: input, screenshotsRoot: root, output: output)
            }
            for invalid in [try png(width: 800, height: 1_280), try png(width: 1_280, height: 800, hasAlpha: true),
                            try png(width: 900, height: 760), Data("bad".utf8)] {
                try FileIO.write(data: invalid, to: home)
                XCTAssertThrowsError(try check())
            }
            let valid = try png(width: 1_280, height: 800)
            try FileIO.write(data: valid, to: home)
            try FileManager.default.createSymbolicLink(at: game, withDestinationURL: home)
            XCTAssertThrowsError(try check())
            try FileManager.default.removeItem(at: game)
            try FileIO.write(data: png(width: 1_440, height: 900), to: game)
            XCTAssertThrowsError(try check())
            try FileManager.default.removeItem(at: home)
            XCTAssertThrowsError(try check())
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
    }

    func testMacScreenshotsCannotFallBackToPhoneOrTabletSizes() throws {
        try withTemporaryDirectory { root in
            let config = root.appendingPathComponent("config.json")
            func load(_ platform: String, _ families: [ScreenshotFamily]) throws -> LocaleConfiguration {
                let value = LocaleConfiguration(
                    bundleId: "com.example.App", platform: platform,
                    localizations: [.init(appStoreLocale: "ja", screenshotConfiguration: "ja-JP")],
                    screenshotFamilies: families
                )
                try FileIO.writeJSON(value, to: config)
                return try LocaleConfiguration.load(from: config)
            }
            func family(_ width: Int, _ height: Int, count: Int = 4) -> ScreenshotFamily {
                .init(name: "mac", directory: "mac", displayType: "APP_DESKTOP",
                      expectedCount: count, pixelWidth: width, pixelHeight: height)
            }
            for (width, height) in [(1_280, 800), (1_440, 900), (2_560, 1_600), (2_880, 1_800)] {
                XCTAssertNoThrow(try load("MAC_OS", [family(width, height)]))
            }
            XCTAssertThrowsError(try load("IOS", [family(1_280, 800)]))
            XCTAssertThrowsError(try load("MAC_OS", []))
            XCTAssertThrowsError(try load("MAC_OS", LocaleConfiguration.defaultScreenshotFamilies))
            XCTAssertThrowsError(try load("MAC_OS", [family(2_752, 2_064)]))
            XCTAssertThrowsError(try load("MAC_OS", [family(1_280, 800, count: 11)]))
            XCTAssertThrowsError(try load("TV_OS", [family(1_280, 800)]))
        }
    }

    func testMacManifestBindsThePlatformAndThePreviouslyReviewedBytes() throws {
        try withTemporaryDirectory { root in
            let input = try macInput(root)
            let capture = root.appendingPathComponent("ja-JP/mac/01-home.png")
            try FileIO.write(data: png(width: 1_280, height: 800), to: capture)
            let review = root.appendingPathComponent("review")
            try MacScreenshotReview.prepare(configurationURL: input, screenshotsRoot: root, output: review)
            let config = review.appendingPathComponent("mac-locales.json")
            let metadata = review.appendingPathComponent("capture-metadata.json")
            let release = NormalizedRelease(
                version: "3.0", bundleId: "com.example.Surround", platform: "MAC_OS",
                sourceReleasePath: "release.json", sourceDigest: "source",
                localizations: [.init(appStoreLocale: "ja", screenshotConfiguration: "ja-JP",
                                      whatsNew: "Notes", versionMetadata: ["whatsNew": .string("Notes")],
                                      appMetadata: [:], sourceFiles: [:])],
                versionMetadata: [:]
            )
            let version = RemoteVersion(
                id: "version", versionString: release.version, state: "PREPARE_FOR_SUBMISSION",
                attributes: ["platform": .string("MAC_OS")],
                localizations: [.init(id: "loc", locale: "ja", attributes: [:], screenshotSets: [])]
            )
            let info = RemoteAppInfo(id: "info", state: "PREPARE_FOR_SUBMISSION", localizations: [
                .init(id: "info-loc", locale: "ja", attributes: [:])
            ])
            func snapshot(_ fingerprint: String) -> RemoteSnapshot {
                RemoteSnapshot(capturedAt: "now", fingerprint: fingerprint, appId: "app", bundleId: release.bundleId,
                               platform: release.platform, requestedVersion: release.version, targetVersion: version,
                               sourceVersion: version, appInfo: info)
            }
            let remote = try snapshot(SnapshotService.fingerprint(snapshot: snapshot("")))
            let releaseURL = root.appendingPathComponent("normalized.json")
            let remoteURL = root.appendingPathComponent("remote.json")
            try FileIO.writeJSON(release, to: releaseURL)
            try FileIO.writeJSON(remote, to: remoteURL)
            func build() throws -> PublishManifest {
                try ManifestBuilder.build(
                    releaseURL: releaseURL, configurationURL: config, screenshotsRoot: root,
                    captureMetadataURL: metadata, remoteSnapshotURL: remoteURL,
                    outputURL: root.appendingPathComponent("manifest.json"), reviewHTMLURL: root.appendingPathComponent("review.html")
                )
            }
            let manifest = try build()
            try ManifestBuilder.verify(manifest)
            XCTAssertEqual(manifest.localizations.first?.screenshotSets.first?.displayType, "APP_DESKTOP")
            XCTAssertThrowsError(try DeltaPlanBuilder.build(
                release: release, configuration: LocaleConfiguration.load(from: config),
                snapshot: remote, duoInspection: nil, screenshotsRoot: root
            ))
            let originalRelease = try Data(contentsOf: releaseURL)
            let remapped = String(decoding: originalRelease, as: UTF8.self)
                .replacingOccurrences(of: "ja-JP", with: "ja")
            try FileIO.write(data: Data(remapped.utf8), to: releaseURL)
            XCTAssertThrowsError(try build(), "Normalization must use the reviewed folder for each language")
            try FileIO.write(data: originalRelease, to: releaseURL)
            var changed = try Data(contentsOf: capture)
            changed.append(0)
            try FileIO.write(data: changed, to: capture)
            XCTAssertThrowsError(try build(), "A changed file must not enter the reviewed manifest")
            XCTAssertThrowsError(try ManifestBuilder.verify(manifest))
        }
    }
}
