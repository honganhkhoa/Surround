//
//  XCTestAnimationCount.swift
//  Surround
//
//  In Debug UI tests only, corrects XCTest's count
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
//    zero, so a late start stays counted. The count is then one too high, and
//    XCTest waits a minute before and after every action.
//  - Until XCTest has undone such an end, its count is below zero. If it asks
//    in that moment whether the animations are idle, it gets no answer, and
//    one action waits a minute.
//  - A draggable row can hold two animations at speed zero until
//    the next touch. Waiting for them keeps XCTest from sending it.
//
//  Each running animation counts from its first start to its end.
//  No end takes the count below zero. UIKit still hears every event.
//
#if DEBUG && (MAIN_APP || TESTING)
import ObjectiveC
import OSLog
import UIKit

/// Main thread only, like UIKit's animation state.
final class XCTestAnimationCount {
    private typealias Start = @convention(c) (AnyObject, Selector, CAAnimation?) -> Void
    private typealias Stop = @convention(c) (AnyObject, Selector, CAAnimation?, ObjCBool) -> Void

    /// The CI supervisor counts these lines (`ANIMATION_COUNT_LINES`).
    private static let log = Logger(subsystem: "com.honganhkhoa.Surround", category: "XCTestAnimationCount")
    private static var inUse: XCTestAnimationCount?

    private let notifierName: String
    private var counter: Counter?

    /// Belongs in the app's `init`, before the first animation. An end whose
    /// start wasn't heard here is left out, so if XCTest had already counted
    /// that start itself, its count would stay one too high. Not on the Mac,
    /// where it hasn't been tried.
    static func correctInUITests() {
        guard inUse == nil, SurroundUITestContract.isEnabled, !ProcessInfo.processInfo.isMacCatalystApp else { return }
        inUse = XCTestAnimationCount(state: "UIViewAnimationState", notifier: "XCTAnimationsIdleNotifier")
    }

    /// Puts a function around each of the two methods by which UIKit's state
    /// hears of a start or an end. XCTest does the same, before this or after
    /// it. Both pass everything on, and what XCTest's functions then tell its
    /// counter is dropped (`Counter`). Takes the names of UIKit's class and of
    /// XCTest's, so that a unit test can pass its own. Nil if UIKit doesn't
    /// have these methods.
    init?(state stateName: String, notifier notifierName: String) {
        let startName = #selector(CAAnimationDelegate.animationDidStart(_:))
        let stopName = #selector(CAAnimationDelegate.animationDidStop(_:finished:))
        guard let state = NSClassFromString(stateName),
              let start = class_getInstanceMethod(state, startName),
              let stop = class_getInstanceMethod(state, stopName)
        else { return nil }
        self.notifierName = notifierName
        let tellStart = unsafeBitCast(method_getImplementation(start), to: Start.self)
        let tellStop = unsafeBitCast(method_getImplementation(stop), to: Stop.self)

        // What must not count is never counted, rather than taken back later:
        // an end without an animation (see below) could take it off first, and
        // the correction would then take one off the next animation.
        //
        // UIKit also reports starts and ends without an animation, and some of
        // these ends have no start: dozens as a menu opens on iOS 18, a few as
        // a page is pushed or popped. They all count, as they do for XCTest
        // alone, so such an end still lowers a count above zero. That is on
        // purpose: it also frees XCTest from a count that stays too high for
        // another reason, like a hidden spinner that never ends.
        let started: @convention(block) (AnyObject, CAAnimation?) -> Void = { [self] state, animation in
            let counter = findCounter()
            tellStart(state, startName, animation)
            // The start counts only now, as for XCTest: an end told while UIKit
            // handled it has come before it. If XCTest came meanwhile, it knows
            // nothing of this start, and `counter` is still nil.
            if let animation {
                if let counted = isCounted(animation, in: state) {
                    note(counted ? "start came twice" : "start came after its end", animation)
                    return
                }
                // iPadOS 26.5 holds these two parts of the drag preview
                // at the start while a context menu is open. They need
                // the next touch to end. Waiting for them before sending
                // that touch costs a minute on either side of the menu.
                if let held = animation as? CABasicAnimation, held.speed == 0,
                   held.timeOffset == 0, !held.isRemovedOnCompletion,
                   held.keyPath == "opacity" || held.keyPath == "uiFractionalProgress" {
                    setCounted(false, held, in: state)
                    return
                }
                setCounted(counter != nil, animation, in: state)
            }
            counter?.up()
        }
        let stopped: @convention(block) (AnyObject, CAAnimation?, ObjCBool) -> Void = { [self] state, animation, finished in
            let counter = findCounter()
            var counts = true
            if let animation {
                let counted = isCounted(animation, in: state)
                counts = counted == true
                if counted == nil { note("end came without a start", animation) }
                // Set before UIKit handles the end, not after it as for a
                // start: a start told meanwhile comes late and must not count.
                setCounted(false, animation, in: state)
            }
            tellStop(state, stopName, animation, finished)
            if counts { counter?.down() }
        }
        method_setImplementation(start, imp_implementationWithBlock(started))
        method_setImplementation(stop, imp_implementationWithBlock(stopped))
    }

    private func note(_ fault: String, _ animation: CAAnimation) {
        guard counter != nil else { return }
        let name = (animation as? CAPropertyAnimation)?.keyPath ?? "no key path"
        Self.log.notice("An animation's \(fault, privacy: .public): \(name, privacy: .public)")
    }

    /// Nil until `state` has handled the animation's start or was told its end,
    /// then whether its start was counted and its end hasn't come. UIKit passes
    /// some starts and ends on to a second state, and XCTest counts the
    /// animation once for each. A layer copies each animation that it is given,
    /// so the same object never runs twice, and a start after its end is never
    /// a new one.
    private func isCounted(_ animation: CAAnimation, in state: AnyObject) -> Bool? {
        objc_getAssociatedObject(animation, Unmanaged.passUnretained(state).toOpaque()) as? Bool
    }
    private func setCounted(_ isCounted: Bool, _ animation: CAAnimation, in state: AnyObject) {
        objc_setAssociatedObject(animation, Unmanaged.passUnretained(state).toOpaque(), isCounted, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Nil until the test runner has had XCTest's library loaded into the app.
    /// Each start and end asks first, so XCTest never counts one by itself.
    private func findCounter() -> Counter? {
        if counter == nil, let notifier = NSClassFromString(notifierName), let found = Counter(of: notifier) {
            counter = found
            Self.log.notice("Correcting XCTest's count of running animations")
        }
        return counter
    }

    /// XCTest's counter. Once found, only `up` and `down` change it: what
    /// XCTest's own functions tell it is dropped.
    private struct Counter {
        private typealias Count = @convention(c) (AnyClass, Selector) -> Void
        private typealias IsCounting = @convention(c) (AnyClass, Selector) -> ObjCBool

        let up: () -> Void
        /// Never takes the count below zero.
        let down: () -> Void

        init?(of notifier: AnyClass) {
            let names = ["animationDidStart", "animationDidStop", "isAnimationInProgress"].map(NSSelectorFromString)
            guard let start = class_getClassMethod(notifier, names[0]),
                  let stop = class_getClassMethod(notifier, names[1]),
                  let progress = class_getClassMethod(notifier, names[2])
            else { return nil }
            let nothing: @convention(block) (AnyObject) -> Void = { _ in }
            let countUp = unsafeBitCast(method_setImplementation(start, imp_implementationWithBlock(nothing)), to: Count.self)
            let countDown = unsafeBitCast(method_setImplementation(stop, imp_implementationWithBlock(nothing)), to: Count.self)
            let isCounting = unsafeBitCast(method_getImplementation(progress), to: IsCounting.self)
            up = { countUp(notifier, names[0]) }
            down = { if isCounting(notifier, names[2]).boolValue { countDown(notifier, names[1]) } }
        }
    }
}
#endif
