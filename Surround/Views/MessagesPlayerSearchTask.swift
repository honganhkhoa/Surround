import SwiftUI

extension View {
    /// Restart just the search work when the query, retry or account changes.
    /// Several edits can arrive before the next frame. The change observer
    /// behind task(id:) can then miss the last edit and leave the spinner up.
    /// Keep the scroll view and its rows alive across edits.
    func messagesPlayerSearchTask<ID: Hashable>(
        id: ID, action: @escaping @MainActor () async -> Void
    ) -> some View {
        background {
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .task { await action() }
                .id(id)
        }
    }
}
