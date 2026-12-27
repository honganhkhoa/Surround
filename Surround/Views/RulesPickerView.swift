//
//  RulesPickerView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 06/02/2021.
//

import SwiftUI

struct RulesPickerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var draft: ChallengeDraft

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(OGSRule.allCases, id: \.self) { rule in
                    Button(action: { withAnimation(reduceMotion ? nil : .default) { draft.rulesSet = rule }}) {
                        HStack {
                            Text(rule.fullName).bold()
                            Spacer()
                            if draft.rulesSet == rule {
                                Image(systemName: "checkmark")
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                    }
                    if draft.rulesSet == rule {
                        VStack(spacing: 0) {
                            Toggle(isOn: $draft.standardKomi.animation(reduceMotion ? nil : .default)) {
                                if draft.standardKomi && draft.handicap >= 0 {
                                    Text("Standard komi: **\(draft.komi, specifier: "%.1f")**")
                                        .font(.subheadline)
                                } else {
                                    Text("Standard komi")
                                        .font(.subheadline)
                                }
                            }
                            .disabled(!draft.allowsCustomKomi)
                            .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.rulesStandardKomi)
                            if !draft.standardKomi {
                                Spacer().frame(height: 10)
                                GameSettingStepper(
                                    Text("Komi"), value: $draft.komi, in: -36.5...36.5, step: 0.5,
                                    reading: Text(draft.komi, format: .number.precision(.fractionLength(1)))
                                ) {
                                    Text("Custom komi: **\(draft.komi, specifier: "%.1f")**")
                                        .font(.subheadline)
                                }
                                .accessibilityIdentifier(SurroundUITestContract.AccessibilityID.rulesKomi)
                            }
                            Spacer().frame(height: 5)
                            if draft.handicap < 0 {
                                Text("OGS sets komi when the handicap is automatic.")
                                    .font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else if draft.isRanked {
                                (Text("**Custom** komi is not available in **ranked** games."))
                                    .font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom)
                    }
                    Divider()
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarTitle("Advanced rules settings")
    }
}

#if DEBUG
#Preview("Advanced rules — Japanese") {
    @Previewable @StateObject var draft = ChallengeDraft()

    NavigationStack { RulesPickerView(draft: draft) }
}

#Preview("Advanced rules — Unranked custom komi") {
    @Previewable @StateObject var draft: ChallengeDraft = {
        let draft = ChallengeDraft()
        draft.isRanked = false
        draft.rulesSet = .aga
        draft.komi = 0.5
        return draft
    }()

    NavigationStack { RulesPickerView(draft: draft) }
}
#endif
