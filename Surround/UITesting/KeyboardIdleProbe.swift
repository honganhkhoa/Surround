// The iPhone Activity bar and iPad player search journeys share keyboard
// and focus events. Only the Activity bar probe listens for layer snapshots.
#if DEBUG && MAIN_APP
import OSLog
import UIKit

@MainActor
final class KeyboardIdleProbe: NSObject {
    private static let log = Logger(subsystem: "com.honganhkhoa.Surround", category: "KeyboardInvestigation")
    private static var probe: KeyboardIdleProbe?
    private static var searchSequence: Int?

    static func startIfRequested() {
        guard probe == nil, SurroundUITestContract.isEnabled else { return }
        let arguments = ProcessInfo.processInfo.arguments
        let snapshots = arguments.contains(SurroundUITestContract.keyboardIdleProbeLaunchArgument)
        let search = SurroundUITestContract.probesMessagesSearch(in: arguments)
        guard snapshots || search else { return }
        if search { searchSequence = 0 }
        let observer = KeyboardIdleProbe()
        probe = observer
        for name in [UIResponder.keyboardWillShowNotification, UIResponder.keyboardDidShowNotification,
                     UIResponder.keyboardWillHideNotification, UIResponder.keyboardDidHideNotification,
                     UIResponder.keyboardDidChangeFrameNotification] {
            NotificationCenter.default.addObserver(observer, selector: #selector(keyboardChanged(_:)),
                                                   name: name, object: nil)
        }
        record("started")
        guard snapshots else { return }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(observer).toOpaque(),
            { _, _, _, _, _ in
                DispatchQueue.main.async { KeyboardIdleProbe.probe?.snapshot() }
            },
            "com.honganhkhoa.Surround.debug.keyboard.snapshot" as CFString, nil, .deliverImmediately
        )
    }

    static func nextSearchTask() -> Int? {
        guard let previous = searchSequence else { return nil }
        searchSequence = previous + 1
        return searchSequence
    }

    static func recordSearch(_ event: @autoclosure () -> String) {
        guard searchSequence != nil else { return }
        record("player search \(event())")
    }

    static func record(_ event: @autoclosure () -> String) {
        guard probe != nil else { return }
        let message = event()
        log.notice("\(message, privacy: .public)")
    }

    @objc private func keyboardChanged(_ notification: Notification) {
        let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        Self.record("\(notification.name.rawValue) end=\(frame?.debugDescription ?? "unknown")")
    }

    // These are animations still attached to app layers. An animation can
    // stay attached after completion, and a remote keyboard has no layer here.
    private func snapshot() {
        Self.record("snapshot begin")
        var layers = 0
        var finite = 0
        var continuous = 0
        var deferred = [String]()
        let limit = 40
        let now = CACurrentMediaTime()
        func visit(_ layer: CALayer, owner: UIView?) {
            layers += 1
            let view = (layer.delegate as? UIView) ?? owner
            for key in layer.animationKeys() ?? [] {
                guard let animation = layer.animation(forKey: key) else { continue }
                // Glass matching and the blinking caret can fill a snapshot
                // before we reach the transition we're investigating. Give
                // them only the slots that remain after all finite animations.
                let persistent = animation.duration.isInfinite || animation.repeatDuration.isInfinite
                    || animation.repeatCount >= Float.greatestFiniteMagnitude
                if persistent {
                    continuous += 1
                    guard deferred.count + finite < limit else { continue }
                } else {
                    finite += 1
                    guard finite <= limit else { continue }
                }
                // Class names and animation metadata only. Never log a view
                // description, field contents, or the animation's values.
                var owners = [String]()
                var ancestor = view
                while let current = ancestor, owners.count < 4 {
                    owners.append(String(String(describing: type(of: current)).prefix(64)))
                    ancestor = current.superview
                }
                let property = (animation as? CAPropertyAnimation)?.keyPath ?? "unknown"
                let line = "animation owner=\(owners.joined(separator: "/")) layer=\(type(of: layer)) "
                    + "type=\(type(of: animation)) property=\(property.prefix(80)) "
                    + "layerTime=\(layer.convertTime(now, from: nil)) begin=\(animation.beginTime) "
                    + "offset=\(animation.timeOffset) duration=\(animation.duration) repeats=\(animation.repeatCount) "
                    + "speed=\(animation.speed) layerSpeed=\(layer.speed) removedOnCompletion=\(animation.isRemovedOnCompletion)"
                if persistent { deferred.append(line) } else { Self.record(line) }
            }
            if let mask = layer.mask { visit(mask, owner: view) }
            for child in layer.sublayers ?? [] { visit(child, owner: view) }
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                Self.record("window type=\(type(of: window)) bounds=\(window.bounds)")
                visit(window.layer, owner: window)
            }
        }
        for line in deferred.prefix(max(0, limit - finite)) { Self.record(line) }
        Self.record("snapshot end layers=\(layers) animations=\(finite + continuous) "
            + "finite=\(finite) continuous=\(continuous) omitted=\(max(0, finite + continuous - limit))")
    }
}
#endif
