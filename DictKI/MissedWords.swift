import DictCore
import SwiftUI

struct MissedWords: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    let words: [TrainerUnit]
    let more: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(app.t("Слова с ошибками", "Missed words"))
                .font(.subheadline.weight(.semibold))
            ForEach(words) { unit in
                VStack(alignment: .leading, spacing: 2) {
                    theme.worded(unit.spoken).font(.body.weight(.medium))
                    Text(unit.meaning(app.lang)).font(.subheadline).foregroundStyle(theme.secondaryInk)
                }
                .accessibilityElement(children: .combine)
            }
            if more > 0 {
                Text(app.t("И ещё \(more)", "And \(more) more"))
                    .font(.subheadline).foregroundStyle(theme.secondaryInk)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
    }
}
