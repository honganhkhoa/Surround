//
//  OGSGameLink.swift
//  Surround
//

import Foundation
import UniformTypeIdentifiers

/// The same host and game path Surround produces for sharing. Do not
/// follow redirects, read local files, or forward a pasted URL to a
/// browser. Once validated, only its positive game number is routed.
struct OGSGameLink: Equatable {
    let gameID: Int

    init?(_ text: String, environment: OGSEnvironment = .current) {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = environment.rootURL.host,
              environment == .production || environment == .beta else { return nil }
        let origin = "https://\(host)"
        guard input.utf8.count <= origin.utf8.count + 26,
              input.prefix(origin.count).lowercased() == origin else { return nil }
        let path = input.dropFirst(origin.count)
        guard path.hasPrefix("/game/") else { return nil }
        let raw = path.dropFirst(6)
        let digits = raw.last == "/" ? raw.dropLast() : raw
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(digits), number > 0 else { return nil }
        gameID = number
    }

    func route(ownGame: Bool) -> AppRoute? {
        AppRoute(rootView: ownGame ? .home : .publicGames, ogsGameID: gameID)
    }

    static func pasteboardItem(for url: URL) -> [String: Any] {
        [UTType.url.identifier: url as NSURL, UTType.utf8PlainText.identifier: url.absoluteString]
    }
}

/// A provider may deliver a drop asynchronously. Never replace the
/// selection a person made after dropping, or send a late answer to a
/// different account. A new drop supersedes any still loading.
struct GameLinkDrop {
    /// Read one web address or plain string, never the contents of a file.
    /// A browser's URL takes precedence over the displayed link text.
    @MainActor
    struct Item {
        private let provider: NSItemProvider
        private let hasURL: Bool
        private let hasText: Bool

        init?(_ items: [NSItemProvider]) {
            guard items.count == 1, let item = items.first,
                  !item.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return nil }
            hasURL = item.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            hasText = item.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
                && item.canLoadObject(ofClass: String.self)
            guard hasURL || hasText else { return nil }
            provider = item
        }

        /// A provider can outlive the destination window. Terminating
        /// the consumer releases it even if the provider never calls back.
        private func read<Value: Sendable>(
            _ start: (@escaping @Sendable (Value?) -> Void) -> Progress
        ) async -> Value? {
            guard !Task.isCancelled else { return nil }
            let values = AsyncStream<Value> { stream in
                let progress = start { value in
                    if let value { stream.yield(value) }
                    stream.finish()
                }
                stream.onTermination = { reason in
                    if case .cancelled = reason { progress.cancel() }
                }
            }
            var iterator = values.makeAsyncIterator()
            let result = await iterator.next()
            return Task.isCancelled ? nil : result
        }

        func load() async -> OGSGameLink? {
            var address: String?
            if hasURL {
                let url: URL? = await read { receive in
                    provider.loadObject(ofClass: URL.self) { value, _ in receive(value) }
                }
                guard let url, !url.isFileURL else { return nil }
                if let link = OGSGameLink(url.absoluteString) { return link }
                address = url.absoluteString
            }
            guard hasText else { return nil }
            let text: String? = await read { receive in
                provider.loadObject(ofClass: String.self) { value, _ in receive(value) }
            }
            guard let text, let link = OGSGameLink(text) else { return nil }
            // NSString can synthesize a URL with a selected trailing newline
            // encoded as %0A. Only trim text that produced that very URL.
            if let address, URL(string: text)?.absoluteString != address { return nil }
            return link
        }
    }

    struct Destination: Equatable {
        let window: UUID
        let accountID: Int?
        let root: RootView
        let path: [StackRoute]
        let gameID: Int?
        let pendingOpen: UUID?
    }

    struct Request: Identifiable {
        let id = UUID()
        let item: Item
        let destination: Destination
    }

    private(set) var pending: Request?

    @discardableResult
    mutating func begin(_ item: Item, in destination: Destination) -> UUID {
        let request = Request(item: item, destination: destination)
        pending = request
        return request.id
    }

    mutating func finish(_ id: UUID, in destination: Destination) -> Bool {
        guard let request = pending, id == request.id else { return false }
        pending = nil
        return destination == request.destination
    }

    mutating func cancel() { pending = nil }
}
