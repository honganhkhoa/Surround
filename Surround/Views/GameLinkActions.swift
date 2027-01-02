//
//  GameLinkActions.swift
//  Surround
//

import SwiftUI
import UniformTypeIdentifiers

/// Export only the public web address of the game. No cookies, board
/// snapshots, private messages or account information go into a drag.
struct GameLinkDrag: ViewModifier {
    let url: URL?

    func body(content: Content) -> some View {
        if WindowCommandHost.isSupported, let url {
            content.draggable(url)
        } else {
            content
        }
    }
}

struct GameLinkActions: View {
    let url: URL

    var body: some View {
        Button { Self.copy(url) } label: {
            Label("Copy Game Link", systemImage: "link")
        }
        .accessibilityIdentifier("game.menu.copyLink")
        ShareLink(item: url) {
            Label("Share…", systemImage: "square.and.arrow.up")
        }
        .accessibilityIdentifier("game.menu.share")
    }

    static func copy(_ url: URL) {
        UIPasteboard.general.setItems([OGSGameLink.pasteboardItem(for: url)])
    }
}

extension CommandWindow {
    /// Anchor the sheet to the game whose File menu opened it, even
    /// when this is a dedicated window on another display.
    func share(_ url: URL) {
        guard acceptsCommands, let host = window?.rootViewController else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = host.view
            popover.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.safeAreaInsets.top, width: 1, height: 1)
            popover.permittedArrowDirections = .up
        }
        host.present(sheet, animated: true)
    }
}

/// Paste is always an explicit user action in an ordinary text field.
/// Opening the dialog neither reads the pasteboard nor claims ⌘V from
/// chat, search or other editors.
private struct OpenGameLink: View {
    let complete: (OGSGameLink) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var editing: Bool

    static var example: String { "\(OGSEnvironment.current.rootURL.absoluteString)/game/12345" }

    private func open() {
        guard let link = OGSGameLink(text) else {
            // Restore the insertion point after Return ends editing.
            Task { @MainActor in editing = true }
            return
        }
        complete(link)
        dismiss()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Open Game Link", systemImage: "link")
                .font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                TextField(text: $text, prompt: Text(verbatim: Self.example).fieldExample()) { Text("Game link") }
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($editing)
                    .onSubmit(open)
                    .accessibilityIdentifier("game.link.input")
                if !text.isEmpty && OGSGameLink(text) == nil {
                    Text("Use a game link like \(Self.example)")
                        .font(.callout)
                        .systemSecondaryText()
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("game.link.invalid")
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Open game", action: open)
                    #if targetEnvironment(macCatalyst)
                    .buttonStyle(.borderedProminent)
                    .tint(SurroundTheme.standard.prominentActionFill)
                    #endif
                    .keyboardShortcut(.defaultAction)
                    .disabled(OGSGameLink(text) == nil)
                    .accessibilityIdentifier("game.link.open")
            }
        }
        .padding(24)
        #if targetEnvironment(macCatalyst)
        .frame(width: 452)
        #endif
        .presentationSizing(.fitted)
        .onAppear { editing = true }
    }
}

/// The receiving window validates the link only once, then routes through
/// the same account and dedicated-game lookup as a notification.
struct GameLinkReceiver: ViewModifier {
    @ObservedObject var window: CommandWindow
    @ObservedObject var stack: StackRouter
    @EnvironmentObject private var nav: NavigationService
    @EnvironmentObject private var ogs: OGSService
    @Environment(\.openWindow) private var openWindow
    @State private var targeted = false
    @State private var drop = GameLinkDrop()
    @State private var requested: (OGSGameLink, GameLinkDrop.Destination)?
    @State private var invalid = false
    @State private var replacement: (AppRoute, GameLinkDrop.Destination)?

    private var destination: GameLinkDrop.Destination {
        .init(window: nav.announcerWindow, accountID: ogs.user?.id, root: nav.rootView,
              path: stack.path, gameID: stack.path.last.flatMap { stack.pages[$0]?.gameID },
              ticket: stack.path.last.flatMap { stack.pages[$0]?.ticket })
    }

    private var accepts: Bool {
        nav.canUseWindowCommands && ogs.superchatCover == nil && window.window?.windowScene != nil
    }

    private func route(_ link: OGSGameLink) {
        guard accepts, let route = link.route(ownGame: ogs.activeGames[link.gameID] != nil) else { return }
        AppWindowCoordinator.shared.openLocalGame(route, in: nav) { key in
            if AppWindowCoordinator.supportsGameWindows {
                AppWindowCoordinator.shared.show(key, using: openWindow)
            } else {
                replacement = (route, destination)
            }
        }
    }

    private func afterDismiss() {
        defer { requested = nil }
        if let (link, origin) = requested, origin == destination { route(link) }
    }

    private func receive(_ items: [NSItemProvider]) -> Bool {
        guard accepts, !window.isEditingText,
              !window.showsGameLink, !invalid, replacement == nil,
              window.window?.rootViewController?.presentedViewController == nil,
              let item = GameLinkDrop.Item(items) else { return false }
        // Item has already started the provider reads. Only waiting for
        // them and deciding where to navigate can outlive this callback.
        drop.begin(item, in: destination)
        return true
    }

    private func readDrop(_ request: GameLinkDrop.Request?) async {
        guard let request, !Task.isCancelled else { return }
        let link = await request.item.load()
        guard !Task.isCancelled, drop.finish(request.id, in: destination), accepts, !window.isEditingText,
              !window.showsGameLink, replacement == nil,
              window.window?.rootViewController?.presentedViewController == nil else { return }
        guard let link else { invalid = true; return }
        route(link)
    }

    func body(content: Content) -> some View {
        content
            .appReviewPresentationBlocked(window.showsGameLink || invalid || replacement != nil)
            #if targetEnvironment(macCatalyst)
            .localMacPresentation(window.showsGameLink || invalid || replacement != nil)
            #endif
            .onDrop(of: [.url, .plainText], isTargeted: $targeted, perform: receive)
            .task(id: drop.pending?.id) { [request = drop.pending] in
                await readDrop(request)
            }
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(.tint, lineWidth: 3)
                        .padding(3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .sheet(isPresented: $window.showsGameLink, onDismiss: afterDismiss) {
                OpenGameLink { requested = ($0, destination) }
            }
            .alert("Couldn’t open game link", isPresented: $invalid) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Use a game link like \(OpenGameLink.example)")
            }
            .alert("Open game in this window?", isPresented: Binding(
                get: { replacement != nil }, set: { if !$0 { replacement = nil } }
            ), presenting: replacement) { target in
                Button("Open game") {
                    guard target.1 == destination, accepts else { return }
                    nav.requestGameOpen(target.0)
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Opening the link here can discard an unplayed stone or unsent message.")
            }
            .onChange(of: window.showsGameLink || !accepts) { _, blocked in
                if blocked { drop.cancel() }
            }
            .onChange(of: destination) { _, _ in
                drop.cancel()
                replacement = nil
            }
            .onDisappear {
                drop.cancel()
                requested = nil
            }
    }
}
