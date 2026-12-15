import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ASCReleaseCore

final class DeltaReleaseTests: XCTestCase {
    func testPlanSkipsSlotsAppleAlreadyHoldsAndRemovesExtras() throws {
        try withFixture { fixture in
            let plan = try fixture.plan()
            XCTAssertEqual(plan.slots.map(\.unchanged), [true, false])
            XCTAssertEqual(plan.slots[1].remoteID, "old-2")
            XCTAssertEqual(plan.removals.map(\.remoteID), ["old-3"])
            XCTAssertEqual(plan.notes.map(\.changed), [true])
        }
    }

    func testPlanRefusesAFamilySizeTheConfigurationDoesNotAccept() throws {
        try withFixture { fixture in
            try png(width: 5, height: 8, fill: 9).write(to: fixture.family.appendingPathComponent("02-b.png"))
            XCTAssertThrowsError(try fixture.plan())
        }
    }

    func testPublishSendsOnlyChangedWorkAndResumesWithoutWrites() throws {
        try withFixture { fixture in
            let plan = try fixture.plan()
            let server = FakeServer(set: [("old-1", fixture.md5s[0], "01-a.png"), ("old-2", "stale", "02-b.png"), ("old-3", "stale", "03-c.png")])
            let journal = try DeltaJournal(url: fixture.root.appendingPathComponent("journal.jsonl"))
            let publisher = DeltaPublisher(plan: plan, client: client(server), journal: journal, sleeper: { _ in }, log: { _ in })
            try publisher.publish(confirmedVersion: "9.9.1")

            XCTAssertEqual(server.set.map(\.checksum), [fixture.md5s[0], fixture.md5s[1]])
            XCTAssertEqual(server.whatsNew, "new notes")
            let writes = server.log.filter { !$0.hasPrefix("GET") && !$0.hasPrefix("PUT https://upload") }
            XCTAssertEqual(writes, [
                "DELETE /v1/appScreenshots/old-2", "DELETE /v1/appScreenshots/old-3",
                "POST /v1/appScreenshots", "PATCH /v1/appScreenshots/new-1",
                "PATCH /v1/appStoreVersionLocalizations/loc-1",
            ], "The unchanged slot is never touched, and order already matches")
            XCTAssertEqual(try publisher.verify(), [])

            // A rerun of a finished publication sends no writes at all.
            server.log.removeAll()
            let again = DeltaPublisher(plan: plan, client: client(server), journal: try DeltaJournal(url: journal.url),
                                       sleeper: { _ in }, log: { _ in })
            try again.publish(confirmedVersion: "9.9.1")
            XCTAssertTrue(server.log.allSatisfy { $0.hasPrefix("GET") }, "\(server.log)")
        }
    }

    func testAnUnknownOutcomeStopsInsteadOfBeingSentAgain() throws {
        try withFixture { fixture in
            let plan = try fixture.plan()
            let server = FakeServer(set: [("old-1", fixture.md5s[0], "01-a.png"), ("old-2", "stale", "02-b.png"), ("old-3", "stale", "03-c.png")])
            let journal = try DeltaJournal(url: fixture.root.appendingPathComponent("journal.jsonl"))
            try journal.append("legacy:delete:old-2", "intent")
            let publisher = DeltaPublisher(plan: plan, client: client(server), journal: journal, sleeper: { _ in }, log: { _ in })
            XCTAssertThrowsError(try publisher.publish(confirmedVersion: "9.9.1"))
            XCTAssertFalse(server.log.contains { $0.hasPrefix("DELETE") })
        }
    }

    func testAPublishRefusesAVersionOtherThanThePlans() throws {
        try withFixture { fixture in
            let server = FakeServer(set: [])
            let publisher = DeltaPublisher(plan: try fixture.plan(), client: client(server),
                journal: try DeltaJournal(url: fixture.root.appendingPathComponent("journal.jsonl")), sleeper: { _ in }, log: { _ in })
            XCTAssertThrowsError(try publisher.publish(confirmedVersion: "9.9"))
            XCTAssertTrue(server.log.isEmpty)
        }
    }

    // MARK: Fixture

    private struct Fixture {
        let root: URL
        let family: URL
        let md5s: [String]

        func plan() throws -> DeltaPlan {
            let release = NormalizedRelease(version: "9.9.1", bundleId: "com.example.app", platform: "IOS",
                sourceReleasePath: "/unused", sourceDigest: "unused",
                localizations: [NormalizedLocaleRelease(appStoreLocale: "en-US", screenshotConfiguration: "en-US",
                    whatsNew: "new notes", versionMetadata: [:], appMetadata: [:], sourceFiles: [:])], versionMetadata: [:])
            let configuration = LocaleConfiguration(bundleId: "com.example.app", localizations: [LocaleMapping(appStoreLocale: "en-US", screenshotConfiguration: "en-US")],
                screenshotFamilies: [ScreenshotFamily(name: "phone", directory: "phone", displayType: "APP_IPHONE_67",
                                                      expectedCount: 3, pixelWidth: 4, pixelHeight: 8)])
            let screenshots = [("old-1", md5s[0], "01-a.png"), ("old-2", "stale", "02-b.png"), ("old-3", "stale", "03-c.png")].map {
                RemoteScreenshot(id: $0.0, fileName: $0.2, checksum: $0.1, attributes: [:])
            }
            let target = RemoteVersion(id: "version-1", versionString: "9.9.1", state: "PREPARE_FOR_SUBMISSION", attributes: [:],
                localizations: [RemoteLocalization(id: "loc-1", locale: "en-US", attributes: ["whatsNew": .string("old notes")],
                    screenshotSets: [RemoteScreenshotSet(id: "set-1", displayType: "APP_IPHONE_67", screenshots: screenshots)])])
            let snapshot = RemoteSnapshot(capturedAt: "now", fingerprint: "f", appId: "app-1", bundleId: "com.example.app",
                platform: "IOS", requestedVersion: "9.9.1", targetVersion: target, sourceVersion: nil, appInfo: nil)
            return try DeltaPlanBuilder.build(release: release, configuration: configuration, snapshot: snapshot,
                                              duoInspection: nil, screenshotsRoot: root.appendingPathComponent("shots"))
        }
    }

    private func withFixture(_ body: (Fixture) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DeltaReleaseTests-\(UUID().uuidString)")
        let family = root.appendingPathComponent("shots/en-US/phone")
        try FileManager.default.createDirectory(at: family, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var md5s: [String] = []
        for (name, fill) in [("01-a.png", UInt8(1)), ("02-b.png", UInt8(2))] {
            let data = try png(width: 4, height: 8, fill: fill)
            try data.write(to: family.appendingPathComponent(name))
            md5s.append(Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }
        try body(Fixture(root: root, family: family, md5s: md5s))
    }

    private func png(width: Int, height: Int, fill: UInt8) throws -> Data {
        let bytes = [UInt8](repeating: fill, count: width * height * 4)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw ReleaseToolError.file("Could not create test image")
        }
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ReleaseToolError.file("Could not encode test PNG") }
        return output as Data
    }

    private func client(_ transport: HTTPTransport) -> ASCAPIClient {
        ASCAPIClient(credentials: ASCCredentials(keyId: "unit", issuerId: "unit", privateKeyPEM: P256.Signing.PrivateKey().pemRepresentation),
                     transport: transport, maxRetries: 0)
    }
}

/// An in-memory App Store Connect with one screenshot set and one localization.
private final class FakeServer: HTTPTransport, @unchecked Sendable {
    struct Shot { let id: String; var checksum: String; let fileName: String; var state: String }
    var set: [Shot]
    var whatsNew = "old notes"
    var log: [String] = []
    private var next = 0

    init(set: [(String, String, String)]) {
        self.set = set.map { Shot(id: $0.0, checksum: $0.1, fileName: $0.2, state: "COMPLETE") }
    }

    private func json(_ value: Any, _ status: Int = 200) throws -> TransportResponse {
        TransportResponse(data: try JSONSerialization.data(withJSONObject: value), statusCode: status)
    }

    func send(_ request: URLRequest) throws -> TransportResponse {
        let method = request.httpMethod ?? "GET"
        let url = request.url!
        let path = url.host == "upload.example" ? url.absoluteString : url.path
        log.append("\(method) \(path)")
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let data = body?["data"] as? [String: Any]
        let attributes = data?["attributes"] as? [String: Any]
        switch (method, path) {
        case ("GET", "/v1/appStoreVersions/version-1"):
            return try json(["data": ["id": "version-1", "type": "appStoreVersions",
                "attributes": ["versionString": "9.9.1", "appVersionState": "PREPARE_FOR_SUBMISSION"]]])
        case ("GET", "/v1/appScreenshotSets/set-1/appScreenshots"):
            return try json(["data": set.map { ["id": $0.id, "type": "appScreenshots", "attributes": [
                "fileName": $0.fileName, "sourceFileChecksum": $0.checksum, "assetDeliveryState": ["state": $0.state]]] }, "links": [:]])
        case ("POST", "/v1/appScreenshots"):
            next += 1
            let id = "new-\(next)"
            set.append(Shot(id: id, checksum: "", fileName: attributes?["fileName"] as! String, state: "AWAITING_UPLOAD"))
            return try json(["data": ["id": id, "type": "appScreenshots", "attributes": ["uploadOperations": [
                ["method": "PUT", "url": "https://upload.example/\(id)", "offset": 0,
                 "length": attributes?["fileSize"] as! Int, "requestHeaders": []]]]]], 201)
        case ("PUT", _) where path.hasPrefix("https://upload.example/"):
            return TransportResponse(data: Data(), statusCode: 200)
        case ("GET", "/v1/appStoreVersionLocalizations/loc-1"):
            return try json(["data": ["id": "loc-1", "type": "appStoreVersionLocalizations", "attributes": ["whatsNew": whatsNew]]])
        case ("PATCH", "/v1/appStoreVersionLocalizations/loc-1"):
            whatsNew = attributes?["whatsNew"] as! String
            return try json(["data": ["id": "loc-1", "type": "appStoreVersionLocalizations"]])
        case ("PATCH", "/v1/appScreenshotSets/set-1/relationships/appScreenshots"):
            let order = (body?["data"] as! [[String: Any]]).map { $0["id"] as! String }
            set = order.map { id in set.first { $0.id == id }! }
            return TransportResponse(data: Data(), statusCode: 204)
        default:
            if method == "DELETE", path.hasPrefix("/v1/appScreenshots/") {
                set.removeAll { $0.id == url.lastPathComponent }
                return TransportResponse(data: Data(), statusCode: 204)
            }
            if method == "PATCH", path.hasPrefix("/v1/appScreenshots/"), let index = set.firstIndex(where: { $0.id == url.lastPathComponent }) {
                set[index].checksum = attributes?["sourceFileChecksum"] as! String
                set[index].state = "COMPLETE"
                return try json(["data": ["id": set[index].id, "type": "appScreenshots"]])
            }
            throw ReleaseToolError.api("Unexpected request \(method) \(path)")
        }
    }
}
