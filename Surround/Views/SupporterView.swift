//
//  SupporterView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 15/03/2021.
//

import SwiftUI

// MARK: - Shared pieces

/// A plain group on About and Support Surround: a filled, rounded panel.
struct SupportGroup: ViewModifier {
    var cornerRadius: CGFloat = 14

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
    }
}

/// The tinted panel of an offer or a thank-you.
struct SupportHighlight: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
            )
    }
}

extension Color {
    /// The App Store could not be reached, or a purchase failed: an orange
    /// dark enough to read on a light group, and light enough on a dark one.
    static let supportWarning = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.70, blue: 0.25, alpha: 1)
            : UIColor(red: 0.63, green: 0.29, blue: 0, alpha: 1)
    })
}

/// A row that is one button: it answers a press, and leaves how a waiting
/// row looks to the row.
struct SupportRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}

/// A small, still picture of a theme, for an offer. The picker's tile is
/// drawn larger and scaled down, so its corners stay in proportion.
struct ThemeThumbnail: View {
    let theme: SurroundTheme
    var side: CGFloat = 44

    var body: some View {
        ThemePreviewTile(theme: theme)
            .frame(width: side * 1.4, height: side * 1.4)
            .scaleEffect(1 / 1.4)
            .frame(width: side, height: side)
    }
}

/// The themes a Supporter tier adds, as a row of thumbnails. Decoration: the
/// text beside it says what they are.
struct PaidThemeThumbnails: View {
    var side: CGFloat = 44

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SurroundTheme.paid) { theme in
                ThemeThumbnail(theme: theme, side: side)
            }
        }
        .accessibilityHidden(true)
    }
}

extension SurroundService {
    /// The tier this Apple Account supports with, once the App Store listed it.
    var currentSupporterProduct: SupporterProduct? {
        guard let id = supporterProductId else { return nil }
        return supporterProducts.first { $0.id == id }
    }
}

/// Thanks a Supporter and names their tier, with its price once it is known.
struct SupporterThanks: View {
    @ObservedObject var store: SurroundService

    private var tierLine: Text? {
        guard let id = store.supporterProductId else { return nil }
        let number = SupporterProduct.tierNumber(ofProductID: id)
        if let product = store.currentSupporterProduct {
            return Text("Supporter Tier \(number) · \(product.displayPrice) a month", comment: "A Supporter's tier and its price; the first %@ is the tier's number, the second a price such as $1.99")
        }
        return Text("Supporter Tier \(number)", comment: "Name of a Supporter tier; %@ is its number, 1 to 4")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "heart.fill")
                .font(.system(size: 20))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Thank you for being a Supporter!")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let tierLine {
                    tierLine
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Support Surround

/// Support Surround: what every tier includes, then the four tiers as price
/// buttons. A Supporter sees their tier marked, and the way to the App
/// Store's own page for changing or ending it.
struct SupporterView: View {
    @EnvironmentObject var sgs: SurroundService
    /// False where the screen was reached from All themes or a theme's page:
    /// the way back is the single themes.
    var offersSingleThemes = true
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var themeID = SurroundTheme.standard.rawValue
    @State private var width: CGFloat = 0
    @State private var restoreFoundNothing = false
    #if targetEnvironment(macCatalyst)
    @Environment(\.macStoreShowsSupport) private var storeFooter
    private var hasFooter: Bool { storeFooter != nil }
    #else
    private var hasFooter: Bool { false }
    #endif

    private typealias ID = SurroundUITestContract.AccessibilityID

    private var isSupporter: Bool { sgs.supporterProductId != nil }
    /// Two columns where there is room, as beside the iPad's sidebar.
    private var isWide: Bool { width >= 700 }
    private var sellsThemes: Bool { SurroundTheme.sellsPaidThemes }
    private var isSubscribing: Bool { !sgs.processingProductIds.isEmpty }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    // MARK: Parts

    @ViewBuilder private var opening: some View {
        if isSupporter {
            SupporterThanks(store: sgs)
                .padding(16)
                .modifier(SupportHighlight())
        } else {
            Text("Become a Supporter to support the ongoing development of this app and gain access to some additional features.")
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    private func included<Detail: View>(_ systemName: String, _ title: Text,
                                        @ViewBuilder detail: () -> Detail) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemName)
                .font(.system(size: 19))
                .foregroundStyle(.tint)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                detail()
            }
        }
    }

    private func note(_ text: Text) -> some View {
        text
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var includes: some View {
        VStack(alignment: .leading, spacing: 12) {
            (isSupporter
                ? Text("Your tier includes", comment: "Heading on Support Surround for a Supporter, above what their tier includes")
                : Text("Every tier includes", comment: "Heading on Support Surround, above what all Supporter tiers include"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            // Themes are named only once they are sold.
            if sellsThemes {
                included("paintpalette", Text("Every theme", comment: "One of the things a Supporter tier includes")) {
                    note(isSupporter
                        ? Text("All of them are unlocked.", comment: "Under Every theme, for a Supporter")
                        : Text("Including the ones that are otherwise bought one at a time.", comment: "Under Every theme, on Support Surround"))
                    PaidThemeThumbnails(side: hasFooter ? 34 : 40)
                        .padding(.top, 8)
                }
                Divider()
            }
            included("bell", Text("Push notifications for correspondence games", comment: "One of the things a Supporter tier includes")) {
                note(Text("Optional. Turn them on in Settings.", comment: "Under push notifications, on Support Surround"))
            }
            Divider()
            included("heart", Text("Support for Surround's ongoing development", comment: "One of the things a Supporter tier includes")) {
                EmptyView()
            }
        }
        .padding(16)
        .modifier(SupportGroup())
    }

    @ViewBuilder private func tierRow(_ product: SupporterProduct) -> some View {
        let number = product.tierNumber
        let isBusy = sgs.processingProductIds.contains(product.id)
        let isWaiting = sgs.tiersWaitingForApproval.contains(product.id)
        if product.id == sgs.supporterProductId {
            // Their own tier is a statement, not a button to buy it again.
            tierLabel(product, isCurrent: true, isBusy: false, isWaiting: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Supporter Tier \(number), your tier, \(product.displayPrice) a month", comment: "Accessibility label of the tier a Supporter has; the first %@ is the tier's number, the second its price"))
                .accessibilityIdentifier(ID.supporterTier(number))
        } else {
            Button {
                sgs.subscribe(to: product)
            } label: {
                tierLabel(product, isCurrent: false, isBusy: isBusy, isWaiting: isWaiting)
            }
            .buttonStyle(SupportRowButtonStyle())
            // One purchase or restore at a time; the others wait for it. A
            // purchase waiting for approval holds nothing: its tier can be
            // asked for again, and so can any other.
            .disabled(isSubscribing || sgs.processingTransaction)
            .opacity((isSubscribing || sgs.processingTransaction) && !isBusy ? 0.45 : 1)
            .accessibilityLabel(
                isWaiting
                    ? Text("Supporter Tier \(number), \(product.displayPrice) a month, waiting for approval", comment: "Accessibility label of a Supporter tier whose Ask to Buy purchase waits for approval; the first %@ is the tier's number, the second its price")
                    : Text("Supporter Tier \(number), \(product.displayPrice) a month", comment: "Accessibility label of a Supporter tier's button; the first %@ is the tier's number, the second its price")
            )
            .accessibilityIdentifier(ID.supporterTier(number))
        }
    }

    private func tierLabel(_ product: SupporterProduct, isCurrent: Bool, isBusy: Bool, isWaiting: Bool) -> some View {
        let number = product.tierNumber
        // At the largest text sizes the price goes under the name.
        let stacks = dynamicTypeSize.isAccessibilitySize
        let layout = stacks
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                (hasFooter
                    ? Text("Tier \(number)", comment: "Short name of a Supporter tier on the Mac")
                    : Text("Supporter Tier \(number)", comment: "Name of a Supporter tier; %@ is its number, 1 to 4"))
                    .foregroundStyle(Color(.label))
                    .fixedSize(horizontal: false, vertical: true)
                if isWaiting {
                    Text("Asked to buy. Waiting for approval.", comment: "Under a Supporter tier's name after its Ask to Buy purchase was sent to a family organizer")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !stacks {
                Spacer(minLength: 8)
            }
            if isBusy {
                ProgressView()
                    .frame(width: 34, height: 34)
            } else if isCurrent {
                Label {
                    Text("Your tier", comment: "Marks the tier a Supporter has, in the list of tiers")
                } icon: {
                    Image(systemName: "checkmark")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tint)
            } else if hasFooter {
                Text("\(product.displayPrice) a month", comment: "A Supporter tier's price on its button; %@ is a price such as $0.49")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(product.displayPrice) a month", comment: "A Supporter tier's price on its button; %@ is a price such as $0.49")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .frame(minHeight: 34)
                    .background(
                        Capsule()
                            .fill(Color(.tertiarySystemBackground))
                            .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
                    )
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            }
        }
        // Room above and below, so wrapped text never meets the dividers.
        .padding(.vertical, hasFooter ? 5 : 8)
        .frame(maxWidth: .infinity, minHeight: hasFooter ? 40 : 52, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var tierList: some View {
        if !sgs.canMakePayments {
            Divider()
            Text("Purchases are not allowed on this device.", comment: "On Support Surround in place of the tiers, when purchases are turned off on the device")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 12)
        } else if !sgs.supporterProducts.isEmpty {
            ForEach(Array(sgs.supporterProducts.enumerated()), id: \.element.id) { index, product in
                if index > 0 { Divider() }
                tierRow(product)
            }
        } else if sgs.fetchingProducts {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 52)
        } else {
            Divider()
            Text("The tiers could not be loaded from the App Store.", comment: "On Support Surround in place of the tiers, when the App Store could not be reached")
                .font(.subheadline)
                .foregroundStyle(Color.supportWarning)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            Button {
                sgs.fetchProducts()
            } label: {
                Text("Try again")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(ID.supporterTryAgain)
        }
    }

    private var tiers: some View {
        VStack(alignment: .leading, spacing: 0) {
            (isSupporter
                ? Text("Change tier", comment: "Heading of the list of Supporter tiers, for a Supporter")
                : Text("Choose a tier", comment: "Heading of the list of Supporter tiers"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            note(Text("Every tier includes the same things. Pick the amount that suits you.", comment: "Under the heading of the list of Supporter tiers"))
                .padding(.top, 4)
                .padding(.bottom, 6)
            tierList
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 6)
        .modifier(SupportGroup())
    }

    /// For someone who wants one theme and no subscription.
    @ViewBuilder private var singleThemes: some View {
        if !isSupporter, sellsThemes, offersSingleThemes, sgs.canMakePayments {
            VStack(alignment: .leading, spacing: 0) {
                Text("Only want a theme or two?", comment: "On Support Surround, before the link to the themes that are sold one at a time")
                    .font(.subheadline)
                AppNavigationLink {
                    AllThemesView(selection: SurroundTheme.storedBinding($themeID), store: sgs)
                } label: {
                    Text("Buy them one at a time in All themes.", comment: "Link from Support Surround to All themes")
                        .font(.subheadline)
                        .foregroundStyle(.tint)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 44, alignment: .top)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier(ID.supporterAllThemes)
            }
            .padding(.horizontal, 4)
        }
    }

    @ViewBuilder private var manage: some View {
        if isSupporter, !hasFooter {
            Link(destination: URL(string: "https://apps.apple.com/account/subscriptions")!) {
                HStack(spacing: 12) {
                    Text("Manage subscription", comment: "Link from Support Surround to the App Store's subscriptions page, where a Supporter changes or ends their tier")
                        .foregroundStyle(Color(.label))
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.right")
                        .font(.subheadline.weight(.semibold))
                        // Not `.secondary`: inside a link that is a tint.
                        .foregroundStyle(Color(.secondaryLabel))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .padding(.horizontal, 16)
            .modifier(SupportGroup())
            .accessibilityIdentifier(ID.supporterManage)
        }
    }

    private var legal: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("If you choose to purchase a Surround App Supporter subscription, payment will be charged to your Apple ID account at the confirmation of purchase. The subscription automatically renews unless it is canceled at least 24 hours before the end of the current period. Your account will be charged for renewal within 24 hours prior to the end of the current period. You can manage and cancel your subscriptions by going to your account settings on the App Store after purchase.")
                .fixedSize(horizontal: false, vertical: true)
            Text("All purchases are final. I cannot issue refunds for purchases charged to your Apple ID.")
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 20) {
                ForEach(SurroundLegalPage.allCases) { page in
                    AppNavigationLink {
                        page.destination
                    } label: {
                        page.title
                            .font(.footnote)
                            .foregroundStyle(.tint)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    // MARK: Screen

    var body: some View {
        ScrollView {
            Group {
                if hasFooter {
                    VStack(alignment: .leading, spacing: 12) {
                        opening.font(.system(size: 14, weight: .medium))
                        HStack(alignment: .top, spacing: 16) {
                            includes.frame(maxWidth: .infinity)
                            VStack(alignment: .leading, spacing: 10) {
                                tiers
                                singleThemes
                            }
                            .frame(width: 244, alignment: .leading)
                        }
                        legal
                    }
                    .padding(.horizontal, 6)
                } else if isWide {
                    HStack(alignment: .top, spacing: 24) {
                        VStack(alignment: .leading, spacing: 14) {
                            opening
                            includes
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 12) {
                            tiers
                            singleThemes
                            manage
                            legal
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        opening
                        includes
                        tiers
                        singleThemes
                        manage
                        legal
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
        .navigationTitle(Text("Support Surround", comment: "Title of the screen with the Supporter tiers, and heading of its offer on About"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ID.screenSupporter)
        .onAppear {
            // Prices are shown where a tier can be bought, and in a
            // Supporter's thank-you line.
            if sgs.supporterProducts.isEmpty, sgs.canMakePayments || isSupporter {
                sgs.fetchProducts()
            }
        }
        #if targetEnvironment(macCatalyst)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { storeFooter?.wrappedValue = true }
        .onDisappear { storeFooter?.wrappedValue = false }
        #endif
        .toolbar {
            if !hasFooter {
                restoreToolbar
            }
        }
        .alert(
            Text("Nothing to restore", comment: "Title of the alert after Restore Purchases found nothing"),
            isPresented: $restoreFoundNothing
        ) {
            Button(role: .cancel) {} label: { Text("OK") }
        } message: {
            Text("No Supporter tier or theme purchase was found for this Apple Account.", comment: "Message of the alert after Restore Purchases found nothing")
        }
    }

    private var restoreToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if sgs.processingTransaction {
                ProgressView()
            } else {
                Button {
                    Task {
                        if await sgs.restorePurchases() == .foundNothing {
                            restoreFoundNothing = true
                        }
                    }
                } label: {
                    Text("Restore")
                }
                .accessibilityIdentifier(ID.supporterRestore)
            }
        }
    }
}

#if DEBUG
#Preview("Supporter — Current supporter, Dark") {
    NavigationStack {
        SupporterView()
    }
    .environmentObject(
        SurroundService.previewInstance(
            supporterProductId: "com.honganhkhoa.Surround.SurroundSupporter2"
        )
    )
    .preferredColorScheme(.dark)
}

#Preview("Supporter — Available tiers") {
    NavigationStack {
        SupporterView()
    }
    .environmentObject(SurroundService.previewInstance())
}
#endif
