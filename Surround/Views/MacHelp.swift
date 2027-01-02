#if targetEnvironment(macCatalyst)
import SwiftUI

private enum MacHelpPage: Identifiable {
    case thanks, shortcuts
    var id: Self { self }
}

private extension FocusedValues {
    @Entry var macHelpPage: Binding<MacHelpPage?>?
}

/// Help belongs to the window that opened it. The system handles
/// About Surround itself, using the app icon, version and bundle copyright.
struct MacHelpPresentation: ViewModifier {
    @EnvironmentObject private var ogs: OGSService
    @EnvironmentObject private var nav: NavigationService
    @State private var page: MacHelpPage?

    private var command: Binding<MacHelpPage?>? {
        guard ogs.superchatCover == nil, nav.canOfferMacPresentation else { return nil }
        return Binding(get: { page }, set: { newValue in
            guard page == nil, ogs.superchatCover == nil, nav.canPresentMacSheet else { return }
            page = newValue
        })
    }

    func body(content: Content) -> some View {
        content
            .appReviewPresentationBlocked(page != nil)
            .localMacPresentation(page != nil)
            .focusedSceneValue(\.macHelpPage, command)
            .sheet(item: $page) { destination in
                switch destination {
                case .shortcuts:
                    MacKeyboardHelp()
                case .thanks:
                    VStack(spacing: 0) {
                        Text("Thanks to")
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top)
                        ThanksView()
                        Divider()
                        Button("Done") { page = nil }
                            .keyboardShortcut(.defaultAction)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding()
                    }
                    .frame(width: 600, height: 600)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("help.thanks")
                }
            }
    }
}

private struct MacKeyboardHelp: View {
    @Environment(\.dismiss) private var dismiss
    @State private var navigation = false

    var body: some View {
        VStack(spacing: 0) {
            Text("Keyboard Shortcuts")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 18)
            Picker("Keyboard Shortcuts", selection: $navigation) {
                Text("Game").tag(false)
                Text("Navigation").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.vertical, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if navigation { destinations } else { game }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .id(navigation)
            .scrollBounceBehavior(.basedOnSize)
            MacSheetFooter {
                Text(navigation ? "Commands follow the active window." : "While typing, the arrow keys move the cursor.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } actions: {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .macSheetSize(width: 500, height: 530)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("help.shortcuts")
    }

    @ViewBuilder private var game: some View {
        MacFormGroup {
            row("Enter Coordinate…", "⌘L")
                .accessibilityIdentifier("help.shortcuts.coordinate")
            row("Submit Move", "⌘↩")
                .accessibilityIdentifier("help.shortcuts.submit")
            row("Clear pending stone or exit Zen mode", "Esc")
            row("Analysis or Playback", "⌥⌘A")
            row("Chat", "⌥⌘C")
            row("Focus Chat", "⌥⌘L")
            row("Zen Mode", "⌃⌘Z")
            row("Board Coordinates", "⌥⌘B")
        }
        MacFormGroup {
            row("Add to Analysis", "⌘L")
                .accessibilityIdentifier("help.shortcuts.analysis.coordinate")
            ForEach(AnalysisNavigation.Step.menuOrder, id: \.self) { step in
                if let command = step.command { row(command.title, command.keys) }
            }
        }
        MacFormGroup {
            row("Review Scoring Change", "↩")
                .accessibilityIdentifier("help.shortcuts.scoring.review")
            row("Send Change", "⌘↩")
                .accessibilityIdentifier("help.shortcuts.scoring.send")
        }
    }

    @ViewBuilder private var destinations: some View {
        MacFormGroup {
            row("New Game…", "⌘N")
            row("New Window", "⇧⌘N")
            row("Open Game Link…", "⌘O")
            row("Settings…", "⌘,")
            row("Activity", "⇧⌘A")
        }
        MacFormGroup {
            row("Home", "⌘1")
            row("Public Games", "⌘2")
            row("Messages", "⌘3")
            row("Profile", "⌘4")
            row("Web Version", "⌘5")
            row("Back", "⌘[")
            row("Next Game That Needs You", "⌃Tab")
            row("Previous Game That Needs You", "⇧⌃Tab")
        }
    }

    private func row(_ label: LocalizedStringKey, _ keys: String) -> some View {
        HStack(spacing: 12) {
            Text(label).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(verbatim: keys)
                .font(.body.weight(.medium))
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .frame(minHeight: 26)
        .accessibilityElement(children: .combine)
    }
}

struct MacHelpCommands: Commands {
    let openDemo: (() -> Void)?
    @FocusedValue(\.macHelpPage) private var page
    private var canPresent: Bool { page != nil && page?.wrappedValue == nil }

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Surround Help") {
                SystemPlatformServices.shared.open(URL(string: "https://forums.online-go.com/t/surround-ios-client-for-ogs/34437")!)
            }
            Button("Keyboard Shortcuts") { page?.wrappedValue = .shortcuts }
                .disabled(!canPresent)
            Divider()
            Button("Demo Game") { openDemo?() }
                .disabled(openDemo == nil || !canPresent)
            Button("Contact Support") {
                SystemPlatformServices.shared.open(SurroundAboutLinks.contact)
            }
            Button("Thanks To") { page?.wrappedValue = .thanks }
                .disabled(!canPresent)
            ForEach(SurroundLegalPage.allCases) { page in
                Button {
                    SystemPlatformServices.shared.open(page.url)
                } label: {
                    page.title
                }
            }
            Divider()
            Button("Write a Review…") {
                SystemPlatformServices.shared.open(SurroundAboutLinks.review)
            }
            Button("Support OGS…") {
                SystemPlatformServices.shared.open(OGSEnvironment.current.rootURL.appending(path: "user/supporter"))
            }
        }
    }
}
#endif
