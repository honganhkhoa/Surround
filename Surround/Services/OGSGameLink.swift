//
//  OGSGameLink.swift
//  Surround
//

import Foundation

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
}

/// A provider may deliver a drop asynchronously. Never replace the
/// selection a person made after dropping, or send a late answer to a
/// different account. A new drop supersedes any still loading.
struct GameLinkDrop {
    struct Destination: Equatable {
        let window: UUID
        let accountID: Int?
        let root: RootView
        let path: [StackRoute]
        let gameID: Int?
        let pendingOpen: UUID?
    }

    private var inFlight: (UUID, Destination)?

    mutating func begin(in destination: Destination) -> UUID {
        let id = UUID()
        inFlight = (id, destination)
        return id
    }

    mutating func finish(_ id: UUID, in destination: Destination) -> Bool {
        guard let (ticket, original) = inFlight, id == ticket else { return false }
        inFlight = nil
        return destination == original
    }

    mutating func cancel() { inFlight = nil }
}
