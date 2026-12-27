//
//  AppAnnouncerTests.swift
//  SurroundTests
//
//  VoiceOver announcements and haptics post once per app: on behalf of the
//  window the user is in, and once for copies of one event that several
//  windows report. A window speaks a friendship result unless the request
//  row that shows it took VoiceOver focus.
//

import Combine
import XCTest

final class AppAnnouncerTests: XCTestCase {
    private final class Clock {
        var now: TimeInterval = 1_000
    }

    /// A scene-state provider the test sets directly.
    private final class Scenes: AppAnnouncerSceneStates {
        var frontmostWindow: UUID?
        var open = Set<UUID>()
        func isOpen(_ window: UUID) -> Bool { open.contains(window) }
    }

    private final class Output: AppAnnouncerOutput {
        enum Event: Equatable {
            case speech(String, AppAnnouncement.Priority)
            case haptic(AppAnnouncement.Haptic)
        }

        private(set) var events = [Event]()

        var spoken: [String] {
            events.compactMap { event -> String? in
                if case .speech(let text, _) = event { return text }
                return nil
            }
        }

        func speak(_ text: String, priority: AppAnnouncement.Priority) {
            events.append(.speech(text, priority))
        }

        func play(_ haptic: AppAnnouncement.Haptic) {
            events.append(.haptic(haptic))
        }
    }

    private let windowA = UUID()
    private let windowB = UUID()
    private let ownerA = UUID()
    private let ownerB = UUID()

    private func makeAnnouncer(
        _ clock: Clock, _ scenes: AppAnnouncerSceneStates, _ output: Output
    ) -> AppAnnouncer {
        AppAnnouncer(now: { clock.now }, scenes: scenes, output: output)
    }

    private func scenes(open: Set<UUID>, frontmost: UUID?) -> Scenes {
        let scenes = Scenes()
        scenes.open = open
        scenes.frontmostWindow = frontmost
        return scenes
    }

    private func said(
        _ key: AppAnnouncement.Key,
        _ text: String = "Text",
        _ audience: AppAnnouncement.Audience = .frontmostWindow
    ) -> AppAnnouncement {
        AppAnnouncement(key, audience: audience, speech: text)
    }

    // MARK: Which window the user is in

    func testColdWindowsUseArrivalOrderUntilOneHasFocus() {
        for (first, second) in [(windowA, windowB), (windowB, windowA)] {
            var windows = AppAnnouncerWindows()
            let both: Set = [first, second]
            windows.update(first, owner: ownerA, activation: .background)
            windows.update(second, owner: ownerB, activation: .background)
            XCTAssertNil(windows.frontmost)
            XCTAssertEqual(windows.preferredWindow(among: both), second)
            windows.update(second, owner: ownerB, activation: .inactive)
            windows.update(first, owner: ownerA, activation: .inactive)
            XCTAssertEqual(windows.frontmost, second)
            XCTAssertEqual(windows.preferredWindow(among: [first]), first)
            windows.update(first, owner: ownerA, activation: .active, focused: true)
            windows.update(first, owner: ownerA, activation: .inactive)
            XCTAssertEqual(windows.frontmost, first)
            XCTAssertEqual(windows.preferredWindow(among: both), first)
        }
    }

    func testOneWindowIsFrontmostWhileItIsOnScreen() {
        var windows = AppAnnouncerWindows()
        windows.update(windowA, owner: ownerA, activation: .inactive)
        XCTAssertEqual(windows.frontmost, windowA, "A window still launching is on screen.")
        windows.update(windowA, owner: ownerA, activation: .active)
        XCTAssertEqual(windows.frontmost, windowA)
        windows.update(windowA, owner: ownerA, activation: .inactive)
        XCTAssertEqual(windows.frontmost, windowA, "Control Center leaves the one window in front.")
        windows.update(windowA, owner: ownerA, activation: .background)
        XCTAssertNil(windows.frontmost)
        windows.update(windowA, owner: ownerA, activation: .active)
        XCTAssertEqual(windows.frontmost, windowA)
    }

    func testANewWindowIsWhereTheUserIs() {
        var windows = AppAnnouncerWindows()
        windows.update(windowA, owner: ownerA, activation: .active)
        XCTAssertEqual(windows.frontmost, windowA)
        windows.update(windowB, owner: ownerB, activation: .active)
        XCTAssertEqual(windows.frontmost, windowB)
    }

    func testAMacWindowThatBecomesKeyComesToTheFront() {
        var windows = AppAnnouncerWindows()
        windows.update(windowA, owner: ownerA, activation: .active)
        windows.update(windowB, owner: ownerB, activation: .active)
        XCTAssertEqual(windows.frontmost, windowB)
        windows.update(windowA, owner: ownerA, activation: .active, focused: true)
        XCTAssertEqual(windows.frontmost, windowA)
    }

    func testReturningFromControlCenterKeepsTheOrder() {
        for reactivation in [[windowB, windowA], [windowA, windowB]] {
            var windows = AppAnnouncerWindows()
            let owners = [windowA: ownerA, windowB: ownerB]
            windows.update(windowA, owner: ownerA, activation: .active)
            windows.update(windowB, owner: ownerB, activation: .active)
            windows.update(windowA, owner: ownerA, activation: .inactive)
            windows.update(windowB, owner: ownerB, activation: .inactive)
            XCTAssertEqual(windows.frontmost, windowB)
            for window in reactivation {
                windows.update(window, owner: owners[window]!, activation: .active)
            }
            XCTAssertEqual(windows.frontmost, windowB,
                           "Both scenes activate again, in either order; the user is still in B.")
        }
    }

    func testAWindowBackFromTheBackgroundComesToTheFront() {
        var windows = AppAnnouncerWindows()
        windows.update(windowA, owner: ownerA, activation: .active)
        windows.update(windowB, owner: ownerB, activation: .active)
        windows.update(windowA, owner: ownerA, activation: .background)
        XCTAssertEqual(windows.frontmost, windowB)
        windows.update(windowA, owner: ownerA, activation: .inactive)
        XCTAssertEqual(windows.frontmost, windowB, "Entering the foreground isn't arriving yet.")
        windows.update(windowA, owner: ownerA, activation: .active)
        XCTAssertEqual(windows.frontmost, windowA)
    }

    func testAnOnScreenWindowCountsOnlyWhileNoWindowIsActive() {
        var windows = AppAnnouncerWindows()
        windows.update(windowA, owner: ownerA, activation: .active)
        XCTAssertEqual(windows.frontmost, windowA)
        windows.update(windowB, owner: ownerB, activation: .inactive)
        XCTAssertEqual(windows.frontmost, windowA)
        windows.update(windowA, owner: ownerA, activation: .background)
        XCTAssertEqual(windows.frontmost, windowB)
    }

    func testAWindowFocusedWhileInactiveComesToTheFrontWhenItActivates() {
        var windows = AppAnnouncerWindows()
        let owners = [windowA: ownerA, windowB: ownerB]
        windows.update(windowA, owner: ownerA, activation: .active)
        windows.update(windowB, owner: ownerB, activation: .active)
        // Another app's window covers A. Tapping A makes it appear active
        // before its scene activates.
        windows.update(windowA, owner: ownerA, activation: .inactive)
        windows.update(windowA, owner: ownerA, activation: .inactive, focused: true)
        XCTAssertEqual(windows.frontmost, windowB, "An inactive window waits for its scene.")
        windows.update(windowA, owner: ownerA, activation: .active)
        XCTAssertEqual(windows.frontmost, windowA)
        for reactivation in [[windowB, windowA], [windowA, windowB]] {
            windows.update(windowA, owner: ownerA, activation: .inactive)
            windows.update(windowB, owner: ownerB, activation: .inactive)
            for window in reactivation {
                windows.update(window, owner: owners[window]!, activation: .active)
            }
            XCTAssertEqual(windows.frontmost, windowA, "Control Center afterwards keeps the order.")
        }
    }

    func testTheWindowFocusedOnReturnStaysInFrontWhicheverActivatesLast() {
        typealias Report = (window: UUID, activation: AppAnnouncerWindows.Activation, focused: Bool)
        let focusFirst: [Report] = [(windowA, .inactive, true), (windowA, .active, false), (windowB, .active, false)]
        let focusLast: [Report] = [(windowA, .inactive, true), (windowB, .active, false), (windowA, .active, false)]
        let focusAfterActivating: [Report] = [
            (windowA, .active, false), (windowA, .active, true), (windowB, .active, false),
        ]
        for (order, returning) in [
            ("focus, then A, then B", focusFirst), ("focus, then B, then A", focusLast),
            ("A, then focus, then B", focusAfterActivating),
        ] {
            var windows = AppAnnouncerWindows()
            let owners = [windowA: ownerA, windowB: ownerB]
            windows.update(windowA, owner: ownerA, activation: .active)
            windows.update(windowB, owner: ownerB, activation: .active)
            // The user leaves for another app and comes back to A, which was
            // behind B. Both scenes return through inactive; A appears active
            // before or after its scene activates, and either scene can
            // activate first.
            for activation in [AppAnnouncerWindows.Activation.background, .inactive] {
                windows.update(windowA, owner: ownerA, activation: activation)
                windows.update(windowB, owner: ownerB, activation: activation)
            }
            for report in returning {
                windows.update(report.window, owner: owners[report.window]!,
                               activation: report.activation, focused: report.focused)
            }
            XCTAssertEqual(windows.frontmost, windowA, order)
        }
    }

    func testAWindowRegisteredInTheBackgroundComesForwardWhenItActivates() {
        var windows = AppAnnouncerWindows()
        windows.update(windowA, owner: ownerA, activation: .active)
        XCTAssertEqual(windows.frontmost, windowA)
        windows.update(windowB, owner: ownerB, activation: .background)
        XCTAssertEqual(windows.frontmost, windowA, "A restored window waits in the background.")
        windows.update(windowB, owner: ownerB, activation: .active)
        XCTAssertEqual(windows.frontmost, windowB)
    }

    func testClosingTheFrontmostWindowHandsTheFrontBack() {
        var windows = AppAnnouncerWindows()
        windows.update(windowA, owner: ownerA, activation: .active)
        windows.update(windowB, owner: ownerB, activation: .active)
        XCTAssertEqual(windows.frontmost, windowB)
        windows.remove(windowB, owner: ownerB)
        XCTAssertEqual(windows.frontmost, windowA)
        XCTAssertFalse(windows.contains(windowB))
    }

    func testAnOldAnchorCannotWithdrawItsReplacement() {
        var windows = AppAnnouncerWindows()
        let old = UUID(), replacement = UUID()
        windows.update(windowA, owner: old, activation: .active)
        windows.update(windowA, owner: replacement, activation: .active)
        windows.remove(windowA, owner: old)
        XCTAssertTrue(windows.contains(windowA),
                      "A reconnected scene's new anchor registered before the old one went.")
        windows.remove(windowA, owner: replacement)
        XCTAssertFalse(windows.contains(windowA))
        XCTAssertNil(windows.frontmost)
    }

    // MARK: Posting

    func testOneWindowHearsEveryDistinctAnnouncementInOrder() {
        // Today's six call sites, as one window posts them in quick succession.
        for activation in [AppAnnouncerWindows.Activation.active, .inactive, .background] {
            let windows = AppAnnouncerWindowRegistry()
            windows.update(windowA, owner: ownerA, activation: activation)
            let clock = Clock(), output = Output()
            let announcer = makeAnnouncer(clock, windows, output)
            let posts: [AppAnnouncement] = [
                said(.quickMatchStarted(["s1", "s2"]), "Searching for 2 correspondence games", .anyWindow),
                said(.quickMatchCancelled("s1"), "Search cancelled", .anyWindow),
                said(.quickMatchCancelled("s2"), "Search cancelled", .anyWindow),
                said(.friendshipResult(UUID()), "Sent friend request", .anyWindow),
                said(.friendshipResult(UUID()), "You and RiverWillow are friends", .anyWindow),
                said(.quickMatchNotConfirmed(["s3"]), "OGS did not confirm this search.", .anyWindow),
                said(.quickMatchNotConfirmed(["s3", "s4"]), "OGS did not confirm 2 searches.", .anyWindow),
                said(.quickMatchSearchesEnded, "Your search ended.", .anyWindow),
                said(.gameStarted(901), "Game found", .anyWindow),
            ]
            for post in posts {
                XCTAssertEqual(announcer.post(post, from: windowA), .posted, "\(activation)")
                clock.now += 0.1
            }
            XCTAssertEqual(
                output.spoken, posts.compactMap(\.speech),
                "A single window hears what it heard before: under Control Center, and in the background (A1)."
            )
        }
    }

    func testTheSameEventFromTwoWindowsIsSpokenOnce() {
        let clock = Clock(), output = Output()
        let announcer = makeAnnouncer(clock, scenes(open: [windowA, windowB], frontmost: windowA), output)
        let key = AppAnnouncement.Key("search-cancelled")
        XCTAssertEqual(announcer.post(said(key, "Search cancelled", .anyWindow), from: windowB), .posted)
        clock.now += 0.2
        XCTAssertEqual(announcer.post(said(key, "Search cancelled", .anyWindow), from: windowA), .duplicate)
        XCTAssertEqual(output.spoken, ["Search cancelled"])
    }

    func testAnAnyWindowResultSpeaksFromAWindowBehind() {
        let output = Output()
        let announcer = makeAnnouncer(Clock(), scenes(open: [windowA, windowB], frontmost: windowA), output)
        XCTAssertEqual(
            announcer.post(said(.friendshipResult(UUID()), "Sent friend request", .anyWindow), from: windowB),
            .posted,
            "Moving to another window doesn't silence the result of what the user did in this one."
        )
        XCTAssertEqual(output.spoken, ["Sent friend request"])
    }

    func testOnlyTheFrontmostWindowSpeaksItsOwnEvents() {
        let output = Output()
        let announcer = makeAnnouncer(Clock(), scenes(open: [windowA, windowB], frontmost: windowA), output)
        let key = AppAnnouncement.Key("connection")
        XCTAssertEqual(announcer.post(said(key, "Reconnecting"), from: windowB), .notFrontmost)
        XCTAssertEqual(output.events, [])
        XCTAssertEqual(announcer.post(said(key, "Reconnecting"), from: windowA), .posted,
                       "The dropped copy didn't use up the key.")
        XCTAssertEqual(output.spoken, ["Reconnecting"])
    }

    func testAWindowThatComesToTheFrontDoesNotRepeatWhatWasJustSaid() {
        let clock = Clock(), output = Output()
        let front = scenes(open: [windowA, windowB], frontmost: windowA)
        let announcer = makeAnnouncer(clock, front, output)
        let key = AppAnnouncement.Key("connection")
        XCTAssertEqual(announcer.post(said(key, "Reconnecting"), from: windowA), .posted)
        front.frontmostWindow = windowB
        clock.now += 1
        XCTAssertEqual(announcer.post(said(key, "Reconnecting"), from: windowB), .duplicate)
        XCTAssertEqual(output.spoken, ["Reconnecting"])
    }

    func testAKeyIsSpokenAgainAfterTheInterval() {
        let clock = Clock(), output = Output()
        let announcer = makeAnnouncer(clock, scenes(open: [windowA], frontmost: windowA), output)
        let key = AppAnnouncement.Key("searches-ended")
        XCTAssertEqual(announcer.post(said(key), from: windowA), .posted)
        clock.now = 1_000 + 4.9
        XCTAssertEqual(announcer.post(said(key), from: windowA), .duplicate)
        clock.now = 1_000 + AppAnnouncer.duplicateInterval
        XCTAssertEqual(announcer.post(said(key), from: windowA), .posted)
        XCTAssertEqual(output.spoken, ["Text", "Text"])
    }

    func testOnlyAnyWindowResultsAreSpokenWhileEveryWindowIsInTheBackground() {
        let clock = Clock(), output = Output()
        let front = scenes(open: [windowA, windowB], frontmost: nil)
        let announcer = makeAnnouncer(clock, front, output)
        let ownEvent = AppAnnouncement.Key("connection"), result = AppAnnouncement.Key("search-cancelled")
        XCTAssertEqual(announcer.post(said(ownEvent, "Reconnecting"), from: windowA), .noWindowInFront)
        XCTAssertEqual(output.events, [], "A window's own events wait for a window in front.")
        XCTAssertEqual(announcer.post(said(result, "Search cancelled", .anyWindow), from: windowA), .posted,
                       "A result still posts from the background, as every announcement did before.")
        XCTAssertEqual(output.spoken, ["Search cancelled"])
        clock.now += 0.3
        XCTAssertEqual(announcer.post(said(result, "Search cancelled", .anyWindow), from: windowB), .duplicate,
                       "Another window's copy in the background is the same event.")
        XCTAssertEqual(output.spoken, ["Search cancelled"])
        front.frontmostWindow = windowA
        clock.now += 1
        XCTAssertEqual(announcer.post(said(ownEvent, "Reconnecting"), from: windowA), .posted,
                       "The copy dropped in the background didn't use up its key.")
        XCTAssertEqual(output.spoken, ["Search cancelled", "Reconnecting"])
    }

    func testAClosedWindowNeverSpeaks() {
        let output = Output()
        let announcer = makeAnnouncer(Clock(), scenes(open: [windowA], frontmost: windowA), output)
        XCTAssertEqual(
            announcer.post(said(.quickMatchCancelled("s1"), "Search cancelled", .anyWindow), from: windowB),
            .windowClosed
        )
        XCTAssertEqual(output.events, [])
    }

    func testSpeechAndAHapticShareOneKey() {
        let output = Output()
        let announcer = makeAnnouncer(Clock(), scenes(open: [windowA], frontmost: windowA), output)
        let announcement = AppAnnouncement(
            .gameStarted(7), audience: .frontmostWindow, speech: "Low", haptic: .warning
        )
        XCTAssertEqual(announcer.post(announcement, from: windowA), .posted)
        XCTAssertEqual(output.events, [.speech("Low", .normal), .haptic(.warning)])
        XCTAssertEqual(announcer.post(announcement, from: windowA), .duplicate)
        XCTAssertEqual(output.events, [.speech("Low", .normal), .haptic(.warning)],
                       "A copy neither speaks nor plays.")
    }

    func testPriorityReachesTheOutput() {
        let output = Output()
        let announcer = makeAnnouncer(Clock(), scenes(open: [windowA], frontmost: windowA), output)
        let connected = AppAnnouncement(
            AppAnnouncement.Key("connected"), audience: .frontmostWindow, speech: "Connected", priority: .low
        )
        XCTAssertEqual(announcer.post(connected, from: windowA), .posted)
        XCTAssertEqual(output.events, [.speech("Connected", .low)])
    }

    func testOnlyRecentKeysAreRemembered() {
        let clock = Clock(), output = Output()
        let announcer = makeAnnouncer(clock, scenes(open: [windowA], frontmost: windowA), output)
        for index in 0..<10 {
            XCTAssertEqual(announcer.post(said(AppAnnouncement.Key("key-\(index)")), from: windowA), .posted)
        }
        XCTAssertEqual(announcer.rememberedKeyCount, 10)
        clock.now += AppAnnouncer.duplicateInterval
        XCTAssertEqual(announcer.post(said(AppAnnouncement.Key("key-10")), from: windowA), .posted)
        XCTAssertEqual(announcer.rememberedKeyCount, 1, "Keys older than the interval are forgotten.")
    }

    func testIsFrontmostFollowsTheScenes() {
        let front = scenes(open: [windowA, windowB], frontmost: windowA)
        let announcer = makeAnnouncer(Clock(), front, Output())
        XCTAssertTrue(announcer.isFrontmost(windowA))
        front.frontmostWindow = windowB
        XCTAssertFalse(announcer.isFrontmost(windowA))
        XCTAssertTrue(announcer.isFrontmost(windowB))
    }

    func testKeysNameTheEventWhicheverWindowBuildsThem() {
        typealias Key = AppAnnouncement.Key
        XCTAssertEqual(Key.quickMatchStarted(["b", "a"]), .quickMatchStarted(["a", "b"]))
        XCTAssertEqual(Key.quickMatchNotConfirmed(["b", "a"]), .quickMatchNotConfirmed(["a", "b"]))
        XCTAssertNotEqual(Key.quickMatchCancelled("a"), .quickMatchCancelled("b"))
        XCTAssertNotEqual(Key.quickMatchStarted(["a"]), .quickMatchCancelled("a"))
        XCTAssertNotEqual(Key.friendshipResult(UUID()), .friendshipResult(UUID()))
        XCTAssertEqual(Key.gameStarted(901), .gameStarted(901),
                       "Game found now and Activity's Game started later are one event.")
    }

    func testActivityResultsAreOneEventPerItemAndAction() {
        typealias Key = AppAnnouncement.Key
        let withdrawn = Key.activityResult(itemID: "waiting-open-93001", action: .withdraw)
        XCTAssertEqual(withdrawn, .activityResult(itemID: "waiting-open-93001", action: .withdraw))
        XCTAssertNotEqual(withdrawn, .activityFailure(itemID: "waiting-open-93001", action: .withdraw))
        XCTAssertNotEqual(withdrawn, .activityResult(itemID: "waiting-open-93002", action: .withdraw))
        XCTAssertNotEqual(Key.activityResult(itemID: "challenge-7", action: .accept),
                          .activityResult(itemID: "challenge-7", action: .reject))
        XCTAssertNotEqual(Key.activityFailure(itemID: "waiting-rengo-5", action: .leave),
                          .activityFailure(itemID: "waiting-rengo-5", action: .start))

        let clock = Clock(), output = Output()
        let announcer = makeAnnouncer(clock, scenes(open: [windowA, windowB], frontmost: windowA), output)
        XCTAssertEqual(announcer.post(said(withdrawn, "Withdrawn", .anyWindow), from: windowB), .posted,
                       "The window where the user acted speaks, even behind another.")
        clock.now += 0.2
        XCTAssertEqual(announcer.post(said(withdrawn, "Withdrawn", .anyWindow), from: windowA), .duplicate)
        XCTAssertEqual(
            announcer.post(said(.activityFailure(itemID: "waiting-open-93001", action: .withdraw),
                                "Couldn’t withdraw", .anyWindow), from: windowA),
            .posted, "A failure is its own event."
        )
        XCTAssertEqual(output.spoken, ["Withdrawn", "Couldn’t withdraw"])
    }

    // MARK: Low time and the connection

    func testLowTimeAndConnectionKeysNameTheirEvent() {
        typealias Key = AppAnnouncement.Key
        XCTAssertEqual(Key.lowTime(901).rawValue, "low-time.901")
        XCTAssertEqual(Key.lowTime(901), .lowTime(901), "Every window's copy of one game's fall is one event.")
        XCTAssertNotEqual(Key.lowTime(901), .lowTime(902))
        XCTAssertNotEqual(Key.lowTime(901), .gameStarted(901))
        let changes: [ConnectionStatusModel.Announcement] = [.reconnecting, .unreachable, .connected]
        XCTAssertEqual(changes.map { Key.connection($0).rawValue },
                       ["connection.reconnecting", "connection.unreachable", "connection.connected"])
        XCTAssertEqual(Set(changes.map(Key.connection)).count, 3, "Each change is its own event.")
    }

    func testEachConnectionChangeIsSaidForTheWindowInFrontWithConnectedAtLowPriority() {
        typealias Change = ConnectionStatusModel.Announcement
        XCTAssertEqual(Change.reconnecting.appAnnouncement, AppAnnouncement(
            .connection(.reconnecting), audience: .frontmostWindow, speech: "Reconnecting to OGS"))
        XCTAssertEqual(Change.unreachable.appAnnouncement, AppAnnouncement(
            .connection(.unreachable), audience: .frontmostWindow, speech: "Can’t reach OGS"))
        XCTAssertEqual(Change.connected.appAnnouncement, AppAnnouncement(
            .connection(.connected), audience: .frontmostWindow, speech: "Connected", priority: .low))

        let clock = Clock(), output = Output()
        let announcer = makeAnnouncer(clock, scenes(open: [windowA], frontmost: windowA), output)
        for change in [Change.reconnecting, .unreachable, .connected] {
            XCTAssertEqual(announcer.post(change.appAnnouncement, from: windowA), .posted)
            clock.now += 1
        }
        XCTAssertEqual(output.events, [
            .speech("Reconnecting to OGS", .normal), .speech("Can’t reach OGS", .normal), .speech("Connected", .low),
        ])
    }

    func testTwoWindowsCopiesOfAFallOrAnOutageAreFeltAndSaidOnce() {
        let clock = Clock(), output = Output()
        let front = scenes(open: [windowA, windowB], frontmost: windowA)
        let announcer = makeAnnouncer(clock, front, output)
        let fall = AppAnnouncement(.lowTime(901), audience: .frontmostWindow, haptic: .warning)
        XCTAssertEqual(announcer.post(fall, from: windowB), .notFrontmost, "Both windows' clocks fall together.")
        XCTAssertEqual(announcer.post(fall, from: windowA), .posted)
        front.frontmostWindow = windowB
        clock.now += 1
        XCTAssertEqual(announcer.post(fall, from: windowB), .duplicate,
                       "A window a tick behind, now in front, doesn't play it again.")

        let outage = ConnectionStatusModel.Announcement.reconnecting.appAnnouncement
        XCTAssertEqual(announcer.post(outage, from: windowB), .posted)
        front.frontmostWindow = windowA
        clock.now += 0.5
        XCTAssertEqual(announcer.post(outage, from: windowA), .duplicate, "One network, one outage.")
        XCTAssertEqual(output.events, [.haptic(.warning), .speech("Reconnecting to OGS", .normal)])
    }

    /// The window's root posts what its connection source reports from
    /// every screen, which each says the status somewhere, and on the Mac
    /// too: once per app, from the window in front.
    func testTheWindowPostsItsConnectionFromEveryScreenAndOnTheMac() {
        typealias Change = ConnectionStatusModel.Announcement
        let places: [ActivityModel.Place] = [
            .root(isMessagesTab: false), .root(isMessagesTab: true), .conversation,
            .game(id: 901, isOwnGame: true, isLive: true, isOver: false),
            .game(id: 902, isOwnGame: false, isLive: true, isOver: false),
        ]
        for place in places {
            for platform in ActivityHostPolicy.Platform.allCases {
                XCTAssertTrue(Change.windowPosts(from: place, on: platform), "\(place) \(platform)")
            }
        }

        let clock = Clock(), output = Output()
        let front = scenes(open: [windowA, windowB], frontmost: windowA)
        let announcer = makeAnnouncer(clock, front, output)
        let outage = Change.reconnecting.appAnnouncement
        XCTAssertEqual(announcer.post(outage, from: windowB), .notFrontmost, "A window behind stays silent.")
        XCTAssertEqual(announcer.post(outage, from: windowA), .posted)
        clock.now += 1
        XCTAssertEqual(announcer.post(outage, from: windowA), .duplicate, "Once per outage.")
        XCTAssertEqual(output.spoken, ["Reconnecting to OGS"])
    }

    /// A live challenge that first leads a root screen is its own event, so
    /// every window's copy of it is said once, and a game started apart
    /// from it.
    func testAChallengeThatLeadsIsSaidOncePerApp() {
        typealias Key = AppAnnouncement.Key
        XCTAssertEqual(Key.challengeReceived(95_001).rawValue, "challenge.received.95001")
        XCTAssertEqual(Key.challengeReceived(95_001), .challengeReceived(95_001))
        XCTAssertNotEqual(Key.challengeReceived(95_001), .challengeReceived(95_002))
        XCTAssertNotEqual(Key.challengeReceived(901), .gameStarted(901))

        let clock = Clock(), output = Output()
        let front = scenes(open: [windowA, windowB], frontmost: windowA)
        let announcer = makeAnnouncer(clock, front, output)
        let challenge = ActivityBarAnnouncement.challenge(challengeID: 95_001).appAnnouncement(name: "CedarWave")
        XCTAssertEqual(announcer.post(challenge, from: windowB), .notFrontmost)
        XCTAssertEqual(announcer.post(challenge, from: windowA), .posted)
        front.frontmostWindow = windowB
        clock.now += 0.5
        XCTAssertEqual(announcer.post(challenge, from: windowB), .duplicate, "Both windows' sockets hear it.")
        let started = ActivityBarAnnouncement.gameStarted(gameID: 901).appAnnouncement(name: "CedarWave")
        XCTAssertEqual(announcer.post(started, from: windowB), .posted)
        XCTAssertEqual(output.spoken, ["Challenge from CedarWave", "Game started with CedarWave"])
    }

    func testEachNavigationServiceIsItsOwnWindow() {
        let first = NavigationService(), second = NavigationService()
        XCTAssertNotEqual(first.announcerWindow, second.announcerWindow)
        XCTAssertEqual(first.announcerWindow, first.announcerWindow)
    }

    // MARK: Friendship confirmations

    /// Runs what `async` queued only on `turn()`, as the main queue's next
    /// turn would.
    private final class Turns: OGSWebsocketScheduling {
        private var queued = [() -> Void]()

        func async(_ block: @escaping () -> Void) { queued.append(block) }

        func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> Cancellable {
            preconditionFailure("Confirmations wait one turn only.")
        }

        func scheduleRepeating(every interval: TimeInterval, _ block: @escaping () -> Void) -> Cancellable {
            preconditionFailure("Confirmations wait one turn only.")
        }

        func turn() {
            let due = queued
            queued = []
            due.forEach { $0() }
        }
    }

    /// What one window's observer did with the notices it received.
    private final class Window {
        let turns = Turns()
        lazy var confirmations = FriendshipConfirmations(scheduler: turns)
        private(set) var announced = [AppAnnouncement]()
        private(set) var dismissed = [UUID]()

        var spoken: [String] { announced.compactMap(\.speech) }

        func receive(_ notice: OGSFriendshipNotice) {
            confirmations.receive(notice, announce: { self.announced.append($0) },
                                  dismiss: { self.dismissed.append(notice.id) })
        }
    }

    private func notice(_ action: OGSFriendshipAction) -> OGSFriendshipNotice {
        OGSFriendshipNotice(action: action, user: OGSUser(username: "RiverWillow", id: 912_001))
    }

    func testAFriendshipResultIsSpokenATurnLaterThenDismissed() {
        let window = Window()
        let accepted = notice(.accept)
        window.receive(accepted)
        XCTAssertTrue(window.announced.isEmpty, "A request row may still claim it in this turn.")
        XCTAssertTrue(window.dismissed.isEmpty)
        window.turns.turn()
        XCTAssertEqual(window.announced, [
            AppAnnouncement(.friendshipResult(accepted.id), audience: .anyWindow,
                            speech: "You and RiverWillow are friends"),
        ], "It is the result of the user's own action in this window.")
        XCTAssertEqual(window.dismissed, [accepted.id])
    }

    func testARowsClaimInTheSameTurnSilencesTheWindowWhicheverCameFirst() {
        let window = Window()
        let accepted = notice(.accept), rejected = notice(.reject(notifyRequestor: true))
        window.receive(accepted)
        window.confirmations.claim(accepted.id)
        window.confirmations.claim(rejected.id)
        window.receive(rejected)
        window.turns.turn()
        XCTAssertTrue(window.announced.isEmpty, "The rows moved VoiceOver focus to their results.")
        XCTAssertEqual(window.dismissed, [accepted.id, rejected.id], "Claimed notices are dismissed too.")
    }

    func testOnlyAClaimBeforeTheTurnCountsAndEachNoticeIsDecidedOnce() {
        let window = Window()
        let quiet = notice(.reject(notifyRequestor: false))
        window.receive(quiet)
        window.receive(quiet)
        window.turns.turn()
        window.confirmations.claim(quiet.id)
        XCTAssertEqual(window.spoken, ["Rejected quietly."], "Delivered twice, decided once; no row had claimed it.")
        XCTAssertEqual(window.dismissed, [quiet.id])

        let removed = notice(.remove)
        window.receive(removed)
        window.turns.turn()
        XCTAssertEqual(window.spoken, ["Rejected quietly.", "Removed friend"],
                       "A claim made after its turn silences nothing later.")
    }

    func testEachFriendshipActionSaysWhatCameOfIt() {
        let player = OGSUser(username: "RiverWillow", id: 912_001)
        XCTAssertEqual(OGSFriendshipAction.send.confirmation(with: player), "Sent friend request")
        XCTAssertEqual(OGSFriendshipAction.accept.confirmation(with: player), "You and RiverWillow are friends")
        XCTAssertEqual(OGSFriendshipAction.reject(notifyRequestor: true).confirmation(with: player),
                       "Rejected. RiverWillow was told.")
        XCTAssertEqual(OGSFriendshipAction.reject(notifyRequestor: false).confirmation(with: player),
                       "Rejected quietly.")
        XCTAssertEqual(OGSFriendshipAction.remove.confirmation(with: player), "Removed friend")
    }
}
