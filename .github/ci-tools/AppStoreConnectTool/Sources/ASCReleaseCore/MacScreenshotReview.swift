import Foundation

/// An offline inventory of native, opaque PNGs. The Mac reuses the app's
/// locale mappings, never the capture families or dimensions of iOS.
public enum MacScreenshotReview {
    static let platform = "MAC_OS"
    static let displayType = "APP_DESKTOP"
    static let sizes: Set<ScreenshotPixelSize> = [
        .init(pixelWidth: 1_280, pixelHeight: 800),
        .init(pixelWidth: 1_440, pixelHeight: 900),
        .init(pixelWidth: 2_560, pixelHeight: 1_600),
        .init(pixelWidth: 2_880, pixelHeight: 1_800),
    ]

    static func validate(_ families: [ScreenshotFamily]) throws {
        guard families.count == 1, let mac = families.first, mac.name == "mac", mac.directory == "mac",
              mac.displayType == displayType, mac.allowsMixedOrientations != true,
              (1...10).contains(mac.expectedCount),
              Set(mac.acceptedPixelSizes).isSubset(of: sizes) else {
            throw ReleaseToolError.validation("Expected one Mac desktop family with 1–10 landscape screenshots at an accepted Mac resolution")
        }
    }

    // A shared image (for example a board without labels) may have the same
    // bytes in several languages. Keep the locale-to-folder pairing as well.
    private static func configurationMap(_ mappings: [LocaleMapping]) throws -> JSONValue {
        guard !mappings.isEmpty,
              Set(mappings.map { $0.appStoreLocale.lowercased() }).count == mappings.count,
              Set(mappings.map { $0.screenshotConfiguration.lowercased() }).count == mappings.count else {
            throw ReleaseToolError.validation("Unknown pilot locale or duplicate Mac locale or capture folder")
        }
        return .object(Dictionary(uniqueKeysWithValues: mappings.map {
            ($0.appStoreLocale, .string($0.screenshotConfiguration))
        }))
    }

    static func validateMetadata(_ metadata: JSONValue, mappings: [LocaleMapping]) throws {
        let expected = try configurationMap(mappings)
        guard metadata["schemaVersion"] == .number(2),
              metadata["configurationsByLocale"] == expected,
              let locales = metadata["locales"]?.arrayValue, locales.count == mappings.count,
              locales.compactMap(\.stringValue).sorted() == mappings.map(\.screenshotConfiguration).sorted(),
              metadata["devices"]?.objectValue?.keys.sorted() == ["mac"],
              metadata["scenes"]?.objectValue?.keys.sorted() == ["mac"] else {
            throw ReleaseToolError.validation("Review the Mac captures again with the current locale mappings")
        }
    }

    private static func directory(_ path: URL) throws {
        let info = try path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else {
            throw ReleaseToolError.validation("Expected an ordinary capture directory at \(path.path)")
        }
    }

    private static func pngs(root: URL, mapping: LocaleMapping) throws -> [URL] {
        let language = mapping.screenshotConfiguration
        guard language.range(of: #"^[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*$"#, options: .regularExpression) != nil else {
            throw ReleaseToolError.validation("Invalid Mac screenshot configuration")
        }
        let locale = root.appendingPathComponent(language)
        let mac = locale.appendingPathComponent("mac")
        try directory(locale)
        try directory(mac)
        let files = try FileManager.default.contentsOfDirectory(
            at: mac, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]
        ).sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard (1...10).contains(files.count) else {
            throw ReleaseToolError.validation("Expected 1–10 Mac screenshots in \(mac.path)")
        }
        for (index, url) in files.enumerated() {
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            let name = url.lastPathComponent
            guard properties.isRegularFile == true, properties.isSymbolicLink != true,
                  name.hasPrefix(String(format: "%02d-", index + 1)),
                  name.range(of: #"^[0-9]{2}-[A-Za-z0-9][A-Za-z0-9_-]*\.png$"#, options: .regularExpression) != nil else {
                throw ReleaseToolError.validation("Use numbered PNGs such as 01-home.png in order. Check \(url.path)")
            }
        }
        return files
    }

    // A manual set has no receipt. For an export, check the original locale
    // and bytes before a fresh review could bless a stale or swapped folder.
    private static func validateExport(
        root: URL, mapping: LocaleMapping, images: [JSONValue]
    ) throws {
        let folder = root.appendingPathComponent(mapping.screenshotConfiguration)
        let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        guard let url = entries.first(where: { $0.lastPathComponent == "source.json" }) else { return }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
            throw ReleaseToolError.validation("Expected an ordinary source.json file in \(folder.path)")
        }

        let source = try FileIO.readJSON(at: url)
        guard source["schemaVersion"] == .number(1),
              source["test"] == .string("CompatibilityScreenshotTests/testMacNativeListingScreenshots"),
              source["appStoreLocale"] == .string(mapping.appStoreLocale),
              source["screenshotConfiguration"] == .string(mapping.screenshotConfiguration),
              let bundle = source["resultBundle"]?.stringValue, bundle.hasSuffix(".xcresult"), !bundle.contains("/"),
              let files = source["files"]?.objectValue, files.count == images.count else {
            throw ReleaseToolError.validation("Mac export does not match \(mapping.appStoreLocale). Check \(url.path)")
        }
        var attachments = Set<String>()
        for image in images {
            guard let name = image["fileName"]?.stringValue, let file = files[name],
                  let attachment = file["attachment"]?.stringValue,
                  !["", ".", ".."].contains(attachment), !attachment.contains("/"),
                  attachments.insert(attachment).inserted, file["sha256"] == image["sha256"] else {
                throw ReleaseToolError.validation("Mac captures differ from \(url.path). Export the original test result again.")
            }
        }
    }

    /// A pilot is for human review only. A full set produces the exact
    /// platform-specific locale file used by the manifest builder.
    @discardableResult
    public static func prepare(
        configurationURL: URL, screenshotsRoot: URL, locale: String? = nil, output: URL
    ) throws -> Int {
        let base = try LocaleConfiguration.load(from: configurationURL)
        guard base.platform == "IOS" else {
            throw ReleaseToolError.validation("Start with the canonical release locale mappings")
        }
        let mappings = base.localizations.filter { locale == nil || $0.appStoreLocale == locale }
        let configurations = try configurationMap(mappings)
        var size: ScreenshotPixelSize?
        var scenes: [String]?
        var files: [String: JSONValue] = [:]
        for mapping in mappings {
            let urls = try pngs(root: screenshotsRoot, mapping: mapping)
            let names = urls.map(\.lastPathComponent)
            guard scenes == nil || scenes == names else {
                throw ReleaseToolError.validation("Mac scene names or ordering differ for \(mapping.appStoreLocale)")
            }
            scenes = names
            let images = try urls.map { url -> JSONValue in
                let data = try Data(contentsOf: url)
                let image = try ImageValidation.decodePNG(data, context: url.path)
                let pixels = ScreenshotPixelSize(pixelWidth: image.pixelWidth, pixelHeight: image.pixelHeight)
                guard !image.hasAlpha, sizes.contains(pixels), size == nil || size == pixels else {
                    throw ReleaseToolError.validation("Expected one native Mac pixel size and no alpha channel. Check \(url.path)")
                }
                size = pixels
                return .object(["fileName": .string(url.lastPathComponent), "sha256": .string(FileIO.sha256(data))])
            }
            try validateExport(root: screenshotsRoot, mapping: mapping, images: images)
            files[mapping.appStoreLocale] = .array(images)
        }
        guard let scenes, let size else { throw ReleaseToolError.validation("Missing Mac captures") }
        let family = ScreenshotFamily(
            name: "mac", directory: "mac", displayType: displayType, expectedCount: scenes.count,
            pixelWidth: size.pixelWidth, pixelHeight: size.pixelHeight
        )
        let config = LocaleConfiguration(
            bundleId: base.bundleId, platform: platform, localizations: mappings, screenshotFamilies: [family]
        )
        let count = scenes.count * mappings.count
        let metadata: JSONValue = .object([
            "schemaVersion": .number(2), "platform": .string(platform), "bundleId": .string(base.bundleId),
            "pilot": .bool(locale != nil), "expectedScreenshotCount": .number(Double(count)),
            "configurationsByLocale": configurations,
            "locales": .array(mappings.map { .string($0.screenshotConfiguration) }),
            "devices": .object(["mac": .object([
                "pixelWidth": .number(Double(size.pixelWidth)), "pixelHeight": .number(Double(size.pixelHeight)),
                "displayType": .string(displayType)
            ])]),
            "scenes": .object(["mac": .array(scenes.map(JSONValue.string))]),
            "files": .object(files)
        ])
        let fm = FileManager.default
        let parent = output.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".mac-review-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        if locale == nil {
            try FileIO.writeJSON(config, to: staging.appendingPathComponent("mac-locales.json"))
        }
        let file = locale == nil ? "capture-metadata.json" : "pilot.json"
        try FileIO.writeJSONValue(metadata, to: staging.appendingPathComponent(file))
        try fm.moveItem(at: staging, to: output)
        return count
    }

    static func verify(_ manifest: PublishManifest) throws {
        let metadata = manifest.captureMetadata
        try validateMetadata(metadata, mappings: manifest.release.localizations.map {
            LocaleMapping(appStoreLocale: $0.appStoreLocale, screenshotConfiguration: $0.screenshotConfiguration)
        })
        let device = metadata["devices"]?["mac"]
        guard metadata["platform"] == .string(platform), metadata["pilot"] == .bool(false),
              metadata["bundleId"] == .string(manifest.release.bundleId),
              device?["displayType"] == .string(displayType),
              let scenes = metadata["scenes"]?["mac"]?.arrayValue, (1...10).contains(scenes.count),
              let files = metadata["files"]?.objectValue,
              Set(files.keys) == Set(manifest.localizations.map(\.appStoreLocale)) else {
            throw ReleaseToolError.validation("A complete Mac screenshot review is required")
        }
        for locale in manifest.localizations {
            guard locale.screenshotSets.count == 1, let set = locale.screenshotSets.first,
                  set.family == "mac", set.displayType == displayType, set.allowsMixedOrientations != true,
                  sizes.contains(.init(pixelWidth: set.pixelWidth, pixelHeight: set.pixelHeight)),
                  set.pixelWidth == device?["pixelWidth"]?.intValue, set.pixelHeight == device?["pixelHeight"]?.intValue,
                  set.screenshots.map({ JSONValue.string($0.fileName) }) == scenes,
                  let reviewed = files[locale.appStoreLocale]?.arrayValue, reviewed.count == scenes.count,
                  zip(reviewed, set.screenshots).allSatisfy({ record, screenshot in
                      record["fileName"] == .string(screenshot.fileName) &&
                          record["sha256"] == .string(screenshot.sha256)
                  }) else {
                throw ReleaseToolError.validation("Mac screenshots differ from review for \(locale.appStoreLocale)")
            }
        }
    }
}
