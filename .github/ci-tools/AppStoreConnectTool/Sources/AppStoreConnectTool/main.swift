import ASCReleaseCore
import Foundation

private struct Arguments {
    let command: String
    let options: [String: String]

    init(_ raw: [String]) throws {
        guard let command = raw.first, !command.hasPrefix("-") else {
            throw ReleaseToolError.usage(Self.help)
        }
        self.command = command
        var options: [String: String] = [:]
        var index = 1
        while index < raw.count {
            let flag = raw[index]
            guard flag.hasPrefix("--"), index + 1 < raw.count else {
                throw ReleaseToolError.usage("Expected --name value, got \(flag)\n\n\(Self.help)")
            }
            guard options[flag] == nil else {
                throw ReleaseToolError.usage("Duplicate option \(flag)")
            }
            options[flag] = raw[index + 1]
            index += 2
        }
        self.options = options
    }

    func require(_ names: String..., optional: Set<String> = []) throws -> [String] {
        let expected = Set(names).union(optional)
        let unknown = Set(options.keys).subtracting(expected)
        guard unknown.isEmpty else {
            throw ReleaseToolError.usage("Unknown options: \(unknown.sorted().joined(separator: ", "))")
        }
        return try names.map { name in
            guard let value = options[name], !value.isEmpty else {
                throw ReleaseToolError.usage("Missing required option \(name)")
            }
            return value
        }
    }

    static let help = """
    app-store-connect-tool commands:

      init --version V --output DIR --locales-config FILE
      review-mac-screenshots --locales-config FILE --screenshots-root DIR --output NEW_DIR [--locale APP_STORE_LOCALE]
      validate-release --release FILE --locales-config FILE --output FILE
      snapshot --release NORMALIZED_JSON --output FILE
      inspect-duo-placement --bundle-id ID --version V --output FILE
      inspect-duo-compatibility --snapshot FILE --inspection FILE \\
        --expected-snapshot-sha256 SHA256 --expected-inspection-sha256 SHA256 --output FILE
      build-duo-placement-plan --inspection FILE --selected-import FILE \\
        --expected-inspection-sha256 SHA256 --expected-import-sha256 SHA256 \\
        --expected-selection-sha256 SHA256 --output FILE
      build-selected-handoff --release NORMALIZED_JSON --snapshot FILE \\
        --selected-import FILE --expected-import-sha256 SHA256 --expected-selection-sha256 SHA256 \\
        --evidence-acceptance FILE --expected-acceptance-sha256 SHA256 \\
        --integrity-report FILE --expected-integrity-sha256 SHA256 \\
        [--compatibility-proof FILE --expected-compatibility-sha256 SHA256] \\
        --inspection FILE --expected-inspection-sha256 SHA256 --output FILE
      verify-manifest --manifest FILE
      validate-snapshot --release NORMALIZED_JSON --snapshot REMOTE_SNAPSHOT_JSON
      build-manifest --release NORMALIZED_JSON --locales-config FILE \\
        --screenshots-root DIR --capture-metadata FILE --remote-snapshot FILE \\
        --output FILE --review-html FILE
      build-metadata-only-manifest --release NORMALIZED_JSON --locales-config FILE \\
        --remote-snapshot FILE --expected-source-version V \\
        --output FILE --review-html FILE
      verify-metadata-only-manifest --manifest FILE --locales-config FILE \\
        --expected-source-version V
      publish --manifest FILE --confirm-version V --journal FILE \\
        [--confirm-manifest-digest SHA256] [--dry-run true]
      retry-duo-image --manifest FILE --confirm-version V --confirm-manifest-digest SHA256 \\
        --journal FILE --locale LOCALE --position N --original-image-id ID \\
        --source-sha256 SHA256 --output NEW_FILE [--dry-run true]
      publish-metadata-only --manifest FILE --locales-config FILE \\
        --expected-source-version V --confirm-version V \\
        --confirm-manifest-digest SHA256 --journal FILE
      build-delta-plan --release NORMALIZED_JSON --locales-config FILE --snapshot FILE \\
        --screenshots-root DIR [--duo-inspection FILE] --output FILE
      publish-delta --plan FILE --confirm-version V --confirm-plan-sha256 SHA256 \\
        --journal FILE [--locales A,B] [--dry-run true]
      verify-delta --plan FILE [--locales A,B]

    snapshot, both inspect-duo commands, the publish commands and verify-delta require
    ASC_KEY_ID, ASC_ISSUER_ID, and ASC_PRIVATE_KEY_PATH. build-duo-placement-plan and
    build-delta-plan are offline.
    """
}

private func fileURL(_ path: String) -> URL {
    URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        .standardizedFileURL
}

do {
    let raw = Array(CommandLine.arguments.dropFirst())
    if raw.isEmpty || raw == ["--help"] || raw == ["help"] {
        print(Arguments.help)
        exit(EXIT_SUCCESS)
    }
    let arguments = try Arguments(raw)
    switch arguments.command {
    case "init":
        let values = try arguments.require("--version", "--output", "--locales-config")
        let releaseURL = try ReleasePackageInitializer.create(
            version: values[0],
            output: fileURL(values[1]),
            configurationURL: fileURL(values[2])
        )
        print("Created release package: \(releaseURL.path)")

    case "review-mac-screenshots":
        let values = try arguments.require("--locales-config", "--screenshots-root", "--output", optional: ["--locale"])
        let count = try MacScreenshotReview.prepare(
            configurationURL: fileURL(values[0]), screenshotsRoot: fileURL(values[1]),
            locale: arguments.options["--locale"], output: fileURL(values[2])
        )
        print("Reviewed \(count) Mac screenshots offline in \(values[2])")

    case "validate-release":
        let values = try arguments.require("--release", "--locales-config", "--output")
        let release = try ReleaseValidator.normalize(
            releaseURL: fileURL(values[0]),
            configurationURL: fileURL(values[1])
        )
        try FileIO.writeJSON(release, to: fileURL(values[2]))
        print("Validated release \(release.version) for \(release.localizations.count) locales")

    case "snapshot":
        let values = try arguments.require("--release", "--output")
        let release = try ManifestBuilder.decode(NormalizedRelease.self, at: fileURL(values[0]))
        let credentials = try ASCCredentials.fromEnvironment()
        let snapshot = try SnapshotService(client: ASCAPIClient(credentials: credentials)).capture(release: release)
        try FileIO.writeJSON(snapshot, to: fileURL(values[1]))
        let target = snapshot.targetVersion == nil ? "missing (will be created on publish)" : "existing"
        print("Captured App Store Connect snapshot for \(release.version): \(target)")

    case "inspect-duo-placement":
        let values = try arguments.require("--bundle-id", "--version", "--output")
        let output = fileURL(values[2])
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw ReleaseToolError.validation("Inspection output already exists")
        }
        let credentials: ASCCredentials
        do { credentials = try ASCCredentials.fromEnvironment() }
        catch { throw ReleaseToolError.validation("Configured ASC credentials are unavailable; no request was made") }
        let client = ASCAPIClient(credentials: credentials, maxRetries: 0)
        let result = try DuoAssetLibraryInspector(client: client).capture(bundleId: values[0], version: values[1])
        try FileIO.writeJSONValue(result, to: output)
        print("Saved GET-only Duo placement discovery; upload acceptance and publication are not claimed")

    case "validate-snapshot":
        let values = try arguments.require("--release", "--snapshot")
        let release = try ManifestBuilder.decode(NormalizedRelease.self, at: fileURL(values[0]))
        let snapshot = try ManifestBuilder.decode(RemoteSnapshot.self, at: fileURL(values[1]))
        try SnapshotPreflight.validate(release: release, snapshot: snapshot)
        print("Validated App Store Connect metadata preflight for \(release.version)")

    case "inspect-duo-compatibility":
        let values = try arguments.require("--snapshot", "--inspection", "--expected-snapshot-sha256",
            "--expected-inspection-sha256", "--output")
        let output = fileURL(values[4])
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw ReleaseToolError.validation("Compatibility evidence output already exists")
        }
        let snapshotBytes = try Data(contentsOf: fileURL(values[0]))
        let inspectionBytes = try Data(contentsOf: fileURL(values[1]))
        guard FileIO.sha256(snapshotBytes) == values[2], FileIO.sha256(inspectionBytes) == values[3] else {
            throw ReleaseToolError.validation("Compatibility input SHA pins differ")
        }
        let snapshot = try JSONDecoder().decode(RemoteSnapshot.self, from: snapshotBytes)
        guard try SnapshotService.fingerprint(snapshot: snapshot) == snapshot.fingerprint else {
            throw ReleaseToolError.validation("Compatibility snapshot fingerprint differs")
        }
        let inspection = try JSONDecoder().decode(JSONValue.self, from: inspectionBytes)
        let client = ASCAPIClient(credentials: try ASCCredentials.fromEnvironment(), maxRetries: 0)
        let proof = try DuoCompatibilityInspector.capture(snapshot: snapshot, snapshotSHA256: values[2],
            inspection: inspection, inspectionSHA256: values[3], service: ASCDuoPublishingService(client: client),
            progress: { done, total in
                FileHandle.standardOutput.write(Data("GET-only Duo content proof: \(done)/\(total) locales\n".utf8))
            })
        try FileIO.writeJSONValue(proof, to: output)
        print("Saved read-only baseline content proof; write propagation remains unproven")

    case "build-duo-placement-plan":
        let values = try arguments.require("--inspection", "--selected-import", "--expected-inspection-sha256", "--expected-import-sha256", "--expected-selection-sha256", "--output")
        let output = fileURL(values[5])
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw ReleaseToolError.validation("Offline plan output already exists")
        }
        let plan = try DuoAssetLibraryPlanBuilder.build(inspectionURL: fileURL(values[0]), expectedInspectionSHA256: values[2], importURL: fileURL(values[1]),
            expectedImportSHA256: values[3], expectedSelectionSHA256: values[4])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(plan).write(to: output, options: .withoutOverwriting)
        print("Saved offline Duo request plan; no requests, uploads or qualification changes were performed")

    case "build-selected-handoff":
        let v = try arguments.require("--release", "--snapshot", "--selected-import", "--expected-import-sha256",
            "--expected-selection-sha256", "--evidence-acceptance", "--expected-acceptance-sha256",
            "--inspection", "--expected-inspection-sha256", "--integrity-report", "--expected-integrity-sha256", "--output",
            optional: ["--compatibility-proof", "--expected-compatibility-sha256"])
        let output = fileURL(v[11])
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw ReleaseToolError.validation("Selected handoff output already exists")
        }
        let release = try ManifestBuilder.decode(NormalizedRelease.self, at: fileURL(v[0]))
        let snapshot = try ManifestBuilder.decode(RemoteSnapshot.self, at: fileURL(v[1]))
        try SnapshotPreflight.validate(release: release, snapshot: snapshot)
        let compatibility: HandoffFileBinding?
        if let path = arguments.options["--compatibility-proof"], let sha = arguments.options["--expected-compatibility-sha256"] {
            compatibility = HandoffFileBinding(path: fileURL(path).path, sha256: sha)
        } else {
            guard arguments.options["--compatibility-proof"] == nil && arguments.options["--expected-compatibility-sha256"] == nil else {
                throw ReleaseToolError.usage("Compatibility proof path and SHA must be supplied together")
            }
            compatibility = nil
        }
        let handoff = try SelectedReleaseHandoff.build(
            importFile: HandoffFileBinding(path: fileURL(v[2]).path, sha256: v[3]), selectionSHA256: v[4],
            acceptance: HandoffFileBinding(path: fileURL(v[5]).path, sha256: v[6]),
            integrityVerification: HandoffFileBinding(path: fileURL(v[9]).path, sha256: v[10]),
            inspection: HandoffFileBinding(path: fileURL(v[7]).path, sha256: v[8]), compatibility: compatibility,
            release: release, snapshot: snapshot)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(handoff).write(to: output, options: .withoutOverwriting)
        print("Saved admitted selected handoff with actual target IDs; publishing remains separately authorized")

    case "verify-manifest":
        let v = try arguments.require("--manifest")
        let manifest = try ManifestBuilder.decode(PublishManifest.self, at: fileURL(v[0]))
        try ManifestBuilder.verify(manifest)
        print("Verified handoff \(manifest.manifestDigest) offline; no credentials, journal or network used")

    case "build-manifest":
        let values = try arguments.require(
            "--release", "--locales-config", "--screenshots-root", "--capture-metadata",
            "--remote-snapshot", "--output", "--review-html"
        )
        let manifest = try ManifestBuilder.build(
            releaseURL: fileURL(values[0]),
            configurationURL: fileURL(values[1]),
            screenshotsRoot: fileURL(values[2]),
            captureMetadataURL: fileURL(values[3]),
            remoteSnapshotURL: fileURL(values[4]),
            outputURL: fileURL(values[5]),
            reviewHTMLURL: fileURL(values[6])
        )
        let count = manifest.localizations.flatMap(\.screenshotSets).flatMap(\.screenshots).count
        print("Built reviewed manifest \(manifest.manifestDigest) with \(count) screenshots")

    case "build-metadata-only-manifest":
        let values = try arguments.require(
            "--release", "--locales-config", "--remote-snapshot",
            "--expected-source-version", "--output", "--review-html"
        )
        let manifest = try MetadataOnlyManifestBuilder.build(
            releaseURL: fileURL(values[0]),
            configurationURL: fileURL(values[1]),
            remoteSnapshotURL: fileURL(values[2]),
            expectedSourceVersion: values[3],
            outputURL: fileURL(values[4]),
            reviewHTMLURL: fileURL(values[5])
        )
        print(
            "Built reviewed metadata-only manifest \(manifest.manifestDigest) "
                + "for \(manifest.localizations.count) locales and zero screenshots"
        )

    case "verify-metadata-only-manifest":
        let values = try arguments.require(
            "--manifest", "--locales-config", "--expected-source-version"
        )
        let manifest = try ManifestBuilder.decode(PublishManifest.self, at: fileURL(values[0]))
        let configuration = try LocaleConfiguration.load(from: fileURL(values[1]))
        try MetadataOnlyManifestBuilder.verify(
            manifest,
            configuration: configuration,
            expectedSourceVersion: values[2]
        )
        print("Verified metadata-only manifest \(manifest.manifestDigest)")

    case "retry-duo-image":
        let values = try arguments.require("--manifest", "--confirm-version", "--confirm-manifest-digest",
            "--journal", "--locale", "--position", "--original-image-id", "--source-sha256", "--output",
            optional: ["--dry-run"])
        let manifest = try ManifestBuilder.decode(PublishManifest.self, at: fileURL(values[0]))
        let selected = try ManifestBuilder.verifyWithHandoff(manifest)
        guard values[1] == manifest.release.version, values[2] == manifest.manifestDigest,
              let position = Int(values[5]), (1...10).contains(position),
              let selected,
              selected.sets.contains(where: { $0.locale == values[4] && $0.images.contains(where: {
                  $0.position == position && $0.sha256 == values[7]
              }) }), FileManager.default.fileExists(atPath: fileURL(values[3]).path),
              !FileManager.default.fileExists(atPath: fileURL(values[8]).path) else {
            throw ReleaseToolError.validation("Retry scope, existing journal or new output differs from confirmation")
        }
        let set = selected.sets.first { $0.locale == values[4] }!
        let localeJournalURL = fileURL(values[3]).deletingLastPathComponent().appendingPathComponent("duo-\(values[4])-journal.json")
        _ = try DuoJournalEvidence.desiredImageID(set: set, journalURL: localeJournalURL, position: position)
        let local = try ManifestBuilder.decode(JSONValue.self, at: localeJournalURL)
        guard local["phase"] == .string("preparing"), local["epoch"]?.intValue == 0,
              local["entries"]?.arrayValue?.last(where: { $0["key"] == .string("desired:\(position):reserve") })?["resourceID"] == .string(values[6]) else {
            throw ReleaseToolError.validation("Retry original identity or preparing journal differs from confirmation")
        }
        if let dryRun = arguments.options["--dry-run"] {
            guard dryRun == "true" else { throw ReleaseToolError.usage("--dry-run accepts only true") }
            print("Verified single-image retry inputs offline; no journal changes or network")
            exit(EXIT_SUCCESS)
        }
        let credentials = try ASCCredentials.fromEnvironment()
        let client = ASCAPIClient(credentials: credentials)
        let metricsURL = client.metrics.reportURL(beside: fileURL(values[3]))
        print("Request-count evidence: \(metricsURL.path)")
        let result = try client.metrics.recording(to: metricsURL) {
            try client.withPhase(.singleImageRetry) {
                let publisher = try Publisher(client: client, journalURL: fileURL(values[3]), manifest: manifest)
                let result = try publisher.retryDuoImage(manifest: manifest, confirmedVersion: values[1],
                    confirmedManifestDigest: values[2], locale: values[4], position: position,
                    originalImageID: values[6], sourceSHA256: values[7])
                try FileIO.writeJSON(result, to: fileURL(values[8]))
                return result
            }
        }
        print("Single-image retry result: \(result.state), image \(result.imageID); full publication is not claimed")

    case "publish":
        let values = try arguments.require("--manifest", "--confirm-version", "--journal",
            optional: ["--confirm-manifest-digest", "--dry-run"])
        let manifest = try ManifestBuilder.decode(PublishManifest.self, at: fileURL(values[0]))
        try ManifestBuilder.verify(manifest)
        guard values[1] == manifest.release.version else { throw ReleaseToolError.validation("Version confirmation differs from manifest") }
        if let digest = arguments.options["--confirm-manifest-digest"], digest != manifest.manifestDigest {
            throw ReleaseToolError.validation("Manifest digest confirmation differs from reviewed contents")
        }
        if manifest.captureMetadata["mode"] == .string(SelectedReleaseHandoff.mode) {
            guard arguments.options["--confirm-manifest-digest"] == manifest.manifestDigest else {
                throw ReleaseToolError.validation("Selected release requires its reviewed aggregate manifest digest")
            }
        }
        if let dryRun = arguments.options["--dry-run"] {
            guard dryRun == "true" else { throw ReleaseToolError.usage("--dry-run accepts only true") }
            print("Dry run verified \(manifest.manifestDigest); no credentials, journal, requests or mutations")
            exit(EXIT_SUCCESS)
        }
        let credentials = try ASCCredentials.fromEnvironment()
        let client = ASCAPIClient(credentials: credentials)
        let metricsURL = client.metrics.reportURL(beside: fileURL(values[2]))
        print("Request-count evidence: \(metricsURL.path)")
        try client.metrics.recording(to: metricsURL) {
            try client.withPhase(.publication) {
                let publisher = try Publisher(client: client, journalURL: fileURL(values[2]), manifest: manifest)
                try publisher.publish(manifest: manifest, confirmedVersion: values[1],
                    confirmedManifestDigest: arguments.options["--confirm-manifest-digest"])
            }
        }
        print("Published and verified App Store metadata for version \(manifest.release.version)")

    case "publish-metadata-only":
        let values = try arguments.require(
            "--manifest", "--locales-config", "--expected-source-version",
            "--confirm-version", "--confirm-manifest-digest", "--journal"
        )
        let manifest = try ManifestBuilder.decode(PublishManifest.self, at: fileURL(values[0]))
        let configuration = try LocaleConfiguration.load(from: fileURL(values[1]))
        try MetadataOnlyManifestBuilder.verify(
            manifest,
            configuration: configuration,
            expectedSourceVersion: values[2]
        )
        let credentials = try ASCCredentials.fromEnvironment()
        let publisher = MetadataOnlyPublisher(
            client: ASCAPIClient(credentials: credentials),
            journalURL: fileURL(values[5]),
            configuration: configuration,
            expectedSourceVersion: values[2]
        )
        try publisher.publish(
            manifest: manifest,
            confirmedVersion: values[3],
            confirmedManifestDigest: values[4]
        )
        print(
            "Published and verified exactly \(manifest.localizations.count) What's New fields "
                + "for \(manifest.release.version); screenshots and App Info were unchanged"
        )

    case "build-delta-plan":
        let values = try arguments.require("--release", "--locales-config", "--snapshot", "--screenshots-root", "--output",
            optional: ["--duo-inspection"])
        let output = fileURL(values[4])
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw ReleaseToolError.validation("Delta plan output already exists")
        }
        let release = try ManifestBuilder.decode(NormalizedRelease.self, at: fileURL(values[0]))
        let snapshot = try ManifestBuilder.decode(RemoteSnapshot.self, at: fileURL(values[2]))
        guard try SnapshotService.fingerprint(snapshot: snapshot) == snapshot.fingerprint else {
            throw ReleaseToolError.validation("Snapshot fingerprint differs from its contents")
        }
        let inspection = try arguments.options["--duo-inspection"].map {
            try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: fileURL($0)))
        }
        let plan = try DeltaPlanBuilder.build(release: release, configuration: LocaleConfiguration.load(from: fileURL(values[1])),
            snapshot: snapshot, duoInspection: inspection, screenshotsRoot: fileURL(values[3]))
        try FileIO.writeJSON(plan, to: output)
        print(plan.summary())
        print("Plan SHA-256: \(FileIO.sha256(try Data(contentsOf: output)))")

    case "publish-delta", "verify-delta":
        let publishing = arguments.command == "publish-delta"
        let values = publishing
            ? try arguments.require("--plan", "--confirm-version", "--confirm-plan-sha256", "--journal",
                                    optional: ["--locales", "--dry-run"])
            : try arguments.require("--plan", optional: ["--locales"])
        let planURL = fileURL(values[0])
        let bytes = try Data(contentsOf: planURL)
        let plan = try JSONDecoder().decode(DeltaPlan.self, from: bytes)
        guard plan.mode == DeltaPlan.mode, plan.schemaVersion == 1 else { throw ReleaseToolError.validation("Not a delta plan") }
        let locales = arguments.options["--locales"].map { Set($0.split(separator: ",").map(String.init)) }
        if publishing {
            guard values[1] == plan.version else { throw ReleaseToolError.validation("Version confirmation differs from the plan") }
            guard values[2] == FileIO.sha256(bytes) else { throw ReleaseToolError.validation("Plan SHA-256 confirmation differs from the reviewed plan") }
            if let dryRun = arguments.options["--dry-run"] {
                guard dryRun == "true" else { throw ReleaseToolError.usage("--dry-run accepts only true") }
                print(plan.summary())
                print("Dry run verified the plan; no credentials, journal, requests or mutations")
                exit(EXIT_SUCCESS)
            }
        }
        let client = ASCAPIClient(credentials: try ASCCredentials.fromEnvironment())
        let journalURL = publishing ? fileURL(values[3]) : planURL.appendingPathExtension("verify")
        let metricsURL = client.metrics.reportURL(beside: journalURL)
        print("Request-count evidence: \(metricsURL.path)")
        try client.metrics.recording(to: metricsURL) {
            let publisher = DeltaPublisher(plan: plan, client: client,
                journal: try DeltaJournal(url: publishing ? journalURL : FileManager.default.temporaryDirectory
                    .appendingPathComponent("verify-delta-\(UUID().uuidString).jsonl")))
            if publishing {
                try client.withPhase(.publication) { try publisher.publish(confirmedVersion: values[1], locales: locales) }
            }
            let problems = try publisher.verify(locales: locales)
            guard problems.isEmpty else {
                throw ReleaseToolError.api("Verification found \(problems.count) mismatches:\n" + problems.joined(separator: "\n"))
            }
        }
        print(publishing ? "Published and verified version \(plan.version)" : "Verified version \(plan.version) against the plan")

    default:
        throw ReleaseToolError.usage("Unknown command \(arguments.command)\n\n\(Arguments.help)")
    }
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
