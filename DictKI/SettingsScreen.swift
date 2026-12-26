import DictCore
import SwiftUI

struct SettingsScreen: View {
    /// The privacy policy, on the app's page beside the catalog of word sets. The App Store page links to it too.
    static let privacyPolicy = URL(string: "https://mobiusprompt.com/dict.ki/privacy.html")!
    /// The legal notice, on the same page: it has the addresses to write to. "Licences and sources" sends a rights
    /// holder there who asks for the removal of a quotation.
    static let impressum = URL(string: "https://mobiusprompt.com/dict.ki/impressum.html")!
    /// The last row of the page, for `-autosettingsabout`.
    private static let lastRow = "settings.last"

    @Environment(AppModel.self) private var model
    @Environment(TrainerModel.self) private var trainer
    @Environment(SetCatalog.self) private var catalog
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @AppStorage(TrainerSound.silentKey) private var silentStudy = false
    /// What became of a file of a set, or why a set was not deleted (`WordSetsSection`).
    @State private var setsNote: String?
    /// The question a model row asked. The list shows it, outside the rows (the owner, 19 December 2026: in the
    /// question that the row of a model not downloaded in full showed, no button answered).
    @State private var modelQuestion: ModelQuestion?
    /// `-autosettingslicenses` opens the page of licences, where nothing can tap.
    @State private var showLicenses = ProcessInfo.processInfo.arguments.contains("-autosettingslicenses")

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

                    // The footer says what the switch does as it stands: said only of the switch on, it read as if a
                    // session had sound with the switch off (the owner and Astra's design review, 25 December 2026).
                    Section {
                        Toggle(model.t("Заниматься всегда без звука", "Always study without sound"), isOn: $silentStudy).tint(model.theme.tint)
                    } header: {
                        Text(model.t("Тренажёр", "Word trainer"))
                    } footer: {
                        Text(silentStudy
                             ? model.t("Слова не озвучиваются автоматически, упражнения на слух заменяются письменными, и о включении звука приложение не спрашивает.",
                                       "Words are not read aloud automatically, listening exercises become written ones, and the app does not ask to turn the sound on.")
                             : model.t("Каждое занятие начинается без звука. Включить его на одно занятие можно кнопкой с динамиком или на первом упражнении на слух.",
                                       "Every session starts without sound. The speaker button, or the first listening exercise, turns it on for that session."))
                        // The ink of the captions in the rows, as under the favourites: the list's own grey stood at
                        // some 3.3:1 against the ground (Astra's design review, 25 December 2026).
                        .foregroundStyle(theme.secondaryInk)
                    }
                    .listRowBackground(theme.surface)

                    WordSetsSection(note: $setsNote)

                    Section(model.t("Модель", "Model")) {
                        ForEach(model.listedModels) { choice in ModelRow(choice: choice, question: $modelQuestion) }
                    }
                    .listRowBackground(theme.surface)

                    if AppModel.developmentTools {
                        Section(model.t("Отладка", "Debugging")) {
                            Toggle(model.t("Показывать время ответа", "Show response time"), isOn: $model.showTimings).tint(model.theme.tint)
                            NavigationLink(model.t("Самопроверка", "Self-test")) { SelfTestScreen() }
                        }
                        .listRowBackground(theme.surface)
                    }

                    Section(model.t("О словаре", "About the dictionary")) {
                        if let db = model.engine?.db {
                            LabeledContent(model.t("Слов", "Entries"), value: "\(db.entryCount())")
                            Text(db.meta("attribution") ?? "Wiktionary, CC BY-SA").font(.footnote).foregroundStyle(theme.secondaryInk)
                        } else {
                            Text(model.loadError ?? "—").font(.footnote)
                        }
                        // the dictionary's licence in full, the word sets', the models', and the libraries' texts
                        NavigationLink(model.t("Лицензии и источники", "Licences and sources")) { LicensesScreen() }
                        // Apple wants the privacy policy reachable inside the app too, not only from the App Store page
                        // (guideline 5.1.1). It opens in the browser.
                        Link(model.t("Политика конфиденциальности", "Privacy policy"), destination: Self.privacyPolicy).tint(theme.tint)
                            .id(Self.lastRow)
                    }
                    .listRowBackground(theme.surface)
                }
                // The page stands on the look's own ground, like every other page: on the system's grey the two looks
                // differed here only in the colour of one button.
                .themedList(theme)
                .navigationTitle(model.t("Настройки", "Settings"))
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(isPresented: $showLicenses) { LicensesScreen() }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(model.t("Готово", "Done")) { dismiss() } } }
                // On the list, not on a row of the sets: a row scrolled away or gone could not show it.
                .alert(model.t("Наборы слов", "Word sets"), isPresented: Binding(get: { setsNote != nil }, set: { if !$0 { setsNote = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(setsNote ?? "")
                }
                .confirmationDialog(
                    modelQuestion?.title(model) ?? "",
                    isPresented: Binding(get: { modelQuestion != nil }, set: { if !$0 { modelQuestion = nil } }),
                    titleVisibility: .visible,
                    presenting: modelQuestion
                ) { question in
                    question.actions(model)
                } message: { question in
                    Text(question.message(model))
                }
                .task { await model.refreshStatuses() }
                // The catalogs of word sets on the server, read when Settings opens; never in the background.
                .task { await catalog.refreshWhenIdle() }
                // A link to sets just opened (LookupScreen): the list goes to the word sets, and once the catalogs are
                // read, the link's sets that the phone lacks or has in an older revision come one after another, as
                // their buttons would bring them. Closing Settings stops it, as it stops a download.
                .task(id: catalog.arrival?.number) {
                    guard let arrival = catalog.arrival else { return }
                    let name = arrival.name
                    try? await Task.sleep(for: .milliseconds(600))
                    withAnimation { proxy.scrollTo(WordSetsSection.lastRow, anchor: .bottom) }
                    // The reading waits for a download under way, another link's or a button's; after it a button may
                    // have started one, which ends first: one set downloads at a time.
                    @MainActor func downloadsEnd() async {
                        while catalog.downloading != nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                    }
                    await catalog.read(for: name)
                    await downloadsEnd()
                    guard !Task.isCancelled, catalog.arrival == arrival else { return }
                    trainer.load(lang: model.lang)
                    let (offers, said) = WordSetsSection.arrived(name, catalog: catalog, trainer: trainer, app: model)
                    if let said { setsNote = WordSetsSection.adding(said, to: setsNote) }
                    // The link's first set near the top, its level's heading above it: the add row at the bottom showed
                    // the A1 sets and hid the ones that came (Astra's design review, 25 December 2026). Once more when
                    // they have come: a set the phone lacks stands after the phone's, and moves to its level's place.
                    func showLinkSets() {
                        guard let first = WordSetsSection.firstRow(of: name, catalog: catalog, trainer: trainer) else { return }
                        withAnimation { proxy.scrollTo(first, anchor: UnitPoint(x: 0.5, y: 0.15)) }
                    }
                    showLinkSets()
                    SetDownloadButton.download(offers, catalog: catalog, trainer: trainer, app: model, note: $setsNote)
                    await downloadsEnd()
                    guard !Task.isCancelled else { return }
                    if !offers.isEmpty { showLinkSets() }
                    // the next link that came, if any, follows
                    catalog.finishArrival(arrival)
                }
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
                    // `-autosettingsabout` scrolls to the end of the page, "About the dictionary".
                    if ProcessInfo.processInfo.arguments.contains("-autosettingsabout") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { proxy.scrollTo(Self.lastRow, anchor: .bottom) }
                    }
                }
            }
        }
        // On the whole of Settings, so that the page of licences opening inside does not count: a failure line is read
        // here, and once Settings is closed it is old news (the owner, 26 December 2026: "will it hang there for good?").
        .onDisappear { model.forgetModelNotes() }
    }
}

/// One model of the list. Every icon of the row has the colour of the theme, and the icons stand in slots of one width
/// at the right edge, so they line up from row to row. A model not downloaded has a Download icon; one downloading,
/// a Stop icon; one whose download stopped, Continue and Cancel, with a line that says how much of it is on the phone
/// (the owner, 19 December 2026: a Download and a Delete icon on such a row said nothing); one on the phone, Delete.
///
/// Continue is offered for what a download can go on from: the files of the commit the app loads and what a stopped
/// download of it kept. Files of another commit of the model, which an earlier build downloaded, are nothing to go on
/// from: until 26 December 2026 they gave a Continue that went on from zero, with the answer of the old download (the
/// review of that day). Such a row has Download, a line that says what is left on the phone, and Delete for it. After
/// a download that failed, Delete is there for whatever is left, however little
/// (`ModelProvider.offersToDeleteLeftovers`).
struct ModelRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let choice: ModelChoice
    /// The question of the list (`SettingsScreen`): the row asks it, the list shows it.
    @Binding var question: ModelQuestion?
    /// 32 points at the standard text size, larger with it, so that a large symbol is not cut by the row's edge
    /// (the design review of 19 December 2026). Never smaller, so the tap area stays 44. The word sets above use the
    /// same slot.
    @ScaledMetric(relativeTo: .body) private var scaledSlot: CGFloat = 32
    private var slot: CGFloat { max(scaledSlot, 32) }

    var body: some View {
        let status = model.statuses[choice]
        // What is on the phone of the model: its files, and the part of the weights the system kept of a download that
        // stopped. Deleting the model or cancelling its download frees it.
        let partial = model.haveBytes(choice)
        // What Continue goes on from. Less than `partial` when files of another commit of the model are on the phone.
        let resumable = model.resumableBytes[choice] ?? 0
        let unfinished = status == .needsDownload && choice.isMLX && resumable > 1_000_000
        // Only files that no download goes on from: they take room, and can be deleted.
        let leftover = status == .needsDownload && choice.isMLX && !unfinished && partial > 1_000_000
        // The trash for them. After a download that failed also for less than a megabyte, which has no line of its
        // own: the files may be why it fails. Not by the line that says why, which goes sooner.
        let deletable = status == .needsDownload && choice.isMLX && !unfinished
            && ModelProvider.offersToDeleteLeftovers(partial, afterFailure: model.failedDownloads.contains(choice))
        let name = choice.displayName
        HStack(spacing: 12) {
            Image(systemName: model.modelChoice == choice ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(model.modelChoice == choice ? theme.tint : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(choice == .none ? model.t("Без модели", "No model") : name)
                    if status == .ready { ModelTick() }
                }
                let text = unfinished ? unfinishedText(resumable) : detail(status)
                if !text.isEmpty { Text(text).font(.caption).foregroundStyle(theme.secondaryInk) }
                if leftover {
                    // What they are is not known: of another commit, cut short, or outside the model's list.
                    Text(model.t("Неиспользуемые файлы модели · \(sizeText(partial, model))", "Unused model files · \(sizeText(partial, model))"))
                        .font(.caption).foregroundStyle(theme.secondaryInk)
                }
                if unfinished, let gb = choice.downloadGB {
                    // Grey and still: the download does not run.
                    ProgressView(value: min(Double(resumable) / (gb * 1_000_000_000), 1)).tint(theme.secondaryInk)
                }
                // Red, like the caption of a word set in trouble: in the ink of the captions it read as the beginning
                // of the model's description under it (the owner, 26 December 2026).
                if let failed = model.modelNotes[choice] { Text(failed).font(.caption).foregroundStyle(Color.red) }
                if let note = choice.note { Text(model.lang == .ru ? note.ru : note.en).font(.caption).foregroundStyle(theme.secondaryInk) }
                // Grey while it waits for a network, as the bar of a download that stopped: it does not run.
                if case .downloading(let f)? = status { ProgressView(value: f).tint(model.network.online ? nil : theme.secondaryInk) }
            }
            Spacer(minLength: 8)
            switch status {
            case .downloading?:
                icon("xmark", model.t("Остановить загрузку \(name)", "Stop downloading \(name)")) { model.stopDownload(choice) }
            case .needsDownload? where unfinished:
                icon("arrow.clockwise", model.t("Продолжить загрузку \(name)", "Continue downloading \(name)")) { askToDownload(continuing: true) }
                    .disabled(model.deleting.contains(choice))
                // Not red: the question that follows has the red button.
                icon("xmark", model.t("Отменить загрузку \(name)", "Cancel the download of \(name)")) {
                    question = ModelQuestion(choice: choice, kind: .cancel, bytes: partial)
                }
                .disabled(model.deleting.contains(choice))
            case .needsDownload?:
                icon("icloud.and.arrow.down", model.t("Скачать модель \(name)", "Download model \(name)")) { askToDownload() }
                    .disabled(model.deleting.contains(choice))
                if deletable {
                    icon("trash", model.t("Удалить оставшиеся файлы \(name)", "Delete the files left of \(name)")) {
                        question = ModelQuestion(choice: choice, kind: .delete, bytes: partial)
                    }
                    .disabled(model.deleting.contains(choice))
                }
            default:
                if choice.isMLX && partial > 1_000_000 {
                    icon("trash", model.t("Удалить модель \(name)", "Delete model \(name)")) {
                        question = ModelQuestion(choice: choice, kind: .delete, bytes: partial)
                    }
                    // Also while an answer is written or waits for the model: the deletion stops it first.
                    .disabled(model.deleting.contains(choice))
                }
            }
        }
        .contentShape(Rectangle())
        // A tap on the model in use does not choose it again: that called off what was agreed for the downloads of the
        // other models. It loads the model when it is not loaded, and one that did not load is tried again.
        .onTapGesture {
            guard model.canChoose(choice) else { return }
            if model.modelChoice != choice || ![.ready, .notNeeded].contains(model.statuses[choice]) {
                model.modelChoice = choice
            } else {
                model.loadChosenIfNeeded()
            }
        }
        .accessibilityAddTraits(model.modelChoice == choice ? .isSelected : [])
    }

    private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: slot, height: slot).tapArea(6) }
            .buttonStyle(.borderless)
            .tint(theme.tint)
            .accessibilityLabel(label)
    }

    private func askToDownload(continuing: Bool = false) {
        if let asked = DownloadQuestion.ask(model, choice, continuing: continuing) {
            question = ModelQuestion(choice: choice, kind: .download(asked), bytes: 0)
        }
    }

    /// The line of a model whose download stopped: how much of it is on the phone to go on from.
    private func unfinishedText(_ partial: Int64) -> String {
        let size = choice.downloadGB.map { String(format: model.t("%.1f ГБ", "%.1f GB"), $0) } ?? ""
        return model.t("Скачано не до конца: \(sizeText(partial, model)) из \(size)", "Not downloaded in full: \(sizeText(partial, model)) of \(size)")
    }

    private func detail(_ status: ModelStatus?) -> String {
        let size = choice.downloadGB.map { String(format: model.t("%.1f ГБ", "%.1f GB"), $0) }
        switch status {
        case .ready?: return size ?? ""
        case .notNeeded?: return model.t("только поиск по словарям", "dictionary search only")
        case .needsDownload?: return size ?? ""
        // Without a network the system holds the download and goes on by itself when the network is back.
        case .downloading(let f)? where !model.network.online:
            return model.t("ждёт сети: \(Int(f * 100))%", "waiting for the network: \(Int(f * 100))%")
        case .downloading(let f)?: return model.t("скачивается: \(Int(f * 100))%", "downloading: \(Int(f * 100))%")
        case .unavailable(let why)?: return ModelReason.text(why, model.lang)
        case nil: return "…"
        }
    }
}

/// A question of a model row: delete the model, cancel its download that stopped, or what becomes of the other open
/// models when it is downloaded.
struct ModelQuestion {
    enum Kind {
        case delete
        case cancel
        case download(DownloadQuestion)
    }

    let choice: ModelChoice
    let kind: Kind
    /// The bytes of the model on the phone when the row asked: what deleting it frees.
    let bytes: Int64

    @MainActor func title(_ model: AppModel) -> String {
        let name = choice.displayName
        switch kind {
        case .delete: return model.t("Удалить модель \(name)?", "Delete model \(name)?")
        case .cancel: return model.t("Отменить загрузку \(name)?", "Cancel the download of \(name)?")
        case .download(let asked): return asked.title(model, choice)
        }
    }

    @MainActor @ViewBuilder func actions(_ model: AppModel) -> some View {
        switch kind {
        case .delete:
            Button(model.t("Удалить и освободить \(sizeText(bytes, model))", "Delete and free \(sizeText(bytes, model))"), role: .destructive) {
                model.deleteModel(choice)
            }
            Button(model.t("Отмена", "Cancel"), role: .cancel) {}
        case .cancel:
            Button(model.t("Отменить и освободить \(sizeText(bytes, model))", "Cancel and free \(sizeText(bytes, model))"), role: .destructive) {
                model.deleteModel(choice)
            }
            Button(model.t("Не отменять", "Keep it"), role: .cancel) {}
        case .download(let asked):
            asked.actions(model, choice)
        }
    }

    @MainActor func message(_ model: AppModel) -> String {
        switch kind {
        case .delete:
            return model.t("Модель можно будет скачать снова, для этого понадобится интернет.", "You can download the model again later; that needs the internet.")
        case .cancel:
            return model.t("Скачанное удалится. Загрузку можно будет начать снова, для этого понадобится интернет.",
                           "What was downloaded is deleted. You can start the download again later; that needs the internet.")
        case .download(let asked):
            return asked.message(model)
        }
    }
}

/// The Download button of an open model on the empty word screen. Settings has its own icons (`ModelRow`); both ask
/// the same question (`DownloadQuestion`).
struct ModelDownloadButton<Label: View>: View {
    @Environment(AppModel.self) private var model
    let choice: ModelChoice
    @ViewBuilder let label: Label
    @State private var question: DownloadQuestion?

    var body: some View {
        Button { question = DownloadQuestion.ask(model, choice) } label: { label }
            .confirmationDialog(
                question?.title(model, choice) ?? "",
                isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }),
                titleVisibility: .visible,
                presenting: question
            ) { asked in
                asked.actions(model, choice)
            } message: { asked in
                Text(asked.message(model))
            }
    }
}

/// What downloading an open model asks when other open models are on the phone: delete them or keep them (the owner,
/// 19 December 2026). When the phone has no room for all, it offers to delete them before the download; when even that
/// leaves too little room, it does not ask, and the download says how much space it needs.
struct DownloadQuestion {
    /// When the button was tapped: the other open models on the phone, and the bytes the download lacked then (0 when
    /// there is room for all).
    let others: [ModelChoice]
    let lacking: Int64

    /// Begins the download when there is nothing to ask; otherwise returns the question. What a stopped download kept
    /// counts as on the phone: the download goes on from it. `continuing` is the Continue icon of a model's row: it goes
    /// on with the answer given when the download began, while that answer still covers every other model and the phone
    /// has room for all (the owner, 19 December 2026: Continue asked again every time). The question comes back when
    /// another model came to the phone meanwhile, or the room ran short. A button that says Download always asks.
    @MainActor static func ask(_ model: AppModel, _ choice: ModelChoice, continuing: Bool = false) -> DownloadQuestion? {
        let others = model.replaceableModels(for: choice)
        let freeable = others.reduce(Int64(0)) { $0 + (model.storedBytes[$1] ?? 0) }
        let lacking = ModelProvider.spaceShortfall(for: choice, fetched: model.resumableBytes[choice] ?? 0)
        if others.isEmpty || lacking > freeable {
            model.download(choice)
            return nil
        }
        if continuing, lacking == 0, let answer = model.earlierAnswer(for: choice, others: others) {
            ModelLog.note("download \(choice.rawValue): goes on with the earlier answer, no question")
            model.download(choice, replacing: others.filter(answer.replacing.contains), keeping: others.filter(answer.keeping.contains))
            return nil
        }
        ModelLog.note("download \(choice.rawValue): the question, others \(others.map(\.rawValue)), lacking \(lacking)")
        return DownloadQuestion(others: others, lacking: lacking)
    }

    @MainActor func title(_ model: AppModel, _ choice: ModelChoice) -> String {
        model.t("Скачать модель \(choice.displayName)?", "Download model \(choice.displayName)?")
    }

    @MainActor @ViewBuilder func actions(_ model: AppModel, _ choice: ModelChoice) -> some View {
        let names = nameList(others, model)
        if lacking > 0 {
            Button(model.t("Удалить \(names) и скачать", "Delete \(names) and download"), role: .destructive) {
                model.download(choice, replacing: others, deleteFirst: true)
            }
        } else {
            Button(model.t("Скачать и удалить \(names)", "Download and delete \(names)"), role: .destructive) {
                model.download(choice, replacing: others)
            }
            Button(others.count == 1
                   ? model.t("Скачать и оставить обе", "Download and keep both")
                   : model.t("Скачать и оставить все", "Download and keep all")) {
                model.download(choice, keeping: others)
            }
        }
        Button(model.t("Отмена", "Cancel"), role: .cancel) { ModelLog.note("download \(choice.rawValue): the question was cancelled") }
    }

    @MainActor func message(_ model: AppModel) -> String {
        let names = nameList(others, model)
        let one = others.count == 1
        if lacking > 0 {
            return one
                ? model.t("Для обеих моделей на телефоне не хватит места, поэтому \(names) удалится до загрузки.",
                          "The phone has no room for both models, so \(names) is deleted before the download.")
                : model.t("Для всех этих моделей на телефоне не хватит места, поэтому \(names) удалятся до загрузки.",
                          "The phone has no room for all these models, so \(names) are deleted before the download.")
        }
        let size = sizeText(others.reduce(Int64(0)) { $0 + (model.storedBytes[$1] ?? 0) }, model)
        return one
            ? model.t("\(names) занимает \(size). Если выбрать удаление, она удалится после того, как новая модель скачается и заработает.",
                      "\(names) takes \(size). If you choose to delete it, it is deleted after the new model has downloaded and works.")
            : model.t("\(names) занимают \(size). Если выбрать удаление, они удалятся после того, как новая модель скачается и заработает.",
                      "\(names) take \(size). If you choose to delete them, they are deleted after the new model has downloaded and works.")
    }

    /// "A", "A и B", "A, B и C".
    @MainActor private func nameList(_ models: [ModelChoice], _ model: AppModel) -> String {
        let all = models.map(\.displayName)
        guard let last = all.last, all.count > 1 else { return all.first ?? "" }
        return all.dropLast().joined(separator: ", ") + model.t(" и ", " and ") + last
    }
}

/// "93 МБ", "3.6 ГБ". Under a megabyte "меньше 1 МБ", not "0 МБ": the question about what a failed download left
/// names such a size (the third review of 26 December 2026).
@MainActor
private func sizeText(_ bytes: Int64, _ model: AppModel) -> String {
    let megabytes = Double(bytes) / 1_000_000
    if megabytes < 1 { return model.t("меньше 1 МБ", "less than 1 MB") }
    if megabytes < 100 { return String(format: model.t("%.0f МБ", "%.0f MB"), megabytes) }
    return String(format: model.t("%.1f ГБ", "%.1f GB"), megabytes / 1000)
}
