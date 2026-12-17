import SwiftUI

struct ListenPrompt: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            Label(app.t("Прослушать ещё раз", "Play again"), systemImage: "play.fill")
                .font(.headline)
                .multilineTextAlignment(.center)
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 72)
                .foregroundStyle(theme.tint)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
                .contentShape(RoundedRectangle(cornerRadius: theme.radius))
        }
        .buttonStyle(.plain)
        // The ordinary speaker's label would give away the word.
        .accessibilityLabel(app.t("Прослушать слово ещё раз", "Play the word again"))
        .accessibilityIdentifier("listenAgainButton")
        .onAppear(perform: play)
    }
}
