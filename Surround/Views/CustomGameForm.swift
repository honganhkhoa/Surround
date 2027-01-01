//
//  CustomGameForm.swift
//  Surround
//

import SwiftUI
import URLImage
import Combine

struct CustomGameForm: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject var nav: NavigationService
    @EnvironmentObject private var stackRouter: StackRouter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    
    enum Mode {
        case createChallenge
        case rematch
        case createPreferredSetting
        case editPreferredSetting(original: OGSChallengeTemplate)
    }
    
    static var defaultChallengeTemplate: OGSChallengeTemplate {
        ChallengeDraft.defaultChallengeTemplate
    }

    let mode: Mode
    private let onChallengeCreated: (() -> Void)?
    private let onChooseOpponent: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var previewHeight: CGFloat = 0
    @StateObject private var draft: ChallengeDraft
    @StateObject private var creationRequest: ChallengeRequest
    #if targetEnvironment(macCatalyst)
    @FocusState private var editingName: Bool
    #endif

    init(
        initialChallenge: OGSChallengeTemplate? = nil,
        mode: Mode = .createChallenge,
        onChallengeCreated: (() -> Void)? = nil,
        draft: ChallengeDraft? = nil,
        creationRequest: ChallengeRequest? = nil,
        onChooseOpponent: (() -> Void)? = nil
    ) {
        self.mode = mode
        self.onChallengeCreated = onChallengeCreated
        self.onChooseOpponent = onChooseOpponent
        _draft = StateObject(wrappedValue: draft ?? ChallengeDraft(initialChallenge: initialChallenge))
        _creationRequest = StateObject(wrappedValue: creationRequest ?? ChallengeRequest())
    }

    func revertToStandardTimeSetting() {
        withAnimation(reduceMotion ? nil : .default) {
            draft.revertToStandardClock()
        }
    }

    var rankRestrictionRange: ClosedRange<Int> {
        return 5...38
    }
    
    private func handicapValue(_ handicap: Int) -> String {
        handicap == -1
            ? String(localized: "Automatic", comment: "NewGameView handicap selection, automatic handicap")
            : handicap == 0
            ? String(localized: "No handicap", comment: "NewGameView handicap seletion, no handicap")
            : String(localized: "\(handicap) Stones", comment: "NewGameView handicap selection - vary for plural")
    }

    private func handicapAttributedLabel(handicap: Int) -> AttributedString {
        var label = AttributedString(String(localized: "Handicap: "))
        label.font = .subheadline.bold()
        var valueAttributedString = AttributedString(handicapValue(handicap))
        valueAttributedString.font = .subheadline
        label.append(valueAttributedString)
        return label
    }
    
    var opponentRankOptions: some View {
        Group {
            Toggle(isOn: $draft.rankRestricted.animation(reduceMotion ? nil : .default)) {
                Text("Restrict opponent rank")
                    .font(.subheadline)
            }
            if draft.rankRestricted {
                GameSettingStepper(
                    Text("Minimum opponent rank"), value: $draft.minRank, in: rankRestrictionRange,
                    reading: Text(verbatim: RankUtils.formattedRank(Double(draft.minRank), longFormat: true))
                ) {
                    Text("From **\(RankUtils.formattedRank(Double(draft.minRank), longFormat: true))**", comment: "Custom game rank restriction")
                        .font(.subheadline)
                }
                GameSettingStepper(
                    Text("Maximum opponent rank"), value: $draft.maxRank, in: rankRestrictionRange,
                    reading: Text(verbatim: RankUtils.formattedRank(Double(draft.maxRank), longFormat: true))
                ) {
                    Text("To **\(RankUtils.formattedRank(Double(draft.maxRank), longFormat: true))**", comment: "Custom game rank restriction")
                        .font(.subheadline)
                }
                #if targetEnvironment(macCatalyst)
                .id(OpponentField.ranks)
                #endif
            }
        }
    }
    
    var opponentOptions: some View {
        GroupBox(label: Text("Opponent")) {
            if !isPreferredSettingMode {
                if !isRematchMode {
                    Picker(selection: $draft.isOpen.animation(reduceMotion ? nil : .default), label: Text("Is open")) {
                        Text("Open", comment: "Opponent section of NewGameView, 'Open' here means anyone").tag(true)
                        Text("vs. Friend", comment: "Opponent section of NewGameView").tag(false)
                    }.pickerStyle(SegmentedPickerStyle())
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.customGameOpponentMode)
                }
                if draft.isOpen && !isRematchMode {
                    Text("Create and show a challenge publicly, then wait for other players to accept.")
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
                    Divider()
                    opponentRankOptions
                } else {
                    Text("Send a challenge directly to a friend (or a specific player) so they can accept to start a game.")
                        .font(.subheadline)
                        .leadingAlignedInScrollView()
                    Spacer().frame(height: 10)
                    Divider()
                    if isRematchMode {
                        selectedOpponentRow
                            .accessibilityIdentifier(
                                SurroundUITestContract.AccessibilityID
                                    .gameRematchOpponent
                            )
                    } else if let onChooseOpponent {
                        Button(action: onChooseOpponent) {
                            selectedOpponentRow
                        }
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.customGameOpponent)
                    } else {
                        Button {
                            stackRouter.openOpponentPicker(for: draft)
                        } label: {
                            selectedOpponentRow
                        }
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.customGameOpponent)
                    }
                }
                Divider()
            } else {
                opponentRankOptions
            }
            #if targetEnvironment(macCatalyst)
            let handicapLayout = AnyLayout(HStackLayout(spacing: 12))
            #else
            let handicapLayout = AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            #endif
            handicapLayout {
                Toggle(isOn: Binding(
                    get: { draft.handicap == -1 },
                    set: { draft.handicap = $0 ? -1 : 0 }
                )) {
                    Text("Automatically decide handicap").font(.subheadline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if draft.handicap >= 0 {
                    GameSettingStepper(
                        Text("Handicap"), value: $draft.handicap, in: 0...(draft.isRanked ? 9 : 36),
                        reading: Text(verbatim: handicapValue(draft.handicap))
                    ) {
                        Text(handicapAttributedLabel(handicap: draft.handicap))
                    }
                }
            }
            if draft.handicap < 0 {
                (Text("**Automatic** setting will determine the number of handicap stones based on your and your opponent's rank."))
                    .font(.caption)
                    .leadingAlignedInScrollView()
            }
            Divider()
            Toggle(isOn: $draft.automaticColor) {
                Text("Automatically assign stone colors").font(.subheadline)
                    .leadingAlignedInScrollView()
            }
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.customGameAutoColor)
            if !draft.automaticColor {
                #if targetEnvironment(macCatalyst)
                let colorLayout = AnyLayout(HStackLayout(spacing: 12))
                #else
                let colorLayout = AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                #endif
                colorLayout {
                    Text("Your color")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityHidden(true)
                    Picker(selection: $draft.yourColor, label: Text("Your color")) {
                        Text("Black").tag(StoneColor.black as StoneColor?)
                        Text("White").tag(StoneColor.white as StoneColor?)
                        Text("Random", comment: "Stone color assigned at random, without using the players’ ranks")
                            .tag(nil as StoneColor?)
                    }
                    .pickerStyle(.segmented)
                    #if targetEnvironment(macCatalyst)
                    .labelsHidden()
                    .frame(maxWidth: MacSegmentedWidths.stoneColor)
                    #endif
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.customGameColor)
                }
                #if targetEnvironment(macCatalyst)
                .padding(.bottom, 4)
                .id(OpponentField.color)
                #endif
            } else {
                (Text("**Automatic** setting will either assign white to the stronger player, or just assign randomly."))
                    .font(.caption)
                    .leadingAlignedInScrollView()
            }
        }
        .onChange(of: draft.maxRank) { _, newValue in
            draft.minRank = min(draft.minRank, newValue)
        }
        .onChange(of: draft.minRank) { _, newValue in
            draft.maxRank = max(draft.maxRank, newValue)
        }
    }

    var selectedOpponentRow: some View {
        HStack {
            if let opponent = draft.opponent, let opponentIconURL = opponent.iconURL(ofSize: 64) {
                URLImage(url: opponentIconURL) { $0.resizable() }
                    .frame(width: 64, height: 64)
                    .background(Color.gray)
                    .cornerRadius(10)
            } else {
                Image(systemName: "person.crop.square")
                    .font(.system(size: 64))
                    .frame(width: 64, height: 64)
                    .cornerRadius(10)
            }
            if let opponent = draft.opponent {
                VStack(alignment: .leading) {
                    Text(verbatim: opponent.username).bold()
                    if !Setting(.hidesRank).wrappedValue {
                        Text(verbatim: "[\(opponent.formattedRank)]").font(.subheadline)
                    }
                }
                .foregroundColor(opponent.nameLabelColor)
            } else {
                HStack(spacing: 4) {
                    Text("Select your opponent ")
                    Image(systemName: "chevron.forward")
                }
                .font(.subheadline)
                .bold()
            }
            Spacer()
        }
    }
    
    private func boardSizeControl(_ title: Text, _ dimension: ChallengeDraft.Dimension) -> some View {
        let standard = draft.standardBoardSize
        let sizes = ChallengeDraft.standardSizes
        let value = Binding<Int>(
            get: {
                let length = draft.length(dimension)
                return standard ? (sizes.firstIndex(of: length) ?? sizes.count - 1) : length
            },
            set: { draft.setSizeStep($0, for: dimension, standard: standard) }
        )
        let reading = Text(verbatim: String(draft.length(dimension)))
        return VStack(alignment: .leading, spacing: 0) {
            title.font(.subheadline).bold()
            GameSettingStepper(title, value: value, in: standard ? 0...(sizes.count - 1) : ChallengeDraft.customSizes,
                               reading: reading) {
                reading
            }
        }
    }

    var boardSizeOptions: some View {
        GroupBox(label: Text("Board size")) {
            Picker(selection: $draft.standardBoardSize.animation(reduceMotion ? nil : .default), label: Text("Standard board size")) {
                Text("Standard size", comment: "refers to standard board sizes").tag(true)
                Text("Custom size", comment: "refers to custom board sizes").tag(false)
            }
            .pickerStyle(SegmentedPickerStyle())
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.customGameBoardSize)
            .disabled(draft.isRanked)
            let fields = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10))
                : AnyLayout(HStackLayout(spacing: 14))
            fields {
                BoardView(boardPosition: BoardPosition(width: draft.boardWidth, height: draft.boardHeight))
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 144)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 10) {
                    boardSizeControl(Text("Width"), .width)
                    Divider()
                    boardSizeControl(Text("Height"), .height)
                }
                .frame(maxWidth: 260)
            }
            .frame(maxWidth: .infinity)
            if draft.isRanked {
                (Text("**Custom** board sizes are not available in **ranked** games."))
                    .font(.caption)
                    .leadingAlignedInScrollView()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
    
    var gameSpeedOptions: some View {
        GroupBox(label: Text("Game speed")) {
            Picker(selection: $draft.timeControlSpeed.animation(reduceMotion ? nil : .default), label: Text("Game speed")) {
                Text("Live").tag(TimeControlSpeed.live)
                Text("Correspondence").tag(TimeControlSpeed.correspondence)
            }
            .pickerStyle(SegmentedPickerStyle())
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.customGameSpeed)
            if draft.timeControlSpeed == .live {
                Toggle(isOn: $draft.isBlitz) {
                    Text("Blitz").font(.subheadline)
                }
            } else if draft.timeControlSpeed == .correspondence {
                Toggle(isOn: $draft.pauseOnWeekend) {
                    Text("Pause on weekend").font(.subheadline)
                }
            }
            Divider()
            Text("**\(draft.finalTimeControl.systemName):** \(draft.finalTimeControl.system.descriptionText)")
                .font(.subheadline)
                .leadingAlignedInScrollView()
            Spacer().frame(height: 10)
            if let estimate = draft.differentEstimatedSpeed {
                GameSpeedEstimate(speed: estimate)
                Spacer().frame(height: 10)
            }
            if draft.finalTimeControl.system != draft.finalTimeControlSpeed.defaultTimeOptions[0] {
                Button(action: revertToStandardTimeSetting) {
                    Text("Revert to standard time setting.")
                        .font(.subheadline).bold()
                        .leadingAlignedInScrollView()
                }
            }
            Spacer().frame(height: 10)
            AppNavigationLink(
                destination: TimeSystemPickerView(draft: draft)
            ) {
                HStack(spacing: 4) {
                    Text("Advanced time settings")
                    Image(systemName: "chevron.forward")
                }
                .font(.subheadline).bold()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    
    var rulesOptions: some View {
        GroupBox(label: Text("Rules")) {
            HStack {
                Text("Rules set: ")
                    .font(.subheadline).padding(.vertical, 10)
                if draft.rulesSet == .japanese || draft.rulesSet == .chinese {
                    Picker(selection: $draft.rulesSet, label: Text("Rule set")) {
                        Text("Japanese").tag(OGSRule.japanese)
                        Text("Chinese").tag(OGSRule.chinese)
                    }.pickerStyle(SegmentedPickerStyle())
                } else {
                    AppNavigationLink(
                        destination: RulesPickerView(draft: draft)
                    ) {
                        HStack(spacing: 4) {
                            Text(verbatim: "\(draft.rulesSet.fullName) ").bold()
                            Image(systemName: "chevron.forward")
                        }
                        .font(.subheadline)
                    }
                }
                Spacer()
            }
            if draft.handicap < 0 {
                Text("OGS sets komi when the handicap is automatic.")
                    .font(.subheadline)
                    .leadingAlignedInScrollView()
            } else if draft.standardKomi {
                Text("**Standard** komi: **\(draft.komi, specifier: "%.1f")**")
                    .font(.subheadline)
                    .leadingAlignedInScrollView()
            } else {
                Text("**Custom** komi: **\(draft.komi, specifier: "%.1f")**")
                    .font(.subheadline)
                    .leadingAlignedInScrollView()
            }
            Spacer().frame(height: 10)
            AppNavigationLink(
                destination: RulesPickerView(draft: draft)
            ) {
                HStack(spacing: 4) {
                    Text("Advanced rules settings")
                    Image(systemName: "chevron.forward")
                }
                .font(.subheadline).bold()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    
    var gameTypeOptions: some View {
        GroupBox(label: Text("Game type")) {
            Toggle(isOn: $draft.isRanked.animation(reduceMotion ? nil : .default)) {
                Text("Ranked").font(.subheadline)
            }
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.customGameRanked)
            Toggle(isOn: $draft.isPrivate) {
                Text("Private").font(.subheadline)
            }
            .disabled(draft.isRanked)
            (Text("Disable the **ranked** option above if you don't want the result to count towards your rating. **Ranked** games cannot be **private** and have fewer customizing options."))
                .font(.caption)
                .leadingAlignedInScrollView()
        }
    }
    
    var otherOptions: some View {
        GroupBox(label: Text("Others", comment: "NewGameView, title for `Others` section")) {
            Spacer().frame(height: 10)
            HStack {
                Text("Game name:")
                    .font(.subheadline)
                TextField(defaultGameName, text: $draft.gameName)
                    #if targetEnvironment(macCatalyst)
                    .focused($editingName)
                    #endif
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.customGameName)
                    .submitLabel(.done)
                    .textFieldStyle(.roundedBorder)
                    .font(.subheadline)
                    .onSubmit {
                        if draft.gameName.count == 0 {
                            draft.gameName = defaultGameName
                        }
                    }
            }
            Toggle(isOn: $draft.analysisDisabled) {
                Text("Disable analysis").font(.subheadline)
            }
            (Text("**Analysis mode** allows you and your opponent to test out variations during the game. It's like a separate virtual board where you can try things out."))
                .font(.caption)
                .leadingAlignedInScrollView()
        }
    }

    var createButtonDisabled: Bool {
        return !draft.isOpen && draft.opponent == nil
    }
    
    var isPreferredSettingMode: Bool { !isChallengeCreationMode }

    var isChallengeCreationMode: Bool {
        switch mode {
        case .createChallenge, .rematch:
            true
        case .createPreferredSetting, .editPreferredSetting:
            false
        }
    }

    var isRematchMode: Bool {
        if case .rematch = mode {
            return true
        }
        return false
    }
    
    @State private var saveSettingCancellable: AnyCancellable?

    var actionButton: some View {
        VStack(alignment: .leading) {
            if creationRequest.isPending {
                Spacer().frame(height: 15)
                ProgressView()
            } else {
                if isChallengeCreationMode {
                    MainActionButton(
                        label: isRematchMode
                            ? String(localized: "Send challenge")
                            : String(localized: "Create challenge"),
                        disabled: createButtonDisabled,
                        action: createChallenge
                    )
                }
                if !draft.isOpen && draft.opponent == nil {
                    Text("You need to choose an opponent or make the challenge open.")
                        .font(.caption)
                        .leadingAlignedInScrollView()
                }
            }
            Spacer().frame(height: 15)
        }
    }
    
    func createChallenge() {
        guard !createButtonDisabled else { return }
        let presentation = nav.home.newGamePresentation
        creationRequest.perform(
            using: ogs, failure: .challenge,
            ogs.sendChallenge(opponent: draft.isOpen ? nil : draft.opponent, challenge: draft.challenge)
        ) { _ in
            if let onChallengeCreated {
                onChallengeCreated()
            } else if isRematchMode {
                dismiss()
            } else {
                nav.home.dismissGameSetup(presentation)
            }
        }
    }

    private func savePreferredSetting() {
        guard saveSettingCancellable == nil else { return }
        let request: AnyPublisher<Void, Error>
        switch mode {
        case .editPreferredSetting(let original):
            request = ogs.replacePreferredGameSetting(oldChallenge: original, newChallenge: draft.challenge)
        case .createPreferredSetting:
            request = ogs.addPreferredGameSetting(challenge: draft.challenge)
        case .createChallenge, .rematch:
            return
        }
        // An immediate failure or a no-op save may complete during sink.
        // Store the subscription before the view handles that result.
        saveSettingCancellable = request.receive(on: DispatchQueue.main)
            .sink(receiveCompletion: { completion in
                saveSettingCancellable = nil
                if case .failure(let error) = completion { creationRequest.problem = .setting(error) }
            }, receiveValue: { _ in
                dismiss()
            })
    }

    @ViewBuilder
    var previewSection: some View {
        ChallengeCell(challenge: draft.challenge, hidePlayerDetails: isPreferredSettingMode)
            .padding()
            .background(
                Color(
                    colorScheme == .light ? UIColor.systemBackground : UIColor.systemGray5
                )
                .cornerRadius(8)
                .shadow(radius: 2)
            )
    }

    #if targetEnvironment(macCatalyst)
    private enum OpponentField: Hashable { case ranks, color }
    #endif

    private func scrollContent(width: CGFloat) -> some View {
        // Keep both groups mounted when a window crosses the two-column width.
        let boardAndClock = width >= 680 && dynamicTypeSize <= .xLarge
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        return VStack(alignment: .leading, spacing: 12) {
            gameTypeOptions
            opponentOptions
            boardAndClock {
                boardSizeOptions.frame(maxWidth: .infinity)
                gameSpeedOptions.frame(maxWidth: .infinity)
            }
            rulesOptions
            otherOptions
            #if !targetEnvironment(macCatalyst)
            actionButton
            #endif
            if !isPreferredSettingMode {
                previewSection
            }
            // Workaround for an issue on iOS 14.5 where the NavigationLink pops out by itself.
            // https://developer.apple.com/forums/thread/677333#672042022
            AppNavigationLink(destination: EmptyView()) {
                EmptyView()
            }
        }
        #if targetEnvironment(macCatalyst)
        .groupBoxStyle(MacGameSetupGroupStyle())
        #endif
        .frame(maxWidth: 720)
        .padding()
        .frame(maxWidth: .infinity)
    }

    #if targetEnvironment(macCatalyst)
    private var macSubmitTitle: LocalizedStringKey {
        if isPreferredSettingMode { return "Save" }
        return isRematchMode || !draft.isOpen ? "Send challenge" : "Create challenge"
    }

    private var macActions: some View {
        let submitting = creationRequest.isPending || saveSettingCancellable != nil
        let inNewGame = isChallengeCreationMode && !isRematchMode && onChallengeCreated == nil
        return MacSheetFooter {
            if submitting {
                ProgressView().controlSize(.small)
            } else if createButtonDisabled {
                Text("You need to choose an opponent or make the challenge open.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } actions: {
            Button("Cancel") {
                if inNewGame { nav.home.showingNewGameView = false } else { dismiss() }
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier(inNewGame ? SurroundUITestContract.AccessibilityID.newGameClose : "customGame.cancel")
            Button(macSubmitTitle) {
                guard !submitting, !createButtonDisabled else { return }
                if isPreferredSettingMode {
                    savePreferredSetting()
                } else {
                    createChallenge()
                }
            }
            .disabled(createButtonDisabled)
            .buttonStyle(.borderedProminent)
            // A profile's Challenge page is pushed in the main window.
            // Limit Return to a sheet, outside the game-name editor.
            .keyboardShortcut(editingName || onChallengeCreated != nil ? nil : .defaultAction)
            .accessibilityIdentifier("customGame.submit")
        }
        .disabled(submitting)
    }
    #endif

    private var preferredPreview: some View {
        previewSection
            .frame(maxWidth: 720)
            .padding()
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(.systemGray6).shadow(radius: 2))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                previewHeight = $0
            }
    }

    private func formScrollView(width: CGFloat, pinned: Bool) -> some View {
        let form = ScrollView {
            if isPreferredSettingMode && !pinned { preferredPreview }
            scrollContent(width: width)
        }
        .disabled(saveSettingCancellable != nil || creationRequest.isPending)
        .scrollDismissesKeyboard(.interactively)

        #if targetEnvironment(macCatalyst)
        return ScrollViewReader { proxy in
            form
                // A sheet can be shorter than the expanded opponent group.
                // Without an anchor, leave an already visible field in place.
                .onChange(of: draft.rankRestricted) { _, limited in
                    if limited { proxy.scrollTo(OpponentField.ranks) }
                }
                .onChange(of: draft.automaticColor) { _, automatic in
                    if !automatic { proxy.scrollTo(OpponentField.color) }
                }
        }
        #else
        return form
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { viewport in
                // Long names, warning lists and large text can fill a short
                // window. Let the summary scroll before it crowds out the form.
                let pinned = isPreferredSettingMode && previewHeight <= viewport.size.height * 0.4
                VStack(spacing: 0) {
                    if pinned { preferredPreview }
                    formScrollView(width: viewport.size.width, pinned: pinned)
                }
            }
            #if targetEnvironment(macCatalyst)
            macActions
            #endif
        }
        .gameSetupProblem($creationRequest.problem)
        .appReviewPresentationBlocked(creationRequest.isPending || saveSettingCancellable != nil)
        .onAppear {
            if stackRouter.tabRoot == nil { stackRouter.formDraft = draft }
            if !isPreferredSettingMode {
                draft.challenger = ogs.user
            }
        }
        #if !targetEnvironment(macCatalyst)
        .toolbar {
            if isPreferredSettingMode {
                ToolbarItem(placement: .confirmationAction) {
                    if saveSettingCancellable != nil {
                        ProgressView()
                    } else {
                        Button("Save", action: savePreferredSetting)
                            .disabled(createButtonDisabled)
                    }
                }
            }
        }
        #endif
        #if targetEnvironment(macCatalyst)
        .accessibilityElement(children: .contain)
        #endif
        .accessibilityIdentifier(
            SurroundUITestContract.AccessibilityID.screenCustomGame
        )
    }
}

#if targetEnvironment(macCatalyst)
private struct MacGameSetupGroupStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            configuration.label
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            MacFormGroup {
                VStack(alignment: .leading, spacing: 8) {
                    configuration.content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
    }
}
#endif

#if DEBUG
private func customGameFormPreview(
    initialChallenge: OGSChallengeTemplate? = nil,
    mode: CustomGameForm.Mode = .createChallenge,
    title: LocalizedStringKey
) -> some View {
    AppNavigationStack {
        CustomGameForm(
            initialChallenge: initialChallenge,
            mode: mode
        )
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
    .environmentObject(
        OGSService.previewInstance(
            user: OGSUser(
                username: "HongAnhKhoa",
                id: 314459,
                ranking: 27
            ),
            friends: [
                OGSUser(username: "kata-bot", id: 592684, ranking: 36),
            ]
        )
    )
    .environmentObject(NavigationService())
}

#Preview("Custom game — Create challenge") {
    customGameFormPreview(title: "New game")
}

#Preview("Custom game — Edit preferred setting") {
    let setting = OGSChallengeSampleData.sampleChallengeTemplate
    return customGameFormPreview(
        initialChallenge: setting,
        mode: .editPreferredSetting(original: setting),
        title: "Edit preferred setting"
    )
}
#endif
