//
//  BoardCoordinateEntry.swift
//  Surround
//

import SwiftUI

extension AnalyzeBoardTool {
    var localizedTitle: LocalizedStringResource {
        switch self {
        case .moves: LocalizedStringResource("Add moves")
        case .letters: LocalizedStringResource("Letters")
        case .numbers: LocalizedStringResource("Numbers")
        case .triangle: LocalizedStringResource("Triangle")
        case .square: LocalizedStringResource("Square")
        case .circle: LocalizedStringResource("Circle")
        case .cross: LocalizedStringResource("X")
        case .eraser: LocalizedStringResource("Eraser")
        }
    }
}

private extension BoardMarkup {
    /// A shared variation can have both a label and several shapes on
    /// one intersection. Use a stable reading order for those shapes.
    var spokenName: String {
        var names = [String]()
        if let label, !label.isEmpty {
            names.append(String(localized: "Label \(label)"))
        }
        for shape in BoardMarkShape.allCases where shapes.contains(shape) {
            if let tool = AnalyzeBoardTool(rawValue: shape.rawValue) {
                names.append(String(localized: tool.localizedTitle))
            }
        }
        return names.formatted(.list(type: .and))
    }
}

private func coordinateInstruction(on board: BoardPosition) -> Text {
    let upperRight = BoardPoint(row: 0, column: board.width - 1)
        .coordinate(width: board.width, height: board.height) ?? ""
    return Text("A1 is at the bottom left. The top right is \(upperRight). Skip the letter I.")
}

/// Return reads the latest field value, including when typing and
/// pressing Return before SwiftUI next updates the button state.
private struct CoordinateField: View {
    @Binding var input: String
    let message: Text
    let submit: () -> Bool
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Coordinate", text: $input, prompt: Text(verbatim: "D4").fieldExample())
                .textFieldStyle(.roundedBorder)
                .font(.body.monospaced())
                .autocorrectionDisabled()
                .textInputAutocapitalization(.characters)
                .submitLabel(.done)
                .focused($focused)
                .onSubmit {
                    if !submit() { Task { @MainActor in focused = true } }
                }
                .accessibilityHint(message)
                .accessibilityIdentifier("game.coordinate.field")
            message
                .font(.callout)
                .systemSecondaryText()
                .frame(minHeight: 38, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("game.coordinate.status")
        }
        .onAppear { focused = true }
    }
}

/// A keyboard alternative to clicking the board. The position is the
/// original, the marker is a preview, and neither can send a move.
struct BoardCoordinateEntry: View {
    let request: BoardCoordinateRequest
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""

    private var board: BoardPosition { request.position }

    private var point: BoardPoint? {
        BoardPoint(coordinate: input, width: board.width, height: board.height)
    }

    private var marker: [[Int]] {
        guard let point else { return [] }
        return [[board.height - point.row - 1, point.column]]
    }

    private var instruction: Text {
        if let analysis = request.analysis {
            if request.editsMarks {
                return Text("\(Text("Board editing tool")) · \(Text(analysis.tool.localizedTitle))")
            }
            return Text("Explore a move in this variation. The game stays unchanged.")
        }
        return Text("Review the stone on the board before submitting your move.")
    }

    private var legal: Bool {
        request.editsMarks ? request.updatedMarks(input) != nil : request.candidate(input) != nil
    }

    private var diagramMarks: BoardMarkups {
        request.updatedMarks(input) ?? request.analysis?.markups ?? [:]
    }

    private var status: Text {
        guard !input.isEmpty else { return coordinateInstruction(on: board) }
        guard let point, let name = point.coordinate(width: board.width, height: board.height) else {
            return Text("Enter a coordinate on this board.")
        }
        if request.editsMarks {
            guard let updated = request.updatedMarks(input) else { return Text("No mark at \(name).") }
            let previous = request.analysis?.markups[point]
            if let next = updated[point] {
                if let previous, previous.isVisible {
                    return Text("Replace \(previous.spokenName) at \(name) with \(next.spokenName).")
                }
                return Text("\(next.spokenName) at \(name)")
            }
            if let previous { return Text("Remove \(previous.spokenName) at \(name).") }
            return Text("No mark at \(name).")
        }
        if case let .hasStone(color) = board[point.row, point.column] {
            return color == .black ? Text("Black already occupies \(name).") : Text("White already occupies \(name).")
        }
        guard legal else { return Text("A move at \(name) is illegal.") }
        return board.nextToMove == .black ? Text("Select \(name) for Black.") : Text("Select \(name) for White.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Enter Coordinate").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            instruction
                .systemSecondaryText()
                .fixedSize(horizontal: false, vertical: true)
            // On a landscape iPad the software keyboard can leave less
            // than 300 points for the diagram. Keep both actions in reach.
            BoardView(boardPosition: board, showsCoordinate: true, highlightCoordinates: marker,
                      markups: .constant(diagramMarks), showsEstimate: !request.isAnalysis)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 300, minHeight: 0, idealHeight: 300, maxHeight: 300)
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            CoordinateField(input: $input, message: status) {
                guard legal else { return false }
                choose(input)
                return true
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("game.coordinate.cancel")
                Button { choose(input) } label: {
                    if request.editsMarks { Text("Apply Change") }
                    else if request.isAnalysis { Text("Add to Analysis") }
                    else { Text("Select Stone") }
                }
                .buttonStyle(.borderedProminent)
                #if targetEnvironment(macCatalyst)
                .tint(SurroundTheme.standard.prominentActionFill)
                #endif
                .keyboardShortcut(.defaultAction)
                .disabled(!legal)
                .accessibilityIdentifier("game.coordinate.select")
            }
        }
        .padding(24)
        #if targetEnvironment(macCatalyst)
        // Measure the wrapping instructions at their final width. On
        // reopening, a fitted Catalyst sheet could otherwise grow to
        // 1,710 pt tall and push the game below the display.
        .frame(width: 396)
        #else
        .frame(idealWidth: 396, maxWidth: 460)
        #endif
        .presentationSizing(.fitted)
    }
}

/// Scoring can affect more than the entered point. Return goes to a
/// separate review, with no default button that can send the change.
struct ScoringCoordinateEntry: View {
    let board: BoardPosition
    let send: (ScoringSelection) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var option: StoneRemovalOption
    @State private var review: ScoringSelection?
    @AccessibilityFocusState private var readingReview: Bool
    #if targetEnvironment(macCatalyst)
    @FocusState private var reviewFocused: Bool
    #endif

    init(board: BoardPosition, option: StoneRemovalOption, send: @escaping (ScoringSelection) -> Void) {
        self.board = board
        _option = State(initialValue: option)
        self.send = send
    }

    private var selection: ScoringSelection? {
        ScoringSelection(coordinate: input, option: option, on: board)
    }

    private func action(for change: ScoringSelection) -> Text {
        switch change.state {
        case .empty:
            return change.restoring ? Text("Clear neutral marks") : Text("Mark as neutral")
        case .hasStone(let color):
            let stones = color == .black ? Text("Black") : Text("White")
            let edit = change.restoring ? Text("Mark as alive") : Text("Mark as dead")
            return Text("\(stones) · \(edit)")
        }
    }

    private func status(for change: ScoringSelection?) -> Text {
        guard !input.isEmpty else { return coordinateInstruction(on: board) }
        guard let change else { return Text("Enter a coordinate on this board.") }
        return Text("\(action(for: change)) · \(Text("Intersections (\(change.points.count))"))")
    }

    private func showReview() -> Bool {
        guard review == nil, let selection else { return false }
        review = selection
        return true
    }

    private func diagram(_ proposal: ScoringSelection?) -> some View {
        let marks = proposal?.points.map { [board.height - $0[0] - 1, $0[1]] } ?? []
        return BoardView(boardPosition: board, showsCoordinate: true, highlightCoordinates: marks)
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func reviewDetails(_ change: ScoringSelection) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            action(for: change).font(.headline)
            Text("Intersections (\(change.points.count))")
                .font(.callout)
                .systemSecondaryText()
        }
        .accessibilityElement(children: .combine)
        .accessibilityFocused($readingReview)
        .accessibilityIdentifier("game.scoring.summary")
        #if targetEnvironment(macCatalyst)
        // The text field leaves the sheet when the review appears.
        // Catalyst misses the button shortcut here. Handle it on the
        // focused summary without making Send the default action.
        .focusable()
        .focused($reviewFocused)
        .onAppear { reviewFocused = true }
        .onKeyPress(.return, phases: .down) { key in
            guard key.modifiers == .command, let review else { return .ignored }
            send(review)
            return .handled
        }
        #endif
        .onAppear { readingReview = true }
        ScrollView {
            Text(verbatim: change.coordinates(on: board))
                .font(.body.monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("game.scoring.points")
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: 64)
    }

    @ViewBuilder
    private func details(_ proposal: ScoringSelection?) -> some View {
        if let review {
            reviewDetails(review)
        } else {
            Picker("Stone removal option", selection: $option) {
                Text("Toggle group").tag(StoneRemovalOption.toggleGroup)
                Text("Toggle single point").tag(StoneRemovalOption.toggleSinglePoint)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("game.scoring.scope")
            CoordinateField(input: $input, message: status(for: proposal), submit: showReview)
        }
    }

    var body: some View {
        let proposal = review ?? selection
        VStack(alignment: .leading, spacing: 14) {
            Group {
                if review == nil { Text("Enter Coordinate") }
                else { Text("Review Scoring Change") }
            }
            .font(.title2.bold())
            .accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .vertical) {
                diagram(proposal).frame(height: 262)
                diagram(proposal).frame(height: 184)
                EmptyView()
            }
            #if targetEnvironment(macCatalyst)
            // Keep the same space for a two-line picker or a summary
            // and three lines of coordinates, including taller scripts.
            // A change of even a few points can otherwise make ViewThatFits
            // switch to the smaller diagram when opening the review.
            VStack(alignment: .leading, spacing: 14) {
                details(proposal)
            }
            .frame(minHeight: 124, alignment: .topLeading)
            #else
            details(proposal)
            #endif
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("game.scoring.cancel")
                Spacer()
                if let review {
                    Button("Back") { self.review = nil }
                        .accessibilityIdentifier("game.scoring.back")
                    Button("Send Change") { send(review) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Send Change (⌘↩)")
                        .accessibilityIdentifier("game.scoring.send")
                } else {
                    Button("Review Change") { _ = showReview() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(proposal == nil)
                        .accessibilityIdentifier("game.scoring.review")
                }
            }
            #if targetEnvironment(macCatalyst)
            .tint(SurroundTheme.standard.prominentActionFill)
            #endif
        }
        .padding(24)
        .frame(idealWidth: 410, maxWidth: 480)
        .presentationSizing(.fitted)
    }
}

/// The canvas has no text of its own. Keep one accessible board, with
/// adjustable rows, instead of putting up to 625 points in the tab order.
struct BoardReading: View {
    @ObservedObject var position: BoardPosition
    let pending: Move?
    let showsPreview: Bool
    let testValue: String?
    let enterCoordinate: (() -> Void)?
    var identifier = SurroundUITestContract.AccessibilityID.gameBoard
    var scoring = false
    var markups = BoardMarkups()
    @State private var rowNumber = 0

    private func coordinate(for move: Move?) -> String? {
        guard case let .placeStone(row, column) = move else { return nil }
        return BoardPoint(row: row, column: column).coordinate(width: position.width, height: position.height)
    }

    private var overview: Text {
        let number = pending == nil ? position.lastMoveNumber
            : position.previousPosition?.lastMoveNumber ?? position.lastMoveNumber
        let size = Text("\(position.width) by \(position.height), move \(number)")
        if scoring { return Text("\(size), scoring") }
        if let pending = coordinate(for: pending) {
            return Text("\(size), pending stone at \(pending)")
        }
        if let last = coordinate(for: position.lastMove) {
            return Text("\(size), last move at \(last)")
        }
        if position.lastMove == .pass { return Text("\(size), pass") }
        return size
    }

    private var value: Text {
        if let testValue { return Text(verbatim: testValue) }
        guard let row = BoardRowReading(rowNumber: rowNumber, on: position, markups: markups) else {
            let count = markups.values.lazy.filter(\.isVisible).count
            if count > 0 { return Text("\(overview), \(Text("Marked points (\(count))"))") }
            return overview
        }
        var description: Text
        if row.black.isEmpty && row.white.isEmpty {
            description = row.neutral.isEmpty && row.marks.isEmpty
                ? Text("Row \(rowNumber), empty") : Text("Row \(rowNumber), no stones")
        } else if row.black.isEmpty { description = Text("Row \(rowNumber), White at \(row.white)") }
        else if row.white.isEmpty { description = Text("Row \(rowNumber), Black at \(row.black)") }
        else { description = Text("Row \(rowNumber), Black at \(row.black), White at \(row.white)") }
        if !row.dead.isEmpty { description = Text("\(description), marked dead at \(row.dead)") }
        if !row.neutral.isEmpty { description = Text("\(description), neutral points at \(row.neutral)") }
        if !row.marks.isEmpty {
            let names = row.marks.map { String(localized: "\($0.markup.spokenName) at \($0.coordinate)") }
            description = Text("\(description), \(names.formatted(.list(type: .and)))")
        }
        return description
    }

    private var hint: Text {
        if scoring { return Text("Adjust to hear stones and scoring marks by row.") }
        if markups.values.contains(where: \.isVisible) { return Text("Adjust to hear stones and marks by row.") }
        return Text("Adjust to read the stones on each row.")
    }

    private var board: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(showsPreview ? Text("Board preview") : Text("Go board"))
            .accessibilityValue(value)
    }

    #if targetEnvironment(macCatalyst)
    // Catalyst exposes an adjustable control's text through AXValueDescription.
    // XCTest reads only the numeric AXValue. The offline journey also reads
    // the same text on a separate element, without replacing the control.
    private var needsTextProbe: Bool {
        #if DEBUG && MAIN_APP
        return SurroundUITestContract.isEnabled
            && ProcessInfo.processInfo.arguments.contains(SurroundUITestContract.boardTextProbeLaunchArgument)
        #else
        return false
        #endif
    }

    var body: some View {
        if needsTextProbe {
            ZStack {
                board.accessibilityIdentifier(identifier)
                adjustable.accessibilityIdentifier(identifier + ".rows")
            }
        } else {
            adjustable.accessibilityIdentifier(identifier)
        }
    }
    #else
    var body: some View {
        adjustable.accessibilityIdentifier(identifier)
    }
    #endif

    private var adjustable: some View {
        board
            .accessibilityHint(hint)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: rowNumber = rowNumber < position.height ? rowNumber + 1 : 0
                case .decrement: rowNumber = rowNumber == 0 ? position.height : rowNumber - 1
                @unknown default: break
                }
            }
            .accessibilityActions {
                if let enterCoordinate {
                    Button("Enter Coordinate…", action: enterCoordinate)
                }
            }
            .onChange(of: ObjectIdentifier(position)) { _, _ in rowNumber = 0 }
    }
}
