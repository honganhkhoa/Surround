//
//  PreferredSettingsView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 2024/3/11.
//

import SwiftUI
import Combine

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
        ScrollView {
            #if targetEnvironment(macCatalyst)
            // The sheet is 640 pt wide. Lay out one pair at a time so a
            // weekend pause or a long name moves both rows of actions down.
            LazyVStack(spacing: 12) {
                ForEach(Array(stride(from: 0, to: settings.count, by: 2)), id: \.self) { first in
                    HStack(alignment: .top, spacing: 12) {
                        preferredSettingCard(settings[first], index: first)
                        if first + 1 < settings.count {
                            preferredSettingCard(settings[first + 1], index: first + 1)
                        } else {
                            Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 616)
            .padding(12)
            #else
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 15, alignment: .top)], spacing: 15) {
                ForEach(Array(settings.enumerated()), id: \.0) { index, setting in
                    preferredSettingCard(setting, index: index)
                }
            }
            .padding()
            #endif
        }
    }

    private func preferredSettingCard(_ setting: OGSChallengeTemplate, index: Int) -> some View {
        let busy = openChallengeCancellableBySetting[setting] != nil || deleteSettingCancellableBySetting[setting] != nil
        let summary = Text(verbatim: setting.preferredSettingSummary)
        let details = ChallengeCell(challenge: setting, hidePlayerDetails: true) {
            HStack(spacing: 8) {
                if !setting.rengo {
                    cardIconButton(
                        "Edit preferred setting", systemName: "pencil",
                        foreground: .accentColor, background: Color(UIColor.systemGray6)
                    ) {
                        settingBeingEdited = setting
                    }
                    .accessibilityValue(summary)
                }
                cardIconButton(
                    "Remove preferred setting", systemName: "trash",
                    foreground: .red, background: Color.red.opacity(0.14),
                    isLoading: deleteSettingCancellableBySetting[setting] != nil
                ) {
                    settingToRemove = setting
                }
                .accessibilityValue(summary)
            }
            .disabled(busy)
        }
        let actions = settingActions(setting, summary: summary).disabled(busy)
        let identifier = SurroundUITestContract.AccessibilityID.preferredSetting(index)
        #if targetEnvironment(macCatalyst)
        return MacFormGroup {
            details.padding(12)
            Spacer(minLength: 0)
            Divider()
            VStack(spacing: 8) { actions }
                .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier(identifier)
        #else
        return VStack {
            details
                .padding(.horizontal)
                .padding(.vertical, 12)
            Divider()
            actions
        }
        .padding(.bottom, 5)
        .background(cardBackground)
        .accessibilityIdentifier(identifier)
        #endif
    }

    @ViewBuilder
    private func settingActions(_ setting: OGSChallengeTemplate, summary: Text) -> some View {
        Button {
            createChallenge(for: setting, opponent: nil)
        } label: {
            HStack {
                if openChallengeCancellableBySetting[setting] != nil {
                    ProgressView()
                } else {
                    Text("Create open challenge")
                }
                Spacer(minLength: 0)
            }
            .font(.subheadline.bold())
            #if !targetEnvironment(macCatalyst)
            .padding(.horizontal)
            #endif
            .padding(.vertical, 5)
        }
        .accessibilityLabel("Create open challenge")
        .accessibilityValue(summary)
        .help(summary)
        if !setting.rengo {
            #if !targetEnvironment(macCatalyst)
            Divider()
            #endif
            Button {
                let submit = challengeSubmission(for: setting)
                stackRouter.openSavedSettingsOpponentPicker { submit($0) }
            } label: {
                HStack {
                    Text("Select your opponent ")
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward")
                        .accessibilityHidden(true)
                }
                .font(.subheadline.bold())
                #if !targetEnvironment(macCatalyst)
                .padding(.horizontal)
                #endif
                .padding(.vertical, 5)
            }
            .accessibilityValue(summary)
            .help(summary)
        }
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
        let presentation = nav.home.preferredSettingsPresentation
        return preferredSettingChallengeSubmission(
            for: setting, using: ogs, requests: $openChallengeCancellableBySetting, problem: $problem
        ) {
            appNavigation.home.dismissGameSetup(presentation)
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
                Text(verbatim: setting.preferredSettingSummary)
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
    let session = ChallengeSession(service)
    return { opponent in
        guard requests.wrappedValue[setting] == nil else { return }
        requests.wrappedValue[setting] = session.send(
            service.sendChallenge(opponent: opponent, challenge: setting)
        ) { reply in
            requests.wrappedValue.removeValue(forKey: setting)
            switch reply {
            case .confirmed: onSent()
            case .unconfirmed: problem.wrappedValue = .challenge
            case .previousSignIn: break
            }
        }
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
