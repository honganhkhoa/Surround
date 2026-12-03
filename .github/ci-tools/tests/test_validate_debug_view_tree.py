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
