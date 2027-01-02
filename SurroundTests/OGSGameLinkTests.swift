import CoreTransferable
import UniformTypeIdentifiers
import XCTest

final class OGSGameLinkTests: XCTestCase {
    func testOnlyTheCurrentServiceCanReceiveItsOwnGameURLs() throws {
        for environment in [OGSEnvironment.production, .beta] {
            let origin = environment.rootURL.absoluteString
            let other = environment == .production ? OGSEnvironment.beta : OGSEnvironment.production
            for text in ["\(origin)/game/42", "  \(origin.uppercased())/game/42/\n", "\(origin)/game/00042"] {
                let link = try XCTUnwrap(OGSGameLink(text, environment: environment))
                XCTAssertEqual(link.gameID, 42)
                XCTAssertEqual(link.route(ownGame: true), AppRoute(rootView: .home, ogsGameID: 42))
                XCTAssertEqual(link.route(ownGame: false), AppRoute(rootView: .publicGames, ogsGameID: 42))
                XCTAssertNil(OGSGameLink(text, environment: other))
            }
        }
    }

    @MainActor
    func testLinksDoNotReplaceGamesDraftsOrOutstandingOpens() throws {
        let main = NavigationService()
        let own = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 48))
        let other = try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 49))
        XCTAssertEqual(main.placement(forGameLink: own), .inTab)
        main.showHomeGame(NavigationProbe.game(48))
        XCTAssertEqual(main.placement(forGameLink: own), .current)
        XCTAssertEqual(main.placement(forGameLink: other), .separate)
        main.select(.publicGames)
        XCTAssertEqual(main.placement(forGameLink: own), .separate)
        XCTAssertEqual(main.placement(forGameLink: other), .inTab)
        main.requestGameOpen(other)
        XCTAssertEqual(main.gameLoading(in: .publicGames), 49)
        XCTAssertEqual(main.placement(forGameLink: other), .current)
        XCTAssertEqual(main.placement(forGameLink: own), .separate)
        let game = NavigationService(gameWindow: .game(48))
        XCTAssertEqual(game.placement(forGameLink: own), .current)
        XCTAssertEqual(game.placement(forGameLink: other), .separate)
        let demo = NavigationService(gameWindow: .demo(UUID()))
        XCTAssertEqual(demo.placement(forGameLink: own), .separate)
    }

    @MainActor
    func testPickingAGameFromAnotherWindowPreservesThePendingBoardAndNewGameForm() throws {
        let windows = AppWindowCoordinator(focus: .init()) { _ in XCTFail("No new main needed") }
        let main = NavigationService()
        let same = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 52))
        let other = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 53))
        var activations = 0, requests: [GameWindowID] = []
        func pick(_ route: AppRoute) {
            windows.openLocalGame(route, in: main, activate: { activations += 1 }) { requests.append($0) }
        }

        main.home.showingNewGameView = true
        pick(other)
        XCTAssertTrue(main.home.showingNewGameView)
        XCTAssertFalse(main.isLoadingTabGame)
        XCTAssertEqual(requests, [.game(53)])
        main.home.showingNewGameView = false
        main.showHomeGame(NavigationProbe.game(52))
        let home = main.stack(for: .home)
        let ticket = try XCTUnwrap(home.pages[.homeGame]?.ticket)
        home.reportGameEdit(.init(ticket: ticket, kind: .stone), owner: UUID())
        main.select(.publicGames)
        pick(other)
        XCTAssertEqual(main.rootView, .publicGames)
        XCTAssertEqual(requests, [.game(53), .game(53)])
        XCTAssertEqual(activations, 0)

        pick(same)
        XCTAssertEqual(main.rootView, .home)
        XCTAssertEqual(activations, 1)
        XCTAssertEqual(home.pages[.homeGame]?.ticket, ticket)
        XCTAssertFalse(main.isLoadingTabGame)
        XCTAssertTrue(home.hasStagedStone)
    }

    @MainActor
    func testALocalPickReusesADedicatedWindowOrOpensInAnIdleMain() throws {
        let windows = AppWindowCoordinator(focus: .init()) { _ in XCTFail("Main is open") }
        let main = NavigationService()
        let game = NavigationService(gameWindow: .game(54))
        var raised: [String] = []
        windows.connect(game, owner: UUID()) { raised.append("game") }
        for id in [54, 55] {
            let route = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: id))
            windows.openLocalGame(route, in: main, activate: { raised.append("main") }) {
                XCTFail("Unexpected separate window for \($0)")
            }
        }
        XCTAssertEqual(raised, ["game", "main"])
        XCTAssertEqual(main.gameLoading(in: .home), 55)
        XCTAssertFalse(game.isLoadingTabGame)
        XCTAssertNil(windows.waiting)
    }

    @MainActor
    func testALocalPickOnlyCompletesWithTheMatchingBoard() throws {
        let windows = AppWindowCoordinator(focus: .init()) { _ in XCTFail("Main is open") }
        let route = try XCTUnwrap(AppRoute(rootView: .home, ogsGameID: 56))
        let main = NavigationService()
        main.select(.publicGames)
        let loaded = NavigationProbe.game(56)
        windows.openLocalGame(route, in: main, loaded: loaded) { _ in XCTFail("Idle main") }
        XCTAssertEqual(main.rootView, .home)
        XCTAssertTrue(main.stack(for: .home).pages[.homeGame]?.game === loaded)
        XCTAssertFalse(main.isLoadingTabGame)

        let other = NavigationService()
        windows.openLocalGame(route, in: other, loaded: NavigationProbe.game(57)) { _ in XCTFail("Idle main") }
        XCTAssertEqual(other.stack(for: .home).path, [.homeGame])
        XCTAssertEqual(other.gameLoading(in: .home), 56)
    }

    @MainActor
    func testLocalLinkRetriesOnlyTheFailedPage() throws {
        let windows = AppWindowCoordinator(focus: .init())
        let main = NavigationService(), loads = ControlledGameLoads()
        main.gameLoader = loads.loader
        let route = try XCTUnwrap(AppRoute(rootView: .publicGames, ogsGameID: 57))
        let stack = main.stack(for: .publicGames)
        func open() {
            windows.openLocalGame(route, in: main) { _ in XCTFail("Stay on this page") }
        }

        open()
        open()
        XCTAssertEqual(loads.started, [57])
        loads.fail(57)
        XCTAssertNil(main.gameLoading(in: .publicGames))
        open()
        XCTAssertEqual(stack.path, [.publicGame])
        XCTAssertEqual(main.gameLoading(in: .publicGames), 57)
        XCTAssertEqual(loads.started, [57, 57])
        let board = NavigationProbe.game(57)
        loads.answer(57, with: board)
        open()
        XCTAssertTrue(main.publicGamesGame === board)
        XCTAssertEqual(loads.started, [57, 57])
    }

    func testPasteAndDropRejectAnythingExceptOneAbsoluteHTTPSGameLink() throws {
        let origin = OGSEnvironment.current.rootURL.absoluteString
        let host = try XCTUnwrap(OGSEnvironment.current.rootURL.host)
        let valid = "\(origin)/game/19"
        for text in [
            "", "19", "/game/19", "//\(host)/game/19", "http://\(host)/game/19",
            "https://user@\(host)/game/19", "https://\(host)@example.org/game/19",
            "https://\(host):443/game/19", "https://\(host).example.org/game/19",
            "\(origin)/game/-19", "\(origin)/game/+19", "\(origin)/game/0",
            "\(origin)/game/9223372036854775808", "\(origin)/game/１９",
            "\(origin)//game/19", "\(origin)/game/%31%39", "\(origin)/game/19//",
            "\(origin)/game/19/4", "\(origin)/game/19?foo=bar", "\(origin)/game/19#move=123",
            "\(origin)/game/19?","\(origin)/game/19#", "\(origin)/game/19%00", "\(origin)/player/19",
            "\(origin)/game/1\n9", "\(origin)\\game\\19", "file:///game/19", "file:///Users/test.webloc",
            "javascript:noop()", "\(valid)\n\(valid)", "Open \(valid)", "surround://home/19",
        ] {
            XCTAssertNil(OGSGameLink(text), text)
        }
    }

    @MainActor
    func testOnlyValidServerBoardsCanBeSharedAndADroppedLinkFocusesTheirWindow() throws {
        let board = NavigationProbe.game(12)
        XCTAssertNil(NavigationProbe.game(-1).ogsURL)
        XCTAssertNil(NavigationProbe.game(0).ogsURL)
        let url = try XCTUnwrap(board.ogsURL)
        XCTAssertEqual(OGSGameLink(url.absoluteString)?.gameID, 12)
        let hub = AppWindowCoordinator(focus: AppAnnouncerWindowRegistry())
        let main = NavigationService(), dedicated = NavigationService(gameWindow: .game(12))
        var focused = 0
        hub.connect(main, owner: UUID()) {}
        hub.connect(dedicated, owner: UUID()) { focused += 1 }
        XCTAssertTrue(hub.handle(url: url, from: main))
        XCTAssertEqual(focused, 1)
        XCTAssertFalse(main.isLoadingTabGame)
        let other = try XCTUnwrap(NavigationProbe.game(14).ogsURL)
        XCTAssertTrue(hub.handle(url: other, from: main, ownGames: [14: NavigationProbe.game(14)]))
        XCTAssertEqual(main.rootView, .home)
        XCTAssertEqual(main.gameLoading(in: .home), 14)
        XCTAssertTrue(hub.handle(url: other, from: main))
        XCTAssertEqual(main.rootView, .publicGames)
        let pending = main.stack(for: .publicGames).pages[.publicGame]?.ticket
        XCTAssertFalse(hub.handle(url: URL(fileURLWithPath: "/game/5"), from: main))
        XCTAssertEqual(main.stack(for: .publicGames).pages[.publicGame]?.ticket, pending)
    }

    @MainActor
    func testCopyAndDragRoundTripThroughURLAndPlainTextRepresentations() async throws {
        let url = try XCTUnwrap(NavigationProbe.game(51).ogsURL)
        let copied = OGSGameLink.pasteboardItem(for: url)
        XCTAssertEqual(Set(copied.keys), [UTType.url.identifier, UTType.utf8PlainText.identifier])
        XCTAssertEqual(copied[UTType.url.identifier] as? URL, url)
        XCTAssertEqual(copied[UTType.utf8PlainText.identifier] as? String, url.absoluteString)

        let drag = NSItemProvider()
        drag.register(url)
        let plain = NSItemProvider()
        plain.registerDataRepresentation(for: .utf8PlainText, visibility: .all) { finish in
            finish(Data(url.absoluteString.utf8), nil)
            return nil
        }
        for provider in [drag, plain, NSItemProvider(object: url as NSURL),
                         NSItemProvider(object: (url.absoluteString + "\n") as NSString),
                         NSItemProvider(object: ("  " + url.absoluteString + " ") as NSString)] {
            let item = try XCTUnwrap(GameLinkDrop.Item([provider]))
            let result = await item.load()
            XCTAssertEqual(result?.gameID, 51, provider.registeredTypeIdentifiers.description)
        }
    }

    @MainActor
    func testDropStartsBothRepresentationsBeforeTheReceivingCallbackReturns() async throws {
        final class DragProvider: NSItemProvider, @unchecked Sendable {
            var acceptingReads = true

            override func loadObject(
                ofClass aClass: any NSItemProviderReading.Type,
                completionHandler: @escaping @Sendable ((any NSItemProviderReading)?, Error?) -> Void
            ) -> Progress {
                guard acceptingReads else {
                    XCTFail("Access to the drop has ended")
                    completionHandler(nil, nil)
                    return Progress(totalUnitCount: 0)
                }
                return super.loadObject(ofClass: aClass, completionHandler: completionHandler)
            }
        }

        let url = try XCTUnwrap(NavigationProbe.game(51).ogsURL)
        let browser = DragProvider()
        browser.registerObject(url as NSURL, visibility: .all)
        let plain = DragProvider()
        plain.registerDataRepresentation(for: .utf8PlainText, visibility: .all) { finish in
            finish(Data(url.absoluteString.utf8), nil)
            return nil
        }
        let selected = DragProvider()
        selected.registerObject((url.absoluteString + "\n") as NSString, visibility: .all)
        for provider in [browser, plain, selected] {
            let item = try XCTUnwrap(GameLinkDrop.Item([provider]))
            provider.acceptingReads = false
            let link = await item.load()
            XCTAssertEqual(link?.gameID, 51)
        }
    }

    @MainActor
    func testDropRespectsBrowserTargetEvenWhenItsLabelIsADifferentGameLink() async throws {
        let url = try XCTUnwrap(NavigationProbe.game(51).ogsURL)
        let label = try XCTUnwrap(NavigationProbe.game(52).ogsURL).absoluteString
        let other = OGSEnvironment.current == .production ? OGSEnvironment.beta : .production
        for target in [url, other.rootURL.appendingPathComponent("game/51")] {
            let browser = NSItemProvider(object: target as NSURL)
            browser.registerObject(label as NSString, visibility: .all)
            let item = try XCTUnwrap(GameLinkDrop.Item([browser]))
            let result = await item.load()
            XCTAssertEqual(result?.gameID, target == url ? 51 : nil)
        }
        for text in [label + "\n" + label, label + "%0A", label + "/review"] {
            let item = try XCTUnwrap(GameLinkDrop.Item([NSItemProvider(object: text as NSString)]))
            let result = await item.load()
            XCTAssertNil(result)
        }
    }

    @MainActor
    func testDropRefusesFilesAndMultipleItemsBeforeLoading() throws {
        let url = try XCTUnwrap(NavigationProbe.game(51).ogsURL)
        let row = NSItemProvider(object: url as NSURL)
        let file = NSItemProvider()
        file.registerDataRepresentation(for: .fileURL, visibility: .all) { finish in
            XCTFail("File drops must never be read")
            finish(nil, nil)
            return nil
        }
        file.registerObject(url.absoluteString as NSString, visibility: .all)
        XCTAssertNil(GameLinkDrop.Item([file]))
        XCTAssertNil(GameLinkDrop.Item([row, row]))
        XCTAssertNil(GameLinkDrop.Item([NSItemProvider()]))
        XCTAssertNil(GameLinkDrop.Item([]))
    }

    @MainActor
    func testCancelledDropFinishesBeforeTheProviderReplies() async throws {
        @MainActor final class Deferred {
            var send: (() -> Void)?
        }
        let deferred = Deferred()
        let started = expectation(description: "Provider is waiting")
        let returned = expectation(description: "Read ends without waiting for the provider")
        let data = Data(try XCTUnwrap(NavigationProbe.game(51).ogsURL).absoluteString.utf8)
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: .utf8PlainText, visibility: .all) { finish in
            Task { @MainActor in
                deferred.send = { finish(data, nil) }
                started.fulfill()
            }
            return Progress(totalUnitCount: 1)
        }
        let item = try XCTUnwrap(GameLinkDrop.Item([provider]))
        let read = Task { @MainActor in
            let link = await item.load()
            XCTAssertNil(link)
            returned.fulfill()
        }
        await fulfillment(of: [started], timeout: 3)
        read.cancel()
        await fulfillment(of: [returned], timeout: 3)
        try XCTUnwrap(deferred.send)()
    }

    @MainActor
    func testDropResultsAreConsumedOnceAndCannotOutliveTheReceivingPage() throws {
        let url = try XCTUnwrap(NavigationProbe.game(51).ogsURL)
        let item = try XCTUnwrap(GameLinkDrop.Item([NSItemProvider(object: url as NSURL)]))
        let window = UUID()
        func target(_ id: UUID, account: Int = 71, game: Int? = 19) -> GameLinkDrop.Destination {
            .init(window: id, accountID: account, root: .home, path: [.homeGame], gameID: game, ticket: nil)
        }
        var drop = GameLinkDrop()
        let original = target(window)
        let older = drop.begin(item, in: original)
        let newer = drop.begin(item, in: original)
        XCTAssertFalse(drop.finish(older, in: original))
        XCTAssertEqual(drop.pending?.id, newer)
        XCTAssertTrue(drop.finish(newer, in: original))
        XCTAssertFalse(drop.finish(newer, in: original))
        for next in [target(UUID()), target(window, account: 13), target(window, game: 20)] {
            let ticket = drop.begin(item, in: original)
            XCTAssertFalse(drop.finish(ticket, in: next))
            XCTAssertFalse(drop.finish(ticket, in: original))
        }
        let late = drop.begin(item, in: original)
        drop.cancel()
        XCTAssertNil(drop.pending)
        XCTAssertFalse(drop.finish(late, in: original))
    }
}
