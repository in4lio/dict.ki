import SwiftUI

struct FormPrompt: View {
    @Environment(\.theme) private var theme
    let text: String
    let meaning: String

    var body: some View {
        Text(text)
            .font(.title3.weight(.medium))
            .accessibilityLabel(text.replacingOccurrences(of: " → ", with: ", "))
        Text(meaning).font(.subheadline).foregroundStyle(theme.secondaryInk)
    }
}
