//
//  UserSelectionView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 06/02/2021.
//

import SwiftUI
import UIKit
import URLImage
import Combine
#if DEBUG && MAIN_APP
import os
#endif

struct SearchBar: UIViewRepresentable {
    typealias UIViewType = UISearchBar
    @Binding var text: String
    var placeholder: String?

    class Coordinator: NSObject, UISearchBarDelegate {
        @Binding var text: String

        init(text: Binding<String>) {
            _text = text
        }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            self.text = searchText
            searchBar.setShowsCancelButton(text.count > 0, animated: true)
        }
        
        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.resignFirstResponder()
        }
        
        func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
            self.text = ""
            searchBar.setShowsCancelButton(false, animated: true)
            searchBar.resignFirstResponder()
        }
    }
    
    func makeCoordinator() -> SearchBar.Coordinator {
        return Coordinator(text: $text)
    }

    func makeUIView(context: Context) -> UISearchBar {
        let searchBar = UISearchBar(frame: .zero)
        searchBar.placeholder = placeholder
        searchBar.delegate = context.coordinator
        searchBar.autocapitalizationType = .none
        searchBar.searchTextField.accessibilityIdentifier = SurroundUITestContract.AccessibilityID.opponentSearch
        return searchBar
    }

    func updateUIView(_ uiView: UISearchBar, context: Context) {
        // This runs at every redraw of the picker, also while someone selects
        // or composes text in the bar.
        if uiView.text != text {
            uiView.text = text
        }
    }
}

struct UserSelectionView: View {
    @AppStorage(.hidesRank) private var hidesRank: Bool
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject private var navigation: StackRouter
    
    var user: Binding<OGSUser?> = .constant(nil)
    var selection: OpponentSelection? = nil
    @State var searchText = ""
    @State var searchResultByKeyword = [String: [OGSUser]]()
    @State var searchRequestByKeyword = [String: AnyCancellable]()
    @State private var rootSelection: RootOpponentSelection?

    private var currentSelection: OpponentSelection? { selection ?? rootSelection?.selection }
    private var selectedUser: OGSUser? { currentSelection?.selectedUser() ?? user.wrappedValue }
    
    func selectUser(_ user: OGSUser) {
        if let selection = currentSelection {
            navigation.selectOpponent(user, selectionID: selection.id, viewerID: ogs.user?.id)
        }
    }
    
    func userRow(_ user: OGSUser) -> some View {
        HStack(spacing: 0) {
            Button(action: { self.selectUser(user) }) {
                HStack {
                    if let iconURL = user.iconURL(ofSize: 64) {
                        URLImage(url: iconURL) { $0.resizable() }
                            .frame(width: 64, height: 64)
                            .background(Color.gray)
                            .cornerRadius(10)
                    }
                    VStack(alignment: .leading) {
                        Text(verbatim: user.username).bold()
                        if !hidesRank {
                            Text(verbatim: "[\(user.formattedRank)]").font(.subheadline)
                        }
                    }
                    .foregroundColor(user.nameLabelColor)
                    Spacer()
                    if user.id == selectedUser?.id {
                        Image(systemName: "checkmark")
                    }
                }
                .padding()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(
                user.id == selectedUser?.id ? .isSelected : []
            )
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.opponentSelection(user.id))

            if user.id > 0 {
                Button {
                    if let selection = currentSelection {
                        navigation.openProfile(user, selectionID: selection.id)
                    }
                } label: {
                    Image(systemName: "info.circle")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel(
                    Text(
                        "View \(user.username)’s profile",
                        comment: "Accessibility label for a button that opens a player's profile"
                    )
                )
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profilePickerEntry(user.id))
                .padding(.trailing, 8)
            }
        }
    }
    
    var friendList: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack() {
                    Text("Friends")
                        .font(.headline)
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                    Spacer()
                }
                .background(Color(.systemGray3))
                Divider()
                if ogs.friendsError != nil || ogs.friendsLoading {
                    VStack(spacing: 8) {
                        if ogs.friendsError != nil {
                            Text("Couldn’t load friends")
                                .foregroundStyle(.secondary)
                        }
                        if ogs.friendsLoading {
                            ProgressView()
                        } else {
                            Button("Try Again") { ogs.fetchFriends() }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                }
                LazyVStack(spacing: 0) {
                    ForEach(ogs.friends, id: \.id) { friend in
                        userRow(friend)
                        Divider()
                    }
                }
            }
        }
    }
    
    @ViewBuilder
    var searchResult: some View {
        if let users = self.searchResultByKeyword[self.searchText] {
            ScrollView {
                VStack(spacing: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(users, id: \.id) { user in
                            userRow(user)
                            Divider()
                        }
                    }
                }
            }
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.opponentSearchResults)
        } else {
            if self.searchRequestByKeyword[self.searchText] != nil {
                ProgressView().padding()
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.opponentSearchLoading)
            } else {
                Text("No players found.").padding()
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.opponentSearchEmpty)
            }
        }
    }
    
    /// What the search bar writes. The search starts here, with the text, and
    /// not in an `onChange`: SwiftUI runs a change action for at most two
    /// changes between two renders and drops the others, so the last letters
    /// of a name typed fast could go without a search, and the picker then
    /// said that it found nobody.
    private var typedText: Binding<String> {
        Binding(get: { searchText }, set: { text in
            searchText = text
            search(text)
        })
    }

    private func search(_ keyword: String) {
        guard !keyword.isEmpty, searchRequestByKeyword[keyword] == nil else { return }
        OpponentSearchLog.searchStarted(keyword)
        searchRequestByKeyword[keyword] = ogs.searchByUsername(keyword: keyword).sink(receiveCompletion: { _ in
            searchRequestByKeyword[keyword] = nil
        }, receiveValue: { users in
            searchResultByKeyword[keyword] = users
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            // The picker's identifier marks the search bar and the friends
            // list, as it did from the stack. From the stack SwiftUI also
            // gave it to each search state below, where it would take the
            // place of the state's own identifier.
            SearchBar(text: typedText, placeholder: String(localized: "Search by user name"))
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenOpponentPicker)
            
            if searchText.count == 0 {
                if !ogs.friends.isEmpty || ogs.friendsLoading || ogs.friendsError != nil {
                    friendList
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenOpponentPicker)
                }
            } else {
                searchResult
            }
            Spacer()
        }
        .navigationBarTitleDisplayMode(.inline)
        .background(alignment: .topLeading) {
            // Only a UI-test run reads the search's state here. Other runs
            // keep depending on what the picker shows, as before.
            if SurroundUITestContract.isEnabled {
                OpponentSearchStateElement(query: searchText,
                                           resultCount: searchResultByKeyword[searchText]?.count,
                                           hasRequest: searchRequestByKeyword[searchText] != nil)
            }
        }
        .onAppear {
            guard selection == nil else { return }
            if let rootSelection, navigation.selections[rootSelection.selection.id] != nil { return }
            rootSelection = navigation.registerRootPicker(user: user)
        }
    }
}

/// Hidden, and only in UI-test runs: what the picker's search holds for the
/// text in its field, such as `query="Bamboo" result=none request=no`.
/// `result` counts the players a search for that text found, or is `none`
/// when none has answered; `request` says whether a search for it is
/// stored. The offline fixtures answer before the picker stores the
/// request, so there a result comes with `request=yes`. "No players found."
/// shows for `result=none request=no`.
private struct OpponentSearchStateElement: View {
    let query: String
    let resultCount: Int?
    let hasRequest: Bool

    private var value: String {
        "query=\(String(reflecting: query)) result=\(resultCount.map { String($0) } ?? "none")"
            + " request=\(hasRequest ? "yes" : "no")"
    }

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: "Opponent search state"))
            .accessibilityValue(Text(verbatim: value))
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.opponentSearchState)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// One line at each search the picker starts, in UI-test runs only, under
/// subsystem com.honganhkhoa.Surround, category OpponentSearch:
/// `OPPONENT-SEARCH start #6 query="Bamboo"`. `#6` counts the searches this
/// launch started. A notice is a Default line: the simulator's log kept
/// those for the whole of a CI step, but the app's Info lines only for about
/// its last minute.
private enum OpponentSearchLog {
    #if DEBUG && MAIN_APP
    private static let log = Logger(subsystem: "com.honganhkhoa.Surround", category: "OpponentSearch")
    private static var starts = 0
    #endif

    static func searchStarted(_ query: String) {
        #if DEBUG && MAIN_APP
        guard SurroundUITestContract.isEnabled else { return }
        starts += 1
        let line = "OPPONENT-SEARCH start #\(starts) query=\(String(reflecting: query))"
        log.notice("\(line, privacy: .public)")
        #endif
    }
}

#if DEBUG && MAIN_APP
#Preview("Opponent selection — Friends") {
    @Previewable @State var selectedUser: OGSUser? = OGSUser(
        username: "kata-bot",
        id: 592684,
        ranking: 27
    )
    let friend = OGSUser(
        username: "kata-bot",
        id: 592684,
        ranking: 27
    )

    return AppNavigationStack {
        UserSelectionView(user: $selectedUser)
    }
    .environmentObject(NavigationService())
    .environmentObject(
        OGSService.previewInstance(
            friends: [friend]
        )
    )
}

#Preview("Opponent selection — Search results") {
    @Previewable @State var selectedUser: OGSUser?
    let searchText = "rin"
    let users = [
        OGSUser(username: "Rin", id: 101, ranking: 30),
        OGSUser(username: "RinGo", id: 102, ranking: 18)
    ]

    return AppNavigationStack {
        UserSelectionView(
            user: $selectedUser,
            searchText: searchText,
            searchResultByKeyword: [searchText: users]
        )
    }
    .environmentObject(NavigationService())
    .environmentObject(OGSService.previewInstance())
}

#Preview("Opponent selection — Searching") {
    @Previewable @State var selectedUser: OGSUser?
    let searchText = "rin"

    return AppNavigationStack {
        UserSelectionView(
            user: $selectedUser,
            searchText: searchText,
            searchRequestByKeyword: [searchText: AnyCancellable {}]
        )
    }
    .environmentObject(NavigationService())
    .environmentObject(OGSService.previewInstance())
}

#Preview("Opponent selection — No results") {
    @Previewable @State var selectedUser: OGSUser?

    return AppNavigationStack {
        UserSelectionView(
            user: $selectedUser,
            searchText: "unknown-player"
        )
    }
    .environmentObject(NavigationService())
    .environmentObject(OGSService.previewInstance())
}
#endif
