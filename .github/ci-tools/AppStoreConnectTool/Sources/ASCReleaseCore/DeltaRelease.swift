import CryptoKit
import Foundation

// Delta publication: replace only the screenshot slots and What's New fields
// that differ from what an editable version already holds.
//
// A new App Store version inherits the previous version's screenshots and
// notes. Apple records each screenshot's `sourceFileChecksum` (the MD5 of the
// file it received), so a slot whose desired file has the same MD5 and name is
// already right and needs no request. Replaced files need no backup download:
// the previous version keeps its own copies, and the reviewer keeps the files.
//
// Every mutation is journaled before and after a single attempt. A rerun
// resumes from the journal; an intent without a recorded outcome stops for
// reconciliation instead of being sent again. A status Apple returned is a
// known refusal, so a later run may try it again.

public enum DeltaFamilies {
    public static let duoDirectory = "iphone-duo-profile"
    public static let duoDisplayType = "APP_IPHONE_DUO"
}

public struct DeltaSlot: Codable, Equatable, Sendable {
    public let appStoreLocale: String
    public let screenshotConfiguration: String
    public let family: String
    public let displayType: String
    public let position: Int
    public let path: String
    public let fileName: String
    public let byteCount: Int
    public let md5: String
    public let sha256: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// The remote screenshot (or Duo placement) currently at this position, if any.
    public let remoteID: String?
    public let remoteChecksum: String?
    public let unchanged: Bool
    /// Duo only: the catalog specification the image must be processed under.
    public let duoSpecID: String?
}

public struct DeltaRemoval: Codable, Equatable, Sendable {
    public let appStoreLocale: String
    public let displayType: String
    public let remoteID: String
}

public struct DeltaNote: Codable, Equatable, Sendable {
    public let appStoreLocale: String
    public let localizationID: String
    public let whatsNew: String
    public let changed: Bool
}

public struct DeltaLegacySet: Codable, Equatable, Sendable {
    public let appStoreLocale: String
    public let displayType: String
    public let setID: String
    public let baseline: [String]
}

public struct DeltaDuoLocale: Codable, Equatable, Sendable {
    public let appStoreLocale: String
    public let localizationID: String
    public let baseline: [String]
}

public struct DeltaPlan: Codable, Equatable, Sendable {
    public static let mode = "delta-screenshot-release"
    public let schemaVersion: Int
    public let mode: String
    public let version: String
    public let versionID: String
    public let appID: String
    public let bundleID: String
    public let snapshotFingerprint: String
    public let assetLibraryID: String?
    public let duoCatalog: [JSONValue]?
    public let legacySets: [DeltaLegacySet]
    public let duoLocales: [DeltaDuoLocale]
    public let slots: [DeltaSlot]
    public let removals: [DeltaRemoval]
    public let notes: [DeltaNote]

    public var changedSlots: [DeltaSlot] { slots.filter { !$0.unchanged } }

    public func summary() -> String {
        let changed = changedSlots
        let legacy = changed.filter { $0.displayType != DeltaFamilies.duoDisplayType }
        let duo = changed.filter { $0.displayType == DeltaFamilies.duoDisplayType }
        let legacySets = Set(legacy.map { "\($0.appStoreLocale)|\($0.displayType)" })
            .union(removals.filter { $0.displayType != DeltaFamilies.duoDisplayType }.map { "\($0.appStoreLocale)|\($0.displayType)" })
        let duoLocales = Set(duo.map(\.appStoreLocale))
        let notesChanged = notes.filter(\.changed)
        // Legacy: delete, reserve, commit per slot and one ordering per set.
        // Duo: reserve, commit, unplace, place per slot and one ordering per locale.
        let writes = legacy.count * 3 + legacySets.count + duo.count * 4 + duoLocales.count + notesChanged.count + removals.count
        return """
        Version \(version) (\(versionID)): \(slots.count) slots, \(slots.count - changed.count) already match and get no requests.
        Replace \(legacy.count) screenshots in \(legacySets.count) iPhone/iPad sets and \(duo.count) Duo images in \(duoLocales.count) locales; remove \(removals.count).
        What's New: \(notesChanged.count) of \(notes.count) differ\(notesChanged.isEmpty ? "" : ": " + notesChanged.map(\.appStoreLocale).joined(separator: ", ")).
        About \(writes) API writes and \(changed.count) file uploads, plus one list per set per processing poll and a final check.
        """
    }
}

public enum DeltaPlanBuilder {
    /// Reads `<root>/<screenshotConfiguration>/<family directory>/*.png` in name
    /// order for every release locale and configured family, plus the optional
    /// `iphone-duo-profile` directory, which needs a GET-only Duo inspection.
    public static func build(release: NormalizedRelease, configuration: LocaleConfiguration,
                             snapshot: RemoteSnapshot, duoInspection: JSONValue?,
                             screenshotsRoot: URL) throws -> DeltaPlan {
        // A DeltaPlan carries iOS and Duo placement IDs and has no platform
        // field. A Mac review must go through the platform-bound manifest.
        guard release.platform == "IOS", configuration.platform == "IOS", snapshot.platform == "IOS" else {
            throw ReleaseToolError.validation("Delta plans support iOS only")
        }
        guard snapshot.requestedVersion == release.version, snapshot.bundleId == release.bundleId,
              let target = snapshot.targetVersion, target.versionString == release.version else {
            throw ReleaseToolError.validation("Delta publication needs an existing \(release.version) version in the snapshot")
        }
        guard target.state == "PREPARE_FOR_SUBMISSION" else {
            throw ReleaseToolError.validation("Version \(release.version) is \(target.state ?? "unknown"), not editable")
        }
        let fm = FileManager.default
        func pngs(_ directory: URL) throws -> [URL] {
            try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "png" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        let hasDuo = release.localizations.contains {
            fm.fileExists(atPath: screenshotsRoot.appendingPathComponent($0.screenshotConfiguration)
                .appendingPathComponent(DeltaFamilies.duoDirectory).path)
        }
        var adapter: DuoAssetLibraryAdapter?
        var duoCatalog: [JSONValue]?
        var specs: [JSONValue] = []
        if hasDuo {
            guard let inspection = duoInspection,
                  inspection["targetVersion"]?["id"] == .string(target.id),
                  inspection["requestedVersion"] == .string(release.version),
                  inspection["remoteMutationsPerformed"] == .bool(false),
                  let library = inspection["assetLibraryId"]?.stringValue,
                  let catalog = inspection["catalogResources"]?.arrayValue else {
                throw ReleaseToolError.validation("Duo screenshots need a GET-only Duo inspection of the same target version")
            }
            adapter = try DuoAssetLibraryAdapter(catalog: catalog, assetLibraryID: library)
            duoCatalog = catalog
            specs = adapter!.routing["imageSpecs"]?.arrayValue ?? []
        }

        var slots: [DeltaSlot] = [], removals: [DeltaRemoval] = [], notes: [DeltaNote] = []
        var legacySets: [DeltaLegacySet] = [], duoLocales: [DeltaDuoLocale] = []
        for locale in release.localizations {
            guard let remote = target.localizations.first(where: { $0.locale == locale.appStoreLocale }) else {
                throw ReleaseToolError.validation("Target has no \(locale.appStoreLocale) localization; add it before a delta publication")
            }
            let current = remote.attributes["whatsNew"]?.stringValue
            notes.append(DeltaNote(appStoreLocale: locale.appStoreLocale, localizationID: remote.id,
                                   whatsNew: locale.whatsNew, changed: current != locale.whatsNew))
            let localeRoot = screenshotsRoot.appendingPathComponent(locale.screenshotConfiguration)
            for family in configuration.screenshotFamilies {
                let files = try pngs(localeRoot.appendingPathComponent(family.directory))
                guard (1...family.expectedCount).contains(files.count) else {
                    throw ReleaseToolError.validation("\(locale.screenshotConfiguration)/\(family.directory) has \(files.count) PNGs; expected 1–\(family.expectedCount)")
                }
                let sets = remote.screenshotSets.filter { $0.displayType == family.displayType }
                guard sets.count == 1 else {
                    throw ReleaseToolError.validation("\(locale.appStoreLocale) has no single \(family.displayType) set to update")
                }
                let set = sets[0]
                legacySets.append(DeltaLegacySet(appStoreLocale: locale.appStoreLocale, displayType: family.displayType,
                                                 setID: set.id, baseline: set.screenshots.map(\.id)))
                for (index, file) in files.enumerated() {
                    let data = try Data(contentsOf: file)
                    let decoded = try ImageValidation.decodePNG(data, context: file.path)
                    let size = ScreenshotPixelSize(pixelWidth: decoded.pixelWidth, pixelHeight: decoded.pixelHeight)
                    let transposed = ScreenshotPixelSize(pixelWidth: decoded.pixelHeight, pixelHeight: decoded.pixelWidth)
                    guard family.acceptedPixelSizes.contains(size) ||
                          (family.allowsMixedOrientations == true && family.acceptedPixelSizes.contains(transposed)) else {
                        throw ReleaseToolError.validation("\(file.path) is \(size.pixelWidth)x\(size.pixelHeight), not a \(family.name) size")
                    }
                    try ImageValidation.validateScreenshot(data, pixelWidth: decoded.pixelWidth,
                                                           pixelHeight: decoded.pixelHeight, context: file.path)
                    slots.append(slot(locale, family: family.directory, displayType: family.displayType, index: index,
                                      file: file, data: data, width: decoded.pixelWidth, height: decoded.pixelHeight,
                                      remote: set.screenshots.indices.contains(index) ? set.screenshots[index] : nil, spec: nil))
                }
                for extra in set.screenshots.dropFirst(files.count) {
                    removals.append(DeltaRemoval(appStoreLocale: locale.appStoreLocale, displayType: family.displayType, remoteID: extra.id))
                }
            }
            guard hasDuo, let adapter else { continue }
            let duoFiles = try pngs(localeRoot.appendingPathComponent(DeltaFamilies.duoDirectory))
            let limit = adapter.routing["maxCountPerGroupAndLocalization"]?.intValue ?? 10
            guard duoFiles.count == limit else {
                throw ReleaseToolError.validation("\(locale.screenshotConfiguration)/\(DeltaFamilies.duoDirectory) needs \(limit) PNGs")
            }
            let inspected = duoInspection?["localizations"]?.arrayValue?.filter { $0["locale"] == .string(locale.appStoreLocale) } ?? []
            guard inspected.count == 1, inspected[0]["localizationId"] == .string(remote.id),
                  let placements = inspected[0]["orderedPlacements"]?.arrayValue?.compactMap({ $0["id"]?.stringValue }) else {
                throw ReleaseToolError.validation("Duo inspection has no \(locale.appStoreLocale) baseline for this target")
            }
            duoLocales.append(DeltaDuoLocale(appStoreLocale: locale.appStoreLocale, localizationID: remote.id, baseline: placements))
            // The legacy APP_IPHONE_DUO view mirrors the placements and carries
            // Apple's checksums, so it says which positions already match.
            let legacyDuo = remote.screenshotSets.first { $0.displayType == DeltaFamilies.duoDisplayType }?.screenshots ?? []
            let mirrored = legacyDuo.count == placements.count
            for (index, file) in duoFiles.enumerated() {
                let data = try Data(contentsOf: file)
                let decoded = try ImageValidation.decodePNG(data, context: file.path)
                let matches = specs.filter { $0["pixelWidth"]?.intValue == decoded.pixelWidth && $0["pixelHeight"]?.intValue == decoded.pixelHeight }
                guard matches.count == 1, let spec = matches[0]["specId"]?.stringValue else {
                    throw ReleaseToolError.validation("\(file.path) matches no single Duo catalog specification")
                }
                try ImageValidation.validateScreenshot(data, pixelWidth: decoded.pixelWidth, pixelHeight: decoded.pixelHeight, context: file.path)
                let placement = placements.indices.contains(index) ? placements[index] : nil
                let legacy = mirrored ? legacyDuo[index] : nil
                let built = slot(locale, family: DeltaFamilies.duoDirectory, displayType: DeltaFamilies.duoDisplayType,
                                 index: index, file: file, data: data, width: decoded.pixelWidth, height: decoded.pixelHeight,
                                 remote: legacy, spec: spec)
                slots.append(DeltaSlot(appStoreLocale: built.appStoreLocale, screenshotConfiguration: built.screenshotConfiguration,
                    family: built.family, displayType: built.displayType, position: built.position, path: built.path,
                    fileName: built.fileName, byteCount: built.byteCount, md5: built.md5, sha256: built.sha256,
                    pixelWidth: built.pixelWidth, pixelHeight: built.pixelHeight, remoteID: placement,
                    remoteChecksum: built.remoteChecksum, unchanged: built.unchanged && placement != nil, duoSpecID: spec))
            }
        }
        return DeltaPlan(schemaVersion: 1, mode: DeltaPlan.mode, version: release.version, versionID: target.id,
                         appID: snapshot.appId, bundleID: release.bundleId, snapshotFingerprint: snapshot.fingerprint,
                         assetLibraryID: adapter?.assetLibraryID, duoCatalog: duoCatalog, legacySets: legacySets,
                         duoLocales: duoLocales, slots: slots, removals: removals, notes: notes)
    }

    private static func slot(_ locale: NormalizedLocaleRelease, family: String, displayType: String, index: Int,
                             file: URL, data: Data, width: Int, height: Int,
                             remote: RemoteScreenshot?, spec: String?) -> DeltaSlot {
        let md5 = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let checksum = remote?.checksum?.lowercased()
        return DeltaSlot(appStoreLocale: locale.appStoreLocale, screenshotConfiguration: locale.screenshotConfiguration,
                         family: family, displayType: displayType, position: index + 1, path: file.standardizedFileURL.path,
                         fileName: file.lastPathComponent, byteCount: data.count, md5: md5, sha256: FileIO.sha256(data),
                         pixelWidth: width, pixelHeight: height, remoteID: remote?.id, remoteChecksum: checksum,
                         unchanged: checksum == md5 && remote?.fileName == file.lastPathComponent, duoSpecID: spec)
    }
}

/// Append-only JSON Lines journal. Each line is synced before the request it
/// announces is sent.
public final class DeltaJournal {
    public let url: URL
    public private(set) var records: [String: [String: JSONValue]] = [:]

    public init(url: URL) throws {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
                let row = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
                guard let key = row["key"]?.stringValue, let object = row.objectValue else {
                    throw ReleaseToolError.validation("Malformed delta journal line")
                }
                records[key] = object
            }
        } else {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw ReleaseToolError.validation("Cannot create the delta journal at \(url.path)")
            }
        }
    }

    public func phase(_ key: String) -> String? { records[key]?["phase"]?.stringValue }
    public func result(_ key: String, _ field: String) -> JSONValue? { records[key]?["result"]?[field] }

    public func append(_ key: String, _ phase: String, _ result: [String: JSONValue] = [:]) throws {
        var row: [String: JSONValue] = ["key": .string(key), "phase": .string(phase),
                                        "at": .string(ISO8601DateFormatter().string(from: Date()))]
        if !result.isEmpty { row["result"] = .object(result) }
        var data = try JSONSerialization.data(withJSONObject: JSONValue.object(row).any, options: [.sortedKeys])
        data.append(0x0A)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        try handle.synchronize()
        records[key] = row
    }

    /// IDs this journal reserved under a key prefix, in any generation.
    public func reservedIDs(prefix: String) -> Set<String> {
        Set(records.filter { $0.key.hasPrefix(prefix) && $0.key.hasSuffix(":reserve") && $0.value["phase"]?.stringValue == "done" }
            .compactMap { $0.value["result"]?["id"]?.stringValue })
    }
}

public final class DeltaPublisher {
    let plan: DeltaPlan
    let client: ASCAPIClient
    let journal: DeltaJournal
    let sleeper: (TimeInterval) -> Void
    let pollInterval: TimeInterval
    let pollLimit: Int
    let log: (String) -> Void

    public init(plan: DeltaPlan, client: ASCAPIClient, journal: DeltaJournal,
                sleeper: @escaping (TimeInterval) -> Void = Thread.sleep,
                pollInterval: TimeInterval = 10, pollLimit: Int = 120,
                log: @escaping (String) -> Void = { print($0) }) {
        self.plan = plan; self.client = client; self.journal = journal
        self.sleeper = sleeper; self.pollInterval = pollInterval; self.pollLimit = pollLimit; self.log = log
    }

    private func require(_ condition: Bool, _ reason: @autoclosure () -> String) throws {
        if !condition { throw ReleaseToolError.validation(reason()) }
    }

    @discardableResult
    func mutate(_ key: String, _ method: String, _ path: String, _ body: JSONValue? = nil) throws -> JSONValue? {
        if journal.phase(key) == "done" { return journal.records[key]?["result"] }
        try require(journal.phase(key) != "intent", "Unknown outcome for \(key); reconcile with a GET before rerunning")
        try journal.append(key, "intent", ["method": .string(method), "path": .string(path)])
        let response: JSONValue?
        do {
            response = try client.request(method: method, path: path, body: body, retryPolicy: .singleAttempt, reportHTTPStatus: true)
        } catch let error as ASCHTTPResponseError {
            try journal.append(key, "refused", ["status": .number(Double(error.statusCode))])
            throw error
        }
        var result: [String: JSONValue] = [:]
        if let id = response?["data"]?["id"] { result["id"] = id }
        if let operations = response?["data"]?["attributes"]?["uploadOperations"], key.hasSuffix(":reserve") {
            uploadOperations[key] = operations
        }
        try journal.append(key, "done", result)
        return journal.records[key]?["result"]
    }

    private var uploadOperations: [String: JSONValue] = [:]

    func localBytes(_ slot: DeltaSlot) throws -> Data {
        let data = try Data(contentsOf: URL(fileURLWithPath: slot.path))
        try require(FileIO.sha256(data) == slot.sha256 && data.count == slot.byteCount, "File changed since the plan: \(slot.path)")
        return data
    }

    /// Reserve, upload and commit one file. A reservation whose upload did not
    /// finish (its signed URLs are not journaled) is discarded and made again.
    func stage(_ slot: DeltaSlot, key base: String, reserve: (Int) throws -> (String, JSONValue),
               commit: (String) throws -> (String, JSONValue), discardPath: (String) -> String) throws -> String {
        let data = try localBytes(slot)
        var generation = 0
        while journal.phase("\(base):g\(generation):reserve") == "done" {
            let id = journal.result("\(base):g\(generation):reserve", "id")!.stringValue!
            if journal.phase("\(base):g\(generation):upload") == "done" {
                let (path, body) = try commit(id)
                try mutate("\(base):g\(generation):commit", "PATCH", path, body)
                return id
            }
            try mutate("\(base):g\(generation):discard", "DELETE", discardPath(id))
            generation += 1
        }
        let key = "\(base):g\(generation)"
        let (path, body) = try reserve(data.count)
        guard let id = try mutate("\(key):reserve", "POST", path, body)?["id"]?.stringValue,
              let operations = uploadOperations["\(key):reserve"]?.arrayValue, !operations.isEmpty else {
            throw ReleaseToolError.api("Reservation for \(key) returned no ID or upload operations")
        }
        for operation in operations { try client.upload(operation: UploadOperation.parse(operation), fileData: data) }
        try journal.append("\(key):upload", "done")
        let (commitPath, commitBody) = try commit(id)
        try mutate("\(key):commit", "PATCH", commitPath, commitBody)
        return id
    }

    func listSet(_ id: String) throws -> [JSONValue] {
        try client.list(path: "/v1/appScreenshotSets/\(id)/appScreenshots", query: [URLQueryItem(name: "limit", value: "20")])
    }

    func legacySet(_ locale: String, _ displayType: String) throws -> DeltaLegacySet {
        guard let set = plan.legacySets.first(where: { $0.appStoreLocale == locale && $0.displayType == displayType }) else {
            throw ReleaseToolError.validation("Plan has no \(displayType) set for \(locale)")
        }
        return set
    }

    public func publish(confirmedVersion: String, locales: Set<String>? = nil) throws {
        try require(confirmedVersion == plan.version, "Confirmed version \(confirmedVersion) differs from the plan's \(plan.version)")
        let inScope: (String) -> Bool = { locales?.contains($0) ?? true }
        let changed = plan.changedSlots.filter { inScope($0.appStoreLocale) }
        let legacy = changed.filter { $0.displayType != DeltaFamilies.duoDisplayType }
        let duo = changed.filter { $0.displayType == DeltaFamilies.duoDisplayType }
        let removals = plan.removals.filter { inScope($0.appStoreLocale) }
        for slot in changed { _ = try localBytes(slot) }

        try client.withPhase(.initialVerification) {
            let target = try client.request(method: "GET", path: "/v1/appStoreVersions/\(plan.versionID)")?["data"]
            try require(target?["attributes"]?["versionString"] == .string(plan.version) &&
                        target?["attributes"]?["appVersionState"] == .string("PREPARE_FOR_SUBMISSION"),
                        "Version \(plan.version) is no longer editable")
        }

        // 1. iPhone/iPad: check each set holds only what the plan or this
        //    journal expects, delete what is replaced (a set holds at most
        //    ten), then reserve, upload and commit.
        var created: [String: [Int: String]] = [:]
        try client.withPhase(.imageStaging) {
            let bySet = Dictionary(grouping: legacy) { "\($0.appStoreLocale)|\($0.displayType)" }
            let removalSets = Dictionary(grouping: removals.filter { $0.displayType != DeltaFamilies.duoDisplayType }) {
                "\($0.appStoreLocale)|\($0.displayType)" }
            for name in Set(bySet.keys).union(removalSets.keys).sorted() {
                let parts = name.split(separator: "|").map(String.init)
                let set = try legacySet(parts[0], parts[1])
                let current = Set(try listSet(set.setID).compactMap { $0["id"]?.stringValue })
                let ours = journal.reservedIDs(prefix: "legacy:\(set.setID):")
                try require(current.subtracting(set.baseline).subtracting(ours).isEmpty,
                            "\(name) holds screenshots that neither the plan nor this journal knows")
                let rows = (bySet[name] ?? []).sorted { $0.position < $1.position }
                let doomed = rows.compactMap(\.remoteID) + (removalSets[name] ?? []).map(\.remoteID)
                for id in doomed where current.contains(id) {
                    try mutate("legacy:delete:\(id)", "DELETE", "/v1/appScreenshots/\(id)")
                }
                for slot in rows {
                    let id = try stage(slot, key: "legacy:\(set.setID):\(slot.position)", reserve: { size in
                        ("/v1/appScreenshots", .object(["data": .object(["type": .string("appScreenshots"),
                            "attributes": .object(["fileName": .string(slot.fileName), "fileSize": .number(Double(size))]),
                            "relationships": .object(["appScreenshotSet": .object(["data": .object([
                                "type": .string("appScreenshotSets"), "id": .string(set.setID)])])])])]))
                    }, commit: { id in
                        ("/v1/appScreenshots/\(id)", .object(["data": .object(["type": .string("appScreenshots"), "id": .string(id),
                            "attributes": .object(["uploaded": .bool(true), "sourceFileChecksum": .string(slot.md5)])])]))
                    }, discardPath: { "/v1/appScreenshots/\($0)" })
                    created[set.setID, default: [:]][slot.position] = id
                }
                if created[set.setID] == nil { created[set.setID] = [:] }
                log("Staged \(rows.count) in \(name)")
            }
        }

        // 2. Duo images live in the Asset Library: stage them all before any
        //    placement changes, so each group keeps its cards until then.
        var duoImages: [String: [Int: String]] = [:]
        var adapter: DuoAssetLibraryAdapter?
        if !duo.isEmpty {
            guard let catalog = plan.duoCatalog, let library = plan.assetLibraryID else {
                throw ReleaseToolError.validation("Plan has Duo slots but no Asset Library catalog")
            }
            adapter = try DuoAssetLibraryAdapter(catalog: catalog, assetLibraryID: library)
            try client.withPhase(.imageStaging) {
                for slot in duo {
                    let id = try stage(slot, key: "duo:\(slot.appStoreLocale):\(slot.position)", reserve: { size in
                        let request = try adapter!.reserveImage(fileName: slot.fileName, fileSize: size)
                        return (request.path, request.body)
                    }, commit: { id in
                        let request = try adapter!.commitImage(imageID: id)
                        return (request.path, request.body)
                    }, discardPath: { "/v1/appAssetLibraryImages/\($0)" })
                    duoImages[slot.appStoreLocale, default: [:]][slot.position] = id
                }
                log("Staged \(duo.count) Duo images")
            }
        }

        // 3. Processing overlaps the uploads; poll a set with one list request.
        var processed: [String: JSONValue] = [:]
        try client.withPhase(.processingPoll) {
            var pendingSets = Set(created.filter { !$0.value.isEmpty }.keys)
            // An image this journal already placed needs no further check.
            var pendingImages = Set(duoImages.flatMap { locale, images in
                images.filter { journal.phase("duo:place:\(locale):\($0.key)") != "done" }.map(\.value)
            })
            var rounds = 0
            while true {
                for set in pendingSets.sorted() {
                    let states = Dictionary(uniqueKeysWithValues: try listSet(set).compactMap { row -> (String, String)? in
                        guard let id = row["id"]?.stringValue else { return nil }
                        return (id, row["attributes"]?["assetDeliveryState"]?["state"]?.stringValue ?? "")
                    })
                    let mine = created[set]!.values.map { states[$0] ?? "MISSING" }
                    try require(!mine.contains("FAILED") && !mine.contains("MISSING"), "Processing failed in set \(set): \(mine)")
                    if mine.allSatisfy({ $0 == "COMPLETE" }) { pendingSets.remove(set) }
                }
                for id in pendingImages.sorted() {
                    guard let image = try client.request(method: "GET", path: "/v1/appAssetLibraryImages/\(id)")?["data"] else {
                        throw ReleaseToolError.api("Duo image \(id) disappeared")
                    }
                    let state = image["attributes"]?["state"]?.stringValue ?? ""
                    try require(!state.contains("FAIL"), "Duo image \(id) failed processing: \(state)")
                    if state == "PREPARE_FOR_SUBMISSION", image["attributes"]?["specId"]?.stringValue != nil {
                        processed[id] = image; pendingImages.remove(id)
                    }
                }
                if pendingSets.isEmpty && pendingImages.isEmpty { break }
                rounds += 1
                try require(rounds < pollLimit, "Processing still pending: \(pendingSets.count) sets, \(pendingImages.count) Duo images; rerun to resume")
                log("Waiting for processing: \(pendingSets.count) sets, \(pendingImages.count) Duo images")
                sleeper(pollInterval)
            }
        }

        // 4. Order each changed set once.
        try client.withPhase(.placementMutation) {
            for (setID, positions) in created.sorted(by: { $0.key < $1.key }) {
                guard let set = plan.legacySets.first(where: { $0.setID == setID }) else { continue }
                let desired = plan.slots.filter { $0.appStoreLocale == set.appStoreLocale && $0.displayType == set.displayType }
                    .sorted { $0.position < $1.position }.map { positions[$0.position] ?? $0.remoteID! }
                let current = try listSet(setID).compactMap { $0["id"]?.stringValue }
                try require(Set(current) == Set(desired), "Set \(set.appStoreLocale) \(set.displayType) differs from the plan before ordering")
                if current != desired {
                    try mutate("legacy:order:\(setID)", "PATCH", "/v1/appScreenshotSets/\(setID)/relationships/appScreenshots",
                               .object(["data": .array(desired.map { .object(["type": .string("appScreenshots"), "id": .string($0)]) })]))
                }
            }
        }

        // 5. Duo placements: replace changed positions, then order once.
        if let adapter {
            let service = ASCDuoPublishingService(client: client)
            let group = adapter.routing["placementGroup"]!.stringValue!
            try client.withPhase(.placementMutation) {
                for (locale, images) in duoImages.sorted(by: { $0.key < $1.key }) {
                    guard let row = plan.duoLocales.first(where: { $0.appStoreLocale == locale }) else { continue }
                    let placed = Set(images.keys.compactMap { journal.result("duo:place:\(locale):\($0)", "id")?.stringValue })
                    var current = try service.placements(localizationID: row.localizationID, group: group).map(\.id)
                    try require(Set(current).subtracting(row.baseline).subtracting(placed).isEmpty,
                                "Duo \(locale) holds placements that neither the plan nor this journal knows")
                    for position in images.keys.sorted() {
                        let old = row.baseline[position - 1]
                        if current.contains(old) { try mutate("duo:unplace:\(old)", "DELETE", "/v1/appAssetLibraryPlacements/\(old)") }
                    }
                    var desired = row.baseline
                    for (position, imageID) in images.sorted(by: { $0.key < $1.key }) {
                        let slot = duo.first { $0.appStoreLocale == locale && $0.position == position }!
                        if let id = journal.result("duo:place:\(locale):\(position)", "id")?.stringValue,
                           journal.phase("duo:place:\(locale):\(position)") == "done" {
                            desired[position - 1] = id
                            continue
                        }
                        let request = try adapter.placeProcessedImage(processed[imageID]!, expectedSpecID: slot.duoSpecID!,
                                                                      localizationID: row.localizationID)
                        guard let id = try mutate("duo:place:\(locale):\(position)", request.method, request.path, request.body)?["id"]?.stringValue else {
                            throw ReleaseToolError.api("Placement for \(locale) \(position) returned no ID")
                        }
                        desired[position - 1] = id
                    }
                    current = try service.placements(localizationID: row.localizationID, group: group).map(\.id)
                    try require(Set(current) == Set(desired), "Duo \(locale) differs from the plan before ordering")
                    if current != desired {
                        let request = try adapter.orderPlacements(desired, localizationID: row.localizationID)
                        try mutate("duo:order:\(locale)", request.method, request.path, request.body)
                    }
                    log("Placed Duo \(locale)")
                }
            }
        }

        // 6. What's New, only where it differs.
        try client.withPhase(.metadata) {
            for note in plan.notes where note.changed && inScope(note.appStoreLocale) {
                try mutate("notes:\(note.appStoreLocale)", "PATCH", "/v1/appStoreVersionLocalizations/\(note.localizationID)",
                           .object(["data": .object(["type": .string("appStoreVersionLocalizations"), "id": .string(note.localizationID),
                                                     "attributes": .object(["whatsNew": .string(note.whatsNew)])])]))
            }
        }
    }

    /// Read-only check: every set holds the planned files (by Apple's
    /// checksum), in order and processed; each Duo group holds its count; and
    /// What's New matches. Returns the mismatches.
    public func verify(locales: Set<String>? = nil) throws -> [String] {
        var problems: [String] = []
        try client.withPhase(.finalVerification) {
            let inScope: (String) -> Bool = { locales?.contains($0) ?? true }
            let groups = Dictionary(grouping: plan.slots.filter { inScope($0.appStoreLocale) }) { "\($0.appStoreLocale)|\($0.displayType)" }
            for (name, rows) in groups.sorted(by: { $0.key < $1.key }) {
                let first = rows[0]
                let setID: String
                if first.displayType == DeltaFamilies.duoDisplayType {
                    let sets = try client.list(path: "/v1/appStoreVersionLocalizations/\(plan.duoLocales.first { $0.appStoreLocale == first.appStoreLocale }!.localizationID)/appScreenshotSets",
                                               query: [URLQueryItem(name: "limit", value: "50")])
                        .filter { $0["attributes"]?["screenshotDisplayType"] == .string(DeltaFamilies.duoDisplayType) }
                    guard sets.count == 1, let id = sets[0]["id"]?.stringValue else { problems.append("\(name): no Duo view"); continue }
                    setID = id
                } else {
                    setID = try legacySet(first.appStoreLocale, first.displayType).setID
                }
                let remote = try listSet(setID)
                let sums = remote.map { $0["attributes"]?["sourceFileChecksum"]?.stringValue?.lowercased() ?? "-" }
                let states = Set(remote.map { $0["attributes"]?["assetDeliveryState"]?["state"]?.stringValue ?? "-" })
                if sums != rows.sorted(by: { $0.position < $1.position }).map(\.md5) { problems.append("\(name): files or order differ") }
                if states != ["COMPLETE"] { problems.append("\(name): not all processed (\(states.sorted()))") }
            }
            for note in plan.notes where inScope(note.appStoreLocale) {
                let remote = try client.request(method: "GET", path: "/v1/appStoreVersionLocalizations/\(note.localizationID)")
                if remote?["data"]?["attributes"]?["whatsNew"]?.stringValue != note.whatsNew {
                    problems.append("\(note.appStoreLocale): What's New differs")
                }
            }
        }
        return problems
    }
}
