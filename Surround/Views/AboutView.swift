//
//  AboutView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 15/03/2021.
//

import SwiftUI

struct ThanksView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Group {
                    Text("[**The OGS Team**](https://online-go.com/docs/team), for creating and maintaining an excellent Go Server with open API, and for all the support during the development of the app.")
                        .foregroundColor(Color(.label))
                        .leadingAlignedInScrollView()
                    Divider()
                    Text("[**Alexandru Cristescu**](https://github.com/acristescu), for creating the [**Sente**](https://github.com/acristescu/OnlineGo) Android app for OGS and making it open source. The process of creating this Android app, along with the project itself have been great reference materials for me during development.").foregroundColor(Color(.label))
                        .leadingAlignedInScrollView()
                    Divider()
                    Text("[**Linh Pham**](https://linhpham.me), for creating the app icon, and providing design advises for the app.").foregroundColor(Color(.label))
                        .leadingAlignedInScrollView()
                    Divider()
                    Text("Everyone who participated in the [beta testing](https://forums.online-go.com/t/surround-ios-client-for-ogs/34437), for helping me to improve the app with many feedbacks and bug reports.")
                        .foregroundColor(Color(.label))
                        .leadingAlignedInScrollView()
                    Divider()
                    Text("[**Raphaël Assenat**](https://www.raphnet.net/index_en.php), for kickstarting the effort to translate this app to multiple languages, and for translating the app to Japanese.")
                        .foregroundColor(Color(.label))
                        .leadingAlignedInScrollView()
                }
                Divider().padding(.vertical, 10)
                Group {
                    (Text("**Surround** includes these open source components:"))
                        .leadingAlignedInScrollView()
                    Link(destination: URL(string: "https://github.com/Alamofire/Alamofire")!) {
                        Text("• Alamofire").leadingAlignedInScrollView()
                    }
                    Link(destination: URL(string: "https://github.com/elegantchaos/DictionaryCoding")!) {
                        Text("• DictionaryCoding").leadingAlignedInScrollView()
                    }
                    Link(destination: URL(string: "https://github.com/dmytro-anokhin/url-image")!) {
                        Text("• URLImage").leadingAlignedInScrollView()
                    }
                    Link(destination: URL(string: "https://github.com/online-go/score-estimator")!) {
                        Text("• OGS's score-estimator").leadingAlignedInScrollView()
                    }
                    Link(destination: URL(string: "https://github.com/lightvector/goscorer")!) {
                        Text(verbatim: "• goscorer").leadingAlignedInScrollView()
                    }
                }
            }
            .frame(maxWidth: 600)
            .padding()
        }
        .navigationTitle("Thanks to")
    }
}

/// About on iPhone and iPad and the Mac's Help menu share the same links.
private enum SurroundAboutLinks {
    static let review = URL(string: "https://apps.apple.com/app/id1535010544?action=write-review")!
    static let contact = URL(string: "mailto:khoahong@hey.com")!
}

/// Surround's two legal pages, also available from the Mac's Help menu.
enum SurroundLegalPage: String, CaseIterable, Identifiable {
    case terms
    case privacy

    var id: String { rawValue }

    var title: Text {
        switch self {
        case .terms: Text("Terms of Use")
        case .privacy: Text("Privacy Policy")
        }
    }

    fileprivate var url: URL {
        switch self {
        case .terms: URL(string: "https://files.honganhkhoa.com/SurroundTerms.html")!
        case .privacy: URL(string: "https://files.honganhkhoa.com/SurroundPrivacyPolicy.html")!
        }
    }

    var destination: some View {
        OGSBrowserView(initialURL: url)
            .navigationBarTitleDisplayMode(.inline)
    }
}

#if targetEnvironment(macCatalyst)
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
    @State private var page: MacHelpPage?

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.macHelpPage, ogs.superchatCover == nil ? $page : nil)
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

/// About & Support: Surround first, with the Support card right under it,
/// then the links, then OGS. A Supporter's card thanks them and leads to
/// their tier.
struct AboutView: View {
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject var sgs: SurroundService
    @State private var width: CGFloat = 0

    private typealias ID = SurroundUITestContract.AccessibilityID

    /// Two columns where there is room, as beside the iPad's sidebar.
    private var isWide: Bool { width >= 700 }
    private var sellsThemes: Bool { SurroundTheme.sellsPaidThemes }

    // MARK: Parts

    private var surround: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image("Surround")
                    .resizable()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityHidden(true)
                Text(verbatim: "Surround")
                    .font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
            }
            Text("**Surround** is an iOS app that aims to provide the best OGS experience on iOS devices. This app uses OGS's open API to talk to the server, and uses iOS native features to improve some aspects that OGS cannot provide due to their nature being a web app supporting every kinds of devices.")
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            Text("Currently, **Surround** only supports a small subset of features on OGS, and I plan to implement support for more features gradually.", comment: "Second paragraph about Surround on About")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .padding(.horizontal, 4)
    }

    /// The offer, for someone who is not a Supporter.
    private var offer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Support Surround", comment: "Title of the screen with the Supporter tiers, and heading of its offer on About")
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text("Following the spirit of OGS, most features are available for free, but I would really appreciate if you decide to support the development of the app.", comment: "In the Support Surround card on About")
                .fixedSize(horizontal: false, vertical: true)
            // Themes are named only once they are sold.
            (sellsThemes
                ? Text("Supporters get every theme and push notifications for correspondence games.", comment: "In the Support Surround card on About, once paid themes are sold")
                : Text("Supporters get push notifications for correspondence games.", comment: "In the Support Surround card on About"))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            if sellsThemes {
                PaidThemeThumbnails(side: 44)
                    .padding(.top, 6)
            }
            if sgs.canMakePayments {
                AppNavigationLink {
                    SupporterView()
                } label: {
                    Text("Become a Supporter")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        // Room for a wrapped line at the largest text sizes.
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor))
                        .contentShape(Rectangle())
                }
                // Answers a press, as the tiers' rows do.
                .buttonStyle(SupportRowButtonStyle())
                .padding(.top, 8)
                .accessibilityIdentifier(ID.aboutBecomeSupporter)
                if let lowest = sgs.supporterProducts.first {
                    Text("From \(lowest.displayPrice) a month", comment: "The lowest Supporter tier's price; %@ is a price such as $0.49")
                        .font(.footnote)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                }
            } else {
                // Nothing can be bought here, but a tier bought elsewhere
                // can still be restored.
                Text("Purchases are not allowed on this device.", comment: "On Support Surround in place of the tiers, when purchases are turned off on the device")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                RestoreThemePurchases(store: sgs)
            }
        }
        .font(.subheadline)
        .padding(16)
        .modifier(SupportHighlight())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ID.aboutSupport)
    }

    /// The thank-you, and the way to their tier, for a Supporter.
    private var thanks: some View {
        VStack(alignment: .leading, spacing: 0) {
            SupporterThanks(store: sgs)
                .padding(.bottom, 14)
            Divider()
            AppNavigationLink {
                SupporterView()
            } label: {
                HStack(spacing: 12) {
                    Text("Your support", comment: "Link on About from a Supporter's thank-you card to their tier")
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.forward")
                        .font(.subheadline.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.tint)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier(ID.aboutYourSupport)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 4)
        .modifier(SupportHighlight())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ID.aboutSupport)
    }

    @ViewBuilder private var support: some View {
        if sgs.supporterProductId != nil {
            thanks
        } else {
            offer
        }
    }

    private enum RowKind {
        /// Opens another app or a web page.
        case leaves
        /// Pushes a screen.
        case pushes
    }

    private func rowLabel(_ title: Text, _ kind: RowKind) -> some View {
        HStack(spacing: 12) {
            title
                .foregroundStyle(Color(.label))
                .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Image(systemName: kind == .leaves ? "arrow.up.right" : "chevron.forward")
                .font(.subheadline.weight(.semibold))
                // Not `.secondary`: inside a link that is a tint.
                .foregroundStyle(Color(.secondaryLabel))
                .accessibilityHidden(true)
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private var links: some View {
        VStack(alignment: .leading, spacing: 0) {
            Link(destination: SurroundAboutLinks.review) {
                rowLabel(Text("Write a Review"), .leaves)
            }
            .accessibilityIdentifier(ID.aboutWriteReview)
            Divider()
            Link(destination: SurroundAboutLinks.contact) {
                rowLabel(Text("Contact"), .leaves)
            }
            Divider()
            AppNavigationLink(destination: ThanksView()) {
                rowLabel(Text("Thanks to"), .pushes)
            }
            ForEach(SurroundLegalPage.allCases) { page in
                Divider()
                AppNavigationLink {
                    page.destination
                } label: {
                    rowLabel(page.title, .pushes)
                }
            }
        }
        .padding(.horizontal, 16)
        .modifier(SupportGroup(cornerRadius: 12))
    }

    private var onlineGo: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image("ogs")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: 36)
                .accessibilityLabel(Text("OGS, the Online Go Server", comment: "Accessibility label of the OGS logo on About"))
            Text("The **Online Go Server** (OGS) is a popular server to play Go online, accessed by visiting https://online-go.com. OGS features a modern user interface and a friendly, welcoming community of Go players.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
                .padding(.bottom, 12)
            Divider()
            Link(destination: URL(string: "https://online-go.com/user/supporter")!) {
                rowLabel(Text("Support OGS"), .leaves)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .modifier(SupportGroup(cornerRadius: 12))
    }

    // MARK: Screen

    var body: some View {
        ScrollView {
            Group {
                if isWide {
                    HStack(alignment: .top, spacing: 24) {
                        VStack(alignment: .leading, spacing: 14) {
                            surround
                            links
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 14) {
                            support
                            onlineGo
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        surround
                        support
                            .padding(.top, 4)
                        links
                        onlineGo
                    }
                }
            }
            .padding()
            // Two columns start under the title and use the width; one
            // column keeps a reading width in the middle.
            .frame(maxWidth: isWide ? 1100 : 600, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .navigationTitle("About")
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenAbout)
        .onAppear {
            // The card names the lowest tier's price, or a Supporter's own.
            if sgs.supporterProducts.isEmpty, sgs.canMakePayments {
                sgs.fetchProducts()
            }
        }
    }
}

#if DEBUG
#Preview("Acknowledgements") {
    let nav = NavigationService()
    nav.select(.about)
    return NavigationStack {
        ThanksView()
    }
    .environmentObject(
        OGSService.previewInstance(
            user: OGSUser(username: "user", id: 0)
        )
    )
    .environmentObject(nav)
    .environmentObject(SurroundService.previewInstance())
}

#Preview("About") {
    let nav = NavigationService()
    nav.select(.about)
    return NavigationStack {
        AboutView()
            .modifier(RootViewSwitchingMenu())
    }
    .environmentObject(
        OGSService.previewInstance(
            user: OGSUser(username: "user", id: 0)
        )
    )
    .environmentObject(nav)
    .environmentObject(SurroundService.previewInstance())
}
#endif
