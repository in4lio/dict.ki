import DictCore
import SwiftUI

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(TrainerModel.self) private var trainer
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @AppStorage(TrainerSound.silentKey) private var silentStudy = false
    /// What became of a file of a set, or why a set was not deleted (`WordSetsSection`).
    @State private var setsNote: String?

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    // One section for both choices, each with a line that says what it is (the owner's review of
                    // 15 December 2026: as two sections they took too much room).
                    Section(model.t("Язык и оформление", "Language and look")) {
                        VStack(alignment: .leading, spacing: 6) {
                            Picker(model.t("Язык", "Language"), selection: $model.lang) {
                                Text("English").tag(ExplainLang.en)
                                Text("Русский").tag(ExplainLang.ru)
                            }
                            .pickerStyle(.segmented)
                            Text(model.t("Язык", "Language"))
                                .font(.footnote).foregroundStyle(theme.secondaryInk)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Picker(model.t("Оформление", "Look"), selection: $model.style) {
                                Text(model.t("Саппоро 72", "Sapporo 72")).tag(AppStyle.standard)
                                Text(model.t("Мюнхен 72", "Munich 72")).tag(AppStyle.munich)
                            }
                            .pickerStyle(.segmented)
                            Text(model.t("Оформление", "Look")).font(.footnote).foregroundStyle(theme.secondaryInk)
                        }
                    }
                    .listRowBackground(theme.surface)

                    Section {
                        Toggle(model.t("Заниматься без звука", "Study without sound"), isOn: $silentStudy).tint(model.theme.tint)
                    } header: {
                        Text(model.t("Тренажёр", "Word trainer"))
                    } footer: {
                        Text(model.t("Слова не озвучиваются сами, упражнения на слух заменяются обычными, и о звуке приложение не спрашивает.",
                                     "Words are not read aloud by themselves, listening exercises turn into the usual ones, and the app does not ask about the sound."))
                    }
                    .listRowBackground(theme.surface)

                    WordSetsSection(note: $setsNote)

                    Section(model.t("Модель", "Model")) {
                        ForEach(model.listedModels) { choice in ModelRow(choice: choice) }
                    }
                    .listRowBackground(theme.surface)

                    Section(model.t("Отладка", "Debugging")) {
                        Toggle(model.t("Показывать время ответа", "Show response time"), isOn: $model.showTimings).tint(model.theme.tint)
                        NavigationLink(model.t("Самопроверка", "Self-test")) { SelfTestScreen() }
                    }
                    .listRowBackground(theme.surface)

                    Section(model.t("О словаре", "About the dictionary")) {
                        if let db = model.engine?.db {
                            LabeledContent(model.t("Слов", "Entries"), value: "\(db.entryCount())")
                            Text(db.meta("attribution") ?? "Wiktionary, CC BY-SA").font(.footnote).foregroundStyle(theme.secondaryInk)
                        } else {
                            Text(model.loadError ?? "—").font(.footnote)
                        }
                    }
                    .listRowBackground(theme.surface)
                }
                // The page stands on the look's own ground, like every other page: on the system's grey the two looks
                // differed here only in the colour of one button.
                .themedList(theme)
                .navigationTitle(model.t("Настройки", "Settings"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(model.t("Готово", "Done")) { dismiss() } } }
                // On the list, not on a row of the sets: a row scrolled away or gone could not show it.
                .alert(model.t("Наборы слов", "Word sets"), isPresented: Binding(get: { setsNote != nil }, set: { if !$0 { setsNote = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(setsNote ?? "")
                }
                .task { await model.refreshStatuses() }
                // The sets are read here when the trainer has not read them yet, and again when their folder changed.
                .onAppear {
                    trainer.load(lang: model.lang)
                    WordSetsSection.applyArguments(trainer, app: model) { setsNote = $0 }
                    // `-autosettingssets` scrolls to the word sets, for a screenshot: their last row to the bottom.
                    // `-autosettingsfooter` scrolls a little further, to their footer.
                    if ProcessInfo.processInfo.arguments.contains("-autosettingssets") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { proxy.scrollTo(WordSetsSection.lastRow, anchor: .bottom) }
                    }
                    if ProcessInfo.processInfo.arguments.contains("-autosettingsfooter"), let first = model.listedModels.first {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { proxy.scrollTo(first.id, anchor: .bottom) }
                    }
                }
            }
        }
    }
}

/// One model of the list. Every icon of the row has the colour of the theme, and the download and delete icons
/// stand in slots of one width at the right edge, so they line up from row to row.
struct ModelRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let choice: ModelChoice
    @State private var confirmingDelete = false
    /// 32 points at the standard text size, larger with it, so that a large symbol is not cut by the row's edge
    /// (the design review of 19 December 2026). Never smaller, so the tap area stays 44. The word sets above use the
    /// same slot.
    @ScaledMetric(relativeTo: .body) private var scaledSlot: CGFloat = 32
    private var slot: CGFloat { max(scaledSlot, 32) }

    var body: some View {
        let status = model.statuses[choice]
        let stored = model.storedBytes[choice] ?? 0
        HStack(spacing: 12) {
            Image(systemName: model.modelChoice == choice ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(model.modelChoice == choice ? theme.tint : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(choice == .none ? model.t("Без модели", "No model") : choice.displayName)
                    if status == .ready { ModelTick() }
                }
                let text = detail(status)
                if !text.isEmpty { Text(text).font(.caption).foregroundStyle(theme.secondaryInk) }
                if let note = choice.note { Text(model.lang == .ru ? note.ru : note.en).font(.caption).foregroundStyle(theme.secondaryInk) }
                if case .downloading(let f)? = status { ProgressView(value: f) }
            }
            Spacer(minLength: 8)
            if case .needsDownload? = status {
                Button { model.download(choice) } label: { Image(systemName: "icloud.and.arrow.down").frame(width: slot, height: slot).tapArea(6) }
                    .buttonStyle(.borderless)
                    .tint(theme.tint)
                    .accessibilityLabel(model.t("Скачать модель \(choice.displayName)", "Download model \(choice.displayName)"))
            }
            if canDelete(status, stored: stored) {
                // Not red: the question that follows has the red button.
                Button { confirmingDelete = true } label: { Image(systemName: "trash").frame(width: slot, height: slot).tapArea(6) }
                    .buttonStyle(.borderless)
                    .tint(theme.tint)
                    .disabled(model.busy)
                    .accessibilityLabel(model.t("Удалить модель \(choice.displayName)", "Delete model \(choice.displayName)"))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if status == .ready || status == .notNeeded { model.modelChoice = choice } }
        .accessibilityAddTraits(model.modelChoice == choice ? .isSelected : [])
        .confirmationDialog(
            model.t("Удалить модель \(choice.displayName)?", "Delete model \(choice.displayName)?"),
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button(model.t("Удалить и освободить \(sizeText(stored))", "Delete and free \(sizeText(stored))"), role: .destructive) {
                model.deleteModel(choice)
            }
            Button(model.t("Отмена", "Cancel"), role: .cancel) {}
        } message: {
            Text(model.t("Модель можно будет скачать снова, для этого понадобится интернет.", "You can download the model again later; that needs the internet."))
        }
    }

    /// A model can be deleted when its files take space on the device and no download is running. Leftovers of a
    /// failed download count too: they can be several gigabytes.
    private func canDelete(_ status: ModelStatus?, stored: Int64) -> Bool {
        if case .downloading? = status { return false }
        return choice.isMLX && stored > 1_000_000
    }

    private func sizeText(_ bytes: Int64) -> String {
        let megabytes = Double(bytes) / 1_000_000
        if megabytes < 100 { return String(format: model.t("%.0f МБ", "%.0f MB"), megabytes) }
        return String(format: model.t("%.1f ГБ", "%.1f GB"), megabytes / 1000)
    }

    private func detail(_ status: ModelStatus?) -> String {
        let size = choice.downloadGB.map { String(format: model.t("%.1f ГБ", "%.1f GB"), $0) }
        switch status {
        case .ready?: return size ?? ""
        case .notNeeded?: return model.t("только поиск по словарям", "dictionary search only")
        case .needsDownload?: return size ?? ""
        case .downloading(let f)?: return model.t("скачивается: \(Int(f * 100))%", "downloading: \(Int(f * 100))%")
        case .unavailable(let why)?: return why
        case nil: return "…"
        }
    }
}
