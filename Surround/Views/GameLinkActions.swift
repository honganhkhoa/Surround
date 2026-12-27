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
        UIPasteboard.general.setItems([[
            UTType.url.identifier: url as NSURL,
            UTType.utf8PlainText.identifier: url.absoluteString
        ]])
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

@MainActor
final class GameLinkPresenter: ObservableObject {
    @Published var showsField = false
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
        guard let link = OGSGameLink(text) else { return }
        complete(link)
        dismiss()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Open Game Link", systemImage: "link")
                .font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                TextField(text: $text, prompt: Text(verbatim: Self.example)) { Text("Game link") }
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
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("game.link.invalid")
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Open game", action: open)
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
    let window: CommandWindow
    @ObservedObject var presenter: GameLinkPresenter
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
              pendingOpen: nav.pendingGameOpen?.id)
    }

    private var accepts: Bool {
        nav.canUseWindowCommands && ogs.superchatCover == nil && window.window?.windowScene != nil
    }

    private func route(_ link: OGSGameLink) {
        guard accepts, let route = link.route(ownGame: ogs.activeGames[link.gameID] != nil) else { return }
        let hub = AppWindowCoordinator.shared
        let key = GameWindowID.game(link.gameID)
        if hub.focusGame(key) { return }
        switch nav.placement(forGameLink: route) {
        case .current:
            break
        case .staged(let tab):
            nav.select(tab)
        case .inTab:
            nav.requestGameOpen(route)
        case .separate:
            if AppWindowCoordinator.supportsGameWindows {
                openWindow(id: GameWindowID.groupID, value: key)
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
        guard items.count == 1, let item = items.first, accepts, !window.isEditingText,
              !presenter.showsField, !invalid, replacement == nil,
              window.window?.rootViewController?.presentedViewController == nil else { return false }
        let ticket = drop.begin(in: destination)
        let completion: @MainActor (String?) -> Void = { value in
            guard drop.finish(ticket, in: destination), accepts, !window.isEditingText,
                  !presenter.showsField, replacement == nil,
                  window.window?.rootViewController?.presentedViewController == nil else { return }
            guard let value, let link = OGSGameLink(value) else { invalid = true; return }
            route(link)
        }
        if item.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            // Ask for the URL representation alone. In particular, never
            // read a file or interpret a file URL as a web shortcut.
            _ = item.loadObject(ofClass: URL.self) { url, _ in
                let value = url?.absoluteString
                Task { @MainActor in completion(value) }
            }
        } else if item.canLoadObject(ofClass: String.self) {
            _ = item.loadObject(ofClass: String.self) { text, _ in
                Task { @MainActor in completion(text) }
            }
        } else {
            drop.cancel()
            return false
        }
        return true
    }

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.url, .plainText], isTargeted: $targeted, perform: receive)
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(.tint, lineWidth: 3)
                        .padding(3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .sheet(isPresented: $presenter.showsField, onDismiss: afterDismiss) {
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
