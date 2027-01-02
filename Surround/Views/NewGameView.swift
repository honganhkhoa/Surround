//
//  NewGameView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 21/01/2021.
//

import SwiftUI
import URLImage
import Combine

struct MainActionButton: View {
    @Environment(\.colorScheme) private var colorScheme

    var label: String
    var disabled = false
    var action: () -> ()
    
    var body: some View {
        Button(action: action) {
            Text(label).bold()
                .foregroundColor(Color(disabled ? UIColor.systemGray5 : UIColor.white))
        }
        .disabled(disabled)
        .padding(.vertical, 10)
        .padding(.horizontal)
        .background(Color.accentColor.opacity(disabled ? 0.7 : 1))
        .cornerRadius(10)
    }
}

struct OpenChallengesForm<Header: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let header: Header
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let eligibleOpenChallenges: [OGSSeekgraphChallenge]
    @State private var selection: OpenChallengeGroups.Kind? =
        SurroundUITestContract.compatibilityScene == .rengoOpenChallenges ? .rengo : nil

    var body: some View {
        #if targetEnvironment(macCatalyst)
        contents(scrollsHeader: false)
        #else
        // Search banners and the two pickers can leave a landscape phone
        // with less than one card on screen. Give the list the full height
        // in short windows and at accessibility text sizes.
        GeometryReader { geometry in
            contents(scrollsHeader: geometry.size.height < 420 || dynamicTypeSize.isAccessibilitySize)
        }
        #endif
    }

    private func contents(scrollsHeader: Bool) -> some View {
        let groups = OpenChallengeGroups(eligibleOpenChallenges, selection: selection)
        return VStack(spacing: 0) {
            if !scrollsHeader { header }
            #if targetEnvironment(macCatalyst)
            // Keep the switch available even at the bottom of a long list.
            kindPicker(groups)
                .frame(maxWidth: MacSegmentedWidths.newGame)
                .padding(.vertical, 10)
            #endif
            ScrollView {
                #if !targetEnvironment(macCatalyst)
                if scrollsHeader { header }
                kindPicker(groups)
                    .padding(.top, 10)
                #endif
                if groups.kind == .rengo {
                    Text("A **rengo** game is played between two teams, one taking the Black stones and the other taking the White stones. Each player in a team must play in turn.")
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
                        .padding(.horizontal)
                        .padding(.bottom, 6)
                }
                if groups.live.isEmpty && groups.correspondence.isEmpty {
                    if eligibleOpenChallenges.isEmpty {
                        #if targetEnvironment(macCatalyst)
                        emptyNotice(Text("There are currently no open challenges."))
                        #endif
                    } else if groups.kind == .rengo {
                        emptyNotice(Text("No open Rengo games", comment: "Empty Rengo category in Open Challenges when one-on-one games are available."))
                    } else {
                        emptyNotice(Text("No open 1v1 challenges", comment: "Empty Standard category in Open Challenges when team games are available."))
                    }
                } else {
                    grid(groups)
                }
            }
            #if targetEnvironment(macCatalyst)
            .id(groups.kind)
            #endif
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenOpenChallenges)
        }
        .onChange(of: eligibleOpenChallenges.isEmpty, initial: true) { _, empty in
            if !empty, selection == nil { selection = groups.kind }
        }
    }

    private func kindPicker(_ groups: OpenChallengeGroups) -> some View {
        let choice = Binding(get: { groups.kind }, set: { selection = $0 })
        return Picker("Challenge type", selection: choice.animation(reduceMotion ? nil : .default)) {
            Text("Standard 1v1 (\(groups.standardCount))").tag(OpenChallengeGroups.Kind.standard)
            Text("Rengo (\(groups.rengoCount))", comment: "NewGameView  (rengoCount)").tag(OpenChallengeGroups.Kind.rengo)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal)
    }

    private func emptyNotice(_ title: Text) -> some View {
        title
            .font(.headline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 100)
            .padding(.horizontal)
    }

    private func grid(_ groups: OpenChallengeGroups) -> some View {
        let team = groups.kind == .rengo
        #if targetEnvironment(macCatalyst)
        let spacing: CGFloat = 12
        #else
        let spacing: CGFloat = 15
        #endif
        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 300), spacing: spacing, alignment: .top)],
            spacing: spacing, pinnedViews: [.sectionHeaders]
        ) {
            if !groups.live.isEmpty {
                Section {
                    cards(groups.live)
                } header: {
                    sectionHeader(team ? String(localized: "Live rengo games") : String(localized: "Live games"))
                }
            }
            if !groups.correspondence.isEmpty {
                Section {
                    cards(groups.correspondence)
                } header: {
                    sectionHeader(team ? String(localized: "Correspondence rengo games") : String(localized: "Correspondence games"))
                }
            }
        }
        .padding(.horizontal)
        #if targetEnvironment(macCatalyst)
        .padding(.bottom, spacing)
        #endif
    }

    private func cards(_ challenges: [OGSSeekgraphChallenge]) -> some View {
        ForEach(challenges) { challenge in
            #if targetEnvironment(macCatalyst)
            MacFormGroup {
                ChallengeCell(challenge: challenge).padding(12)
            }
            #else
            ChallengeCell(challenge: challenge)
                .padding()
                .background(
                    Color(colorScheme == .light ? UIColor.systemBackground : UIColor.systemGray5)
                        .shadow(radius: 2)
                )
            #endif
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(verbatim: title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
            #if targetEnvironment(macCatalyst)
            .font(.subheadline.weight(.semibold))
            .background(Color(uiColor: .systemBackground))
            #else
            .font(.title3.bold())
            .padding(.horizontal, 15)
            .background(Color(UIColor.systemGray3).shadow(radius: 2))
            .padding(.horizontal, -15)
            #endif
            .accessibilityAddTraits(.isHeader)
    }
}

struct NewGameView: View {
    let account: OGSService.AccountIdentity
    @EnvironmentObject private var stackRouter: StackRouter
    @StateObject private var customGameDraft = ChallengeDraft()
    // A mode change can recreate CustomGameForm. Keep the send with
    // the draft for the entire presentation, including a pending reply.
    @StateObject private var customGameRequest = ChallengeRequest()
    @State private var seekGraph = ChallengeScreenSubscription(.seekGraph)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.surroundAllowsRemoteActivity) private var allowsRemoteActivity
    @Environment(\.surroundAllowsLocalPersistence) private var allowsLocalPersistence
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject var nav: NavigationService
    @State var newGameOption: NewGameOption = .quickMatch
    @State var eligibleOpenChallenges = [OGSSeekgraphChallenge]()
    @State private var quickMatchDraft = OGSQuickMatchDraft.ogsDefault
    @State private var realtimeClockPreference = OGSQuickMatchClockPreference.flexible
    @State private var realtimeClocks = Set(
        OGSQuickMatchDraft.ogsDefault.quickMatchSelectedClocks
    )
    @State private var lastPersistedQuickMatchDraft: OGSQuickMatchDraft?
    @State private var hasLoadedQuickMatchDraft = false
    @State private var optimisticLiveEntry: OGSAutomatchEntry?
    @State private var optimisticCorrespondenceEntries =
        [String: OGSAutomatchEntry]()
    @State private var cancellingEntryID: String?
    @State private var quickMatchRequestFailure: QuickMatchRequestFailure?
    @State private var failedQuickMatchStartEntries = [OGSAutomatchEntry]()
    @State private var quickMatchServerNotice: String?
    @State private var correspondenceGameCount = 1
    @State private var quickMatchSubmission = QuickMatchSubmissionState()
    @State private var unconfirmedSearchIDs = Set<String>()
    @State private var reconciliationNoticeGeneration = UUID()

    enum NewGameOption {
        case quickMatch
        case custom
        case openChallenges
    }

    private var serverLiveEntry: OGSAutomatchEntry? {
        ogs.activeLiveAutomatchEntry
    }

    private var activeLiveEntry: OGSAutomatchEntry? {
        serverLiveEntry ?? optimisticLiveEntry
    }

    private var quickMatchIsConnected: Bool {
        !allowsRemoteActivity
            || (ogs.socketStatus == .connected && ogs.isWebsocketAuthenticated)
    }

    private var isSubmittingQuickMatch: Bool {
        quickMatchSubmission.isSubmitting
    }

    private var displayedWaitingGames: Int {
        var pendingIDs = Set<String>()
        if let optimisticLiveEntry,
           ogs.autoMatchEntryById[optimisticLiveEntry.uuid] == nil {
            pendingIDs.insert(optimisticLiveEntry.uuid)
        }
        for uuid in optimisticCorrespondenceEntries.keys
        where ogs.autoMatchEntryById[uuid] == nil {
            pendingIDs.insert(uuid)
        }
        return ogs.waitingGames + pendingIDs.count
    }

    private var activeCorrespondenceSearchCount: Int {
        Set(
            ogs.autoMatchEntryById.values
                .filter(\.isCorrespondence)
                .map(\.uuid)
        )
        .union(optimisticCorrespondenceEntries.keys)
        .count
    }
    
    var newGameOptionsPicker: some View {
        #if targetEnvironment(macCatalyst)
        VStack(spacing: 12) {
            Text("New Game").font(.headline).accessibilityAddTraits(.isHeader)
            Picker("New game option", selection: $newGameOption) {
                Text("Quick Match").tag(NewGameOption.quickMatch)
                Text("Open Challenges").tag(NewGameOption.openChallenges)
                Text("Custom").tag(NewGameOption.custom)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: MacSegmentedWidths.newGame)
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.newGameOptionPicker)
            if displayedWaitingGames > 0 || ogs.pendingRengoGames > 0 {
                HStack(spacing: 18) {
                    if displayedWaitingGames > 0 {
                        NavigationLink(value: StackRoute.waitingGames) {
                            Text(displayedWaitingGames == 1
                                 ? String(localized: "Searching for a game")
                                 : String(localized: "Searching for \(displayedWaitingGames) games"))
                        }
                        .accessibilityHint("Show active searches")
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.quickMatchWaitingBanner)
                    }
                    if ogs.pendingRengoGames > 0 {
                        NavigationLink(value: StackRoute.waitingGames) {
                            Text("\(ogs.pendingRengoGames) pending Rengo games ")
                        }
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.newGameRengoWaiting)
                    }
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.top, 16)
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        #else
        let eligibleRengoChallengesCount = ogs.eligibleOpenChallengeById.values.filter { $0.rengo }.count
        let eligibleOpenChallengesCount = ogs.eligibleOpenChallengeById.count
        
        var openChallengesSubheader = String(localized: "There are currently no open challenges.")
        if eligibleOpenChallengesCount > 0 {
            if eligibleOpenChallengesCount > eligibleRengoChallengesCount {
                let standardCount = eligibleOpenChallengesCount - eligibleRengoChallengesCount
                openChallengesSubheader = String(localized: "There are \(standardCount) open challenges that you can accept to start a game immediately.")
                if eligibleRengoChallengesCount > 0 {
                    openChallengesSubheader = String(localized: "There are \(standardCount) open challenges that you can accept to start a game immediately, and \(eligibleRengoChallengesCount) open rengo game.")
                }
            } else {
                openChallengesSubheader = String(localized: "There are \(eligibleRengoChallengesCount) open rengo games.")
            }
        }
        
        return VStack(spacing: 0) {
            if displayedWaitingGames > 0 {
                Spacer().frame(height: 0.5)
                NavigationLink(value: StackRoute.waitingGames) {
                    HStack(spacing: 4) {
                        Text(
                            displayedWaitingGames == 1
                                ? String(localized: "Searching for a game")
                                : String(localized: "Searching for \(displayedWaitingGames) games")
                        )
                        Image(systemName: "chevron.forward")
                        Spacer()
                        Group {
                            if reduceMotion {
                                Image(systemName: "hourglass")
                            } else {
                                SearchSpinner(tint: .white)
                            }
                        }
                        .accessibilityHidden(true)
                    }
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                }
                .background(Color(.systemIndigo), ignoresSafeAreaEdges: [])
                .padding(.horizontal, -18)
                .accessibilityHint("Show active searches")
                .accessibilityIdentifier(
                    SurroundUITestContract.AccessibilityID.quickMatchWaitingBanner
                )
            }
            if ogs.pendingRengoGames > 0 {
                Spacer().frame(height: 0.5)
                NavigationLink(value: StackRoute.waitingGames) {
                    HStack {
                        HStack(spacing: 4) {
                            Text("\(ogs.pendingRengoGames) pending Rengo games ")
                            Image(systemName: "chevron.forward")
                        }
                        .font(.subheadline)
                        .bold()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundColor(Color.white)
                        Spacer()
                        ProgressView().progressViewStyle(CircularProgressViewStyle(tint: Color.white))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                }
                .background(Color(.systemPurple))
                .padding(.horizontal, -18)
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.newGameRengoWaiting)
            }
            Spacer().frame(height: 10)
            Picker(selection: $newGameOption.animation(reduceMotion ? nil : .default), label: Text("New game option")) {
                Text("Quick match", comment: "NewGameView top Picker").tag(NewGameOption.quickMatch)
                Text("Open (\(eligibleOpenChallengesCount))", comment: "NewGameView top Picker: open games offered by other players").tag(NewGameOption.openChallenges)
                Text("Custom", comment: "NewGameView top Picker").tag(NewGameOption.custom)
            }
            .pickerStyle(SegmentedPickerStyle())
            .accessibilityIdentifier(
                SurroundUITestContract.AccessibilityID.newGameOptionPicker
            )
            switch newGameOption {
            case .quickMatch:
                Spacer().frame(height: 10)
            case .custom:
                Spacer().frame(height: 10)
                Text("Create a game precisely as you want.")
                    .font(.subheadline)
                    .leadingAlignedInScrollView()
                Spacer().frame(height: 10)
            case .openChallenges:
                Spacer().frame(height: 10)
                Text(openChallengesSubheader)
                    .font(.subheadline)
                    .leadingAlignedInScrollView()
                Spacer().frame(height: 10)
            }
        }
        .padding(.horizontal, 18)
        #endif
    }
    
    private var optionsHeader: some View {
        newGameOptionsPicker
            #if !targetEnvironment(macCatalyst)
            .background(Color(.systemGray6).shadow(radius: 2))
            #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            if newGameOption == .quickMatch {
                QuickMatchForm(
                    draft: $quickMatchDraft,
                    realtimeClockPreference: $realtimeClockPreference,
                    realtimeClocks: $realtimeClocks,
                    correspondenceGameCount: $correspondenceGameCount,
                    activeCorrespondenceSearchCount: activeCorrespondenceSearchCount,
                    isSubmitting: isSubmittingQuickMatch,
                    eligibleOpenChallenges: eligibleOpenChallenges,
                    allowsRemoteActivity: allowsRemoteActivity,
                    activeLiveEntry: activeLiveEntry,
                    cancellingEntryID: cancellingEntryID,
                    isConnected: quickMatchIsConnected,
                    // Matches the submission guard in `submitQuickMatches`,
                    // which also refuses a live request while the restore is
                    // in flight regardless of `allowsRemoteActivity`.
                    isRestoringSearches: ogs.isReconcilingAutomatches,
                    serverNotice: quickMatchServerNotice,
                    onFind: submitQuickMatch,
                    onCancel: cancelQuickMatch,
                    onShowOpenChallenges: {
                        newGameOption = .openChallenges
                    },
                    header: newGameOptionsPicker
                )
            } else if newGameOption == .custom {
                optionsHeader
                    .disabled(customGameRequest.isPending)
                CustomGameForm(draft: customGameDraft, creationRequest: customGameRequest, onChooseOpponent: {
                    stackRouter.openOpponentPicker(for: customGameDraft)
                })
            } else {
                OpenChallengesForm(header: optionsHeader, eligibleOpenChallenges: eligibleOpenChallenges)
                #if targetEnvironment(macCatalyst)
                MacSheetFooter {} actions: {
                    Button("Done") { nav.home.showingNewGameView = false }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.newGameClose)
                }
                #endif
            }
        }
        .overlay(alignment: .bottom) {
            #if DEBUG && MAIN_APP
            if SurroundUITestContract.isEnabled {
                Text(verbatim: "New game")
                    .foregroundStyle(.clear)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier(
                        SurroundUITestContract.AccessibilityID.screenNewGame
                    )
            }
            #endif
        }
        .onAppear {
            loadQuickMatchDraftIfNecessary()
            #if DEBUG && MAIN_APP
            if OGSService.previewIntroEnabled && !allowsRemoteActivity && !OGSService.previewSheetStarted {
                OGSService.previewSheetStarted = true
                OGSService.previewMark("Ready")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.65) {
                    if !allowsRemoteActivity { submitQuickMatch() }
                }
            }
            #endif
            if allowsRemoteActivity {
                seekGraph.appear(using: ogs, in: stackRouter)
            }
        }
        .onDisappear {
            seekGraph.disappear()
        }
        .onReceive(ogs.$eligibleOpenChallengeById) { eligibleOpenChallengesById in
            self.eligibleOpenChallenges = Array(
                eligibleOpenChallengesById.values.sorted(
                    by: { ($0.challenger?.username ?? "") < ($1.challenger?.username ?? "") }
                )
            )
        }
        .onChange(of: quickMatchDraft) { _, draft in
            persistQuickMatchDraftIfNecessary(draft)
        }
        .onReceive(ogs.automatchLifecycleEvents) { event in
            handleAutomatchLifecycleEvent(event)
        }
        .alert(item: $quickMatchRequestFailure) { failure in
            switch failure.operation {
            case .start:
                return Alert(
                    title: Text("Couldn’t start the search"),
                    message: Text(quickMatchStartFailureMessage),
                    primaryButton: .default(
                        Text(failedQuickMatchStartEntries.count > 1
                            ? String(localized: "Retry failed searches")
                            : String(localized: "Retry"))
                    ) {
                        retryQuickMatchStart(failure.entry)
                    },
                    secondaryButton: .cancel(Text("Close")) {
                        failedQuickMatchStartEntries.removeAll()
                    }
                )
            case .cancel, .cancelTimedOut:
                return Alert(
                    title: Text("Couldn’t cancel the search"),
                    message: Text("OGS did not confirm the cancellation. The search is still shown so you can try again."),
                    primaryButton: .default(Text("Retry")) {
                        retryCancellation(failure)
                    },
                    secondaryButton: .cancel()
                )
            }
        }
    }

    private func loadQuickMatchDraftIfNecessary() {
        guard !hasLoadedQuickMatchDraft else { return }
        let draft = allowsLocalPersistence
            ? ogs.preferences.loadQuickMatchDraft()
            : OGSQuickMatchDraft.ogsDefault
        quickMatchDraft = draft
        lastPersistedQuickMatchDraft = draft
        hasLoadedQuickMatchDraft = true
    }

    private func persistQuickMatchDraftIfNecessary(
        _ draft: OGSQuickMatchDraft
    ) {
        guard account == ogs.accountIdentity, hasLoadedQuickMatchDraft,
              allowsLocalPersistence,
              lastPersistedQuickMatchDraft != draft else {
            return
        }
        ogs.preferences[.lastQuickMatchDraft] = draft
        lastPersistedQuickMatchDraft = draft
    }

    private func submitQuickMatch() {
        guard quickMatchDraft.quickMatchIsValid else { return }
        let count = quickMatchDraft.quickMatchIsCorrespondenceOnly
            ? min(max(correspondenceGameCount, 1), 10)
            : 1
        submitQuickMatches(
            entries: (0..<count).map { _ in quickMatchDraft.makeAutomatchEntry() }
        )
    }

    private func gameFound() -> (Int) -> Void {
        let open = nav.openerForLiveMatch { [openWindow] id in
            guard AppWindowCoordinator.supportsGameWindows else { return false }
            AppWindowCoordinator.shared.show(id, using: openWindow)
            return true
        }
        return { [weak nav, weak ogs, account] gameID in
            guard ogs?.accountIdentity == account, open(gameID) else { return }
            nav?.announce(.init(
                .gameStarted(gameID),
                audience: .anyWindow,
                speech: String(localized: "Game found")
            ))
        }
    }

    private func submitQuickMatches(
        entries: [OGSAutomatchEntry],
        retryingFailedEntries: Bool = false
    ) {
        guard account == ogs.accountIdentity, !entries.isEmpty else { return }
        if entries.contains(where: { !$0.isCorrespondence }),
           ogs.isReconcilingAutomatches || activeLiveEntry != nil {
            return
        }

        // Register the whole batch before the first send: one fast echo must
        // not release Find while another member is still being submitted.
        guard quickMatchSubmission.begin(
            entryIDs: entries.map(\.uuid),
            retryingFailedEntries: retryingFailedEntries
        ) else { return }

        var submittedEntries = [OGSAutomatchEntry]()
        var failedEntries = [OGSAutomatchEntry]()
        for entry in entries {
            if allowsRemoteActivity && !ogs.findAutomatch(entry: entry, found: entry.isCorrespondence ? nil : gameFound()) {
                quickMatchSubmission.finish(uuid: entry.uuid)
                failedEntries.append(entry)
                continue
            }

            if entry.isCorrespondence {
                optimisticCorrespondenceEntries[entry.uuid] = entry
            } else {
                optimisticLiveEntry = entry
                #if DEBUG && MAIN_APP
                if OGSService.previewIntroEnabled && !allowsRemoteActivity {
                    OGSService.previewMark("Searching")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.80) {
                        OGSService.finishPreview()
                    }
                }
                #endif
            }
            submittedEntries.append(entry)
            if !allowsRemoteActivity && !SurroundUITestContract.holdsQuickMatchAcknowledgements {
                // Offline previews have no server acknowledgement to await.
                quickMatchSubmission.finish(uuid: entry.uuid)
            }
        }

        if allowsLocalPersistence, let lastEntry = submittedEntries.last {
            ogs.preferences[.lastQuickMatchDraft] = quickMatchDraft
            ogs.preferences[.lastAutomatchEntry] = lastEntry
            lastPersistedQuickMatchDraft = quickMatchDraft
        }

        failedQuickMatchStartEntries = failedEntries
        if let firstFailure = failedEntries.first {
            quickMatchRequestFailure = QuickMatchRequestFailure(
                operation: .start,
                entry: firstFailure
            )
        }

        guard !submittedEntries.isEmpty else { return }
        quickMatchServerNotice = nil
        unconfirmedSearchIDs.removeAll()
        reconciliationNoticeGeneration = UUID()
        let announcement: String
        if submittedEntries.allSatisfy(\.isCorrespondence) {
            announcement = submittedEntries.count == 1
                ? String(
                    localized: "Searching for a correspondence game",
                    comment: "Accessibility announcement after starting a correspondence Quick Match search"
                )
                : String(
                    localized: "Searching for \(submittedEntries.count) correspondence games",
                    comment: "Accessibility announcement after starting multiple correspondence Quick Match searches"
                )
        } else {
            announcement = String(localized: "Searching for a game")
        }
        nav.announce(.init(
            .quickMatchStarted(submittedEntries.map(\.uuid)),
            audience: .anyWindow,
            speech: announcement
        ))
    }

    private func retryQuickMatchStart(_ entry: OGSAutomatchEntry) {
        // Keep every failed UUID, but never retry batch members OGS already
        // accepted. A partial retry replaces this list with its remaining
        // failures, so repeated retries cannot duplicate successful searches.
        let entries = failedQuickMatchStartEntries.isEmpty
            ? [entry]
            : failedQuickMatchStartEntries
        failedQuickMatchStartEntries.removeAll()
        quickMatchRequestFailure = nil
        DispatchQueue.main.async {
            // These UUIDs were never sent. They may be retried while other
            // members of the original batch are awaiting acknowledgement.
            submitQuickMatches(entries: entries, retryingFailedEntries: true)
        }
    }

    private var quickMatchStartFailureMessage: String {
        let failedCount = failedQuickMatchStartEntries.count
        guard failedCount > 1 else {
            return String(localized: "The request could not be sent to OGS. Check your connection and try again.")
        }
        return String(
            localized: "\(failedCount) search requests could not be sent to OGS. Check your connection and try again. Searches that already started will continue."
        )
    }

    private func cancelQuickMatch(_ entry: OGSAutomatchEntry) {
        guard account == ogs.accountIdentity, cancellingEntryID == nil else { return }
        if allowsRemoteActivity && !ogs.cancelAutomatch(entry: entry) {
            quickMatchRequestFailure = QuickMatchRequestFailure(
                operation: .cancel,
                entry: entry
            )
            return
        }

        cancellingEntryID = entry.uuid
        if !allowsRemoteActivity {
            finishCancellation(uuid: entry.uuid)
            return
        }

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, account == ogs.accountIdentity, cancellingEntryID == entry.uuid else { return }
            cancellingEntryID = nil
            quickMatchRequestFailure = QuickMatchRequestFailure(
                operation: .cancelTimedOut,
                entry: entry
            )
        }
    }

    private func finishCancellation(uuid: String) {
        if optimisticLiveEntry?.uuid == uuid {
            optimisticLiveEntry = nil
        }
        optimisticCorrespondenceEntries.removeValue(forKey: uuid)
        if cancellingEntryID == uuid {
            cancellingEntryID = nil
        }
        quickMatchRequestFailure = quickMatchRequestFailure?
            .retainedAfterCancellationTerminal(uuid: uuid)
    }

    private func retryCancellation(_ failure: QuickMatchRequestFailure) {
        var activeEntryIDs = Set(ogs.autoMatchEntryById.keys)
        if let optimisticLiveEntry {
            activeEntryIDs.insert(optimisticLiveEntry.uuid)
        }
        activeEntryIDs.formUnion(optimisticCorrespondenceEntries.keys)
        guard failure.canRetryCancellation(
            activeEntryIDs: activeEntryIDs
        ) else {
            quickMatchRequestFailure = nil
            return
        }
        cancelQuickMatch(failure.entry)
    }

    private func handleAutomatchLifecycleEvent(
        _ event: OGSAutomatchLifecycleEvent
    ) {
        guard account == ogs.accountIdentity else { return }
        quickMatchSubmission.handle(event.kind)
        switch event.kind {
        case .entry:
            // Keep the local copy until a terminal event so the searching UI
            // cannot briefly unlock while reconnecting and replaying the list.
            break
        case .started(let uuid, _, _):
            finishCancellation(uuid: uuid)
        case .cancelled(let uuid, let removedCount):
            if let uuid {
                finishCancellation(uuid: uuid)
                nav.announce(.init(
                    .quickMatchCancelled(uuid),
                    audience: .anyWindow,
                    speech: String(
                        localized: "Search cancelled",
                        comment: "Accessibility announcement after cancelling a Quick Match search"
                    )
                ))
            } else {
                optimisticLiveEntry = nil
                optimisticCorrespondenceEntries.removeAll()
                cancellingEntryID = nil
                quickMatchRequestFailure = quickMatchRequestFailure?
                    .retainedAfterCancellationTerminal(uuid: nil)
                let notice = removedCount == 1
                    ? String(localized: "Your search ended before a game was found. Your settings are unchanged, so you can search again.")
                    : String(localized: "Your active searches ended before games were found. Your settings are unchanged, so you can search again.")
                quickMatchServerNotice = notice
                nav.announce(.init(.quickMatchSearchesEnded, audience: .anyWindow, speech: notice))
            }
        case .notFoundAfterReconciliation(let uuid):
            finishCancellation(uuid: uuid)
            unconfirmedSearchIDs.insert(uuid)
            let generation = UUID()
            reconciliationNoticeGeneration = generation
            // A list replay can retire several batch members together. Show
            // one total instead of overwriting a singular notice for each UUID.
            DispatchQueue.main.async {
                guard account == ogs.accountIdentity, reconciliationNoticeGeneration == generation else { return }
                let count = unconfirmedSearchIDs.count
                let notice = count == 1
                    ? String(localized: "OGS did not confirm this search. Your settings are unchanged, so you can search again.")
                    : String(localized: "OGS did not confirm \(count) searches. Your settings are unchanged, so you can search again.")
                quickMatchServerNotice = notice
                nav.announce(.init(
                    .quickMatchNotConfirmed(unconfirmedSearchIDs),
                    audience: .anyWindow,
                    speech: notice
                ))
            }
        }
    }
}

#if DEBUG
private func newGamePreview(
    option: NewGameView.NewGameOption
) -> some View {
    let openChallenge = OGSChallengeSampleData.sampleOpenChallenge
    let rengoChallenge = OGSChallengeSampleData.sampleRengoChallenge
    let ogs = OGSService.previewInstance(
        user: OGSUser(
            username: "HongAnhKhoa",
            id: 314459,
            ranking: 27
        ),
        eligibleOpenChallenges: [
            openChallenge,
            rengoChallenge,
        ],
        openChallengesSent: [
            openChallenge,
        ],
        cachedUsers: [
            OGSUser(
                username: "hakhoa4",
                id: 1769
            ),
            OGSUser(
                username: "honganhkhoa",
                id: 1526
            ),
        ]
    )
    return AppNavigationStack {
        NewGameView(account: ogs.accountIdentity, newGameOption: option)
            .navigationTitle("New game")
            .navigationBarTitleDisplayMode(.inline)
    }
    .environmentObject(ogs)
    .environmentObject(NavigationService())
    .environment(\.surroundAllowsRemoteActivity, false)
    .environment(\.surroundAllowsLocalPersistence, false)
}

#Preview("New game — Quick match") {
    newGamePreview(option: .quickMatch)
}

#Preview("New game — Custom game") {
    newGamePreview(option: .custom)
}

#Preview("New game — Open challenges") {
    newGamePreview(option: .openChallenges)
}
#endif
