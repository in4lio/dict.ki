import DictCore
import SwiftUI
import UniformTypeIdentifiers

/// The trainer's word sets in Settings, built like the list of models: a row for each set with its one action at the
/// right edge. A set the app ships with can be hidden and shown again; a set added from a file or downloaded can be
/// deleted, and the progress of its words stays. The sets of the catalogs of the server that the phone lacks, the public
/// one's and those behind the links opened on the phone, stand among them with a button that downloads them, and a set a
/// catalog has in a newer revision gets a button that updates it (the plan of the server, decided 25 December 2026: the
/// catalog is in Settings, in this section). The last row adds a set from a file. The owner wanted this here, not a
/// swipe on the trainer's page (19 December 2026).
struct WordSetsSection: View {
    @Environment(AppModel.self) private var app
    @Environment(TrainerModel.self) private var trainer
    @Environment(SetCatalog.self) private var catalog
    @Environment(\.theme) private var theme
    /// What became of a file of a set, or why a set was not deleted. Settings shows it: a row that is scrolled away or
    /// gone could not.
    @Binding var note: String?

    var body: some View {
        let sets = trainer.listedSets
        // Rows that would read the same, title and caption, show the set's id in the caption. Sets of one kind with
        // one title name it in the question and for VoiceOver, whatever their captions say.
        let alike = Self.repeated(sets) { [$0.title, WordSetRow.caption($0, app: app)] }
        let namesakes = Self.repeated(sets.filter { !$0.isBroken }) { [$0.title, String($0.builtIn)] }
        // One section for each level, as on the trainer's page, "Word sets · B2" and "Word sets · A1".
        let groups = LevelGroup.make(Self.items(sets, catalog.offers, trainer: trainer), level: \.level)
        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
            Section {
                ForEach(group.items) { item in
                    switch item {
                    case .listed(let set, let update):
                        WordSetRow(set: set, update: update, showsID: alike.contains(set.id),
                                   namesID: alike.contains(set.id) || namesakes.contains(set.id), note: $note)
                    case .offered(let offer):
                        CatalogSetRow(offer: offer, note: $note)
                    }
                }
            } header: {
                Text(Self.heading(group.level, first: index == 0, app: app))
            }
            .listRowBackground(theme.surface)
        }
        // A set from a file is of no level, so its row has a section of its own after the levels, with the footer of
        // all the sets (the owner, 25 December 2026: the row stood among the A1 sets, the last level). Without a set
        // the section is the word sets' only one, and takes their heading.
        Section {
            AddSetRow(note: $note).id(Self.lastRow)
        } header: {
            if groups.isEmpty { Text(Self.heading(nil, first: true, app: app)) }
        } footer: {
            // Shorter, and without "the progress of its words" (Astra's design review, 25 December 2026); in the ink of
            // the captions, as the other footers.
            Text(app.t("Встроенный набор можно скрыть, остальные — удалить. Прогресс сохраняется: добавьте или загрузите набор снова, и вы продолжите с того же места.",
                       "A built-in set can be hidden, any other deleted. Your progress stays: add or download the set again and you pick up where you left off.")
                 + (catalogNote.map { "\n\n" + $0 } ?? ""))
                .foregroundStyle(theme.secondaryInk)
        }
        .listRowBackground(theme.surface)
    }

    /// A row of the section: a set the phone has, with a catalog's newer revision of it when there is one, or a set of
    /// a catalog the phone lacks.
    enum Item: Identifiable {
        case listed(TrainerModel.ListedSet, update: SetCatalog.Offer?)
        case offered(SetCatalog.Offer)

        var id: String {
            switch self {
            case .listed(let set, _): return set.id
            case .offered(let offer): return "catalog:" + offer.id
            }
        }

        var level: String? {
            switch self {
            case .listed(let set, _): return set.level
            case .offered(let offer): return offer.entry.level
            }
        }
    }

    /// The sets of the phone in their order, then the sets of the catalogs the phone has in no revision, in the
    /// catalogs' order. Until the trainer has read the sets nothing of a catalog is offered: every set would look
    /// missing.
    static func items(_ sets: [TrainerModel.ListedSet], _ offers: [SetCatalog.Offer], trainer: TrainerModel) -> [Item] {
        guard trainer.setsRead else { return sets.map { .listed($0, update: nil) } }
        let catalog = Dictionary(offers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let items: [Item] = sets.map { set in
            // A hidden set is offered no update: the learner set it aside. Shown again, it gets the button.
            guard !set.isBroken, set.state != .hidden, let offer = catalog[set.id] else { return .listed(set, update: nil) }
            switch TrainerCatalog.state(of: offer.entry, phone: trainer.phoneRevision(of: set.id)) {
            case .newer, .needsNewerApp: return .listed(set, update: offer)
            case .absent, .current: return .listed(set, update: nil)
            }
        }
        let offered = offers.filter { offer in trainer.phoneRevision(of: offer.id) == nil && !sets.contains { $0.id == offer.id } }
        return items + offered.map { .offered($0) }
    }

    /// Why a catalog is missing, when its reading failed: the public one, then the links. Without a network every
    /// reading fails, and one line says so.
    private var catalogNote: String? {
        var lines: [String] = []
        if let failure = catalog.failures[.shared] {
            switch failure {
            case .network: lines.append(app.t("Каталог наборов не открылся: нет связи с сервером.", "The catalog of sets did not open: no connection to the server."))
            case .missing: lines.append(app.t("Каталога наборов нет на сервере.", "The server has no catalog of sets."))
            case .newerFormat: lines.append(app.t("Каталог наборов сделан для более новой версии приложения.", "The catalog of sets is made for a newer version of the app."))
            case .damaged, .gone: lines.append(app.t("Каталог наборов не прочитался.", "The catalog of sets could not be read."))
            }
        }
        let offline = catalog.failures[.shared] == .network
        for case (.link, let failure) in catalog.failures {
            let line: String
            switch failure {
            case .network where offline: continue
            case .network: line = app.t("Наборы по ссылке не открылись: нет связи с сервером.", "The sets of a link did not open: no connection to the server.")
            case .missing: line = app.t("Ссылки на наборы больше нет на сервере, приложение её забыло. Наборы, загруженные по ней, остались.",
                                        "A link to sets is no longer on the server, and the app has forgotten it. The sets downloaded from it stay.")
            case .newerFormat: line = app.t("Наборы по ссылке сделаны для более новой версии приложения.", "The sets of a link are made for a newer version of the app.")
            case .damaged, .gone: line = app.t("Наборы по ссылке не прочитались.", "The sets of a link could not be read.")
            }
            if !lines.contains(line) { lines.append(line) }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n\n")
    }

    /// The id of the row of the first set of a link, in the order of the list: the set's own row when the phone has it,
    /// the row that offers it otherwise.
    static func firstRow(of name: String, catalog: SetCatalog, trainer: TrainerModel) -> String? {
        let mine = Set(catalog.offers(of: name).map(\.id))
        let rows = LevelGroup.make(Self.items(trainer.listedSets, catalog.offers, trainer: trainer), level: \.level).flatMap(\.items)
        return rows.first { item in
            switch item {
            case .listed(let set, _): return mine.contains(set.id)
            case .offered(let offer): return mine.contains(offer.id)
            }
        }?.id
    }

    /// A link just opened (`SetCatalog.arrival`), once the catalogs are read: the sets of its catalog that the phone
    /// lacks or has in an older revision, to download one after another, or what to say when there is none.
    static func arrived(_ name: String, catalog: SetCatalog, trainer: TrainerModel, app: AppModel) -> (download: [SetCatalog.Offer], note: String?) {
        let failed = app.t("Наборы по ссылке не загрузились: ", "The sets of the link did not download: ")
        switch catalog.failures[.link(name)] {
        case .network?: return ([], failed + app.t("нет связи с сервером.", "no connection to the server."))
        case .missing?: return ([], app.t("По этой ссылке на сервере ничего нет.", "The server has nothing at this link."))
        case nil where catalog.forgotten.contains(name):
            return ([], app.t("По этой ссылке на сервере ничего нет.", "The server has nothing at this link."))
        case .newerFormat?: return ([], failed + app.t("они сделаны для более новой версии приложения.", "they are made for a newer version of the app."))
        case .damaged?, .gone?: return ([], failed + app.t("каталог ссылки не прочитался.", "the catalog of the link could not be read."))
        case nil: break
        }
        let mine = catalog.offers(of: name)
        let states = mine.map { TrainerCatalog.state(of: $0.entry, phone: trainer.phoneRevision(of: $0.id)) }
        let wanted = zip(mine, states).filter { $1 == .absent || $1 == .newer }.map(\.0)
        if !wanted.isEmpty { return (wanted, nil) }
        if states.contains(.needsNewerApp) {
            return ([], app.t("Наборы по этой ссылке требуют более новой версии приложения.", "The sets of this link need a newer version of the app."))
        }
        if mine.isEmpty { return ([], app.t("По этой ссылке наборов нет.", "There are no sets at this link.")) }
        return ([], app.t("Все наборы по этой ссылке уже есть на телефоне.", "The phone has every set of this link already."))
    }

    /// "Word sets · B2"; sets of no level after those of a level are "Other sets".
    private static func heading(_ level: String?, first: Bool, app: AppModel) -> String {
        if let level { return app.t("Наборы слов · \(level)", "Word sets · \(level)") }
        return first ? app.t("Наборы слов", "Word sets") : app.t("Другие наборы", "Other sets")
    }

    /// The id of the section's last row, to scroll to.
    static let lastRow = "addWordSet"

    /// The ids of the rows that share their key with another row.
    private static func repeated(_ rows: [TrainerModel.ListedSet], by key: (TrainerModel.ListedSet) -> [String]) -> Set<String> {
        Set(Dictionary(grouping: rows, by: key).values.filter { $0.count > 1 }.flatMap { $0.map(\.id) })
    }

    /// A message for the alert of Settings, after the one it shows if there is one: messages that come while it is open,
    /// from a link and from its downloads, would replace each other.
    static func adding(_ said: String, to shown: String?) -> String {
        guard let shown, !shown.isEmpty, shown != said else { return said }
        return shown + "\n\n" + said
    }

    /// Deletes a set, as `name` names it, and says why when it was not deleted.
    static func delete(_ set: TrainerModel.ListedSet, name: String, trainer: TrainerModel, app: AppModel) -> String? {
        do {
            try trainer.delete(set)
            return nil
        } catch is TrainerModel.SetChanged {
            return app.t("Пока был открыт вопрос, набор «\(name)» изменился. Он не удалён.",
                         "The set “\(name)” changed while the question was open, and was not deleted.")
        } catch {
            return app.t("Набор «\(name)» не удалился: ", "The set “\(name)” could not be deleted: ") + error.localizedDescription
        }
    }

    /// `-autosethide <set>`, `-autosetshow <set>` and `-autosetdeletenow <set>` change a set as its button would, where
    /// nothing can tap, once a launch; `-autosetdelete <set>` asks about deleting it, for a screenshot (`WordSetRow`).
    static func applyArguments(_ trainer: TrainerModel, app: AppModel, note: (String?) -> Void) {
        guard !argumentsApplied else { return }
        argumentsApplied = true
        func listed(_ flag: String) -> TrainerModel.ListedSet? {
            Automation.value(flag).flatMap { id in trainer.listedSets.first { $0.id == id } }
        }
        if let set = listed("-autosethide") { trainer.hide(set.id) }
        if let set = listed("-autosetshow") { trainer.show(set.id) }
        if let set = listed("-autosetdeletenow") { note(delete(set, name: set.title, trainer: trainer, app: app)) }
    }

    @MainActor private static var argumentsApplied = false
}

/// One set: its German title, a caption with what it is and how many words it has, and its action in a slot at the
/// right edge, so the actions line up from row to row as those of the models do. The action is an icon, as in the
/// model list, not a word: words broke at the largest text sizes ("Скрыт / ь") and squeezed the titles (the design
/// review of 19 December 2026).
struct WordSetRow: View {
    @Environment(AppModel.self) private var app
    @Environment(TrainerModel.self) private var trainer
    @Environment(SetCatalog.self) private var catalog
    @Environment(\.theme) private var theme
    let set: TrainerModel.ListedSet
    /// A catalog's newer revision of the set: the row gets a button that downloads it, or, when this version of the
    /// app cannot read its file, a word that the update waits for a newer one.
    let update: SetCatalog.Offer?
    /// Another row reads the same, so this one shows the set's id in its caption.
    let showsID: Bool
    /// Another set of the same kind has this title, so the question and VoiceOver name the set's id.
    let namesID: Bool
    /// Why the set was not deleted, for the alert of Settings.
    @Binding var note: String?
    /// The set as it was when the question about deleting it was asked; only its files are deleted.
    @State private var deleting: TrainerModel.ListedSet?
    /// 32 points at the standard text size, larger with it, so that a large symbol is not cut by the row's edge. It is
    /// never smaller, so the tap area stays 44.
    @ScaledMetric(relativeTo: .body) private var slot: CGFloat = 32

    private enum Action { case hide, show, delete }

    var body: some View {
        let hidden = set.state == .hidden
        HStack(spacing: 12) {
            // A hidden set is dimmed as a whole: the secondary ink of the caption is nearly black in Munich 72.
            VStack(alignment: .leading, spacing: 2) {
                Text(set.title)
                    .foregroundStyle(hidden ? theme.placeholder : Color.primary)
                Text(captionText)
                    .font(.caption)
                    .foregroundStyle(trouble ? Color.red : hidden ? theme.placeholder : theme.secondaryInk)
            }
            // VoiceOver reads the title and the caption together; the action stays a button of its own.
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if let update, update.entry.readable {
                SetDownloadButton(offer: update, icon: "arrow.down.circle",
                                  label: app.t("Обновить набор \(name(set))", "Update the set \(name(set))"), note: $note)
            }
            if let action { button(action) }
        }
        // after the list has scrolled to the sets (`-autosettingssets`): asked at once, the question pointed where the
        // button stood before
        .task {
            guard Automation.value("-autosetdelete") == set.id, action == .delete else { return }
            try? await Task.sleep(for: .seconds(1.5))
            deleting = set
        }
    }

    /// The question about deleting the set, on its trash button, so that it points at this row: on the row it pointed at
    /// the sets of another level. The question is short; the set, its level and its words are in the message (Astra's
    /// design review, 25 December 2026: the question took five lines).
    private func deleteDialog<Content: View>(_ content: Content) -> some View {
        content.confirmationDialog(
            question(deleting ?? set),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { listed in
            Button(listed.isBroken ? app.t("Удалить файл", "Delete the file") : app.t("Удалить набор", "Delete the set"),
                   role: .destructive) { delete(listed) }
            Button(app.t("Отмена", "Cancel"), role: .cancel) {}
        } message: { listed in
            Text(message(listed))
        }
    }

    /// The caption, with the set's id when another row reads the same, and a word when the catalog has a newer revision.
    private var captionText: String {
        var text = showsID ? Self.caption(set, app: app) + " · " + set.id : Self.caption(set, app: app)
        if let update {
            text += update.entry.readable ? app.t(" · есть обновление", " · update available")
                : app.t(" · обновление требует новой версии приложения", " · the update needs a newer version of the app")
        }
        return text
    }

    /// The set's title, with its id when another set has that title, so that the question and VoiceOver tell them apart.
    private func name(_ listed: TrainerModel.ListedSet) -> String { namesID ? "\(listed.title) · \(listed.id)" : listed.title }

    private func question(_ listed: TrainerModel.ListedSet) -> String {
        listed.isBroken ? app.t("Удалить файл с телефона?", "Delete the file from the phone?")
            : app.t("Удалить набор с телефона?", "Delete the set from the phone?")
    }

    /// The set, as its row names it, with its level and its words: two sets may have one title, a built-in one and
    /// one of the learner's, and the words tell them apart. Then what becomes of it.
    private func message(_ listed: TrainerModel.ListedSet) -> String {
        if listed.isBroken {
            return "«\(listed.title)». " + app.t("Файл не открылся, тренажёр его не показывает.", "The file did not open, and the trainer does not show it.")
        }
        let what = ([app.lang == .en ? "“\(name(listed))”" : "«\(name(listed))»"] + [listed.level].compactMap { $0 }
                    + [WordCount.text(listed.words, lang: app.lang)]).joined(separator: " · ")
        return what + "\n\n" + (listed.fromCatalog
            ? app.t("Прогресс сохранится. Чтобы вернуть набор, загрузите его снова.", "Your progress is kept. To bring the set back, download it again.")
            : app.t("Прогресс сохранится. Чтобы вернуть набор, снова добавьте его файл.", "Your progress is kept. To bring the set back, add its file again."))
    }

    private func delete(_ listed: TrainerModel.ListedSet) {
        // The question may have been asked before its download was queued: the download would bring the set back.
        guard !catalog.queued.contains(listed.id) else {
            note = app.t("Набор «\(name(listed))» сейчас загружается и не удалён. Удалить его можно, когда загрузка закончится.",
                         "The set “\(name(listed))” is downloading and was not deleted. It can be deleted once the download has ended.")
            return
        }
        note = WordSetsSection.delete(listed, name: name(listed), trainer: trainer, app: app)
    }

    /// A hidden set can be shown again; a set the app ships with can be hidden; any other set, or a file of the phone
    /// that did not open, can be deleted. A file of the app's own that did not open has no action.
    private var action: Action? {
        if set.state == .hidden { return .show }
        if set.builtIn { return set.isBroken ? nil : .hide }
        return .delete
    }

    private var trouble: Bool {
        switch set.state {
        case .clashing, .unreadable: return true
        case .shown, .hidden: return false
        }
    }

    /// What the set is and how many words it has, or why the trainer does not show it.
    static func caption(_ set: TrainerModel.ListedSet, app: AppModel) -> String {
        let words = WordCount.text(set.words, lang: app.lang)
        switch set.state {
        case .shown where set.builtIn:
            return set.updated ? app.t("встроенный, обновлён · \(words)", "built-in, updated · \(words)") : app.t("встроенный · \(words)", "built-in · \(words)")
        case .shown where set.fromLink:
            return app.t("по ссылке · \(words)", "from a link · \(words)")
        case .shown:
            return set.fromCatalog ? app.t("из каталога · \(words)", "from the catalog · \(words)") : app.t("из файла · \(words)", "from a file · \(words)")
        case .hidden:
            return app.t("скрыт · \(words)", "hidden · \(words)")
        case .clashing(let other):
            return app.t("не показан: те же слова, что в «\(other)»", "not shown: the same words as “\(other)”")
        case .unreadable(.newerFormat?):
            return app.t("сделан для более новой версии приложения", "made for a newer version of the app")
        case .unreadable(.tooLarge?):
            return app.t("файл слишком большой", "the file is too large")
        case .unreadable(.unreadable?):
            return app.t("это не файл набора слов", "not a file of a word set")
        case .unreadable(.damaged?):
            return app.t("файл повреждён", "the file is damaged")
        case .unreadable(nil):
            return set.builtIn ? app.t("не открылся", "did not open") : app.t("файл не открылся", "the file did not open")
        }
    }

    @ViewBuilder private func button(_ action: Action) -> some View {
        let (icon, label): (String, String) = switch action {
        case .hide: ("eye.slash", app.t("Скрыть набор \(name(set))", "Hide the set \(name(set))"))
        case .show: ("eye", app.t("Показать набор \(name(set))", "Show the set \(name(set))"))
        case .delete: ("trash", app.t("Удалить \(name(set))", "Delete \(name(set))"))
        }
        // Not red: the question that follows has the red button, as with the models.
        let button = Button {
            switch action {
            case .hide: trainer.hide(set.id)
            case .show: trainer.show(set.id)
            case .delete: deleting = set
            }
        } label: {
            // 44 points to tap, as the system asks, while the slot stays 32 wide at the standard size.
            Image(systemName: icon).frame(width: max(slot, 32), height: max(slot, 32)).tapArea(6)
        }
        .buttonStyle(.borderless)
        .tint(theme.tint)
        .accessibilityLabel(label)
        // While its update comes, or waits for its turn, the set stays as it is: hidden or deleted now, it would come
        // back with the update.
        .disabled(catalog.queued.contains(set.id))
        if action == .delete { deleteDialog(button) } else { button }
    }
}

/// A set of a catalog of the server that the phone lacks: its title, what it is, and a button that downloads it. A set
/// of a newer format than this version of the app reads is listed without the button.
private struct CatalogSetRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    let offer: SetCatalog.Offer
    @Binding var note: String?

    var body: some View {
        let entry = offer.entry
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.de)
                Text(caption).font(.caption).foregroundStyle(theme.secondaryInk)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if entry.readable {
                SetDownloadButton(offer: offer, icon: "icloud.and.arrow.down",
                                  label: app.t("Загрузить набор \(entry.de)", "Download the set \(entry.de)"), note: $note)
            }
        }
    }

    private var caption: String {
        let entry = offer.entry
        guard entry.readable else { return app.t("нужна более новая версия приложения", "needs a newer version of the app") }
        let words = WordCount.text(entry.units, lang: app.lang)
        let size = entry.size < 1_000_000 ? app.t("\(max(entry.size / 1000, 1)) КБ", "\(max(entry.size / 1000, 1)) KB")
            : String(format: app.t("%.1f МБ", "%.1f MB"), Double(entry.size) / 1_000_000)
        // "not downloaded": a set deleted from the phone read as before but for the size (Astra's design review,
        // 25 December 2026)
        return offer.fromLink ? app.t("по ссылке · не загружен · \(words) · \(size)", "from a link · not downloaded · \(words) · \(size)")
            : app.t("в каталоге · не загружен · \(words) · \(size)", "in the catalog · not downloaded · \(words) · \(size)")
    }
}

/// The button that downloads a set of a catalog, or its newer revision, in the slot at the right edge; a spinner in
/// its place while the file comes. The set is checked against its catalog and taken as a file opened on the phone is.
/// Nothing is said when it is added or updated, as the row shows it; anything else Settings says in its alert.
struct SetDownloadButton: View {
    @Environment(AppModel.self) private var app
    @Environment(TrainerModel.self) private var trainer
    @Environment(SetCatalog.self) private var catalog
    @Environment(\.theme) private var theme
    let offer: SetCatalog.Offer
    let icon: String
    let label: String
    @Binding var note: String?
    @ScaledMetric(relativeTo: .body) private var slot: CGFloat = 32

    var body: some View {
        let size = max(slot, 32)
        Group {
            if catalog.downloading == offer.id {
                ProgressView().frame(width: size, height: size)
                    .accessibilityLabel(app.t("Набор \(offer.entry.de) загружается", "The set \(offer.entry.de) is downloading"))
            } else {
                Button { start() } label: {
                    Image(systemName: icon).frame(width: size, height: size).tapArea(6)
                }
                .buttonStyle(.borderless)
                .tint(theme.tint)
                .accessibilityLabel(label)
                // one set at a time, and none while the catalog is read
                .disabled(!catalog.canDownload)
            }
        }
        // `-autosetdownload <set>` taps it once a launch, where nothing can tap.
        .onAppear {
            if Automation.value("-autosetdownload") == offer.id, !Self.tapped {
                Self.tapped = true
                start()
            }
        }
    }

    @MainActor private static var tapped = false

    /// Downloads the set; once it has come and been checked, takes it and says what Settings says. Closing Settings
    /// cancels the download, and then nothing is taken or said.
    private func start() {
        Self.download([offer], catalog: catalog, trainer: trainer, app: app, note: $note)
    }

    /// Downloads sets one after another, as their buttons would one by one, takes each as it comes, and puts what is to
    /// be said about them, if anything, into `note` after the last.
    static func download(_ offers: [SetCatalog.Offer], catalog: SetCatalog, trainer: TrainerModel, app: AppModel,
                         note: Binding<String?>) {
        catalog.download(offers) { offer, result in
            take(result, of: offer, trainer: trainer, app: app)
        } done: { said in
            if !said.isEmpty { note.wrappedValue = WordSetsSection.adding(said.joined(separator: "\n\n"), to: note.wrappedValue) }
        }
    }

    /// Takes a downloaded set. -> what Settings says, or nil when the row says it.
    static func take(_ result: Result<(Data, TrainerSetFile), Error>, of offer: SetCatalog.Offer, trainer: TrainerModel,
                     app: AppModel) -> String? {
        let entry = offer.entry
        let failed = app.t("Набор «\(entry.de)» не загрузился: ", "The set “\(entry.de)” did not download: ")
        do {
            let (bytes, file) = try result.get()
            let outcome = trainer.addDownloaded(bytes, file, fromLink: offer.fromLink)
            switch outcome {
            case .added, .updated: return nil
            default: return outcome.message(app)
            }
        } catch TrainerSetError.newerFormat {
            return failed + app.t("он сделан для более новой версии приложения.", "it is made for a newer version of the app.")
        } catch is TrainerSetError {
            return failed + app.t("файл набора повреждён.", "the file of the set is damaged.")
        } catch is TrainerCatalogError {
            return failed + app.t("пришёл не тот файл, что в каталоге.", "the file that came is not the one in the catalog.")
        } catch SetCatalog.Failure.gone {
            return failed + app.t("его больше нет в каталоге.", "it is no longer in the catalog.")
        } catch SetCatalog.Failure.missing {
            return failed + app.t("его файла нет на сервере.", "its file is not on the server.")
        } catch SetCatalog.Failure.damaged {
            return failed + app.t("пришёл не тот файл, что в каталоге.", "the file that came is not the one in the catalog.")
        } catch {
            return failed + app.t("нет связи с сервером.", "no connection to the server.")
        }
    }
}

/// The last row: adds a set from a file, as opening the file from Files or by AirDrop does, and says what became of it.
private struct AddSetRow: View {
    @Environment(AppModel.self) private var app
    @Environment(TrainerModel.self) private var trainer
    @State private var choosing = false
    /// What became of the file, for the alert of Settings.
    @Binding var note: String?

    var body: some View {
        Button { choosing = true } label: {
            Label(app.t("Добавить набор из файла", "Add a set from a file"), systemImage: "plus")
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.wortschatz]) { result in
            switch result {
            case .success(let url): note = trainer.importSet(from: url).message(app)
            case .failure(let error): note = app.t("Файл не открылся: ", "The file did not open: ") + error.localizedDescription
            }
        }
        // `-autosetsadd` opens the choice of a file, for a screenshot.
        .onAppear { if ProcessInfo.processInfo.arguments.contains("-autosetsadd") { choosing = true } }
    }
}

extension UTType {
    /// A file of a word set, "<set id>.wortschatz", declared in DictKI-Info.plist.
    static let wortschatz = UTType(exportedAs: "com.mobiusprompt.dictki.wortschatz")
}

extension TrainerModel.ImportOutcome {
    /// What became of a file of a set, for the alert that follows.
    @MainActor func message(_ app: AppModel) -> String {
        func words(_ file: TrainerSetFile) -> String { WordCount.text(file.units.count, lang: app.lang) }
        switch self {
        case .added(let file):
            return app.t("Добавлен набор «\(file.node.de)»: \(words(file)).", "Added the set “\(file.node.de)”: \(words(file)).")
        case .updated(let file):
            return app.t("Набор «\(file.node.de)» обновлён: \(words(file)). Прогресс сохранён.",
                         "Updated the set “\(file.node.de)”: \(words(file)). The progress is kept.")
        case .restored(let file):
            return app.t("Набор «\(file.node.de)» снова на месте.", "The set “\(file.node.de)” is back.")
        case .present(let file):
            return app.t("Набор «\(file.node.de)» уже есть, в этой же версии.", "The set “\(file.node.de)” is here already, in this version.")
        case .older(let file):
            return app.t("В приложении уже более новая версия набора «\(file.node.de)».",
                         "The app has a newer version of the set “\(file.node.de)” already.")
        case .clash(let file, let other):
            return app.t("Набор «\(file.node.de)» не добавлен: в нём те же слова, что в наборе «\(other.node.de)».",
                         "The set “\(file.node.de)” was not added: it holds the same words as the set “\(other.node.de)”.")
        case .refused(.newerFormat):
            return app.t("Этот набор сделан для более новой версии приложения. Обновите приложение и откройте файл снова.",
                         "This set is made for a newer version of the app. Update the app and open the file again.")
        case .refused(.tooLarge):
            return app.t("Файл слишком большой для набора слов.", "The file is too large for a word set.")
        case .refused(.unreadable):
            return app.t("Это не файл набора слов.", "This is not a file of a word set.")
        case .refused(.damaged(let what)):
            return app.t("Файл набора слов повреждён: ", "The file of the word set is damaged: ") + what
        case .notSaved(let why):
            return app.t("Набор не сохранился: ", "The set could not be saved: ") + why
        }
    }
}
