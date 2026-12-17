import DictCore
import SwiftUI

struct PhraseExercise: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme

    @State private var answer: PhraseAnswer
    let submitted: [String]?
    let check: ([String]) -> Void

    init(tiles: [String], count: Int, submitted: [String]?, check: @escaping ([String]) -> Void) {
        _answer = State(initialValue: PhraseAnswer(tiles: tiles, count: count))
        self.submitted = submitted
        self.check = check
    }

    var body: some View {
        if let submitted {
            let text = submitted.joined(separator: " ")
            Text(text)
                .font(.body.weight(.medium))
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
                .accessibilityLabel(app.t("Ваш ответ: ", "Your answer: ") + text)
        } else {
            let selected = answer.selected
            let tiles = answer.tiles
            let count = answer.count
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(app.t("Ваш ответ · \(selected.count) из \(count)", "Your answer · \(selected.count) of \(count)"))
                        .font(.subheadline).monospacedDigit().foregroundStyle(theme.secondaryInk)
                    if selected.isEmpty {
                        Text(app.t("Нажимайте на слова внизу", "Tap the words below"))
                            .foregroundStyle(theme.secondaryInk).frame(minHeight: 36)
                    } else {
                        TileRows {
                            ForEach(Array(selected.enumerated()), id: \.element) { position, index in
                                Button(tiles[index]) { answer.remove(index) }
                                    .buttonStyle(CapsuleButtonStyle(large: true))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityLabel(tiles[index])
                                    .accessibilityValue(app.t("\(position + 1) из \(count)", "\(position + 1) of \(count)"))
                                    .accessibilityHint(app.t("Убрать из ответа", "Remove from your answer"))
                            }
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))

                TileRows {
                    ForEach(tiles.indices, id: \.self) { index in
                        let taken = selected.contains(index)
                        Button(tiles[index]) { answer.add(index) }
                            .buttonStyle(CapsuleButtonStyle(large: true))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(tiles[index])
                            .accessibilityHint(app.t("Добавить в конец ответа", "Add to the end of your answer"))
                            .disabled(taken || selected.count == count)
                            // Keep the remaining words in place between taps.
                            .opacity(taken ? 0 : 1)
                            .background { if taken { Capsule().fill(theme.emptyFill.opacity(0.5)) } }
                            .accessibilityHidden(taken)
                    }
                }
                if let words = answer.words {
                    Button { check(words) } label: {
                        Text(app.t("Проверить", "Check")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(theme.buttonFill)
                    .controlSize(.large)
                    .accessibilityIdentifier("checkPhraseButton")
                }
            }
        }
    }
}

/// Wrap whole tiles first. Only a word wider than the row needs to wrap inside its button.
private struct TileRows: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        rows(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = rows(width: bounds.width, subviews: subviews).frames
        for (tile, frame) in zip(subviews, frames) {
            tile.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func rows(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let limit = width ?? .infinity
        let gap: CGFloat = 10
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, bottom: CGFloat = 0, widest: CGFloat = 0
        for tile in subviews {
            var size = tile.sizeThatFits(.unspecified)
            if size.width > limit {
                size = tile.sizeThatFits(ProposedViewSize(width: limit, height: nil))
            }
            if x > 0 && x + size.width > limit {
                x = 0
                y = bottom + gap
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            widest = max(widest, x + size.width)
            bottom = max(bottom, y + size.height)
            x += size.width + gap
        }
        return (CGSize(width: limit.isFinite ? limit : widest, height: bottom), frames)
    }
}
