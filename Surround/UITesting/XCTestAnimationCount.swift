//
//  XCTestAnimationCount.swift
//  Surround
//
//  Debug only, in UI-testing launches: corrects two faults in XCTest's count
//  of running animations, so that a UI test doesn't wait when nothing moves.
//
//  Before and after each action XCTest waits until no UIView animation runs,
//  for a minute at most ("App animations complete notification not received").
//  It counts them inside the app: up when UIKit's animation state hears
//  `animationDidStart:`, down when it hears `animationDidStop:finished:`.
//  The faults (more in TESTING.md):
//
//  - Core Animation can report a start twice, or only after its end. XCTest
//    counts a second start. It also undoes an end that finds its count at
//    zero, so a start after such an end stays counted. The count is then one
//    too high, and XCTest waits a minute before and after every action.
//  - Until XCTest has undone such an end, its count is below zero. If it asks
//    in that moment whether the animations are idle, it gets no answer, and
//    one action waits a minute.
//
//  UIKit still hears everything as Core Animation tells it. Only XCTest's
//  number is corrected.
//
#if DEBUG && MAIN_APP
import ObjectiveC
import OSLog
import UIKit

/// Main thread only, like UIKit's animation state.
enum XCTestAnimationCount {
    private typealias Start = @convention(c) (AnyObject, Selector, CAAnimation?) -> Void
    private typealias Stop = @convention(c) (AnyObject, Selector, CAAnimation?, ObjCBool) -> Void

    /// The CI supervisor counts these lines (`ANIMATION_COUNT_LINES`).
    private static let log = Logger(subsystem: "com.honganhkhoa.Surround", category: "XCTestAnimationCount")
    private static let startName = #selector(CAAnimationDelegate.animationDidStart(_:))
    private static let stopName = #selector(CAAnimationDelegate.animationDidStop(_:finished:))
    private static var tellStart: Start?
    private static var tellStop: Stop?
    private static var counter: Counter?
    private static var hearsStarts = false

    /// Belongs in the app's `init`, before the first animation: the end of one
    /// whose start wasn't heard would be taken for an end without a start, and
    /// XCTest's count would stay one too high. Not on the Mac, where it hasn't
    /// been tried.
    static func correctInUITests() {
        guard tellStart == nil, SurroundUITestContract.isEnabled, !ProcessInfo.processInfo.isMacCatalystApp,
              let state = NSClassFromString("UIViewAnimationState"),
              let start = class_getInstanceMethod(state, startName),
              let stop = class_getInstanceMethod(state, stopName)
        else { return }
        // This works whether XCTest has put its counting in place already or
        // not. If it is doing so right now, this waits until it is done.
        _ = notifier()
        tellStart = unsafeBitCast(method_setImplementation(start, imp_implementationWithBlock(started)), to: Start.self)
        tellStop = unsafeBitCast(method_setImplementation(stop, imp_implementationWithBlock(stopped)), to: Stop.self)
    }

    // UIKit also reports starts and ends without an animation, and some of these
    // ends have no start: dozens as a menu opens on iOS 18, a few as a page is
    // pushed or popped. They pass here as they are: such an end still lowers
    // a count above zero, and `Counter` ignores one that finds it at zero.

    private static let started: @convention(block) (AnyObject, CAAnimation?) -> Void = { state, animation in
        // First, so that the start that finds the counter is corrected too.
        findCounter()
        hearsStarts = true
        if let animation {
            let toldBefore = isRunning(animation, in: state)
            if toldBefore == nil {
                setRunning(true, animation, in: state)
            } else if let counter {
                // A turn later, as XCTest may count this start only when the
                // call returns.
                DispatchQueue.main.async { counter.down() }
                note(toldBefore == true ? "start came twice" : "start came after its end", animation)
            }
        }
        tellStart?(state, startName, animation)
    }

    private static let stopped: @convention(block) (AnyObject, CAAnimation?, ObjCBool) -> Void = { state, animation, finished in
        if let animation {
            // Only once a start was heard. If XCTest heard starts that this
            // code doesn't, every end would seem to have none, and correcting
            // them would lift the count for good.
            if isRunning(animation, in: state) != true, hearsStarts, let counter {
                // XCTest takes one off for every end. It has counted no start
                // for this one, so one is added first. If the start still
                // comes, `started` takes back what XCTest counts for it.
                counter.up()
                note("end came without a start", animation)
            }
            setRunning(false, animation, in: state)
        }
        // Not earlier: the end that finds the counter must not be corrected.
        // XCTest has counted no start yet, and if its counting came into place
        // during this call, it doesn't count this end: one added would stay.
        findCounter()
        tellStop?(state, stopName, animation, finished)
    }

    private static func note(_ fault: String, _ animation: CAAnimation) {
        let name = (animation as? CAPropertyAnimation)?.keyPath ?? "no key path"
        log.notice("An animation's \(fault, privacy: .public): \(name, privacy: .public)")
    }

    /// Nil until `state` was told the animation's start or end. UIKit passes
    /// some starts and ends on to a second state, and XCTest counts the
    /// animation once for each. A layer copies each animation that it is given,
    /// so the same object never runs twice, and a start after its end is never
    /// a new one.
    private static func isRunning(_ animation: CAAnimation, in state: AnyObject) -> Bool? {
        objc_getAssociatedObject(animation, Unmanaged.passUnretained(state).toOpaque()) as? Bool
    }
    private static func setRunning(_ isRunning: Bool, _ animation: CAAnimation, in state: AnyObject) {
        objc_setAssociatedObject(animation, Unmanaged.passUnretained(state).toOpaque(), isRunning, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// XCTest's class, once the test runner has had XCTest's library loaded
    /// into the app. The class puts its counting around UIKit's two methods at
    /// its first message, which may come on another thread. The message sent
    /// here is the first, or it waits until that one is done.
    private static func notifier() -> NSObject.Type? {
        let found = NSClassFromString("XCTAnimationsIdleNotifier") as? NSObject.Type
        _ = found?.description()
        return found
    }

    /// Called in each start and end before XCTest counts it. An end can be the
    /// first to come, as when a menu opens on iPadOS 18, and it must not take
    /// the count below zero either.
    private static func findCounter() {
        guard counter == nil, let notifier = notifier(), let found = Counter(of: notifier) else { return }
        counter = found
        log.notice("Correcting XCTest's count of running animations")
    }

    /// XCTest's counter, which no longer goes below zero.
    private struct Counter {
        private typealias Count = @convention(c) (AnyClass, Selector) -> Void
        private typealias IsCounting = @convention(c) (AnyClass, Selector) -> ObjCBool

        let up: () -> Void
        let down: () -> Void

        init?(of notifier: NSObject.Type) {
            let names = ["animationDidStart", "animationDidStop", "isAnimationInProgress"].map(NSSelectorFromString)
            guard let start = class_getClassMethod(notifier, names[0]),
                  let stop = class_getClassMethod(notifier, names[1]),
                  let progress = class_getClassMethod(notifier, names[2])
            else { return nil }
            let countUp = unsafeBitCast(method_getImplementation(start), to: Count.self)
            let countDown = unsafeBitCast(method_getImplementation(stop), to: Count.self)
            let isCounting = unsafeBitCast(method_getImplementation(progress), to: IsCounting.self)
            up = { countUp(notifier, names[0]) }
            down = { if isCounting(notifier, names[2]).boolValue { countDown(notifier, names[1]) } }
            let block: @convention(block) (AnyObject) -> Void = { [down] _ in down() }
            method_setImplementation(stop, imp_implementationWithBlock(block))
        }
    }
}
#endif
