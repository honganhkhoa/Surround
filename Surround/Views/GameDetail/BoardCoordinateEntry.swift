//
//  BoardCoordinateEntry.swift
//  Surround
//

import SwiftUI

/// A keyboard alternative to clicking the board. The position is the
/// original, the marker is a preview, and neither can send a move.
struct BoardCoordinateEntry: View {
    let request: BoardCoordinateRequest
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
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
        let upperRight = BoardPoint(row: 0, column: board.width - 1)
            .coordinate(width: board.width, height: board.height) ?? ""
        return Text("A1 is at the bottom left. The top right is \(upperRight). Skip the letter I.")
    }

    private func status(legal: Bool) -> Text {
        guard !input.isEmpty else { return instruction }
        guard let point, let name = point.coordinate(width: board.width, height: board.height) else {
            return Text("Enter a coordinate on this board.")
        }
        if case let .hasStone(color) = board[point.row, point.column] {
            return color == .black ? Text("Black already occupies \(name).") : Text("White already occupies \(name).")
        }
        guard legal else { return Text("A move at \(name) is illegal.") }
        return board.nextToMove == .black ? Text("Select \(name) for Black.") : Text("Select \(name) for White.")
    }

    var body: some View {
        let legal = request.candidate(input) != nil
        VStack(alignment: .leading, spacing: 16) {
            Text("Enter Coordinate").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Review the stone on the board before submitting your move.")
                .systemSecondaryText()
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .vertical) {
                BoardView(boardPosition: board, showsCoordinate: true, highlightCoordinates: marker)
                    .frame(width: 300, height: 300)
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                EmptyView()
            }
            VStack(alignment: .leading, spacing: 6) {
                TextField("Coordinate", text: $input, prompt: Text(verbatim: "D4").fieldExample())
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .submitLabel(.done)
                    .focused($focused)
                    .onSubmit {
                        // Read the edited value here. Return ends editing
                        // even when the default button is disabled.
                        guard request.candidate(input) != nil else {
                            Task { @MainActor in focused = true }
                            return
                        }
                        choose(input)
                    }
                    .accessibilityHint(status(legal: legal))
                    .accessibilityIdentifier("game.coordinate.field")
                status(legal: legal)
                    .font(.callout)
                    .systemSecondaryText()
                    .frame(minHeight: 38, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Select Stone") { choose(input) }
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
        .frame(idealWidth: 396, maxWidth: 460)
        .presentationSizing(.fitted)
        .onAppear { focused = true }
    }
}

/// The canvas has no text of its own. Keep one accessible board, with
/// adjustable rows, instead of putting up to 625 points in the tab order.
struct BoardReading: View {
    let position: BoardPosition
    let pending: Move?
    let showsPreview: Bool
    let testValue: String?
    let enterCoordinate: (() -> Void)?
    var identifier = SurroundUITestContract.AccessibilityID.gameBoard
    @State private var rowNumber = 0

    private func coordinate(for move: Move?) -> String? {
        guard case let .placeStone(row, column) = move else { return nil }
        return BoardPoint(row: row, column: column).coordinate(width: position.width, height: position.height)
    }

    private var overview: Text {
        let number = pending == nil ? position.lastMoveNumber
            : position.previousPosition?.lastMoveNumber ?? position.lastMoveNumber
        let size = Text("\(position.width) by \(position.height), move \(number)")
        if let pending = coordinate(for: pending) {
            return Text("\(size), pending stone at \(pending)")
        }
        if let last = coordinate(for: position.lastMove) {
            return Text("\(size), last move at \(last)")
        }
        if position.lastMove == .pass { return Text("\(size), pass") }
        return size
    }

    private func stones(in row: Int, color: StoneColor) -> String {
        (0..<position.width).compactMap { column in
            guard position[row, column] == .hasStone(color) else { return nil }
            return BoardPoint(row: row, column: column).coordinate(width: position.width, height: position.height)
        }.joined(separator: ", ")
    }

    private var value: Text {
        if let testValue { return Text(verbatim: testValue) }
        guard rowNumber > 0, rowNumber <= position.height else { return overview }
        let row = position.height - rowNumber
        let black = stones(in: row, color: .black)
        let white = stones(in: row, color: .white)
        if black.isEmpty && white.isEmpty { return Text("Row \(rowNumber), empty") }
        if black.isEmpty { return Text("Row \(rowNumber), White at \(white)") }
        if white.isEmpty { return Text("Row \(rowNumber), Black at \(black)") }
        return Text("Row \(rowNumber), Black at \(black), White at \(white)")
    }

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(showsPreview ? Text("Board preview") : Text("Go board"))
            .accessibilityValue(value)
            .accessibilityHint("Adjust to read the stones on each row.")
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
