#!/usr/bin/env python3
"""Debug view-tree check tests read Swift written here and temporary folders only."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import textwrap
import unittest

sys.dont_write_bytecode = True
SCRIPT = Path(__file__).resolve().parents[1] / "validate-debug-view-tree.py"
spec = importlib.util.spec_from_file_location("debug_view_tree", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


def blocks(swift):
    return check.blocks_of(textwrap.dedent(swift))


def classes(swift):
    return [(block["class"], block["where"]) for block in blocks(swift)]


class ViewTreeBlockTests(unittest.TestCase):
    def test_modifiers_added_to_a_chain_are_reported(self):
        # Version 2.4's shape: diagnostics between an inner onAppear and the modifiers outside it.
        found = blocks("""
            struct GameDetailView: View {
                var body: some View {
                    content
                        .onAppear { load() }
                        #if DEBUG && MAIN_APP
                        .surroundAnimationObservation("game.detail", ownerID: id)
                        .surroundAnimationState("detail", value: "compact=\\(compact)", ownerID: id)
                        #endif
                        .modifier(TabBarHidden())
                }
            }
        """)
        self.assertEqual([(block["class"], block["where"], block["parts"], block["line"]) for block in found],
                         [("modifier", "GameDetailView.body", 2, 6)])
        self.assertEqual(found[0]["starts"], '.surroundAnimationObservation("game.detail", ownerID: id')

    def test_only_debug_and_simulator_conditions_are_read(self):
        swift = """
            struct Row: View {
                var body: some View {
                    Text("row")
                        #if %s
                        .overlay(Probe())
                        #endif
                }
            }
        """
        for condition in ("DEBUG", "!DEBUG", "DEBUG && MAIN_APP", "targetEnvironment(simulator)",
                          "(DEBUG && OGS_BETA) || BETA_TESTS", "SURROUND_ANIMATION_DIAGNOSTICS && DEBUG"):
            self.assertEqual(classes(swift % condition), [("modifier", "Row.body")], condition)
        for condition in ("SURROUND_ANIMATION_DIAGNOSTICS", "targetEnvironment(macCatalyst)", "os(iOS)", "MAIN_APP",
                          "canImport(SwiftUI, _version: 8.0)", "DEBUGGING"):
            self.assertEqual(classes(swift % condition), [], condition)

    def test_every_branch_of_a_debug_block_counts(self):
        self.assertEqual(classes("""
            struct Row: View {
                var body: some View {
                    Text("row")
                        #if os(iOS)
                        .padding()
                        #elseif DEBUG
                        .border(.red)
                        #endif
                }
                var footer: some View {
                    #if DEBUG
                    let title = "debug"
                    #else
                    Text("release")
                    #endif
                }
            }
        """), [("modifier", "Row.body"), ("view", "Row.footer")])

    def test_statements_in_bodies_that_build_views_are_reported(self):
        self.assertEqual(classes("""
            struct Row: View {
                var body: some View {
                    VStack {
                        Text("row")
                        #if DEBUG
                        if Flags.showsBadge { DebugBadge() }
                        #endif
                    }
                    .toolbar {
                        #if DEBUG
                        ToolbarItem { DebugButton() }
                        #endif
                    }
                }
                @ViewBuilder private func avatar() -> some View {
                    #if DEBUG && MAIN_APP
                    if Contract.isCapturing { FixtureAvatar() } else { remoteAvatar }
                    #else
                    remoteAvatar
                    #endif
                }
                var commands: some Commands {
                    #if DEBUG
                    DebugMenu()
                    #endif
                }
                func route(_ route: Route) -> AnyView {
                    switch route {
                    case .home: return AnyView(Home())
                    #if DEBUG
                    case .gallery: return AnyView(Gallery())
                    #endif
                    }
                }
            }
        """), [("view", "Row.body"), ("view", "Row.body"), ("view", "Row.avatar"), ("view", "Row.commands"),
               ("view", "Row.route")])

    def test_a_wrapper_that_returns_self_in_release_is_reported(self):
        # The diagnostics modifiers' own shape, had Release been given a plain twin.
        self.assertEqual(classes("""
            extension View {
                @ViewBuilder
                func surroundAnimationObservation(_ name: String) -> some View {
                    #if DEBUG
                    if Diagnostics.isEnabled { modifier(Observation(name: name)) } else { self }
                    #else
                    self
                    #endif
                }
            }
        """), [("view", "View.surroundAnimationObservation")])

    def test_code_that_builds_no_views_is_left_alone(self):
        self.assertEqual({kind for kind, _ in classes("""
            struct Row: View {
                var body: some View {
                    #if DEBUG
                    let drawnRow = audit?.row ?? hoveredRow
                    #else
                    let drawnRow = hoveredRow
                    #endif
                    Text("\\(drawnRow)")
                        .onAppear {
                            #if DEBUG && MAIN_APP
                            Diagnostics.record("row.appeared")
                            #endif
                            load()
                        }
                        .onChange(of: value) { _, newValue in
                            #if DEBUG
                            if Flags.logs { print(newValue) }
                            #endif
                        }
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                            #if DEBUG
                            Probe.shared.record(size)
                            #endif
                        }
                    Button {
                        #if DEBUG
                        Diagnostics.record("row.tapped")
                        #endif
                        open()
                    } label: {
                        Text("Open")
                    }
                    Button(action: {
                        #if DEBUG
                        Diagnostics.record("row.tapped")
                        #endif
                    }) { Text("Open") }
                }
                private var isFrozen: Bool {
                    #if DEBUG
                    return Fixtures.selected != nil
                    #else
                    return false
                    #endif
                }
                func load() {
                    DispatchQueue.main.async {
                        #if DEBUG
                        Diagnostics.record("row.loaded")
                        #endif
                    }
                    #if DEBUG
                    switch state {
                    case .ready: Diagnostics.record("ready")
                    default: break
                    }
                    #endif
                }
                func identifiers() -> some Sequence<Int> {
                    #if DEBUG
                    fixtureIdentifiers()
                    #else
                    liveIdentifiers()
                    #endif
                }
            }
        """)}, {"code"})

    def test_a_semicolon_ends_a_statement(self):
        swift = """
            struct Row: View {
                var body: some View {
                    VStack {
                        Text("row")
                        #if DEBUG
                        %s
                        #endif
                    }
                }
            }
        """
        self.assertEqual(classes(swift % "let _ = 1; DebugBadge()"), [("view", "Row.body")])
        self.assertEqual(classes(swift % "let first = 1; let second = 2;"), [("code", "Row.body")])
        # So the statement that leads to a brace starts after one.
        self.assertEqual(classes("""
            struct Row: View {
                var body: some View {
                    var count: Int; VStack {
                        #if DEBUG
                        DebugBadge()
                        #endif
                    }
                }
            }
        """), [("view", "Row.body")])

    def test_a_line_that_ends_a_type_ends_its_statement(self):
        # Int?, UILabel! and Set<Int> end a line with an operator that takes nothing after it, so the
        # next line is another declaration: the block is in badge, not in selected.
        swift = """
            struct Host: View {
                var selected: %s
                var badge: some View {
                    Text("badge")
                        #if DEBUG
                        .overlay(Probe())
                        #endif
                }
                var body: some View { badge }
            }
        """
        for written in ("Int?", "UILabel!", "Set<Int>", "Binding<Int?>", "(() -> Void)?", "Int"):
            self.assertEqual(classes(swift % written), [("modifier", "Host.badge")], written)
        # A declaration after such a line is read: the view that this block declares twice, and the
        # member that it writes with two types.
        self.assertEqual(classes("""
            #if DEBUG
            var lastBadge: String?
            struct Badge: View { var body: some View { Text("debug").onAppear { lastBadge = "debug" } } }
            #else
            var lastBadge: String?
            struct Badge: View { var body: some View { Text("release") } }
            #endif
        """), [("definition", "")])
        found = blocks("""
            struct Host: View {
                #if DEBUG
                var seen: Set<Int>
                var badge: Text
                #else
                var seen: Set<Int>
                var badge: Image
                #endif
                var body: some View { badge }
            }
        """)
        self.assertEqual([block["detail"] for block in found], ["declares badge with a different type by configuration"])
        # A line that an operator leaves open goes on: a spaced operator, try? and as!, a value, and
        # an arrow however it is spaced.
        swift = """
            struct Host: View {
                var body: some View {
                    VStack {
                        #if DEBUG
                        %s
                        #endif
                    }
                }
            }
        """
        for statement in ("let total = first +\n second", "let data = try?\n encode(value)", "let row = value as!\n Row",
                          "let wide = width >\n limit", "let size: CGSize =\n measured", "let label = isOn ?\n on : off",
                          "let make: (Int)->\n Row"):
            self.assertEqual(classes(swift % statement), [("code", "Host.body")], statement)

    def test_an_if_or_a_switch_becomes_a_view_whatever_it_holds(self):
        swift = """
            struct Row: View {
                var body: some View {
                    VStack {
                        Text("row")
                        #if DEBUG
                        %s
                        #endif
                    }
                }
            }
        """
        for statement in ("if verbose {}", 'if verbose { let _ = print("body") }',
                          'switch state { default: let _ = print("state") }'):
            self.assertEqual(classes(swift % statement), [("view", "Row.body")], statement)
        self.assertEqual(classes(swift % 'let _ = print("body")'), [("code", "Row.body")])

    def test_a_leading_dot_is_reported_wherever_it_stands(self):
        # Also where no views are built: a view made for UIKit takes its modifiers in such places, and
        # the check cannot tell them from another value's members.
        self.assertEqual(classes("""
            func ordered(_ values: [Int]) -> [Int] {
                values
                    #if DEBUG
                    .sorted()
                    #endif
            }

            final class Coordinator {
                func makeController() -> UIViewController {
                    let content = Content()
                        #if DEBUG
                        .overlay(Probe())
                        #endif
                    return UIHostingController(rootView: content)
                }
            }
        """), [("modifier", "ordered"), ("modifier", "Coordinator.makeController")])

    def test_a_closure_is_read_by_its_name_then_by_its_contents(self):
        swift = """
            struct Row: View {
                var body: some View {
                    Text("row").%s {
                        %s
                        #if DEBUG
                        Probe.shared.touch()
                        #endif
                    }
                }
            }
        """
        # A closure that says nothing about itself builds views when a view's body encloses it.
        self.assertEqual(classes(swift % ("whenReady", "")), [("view", "Row.body")])
        self.assertEqual(classes(swift % ("whenReady", "value in")), [("view", "Row.body")])
        # An assignment, guard or return shows that it runs code.
        self.assertEqual(classes(swift % ("whenReady", "latest = value")), [("code", "Row.body")])
        self.assertEqual(classes(swift % ("whenReady", "value in\n guard value else { return }")), [("code", "Row.body")])
        # So does a name that takes an action, and an action label.
        self.assertEqual(classes(swift % ("task", "")), [("code", "Row.body")])
        self.assertEqual(classes(swift % ("gesture(tap) { } perform:", "")), [("code", "Row.body")])
        # A view builder's name wins even inside code, and so does another capitalized name whose
        # closure shows no sign of code.
        self.assertEqual(classes("""
            final class Coordinator {
                func makeController() -> UIViewController {
                    let cancellable = publisher.sink { value in
                        #if DEBUG
                        Probe.shared.touch()
                        #endif
                    }
                    host.rootView = AnyView(VStack {
                        #if DEBUG
                        DebugBadge()
                        #endif
                    })
                    host.banner = AnyView(Card {
                        #if DEBUG
                        DebugBadge()
                        #endif
                    })
                    return UIHostingController(rootView: Content().overlay {
                        #if DEBUG
                        DebugBadge()
                        #endif
                    })
                }
            }
        """), [("code", "Coordinator.makeController"), ("view", "Coordinator.makeController"),
               ("view", "Coordinator.makeController"), ("view", "Coordinator.makeController")])

    def test_a_content_closure_builds_views_even_when_it_returns(self):
        # With an explicit return a builder's closure is an ordinary one, and it still returns a view.
        swift = """
            struct Row: View {
                var body: some View {
                    %s
                        #if DEBUG
                        return AnyView(Text("row").onAppear { log() })
                        #else
                        return AnyView(Text("row"))
                        #endif
                    %s
                }
            }
        """
        for opening, closing in (
            ("VStack {", "}"),
            ("ForEach(labels, id: \\.self) { label -> AnyView in", "}"),
            ("GeometryReader { geometry in\n guard geometry.size.width > 0 else { return AnyView(EmptyView()) }", "}"),
            ('Text("row").overlay {', "}"),
            ('Section { Text("row") } footer: {', "}"),
            ("rows.whenReady { row -> AnyView in", "}"),
            ("rows.whenReady { (row: Row) -> some View in", "}"),
        ):
            self.assertEqual(classes(swift % (opening, closing)), [("view", "Row.body")], opening)
        # Any other closure that returns runs code: a callback, a drawing, a color for each trait.
        for opening, closing in (
            ("rows.whenReady { row in", "}"),
            ("rows.whenReady { row -> Row in", "}"),
            ("Canvas { context, size in", "}"),
            ("Color(UIColor { traits in", "})"),
        ):
            self.assertEqual(classes(swift % (opening, closing)), [("code", "Row.body")], opening)
        # A label that takes an action wins over the container it is written after, and a label the
        # check does not know is read by its closure's contents.
        self.assertEqual(classes("""
            struct Row: View {
                var body: some View {
                    Menu {
                        Button("Rename") { rename() }
                    } label: {
                        Text("More")
                    } primaryAction: {
                        #if DEBUG
                        Probe.shared.touch()
                        #endif
                        open()
                    }
                    Toggle(isOn: $isOn) {
                        Text("Sound")
                    } onFlip: {
                        #if DEBUG
                        Probe.shared.touch()
                        #endif
                        flips += 1
                    }
                }
            }
        """), [("code", "Row.body"), ("code", "Row.body")])

    def test_a_stored_closure_is_read_by_the_type_written_for_it(self):
        self.assertEqual(classes("""
            struct Host: View {
                let badge: some View = {
                    #if DEBUG
                    return Text("debug").onAppear { log() }
                    #else
                    return Text("release")
                    #endif
                }()
                private var wrap: (AnyView) -> AnyView = { view in
                    #if DEBUG
                    return AnyView(view.border(.red))
                    #else
                    return view
                    #endif
                }
                let title: String = {
                    #if DEBUG
                    return "debug"
                    #else
                    return "release"
                    #endif
                }()
                let open: some View = Button {
                    #if DEBUG
                    Probe.shared.touch()
                    #endif
                } label: { Text("Open") }
                var body: some View { badge }
            }
        """), [("view", "Host"), ("view", "Host"), ("code", "Host"), ("code", "Host")])

    def test_a_button_label_builds_views_but_its_action_does_not(self):
        self.assertEqual(classes("""
            struct Row: View {
                var body: some View {
                    Button(action: open) {
                        #if DEBUG
                        DebugLabel()
                        #endif
                    }
                    Button { open() } label: {
                        #if DEBUG
                        DebugLabel()
                        #endif
                    }
                }
            }
        """), [("view", "Row.body"), ("view", "Row.body")])

    def test_declarations_are_left_alone_and_stored_properties_of_views_are_named(self):
        self.assertEqual(classes("""
            #if DEBUG
            struct MarkerGallery: View {
                var body: some View { Text("gallery").overlay(Probe()) }
            }
            #endif

            struct Row: View {
                #if DEBUG && MAIN_APP
                @State private var observationID = UUID()
                #endif
                #if DEBUG
                var auditState: AuditState? = nil
                #endif
                #if DEBUG
                private var debugPanel: some View { Text("panel") }
                private func describe() -> String { "row" }
                #endif
                var body: some View { Text("row") }
            }

            final class Model {
                #if DEBUG
                var fixtureGames: [Game] = []
                #endif
            }
        """), [("declarations", ""), ("state", "Row"), ("state", "Row"), ("declarations", "Row"),
               ("declarations", "Model")])

    def test_a_view_defined_differently_by_configuration_is_reported(self):
        self.assertEqual(classes("""
            extension View {
                #if DEBUG
                func probed() -> some View { overlay(Probe()) }
                #else
                func probed() -> some View { self }
                #endif
            }

            #if DEBUG
            typealias Root = FixtureRoot
            #else
            typealias Root = ProductionRoot
            #endif

            #if DEBUG
            struct Badge: View { var body: some View { Text("debug") } }
            #else
            struct Badge: View { var body: some View { EmptyView() } }
            #endif

            enum Contract {
                #if DEBUG && MAIN_APP
                static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("--testing") }
                #else
                static let isEnabled = false
                #endif
            }
        """), [("definition", "View"), ("definition", ""), ("definition", ""), ("declarations", "Contract")])

    def test_a_view_defined_around_an_extension_or_in_two_blocks_is_reported(self):
        self.assertEqual(classes("""
            #if DEBUG
            extension View {
                func probed() -> some View { onAppear { log() } }
            }
            #else
            extension View {
                func probed() -> some View { self }
            }
            #endif
        """), [("definition", "")])
        # One block for each configuration: in one extension, and around one and inside another.
        self.assertEqual(classes("""
            extension View {
                #if DEBUG
                func traced() -> some View { onAppear { log() } }
                #endif
                #if !DEBUG
                func traced() -> some View { self }
                #endif
            }

            #if DEBUG
            extension Row {
                var badge: some View { DebugBadge() }
            }
            #endif
            extension Row {
                #if !DEBUG
                var badge: some View { EmptyView() }
                #endif
            }
        """), [("definition", "View"), ("definition", "View"), ("definition", ""), ("definition", "Row")])
        # Debug-only views have no other definition: two overloads under one condition, a view's body
        # in two Debug-only types, and a helper in an extension of its own.
        self.assertEqual(classes("""
            extension View {
                #if DEBUG
                func probe(_ name: String) -> some View { overlay(Probe(name)) }
                #endif
                #if DEBUG
                func probe(_ id: Int) -> some View { overlay(Probe(id)) }
                #endif
            }

            #if DEBUG
            struct Gallery: View { var body: some View { Text("gallery") } }
            #endif
            #if DEBUG && MAIN_APP
            struct Audit: View { var body: some View { Text("audit") } }
            #endif
            #if DEBUG
            extension Row {
                func debugPanel() -> some View { Text("panel") }
            }
            #endif
        """), [("declarations", "View"), ("declarations", "View"), ("declarations", ""), ("declarations", ""),
               ("declarations", "")])

    def test_a_member_written_with_two_types_is_reported(self):
        self.assertEqual(classes("""
            struct Host: View {
                #if DEBUG
                var probe: ProbeOverlay
                #else
                var probe: EmptyView
                #endif

                #if DEBUG
                func footer() -> ProbeOverlay { ProbeOverlay() }
                #else
                func footer() -> EmptyView { EmptyView() }
                #endif

                #if DEBUG
                var header: ProbeOverlay { ProbeOverlay() }
                #endif
                #if !DEBUG
                var header: EmptyView { EmptyView() }
                #endif

                var body: some View { Text("host").overlay(probe).background(footer()) }
            }
        """), [("definition", "Host")] * 4)
        # One written type says nothing, nor does a type the source leaves out. The check does not know
        # that Text is a view, so a Debug-only modifier in a function that returns one is code.
        self.assertEqual(classes("""
            struct Host: View {
                #if DEBUG
                var limit: Int { 3 }
                #else
                var limit: Int { 30 }
                #endif

                #if DEBUG
                let stored = ProbeOverlay()
                #else
                let stored = EmptyView()
                #endif

                func badge() -> Text {
                    #if DEBUG
                    Text("debug").bold()
                    #else
                    Text("release")
                    #endif
                }
                var body: some View { badge() }
            }
        """), [("declarations", "Host"), ("state", "Host"), ("code", "Host.badge")])

    def test_a_written_type_is_read_with_what_its_brackets_hold(self):
        # An array's element, a tuple's parts, a dictionary's value, a closure's parameters and a
        # function's result: [Text] and [Image] are two types.
        swift = """
            struct Host: View {
                #if DEBUG
                %s
                #else
                %s
                #endif
                var body: some View { Text("host") }
            }
        """
        for debug, release in (
            ("let rows: [Text]", "let rows: [Image]"),
            ("let pair: (Text, Int)", "let pair: (Image, Int)"),
            ("let byName: [String: Text]", "let byName: [String: Image]"),
            ("let show: (Text) -> Void", "let show: (Image) -> Void"),
            ("func cells() -> [Text] { [] }", "func cells() -> [Image] { [] }"),
        ):
            found = blocks(swift % (debug, release))
            self.assertEqual([block["class"] for block in found], ["definition"], debug)
            self.assertIn("with a different type by configuration", found[0]["detail"], debug)
        # One type on both sides says nothing, however it is spaced.
        self.assertEqual(classes(swift % ('let rows: [Text] = [Text("debug")]', "let rows: [ Text ] = [] // none")),
                         [("state", "Host")])
        self.assertEqual(classes("""
            struct Host: View {
                #if DEBUG
                let rows: [Text]
                #endif
                #if !DEBUG
                let rows: [Image]
                #endif
                var body: some View { Text("host") }
            }
        """), [("definition", "Host")] * 2)
        # A type that holds views in its brackets builds views. Declared for each configuration it is
        # a definition, and a Debug-only statement where its value is made is a view.
        self.assertEqual(classes("""
            struct Host: View {
                #if DEBUG
                func cells() -> [some View] { [Text("one").onAppear { log() }] }
                #else
                func cells() -> [some View] { [Text("one")] }
                #endif

                func rows() -> [some View] {
                    #if DEBUG
                    return [Text("one").onAppear { log() }]
                    #else
                    return [Text("one")]
                    #endif
                }
                var badge: (some View)? {
                    #if DEBUG
                    Text("debug").onAppear { log() }
                    #else
                    Text("release")
                    #endif
                }
                func items() -> [AnyView] {
                    var items = [AnyView(Text("one"))]
                    #if DEBUG
                    items.append(AnyView(Probe()))
                    #endif
                    return items
                }
                let footer: [AnyView] = {
                    #if DEBUG
                    return [AnyView(Probe())]
                    #else
                    return []
                    #endif
                }()
                var body: some View {
                    rows.whenReady { row -> [AnyView] in
                        #if DEBUG
                        return [AnyView(Text("row")), AnyView(Probe())]
                        #else
                        return [AnyView(Text("row"))]
                        #endif
                    }
                }
            }
        """), [("definition", "Host"), ("view", "Host.rows"), ("view", "Host.badge"), ("view", "Host.items"),
               ("view", "Host"), ("view", "Host.body")])
        # Of a function type, the result is what counts: a closure that takes a view and returns none
        # builds no views.
        self.assertEqual(classes("""
            struct Host: View {
                #if DEBUG
                let onShow: (AnyView) -> Void = { view in log(view) }
                #else
                let onShow: (AnyView) -> Void = { _ in }
                #endif
                let onHide: (AnyView) -> Void = { view in
                    #if DEBUG
                    log(view)
                    #endif
                }
                var body: some View { Text("host") }
            }
        """), [("declarations", "Host"), ("code", "Host")])

    def test_a_member_is_named_with_every_type_around_it(self):
        # One nested type reached two ways: in its braces, and by an extension written as Outer.Inner.
        self.assertEqual(classes("""
            struct Outer {
                struct Inner {
                    #if DEBUG
                    var badge: some View { DebugBadge() }
                    #endif
                }
            }
            #if !DEBUG
            extension Outer.Inner {
                var badge: some View { EmptyView() }
            }
            #endif
        """), [("definition", "Inner"), ("definition", "")])
        # The same for blocks inside such extensions: of one nested type, then of two.
        swift = """
            extension Outer.Inner {
                #if DEBUG
                var badge: some View { DebugBadge() }
                #endif
            }
            extension Outer.%s {
                #if !DEBUG
                var badge: some View { EmptyView() }
                #endif
            }
        """
        self.assertEqual(classes(swift % "Inner"), [("definition", "Outer")] * 2)
        self.assertEqual(classes(swift % "Other"), [("declarations", "Outer")] * 2)
        # Two nested types of one outer type, and two types that share their last name, are two types.
        self.assertEqual(classes("""
            #if DEBUG
            extension Theme.Board {
                var preview: some View { Text("board") }
            }
            #endif
            #if targetEnvironment(simulator)
            extension Theme.Stone {
                var preview: some View { Text("stone") }
            }
            #endif

            struct ListA {
                struct Row: View {
                    #if DEBUG
                    var marker: some View { Text("A") }
                    #endif
                    var body: some View { Text("row") }
                }
            }
            struct ListB {
                struct Row: View {
                    #if !DEBUG
                    var marker: some View { Color.clear }
                    #endif
                    var body: some View { Text("row") }
                }
            }
        """), [("declarations", ""), ("declarations", ""), ("declarations", "Row"), ("declarations", "Row")])
        # An extension declares its members and not its type: a Debug-only view, and an extension of it
        # under another Debug-only condition, are one type.
        self.assertEqual(classes("""
            #if DEBUG && MAIN_APP
            struct Gallery: View { var body: some View { Text("gallery") } }
            #endif
            #if DEBUG
            extension Gallery {
                func caption() -> String { "gallery" }
            }
            #endif
        """), [("declarations", ""), ("declarations", "")])
        # Within one file private declarations are compared like any other.
        self.assertEqual(classes("""
            #if DEBUG
            private func marker() -> some View { Text("debug") }
            #endif
            #if !DEBUG
            private func marker() -> some View { EmptyView() }
            #endif
        """), [("definition", "")] * 2)

    def test_nested_blocks_are_read_once(self):
        self.assertEqual(classes("""
            struct Row: View {
                var body: some View {
                    Text("row")
                        #if os(iOS)
                        #if DEBUG
                        .overlay(Probe())
                        #endif
                        #endif
                        #if DEBUG
                        #if targetEnvironment(macCatalyst)
                        .frame(width: 1)
                        #else
                        .frame(width: 2)
                        #endif
                        #if targetEnvironment(simulator)
                        .border(.red)
                        #endif
                        #endif
                }
            }
        """), [("modifier", "Row.body"), ("modifier", "Row.body")])
        # A limit: the inner block passes with its outer block, also where Release compiles the outer one.
        self.assertEqual(classes("""
            #if os(iOS) || DEBUG
            struct Panel: View {
                var body: some View {
                    Text("panel")
                        #if DEBUG
                        .onAppear { log() }
                        #endif
                }
            }
            #endif
        """), [("declarations", "")])

    def test_strings_and_comments_hold_no_blocks(self):
        self.assertEqual(classes('''
            let help = """
                #if DEBUG
                .notCode()
                #endif
                """
            let raw = #"one "quoted" word and \\(no interpolation) }"#
            let quotes = [#""not-a-date""#, #""""#, "{", "}"]
            let nested = "\\(items.map { "\\($0) }" }.joined(separator: "\\")"))"
            let counted = """
                \\(items.count // a comment with a ( in it
                ) items
                """
            /* A comment /* inside a comment
            #if DEBUG
            */ still a comment */
            // #if DEBUG
            let range = 1...3
            let rate = 1.5e-3
            struct Row: View {
                var body: some View {
                    Text(help)
                        #if DEBUG /* closed on its line */ // and a line comment
                        .overlay(Probe()) // #endif
                        #endif
                }
            }
        '''), [("modifier", "Row.body")])

    def test_sources_it_cannot_read_are_errors(self):
        for swift in ('let text = "never closed', "#if DEBUG\nlet x = 1\n", "#endif\n", "func f() { ( }\n",
                      "/* never closed", "#if DEBUG &&\n MAIN_APP\n#endif\n",
                      "#if DEBUG /* a comment that\n goes on */\nlet x = 1\n#endif\n"):
            with self.assertRaises(check.SourceError, msg=swift):
                check.blocks_of(swift)


def scanned(files):
    """The blocks of sources given as {path: Swift}, read as the check reads a repository."""
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        for name, swift in files.items():
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            (root / name).write_text(textwrap.dedent(swift), encoding="utf-8")
        found, problems = check.scan(root, [name for name in check.SOURCES if (root / name).is_dir()])
    if problems:
        raise AssertionError(problems)
    return found


def file_classes(files):
    return [(block["file"], block["class"]) for block in scanned(files)]


class TwoFileTests(unittest.TestCase):
    A, B, C = "Surround/A.swift", "Surround/B.swift", "Surround/C.swift"
    DEBUG_HALF = """
        #if DEBUG
        extension View {
            func traced() -> some View { onAppear { log() } }
        }
        #endif
    """
    RELEASE_HALF = """
        #if !DEBUG
        extension View {
            func traced() -> some View { self }
        }
        #endif
    """

    def test_a_view_defined_in_two_files_is_reported(self):
        found = scanned({self.A: self.DEBUG_HALF, self.B: self.RELEASE_HALF})
        self.assertEqual([(block["file"], block["class"], block["detail"]) for block in found], [
            (self.A, "definition", "declares View.traced, which Surround/B.swift:2 declares differently by configuration"),
            (self.B, "definition", "declares View.traced, which Surround/A.swift:2 declares differently by configuration"),
        ])
        # One half around an extension and one inside another, a view type, and a member with two types.
        # A block is told of the first name it shares: a type before the type's members.
        found = scanned({
            self.A: """
                #if DEBUG
                extension Row {
                    var badge: some View { DebugBadge() }
                }
                struct Badge: View { var body: some View { Text("debug") } }
                #endif
                extension Model {
                    #if DEBUG
                    var rows: [Text] { [] }
                    #endif
                }
            """,
            self.B: """
                extension Row {
                    #if !DEBUG
                    var badge: some View { EmptyView() }
                    #endif
                }
            """,
            self.C: """
                #if !DEBUG
                struct Badge: View { var body: some View { EmptyView() } }
                #endif
                extension Model {
                    #if !DEBUG
                    var rows: [Image] { [] }
                    #endif
                }
            """,
        })
        self.assertEqual([(block["file"], block["class"], block["detail"].split(",")[0]) for block in found], [
            (self.A, "definition", "declares Badge"), (self.A, "definition", "declares rows"),
            (self.B, "definition", "declares badge"), (self.C, "definition", "declares Badge"),
            (self.C, "definition", "declares rows"),
        ])
        self.assertIn("which Surround/C.swift:6 declares with a different type by configuration", found[1]["detail"])

    def test_declarations_that_one_configuration_holds_pass(self):
        # Two overloads under one condition, Debug-only views that nothing else declares, and an
        # extension of one of them under another Debug-only condition: it declares no second Gallery.
        self.assertEqual(file_classes({
            self.A: """
                #if DEBUG
                extension View {
                    func probe(_ name: String) -> some View { overlay(Probe(name)) }
                }
                struct Gallery: View { var body: some View { Text("gallery") } }
                #endif
            """,
            self.B: """
                #if DEBUG
                extension View {
                    func probe(_ id: Int) -> some View { overlay(Probe(id)) }
                }
                #endif
                #if DEBUG && MAIN_APP
                struct Audit: View { var body: some View { Text("audit") } }
                extension Gallery {
                    func caption() -> String { "gallery" }
                }
                #endif
            """,
        }), [(self.A, "declarations"), (self.B, "declarations"), (self.B, "declarations")])

    def test_names_that_private_keeps_to_two_files_are_two_names(self):
        helper = """
            #if %s
            %s func helper() -> some View { Text("row") }
            #endif
        """

        def halves(first, second):
            return [kind for _, kind in file_classes({self.A: helper % ("DEBUG", first), self.B: helper % ("!DEBUG", second)})]

        for access in ("private", "fileprivate"):
            self.assertEqual(halves(access, access), ["declarations", "declarations"], access)
            # One that other files see is another matter: in its own file the private one takes its place.
            self.assertEqual(halves(access, ""), ["definition", "definition"], access)
            self.assertEqual(halves("", access), ["definition", "definition"], access)
        # A member is as local as the extension or the type it is written in, and as the type around
        # its block.
        local = """
            #if %s
            private extension View {
                func marked() -> some View { border(.red) }
            }
            private struct Probe: View { var body: some View { Text("probe").marked() } }
            #endif
            private struct Panel: View {
                #if %s
                var footer: some View { Text("panel") }
                #endif
                var body: some View { Text("panel") }
            }
        """
        self.assertEqual(file_classes({self.A: local % ("DEBUG", "DEBUG"), self.B: local % ("!DEBUG", "!DEBUG")}),
                         [(self.A, "declarations")] * 2 + [(self.B, "declarations")] * 2)
        # No other file sees a type that a function's body declares.
        inner = """
            func make(_ value: %s) -> %s {
                struct Local {
                    #if %s
                    var mark: some View { Text("mark") }
                    #endif
                }
                return value
            }
        """
        self.assertEqual(file_classes({self.A: inner % ("Int", "Int", "DEBUG"), self.B: inner % ("String", "String", "!DEBUG")}),
                         [(self.A, "declarations"), (self.B, "declarations")])
        # private(set) hides the setter alone: every file reads the value.
        rows = """
            #if %s
            private(set) var sharedRows: [%s] = []
            #endif
        """
        self.assertEqual(file_classes({self.A: rows % ("DEBUG", "Text"), self.B: rows % ("!DEBUG", "Image")}),
                         [(self.A, "definition"), (self.B, "definition")])

    def test_a_member_of_a_nested_type_is_compared_by_its_whole_name(self):
        found = scanned({
            self.A: """
                struct Outer {
                    struct Inner {
                        #if DEBUG
                        var badge: some View { DebugBadge() }
                        #endif
                    }
                }
            """,
            self.B: """
                #if !DEBUG
                extension Outer.Inner {
                    var badge: some View { EmptyView() }
                }
                #endif
            """,
        })
        self.assertEqual([(block["class"], block["detail"]) for block in found], [
            ("definition", "declares badge, which Surround/B.swift:2 declares differently by configuration"),
            ("definition", "declares Outer.Inner.badge, which Surround/A.swift:4 declares differently by configuration"),
        ])
        # Two nested types of one outer type, and two types that share their last name, are two types.
        preview = """
            #if %s
            extension Theme.%s {
                var preview: some View { Text("preview") }
            }
            #endif
            struct %s {
                struct Row: View {
                    #if %s
                    var marker: some View { Text("marker") }
                    #endif
                    var body: some View { Text("row") }
                }
            }
        """
        self.assertEqual(file_classes({self.A: preview % ("DEBUG", "Board", "ListA", "DEBUG"),
                                       self.B: preview % ("!DEBUG", "Stone", "ListB", "!DEBUG")}),
                         [(self.A, "declarations")] * 2 + [(self.B, "declarations")] * 2)

    def test_every_folder_the_check_reads_is_compared(self):
        # It does not know which target compiles a file, so the app's folder and an extension's are
        # compared like two files of one target.
        self.assertEqual(file_classes({"Surround/Mark.swift": self.DEBUG_HALF, "SurroundWidgets/Mark.swift": self.RELEASE_HALF}),
                         [("Surround/Mark.swift", "definition"), ("SurroundWidgets/Mark.swift", "definition")])

    def test_the_message_names_the_declaration_that_differs(self):
        def named(files):
            return [block["detail"].split(", which ")[1].split(" declares ")[0] for block in scanned(files)]

        # Under another condition, and not the overload that shares this one's condition.
        probe = """
            #if %s
            extension View {
                func probe(%s) -> some View { self }
            }
            #endif
        """
        self.assertEqual(named({self.A: probe % ("DEBUG", "_ name: String"), self.B: probe % ("DEBUG", "_ id: Int"),
                                self.C: probe % ("!DEBUG", "_ name: String")}),
                         ["Surround/C.swift:2", "Surround/C.swift:2", "Surround/A.swift:2"])
        # Of another type, where the types are what differ.
        rows = """
            extension Model {
                #if %s
                var rows: [%s] { [] }
                #endif
            }
        """
        self.assertEqual(named({self.A: rows % ("DEBUG && os(iOS)", "Text"), self.B: rows % ("DEBUG && !os(iOS)", "Text"),
                                self.C: rows % ("!DEBUG", "Image")}),
                         ["Surround/C.swift:3", "Surround/C.swift:3", "Surround/A.swift:3"])
        # In this file, when no other file has one.
        both = textwrap.dedent(self.DEBUG_HALF) + textwrap.dedent(self.RELEASE_HALF)
        self.assertEqual(named({self.A: both, self.B: "struct Row {}\n"}), ["another #if block", "another #if block"])


class KnownDifferenceTests(unittest.TestCase):
    ROW = textwrap.dedent("""
        struct Row: View {
            var body: some View {
                Text("row")
                    #if DEBUG
                    .overlay(alignment: .top) { Probe() }
                    #endif
            }
        }
    """)

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        (self.root / "Surround/Views").mkdir(parents=True)
        self.source = self.root / "Surround/Views/Row.swift"
        self.differences = self.root / "differences.json"

    def tearDown(self):
        self.temporary.cleanup()

    def run_check(self, *arguments):
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            status = check.main(["--root", str(self.root), "--differences", str(self.differences), *arguments])
        return status, output.getvalue()

    def listed(self):
        return json.loads(self.differences.read_text())["differences"]

    def test_sources_without_differences_pass_without_a_list(self):
        self.source.write_text("struct Row: View { var body: some View { Text(\"row\") } }\n")
        status, output = self.run_check()
        self.assertEqual(status, 0, output)

    def test_a_new_difference_fails_until_it_is_listed_with_a_purpose(self):
        self.source.write_text(self.ROW)
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("Surround/Views/Row.swift:5: #if DEBUG adds modifiers to an expression in Row.body: "
                      ".overlay(alignment: .top)", output)

        status, output = self.run_check("--update")
        self.assertEqual(status, 0, output)
        listed = self.listed()
        self.assertRegex(listed[0].pop("digest"), "^[0-9a-f]{12}$")
        self.assertEqual(listed, [{"file": "Surround/Views/Row.swift", "where": "Row.body",
                                   "class": "modifier", "starts": ".overlay(alignment: .top)", "purpose": ""}])
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("has no purpose", output)

        listed = self.listed()
        listed[0]["purpose"] = "UI tests: a probe."
        self.differences.write_text(json.dumps({"differences": listed}))
        status, output = self.run_check()
        self.assertEqual(status, 0, output)
        self.assertIn("1 change a view tree", output)

        # Moving the block keeps its entry, and an update keeps the purpose.
        self.source.write_text("// A new first line.\n" + self.ROW)
        self.assertEqual(self.run_check()[0], 0)
        self.assertEqual(self.run_check("--update")[0], 0)
        self.assertEqual(self.listed(), listed)
        self.assertEqual(self.run_check()[0], 0)

    def test_a_listed_block_that_changes_fails_until_it_is_recorded(self):
        badge = textwrap.dedent("""
            struct Row: View {
                var body: some View {
                    VStack {
                        #if DEBUG
                        if Flags.showsBadge { DebugBadge(title: "a debug build, with a title too long to list") }
                        #endif
                    }
                }
            }
        """)
        self.source.write_text(badge)
        self.run_check("--update")
        listed = self.listed()
        listed[0]["purpose"] = "UI tests: a badge."
        self.differences.write_text(json.dumps({"differences": listed}))
        self.assertEqual(self.run_check()[0], 0)

        # Comments and spacing are not tokens.
        self.source.write_text(badge.replace("if Flags.showsBadge {", "// Shown in audits.\n if  Flags . showsBadge  {")
                               .replace("#if DEBUG", "#if  DEBUG // audits"))
        self.assertEqual(self.run_check()[0], 0)

        # Each of these leaves the entry's first tokens and its count of statements as they were: a
        # modifier one level down, a word of a long string, and the block's condition.
        for old, new in (('to list")', 'to list").onAppear { log() }'), ("too long", "far too long"),
                         ("#if DEBUG", "#if DEBUG && MAIN_APP")):
            self.source.write_text(badge.replace(old, new))
            status, output = self.run_check()
            self.assertEqual(status, 1, new)
            self.assertIn("Row.swift:5: a listed difference changed: if Flags.showsBadge { DebugBadge(title in Row.body",
                          output)
            self.assertNotIn("is gone", output)
        self.assertEqual(self.run_check("--update")[0], 0)
        recorded = self.listed()
        self.assertEqual(recorded[0]["purpose"], "UI tests: a badge.")
        self.assertNotEqual(recorded[0]["digest"], listed[0]["digest"])
        self.assertEqual(self.run_check()[0], 0)

        # An entry written by hand needs one too.
        del recorded[0]["digest"]
        self.differences.write_text(json.dumps({"differences": recorded}))
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("has no digest", output)

    def test_a_block_watched_by_its_elseif_is_named_by_it(self):
        self.source.write_text(self.ROW.replace("#if DEBUG", "#if os(tvOS)\n.padding()\n#elseif DEBUG"))
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("Row.swift:5: #elseif DEBUG adds modifiers to an expression in Row.body: .padding()", output)

    def test_debug_only_state_is_printed_and_does_not_fail(self):
        self.source.write_text(textwrap.dedent("""
            struct Row: View {
                #if DEBUG
                @State private var probeID = UUID()
                #endif
                var body: some View { Text("row") }
            }
        """))
        status, output = self.run_check()
        self.assertEqual(status, 0, output)
        self.assertIn("1 Debug-only blocks read; 0 change a view tree", output)
        self.assertEqual(self.run_check("--list")[1].split("\t")[1], "state")

    def test_a_listed_block_that_grows_or_repeats_fails(self):
        self.source.write_text(self.ROW)
        self.run_check("--update")
        listed = self.listed()
        listed[0]["purpose"] = "UI tests: a probe."
        self.differences.write_text(json.dumps({"differences": listed}))

        # One more modifier in the listed block: its first tokens stay, its size does not.
        self.source.write_text(self.ROW.replace("{ Probe() }", "{ Probe() }\n            .onAppear { log() }"))
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("Row.swift:5", output)
        self.assertIn("a listed difference is gone", output)
        self.run_check("--update")
        self.assertEqual(self.listed()[0]["parts"], 2)

        # The same block in another member.
        self.differences.write_text(json.dumps({"differences": listed}))
        self.source.write_text(self.ROW + self.ROW.replace("struct Row: View", "extension Row").replace("var body", "var footer"))
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("in Row.footer: .overlay(alignment: .top)", output)
        self.assertNotIn("is gone", output)

    def test_a_listed_difference_that_is_gone_fails(self):
        self.source.write_text(self.ROW + self.ROW.replace("struct Row", "struct Other"))
        self.run_check("--update")
        listed = self.listed()
        self.assertEqual([entry["where"] for entry in listed], ["Other.body", "Row.body"])
        for entry in listed:
            entry["purpose"] = "UI tests: a probe."
        self.differences.write_text(json.dumps({"differences": listed}))
        self.assertEqual(self.run_check()[0], 0)

        self.source.write_text(self.ROW)
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("a listed difference is gone (0 of 1 found): .overlay(alignment: .top) in Other.body", output)

    def test_equal_blocks_in_one_member_are_counted(self):
        twice = self.ROW.replace("#endif", "#endif\n            .padding()\n            #if DEBUG\n"
                                 "            .overlay(alignment: .top) { Probe() }\n            #endif", 1)
        self.source.write_text(twice)
        self.run_check("--update")
        self.assertEqual(self.listed()[0]["count"], 2)
        listed = self.listed()
        listed[0]["purpose"] = "UI tests: two probes."
        self.differences.write_text(json.dumps({"differences": listed}))
        self.assertEqual(self.run_check()[0], 0)

        self.source.write_text(self.ROW)
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("(1 of 2 found)", output)

        # A third equal block is one more than the list counts.
        self.source.write_text(twice.replace(".padding()", ".padding()\n            #if DEBUG\n"
                                             "            .overlay(alignment: .top) { Probe() }\n            #endif"))
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertEqual(output.count("adds modifiers to an expression in Row.body"), 1)

        # The two may change places; a change inside either one fails, naming both.
        first, second = "{ Probe() }", "{ Probe().onAppear { log() } }"
        ordered = twice.replace(first, second, 1)
        self.source.write_text(ordered)
        self.run_check("--update")
        listed = self.listed()
        listed[0]["purpose"] = "UI tests: two probes."
        self.differences.write_text(json.dumps({"differences": listed}))
        self.source.write_text(twice[::-1].replace(first[::-1], second[::-1], 1)[::-1])
        self.assertEqual(self.run_check()[0], 0)
        self.source.write_text(ordered.replace("log()", "trace()"))
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("Row.swift:5, 9: a listed difference changed", output)

    def test_a_difference_between_two_files_is_listed_for_each(self):
        stub = self.root / "Surround/Views/Stub.swift"
        self.source.write_text("#if DEBUG\nextension View {\n    func traced() -> some View { onAppear { log() } }\n}\n#endif\n")
        stub.write_text("#if !DEBUG\nextension View {\n    func traced() -> some View { self }\n}\n#endif\n")
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("Surround/Views/Row.swift:1: #if DEBUG declares View.traced, which Surround/Views/Stub.swift:1 "
                      "declares differently by configuration: extension View { func traced()", output)
        self.assertIn("Surround/Views/Stub.swift:1: #if !DEBUG declares View.traced, which Surround/Views/Row.swift:1 "
                      "declares differently by configuration: extension View { func traced()", output)

        self.assertEqual(self.run_check("--update")[0], 0)
        listed = self.listed()
        self.assertEqual([(entry["file"], entry["class"]) for entry in listed],
                         [("Surround/Views/Row.swift", "definition"), ("Surround/Views/Stub.swift", "definition")])
        for entry in listed:
            entry["purpose"] = "UI tests: a trace."
        self.differences.write_text(json.dumps({"differences": listed}))
        self.assertEqual(self.run_check()[0], 0)

        # Without its other half a block holds declarations again, so both entries have to go.
        stub.unlink()
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertEqual(output.count("a listed difference is gone (0 of 1 found)"), 2)

    def test_a_source_it_cannot_read_stops_the_check(self):
        self.source.write_text("#if DEBUG\nstruct Row {}\n")
        status, output = self.run_check()
        self.assertEqual(status, 2)
        self.assertIn("Surround/Views/Row.swift: line 1: #if without #endif", output)

    def test_the_list_prints_every_block_with_its_class(self):
        self.source.write_text(self.ROW + "#if DEBUG\nstruct Gallery {}\n#endif\n")
        status, output = self.run_check("--list")
        self.assertEqual(status, 0)
        self.assertEqual([line.split("\t")[:3] for line in output.splitlines()],
                         [["Surround/Views/Row.swift:5-7", "modifier", "Row.body"],
                          ["Surround/Views/Row.swift:10-12", "declarations", ""]])


if __name__ == "__main__":
    unittest.main()
