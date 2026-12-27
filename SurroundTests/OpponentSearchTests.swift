//
//  OpponentSearchTests.swift
//  SurroundTests
//

import Combine
import SwiftUI
import UIKit
import XCTest

/// The opponent picker on screen. UIKit tells the search bar's delegate of every letter typed, and so do these tests.
@MainActor
final class OpponentSearchTests: XCTestCase {
    /// Notes what the picker searches for, and leaves every search waiting.
    private final class WaitingService: OGSService {
        private(set) var searches = [String]()

        override func searchByUsername(keyword: String) -> AnyPublisher<[OGSUser], Error> {
            searches.append(keyword)
            return Empty(completeImmediately: false).eraseToAnyPublisher()
        }
    }

    /// SwiftUI runs an `onChange` action for at most two changes between two
    /// renders, and drops the others. While the picker started its searches in
    /// one, it searched only for "B" and "Ba" here, and said that it found
    /// nobody for the name that was typed.
    func testANameTypedFasterThanTheScreenIsDrawnIsStillSearched() throws {
        let ogs = WaitingService(previewState: .init())
        let window = try pickerWindow(searching: ogs)
        let bar = searchBar(in: window)
        let typingFinished = XCTestExpectation(description: "The picker's typing transaction finished")
        addTeardownBlock { @MainActor [foundBar = bar != nil] in
            window.isHidden = true
            window.rootViewController = nil
            // Removing the picker stops its animations. Let their transaction
            // finish here, before the next test runs the main run loop.
            if foundBar {
                let result = XCTWaiter.wait(for: [typingFinished], timeout: 5)
                XCTAssertEqual(result, .completed, "The picker's typing transaction must finish during teardown.")
            }
        }
        let searchBar = try XCTUnwrap(bar, "The picker shows its search bar.")
        let typed = ["B", "Ba", "Bam", "Bamb", "Bambo", "Bamboo"]
        // While this transaction is open, nothing is drawn, as on a busy device.
        CATransaction.begin()
        CATransaction.setCompletionBlock { typingFinished.fulfill() }
        for text in typed {
            searchBar.text = text
            searchBar.delegate?.searchBar?(searchBar, textDidChange: text)
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002))
        }
        CATransaction.commit()
        XCTAssertEqual(ogs.searches, typed)
    }

    /// The test host has no scene, so the picker gets a window of its own.
    private func pickerWindow(searching ogs: OGSService) throws -> UIWindow {
        // UIKit deprecates such a window from iOS 26, which the Mac build
        // already targets, so there the test needs the app's scene.
        #if targetEnvironment(macCatalyst)
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("The test host has no scene to show a window in.")
        }
        let window = UIWindow(windowScene: scene)
        #else
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        #endif
        window.rootViewController = UIHostingController(
            rootView: UserSelectionView().environmentObject(ogs).environmentObject(StackRouter())
        )
        window.isHidden = false
        return window
    }

    private func searchBar(in window: UIWindow) -> UISearchBar? {
        let deadline = Date(timeIntervalSinceNow: 20)
        repeat {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            var views: [UIView] = [window]
            while let view = views.popLast() {
                if let searchBar = view as? UISearchBar { return searchBar }
                views += view.subviews
            }
        } while Date() < deadline
        return nil
    }
}
