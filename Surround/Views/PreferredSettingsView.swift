//
//  PreferredSettingsView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 2024/3/11.
//

import SwiftUI
import Combine

/// Keep edits on screen if OGS did not confirm the write. A challenge
/// might already exist on the server, so never retry it automatically.
enum GameSetupProblem {
    case setting(Error)
    case challenge

    var title: String {
        switch self {
        case .setting: String(localized: "Couldn’t update preferred settings")
        case .challenge: String(localized: "Couldn’t confirm the challenge")
        }
    }

    var message: String {
        switch self {
        case .setting(let error):
            switch error as? OGSService.PreferredSettingError {
            case .loading:
                String(localized: "Your settings are still loading. Try again in a moment.")
            case .unreadable:
                String(localized: "Some saved settings couldn’t be read. Review them on OGS before making changes.")
            case .changed:
                String(localized: "Your list has changed. Reopen Preferred Settings and try again.")
            case .alreadySaved:
                String(localized: "You’ve already saved these settings.")
            case .unconfirmed, nil:
                String(localized: "Check your connection and try again.")
            }
        case .challenge:
            String(localized: "Check your challenges before trying again.")
        }
    }
}

extension View {
    func gameSetupProblem(_ problem: Binding<GameSetupProblem?>) -> some View {
        alert(problem.wrappedValue?.title ?? "", isPresented: Binding(
            get: { problem.wrappedValue != nil },
            set: { if !$0 { problem.wrappedValue = nil } }
        ), presenting: problem.wrappedValue) { _ in
            Button("OK", role: .cancel) {}
        } message: { issue in
            Text(issue.message)
        }
    }
}

struct PreferredSettingsView: View {
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject var nav: NavigationService
    @EnvironmentObject private var stackRouter: StackRouter
    @State private var seekGraph = SeekGraphScreen()
    @Environment(\.colorScheme) private var colorScheme

    private let preferredSettingsOverride: [OGSChallengeTemplate]?
    
    @State var openChallengeCancellableBySetting: [OGSChallengeTemplate: AnyCancellable] = [:]
    @State var deleteSettingCancellableBySetting: [OGSChallengeTemplate: AnyCancellable] = [:]
    @State private var problem: GameSetupProblem?
    @State private var settingToRemove: OGSChallengeTemplate?
    @State var settingBeingEdited: OGSChallengeTemplate?
    @State var creatingNewPreferredSetting = false

    /// `startsCreatingNewSetting` opens straight on the new-setting form, as
    /// Home's "Add a preferred setting…" does.
    init(
        preferredSettingsOverride: [OGSChallengeTemplate]? = nil,
        startsCreatingNewSetting: Bool = false
    ) {
        self.preferredSettingsOverride = preferredSettingsOverride
        _creatingNewPreferredSetting = State(initialValue: startsCreatingNewSetting)
    }
    
    var cardBackground: some View {
        Color(
            colorScheme == .light ? UIColor.systemBackground : UIColor.systemGray5
        )
        .shadow(radius: 2)
    }
    
    @ViewBuilder
    private func cardIconButton(
        _ title: LocalizedStringKey,
        systemName: String,
        foreground: Color,
        background: Color,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(background)
                if isLoading {
                    ProgressView()
                        .scaleEffect(0.75)
                        .tint(foreground)
                } else {
                    Image(systemName: systemName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(foreground)
                }
            }
            .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }

    @ViewBuilder
    private var preferredSettingsContent: some View {
        let settings = preferredSettingsOverride
            ?? ogs.remoteSettings[.preferredGameSettings]
            ?? []
        if !settings.isEmpty {
            preferredSettingsList(settings)
        } else {
            Button(action: {
                creatingNewPreferredSetting = true
            }) {
                Text("Add your preferred game settings to create a game with the exact settings you want faster.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .buttonStyle(.plain)
            .padding()
        }
    }

    private func preferredSettingsList(_ settings: [OGSChallengeTemplate]) -> some View {
        // Two cards share the 640 pt Mac sheet. Leave room for a scrollbar
        // without changing the column breakpoints on iPad and iPhone.
        #if targetEnvironment(macCatalyst)
        let column = GridItem(.adaptive(minimum: 292), spacing: 12, alignment: .top)
        #else
        let column = GridItem(.adaptive(minimum: 300), spacing: 15, alignment: .top)
        #endif
        return ScrollView {
            LazyVGrid(columns: [column], spacing: 15) {
                Section {
                    ForEach(Array(settings.enumerated()), id: \.0) { index, setting in
                        preferredSettingCard(setting)
                            .accessibilityIdentifier(
                                SurroundUITestContract.AccessibilityID
                                    .preferredSetting(index)
                            )
                    }
                }
            }
            #if targetEnvironment(macCatalyst)
            .padding(12)
            #else
            .padding()
            #endif
        }
    }

    private func preferredSettingCard(_ setting: OGSChallengeTemplate) -> some View {
        let busy = openChallengeCancellableBySetting[setting] != nil || deleteSettingCancellableBySetting[setting] != nil
        return VStack {
            ChallengeCell(challenge: setting, hidePlayerDetails: true) {
                HStack(spacing: 8) {
                    if !setting.rengo {
                        cardIconButton(
                            "Edit preferred setting", systemName: "pencil",
                            foreground: .accentColor,
                            background: Color(UIColor.systemGray6)
                        ) {
                            settingBeingEdited = setting
                        }
                    }
                    cardIconButton(
                        "Remove preferred setting", systemName: "trash",
                        foreground: .red,
                        background: Color.red.opacity(0.14),
                        isLoading: self.deleteSettingCancellableBySetting[setting] != nil
                    ) {
                        settingToRemove = setting
                    }
                }
                .disabled(busy)
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            Divider()
            Button(action: {
                createChallenge(for: setting, opponent: nil)
            }) {
                HStack {
                    if self.openChallengeCancellableBySetting[setting] != nil {
                        ProgressView()
                    } else {
                        Text("Create open challenge")
                    }
                    Spacer()
                }
                .font(.subheadline.bold())
                .padding(.horizontal)
                .padding(.vertical, 5)
            }
            .disabled(busy)
            if !setting.rengo {
                Divider()
                Button(action: {
                    let submit = challengeSubmission(for: setting)
                    stackRouter.openSavedSettingsOpponentPicker { submit($0) }
                }) {
                    HStack {
                        Text("Select your opponent ")
                        Spacer()
                        Image(systemName: "chevron.forward")
                    }
                    .font(.subheadline.bold())
                    .padding(.horizontal)
                    .padding(.vertical, 5)
                }
                .disabled(busy)
            }
        }
        .padding(.bottom, 5)
        .background(cardBackground)
    }

    private func remove(_ setting: OGSChallengeTemplate) {
        guard deleteSettingCancellableBySetting[setting] == nil else { return }
        deleteSettingCancellableBySetting[setting] = ogs.removePreferredGameSetting(challenge: setting)
            .receive(on: DispatchQueue.main)
            .sink(receiveCompletion: { completion in
                deleteSettingCancellableBySetting.removeValue(forKey: setting)
                if case .failure(let error) = completion { problem = .setting(error) }
            }, receiveValue: { _ in })
    }

    private func createChallenge(for setting: OGSChallengeTemplate, opponent: OGSUser?) {
        challengeSubmission(for: setting)(opponent)
    }

    private func challengeSubmission(for setting: OGSChallengeTemplate) -> (OGSUser?) -> Void {
        let appNavigation = nav
        return preferredSettingChallengeSubmission(
            for: setting, using: ogs, requests: $openChallengeCancellableBySetting, problem: $problem
        ) {
            appNavigation.home.showingPreferredSettings = false
        }
    }

    var body: some View {
        preferredSettingsContent
            .accessibilityIdentifier(
                SurroundUITestContract.AccessibilityID.screenPreferredSettings
            )
            .gameSetupProblem($problem)
            .alert("Remove this preferred setting?", isPresented: Binding(
                get: { settingToRemove != nil },
                set: { if !$0 { settingToRemove = nil } }
            ), presenting: settingToRemove) { setting in
                Button("Remove", role: .destructive) { remove(setting) }
                Button("Cancel", role: .cancel) {}
            } message: { setting in
                let game = setting.game
                let size = "\(game.width)×\(game.height)"
                Text(verbatim: [game.name, size, game.timeControl.system.shortDescription]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
            }
            .onAppear {
                seekGraph.appear(using: ogs, in: stackRouter)
            }
            .onDisappear {
                seekGraph.disappear()
            }
            .appNavigationDestination(isPresented: $creatingNewPreferredSetting) {
                CustomGameForm(mode: .createPreferredSetting)
                    .navigationTitle("New preferred setting")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .appNavigationDestination(isPresented: Binding(
                get: { settingBeingEdited != nil },
                set: { isActive in
                    if !isActive {
                        settingBeingEdited = nil
                    }
                }
            )) {
                if let settingBeingEdited {
                    CustomGameForm(
                        initialChallenge: settingBeingEdited,
                        mode: .editPreferredSetting(original: settingBeingEdited)
                    )
                    .navigationTitle("Edit preferred setting")
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            #if targetEnvironment(macCatalyst)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MacSheetFooter {
                    Button("New Setting…", systemImage: "plus") {
                        creatingNewPreferredSetting = true
                    }
                    .accessibilityIdentifier("preferredSettings.create")
                } actions: {
                    Button("Done") { nav.home.showingPreferredSettings = false }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.preferredSettingsDone)
                }
                .background(.background)
            }
            #else
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: {
                        creatingNewPreferredSetting = true
                    }) {
                        Image(systemName: "plus")
                    }
                }
            }
            #endif
    }
}

/// Sends a saved setting as a challenge, open or to one opponent, at most
/// one request per setting at a time. The service holds the seek graph for
/// an open one until its challenge shows up there. The stack retains the
/// result while an opponent picker is open, so it captures only its
/// dependencies.
func preferredSettingChallengeSubmission(
    for setting: OGSChallengeTemplate,
    using service: OGSService,
    requests: Binding<[OGSChallengeTemplate: AnyCancellable]>,
    problem: Binding<GameSetupProblem?>,
    onSent: @escaping () -> Void
) -> (OGSUser?) -> Void {
    return { opponent in
        guard requests.wrappedValue[setting] == nil else { return }
        requests.wrappedValue[setting] = service.sendChallenge(opponent: opponent, challenge: setting)
            .receive(on: DispatchQueue.main)
            .sink(
                receiveCompletion: { completion in
                    requests.wrappedValue.removeValue(forKey: setting)
                    if case .failure = completion { problem.wrappedValue = .challenge }
                },
                receiveValue: { _ in
                    onSent()
                }
            )
    }
}

#if DEBUG
private var preferredSettingsPreviewFixture: [OGSChallengeTemplate] {
    [
        OGSChallengeTemplate(
            game: OGSChallengeTemplate.GameDetail(
                width: 19,
                height: 19,
                ranked: true,
                handicap: -1,
                disableAnalysis: false,
                name: "Test",
                rules: .japanese,
                timeControl: TimeControlSpeed.correspondence.defaultTimeOptions[0].timeControlObject
            )
        )
    ]
}

private func preferredSettingsPreview(
    settings: [OGSChallengeTemplate]
) -> some View {
    let user = OGSUser(username: "honganhkhoa", id: 1526)
    let nav = NavigationService()
    return AppNavigationStack {
        PreferredSettingsView(preferredSettingsOverride: settings)
            .navigationTitle("Preferred Settings")
    }
    .environmentObject(
        OGSService.previewInstance(
            user: user,
            preferredGameSettings: settings
        )
    )
    .environmentObject(nav)
}

#Preview("Preferred settings — Saved setting") {
    preferredSettingsPreview(settings: preferredSettingsPreviewFixture)
}

#Preview("Preferred settings — Empty") {
    preferredSettingsPreview(settings: [])
}
#endif
