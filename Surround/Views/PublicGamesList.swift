//
//  PublicGamesList.swift
//  Surround
//
//  Created by Anh Khoa Hong on 5/1/20.
//

import SwiftUI

struct PublicGamesList: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject var nav: NavigationService
    @EnvironmentObject private var stackRouter: StackRouter
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var gameThemeID = SurroundTheme.standard.rawValue
    @AppStorage(SettingKey<Bool>.themeAppliesToWholeApp.name, store: userDefaults)
    private var themeAppliesToWholeApp = true
    @State private var isShown = false

    private var theme: SurroundTheme {
        SurroundTheme.current(storedID: gameThemeID, appliesToWholeApp: themeAppliesToWholeApp)
    }

    var body: some View {
        Group {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300))]) {
                    ForEach(ogs.sortedPublicGames) { game in
                        Button(action: { nav.showPublicGame(game, in: stackRouter) }) {
                            GameCell(game: game)
                                .modifier(HomeCardOnScene(padding: 12))
                        }
                        .accessibilityIdentifier(
                            SurroundUITestContract.AccessibilityID.publicGame(game)
                        )
                        .buttonStyle(.plain)
                        .padding()
                    }
                }
                .background(theme.hasScene ? .clear : Color(colorScheme == .dark ? UIColor.systemGray5 : UIColor.white))
            }
            // On the scroll view itself: on the group, the identifier would
            // also mark the backdrop's empty host, and a first match finds that.
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenPublicGames)
            // The scene stays put behind the scrolling games.
            .background { if theme.hasScene { ThemeSceneBackdrop() } }
            .surroundTheme(theme)
        }
        .onAppear {
            isShown = true
            fetchGames()
        }
        .onDisappear { isShown = false }
        // The games' connections ended with the earlier account's.
        .onChange(of: ogs.user?.id) { fetchGames() }
        .modifier(ThemeSceneNavigationTitle(title: Text("Public live games"), theme: theme))
    }

    /// Asks OGS once there is a connection. After a sign-in or a sign-out it
    /// takes a moment, in which the person can leave.
    private func fetchGames() {
        ogs.ensureConnect {
            if isShown { ogs.fetchPublicGames() }
        }
    }
}

#if DEBUG
private func publicGamesPreview(games: [Game]) -> some View {
    let nav = NavigationService()
    nav.select(.publicGames)
    return AppNavigationStack {
        PublicGamesList()
            .modifier(RootViewSwitchingMenu())
    }
    .environmentObject(OGSService.previewInstance(publicGames: games))
    .environmentObject(nav)
}

#Preview("Public games — Loaded") {
    publicGamesPreview(
        games: [
            TestData.Ongoing19x19HandicappedWithNoInitialState,
            TestData.Scored15x17,
            TestData.Resigned9x9Japanese,
            TestData.StoneRemoval9x9,
        ]
    )
    .preferredColorScheme(.dark)
}

#Preview("Public games — Empty") {
    publicGamesPreview(games: [])
}
#endif
