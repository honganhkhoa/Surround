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
  definition  two branches declare the same view-returning member or view type

Blocks that hold only declarations, or statements where no views are built,
are left alone. A block under SURROUND_ANIMATION_DIAGNOSTICS alone is not
read: only a build that asks for the diagnostics compiles it.

debug-view-tree-differences.json lists the known differences, each with its
purpose. The check fails when the sources and that list disagree either way,
so a new difference needs a reviewed entry and a removed one leaves the list.

    validate-debug-view-tree.py            check; exit 1 on a disagreement
    validate-debug-view-tree.py --list     print every block with its class
    validate-debug-view-tree.py --update   rewrite the list, keeping purposes

It reads tokens, not types. It does not see a view held in a local or a
type-erased value that differs by configuration, a view built for UIKit
outside a view-returning declaration, or a flag read at run time. Standard
library only; no Xcode or simulator.
"""
import argparse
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
    "when its block goes, and add one only with its purpose (TESTING.md, Debug and Release view trees)."
)

WATCHED = re.compile(r"\bDEBUG\b|\btargetEnvironment\s*\(\s*simulator\s*\)")
STRUCTURAL = ("modifier", "view", "definition", "position")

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
IMPERATIVE_LABELS = {"action", "perform", "onDismiss", "onCommit", "onEditingChanged", "completion", "get", "set"}
# Closures that build views wherever they are written; a capitalized name counts as a view's too.
BUILDER_CLOSURES = {"overlay", "background", "toolbar", "sheet", "popover", "fullScreenCover", "safeAreaInset",
                    "contextMenu", "mask", "swipeActions", "navigationDestination", "commands", "inspector"}
BUILDER_LABELS = {"content", "label", "header", "footer", "destination", "placeholder", "actions", "message"}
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


class Token:
    __slots__ = ("kind", "text", "line", "first", "condition")

    def __init__(self, kind, text, line, first, condition=None):
        self.kind = kind            # id, literal, attribute, punctuation, operator, directive
        self.text = text
        self.line = line
        self.first = first          # the first token on its line
        self.condition = condition  # of #if and #elseif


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

    def add(kind, value, at, condition=None):
        nonlocal first
        tokens.append(Token(kind, value, at, first, condition))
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
            add("literal", text[start:index] if index - start <= 40 and line == start_line else '"…"', start_line)
        elif character == "#":
            hashes = run_length(text, index, "#")
            after = index + hashes
            if text.startswith('"', after):
                start_line = line
                index, line = skip_string(text, after, line, hashes)
                add("literal", '"…"', start_line)
            elif text.startswith("/", after):
                end = text.find("/" + "#" * hashes, after + 1)
                if end < 0:
                    raise SourceError(f"line {line}: the regular expression literal never ends")
                add("literal", "#/…/#", line)
                line += text.count("\n", index, end)
                index = end + 1 + hashes
            else:
                end = word_end(after)
                name = text[index:end]
                if first and name in DIRECTIVES:
                    end_of_line = text.find("\n", end)
                    end_of_line = length if end_of_line < 0 else end_of_line
                    condition = re.sub(r"/\*.*?\*/", " ", text[end:end_of_line]).split("//", 1)[0].strip()
                    if name in ("#if", "#elseif") and re.search(r"(&&|\|\||\(|!)$", condition):
                        raise SourceError(f"line {line}: a {name} condition that continues on the next line")
                    add("directive", name, line, condition)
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
            add("id", text[index + 1:end], line)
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
            add("operator", text[index:end], line)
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
        if previous.kind in ("operator", "attribute") or is_punctuation(previous, ",([:."):
            return True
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
            if token.kind == "directive" or is_punctuation(token, OPEN):
                break
            start = self.match[index] if is_punctuation(token, CLOSE) else index
            items.append((start, index))
            if self.tokens[start].first and (start == 0 or not self.continues(start)):
                break
            index = start - 1
        items.reverse()
        return items

    def statements(self, indices):
        """Splits token indices, which may leave out directives, into top-level statements."""
        result = []
        current = []
        depth = 0
        for index in indices:
            token = self.tokens[index]
            if token.kind == "directive":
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
        return {"kind": "type", "name": declared, "is_view": is_view}
    if name in ("init", "deinit"):
        return {"kind": "function", "name": name, "builds_views": False}
    builder = any(attribute.endswith("Builder") for attribute in attributes)
    if name in ("func", "subscript"):
        result = ""
        for offset in range(len(rest)):
            first, last = rest[offset]
            if first == last and tokens[first].kind == "operator" and tokens[first].text == "->":
                result = source.text(rest[offset + 1:])
        return {"kind": "function", "name": declared, "builds_views": builder or declares_views(result)}
    # var or let: a computed property's body, or a closure in its initial value.
    if any(first == last and tokens[first].kind == "operator" and tokens[first].text == "=" for first, last in rest):
        for offset in range(len(rest)):
            first, last = rest[offset]
            if first == last and tokens[first].kind == "operator" and tokens[first].text == "=":
                return closure_scope(source, rest[offset + 1:], enclosing, [])
    declared_type = ""
    for offset in range(len(rest)):
        if single_in(tokens, rest, offset, ":"):
            declared_type = source.text(rest[offset + 1:])
            break
    return {"kind": "property", "name": declared, "builds_views": builder or declares_views(declared_type)}


def single_in(tokens, items, position, character):
    first, last = items[position]
    return first == last and is_punctuation(tokens[first], character)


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
    return {"kind": "closure", "callee": callee, "label": label, "takes_action": takes_action,
            "builder": any(attribute.endswith("Builder") for attribute in attributes)}


def closure_builds_views(source, scope):
    """True, False, or None when the closure's name and contents do not say."""
    callee, label = scope["callee"], scope["label"]
    if scope["builder"]:
        return True
    if label in IMPERATIVE_LABELS or (label is None and callee in IMPERATIVE_CLOSURES):
        return False
    if callee == "Button" and label is None and not scope["takes_action"]:
        return False                                      # Button { action } label: { … }
    body = list(range(scope["open"] + 1, source.match[scope["open"]]))
    for position, index in enumerate(top_level(source, body)):
        # Leave out the closure's own "[captures] parameters in", which its first line holds.
        token = source.tokens[index]
        if token.first and position:
            break
        if token.kind == "id" and token.text == "in" and source.tokens[body[0]].text != "for":
            body = body[body.index(index) + 1:]
            break
    for statement in source.statements(body):
        start, rest = statement_start(source, statement)
        if start is None:
            continue
        if start.kind == "id" and start.text in ("guard", "return", "defer", "for", "while"):
            return False                                  # a view builder takes none of these
        if is_assignment(source, start, rest):
            return False
    if label in BUILDER_LABELS or callee in BUILDER_CLOSURES or (callee is not None and callee[:1].isupper()):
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
    """Whether a statement cannot become a view: a declaration, an assignment, or control flow and
    calls that a view builder does not accept."""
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
        bodies = [index for index in top_level(source, rest) if is_punctuation(tokens[index], "{")]
        return all(
            is_plain(source, inner)
            for brace in bodies
            for inner in source.statements(range(brace + 1, source.match[brace]))
        )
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


def declared_names(source, statement):
    """(name, declares views) for a declaration statement, or None."""
    tokens = source.tokens
    visible = list(top_level(source, statement))
    for offset, index in enumerate(visible):
        token = tokens[index]
        if token.kind != "id" or token.text not in (TYPES | {"func", "var", "let", "subscript", "typealias"}):
            continue
        if token.text == "class" and offset + 1 < len(visible) and tokens[visible[offset + 1]].text in ("func", "var", "let"):
            continue
        name = tokens[visible[offset + 1]].text if offset + 1 < len(visible) else token.text
        signature = []
        for following in visible[offset + 1:]:
            if is_punctuation(tokens[following], "{") or (tokens[following].kind == "operator" and tokens[following].text == "="):
                break
            signature.append(tokens[following].text)
        signature = " ".join(signature)
        if token.text == "typealias":
            return name, True
        if token.text in TYPES:
            return name, any(word in VIEW_PROTOCOLS for word in re.findall(r"\w+", signature.partition(":")[2]))
        builder = any(tokens[index].kind == "attribute" and tokens[index].text.endswith("Builder") for index in visible[:offset])
        return name, builder or declares_views(signature)
    return None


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
        seen = {}
        for number, branch in enumerate(branches):
            for statement in source.statements(branch):
                declared = declared_names(source, statement)
                if declared is not None:
                    name, views = declared
                    seen.setdefault(name, []).append((number, views))
        for name, found in sorted(seen.items()):
            if len({number for number, _ in found}) > 1 and any(views for _, views in found):
                return "definition", f"declares {name} differently by configuration", 1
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


def blocks_of(text):
    """Every outermost watched #if block of a file, classified."""
    source = Source(text)
    tokens = source.tokens
    scopes = []
    open_blocks = []
    found = []
    for index, token in enumerate(tokens):
        if token.kind == "directive":
            if token.text == "#if":
                open_blocks.append({
                    "line": token.line, "conditions": [token.condition], "branches": [[]],
                    "scopes": list(scopes), "watched": bool(WATCHED.search(token.condition)),
                    "nested": any(block["watched"] for block in open_blocks),
                })
            elif not open_blocks:
                raise SourceError(f"line {token.line}: {token.text} without #if")
            elif token.text == "#endif":
                block = open_blocks.pop()
                block["end"] = token.line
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
        result.append({
            "line": block["line"], "end": block["end"], "class": kind, "detail": detail, "parts": parts,
            "where": place(block["scopes"]), "conditions": " | ".join(block["conditions"]),
            "starts": compact(source, [index for index in content if tokens[index].kind != "directive"]),
        })
    return result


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
    return blocks, problems


def key_of(entry):
    return entry["file"], entry["where"], entry["class"], entry["starts"], entry.get("parts", 1)


def compare(blocks, known):
    """Messages for each disagreement between the sources' structural blocks and the known list."""
    found = {}
    for block in blocks:
        if block["class"] in STRUCTURAL:
            found.setdefault(key_of(block), []).append(block)
    messages = []
    listed = {}
    for entry in known:
        if key_of(entry) in listed:
            messages.append(f"{entry['file']}: listed twice: {entry['starts']} in {entry['where'] or 'the file'}")
        listed[key_of(entry)] = entry
        if not str(entry.get("purpose", "")).strip():
            messages.append(f"{entry['file']}: the listed difference has no purpose: {entry['starts']}")
    for key, group in sorted(found.items()):
        expected = listed.get(key, {}).get("count", 1) if key in listed else 0
        for block in group[expected:]:
            where = f" in {block['where']}" if block["where"] else ""
            messages.append(
                f"{block['file']}:{block['line']}: #if {block['conditions'].split(' | ')[0]} {block['detail']}{where}: "
                f"{block['starts']}"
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
    counts = {}
    for block in blocks:
        if block["class"] in STRUCTURAL:
            counts[key_of(block)] = counts.get(key_of(block), 0) + 1
    entries = []
    for key, count in sorted(counts.items()):
        entry = dict(zip(("file", "where", "class", "starts"), key))
        if key[4] > 1:
            entry["parts"] = key[4]
        if count > 1:
            entry["count"] = count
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
            f"stay goes into\n{options.differences.name} with its purpose (--update keeps the list's format).",
            file=sys.stderr,
        )
        return 1
    structural = sum(1 for block in blocks if block["class"] in STRUCTURAL)
    print(f"{len(blocks)} Debug-only blocks read; {structural} change a view tree, all of them listed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
