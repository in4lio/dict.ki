import DictCore
import SwiftUI

struct QuestionLine: View {
    @Environment(AppModel.self) private var app
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(text).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(text.replacingOccurrences(of: TrainerUnit.blank, with: app.t("пропуск", "blank")))
            PreparedMark()
        }
        .accessibilityElement(children: .combine)
    }
}

struct RussianNoteLine: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    let note: RussianNote

    var body: some View {
        QuestionLine(text: app.t(note.ru, note.en))
            .font(.footnote).foregroundStyle(theme.secondaryInk)
    }
}
