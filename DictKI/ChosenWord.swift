import DictCore
import SwiftUI

/// Sits under the right word and its meaning so the two can be compared on the same card.
struct ChosenWord: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    let unit: TrainerUnit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(app.t("Ваш выбор", "Your choice")).font(.caption.weight(.semibold)).foregroundStyle(theme.secondaryInk)
            Text(unit.spoken).font(.body.weight(.medium))
            Text(unit.meaning(app.lang)).font(.subheadline)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.well, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }
}
