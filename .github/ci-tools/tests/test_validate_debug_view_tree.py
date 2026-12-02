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
        # A view builder's name wins even inside code.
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
                    return UIHostingController(rootView: Content().overlay {
                        #if DEBUG
                        DebugBadge()
                        #endif
                    })
                }
            }
        """), [("code", "Coordinator.makeController"), ("view", "Coordinator.makeController"),
               ("view", "Coordinator.makeController")])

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
            /* A comment /* inside a comment
            #if DEBUG
            */ still a comment */
            // #if DEBUG
            let range = 1...3
            let rate = 1.5e-3
            struct Row: View {
                var body: some View {
                    Text(help)
                        #if DEBUG
                        .overlay(Probe()) // #endif
                        #endif
                }
            }
        '''), [("modifier", "Row.body")])

    def test_sources_it_cannot_read_are_errors(self):
        for swift in ('let text = "never closed', "#if DEBUG\nlet x = 1\n", "#endif\n", "func f() { ( }\n",
                      "/* never closed", "#if DEBUG &&\n MAIN_APP\n#endif\n"):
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
        self.assertEqual(self.listed(), [{"file": "Surround/Views/Row.swift", "where": "Row.body",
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

        # An update keeps the purpose, and moving the block keeps its entry.
        self.source.write_text("// A new first line.\n" + self.ROW)
        self.assertEqual(self.run_check("--update")[0], 0)
        self.assertEqual(self.listed()[0]["purpose"], "UI tests: a probe.")
        self.assertEqual(self.run_check()[0], 0)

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
