//
//  ChatLine.swift
//  Surround
//
//  Created by Anh Khoa Hong on 30/12/2020.
//

import SwiftUI

extension View {
    /// Keep the sender's profile, links and the row's margins out of the
    /// board preview. A row can leave a lazy stack without a pointer exit.
    @ViewBuilder
    func chatPointerPreview(enabled: Bool = true, changed: @escaping (Bool) -> Void) -> some View {
        if enabled && WindowCommandHost.isSupported {
            onHover(perform: changed)
                .onDisappear { changed(false) }
        } else {
            self
        }
    }
}

private func gameChatReviewLabel(reviewID: Int) -> Text {
    Text(
        "Review: #\(String(reviewID))",
        comment: "Link and accessibility label for a game review shared in chat. The number is the OGS review ID."
    )
}

struct ChatLine: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.surroundTheme) private var theme

    var chatLine: OGSChatLine
    var showUsername = true
    var horizontalAlignment: HorizontalAlignment = .leading
    var isSelected = false
    var accessibilityIdentifier = ""
    var select: () -> Void = {}
    var previewVariation: ((Bool) -> Void)?
    var openProfile: (() -> Void)?
    var openInAnalysis: (() -> Void)?

    private var isThirdPerson: Bool {
        chatLine.isPlainTextBody && chatLine.body.hasPrefix("/me ")
    }

    private var displayedBody: String {
        isThirdPerson ? String(chatLine.body.dropFirst(4)) : chatLine.body
    }

    private var reviewURL: URL? {
        guard let reviewID = chatLine.reviewID else { return nil }
        return URL(string: "\(OGSService.ogsRoot)/review/\(reviewID)")
    }

    private var messageAccessibilityLabel: Text {
        // A merged row can omit its visible sender. Each message still needs
        // that context when VoiceOver focuses the bubble independently.
        let sender = Text(verbatim: chatLine.user.usernameAndRank)
        let body: Text
        if let reviewID = chatLine.reviewID {
            body = gameChatReviewLabel(reviewID: reviewID)
        } else if chatLine.isAnalysis {
            body = Text(
                "Variation: \(displayedBody)",
                comment: "Label for a variation shared in game chat"
            )
        } else {
            body = chatBody
        }
        if let channelTitle {
            let channelAndBody = Text(
                "\(channelTitle), \(body)",
                comment: "Two parts of an accessibility description separated by a comma, such as a speaker and message or a game speed and search status."
            )
            return Text(
                "\(sender), \(channelAndBody)",
                comment: "Two parts of an accessibility description separated by a comma, such as a speaker and message or a game speed and search status."
            )
        }
        return Text(
            "\(sender), \(body)",
            comment: "Two parts of an accessibility description separated by a comma, such as a speaker and message or a game speed and search status."
        )
    }

    var chatBody: Text {
        Text(chatBodyAttributedString())
    }

    private func chatBodyAttributedString() -> AttributedString {
        var result = AttributedString()
        let body = displayedBody
        let coordinateRanges = OGSChatLine.coordinatesRegex.matches(
            in: body,
            range: NSRange(body.startIndex..., in: body)
        ).compactMap { Range($0.range, in: body) }
        var index = body.startIndex
        for coordinateRange in coordinateRanges {
            result.append(AttributedString(String(body[index..<coordinateRange.lowerBound])))
            var highlighted = AttributedString(String(body[coordinateRange]))
            highlighted.foregroundColor = theme.chatCoordinateForeground
            highlighted.font = GameChatMetrics.messageFont.bold()
            result.append(highlighted)
            index = coordinateRange.upperBound
        }
        result.append(AttributedString(String(body[index..<body.endIndex])))
        return result
    }

    @ViewBuilder
    private var username: some View {
        let username = Text(verbatim: "\(chatLine.user.usernameAndRank)")
        if isThirdPerson {
            username.italic()
        } else {
            username
        }
    }

    @ViewBuilder
    private var sender: some View {
        if chatLine.user.id > 0, let openProfile {
            Button(action: openProfile) {
                // The name is drawn 13 points high. iOS 18 weighs all that
                // lies under the finger, the free space around the name too,
                // which has a tap of its own (ChatLog). Where the two came out
                // about even, nobody got the tap. So the name takes taps 5
                // points further. That leaves half of the list's margin free,
                // and reaches 3 points into the line above, not to its text.
                // Below, its own message lies in front and keeps its taps.
                username
                    .contentShape(Rectangle().inset(by: -5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text(
                    "View \(chatLine.user.username)’s profile",
                    comment: "Accessibility label for a button that opens a player's profile"
                )
            )
            .accessibilityValue(Text(verbatim: chatLine.user.usernameAndRank))
            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.profileChatEntry(chatLine.id))
        } else {
            username
        }
    }

    @ViewBuilder
    private var renderedChatBody: some View {
        if let reviewID = chatLine.reviewID,
           let reviewURL {
            Link(destination: reviewURL) {
                gameChatReviewLabel(reviewID: reviewID)
            }
        } else if chatLine.isAnalysis {
            Text(
                "Variation: \(displayedBody)",
                comment: "Label for a variation shared in game chat"
            )
        } else if isThirdPerson {
            chatBody.italic()
        } else {
            chatBody
        }
    }

    private var bubbleColor: Color {
        switch chatLine.channel {
        case .malkovich:
            return Color(.systemGreen).opacity(0.2)
        case .personal:
            return Color(.systemBlue).opacity(0.2)
        case .hidden:
            return Color(.systemPurple).opacity(0.2)
        case .main, .spectator, .shadowban:
            return theme.chatBubble
        }
    }

    private var channelTitle: Text? {
        switch chatLine.channel {
        case .malkovich:
            Text("Malkovich", comment: "Name of the game-chat channel whose messages are hidden from the opponent during the game")
        case .personal:
            Text("Personal", comment: "Name of the private game-chat channel visible only to the message author")
        case .hidden:
            Text(
                "Moderator-only",
                comment: "Badge on a game-chat message visible only to moderators"
            )
        case .main, .spectator, .shadowban:
            nil
        }
    }

    private var channelVisibility: Text {
        switch chatLine.channel {
        case .malkovich:
            Text(
                "Hidden from opponent, visible to spectators",
                comment: "Malkovich game-chat visibility; used as the channel subtitle and accessibility value"
            )
        case .personal:
            Text(
                "Visible only to you",
                comment: "Personal game-chat visibility; used as the channel subtitle, message-field placeholder, and accessibility value"
            )
        case .hidden:
            Text(
                "Visible only to moderators",
                comment: "Hidden game-chat visibility; used as an accessibility value"
            )
        case .main, .spectator, .shadowban:
            Text(verbatim: "")
        }
    }

    @ViewBuilder
    private var channelBadge: some View {
        if let channelTitle {
            Label {
                channelTitle
            } icon: {
                Image(systemName: chatLine.channel == .personal ? "lock.fill" : "eye.slash.fill")
            }
            .accessibilityValue(channelVisibility)
        }
    }
    
    var body: some View {
        HStack {
            if chatLine.user.id == 0 && chatLine.user.username == "system" {
                Spacer()
                renderedChatBody
                    .font(GameChatMetrics.messageFont.bold())
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(
                                isSelected ? Color.accentColor : .clear,
                                lineWidth: 2
                            )
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(perform: select)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(
                        reviewURL == nil ? .isButton : .isLink
                    )
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier(accessibilityIdentifier)
                    .reviewAccessibilityLabel(reviewID: chatLine.reviewID)
                    .accessibilityAction {
                        if let reviewURL {
                            openURL(reviewURL)
                        } else {
                            select()
                        }
                    }
                Spacer()
            } else {
                if case .trailing = horizontalAlignment {
                    Spacer()
                }
                VStack(alignment: horizontalAlignment, spacing: 2) {
                    if showUsername {
                        sender
                            .font(GameChatMetrics.captionFont).bold()
                            .foregroundColor(chatLine.user.nameLabelColor)
                    }
                    VStack(alignment: horizontalAlignment, spacing: 2) {
                        channelBadge
                            .font(GameChatMetrics.captionFont.bold())
                            .foregroundStyle(.secondary)
                        if let variation = chatLine.variation {
                            BoardView(
                                boardPosition: variation.position,
                                variation: variation,
                                markups: .constant(variation.markups)
                            )
                                .frame(width: 176, height: 176)
                                .padding(.top, 5)
                        }
                        renderedChatBody
                            .font(GameChatMetrics.messageFont)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(bubbleColor)
                    .cornerRadius(10)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(
                                isSelected ? Color.accentColor : .clear,
                                lineWidth: 2
                            )
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(perform: select)
                    // The bubble supplies its own label and action. Combining
                    // a single Link inherits button traits on iOS 18 and 26.
                    .accessibilityElement(children: .ignore)
                    .accessibilityRemoveTraits(reviewURL == nil ? [] : .isButton)
                    .accessibilityAddTraits(
                        reviewURL == nil ? .isButton : .isLink
                    )
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier(accessibilityIdentifier)
                    .accessibilityLabel(messageAccessibilityLabel)
                    .accessibilityValue(channelVisibility)
                    .accessibilityAction {
                        if let reviewURL {
                            openURL(reviewURL)
                        } else {
                            select()
                        }
                    }
                    .variationActions(openInAnalysis)
                    .chatPointerPreview(enabled: previewVariation != nil) { previewVariation?($0) }
                }
                if case .leading = horizontalAlignment {
                    Spacer()
                }
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func variationActions(_ open: (() -> Void)?) -> some View {
        if let open {
            contextMenu {
                Button("Open in Analysis", systemImage: "arrow.triangle.branch", action: open)
                    .accessibilityIdentifier("game.chat.openInAnalysis")
            }
            .accessibilityAction(named: Text("Open in Analysis"), open)
        } else {
            self
        }
    }

    @ViewBuilder
    func reviewAccessibilityLabel(reviewID: Int?) -> some View {
        if let reviewID {
            accessibilityLabel(
                gameChatReviewLabel(reviewID: reviewID)
            )
        } else {
            self
        }
    }
}

#if DEBUG
#Preview("Analysis variation", traits: .fixedLayout(width: 300, height: 250)) {
    ChatLine(chatLine: TestData.EuropeanChampionshipWithChat.chatLog[36])
}

#Preview("Spectator message", traits: .fixedLayout(width: 300, height: 100)) {
    ChatLine(chatLine: TestData.EuropeanChampionshipWithChat.chatLog[30])
}

#Preview("Malkovich message", traits: .fixedLayout(width: 300, height: 120)) {
    var chatLine = TestData.EuropeanChampionshipWithChat.chatLog[11]
    chatLine.channel = .malkovich
    return ChatLine(chatLine: chatLine)
}

#Preview("Personal message — Accessibility", traits: .fixedLayout(width: 300, height: 180)) {
    var chatLine = TestData.EuropeanChampionshipWithChat.chatLog[11]
    chatLine.channel = .personal
    return ChatLine(chatLine: chatLine)
        .environment(\.dynamicTypeSize, .accessibility3)
}

#Preview("Trailing message — Dark", traits: .fixedLayout(width: 300, height: 100)) {
    ChatLine(
        chatLine: TestData.EuropeanChampionshipWithChat.chatLog[11],
        horizontalAlignment: .trailing
    )
    .colorScheme(.dark)
}

#Preview("Moderator message", traits: .fixedLayout(width: 300, height: 100)) {
    let game = TestData.EuropeanChampionshipWithChat
    ChatLine(chatLine: game.chatLog[game.chatLog.count - 1])
}

#Preview("Professional player message", traits: .fixedLayout(width: 300, height: 100)) {
    let game = TestData.EuropeanChampionshipWithChat
    ChatLine(chatLine: game.chatLog[game.chatLog.count - 9])
}
#endif
