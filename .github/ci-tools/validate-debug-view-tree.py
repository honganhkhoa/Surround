#!/usr/bin/env python3
"""Checks that Debug-only code leaves SwiftUI view trees as Release builds them.

A Debug build has to make the view tree that ships. Otherwise simulators, UI
tests and Debug installs exercise something else: version 2.4 froze on opening
one's own game in Release builds only, because three Debug-only diagnostics
modifiers reversed the order of two onAppear callbacks (TESTING.md).

The check reads the Swift sources; it compiles nothing. It finds every
conditional-compilation block whose condition names DEBUG or
targetEnvironment(simulator), and reports the ones that change a view tree:

  modifier    the block continues an expression with ".member" lines
  view        the block adds statements to a body that builds views
  definition  two branches, or two blocks of one file or of two, declare the
              same view-returning member or view type, or one member with
              two written types

Blocks that hold only declarations, or statements where no views are built,
are left alone. A block under SURROUND_ANIMATION_DIAGNOSTICS alone is not
read: only a build that asks for the diagnostics compiles it.

A declared name is compared as Outer.Inner.member across every file the check
reads. It does not know which target compiles a file, so the source folders
are compared together. An extension declares its members, not its type. Two
declarations that private or fileprivate keep to two files are two names, and
so are the members of two such types, wherever each file extends its own. One
of them is still compared with a declaration that other files see: in its own
file it takes that declaration's place. A block that its own branches make a
definition is compared by every name it declares, so a listed one does not
pass the other half of another of its names.

A written type is read with everything its brackets hold, so [Text] and
[Image] are two types, and a result written as [some View] builds views. A
function type gives what it returns, at whatever depth it is written:
Box<some View, () -> Void> builds views, and ((AnyView) -> Void)? builds
none.

debug-view-tree-differences.json lists the known differences, each with its
purpose and a digest of its block's tokens. The check fails when the sources
and that list disagree either way: a new difference needs a reviewed entry, a
removed one leaves the list, and an edit inside a listed block needs --update
in the same change. Comments and spacing are not tokens.

    validate-debug-view-tree.py            check; exit 1 on a disagreement
    validate-debug-view-tree.py --list     print every block with its class
    validate-debug-view-tree.py --update   rewrite the list, keeping purposes

It reads tokens, not types. It does not see a view held in a local or a
type-erased value that differs by configuration, a view built for UIKit
outside a view-returning declaration, or a flag read at run time. It does not
know a view's type from another: a result written as Text, or a stored
property whose type the source leaves out, is not read as a view. And it does
not know which declaration a use reaches, so it passes a declaration whose
other half stands under a condition it does not watch, a Debug-only
declaration that the compiler picks over one every build has (an overload, or
a member of a more specific extension), and a file that a build setting keeps
out of a configuration.

It reports a ".member" line wherever it stands, a member written with two
types whatever they are, and two overloads of one name that stand under two
different conditions. --list prints the class "state" for a view's Debug-only
stored and dynamic properties; the check does not fail on those. A watched
block inside another is read as part of the outer one, so it passes with a
block of declarations. Standard library only; no Xcode or simulator.
"""
import argparse
import hashlib
import json
import re
import sys
from pathlib import Path

REPOSITORY = Path(__file__).resolve().parents[2]
SOURCES = ("Surround", "SurroundWidgets", "SurroundNotificationContent", "SurroundNotificationService")
DIFFERENCES = Path(__file__).resolve().with_name("debug-view-tree-differences.json")
ABOUT = (
    "Known places where a Debug build's SwiftUI view tree differs from the Release build's. "
    "validate-debug-view-tree.py fails when this list and the sources disagree. Remove an entry "
    "when its block goes, and add one only with its purpose (TESTING.md, Debug and Release view trees). "
    "The digest is of the block's tokens: after an edit inside a listed block, --update records the new one."
)

WATCHED = re.compile(r"\bDEBUG\b|\btargetEnvironment\s*\(\s*simulator\s*\)")
STRUCTURAL = ("modifier", "view", "definition", "position")
TWO_TYPES = "with a different type by configuration"

OPEN = {"{": "}", "(": ")", "[": "]"}
CLOSE = {"}": "{", ")": "(", "]": "["}
OPERATOR_CHARACTERS = set("/=-+!*%<>&|^~?\\")
DIRECTIVES = {"#if", "#elseif", "#else", "#endif"}
CONTROL = {"if", "guard", "for", "while", "repeat", "do", "catch", "switch", "defer", "else"}
TYPES = {"struct", "class", "enum", "extension", "protocol", "actor"}
DECLARATIONS = TYPES | {"func", "init", "deinit", "subscript", "var", "let"}
ACCESSORS = {"get", "set", "willSet", "didSet", "_read", "_modify"}
MODIFIERS = {
    "private", "fileprivate", "internal", "public", "open", "static", "final", "override", "nonisolated",
    "mutating", "nonmutating", "lazy", "weak", "unowned", "indirect", "convenience", "required", "dynamic",
}
# A line that starts, or follows a line that ends, with one of these continues a statement.
CONTINUES_FROM_START = {"where", "else", "catch", "in", "as", "is", "async", "throws", "rethrows"}
CONTINUES_FROM_END = {"return", "try", "await", "else", "let", "var", "func", "if", "guard", "while", "case",
                      "throw", "where", "in"}
# Closures that run code instead of building views, by the name before the brace or by their label.
IMPERATIVE_CLOSURES = {
    "onAppear", "onDisappear", "onChange", "onReceive", "task", "onTapGesture", "onLongPressGesture", "onSubmit",
    "onHover", "onOpenURL", "onPreferenceChange", "onKeyPress", "refreshable", "onEnded", "onChanged",
    "withAnimation", "withTransaction", "async", "asyncAfter", "sink", "Task", "Future", "Deferred", "UIAction",
}
IMPERATIVE_LABELS = {"action", "perform", "onDismiss", "onCommit", "onEditingChanged", "completion", "get", "set",
                     "primaryAction"}
# Closures that build views wherever they are written and whatever they hold: with an explicit return a
# builder's closure is an ordinary one, and it still returns a view.
BUILDER_CLOSURES = {"overlay", "background", "toolbar", "sheet", "popover", "fullScreenCover", "safeAreaInset",
                    "contextMenu", "mask", "swipeActions", "navigationDestination", "commands", "inspector"}
BUILDER_LABELS = {"content", "label", "header", "footer", "destination", "placeholder", "actions", "message"}
# SwiftUI's own containers, for the closure that follows the name without a label. Another capitalized
# name counts as a view's only when the closure's contents do not say that it runs code.
VIEW_CONTAINERS = {
    "VStack", "HStack", "ZStack", "LazyVStack", "LazyHStack", "LazyVGrid", "LazyHGrid", "Grid", "GridRow", "Group",
    "GroupBox", "ForEach", "List", "Section", "Form", "ScrollView", "ScrollViewReader", "GeometryReader",
    "NavigationStack", "NavigationView", "NavigationSplitView", "NavigationLink", "TabView", "Tab", "ViewThatFits",
    "DisclosureGroup", "ControlGroup", "LabeledContent", "TimelineView", "Menu", "Picker", "Toggle", "Label", "Link",
    "ToolbarItem", "ToolbarItemGroup", "WindowGroup",
}
# Statements a view builder rejects or cannot take as a view.
PLAIN_STARTS = {"let", "var", "func", "struct", "class", "enum", "actor", "extension", "typealias", "import",
                "guard", "defer", "for", "while", "repeat", "do", "throw", "try", "await", "break", "continue",
                "fallthrough", "#error", "#warning"}
VOID_CALLS = {"print", "debugPrint", "dump", "NSLog", "assert", "assertionFailure", "precondition",
              "preconditionFailure", "fatalError"}
ASSIGNMENTS = {"=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="}
# An opaque result builds views unless it is one of these; AnyView hides which views it holds.
OPAQUE_VALUES = {"CustomStringConvertible", "Sequence", "Collection", "Hashable", "Equatable", "Comparable",
                 "Identifiable", "Error", "Publisher", "StringProtocol", "Numeric", "Sendable", "Codable"}
VIEW_PROTOCOLS = {"View", "ViewModifier", "App", "Scene", "Shape", "ToolbarContent", "Commands", "Widget",
                  "WidgetBundle", "Layout", "ButtonStyle", "LabelStyle", "Gesture"}
DYNAMIC_PROPERTIES = {
    "@State", "@StateObject", "@ObservedObject", "@EnvironmentObject", "@Environment", "@Binding", "@FocusState",
    "@GestureState", "@Namespace", "@AppStorage", "@SceneStorage", "@ScaledMetric", "@AccessibilityFocusState",
    "@Bindable", "@Setting",
}


class SourceError(Exception):
    pass


def declares_views(declared_type):
    """Whether a result or property type written like this is a view, a scene or their content."""
    words = re.findall(r"\w+", declared_type)
    opaque = [following for word, following in zip(words, words[1:]) if word == "some"]
    return "AnyView" in words or any(name not in OPAQUE_VALUES for name in opaque)


def opens(token):
    """How many brackets of a written type a token opens, or closes when the answer is negative. The
    tokenizer reads < and > as operators, so >> closes two. The > of an arrow is no bracket."""
    if token.kind == "punctuation":
        return (token.text in OPEN) - (token.text in CLOSE)
    if token.kind != "operator" or token.text == "->":
        return 0
    return token.text.count("<") - token.text.count(">")


def depths(source, indices):
    """Each of a written type's tokens with the number of brackets that hold it: round, square or
    angle. A bracket itself stands outside what it holds, and one that nothing opened closes nothing."""
    depth = 0
    for index in indices:
        turn = opens(source.tokens[index])
        depth = max(depth + min(turn, 0), 0)
        yield index, depth
        depth += max(turn, 0)


def split_type(source, indices, separators):
    """A written type's tokens, cut at the separators that none of its brackets hold."""
    parts = [[]]
    for index, depth in depths(source, indices):
        if depth == 0 and source.tokens[index].text in separators:
            parts.append([])
        else:
            parts[-1].append(index)
    return parts


def own_arrow(source, visible):
    """The index of a function's own arrow, given the tokens of its signature that no round or square
    bracket holds: the first arrow outside its generic clause and before its where clause. None for
    a function that returns nothing."""
    before = len(split_type(source, visible, ("->", "where"))[0])
    return visible[before] if before < len(visible) and source.tokens[visible[before]].text == "->" else None


def gives_views(source, indices):
    """Whether the type these tokens write is a view, a scene or their content, or holds one, as
    [AnyView], (some View)? and Box<some View, () -> Void> do. A function type gives what it returns,
    at whatever depth it is written: ((AnyView) -> Void)? takes a view and gives none. A where clause
    after a result is no part of the type."""
    indices = split_type(source, list(indices), ("where",))[0]
    result = split_type(source, indices, ("->",))
    if len(result) > 1:
        return gives_views(source, result[-1])
    # No arrow outside every bracket: the names written there, then each element of each bracket.
    names = []
    groups = []
    for index, depth in depths(source, indices):
        if depth:
            groups[-1].append(index)
        else:
            names.append(source.tokens[index].text)
            if opens(source.tokens[index]) > 0:
                groups.append([])
    if declares_views(" ".join(names)):
        return True
    return any(gives_views(source, element) for group in groups for element in split_type(source, group, (",",)))


def dotted(tokens, indices):
    """A type's name as the source writes it after the keyword: Outer.Inner for an extension of one."""
    parts = []
    for index in indices:
        token = tokens[index]
        if len(parts) % 2 == 0 and token.kind == "id":
            parts.append(token.text)
        elif len(parts) % 2 == 1 and is_punctuation(token, "."):
            parts.append(".")
        else:
            break
    return "".join(parts).rstrip(".")


class Token:
    __slots__ = ("kind", "text", "line", "first", "condition", "written", "glued")

    def __init__(self, kind, text, line, first, condition=None, written=None, glued=False):
        self.kind = kind            # id, literal, attribute, punctuation, operator, directive
        self.text = text            # a long literal is shortened here
        self.line = line
        self.first = first          # the first token on its line
        self.condition = condition  # of #if and #elseif
        self.written = text if written is None else written   # as the source has it, for digests
        self.glued = glued          # an operator with no space before it


def run_length(text, index, character):
    end = index
    while end < len(text) and text[end] == character:
        end += 1
    return end - index


def skip_block_comment(text, index, line):
    start_line = line
    depth = 1
    index += 2
    while index < len(text) and depth:
        if text.startswith("/*", index):
            depth += 1
            index += 2
        elif text.startswith("*/", index):
            depth -= 1
            index += 2
        else:
            line += text[index] == "\n"
            index += 1
    if depth:
        raise SourceError(f"line {start_line}: the block comment never ends")
    return index, line


def skip_string(text, index, line, hashes):
    """Skips the string literal whose opening quote is at index; hashes is its count of leading #."""
    start_line = line
    multiline = text.startswith('"""', index)
    if multiline and hashes:
        # #""""# is a one-line raw string that holds two quotes: the compiler reads three quotes as
        # one-line when the same line closes the literal.
        end_of_line = text.find("\n", index)
        end_of_line = len(text) if end_of_line < 0 else end_of_line
        multiline = text.find('"' + "#" * hashes, index + 1, end_of_line) < 0
    quote = '"""' if multiline else '"'
    closing = quote + "#" * hashes
    escape = "\\" + "#" * hashes
    index += len(quote)
    while index < len(text):
        if text.startswith(escape, index):
            after = index + len(escape)
            if text.startswith("(", after):
                index, line = skip_interpolation(text, after + 1, line)
            else:
                line += text.startswith("\n", after)
                index = after + 1
        elif text.startswith(closing, index):
            return index + len(closing), line
        elif text[index] == "\n":
            if not multiline:
                break
            line += 1
            index += 1
        else:
            index += 1
    raise SourceError(f"line {start_line}: the string literal never ends")


def skip_interpolation(text, index, line):
    start_line = line
    depth = 1
    while index < len(text):
        character = text[index]
        if character == '"':
            index, line = skip_string(text, index, line, 0)
        elif character == "#":
            hashes = run_length(text, index, "#")
            if text.startswith('"', index + hashes):
                index, line = skip_string(text, index + hashes, line, hashes)
            else:
                index += hashes
        elif text.startswith("/*", index):
            index, line = skip_block_comment(text, index, line)
        elif text.startswith("//", index):
            end = text.find("\n", index)                  # a multi-line string's interpolation may hold one
            index = len(text) if end < 0 else end
        else:
            line += character == "\n"
            depth += (character == "(") - (character == ")")
            index += 1
            if depth == 0:
                return index, line
    raise SourceError(f"line {start_line}: the string interpolation never ends")


def tokenize(text):
    tokens = []
    index = 0
    line = 1
    first = True
    length = len(text)

    def add(kind, value, at, condition=None, written=None, glued=False):
        nonlocal first
        tokens.append(Token(kind, value, at, first, condition, written, glued))
        first = False

    def word_end(start):
        end = start
        while end < length and (text[end].isalnum() or text[end] in "_$"):
            end += 1
        return end

    while index < length:
        character = text[index]
        if character == "\n":
            line += 1
            first = True
            index += 1
        elif character in " \t\r\f\v":
            index += 1
        elif text.startswith("//", index):
            end = text.find("\n", index)
            index = length if end < 0 else end
        elif text.startswith("/*", index):
            index, line = skip_block_comment(text, index, line)
        elif character == '"':
            start, start_line = index, line
            index, line = skip_string(text, index, line, 0)
            add("literal", text[start:index] if index - start <= 40 and line == start_line else '"…"', start_line,
                written=text[start:index])
        elif character == "#":
            hashes = run_length(text, index, "#")
            after = index + hashes
            if text.startswith('"', after):
                start, start_line = index, line
                index, line = skip_string(text, after, line, hashes)
                add("literal", '"…"', start_line, written=text[start:index])
            elif text.startswith("/", after):
                end = text.find("/" + "#" * hashes, after + 1)
                if end < 0:
                    raise SourceError(f"line {line}: the regular expression literal never ends")
                add("literal", "#/…/#", line, written=text[index:end + 1 + hashes])
                line += text.count("\n", index, end)
                index = end + 1 + hashes
            else:
                end = word_end(after)
                name = text[index:end]
                if first and name in DIRECTIVES:
                    end_of_line = text.find("\n", end)
                    end_of_line = length if end_of_line < 0 else end_of_line
                    condition = re.sub(r"/\*.*?\*/", " ", text[end:end_of_line]).split("//", 1)[0].strip()
                    if "/*" in condition:
                        raise SourceError(f"line {line}: a comment that continues past the {name} line")
                    if name in ("#if", "#elseif") and re.search(r"(&&|\|\||\(|!)$", condition):
                        raise SourceError(f"line {line}: a {name} condition that continues on the next line")
                    add("directive", name, line, condition, written=name + " " + "".join(condition.split()))
                    index = end_of_line
                elif end == after:
                    index = after
                else:
                    add("id", name, line)
                    index = end
        elif character == "@":
            end = word_end(index + 1)
            add("attribute", text[index:end], line)
            index = end
        elif character == "`":
            end = text.find("`", index + 1)
            if end < 0:
                raise SourceError(f"line {line}: the quoted identifier never ends")
            add("id", text[index + 1:end], line, written=text[index:end + 1])
            index = end + 1
        elif character.isalpha() or character in "_$":
            end = word_end(index)
            add("id", text[index:end], line)
            index = end
        elif character.isdigit():
            end = word_end(index)
            if text.startswith(".", end) and text[end + 1:end + 2].isdigit():
                end = word_end(end + 1)
            if text[end - 1] in "eEpP" and text[end:end + 1] in ("+", "-") and text[end + 1:end + 2].isdigit():
                end = word_end(end + 1)
            add("literal", text[index:end], line)
            index = end
        elif character in "{}()[],;:":
            add("punctuation", character, line)
            index += 1
        elif character == "." and not text.startswith(".", index + 1):
            add("punctuation", ".", line)
            index += 1
        elif character == "." or character in OPERATOR_CHARACTERS:
            end = index
            while end < length and (text[end] in OPERATOR_CHARACTERS or (character == "." and text[end] == ".")):
                if text.startswith("//", end) or text.startswith("/*", end):
                    break
                end += 1
            end = max(end, index + 1)
            add("operator", text[index:end], line, glued=index > 0 and not text[index - 1].isspace())
            index = end
        else:
            index += 1
    return tokens


def is_punctuation(token, characters):
    return token.kind == "punctuation" and token.text in characters


class Source:
    """One file's tokens, with the bracket that matches each bracket."""

    def __init__(self, text):
        self.tokens = tokenize(text)
        self.match = {}
        stack = []
        for index, token in enumerate(self.tokens):
            if token.kind != "punctuation":
                continue
            if token.text in OPEN:
                stack.append(index)
            elif token.text in CLOSE:
                if not stack or self.tokens[stack[-1]].text != CLOSE[token.text]:
                    raise SourceError(f"line {token.line}: an unmatched {token.text}")
                opening = stack.pop()
                self.match[opening] = index
                self.match[index] = opening
        if stack:
            raise SourceError(f"line {self.tokens[stack[-1]].line}: an unclosed {self.tokens[stack[-1]].text}")

    def continues(self, index):
        """Whether the line that starts at tokens[index] continues the statement before it."""
        current = self.tokens[index]
        previous = self.tokens[index - 1]
        if previous.kind == "directive":
            return False
        if current.kind == "operator" or is_punctuation(current, ".:,)]}{"):
            return True
        if current.kind == "id" and current.text in CONTINUES_FROM_START:
            return True
        if previous.kind == "attribute" or is_punctuation(previous, ",([:."):
            return True
        if previous.kind == "operator":
            # Int?, label! and Set<Int> end a line with an operator that takes nothing after it: the
            # next line is another statement. try? and as! take what follows.
            closes = previous.glued and previous.text[-1] in "?!>" and not previous.text.endswith("->")
            before = self.tokens[index - 2] if index >= 2 else None
            return not closes or (before is not None and before.kind == "id" and before.text in ("try", "as"))
        if is_punctuation(previous, ")"):
            opening = self.match[index - 1]
            if opening > 0 and self.tokens[opening - 1].kind == "attribute":
                return True
        return previous.kind == "id" and (previous.text in MODIFIERS or previous.text in CONTINUES_FROM_END)

    def header(self, brace):
        """The statement that leads to the brace, as (first, last) token ranges in source order. A
        bracketed group is one range; a single token is a range of one."""
        items = []
        index = brace - 1
        while index >= 0:
            token = self.tokens[index]
            if token.kind == "directive" or is_punctuation(token, OPEN) or is_punctuation(token, ";"):
                break
            start = self.match[index] if is_punctuation(token, CLOSE) else index
            items.append((start, index))
            if self.tokens[start].first and (start == 0 or not self.continues(start)):
                break
            index = start - 1
        items.reverse()
        return items

    def statements(self, indices):
        """Splits token indices, which may leave out directives, into top-level statements. A line
        break or a semicolon ends one."""
        result = []
        current = []
        depth = 0
        for index in indices:
            token = self.tokens[index]
            if token.kind == "directive":
                continue
            if depth == 0 and is_punctuation(token, ";"):
                if current:
                    result.append(current)
                current = []
                continue
            if depth == 0 and current and token.first and not self.continues(index):
                result.append(current)
                current = []
            current.append(index)
            depth += is_punctuation(token, OPEN) - is_punctuation(token, CLOSE)
        if current:
            result.append(current)
        return result

    def text(self, items):
        return " ".join(
            self.tokens[first].text if first == last else self.tokens[first].text + "…" + self.tokens[last].text
            for first, last in items
        )

    def indices(self, items):
        """Every token of the items, with what their brackets hold."""
        return [index for first, last in items for index in range(first, last + 1)]


def classify_brace(source, brace, enclosing):
    """What the brace at this token index opens: a type, a function or property body, an accessor, a
    control-flow block, or a closure with the name it was passed to."""
    tokens = source.tokens
    items = source.header(brace)

    def single(position):
        first, last = items[position]
        return tokens[first] if first == last else None

    def words(sequence):
        return [tokens[first] for first, last in sequence if first == last]

    # A switch case's label ends at its colon.
    if items and single(0) is not None and single(0).kind == "id" and single(0).text in ("case", "default"):
        for position in range(len(items)):
            if single(position) is not None and is_punctuation(single(position), ":"):
                items = items[position + 1:]
                break
    # A closure passed as an argument belongs to that argument alone.
    if enclosing is not None and tokens[enclosing].text == "(":
        for position in range(len(items) - 1, -1, -1):
            if single(position) is not None and is_punctuation(single(position), ","):
                items = items[position + 1:]
                break
    attributes = [token.text for token in words(items) if token.kind == "attribute"]

    keyword = None
    for position in range(len(items)):
        token = single(position)
        if token is None or token.kind != "id":
            continue
        if position and single(position - 1) is not None and is_punctuation(single(position - 1), "."):
            continue                                      # a member name such as .init
        if token.text == "class":
            following = [word for word in words(items[position + 1:]) if word.kind == "id"]
            if following and following[0].text in ("func", "var", "let", "subscript"):
                continue                                  # a class member, not a class
        if token.text in CONTROL or token.text in DECLARATIONS:
            keyword = (position, token.text)
            break

    if keyword is None:
        names = [word.text for word in words(items) if word.kind == "id" and word.text not in MODIFIERS]
        if names and names[0] in ACCESSORS and not any(is_punctuation(word, ".") for word in words(items)):
            return {"kind": "accessor", "name": names[0]}     # get, set(newValue), get async throws
        return closure_scope(source, items, enclosing, attributes)
    position, name = keyword
    rest = items[position + 1:]
    if name in CONTROL:
        return {"kind": "control"}
    declared = next((word.text for word in words(rest) if word.kind in ("id", "operator")), name)
    if name in TYPES:
        inherits = ""
        for offset in range(len(rest)):
            if single_in(tokens, rest, offset, ":"):
                inherits = source.text(rest[offset + 1:])
                break
        is_view = any(word in VIEW_PROTOCOLS for word in re.findall(r"\w+", inherits))
        named = []
        for first, last in rest:
            if first != last:
                break
            named.append(first)
        # private and fileprivate keep a type, and every member written in it, to this file.
        local = any(word.kind == "id" and word.text in ("private", "fileprivate") for word in words(items[:position]))
        return {"kind": "type", "name": declared, "path": dotted(tokens, named) or declared, "is_view": is_view,
                "local": local, "extension": name == "extension"}
    if name in ("init", "deinit"):
        return {"kind": "function", "name": name, "builds_views": False}
    builder = any(attribute.endswith("Builder") for attribute in attributes)
    if name in ("func", "subscript"):
        # The signature after the function's name: an operator's name is no bracket.
        visible = [index for first, last in rest[name == "func":] for index in sorted({first, last})]
        arrow = own_arrow(source, visible)
        result = [index for index in source.indices(rest) if index > arrow] if arrow is not None else []
        return {"kind": "function", "name": declared, "builds_views": builder or gives_views(source, result)}
    # var or let: a computed property's body, or a closure in its initial value.
    colon = next((offset for offset in range(len(rest)) if single_in(tokens, rest, offset, ":")), None)
    for offset in range(len(rest)):
        if single_operator(tokens, rest, offset, "="):
            scope = closure_scope(source, rest[offset + 1:], enclosing, [])
            if offset == len(rest) - 1 and colon is not None and colon < offset:
                # let badge: some View = { … }() - the closure is the value, so the written type is its result.
                scope["makes_views"] = gives_views(source, source.indices(rest[colon + 1:offset]))
            return scope
    declared_type = source.indices(rest[colon + 1:]) if colon is not None else []
    return {"kind": "property", "name": declared, "builds_views": builder or gives_views(source, declared_type)}


def single_in(tokens, items, position, character):
    first, last = items[position]
    return first == last and is_punctuation(tokens[first], character)


def single_operator(tokens, items, position, operator):
    first, last = items[position]
    return first == last and tokens[first].kind == "operator" and tokens[first].text == operator


def closure_scope(source, items, enclosing, attributes):
    tokens = source.tokens
    label = None
    if len(items) >= 2 and single_in(tokens, items, len(items) - 1, ":"):
        first, last = items[-2]
        if first == last and tokens[first].kind == "id":
            label = tokens[first].text
            items = items[:-2]
    callee = None
    arguments = None
    for first, last in reversed(items):
        if first != last:
            if arguments is None and tokens[first].text == "(":
                arguments = (first, last)
            continue
        token = tokens[first]
        if token.kind == "id":
            callee = token.text
            break
        if token.kind != "operator" and not is_punctuation(token, ",:"):
            break
    if callee is None and enclosing is not None and tokens[enclosing].text == "(" and enclosing > 0:
        before = tokens[enclosing - 1]
        callee = before.text if before.kind == "id" else None
    takes_action = False
    if arguments is not None:
        depth = 0
        for index in range(arguments[0] + 1, arguments[1]):
            token = tokens[index]
            if depth == 0 and token.kind == "id" and token.text == "action" and is_punctuation(tokens[index + 1], ":"):
                takes_action = True
            depth += is_punctuation(token, OPEN) - is_punctuation(token, CLOSE)
    return {"kind": "closure", "callee": callee, "label": label, "takes_action": takes_action, "makes_views": False,
            "builder": any(attribute.endswith("Builder") for attribute in attributes)}


def closure_builds_views(source, scope):
    """True, False, or None when the closure's name and contents do not say."""
    callee, label = scope["callee"], scope["label"]
    if scope["builder"] or scope["makes_views"]:
        return True
    if label in IMPERATIVE_LABELS or (label is None and callee in IMPERATIVE_CLOSURES):
        return False
    if callee == "Button" and label is None and not scope["takes_action"]:
        return False                                      # Button { action } label: { … }
    if label in BUILDER_LABELS or callee in BUILDER_CLOSURES or (label is None and callee in VIEW_CONTAINERS):
        return True                                       # whatever it holds, a return too
    body = list(range(scope["open"] + 1, source.match[scope["open"]]))
    signature = []
    for position, index in enumerate(top_level(source, body)):
        # Leave out the closure's own "[captures] parameters -> Result in", which its first line holds.
        token = source.tokens[index]
        if token.first and position:
            break
        if token.kind == "id" and token.text == "in" and source.tokens[body[0]].text != "for":
            arrow = next((one for one in signature if source.tokens[one].text == "->"), None)
            if arrow is not None and gives_views(source, range(arrow + 1, index)):
                return True                               # { label -> AnyView in … }
            body = body[body.index(index) + 1:]
            break
        signature.append(index)
    for statement in source.statements(body):
        start, rest = statement_start(source, statement)
        if start is None:
            continue
        if start.kind == "id" and start.text in ("guard", "return", "defer", "for", "while"):
            return False                                  # a view builder takes none of these
        if is_assignment(source, start, rest):
            return False
    if callee is not None and callee[:1].isupper():
        return True
    return None


def statement_start(source, statement):
    """The statement's first token after its attributes and modifiers, and the indices from there."""
    tokens = source.tokens
    position = 0
    while position < len(statement):
        token = tokens[statement[position]]
        if token.kind == "attribute":
            position += 1
            if position < len(statement) and is_punctuation(tokens[statement[position]], "("):
                position = statement.index(source.match[statement[position]]) + 1
        elif token.kind == "id" and token.text in MODIFIERS:
            position += 1
        else:
            return token, statement[position:]
    return None, []


def is_assignment(source, start, rest):
    """Whether an expression statement assigns: a view builder takes no assignment."""
    if start.kind == "id" and (start.text in CONTROL or start.text in DECLARATIONS or start.text in ("case", "return")):
        return False
    return any(
        source.tokens[index].kind == "operator" and source.tokens[index].text in ASSIGNMENTS
        for index in top_level(source, rest)
    )


def builds_views(source, scopes):
    """Whether statements at the innermost scope become views."""
    for scope in reversed(scopes):
        kind = scope["kind"]
        if kind in ("function", "property"):
            return scope["builds_views"]
        if kind == "type" or (kind == "accessor" and scope["name"] != "get"):
            return False
        if kind == "closure":
            answer = closure_builds_views(source, scope)
            if answer is not None:
                return answer
        # A control-flow block, a getter, a bracket or an unnamed closure: what encloses it decides.
    return False


def is_plain(source, statement):
    """Whether a statement cannot become a view: a declaration, an assignment, or the control flow
    and calls that a view builder does not accept."""
    tokens = source.tokens
    start, rest = statement_start(source, statement)
    if start is None:
        return True
    if start.kind == "id" and start.text in ("case", "default"):
        for index in top_level(source, rest):
            if is_punctuation(tokens[index], ":"):
                return all(is_plain(source, inner) for inner in source.statements(rest[rest.index(index) + 1:]))
        return True
    if start.kind == "id" and start.text in PLAIN_STARTS:
        return True
    if start.kind == "id" and start.text == "return":
        return len(rest) == 1
    if start.kind == "id" and start.text in ("if", "switch"):
        return False                                      # a view builder makes a view of it, even an empty one
    if is_assignment(source, start, rest):
        return True
    return start.kind == "id" and start.text in VOID_CALLS and len(rest) > 1 and is_punctuation(tokens[rest[1]], "(")


def top_level(source, statement):
    depth = 0
    for index in statement:
        token = source.tokens[index]
        if is_punctuation(token, CLOSE):
            depth -= 1
        if depth == 0:
            yield index
        if is_punctuation(token, OPEN):
            depth += 1


def declaration(source, statement):
    """(keyword, name, declares views, written type, body, file-local) for a declaration statement, or
    None. The written type is a property's type or a function's result with everything its brackets
    hold, "" when the source leaves it out. The body is the brace that opens a type's or an
    extension's members. File-local is a declaration that private or fileprivate keeps to its file."""
    tokens = source.tokens
    visible = list(top_level(source, statement))
    for offset, index in enumerate(visible):
        token = tokens[index]
        if token.kind != "id" or token.text not in (TYPES | {"func", "var", "let", "subscript", "typealias"}):
            continue
        if token.text == "class" and offset + 1 < len(visible) and tokens[visible[offset + 1]].text in ("func", "var", "let"):
            continue
        name = tokens[visible[offset + 1]].text if offset + 1 < len(visible) else token.text
        local = any(
            tokens[before].kind == "id" and tokens[before].text in ("private", "fileprivate")
            and not is_punctuation(tokens[visible[position + 1]], "(")    # private(set) hides the setter alone
            for position, before in enumerate(visible[:offset])
        )
        signature = []
        places = []
        body = None
        end = None
        for following in visible[offset + 1:]:
            if is_punctuation(tokens[following], "{"):
                body = end = following
                break
            if tokens[following].kind == "operator" and tokens[following].text == "=":
                end = following
                break
            signature.append(tokens[following].text)
            places.append(following)
        if token.text == "typealias":
            return token.text, name, True, "", None, local
        if token.text in TYPES:
            inherits = " ".join(signature).partition(":")[2]
            is_view = any(word in VIEW_PROTOCOLS for word in re.findall(r"\w+", inherits))
            return token.text, dotted(tokens, places) or name, is_view, "", body, local
        builder = any(tokens[index].kind == "attribute" and tokens[index].text.endswith("Builder") for index in visible[:offset])
        if token.text in ("func", "subscript"):
            start = own_arrow(source, places[token.text == "func":])    # after the name, as classify_brace reads it
        else:
            start = places[signature.index(":")] if ":" in signature else None
        # Every token of the type, inside its brackets too: [Text] and [Image] are two types.
        written = [inner for inner in statement if start is not None and inner > start and (end is None or inner < end)]
        return (token.text, name, builder or gives_views(source, written),
                " ".join(tokens[inner].text for inner in written), None, local)
    return None


def declarations(source, indices, owner="", inside_local=False):
    """(name, declares views, written type, file-local) for every declaration among the statements, and
    for the members of the types and extensions among them as Type.member. An extension declares its
    members and not its type: another condition may hold the type, and that is one type still."""
    for statement in source.statements(indices):
        declared = declaration(source, statement)
        if declared is None:
            continue
        keyword, name, views, written, body, local = declared
        local = local or inside_local
        if keyword != "extension":
            yield owner + name, views, written, local
        if body is not None:
            yield from declarations(source, range(body + 1, source.match[body]), owner + name + ".", local)


def compact(source, indices, limit=8):
    """The first tokens of a block as one short string, for the list of known differences."""
    result = ""
    before = None
    keyword = False
    for index in indices[:limit]:
        token = source.tokens[index]
        if token.kind in ("id", "literal", "attribute"):
            kind = "word"
        elif token.kind == "operator" and token.text not in ("?", "!", "\\"):
            kind = "spaced"
        else:
            kind = token.text
        if before is not None and (
            (kind == "word" and before in ("word", ")")) or "spaced" in (kind, before) or before in (",", ":", "{", "}")
            or kind in ("{", "}") or (kind == "(" and keyword)
        ):
            result += " "
        result += token.text
        before = kind
        keyword = token.kind == "id" and token.text in CONTROL
    return result


def place(scopes):
    """Type.member of the innermost named declaration around a block."""
    member = next((scope["name"] for scope in reversed(scopes) if scope["kind"] in ("function", "property")), None)
    owner = next((scope["name"] for scope in reversed(scopes) if scope["kind"] == "type"), None)
    return ".".join(part for part in (owner, member) if part)


def differs(found):
    """How one name's declarations differ by configuration, given (alternative, declares views, written
    type) for each: "" when one alternative declares them all, or when they build no views and are
    written with one type."""
    if len({alternative for alternative, _, _ in found}) < 2:
        return ""
    if any(views for _, views, _ in found):
        return "differently by configuration"
    if len({written for _, _, written in found if written}) > 1:
        return TWO_TYPES
    return ""


def classify_block(source, block):
    """The block's class and, for one that changes a view tree, what it does and how many modifiers
    or statements it holds."""
    tokens = source.tokens
    branches = [[index for index in branch if tokens[index].kind != "directive"] for branch in block["branches"]]
    scopes = block["scopes"]
    if any(branch and is_punctuation(tokens[branch[0]], ".") for branch in branches):
        members = sum(is_punctuation(tokens[index], ".") for branch in branches for index in top_level(source, branch))
        return "modifier", "adds modifiers to an expression", members
    innermost = scopes[-1] if scopes else None
    if innermost is not None and innermost["kind"] == "bracket":
        return "position", "sits inside brackets, where this check cannot read it", 1
    if innermost is None or innermost["kind"] == "type":
        declared = block["declared"] = {}                 # kept: names are compared across blocks and files
        # No other file sees what a function's body declares, or what a file-local type holds.
        enclosed = any(scope["kind"] != "type" or scope.get("local") for scope in scopes)
        for number, branch in enumerate(branches):
            for name, views, written, local in declarations(source, branch):
                declared.setdefault(name, []).append((number, views, written, local or enclosed))
        for name, found in sorted(declared.items()):
            detail = differs([one[:3] for one in found])
            if detail:
                return "definition", f"declares {name} {detail}", 1
        if innermost is not None:
            for branch in branches:
                for statement in source.statements(branch):
                    start, rest = statement_start(source, statement)
                    wrapped = any(tokens[index].text in DYNAMIC_PROPERTIES for index in statement[:len(statement) - len(rest)])
                    computed = any(is_punctuation(tokens[index], "{") for index in top_level(source, rest))
                    stored = start is not None and start.text in ("var", "let") and not computed
                    if wrapped or (stored and innermost.get("is_view")):
                        return "state", "", 1
        return "declarations", "", 1
    if not builds_views(source, scopes):
        return "code", "", 1
    statements = [statement for branch in branches for statement in source.statements(branch)]
    if all(is_plain(source, statement) for statement in statements):
        return "code", "", 1
    return "view", "adds statements to a body that builds views", len(statements)


def digest_of(parts):
    return hashlib.sha256("\0".join(parts).encode("utf-8")).hexdigest()[:12]


def blocks_of(text):
    """Every outermost watched #if block of a file, classified."""
    source = Source(text)
    tokens = source.tokens
    scopes = []
    open_blocks = []
    found = []
    kept = set()            # the types that private or fileprivate keeps to this file, by their whole names
    for index, token in enumerate(tokens):
        if token.kind == "directive":
            if token.text == "#if":
                open_blocks.append({
                    "line": token.line, "conditions": [token.condition], "branches": [[]], "first": index,
                    "scopes": list(scopes), "watched": bool(WATCHED.search(token.condition)),
                    "nested": any(block["watched"] for block in open_blocks),
                })
            elif not open_blocks:
                raise SourceError(f"line {token.line}: {token.text} without #if")
            elif token.text == "#endif":
                block = open_blocks.pop()
                block["end"] = token.line
                block["last"] = index
                found.append(block)
            else:
                block = open_blocks[-1]
                block["conditions"].append(token.condition if token.text == "#elseif" else "else")
                block["branches"].append([])
                block["watched"] = block["watched"] or (token.text == "#elseif" and bool(WATCHED.search(token.condition)))
            continue
        for block in open_blocks:
            block["branches"][-1].append(index)
        if is_punctuation(token, OPEN):
            scope = {"open": index, "kind": "bracket"}
            if token.text == "{":
                enclosing = scopes[-1]["open"] if scopes else None
                scope.update(classify_brace(source, index, enclosing))
                if scope["kind"] == "type" and scope["local"] and not scope["extension"]:
                    kept.add(".".join([outer["path"] for outer in scopes if outer["kind"] == "type"] + [scope["path"]]))
            scopes.append(scope)
        elif is_punctuation(token, CLOSE):
            scopes.pop()
    if open_blocks:
        raise SourceError(f"line {open_blocks[-1]['line']}: #if without #endif")
    result = []
    for block in sorted(found, key=lambda block: block["line"]):
        if not block["watched"] or block["nested"]:
            continue
        kind, detail, parts = classify_block(source, block)
        content = next((branch for branch in block["branches"] if any(tokens[index].kind != "directive" for index in branch)), [])
        conditions = block["conditions"]
        watched = next(number for number, condition in enumerate(conditions) if WATCHED.search(condition))
        names = []
        # The same name may be declared again in another block, of this file or of another:
        # #if DEBUG … #endif, #if !DEBUG … #endif. Its key is Outer.Inner.member, however the source
        # reaches the member: in the types' braces, or in an extension written as Outer.Inner. A block
        # that its own branches make a definition is compared too: another of its names may differ.
        owner = ".".join(scope.get("path") or scope["name"] for scope in block["scopes"]
                         if scope["kind"] in ("type", "function", "property"))
        for name, found_in in block.get("declared", {}).items():
            key = ".".join(part for part in (owner, name) if part)
            # A member of a type that this file keeps to itself is file-local wherever it is written:
            # an extension of a private type carries no private of its own.
            held = any(key.startswith(path + ".") for path in kept)
            for number, views, written, local in found_in:
                alternative = " | ".join("".join(condition.split()) for condition in conditions[:number + 1])
                names.append((key, name, alternative, views, written, local or held))
        result.append({
            "line": block["line"], "end": block["end"], "class": kind, "detail": detail, "parts": parts,
            "where": place(block["scopes"]), "conditions": " | ".join(conditions),
            "directive": ("#elseif " if watched else "#if ") + conditions[watched],
            "starts": compact(source, [index for index in content if tokens[index].kind != "directive"]),
            # Every token from #if to #endif. Comments and spacing are not tokens.
            "digest": digest_of(token.written for token in tokens[block["first"]:block["last"] + 1]),
            "names": names,
            # Its own branches make it a definition: it keeps that message whatever else its names meet.
            "settled": kind == "definition",
        })
    redeclared(result)
    return result


def redeclared(blocks, across_files=False):
    """Makes a definition of every block that declares a name which another block declares differently
    by configuration. Within one file every declaration counts. Across files, two declarations that
    private or fileprivate keep to two files are two names, so they are not compared with each other.
    Each is still compared with the declarations that other files see: in its own file it stands in
    their place. A block that is a definition by its own branches takes part with all its names, so a
    listed one does not hide the other half of another name."""
    declared = {}
    for block in blocks:
        for key, name, alternative, views, written, local in block["names"]:
            declared.setdefault(key, []).append((block, name, alternative, views, written, across_files and local))
    told = set()
    for _, found in sorted(declared.items()):                 # a type before its members
        shared = [one for one in found if not one[5]]
        groups = [shared]
        for file in sorted({one[0]["file"] for one in found if one[5]}):
            groups.append(shared + [one for one in found if one[5] and one[0]["file"] == file])
        for group in groups:
            if across_files and len({one[0]["file"] for one in group}) < 2:
                continue                                  # one file's declarations: blocks_of compared them
            detail = differs([one[2:5] for one in group])
            if not detail:
                continue
            for block, name, alternative, _, written, _ in group:
                if id(block) in told or block["settled"]:
                    continue                              # its own branches differ: classify_block said how
                told.add(id(block))
                # Name the declaration that differs from this one, in another file when there is one.
                others = [other for other in group if other[2] != alternative]
                if detail == TWO_TYPES:
                    others = [other for other in others if other[4] and other[4] != written] or others
                other = next((other[0] for other in others if other[0].get("file") != block.get("file")), others[0][0])
                there = f"{other['file']}:{other['line']}" if other.get("file") != block.get("file") else "another #if block"
                block.update({"class": "definition", "detail": f"declares {name}, which {there} declares {detail}"})


def scan(root, sources):
    blocks = []
    problems = []
    for folder in sources:
        for path in sorted((root / folder).rglob("*.swift")):
            name = path.relative_to(root).as_posix()
            try:
                for block in blocks_of(path.read_text(encoding="utf-8")):
                    block["file"] = name
                    blocks.append(block)
            except SourceError as error:
                problems.append(f"{name}: {error}")
    # A name's declarations may stand in two files. The check does not know which target compiles a
    # file, so it compares every file it reads.
    redeclared(blocks, across_files=True)
    return blocks, problems


def key_of(entry):
    return entry["file"], entry["where"], entry["class"], entry["starts"], entry.get("parts", 1)


def structural(blocks):
    """The blocks that change a view tree, grouped by the key of the entry that lists them."""
    groups = {}
    for block in blocks:
        if block["class"] in STRUCTURAL:
            groups.setdefault(key_of(block), []).append(block)
    return groups


def entry_digest(group):
    """One digest for the blocks an entry stands for, in whichever order the file holds them."""
    return digest_of(sorted(block["digest"] for block in group))


def compare(blocks, known):
    """Messages for each disagreement between the sources' structural blocks and the known list."""
    found = structural(blocks)
    messages = []
    listed = {}
    for entry in known:
        if key_of(entry) in listed:
            messages.append(f"{entry['file']}: listed twice: {entry['starts']} in {entry['where'] or 'the file'}")
        listed[key_of(entry)] = entry
        if not str(entry.get("purpose", "")).strip():
            messages.append(f"{entry['file']}: the listed difference has no purpose: {entry['starts']}")
        if not str(entry.get("digest", "")).strip():
            messages.append(f"{entry['file']}: the listed difference has no digest: {entry['starts']}. --update records it.")
    for key, group in sorted(found.items()):
        expected = listed.get(key, {}).get("count", 1) if key in listed else 0
        for block in group[expected:]:
            where = f" in {block['where']}" if block["where"] else ""
            messages.append(
                f"{block['file']}:{block['line']}: {block['directive']} {block['detail']}{where}: {block['starts']}"
            )
        recorded = str(listed.get(key, {}).get("digest", "")).strip()
        if recorded and len(group) == expected and recorded != entry_digest(group):
            lines = ", ".join(str(block["line"]) for block in group)
            messages.append(
                f"{group[0]['file']}:{lines}: a listed difference changed: {group[0]['starts']} in "
                f"{group[0]['where'] or 'the file'}. Check that its purpose still holds; --update records the block as it is."
            )
    for key, entry in sorted(listed.items()):
        count = len(found.get(key, []))
        if count < entry.get("count", 1):
            messages.append(
                f"{entry['file']}: a listed difference is gone ({count} of {entry.get('count', 1)} found): "
                f"{entry['starts']} in {entry['where'] or 'the file'}. Remove it from the list."
            )
    return messages


def updated(blocks, known):
    purposes = {key_of(entry): entry.get("purpose", "") for entry in known}
    entries = []
    for key, group in sorted(structural(blocks).items()):
        entry = dict(zip(("file", "where", "class", "starts"), key))
        if key[4] > 1:
            entry["parts"] = key[4]
        if len(group) > 1:
            entry["count"] = len(group)
        entry["digest"] = entry_digest(group)
        entry["purpose"] = purposes.get(key, "")
        entries.append(entry)
    return entries


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", type=Path, default=REPOSITORY, help="The repository to read")
    parser.add_argument("--differences", type=Path, default=DIFFERENCES, help="The list of known differences")
    parser.add_argument("--source", action="append", help="A source folder under the root; repeatable")
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--list", action="store_true", help="Print every watched block with its class")
    action.add_argument("--update", action="store_true", help="Rewrite the list from the sources")
    options = parser.parse_args(arguments)

    blocks, problems = scan(options.root, options.source or [name for name in SOURCES if (options.root / name).is_dir()])
    if problems:
        print("Could not read these sources:\n  " + "\n  ".join(problems), file=sys.stderr)
        return 2
    if options.list:
        for block in blocks:
            print("\t".join((f"{block['file']}:{block['line']}-{block['end']}", block["class"], block["where"],
                             block["conditions"], block["starts"])))
        return 0
    known = json.loads(options.differences.read_text(encoding="utf-8"))["differences"] if options.differences.exists() else []
    if options.update:
        entries = updated(blocks, known)
        options.differences.write_text(
            json.dumps({"about": ABOUT, "differences": entries}, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
        )
        unexplained = sum(1 for entry in entries if not entry["purpose"].strip())
        print(f"Wrote {len(entries)} known differences to {options.differences}; {unexplained} need a purpose.")
        return 0
    messages = compare(blocks, known)
    if messages:
        print(
            "Debug-only code changes a view tree, or the list of known differences is out of date:\n  "
            + "\n  ".join(messages)
            + "\nA Debug build has to make the view tree that Release ships (TESTING.md, Debug and Release view "
            "trees).\nKeep Debug-only work in closures and functions that build no views. A difference that has to "
            f"stay goes into\n{options.differences.name} with its purpose (--update writes the entries and their "
            "digests, and keeps the purposes).",
            file=sys.stderr,
        )
        return 1
    structural = sum(1 for block in blocks if block["class"] in STRUCTURAL)
    print(f"{len(blocks)} Debug-only blocks read; {structural} change a view tree, all of them listed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
