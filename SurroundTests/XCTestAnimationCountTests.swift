//
//  XCTestAnimationCountTests.swift
//  SurroundTests
//
//  XCTest's count of running animations, as `XCTestAnimationCount` corrects it
//  in UI tests. Stand-ins for UIKit's animation state and for XCTest's counter
//  are told starts and ends by hand, also in the orders that Core Animation
//  brings only now and then.
//

#if DEBUG && TESTING
import ObjectiveC
import QuartzCore
import XCTest

final class XCTestAnimationCountTests: XCTestCase {
    /// Stands in for UIKit's `UIViewAnimationState`.
    @objc(SurroundTestsAnimationState) private class AnimationState: NSObject {
        /// What it was told, written as for `tell`. An end that comes with
        /// `finished` false is "A- unfinished".
        var heard = [String]()
        /// What UIKit does as it handles the next start or end.
        var handling: () -> Void = {}

        private func handle(_ event: String, of animation: CAAnimation?) {
            heard.append(((animation as? CABasicAnimation)?.keyPath ?? "") + event)
            let handling = handling
            self.handling = {}
            handling()
        }

        @objc(animationDidStart:) dynamic func didStart(_ animation: CAAnimation?) {
            handle("+", of: animation)
        }
        @objc(animationDidStop:finished:) dynamic func didStop(_ animation: CAAnimation?, finished: Bool) {
            handle(finished ? "-" : "- unfinished", of: animation)
        }
    }

    /// Stands in for XCTest's `XCTAnimationsIdleNotifier`, and counts as it does.
    @objc(SurroundTestsAnimationCounter) private class Counter: NSObject {
        static var count = 0
        static var wentBelowZero = false

        @objc dynamic class func animationDidStart() { count += 1 }
        @objc dynamic class func animationDidStop() {
            if count == 0 { wentBelowZero = true } else { count -= 1 }
        }
        @objc dynamic class func isAnimationInProgress() -> Bool { count > 0 }
    }

    private typealias Start = @convention(c) (AnyObject, Selector, CAAnimation?) -> Void
    private typealias Stop = @convention(c) (AnyObject, Selector, CAAnimation?, ObjCBool) -> Void

    private let start = class_getInstanceMethod(AnimationState.self, #selector(AnimationState.didStart))!
    private let stop = class_getInstanceMethod(AnimationState.self, #selector(AnimationState.didStop))!
    private lazy var methods = [
        start, stop,
        class_getClassMethod(Counter.self, #selector(Counter.animationDidStart))!,
        class_getClassMethod(Counter.self, #selector(Counter.animationDidStop))!,
    ]
    private var implementations = [IMP]()

    private var state = AnimationState()
    private var animations = [String: CAAnimation]()

    override func setUp() {
        super.setUp()
        implementations = methods.map(method_getImplementation)
    }

    override func tearDown() {
        putBack()
        super.tearDown()
    }

    /// Puts back the methods that were replaced, and starts afresh.
    private func putBack() {
        zip(methods, implementations).forEach { method_setImplementation($0, $1) }
        Counter.count = 0
        Counter.wentBelowZero = false
        state = AnimationState()
        animations = [:]
    }

    // MARK: - What happens in the app

    private func newCounterName() -> String { "SurroundTestsAnimationCounter-\(UUID().uuidString)" }

    /// XCTest's class comes into the app: an empty subclass of `Counter`, with
    /// `Counter`'s methods, under a name that no class had before. As XCTest
    /// does, it puts a function around each of UIKit's two methods, which calls
    /// what it found there and then counts.
    private func loadXCTest(as name: String) {
        let startName = method_getName(start), stopName = method_getName(stop)
        objc_registerClassPair(objc_allocateClassPair(Counter.self, name, 0)!)
        let foundStart = unsafeBitCast(method_getImplementation(start), to: Start.self)
        let foundStop = unsafeBitCast(method_getImplementation(stop), to: Stop.self)
        let countStart: @convention(block) (AnyObject, CAAnimation?) -> Void = { state, animation in
            foundStart(state, startName, animation)
            Counter.animationDidStart()
        }
        let countStop: @convention(block) (AnyObject, CAAnimation?, ObjCBool) -> Void = { state, animation, finished in
            foundStop(state, stopName, animation, finished)
            Counter.animationDidStop()
        }
        method_setImplementation(start, imp_implementationWithBlock(countStart))
        method_setImplementation(stop, imp_implementationWithBlock(countStop))
    }

    /// Runs `body` twice: once XCTest puts its functions in first, so that the
    /// app's lie around them, and once the app does. The count may never go
    /// below zero.
    private func whoeverComesFirst(_ body: (_ which: String) -> Void) {
        for xctestIsFirst in [true, false] {
            let name = newCounterName(), which = xctestIsFirst ? "XCTest came first" : "the app came first"
            if xctestIsFirst { loadXCTest(as: name) }
            XCTAssertNotNil(XCTestAnimationCount(state: "SurroundTestsAnimationState", notifier: name))
            if !xctestIsFirst { loadXCTest(as: name) }
            body(which)
            XCTAssertFalse(Counter.wentBelowZero, which)
            putBack()
        }
    }

    /// Tells UIKit's state a start ("A+") or an end ("A-") of an animation, or
    /// one without an animation ("+", "-").
    private func tell(_ event: String, to state: AnimationState? = nil, handling: @escaping () -> Void = {}) {
        let state = state ?? self.state, name = String(event.dropLast())
        var animation: CAAnimation?
        if !name.isEmpty {
            animation = animations[name] ?? CABasicAnimation(keyPath: name)
            animations[name] = animation
        }
        state.handling = handling
        if event.hasSuffix("+") { state.didStart(animation) } else { state.didStop(animation, finished: true) }
    }

    /// Tells the starts and ends one after the other. Returns the count after
    /// each, and once more after the main queue's next turn, where a
    /// correction that comes late would show.
    private func counts(_ order: String) -> [Int] {
        var counts = order.split(separator: " ").map { event -> Int in
            tell(String(event))
            return Counter.count
        }
        let nextTurn = expectation(description: "The main queue's next turn")
        DispatchQueue.main.async { nextTurn.fulfill() }
        wait(for: [nextTurn], timeout: 5)
        counts.append(Counter.count)
        return counts
    }

    // MARK: - Tests

    func testTheNextAnimationKeepsItsCountAfterAStartThatCameTwiceOrLate() {
        // Once A has ended, the end without an animation must find nothing to
        // take off, and no late correction may take one off the next animation.
        whoeverComesFirst { which in
            XCTAssertEqual(counts("A+ A+ A- - B+"), [1, 1, 0, 0, 1, 1], which)
        }
        whoeverComesFirst { which in
            XCTAssertEqual(counts("A- A+ - B+"), [0, 0, 0, 1, 1], which)
        }
        whoeverComesFirst { which in
            XCTAssertEqual(counts("A+ A+ B+ B+ A- B- - C+"), [1, 1, 2, 2, 1, 0, 0, 1, 1], which)
        }
    }

    func testEveryShortOrderCountsAnAnimationFromItsFirstStartToItsEnd() {
        // A broken rule gets hundreds of orders wrong. The first is enough.
        continueAfterFailure = false
        let events = ["A+", "A-", "B+", "B-", "+", "-"]
        var orders = [[String]](), longest = [[String]()]
        for _ in 1...4 {
            longest = longest.flatMap { order in events.map { order + [$0] } }
            orders += longest
        }
        whoeverComesFirst { which in
            for order in orders {
                // Every end without an animation takes one off, as in XCTest.
                var expected = 0, begun = Set<Substring>(), ended = Set<Substring>()
                Counter.count = 0
                animations = [:]
                for event in order {
                    let name = event.dropLast(), isStart = event.hasSuffix("+")
                    let isNew = !begun.contains(name) && !ended.contains(name)
                    let isRunning = begun.contains(name) && !ended.contains(name)
                    if name.isEmpty || (isStart ? isNew : isRunning) {
                        expected = max(0, expected + (isStart ? 1 : -1))
                    }
                    if isStart { begun.insert(name) } else { ended.insert(name) }
                    tell(event)
                    XCTAssertEqual(Counter.count, expected, "after \(event) in \(order), \(which)")
                }
            }
        }
    }

    func testAStartOrEndCountsOnceUIKitHasHandledIt() {
        whoeverComesFirst { which in
            // While UIKit handles A's start, A doesn't count yet, so the end
            // without an animation has nothing to take off.
            tell("A+") { self.tell("-") }
            XCTAssertEqual(Counter.count, 1, which)
            // A's completion starts B. If the count were zero in between,
            // XCTest would go on.
            tell("A-") {
                self.tell("B+")
                XCTAssertEqual(Counter.count, 2, which)
            }
            XCTAssertEqual(Counter.count, 1, which)
        }
        whoeverComesFirst { which in
            // An end told while UIKit handles the start has come before it.
            tell("A+") { self.tell("A-") }
            XCTAssertEqual(Counter.count, 0, which)
            // A start told while UIKit handles the end comes late. It must not
            // count, not even until the end has been handled.
            tell("B-") {
                self.tell("B+")
                XCTAssertEqual(Counter.count, 0, which)
            }
        }
        whoeverComesFirst { which in
            // An end without a start. As UIKit handles it, an end without an
            // animation comes, which must find nothing to take off, and then
            // another animation starts.
            tell("A-") {
                self.tell("-")
                self.tell("B+")
            }
            XCTAssertEqual(Counter.count, 1, which)
        }
    }

    func testHeldDragPreviewDoesNotKeepXCTestWaitingForTheNextTouch() {
        whoeverComesFirst { which in
            for path in ["opacity", "uiFractionalProgress"] {
                let held = CABasicAnimation(keyPath: path)
                held.speed = 0
                held.isRemovedOnCompletion = false
                state.didStart(held)
                XCTAssertEqual(Counter.count, 0, which)
                let moving = CABasicAnimation(keyPath: path)
                moving.isRemovedOnCompletion = false
                state.didStart(moving)
                XCTAssertEqual(Counter.count, 1, which)
                state.didStop(held, finished: false)
                XCTAssertEqual(Counter.count, 1, which)
                state.didStop(moving, finished: true)
                XCTAssertEqual(Counter.count, 0, which)
                XCTAssertEqual(Array(state.heard.suffix(4)),
                               [path + "+", path + "+", path + "- unfinished", path + "-"], which)
            }

            let other = CABasicAnimation(keyPath: "position")
            other.speed = 0
            other.isRemovedOnCompletion = false
            state.didStart(other)
            XCTAssertEqual(Counter.count, 1, which)
            state.didStop(other, finished: true)
            XCTAssertEqual(Counter.count, 0, which)
        }
    }

    func testAnAnimationPassedOnToASecondStateCountsForEach() {
        whoeverComesFirst { which in
            let second = AnimationState()
            tell("A+") { self.tell("A+", to: second) }
            XCTAssertEqual(Counter.count, 2, which)
            tell("A+") { self.tell("A+", to: second) }
            XCTAssertEqual(Counter.count, 2, which)
            tell("A-") { self.tell("A-", to: second) }
            XCTAssertEqual(Counter.count, 0, which)
        }
    }

    func testAnAnimationThatBeganBeforeXCTestCameIsNeverCounted() {
        // XCTest comes in the middle of a start, or of an end.
        for event in ["B+", "-"] {
            let name = newCounterName()
            XCTAssertNotNil(XCTestAnimationCount(state: "SurroundTestsAnimationState", notifier: name))
            tell("A+")
            tell(event) {
                self.loadXCTest(as: name)
                self.tell("C+")
            }
            XCTAssertEqual(Counter.count, 1, event)
            XCTAssertEqual(counts("A- B- D+ C- D-"), [1, 1, 2, 1, 0, 0], event)
            XCTAssertFalse(Counter.wentBelowZero, event)
            putBack()
        }
    }

    func testUIKitHearsEverythingAsItCame() {
        whoeverComesFirst { which in
            let events = ["A-", "A+", "A+", "B+", "B+", "B-", "+", "-"]
            events.forEach { tell($0) }
            state.didStop(animations["B"], finished: false)
            XCTAssertEqual(state.heard, events + ["B- unfinished"], which)
        }
    }

    func testWithoutUIKitsMethodsNothingIsReplaced() {
        XCTAssertNil(XCTestAnimationCount(state: "SurroundTestsNoSuchClass", notifier: "SurroundTestsAnimationCounter"))
        XCTAssertNil(XCTestAnimationCount(state: "NSObject", notifier: "SurroundTestsAnimationCounter"))
        // XCTest still counts by itself.
        Counter.animationDidStart()
        XCTAssertEqual(Counter.count, 1)
    }
}
#endif
