import SwiftUI

// The theme pickers once there are more themes than a group can hold, and some
// are sold: one row that scrolls sideways in each place the picker lives, the
// full list behind All themes, and a locked theme's own page.

extension SurroundService {
    /// The service this run's screens read: the offline one in a UI-test run.
    static var active: SurroundService {
        #if DEBUG && MAIN_APP
        if SurroundUITestContract.isEnabled { return offlineUITestInstance }
        #endif
        return shared
    }
}

// MARK: - A theme in a picker

/// One theme in a picker: its preview, its name, and what it needs. The
/// button is the one accessibility element, with its name, whether the theme
/// stays dark or is locked, and whether it is chosen.
struct ThemeTileButton: View {
    let theme: SurroundTheme
    var selected = false
    /// Sold, and not unlocked: a lock at the leading top corner.
    var locked = false
    /// A line under the name: a price, or that the theme was purchased.
    var note: String?
    /// The tile's side in a row that scrolls sideways; nil fills its column.
    var side: CGFloat?
    /// Mac Settings fits two rows of previews above the other preferences.
    var landscape = false
    let action: () -> Void
    @Environment(\.surroundTheme) private var surroundingTheme

    private var markColor: Color {
        surroundingTheme == .standard ? .accentColor : surroundingTheme.selectionMark
    }

    private func badge(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(Circle().fill(.black.opacity(0.6)))
            .padding(4)
            .accessibilityHidden(true)
    }

    private var value: String {
        var parts = [String]()
        if theme.colorScheme == .dark {
            parts.append(String(localized: "Always dark", comment: "Accessibility value of a theme that stays dark in Light Mode"))
        }
        if locked {
            parts.append(String(localized: "Locked", comment: "Accessibility value of a theme that needs a purchase or a Supporter tier"))
        }
        if let note { parts.append(note) }
        return parts.formatted(.list(type: .and, width: .narrow))
    }

    @ViewBuilder private var preview: some View {
        if landscape {
            Color.clear
                .aspectRatio(1.52, contentMode: .fit)
                .overlay { ThemePreviewTile(theme: theme).aspectRatio(1, contentMode: .fill) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            ThemePreviewTile(theme: theme)
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                preview
                    .overlay(alignment: .bottomLeading) {
                        if theme.colorScheme == .dark { badge("moon.fill") }
                    }
                    // Leading, so it stays on the visible half of the last
                    // tile in a row, in either reading direction.
                    .overlay(alignment: .topLeading) {
                        if locked { badge("lock.fill") }
                    }
                    .padding(4)
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: landscape ? 14 : 18, style: .continuous)
                                .strokeBorder(markColor, lineWidth: 2.5)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(surroundingTheme.panel, markColor)
                                .font(.system(size: 20))
                                .padding(8)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(width: side, height: side)
                Text(verbatim: theme.title)
                    .font(landscape ? .body : .caption)
                    // Beyond this size, "Surround" outgrows a two-column tile.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                    .multilineTextAlignment(.center)
                    // Localized names can need more than two lines. Rows
                    // keep their height and the containing picker scrolls.
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(verbatim: note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        // The same cap as the name above it.
                        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                #if DEBUG
                if theme.isDebugOnly {
                    Text(verbatim: "Debug")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange))
                }
                #endif
            }
            .frame(width: side)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: theme.title))
        .accessibilityValue(value)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeOption(theme.rawValue))
    }
}

// MARK: - All themes, from a picker

/// How the picker opens All themes and locked theme pages: pushed in a stack
/// (Settings, a game's Options sheet), a sheet from Home's popover.
enum AllThemesRoute {
    case push
    case sheet
}

/// The link from a picker to the full list, with the count of new themes.
struct AllThemesLink: View {
    @Binding var selection: SurroundTheme
    var route: AllThemesRoute = .sheet
    @ObservedObject var store: SurroundService
    @AppStorage(SettingKey<String>.seenThemes.name, store: userDefaults)
    private var seenThemes = ""
    @State private var showingAllThemes = false
    /// For the sheet below: a presented stack takes the window's navigation
    /// from its presenter (`takesNavigation(of:)`).
    @EnvironmentObject private var nav: NavigationService

    init(selection: Binding<SurroundTheme>, route: AllThemesRoute = .sheet, store: SurroundService = .active) {
        _selection = selection
        self.route = route
        self.store = store
    }

    private var label: some View {
        let new = ThemeNews.unseen(seenThemes).count
        return HStack(spacing: 6) {
            if new > 0 {
                Text("\(new) new", comment: "Badge beside the All themes link: the number of themes an update added that the person has not looked at yet")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    // One line always: in Korean and Chinese the count
                    // wrapped inside its capsule.
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .frame(minHeight: 20)
                    .background(Capsule().fill(Color.accentColor))
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeNewCount)
            }
            Text("All themes", comment: "Link from a theme picker to the full list of themes, and that screen's title")
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
        }
        .font(.subheadline)
        // In themed Settings a theme's ink would make the link read as a label.
        .foregroundStyle(.tint)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    var body: some View {
        switch route {
        case .push:
            AppNavigationLink {
                AllThemesView(selection: $selection, store: store)
            } label: {
                label
            }
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeAllThemes)
        case .sheet:
            Button {
                showingAllThemes = true
            } label: {
                label
            }
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeAllThemes)
            .sheet(isPresented: $showingAllThemes) {
                AppNavigationStack {
                    AllThemesView(selection: $selection, store: store)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button {
                                    showingAllThemes = false
                                } label: {
                                    Text("Done")
                                }
                                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeSheetDone)
                            }
                        }
                }
                .takesNavigation(of: nav)
            }
        }
    }
}

// MARK: - The row that scrolls sideways

/// The theme picker where it shares a group with other controls: one row,
/// however many themes there are. The themes the person can use come first,
/// then the locked ones; choosing a theme never reorders them.
///
/// A plain row, never a lazy one: every tile stays mounted, so VoiceOver can
/// step through all of them and the row follows, and the row knows its
/// tallest name before anything scrolls.
struct ThemeStrip: View {
    @Binding var selection: SurroundTheme
    var showsHeader = true
    var allThemes: AllThemesRoute = .sheet
    @ObservedObject var store: SurroundService
    @AppStorage(SettingKey<LostTheme>.lostTheme.name, store: userDefaults)
    private var lostThemeData: Data?
    @State private var page: SurroundTheme?
    @State private var showingSupporter = false
    @State private var rowWidth: CGFloat = 0
    /// For the sheets below: a presented stack takes the window's navigation
    /// from its presenter (`takesNavigation(of:)`).
    @EnvironmentObject private var nav: NavigationService
    /// Tiles grow with the text size, and fewer show.
    @ScaledMetric(relativeTo: .caption) private var textScale: CGFloat = 1
    private let tileSide: CGFloat

    /// `tileSide` is a tile's side at the default text size: 70 in a
    /// phone-width group, so that four and a half tiles show.
    init(selection: Binding<SurroundTheme>, tileSide: CGFloat = 70, showsHeader: Bool = true,
         allThemes: AllThemesRoute = .sheet, store: SurroundService = .active) {
        _selection = selection
        self.tileSide = tileSide
        self.showsHeader = showsHeader
        self.allThemes = allThemes
        self.store = store
    }

    /// A wide group, as in Settings on iPad, has room for larger tiles: six
    /// and a half show in its 600 pt column. The row measures itself; the
    /// size class says compact inside the app's own columns.
    private var side: CGFloat {
        (rowWidth >= 480 ? max(tileSide, 84) : tileSide) * textScale
    }

    private var ordered: [SurroundTheme] {
        let themes = SurroundTheme.pickerThemes
        let entitlements = store.themeEntitlements
        return themes.filter { entitlements.unlocks($0) } + themes.filter { !entitlements.unlocks($0) }
    }

    /// The theme that locked again while it was in use, while it stays locked.
    private var lostTheme: LostTheme? {
        guard let lostThemeData, let lost = try? JSONDecoder().decode(LostTheme.self, from: lostThemeData),
              let theme = lost.theme, !store.themeEntitlements.unlocks(theme) else {
            return nil
        }
        return lost
    }

    var body: some View {
        switch allThemes {
        case .push:
            // Reuse the stack as All themes does. Dismissing a second
            // sheet under the demo on a game link can block all touches
            // on the newly opened game.
            row.appNavigationDestination(isPresented: Binding(
                get: { page != nil }, set: { if !$0 { page = nil } }
            )) {
                if let page {
                    ThemePageView(theme: page, store: store)
                }
            }
        case .sheet:
            row
                .sheet(item: $page) { theme in
                    ThemePageSheet(theme: theme, store: store) {
                        page = nil
                    }
                    .takesNavigation(of: nav)
                }
        }
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsHeader {
                HStack(alignment: .firstTextBaseline) {
                    Text("Theme", comment: "Heading and accessibility label for the choice of theme")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 12)
                    AllThemesLink(selection: $selection, route: allThemes, store: store)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 6) {
                        ForEach(ordered) { theme in
                            tile(theme).id(theme)
                        }
                    }
                }
                // Opening the row brings the theme in use into view.
                .onAppear {
                    proxy.scrollTo(selection.pickerTheme, anchor: .center)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Theme", comment: "Heading and accessibility label for the choice of theme"))
            if let lostTheme, let theme = lostTheme.theme {
                ThemeLapseLine(theme: theme, reason: lostTheme.reason, offersTiers: store.canMakePayments) {
                    showingSupporter = true
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        .sheet(isPresented: $showingSupporter) {
            SupporterSheet(isPresented: $showingSupporter, store: store)
                .takesNavigation(of: nav)
        }
    }

    private func tile(_ theme: SurroundTheme) -> some View {
        let locked = !store.themeEntitlements.unlocks(theme)
        let selected = !locked && theme == selection.pickerTheme
        return ThemeTileButton(theme: theme, selected: selected, locked: locked, side: side) {
            if locked {
                page = theme
            } else if !selected {
                // Selecting the family again keeps its current color/background
                // mode; the game's toolbar cycles those variants.
                selection = theme
            }
        }
    }
}

/// The line a picker keeps while the theme that locked again stays locked.
struct ThemeLapseLine: View {
    let theme: SurroundTheme
    let reason: LostTheme.Reason
    /// False where purchases are not allowed: the tiers could not be bought.
    let offersTiers: Bool
    let seeTiers: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Group {
                switch reason {
                case .tierEnded:
                    Text("\(theme.title) needs a Supporter tier again.", comment: "Line under a theme picker after the Supporter tier that included the theme ended; %@ is a theme name")
                case .purchaseGone:
                    Text("\(theme.title) is no longer on this Apple Account.", comment: "Line under a theme picker after a theme's purchase was refunded or is no longer shared; %@ is a theme name")
                }
            }
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if reason == .tierEnded, offersTiers {
                Button(action: seeTiers) {
                    Text("See tiers", comment: "Link to the Supporter tiers from the line about a theme that locked again")
                        .font(.footnote.weight(.semibold))
                        // In themed Settings a theme's ink would make it read as a label.
                        .foregroundStyle(.tint)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
        }
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeLapseLine)
    }
}

/// Support Surround as a sheet, where a picker has no navigation stack.
struct SupporterSheet: View {
    @Binding var isPresented: Bool
    let store: SurroundService

    var body: some View {
        AppNavigationStack {
            SupporterView()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            isPresented = false
                        } label: {
                            Text("Close")
                        }
                    }
                }
        }
        .environmentObject(store)
    }
}

// MARK: - All themes

/// Any tier unlocks every theme: the first, filled way to get a locked theme.
struct SupporterThemesOffer: View {
    let message: Text
    @ObservedObject var store: SurroundService
    var across = false
    let becomeSupporter: () -> Void

    #if targetEnvironment(macCatalyst)
    var body: some View {
        let layout = across
            ? AnyLayout(HStackLayout(spacing: 16))
            : AnyLayout(VStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 4) {
                Text("Every theme with Supporter", comment: "Heading of the offer to unlock all themes with a Supporter tier")
                    .font(.system(size: 14, weight: .semibold))
                message.font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 5) {
                Button(action: becomeSupporter) {
                    Text("Become a Supporter")
                        .font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: across ? nil : .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeBecomeSupporter)
                if let lowest = store.supporterProducts.first {
                    Text("From \(lowest.displayPrice) a month", comment: "The lowest Supporter tier's price; %@ is a price such as $0.49")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: across, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.2), lineWidth: 0.5)
        }
    }
    #else
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Every theme with Supporter", comment: "Heading of the offer to unlock all themes with a Supporter tier")
                .font(.headline)
            message
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            if let lowest = store.supporterProducts.first {
                Text("From \(lowest.displayPrice) a month", comment: "The lowest Supporter tier's price; %@ is a price such as $0.49")
                    .font(.subheadline)
            }
            Button(action: becomeSupporter) {
                Text("Become a Supporter")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 6)
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeBecomeSupporter)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor.opacity(0.12)))
    }
    #endif
}

/// Restore Purchases, with a spinner while it works. Finding something simply
/// changes the screen; finding nothing says so, on the screen that asked: All
/// themes and a theme's page pushed from it are both mounted, and each has
/// this button. It stays where purchases are not allowed: restoring is not a
/// purchase.
struct RestoreThemePurchases: View {
    @ObservedObject var store: SurroundService
    var inFooter = false
    @State private var foundNothing = false
    #if targetEnvironment(macCatalyst)
    @Environment(\.macStoreShowsSupport) private var showsSupport
    #endif

    var body: some View {
        #if targetEnvironment(macCatalyst)
        if inFooter {
            restore.buttonStyle(.bordered)
        } else if showsSupport == nil {
            restore
        }
        #else
        restore
        #endif
    }

    private var restore: some View {
        Group {
            if store.processingTransaction {
                ProgressView()
            } else {
                Button {
                    Task {
                        if await store.restorePurchases() == .foundNothing {
                            foundNothing = true
                        }
                    }
                } label: {
                    Text("Restore Purchases", comment: "Button that looks for a Supporter tier and bought themes on the Apple Account again")
                        .font(.subheadline)
                }
            }
        }
        .frame(maxWidth: inFooter ? nil : .infinity, minHeight: inFooter ? 28 : 44)
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeRestore)
        .alert(
            Text("Nothing to restore", comment: "Title of the alert after Restore Purchases found nothing"),
            isPresented: $foundNothing
        ) {
            Button(role: .cancel) {} label: { Text("OK") }
        } message: {
            Text("No Supporter tier or theme purchase was found for this Apple Account.", comment: "Message of the alert after Restore Purchases found nothing")
        }
    }
}

/// Every theme: the ones the person can use, then the ones that are sold.
/// Tapping one of theirs applies it at once; a locked one opens its page.
struct AllThemesView: View {
    @Binding var selection: SurroundTheme
    @ObservedObject var store: SurroundService
    var offersDemo = true
    @State private var page: SurroundTheme?
    @State private var showingSupporter = false

    private var mine: [SurroundTheme] {
        SurroundTheme.pickerThemes.filter { store.themeEntitlements.unlocks($0) }
    }

    private var locked: [SurroundTheme] {
        SurroundTheme.pickerThemes.filter { !store.themeEntitlements.unlocks($0) }
    }

    /// Under a theme's name: that it was bought, or what it costs.
    private var notes: [SurroundTheme: String] {
        var notes = [SurroundTheme: String]()
        for theme in SurroundTheme.paid where SurroundTheme.sellsPaidThemes {
            if store.themeEntitlements.owns(theme) {
                notes[theme] = String(localized: "Purchased", comment: "Under a theme's name, and beside it on its page: the theme was bought")
            } else if !store.themeEntitlements.unlocks(theme), store.canMakePayments,
                      let product = store.themeProducts[theme.rawValue] {
                notes[theme] = product.displayPrice
            }
        }
        return notes
    }

    private func heading(_ text: Text) -> some View {
        text
            .font(.title3.weight(.bold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    var body: some View {
        // Choose the columns during the first layout. Updating a stored
        // width after presentation makes the sheet rearrange its tiles.
        GeometryReader { geometry in
            browser(width: geometry.size.width)
        }
    }

    private func browser(width: CGFloat) -> some View {
        let isWide = width >= 900
        #if targetEnvironment(macCatalyst)
        let landscape = width >= 500
        let columns = landscape ? 5 : 3
        #else
        let landscape = false
        let columns = isWide ? 6 : width >= 520 ? 4 : 3
        #endif
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !locked.isEmpty {
                    heading(Text("Your themes", comment: "Heading of the themes the person can use, above the ones that are sold"))
                } else if store.themeEntitlements.hasSupporterTier, SurroundTheme.sellsPaidThemes {
                    Label {
                        Text("All themes come with your Supporter tier. Thank you!", comment: "Note at the top of All themes for a Supporter")
                    } icon: {
                        Image(systemName: "heart.fill").foregroundStyle(Color.accentColor)
                    }
                    .font(.subheadline)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.fill.tertiary))
                }
                ThemePicker(selection: $selection, themes: mine, columns: columns, landscape: landscape, notes: notes)
                if !locked.isEmpty {
                    if store.canMakePayments {
                        SupporterThemesOffer(
                            message: Text("Any Supporter tier unlocks every theme here, along with push notifications for correspondence games.", comment: "Offer on All themes"),
                            store: store, across: landscape
                        ) {
                            showingSupporter = true
                        }
                        .padding(.vertical, landscape ? 2 : 10)
                    }
                    heading(Text("More themes", comment: "Heading of the themes that are sold"))
                    if store.canMakePayments {
                        Text("Buy the ones you like one at a time, or get them all with a Supporter tier.", comment: "Caption under More themes")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ThemePicker(selection: $selection, themes: locked, columns: landscape ? 3 : columns,
                                landscape: landscape, locked: Set(locked), notes: notes) { theme in
                        page = theme
                    }
                }
                if SurroundTheme.sellsPaidThemes {
                    RestoreThemePurchases(store: store)
                }
            }
            .padding()
            .frame(maxWidth: isWide ? 860 : 640)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(Text("All themes", comment: "Link from a theme picker to the full list of themes, and that screen's title"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenAllThemes)
        .appNavigationDestination(isPresented: Binding(get: { page != nil }, set: { if !$0 { page = nil } })) {
            if let page {
                ThemePageView(theme: page, store: store, offersDemo: offersDemo)
            }
        }
        .appNavigationDestination(isPresented: $showingSupporter) {
            SupporterView(offersSingleThemes: false).environmentObject(store)
        }
        .onAppear {
            ThemeNews.markAllSeen(userDefaults)
            if SurroundTheme.sellsPaidThemes, store.themeProducts.isEmpty {
                store.fetchProducts()
            }
        }
    }
}

// MARK: - A locked theme's page

extension SurroundTheme {
    /// One line about a paid theme, for its page. A common material name
    /// (ice, wool, glass) is fine, and the translations use one where "icy",
    /// "woolly" or "glassy" reads oddly. A rarer name of a material is not.
    var storeDescription: String? {
        switch pickerTheme {
        case .frostPine:
            String(localized: "A frosted board on fresh snow, with pine branches and icy stones.", comment: "Description of the Frost & Pine theme on its page. A common material name is fine (ice); name no rarer one.")
        case .feltMeadow:
            String(localized: "A meadow of soft felt and wildflowers, with woolly stones.", comment: "Description of the Felt Meadow theme on its page. A common material name is fine (felt, wool); name no rarer one.")
        case .christmasKeepsakes:
            String(localized: "A Christmas table by a frosted window, with glassy red and white stones.", comment: "Description of the Christmas Keepsakes theme on its page. A common material name is fine (glass); name no rarer one.")
        default:
            nil
        }
    }
}

/// How a locked theme looks in Light and Dark, one line about it, and the
/// two ways to get it: any Supporter tier first, its own purchase second.
struct ThemePageView: View {
    let theme: SurroundTheme
    @ObservedObject var store: SurroundService
    /// False where the page was opened from the demo game itself.
    var offersDemo = true
    @State private var showingSupporter = false
    @Environment(\.demoGames) private var demoGames
    #if targetEnvironment(macCatalyst)
    @Environment(\.openMacDemo) private var openMacDemo
    @AppStorage(SettingKey<String>.gameTheme.name, store: userDefaults)
    private var savedThemeID = SurroundTheme.standard.rawValue
    #endif

    private var state: ThemePurchaseState { store.purchaseState(for: theme) }
    private var product: ThemeProduct? { store.themeProducts[theme.pickerTheme.rawValue] }
    private var owned: Bool { store.themeEntitlements.owns(theme) }
    private var unlocked: Bool { store.themeEntitlements.unlocks(theme) }
    private var buying: Bool { state == .buying }

    private func preview(_ scheme: ColorScheme, caption: Text) -> some View {
        VStack(spacing: 6) {
            ThemePreviewTile(theme: theme, aspect: previewAspect)
                .environment(\.colorScheme, scheme)
            caption
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: previewAspect == 1 ? 200 : 236)
    }

    private var purchased: some View {
        Label {
            Text("Purchased", comment: "Under a theme's name, and beside it on its page: the theme was bought")
        } icon: {
            Image(systemName: "checkmark")
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(.fill.tertiary))
    }

    @ViewBuilder private var buyLabel: some View {
        switch state {
        case .buying:
            HStack(spacing: 8) {
                ProgressView()
                Text("Buying \(theme.title)…", comment: "The buy button while a theme's purchase is under way; %@ is a theme name")
            }
        case .waitingForApproval:
            Text("Waiting for approval", comment: "The buy button while an Ask to Buy purchase waits for a family organizer's approval")
        case .idle, .failed:
            if let product {
                Text("Buy only \(theme.title) · \(product.displayPrice)", comment: "Button that buys one theme for good; the first %@ is a theme name, the second a price such as $2.99")
            } else {
                Text("Buy only \(theme.title)", comment: "The buy button while prices could not be loaded; %@ is a theme name")
            }
        }
    }

    @ViewBuilder private var offers: some View {
        SupporterThemesOffer(
            message: Text("Any Supporter tier unlocks \(theme.title) and every other theme, along with push notifications for correspondence games.", comment: "Offer on a locked theme's page; %@ is a theme name"),
            store: store
        ) {
            showingSupporter = true
        }
        .disabled(buying)
        .opacity(buying ? 0.45 : 1)

        Button {
            store.buy(theme)
        } label: {
            buyLabel
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.bordered)
        .disabled(product == nil || state == .buying || state == .waitingForApproval || store.processingTransaction)
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeBuy)

        Group {
            if state == .failed {
                Text("The purchase could not be completed. Try again.", comment: "Under the buy button after a theme's purchase failed")
                    .foregroundStyle(Color.readableWarning)
            } else if state == .waitingForApproval {
                Text("\(theme.title) will unlock when the purchase is approved.", comment: "Under the buy button while an Ask to Buy purchase waits for approval; %@ is a theme name")
                    .foregroundStyle(.secondary)
            } else if product == nil, store.fetchingProducts {
                ProgressView()
            } else if product == nil {
                VStack(spacing: 4) {
                    Text("Prices could not be loaded from the App Store.", comment: "Under the buy button when the App Store could not be reached")
                        .foregroundStyle(Color.readableWarning)
                    Button {
                        store.fetchProducts()
                    } label: {
                        Text("Try again")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                }
            } else {
                Text("One-time purchase. It stays yours without a subscription.", comment: "Under the button that buys one theme")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)

        RestoreThemePurchases(store: store)
            .disabled(buying)
            .opacity(buying ? 0.45 : 1)
    }

    #if targetEnvironment(macCatalyst)
    private let previewAspect: CGFloat = 1.76
    private var previewLayout: AnyLayout { AnyLayout(VStackLayout(spacing: 14)) }
    #else
    private let previewAspect: CGFloat = 1
    private var previewLayout: AnyLayout { AnyLayout(HStackLayout(alignment: .top, spacing: 12)) }
    #endif

    private var previews: some View {
        previewLayout {
            if theme.colorScheme == .dark {
                preview(.dark, caption: Text("Always dark", comment: "Accessibility value of a theme that stays dark in Light Mode"))
            } else {
                preview(.light, caption: Text("Light", comment: "Caption of a theme's preview in Light Mode"))
                preview(.dark, caption: Text("Dark", comment: "Caption of a theme's preview in Dark Mode"))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            theme.colorScheme == .dark
                ? Text(verbatim: theme.title)
                : Text("\(theme.title) in Light and Dark", comment: "Accessibility label of a theme's two previews; %@ is a theme name")
        )
        .accessibilityValue(
            theme.colorScheme == .dark
                ? Text("Always dark", comment: "Accessibility value of a theme that stays dark in Light Mode")
                : Text(verbatim: "")
        )
    }

    @ViewBuilder private var details: some View {
        HStack(spacing: 10) {
            Text(verbatim: theme.title)
                .font(.title.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            if owned { purchased }
        }
        if let description = theme.storeDescription {
            Text(verbatim: description)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if offersDemo {
            Button {
                #if targetEnvironment(macCatalyst)
                if let openMacDemo {
                    openMacDemo(DemoGamePresentation(initialTheme: theme, tab: .theme, store: store))
                    return
                }
                #endif
                demoGames?.open(on: theme, store: store)
            } label: {
                #if targetEnvironment(macCatalyst)
                Label("Try it in a demo game", systemImage: "square.grid.3x3")
                #else
                Text("Try it in a demo game", comment: "Link on a theme's page that opens the demo game wearing the theme")
                    .foregroundStyle(.tint)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                #endif
            }
            #if targetEnvironment(macCatalyst)
            .buttonStyle(.bordered)
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeTryDemo)
        }

        if unlocked {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    // A theme that only comes with a tier locks again
                    // when the tier ends, so it is not called theirs.
                    Group {
                        if store.themeEntitlements.comesOnlyWithTier(theme) {
                            Text("\(theme.title) comes with your Supporter tier", comment: "Heading on a theme's page for a Supporter who has not bought the theme itself; %@ is a theme name")
                        } else {
                            Text("\(theme.title) is yours", comment: "Heading on a theme's page once the person has bought it, or a family member shares it; %@ is a theme name")
                        }
                    }
                    .font(.headline)
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeHolding)
                    #if targetEnvironment(macCatalyst)
                    // A purchase, a restore and a tier can leave different
                    // selections. Read the game's saved choice in every case.
                    LabeledContent {
                        Text(verbatim: SurroundTheme.current(storedID: savedThemeID).pickerTheme.title)
                            .fontWeight(.semibold)
                    } label: {
                        Text("Your theme")
                    }
                    .font(.subheadline)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeSavedSelection)
                    #endif
                    Text("Change your theme any time in Appearance.", comment: "Under the heading that a theme is the person's")
                        .font(.subheadline)
                }
            } icon: {
                Image(systemName: "checkmark.circle").foregroundStyle(Color.accentColor)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor.opacity(0.12)))
            if !store.themeEntitlements.hasSupporterTier, store.canMakePayments {
                Button {
                    showingSupporter = true
                } label: {
                    HStack {
                        Text("Every other theme with Supporter", comment: "Link on a bought theme's page to the Supporter tiers")
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    }
                    .frame(minHeight: 34)
                }
                .buttonStyle(.bordered)
            }
        } else if !store.canMakePayments {
            Text("Purchases are not allowed on this device, so \(theme.title) cannot be bought here. You can still try it in a demo game. If it is already yours, restore your purchases.", comment: "On a locked theme's page when purchases are turned off on the device, above Restore Purchases; %@ is a theme name")
                .font(.subheadline)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.fill.tertiary))
            RestoreThemePurchases(store: store)
        } else {
            offers
        }
    }

    var body: some View {
        ScrollView {
            #if targetEnvironment(macCatalyst)
            HStack(alignment: .top, spacing: 22) {
                previews.frame(width: 236)
                VStack(alignment: .leading, spacing: 12) { details }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            #else
            VStack(alignment: .leading, spacing: 14) {
                previews
                details
            }
            .padding()
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
            #endif
        }
        .navigationTitle(Text(verbatim: theme.title))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.screenThemePage)
        .appNavigationDestination(isPresented: $showingSupporter) {
            SupporterView(offersSingleThemes: false).environmentObject(store)
        }
        .onAppear {
            // Only where a price is shown, and again when either one is missing.
            if !unlocked, store.canMakePayments, product == nil || store.supporterProducts.isEmpty {
                store.fetchProducts()
            }
        }
        .onDisappear {
            store.clearFailedPurchase(of: theme)
        }
        // The page presents the demo it offers, over whatever sheet holds
        // it. A page opened from the demo itself offers none and hosts none.
        .demoGameHost(offersDemo ? demoGames : nil, depth: 2)
    }
}

/// A theme's page with Done for a picker with no navigation stack.
struct ThemePageSheet: View {
    let theme: SurroundTheme
    @ObservedObject var store: SurroundService
    let done: () -> Void

    var body: some View {
        AppNavigationStack {
            ThemePageView(theme: theme, store: store)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(action: done) {
                            Text("Done")
                        }
                        .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeSheetDone)
                    }
                }
        }
    }
}

#if DEBUG
/// `--surround-ui-theme-page <theme>`: opens that theme's page once at
/// launch, in the sheet a theme row opens it in. An offline run buys nothing,
/// so this is its only way to the page of a theme the person can already use.
struct ThemePageDebugOpener: ViewModifier {
    @EnvironmentObject private var store: SurroundService
    @EnvironmentObject private var nav: NavigationService
    @State private var page: SurroundTheme?
    private static var hasOpened = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !Self.hasOpened, SurroundUITestContract.isEnabled,
                      let theme = SurroundTheme.uiTesting(
                        named: SurroundUITestContract.themePageLaunchArgument,
                        in: ProcessInfo.processInfo.arguments
                      ) else { return }
                Self.hasOpened = true
                #if targetEnvironment(macCatalyst)
                nav.showMacStore(.theme(theme.pickerTheme))
                #else
                page = theme.pickerTheme
                #endif
            }
            .sheet(item: $page) { theme in
                ThemePageSheet(theme: theme, store: store) {
                    page = nil
                }
                .takesNavigation(of: nav)
            }
    }
}
#endif

// MARK: - Home, after a theme in use locked again

/// Says once why Surround is back on Classic. The pickers keep their own line
/// for as long as the theme stays locked.
struct ThemeLapseCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: SurroundService
    #if targetEnvironment(macCatalyst)
    @EnvironmentObject private var nav: NavigationService
    #endif
    @AppStorage(SettingKey<LostTheme>.lostTheme.name, store: userDefaults)
    private var lostThemeData: Data?
    /// The card is gone once it has been answered, so its host shows the tiers.
    let seeTiers: () -> Void

    init(store: SurroundService = .active, seeTiers: @escaping () -> Void) {
        self.store = store
        self.seeTiers = seeTiers
    }

    private var lost: LostTheme? {
        guard let lostThemeData, let lost = try? JSONDecoder().decode(LostTheme.self, from: lostThemeData),
              !lost.announced, let theme = lost.theme, !store.themeEntitlements.unlocks(theme) else {
            return nil
        }
        return lost
    }

    /// The tiers are offered only where they can be bought.
    private func offersTiers(_ lost: LostTheme) -> Bool {
        lost.reason == .tierEnded && store.canMakePayments
    }

    @ViewBuilder private func actions(_ lost: LostTheme) -> some View {
        if offersTiers(lost) {
            Button {
                markAnnounced()
                seeTiers()
            } label: {
                Text("See Supporter tiers", comment: "Button on the Home card after a Supporter tier ended")
                    .frame(minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            #if targetEnvironment(macCatalyst)
            if let theme = lost.theme {
                Button {
                    guard nav.canPresentMacSheet else { return }
                    nav.showMacStore(.theme(theme.pickerTheme))
                    markAnnounced()
                } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: theme.title)
                        Image(systemName: "chevron.forward").accessibilityHidden(true)
                    }
                    .frame(minHeight: 30)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeLapseDetails)
            }
            #endif
        }
        Button {
            withAnimation(reduceMotion ? nil : .default) { markAnnounced() }
        } label: {
            // A key of its own: "Dismiss" also answers an alert, where some
            // languages say "No" or "Cancel".
            Text(String(localized: "theme.lapse.dismiss", defaultValue: "Dismiss",
                        comment: "Button on the Home card about a theme that locked again: puts the card away"))
                .frame(minHeight: 30)
        }
        .buttonStyle(.bordered)
    }

    private func markAnnounced() {
        guard var lost else { return }
        lost.announced = true
        userDefaults[.lostTheme] = lost
    }

    var body: some View {
        if let lost, let theme = lost.theme {
            VStack(alignment: .leading, spacing: 6) {
                switch lost.reason {
                case .tierEnded:
                    Text("Your Supporter tier ended", comment: "Heading of the card on Home after a Supporter tier ended while one of its themes was in use")
                        .font(.headline)
                    Text("\(theme.title) is locked again, so Surround is back on Classic.", comment: "Body of the card on Home after a Supporter tier ended; %@ is a theme name, Classic is the default theme's name")
                        .font(.subheadline)
                case .purchaseGone:
                    Text("\(theme.title) is no longer available", comment: "Heading of the card on Home after a theme's purchase was refunded or is no longer shared; %@ is a theme name")
                        .font(.headline)
                    Text("Its purchase is no longer on this Apple Account, so Surround is back on Classic.", comment: "Body of the card on Home after a theme's purchase was refunded or is no longer shared; Classic is the default theme's name")
                        .font(.subheadline)
                }
                // Side by side where both fit; one above the other on a
                // narrow phone at the largest text sizes.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions(lost) }
                    VStack(alignment: .leading, spacing: 8) { actions(lost) }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.top, 4)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Home's own card, as its game rows wear.
            .modifier(HomeCard())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.themeLapseCard)
            // Inside the condition: no card, no space.
            .padding(.top, 8)
        }
    }
}
