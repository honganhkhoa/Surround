import SwiftUI
import UIKit
import XCTest

@MainActor
final class MessagesPlayerSearchTests: XCTestCase {
    private final class Recorder {
        var field: Binding<String>?
        var finished = [String]()
    }

    private struct Search: View {
        @State private var query = ""
        let recorder: Recorder

        var body: some View {
            let text = query
            return TextField("Search", text: $query)
                .onAppear { recorder.field = $query }
                .messagesPlayerSearchTask(id: text) {
                    guard !text.isEmpty else { return }
                    // Only a search that survives the debounce can make a request.
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    recorder.finished.append(text)
                }
        }
    }

    func testFinalQueryRunsWhenSeveralEditsArriveBeforeTheNextFrame() throws {
        let recorder = Recorder()
        #if targetEnvironment(macCatalyst)
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("The test host has no scene to show a window in.")
        }
        let window = UIWindow(windowScene: scene)
        #else
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        #endif
        window.rootViewController = UIHostingController(rootView: Search(recorder: recorder))
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let deadline = Date(timeIntervalSinceNow: 10)
        while recorder.field == nil && Date() < deadline {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        let field = try XCTUnwrap(recorder.field)
        // Allow SwiftUI to process individual edits while Core Animation
        // holds the frame, as in OpponentSearchTests.
        let drawn = XCTestExpectation(description: "The typing transaction finished")
        CATransaction.begin()
        CATransaction.setCompletionBlock { drawn.fulfill() }
        for prefix in ["C", "Co", "Cop", "Copp", "Coppe", "Copper"] {
            field.wrappedValue = prefix
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002))
        }
        CATransaction.commit()
        XCTAssertEqual(XCTWaiter.wait(for: [drawn], timeout: 5), .completed)
        XCTAssertEqual(field.wrappedValue, "Copper")
        let searchDeadline = Date(timeIntervalSinceNow: 5)
        while recorder.finished.last != "Copper" && Date() < searchDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        XCTAssertEqual(recorder.finished.last, "Copper")
    }
}
