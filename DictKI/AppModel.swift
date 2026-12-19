import DictCore
import Foundation
import FoundationModels
import Observation
import SwiftUI
import UIKit

/// One thing shown on the word screen. Dictionary content and model content are different kinds on purpose (R12).
struct Block: Identifiable {
    enum Kind {
        case card(Entry, note: String?, homonyms: [Entry])
        case chooser([Candidate], typed: String)
        case dictionary(title: String, rows: [DictRow])
        /// The words of a typed sentence with their meanings, one card under the translation.
        case words([DictRow])
        case model(title: String?, text: String, streaming: Bool, unverified: Bool)
        case user(String)
        case notice(String)
    }
    let id = UUID()
    var kind: Kind
    var timing: String?
}

struct DictRow: Identifiable, Hashable {
    let id = UUID()
    var label: String?
    var value: String
    var translation: String?
    /// The translation (or the whole row) was prepared by a large language model when the dictionary was built.
    var ai = false
    /// The value is German text, and the row gets a speaker button that reads it aloud.
    var speak = false
    /// The model on the phone is writing the translation right now.
    var pending = false
    /// The translation was written by the model on the phone, not taken from the dictionary.
    var live = false
    /// The dictionary's gender code of the word in `label`, for a row of the card "Words": Sapporo 72 writes the
    /// article of a noun in the ink of its gender.
    var gender: String?
}

/// A word the learner keeps. The entry's number can change when the dictionary is rebuilt, so the word itself is
/// stored beside it.
struct Favorite: Codable, Identifiable, Hashable {
    var id: Int64
    var lemma: String
    var pos: String
    var headword: String
}

/// A short line that confirms an action and goes away by itself.
struct Toast: Equatable {
    let id = UUID()
    let text: String
    /// The line offers to take the action back: the feed was cleared, and a tap brings it back.
    var undo = false
}

/// A model task that stopped for a reason the app words itself.
struct ModelTaskError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
@Observable
final class AppModel {
    // Settings (persisted)
    var lang: ExplainLang { didSet { UserDefaults.standard.set(lang.rawValue, forKey: "lang") } }
    var modelChoice: ModelChoice { didSet { UserDefaults.standard.set(modelChoice.rawValue, forKey: "model"); modelChanged() } }
    var showTimings: Bool { didSet { UserDefaults.standard.set(showTimings, forKey: "timings") } }
    /// The look of the app. Munich 72 is the default since 15 December 2026, when the owner chose to try it.
    var style: AppStyle { didSet { UserDefaults.standard.set(style.rawValue, forKey: "style") } }
    var theme: Theme { Theme(style: style) }
    /// How a word is found. Settings offered a choice until 15 December 2026; since then the search alone finds the
    /// word, and nothing is stored. The launch argument `-automode` sets another mode for one run, for measurements.
    var lookupMode = LookupMode.standard

    // State
    var engine: DictEngine?
    var loadError: String?
    var statuses: [ModelChoice: ModelStatus] = [:]
    /// Bytes the downloaded files of each open model take on this device.
    var storedBytes: [ModelChoice: Int64] = [:]
    var input = ""
    var question = ""
    /// The feed. It keeps what was found before: a new lookup adds its blocks at the end (the owner's decision of
    /// 15 December 2026), and only the clear button empties it.
    var blocks: [Block] = []
    /// Where the newest lookup starts in the feed; the blocks before it are older.
    private(set) var groupStart = 0
    /// Changes with every new lookup, so the screen brings its first block to the top.
    private(set) var groupSerial = 0
    /// Goes up each time the feed is cleared. The word screen builds a new scroll view for each value, so an emptied
    /// feed stands at its top whatever the old one was scrolled to: nothing of the old place is carried over.
    private(set) var feedEpoch = 0
    /// Words the learner keeps, the newest first. Saved on the phone.
    private(set) var favorites: [Favorite] = [] {
        didSet { if let data = try? JSONEncoder().encode(favorites) { UserDefaults.standard.set(data, forKey: "favorites") } }
    }
    var toast: Toast?
    /// Automation only: `-autocleartap` raises it, and the word screen then does what a tap on its clear button does.
    var clearTaps = 0
    /// Automation only: `-autoundo` raises it, and the word screen does what a tap on "Undo" does.
    var undoTaps = 0
    /// The dictionary search is running, and no model is asked: the feed then says "searching", not "the model is
    /// thinking". On a phone the search takes milliseconds and the line is not seen; in a debug build it is.
    private(set) var searching = false
    /// Automation only: `-autotype` raises it after the search, and the word screen puts the keyboard down.
    var dropFocus = 0
    var busy = false
    var currentEntry: Entry?
    private var chatContext: ChatContext?
    var canAsk: Bool { chatContext != nil }
    /// Simulator only (-autodemo): canned text instead of a model, to check how model content looks. Never a real answer.
    var demoText: String?
    /// Simulator only (-autodemomodel): the name of the model that really wrote the canned text. The line at the
    /// bottom of the screen then names that model, so that a staged screenshot does not credit the text to another.
    var demoModelName: String?
    private var chatSession: LanguageModelSession?
    private var streamTask: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        // English is the default since 15 December 2026 (the owner's decision); a language chosen in Settings is kept.
        lang = ExplainLang(rawValue: d.string(forKey: "lang") ?? "") ?? .en
        modelChoice = ModelChoice(rawValue: d.string(forKey: "model") ?? "") ?? .gemma4_e2b
        // Timing lines are a debugging aid and are off until asked for. They were on by default until 16 December
        // 2026; the style review found them at a contrast of 1.7:1 under every block.
        showTimings = d.object(forKey: "timings") as? Bool ?? false
        style = AppStyle(rawValue: d.string(forKey: "style") ?? "") ?? .munich
        favorites = d.data(forKey: "favorites").flatMap { try? JSONDecoder().decode([Favorite].self, from: $0) } ?? []
        if let url = Bundle.main.url(forResource: "dict", withExtension: "sqlite") {
            do { engine = DictEngine(db: try DictionaryDB(path: url.path)) } catch { loadError = "\(error)" }
            // The list used to correct typos in short words takes a moment to load; do it now, off the main thread,
            // so the first mistyped word does not wait for it.
            if let db = engine?.db { Task.detached(priority: .utility) { _ = db.frequentNorms() } }
        } else {
            loadError = "В приложении нет файла словаря dict.sqlite"
        }
    }

    func t(_ ru: String, _ en: String) -> String { lang == .ru ? ru : en }

    // MARK: Models

    var activeModel: (any LanguageModel)? {
        guard statuses[modelChoice] == .ready else { return nil }
        return ModelProvider.shared.languageModel(for: modelChoice)
    }

    /// Downloads started with the Download button. `download` keeps their status itself, as the download reports
    /// progress, so a status read in between must not replace it with a snapshot that nobody updates afterwards.
    private var downloads: Set<ModelChoice> = []
    /// Why an open model did not load in this run. Its row says so, and the model is not used: an answer or a prewarm
    /// would load it without the memory check, and iOS ends an app that takes more memory than it may. Choosing the
    /// model again tries again; deleting or downloading it clears the note.
    private var loadFailures: [ModelChoice: String] = [:]
    /// What the first load of a model that has just downloaded settles. When it loads, the open models the learner
    /// agreed to delete for it go. When it does not, they stay, and the model chosen before the download comes back.
    /// Choosing another model, deleting this one or downloading it again drops the entry: the agreement was for this
    /// download only.
    private struct AfterDownload {
        let delete: [ModelChoice]
        let previous: ModelChoice
    }
    private var afterDownload: [ModelChoice: AfterDownload] = [:]
    /// Counts the loads `warmUp` starts. Only the newest one settles anything: an older one was cancelled when the
    /// models were unloaded, or belongs to a model that is no longer chosen.
    private var loadSerial = 0
    /// When this run of the app started: temporary files older than that are left over from earlier runs.
    private let launched = Date()

    /// The models Settings lists, best first. The lightest open model answers worse than Apple's own (39 against 50
    /// points of 84), so it is offered only on a phone that cannot run Apple Intelligence: there it may be the only
    /// model that fits into memory. It also stays listed while it is the chosen model or its files are on the phone,
    /// so that nothing the learner has disappears.
    /// All the memory iOS gives the app on this phone, read once: it does not change while the app runs.
    let memoryLimit = ModelProvider.memoryLimitBytes

    var listedModels: [ModelChoice] {
        ModelChoice.byQuality.filter { choice in
            // A chosen or downloaded model stays, so that it can be switched away from or deleted.
            if modelChoice == choice || (storedBytes[choice] ?? 0) > 1_000_000 { return true }
            // Only a model that surely cannot fit is left out; one that may fit can be tried.
            if choice.surelyTooBig(forLimit: memoryLimit) { return false }
            return choice != .qwen35_2b || !ModelProvider.appleIntelligenceSupported
        }
    }

    func refreshStatuses() async {
        for choice in ModelChoice.allCases {
            let status = await ModelProvider.shared.status(of: choice)
            guard !downloads.contains(choice) else { continue }
            // The library takes a model whose files are on the phone for ready, also when it did not load.
            if status == .ready, let why = loadFailures[choice] { statuses[choice] = .unavailable(why) } else { statuses[choice] = status }
        }
        await refreshStorage()
    }

    /// Whether a tap on a model's row chooses it: it is ready or needs nothing, or it did not load and may be tried
    /// again.
    func canChoose(_ choice: ModelChoice) -> Bool {
        statuses[choice] == .ready || statuses[choice] == .notNeeded || loadFailures[choice] != nil
    }

    /// An error of the models, in the language of the app.
    nonisolated static func describe(_ error: Error, lang: ExplainLang) -> String {
        if let e = error as? ModelProvider.NotEnoughMemory { return e.message(lang) }
        if let e = error as? ModelProvider.NotEnoughSpace { return e.message(lang) }
        return error.localizedDescription
    }

    /// Stops the answer being written, if there is one, and waits until it has ended. An answer holds its model in
    /// memory, so it ends before the models are unloaded and the memory left is checked for another one.
    private func stopAnswer() async {
        guard let task = streamTask else { return }
        task.cancel()
        await task.value
    }

    private func refreshStorage() async {
        storedBytes = await Task.detached(priority: .utility) {
            var sizes: [ModelChoice: Int64] = [:]
            for choice in ModelChoice.allCases where choice.isMLX { sizes[choice] = ModelProvider.shared.storedBytes(of: choice) }
            return sizes
        }.value
    }

    /// Deletes the downloaded files of an open model. The choice in Settings stays; the model then shows as not
    /// downloaded, and the word screen works without a model until it is downloaded again or another one is chosen.
    func deleteModel(_ choice: ModelChoice) {
        Task { await deleteNow(choice) }
    }

    /// What `deleteModel` does, awaited. False when it failed; the model's row then says why.
    @discardableResult
    private func deleteNow(_ choice: ModelChoice) async -> Bool {
        if choice == modelChoice {
            streamTask?.cancel()
            chatSession = nil
        }
        loadFailures[choice] = nil
        afterDownload[choice] = nil
        do {
            try await ModelProvider.shared.delete(choice)
            await refreshStatuses()
            return true
        } catch {
            await refreshStatuses()
            statuses[choice] = .unavailable(t("Не удалось удалить: ", "Could not delete: ") + error.localizedDescription)
            return false
        }
    }

    /// The other open models whose files are on the phone, best first: downloading `choice` offers to delete them
    /// (the owner, 19 December 2026). Leftovers of a failed download count too. A model that is downloading does not.
    func replaceableModels(for choice: ModelChoice) -> [ModelChoice] {
        ModelChoice.byQuality.filter { other in
            guard other != choice, other.isMLX, (storedBytes[other] ?? 0) > 1_000_000 else { return false }
            if case .downloading? = statuses[other] { return false }
            return true
        }
    }

    func start() async {
        removeLeftoverDownloads()
        await refreshStatuses()
        // First launch: prefer a model that is already usable over the default that still needs a download, and do not
        // start with a default that surely cannot run on this phone.
        if statuses[modelChoice] != .ready, !UserDefaults.standard.bool(forKey: "modelPicked") {
            let fallback: ModelChoice? = modelChoice.surelyTooBig(forLimit: memoryLimit)
                ? (ModelProvider.appleIntelligenceSupported ? .apple : ModelChoice.none) : nil
            if let ready = [ModelChoice.gemma4_e2b, .gemma4_e4b, .qwen3_4b, .qwen35_2b, .apple].first(where: { statuses[$0] == .ready }) ?? fallback {
                modelChoice = ready
                UserDefaults.standard.set(false, forKey: "modelPicked")
            }
        }
        warmUp()
    }

    private func modelChanged() {
        UserDefaults.standard.set(true, forKey: "modelPicked")
        chatSession = nil
        // The chosen model is tried again even if it did not load before. What was agreed for the first load of
        // another model lapses: the models the learner agreed to delete for it stay.
        loadFailures[modelChoice] = nil
        afterDownload = afterDownload.filter { $0.key == modelChoice }
        loadSerial += 1
        Task {
            await stopAnswer()
            await ModelProvider.shared.unloadAll()
            await refreshStatuses()
            warmUp()
        }
    }

    private func warmUp() {
        guard let engine, let model = activeModel else { return }
        let choice = modelChoice
        let lang = lang
        loadSerial += 1
        let serial = loadSerial
        Task.detached {
            if choice.isMLX {
                var failure: String?
                do { try await ModelProvider.shared.prepare(choice) } catch { failure = AppModel.describe(error, lang: lang) }
                await self.loaded(choice, serial: serial, failure: failure)
                // A model that did not load is not loaded anyway: the prewarm would load it without the memory check.
                if failure != nil { return }
            }
            engine.prewarm(model: model)
        }
    }

    /// The end of a load that `warmUp` started. A failure stays on the model's row, and the model is not used until
    /// it is chosen again. The first load after a download settles what was agreed for it (`AfterDownload`).
    private func loaded(_ choice: ModelChoice, serial: Int, failure: String?) async {
        guard serial == loadSerial, choice == modelChoice else { return }
        if let failure {
            loadFailures[choice] = failure
            if !downloads.contains(choice) { statuses[choice] = .unavailable(failure) }
        } else if loadFailures.removeValue(forKey: choice) != nil {
            await refreshStatuses()
        }
        guard let agreed = afterDownload.removeValue(forKey: choice) else { return }
        if failure == nil {
            for other in agreed.delete where other != modelChoice && !downloads.contains(other) && (storedBytes[other] ?? 0) > 1_000_000 {
                await deleteNow(other)
            }
        } else if agreed.previous != choice, statuses[agreed.previous] == .ready || statuses[agreed.previous] == .notNeeded {
            modelChoice = agreed.previous
        }
    }

    /// Downloads cut short in earlier runs leave files of up to several gigabytes in the temporary folder
    /// (`ModelProvider.removeLeftoverDownloads`). This run's downloads are newer and stay.
    private func removeLeftoverDownloads() {
        let launched = launched
        Task.detached(priority: .utility) {
            ModelProvider.removeLeftoverDownloads(in: FileManager.default.temporaryDirectory, olderThan: launched)
        }
    }

    /// Deletes the models the learner agreed to delete before a download (`ModelProvider.download`'s `makingRoom`). A
    /// deletion that fails stops the download; the deleted model's row says why.
    private func roomMaker(deleting old: [ModelChoice]) -> @Sendable () async throws -> Void {
        { @MainActor in
            for other in old where !self.downloads.contains(other) {
                guard await self.deleteNow(other) else {
                    throw ModelTaskError(self.t("не удалось удалить \(other.displayName).", "could not delete \(other.displayName)."))
                }
            }
        }
    }

    /// Downloads an open model and then chooses it. `old` are the open models the learner agreed to delete for it:
    /// they go once the new model has loaded (`AfterDownload`), or before the download when the phone has no room for
    /// both (`deleteFirst`), and then only after the memory check has passed.
    func download(_ choice: ModelChoice, replacing old: [ModelChoice] = [], deleteFirst: Bool = false) {
        guard !downloads.contains(choice) else { return }
        downloads.insert(choice)
        statuses[choice] = .downloading(0)
        loadFailures[choice] = nil
        afterDownload[choice] = nil
        let previous = modelChoice
        // The download stops if the screen locks or the app goes to the background.
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            defer { UIApplication.shared.isIdleTimerDisabled = !downloads.isEmpty }
            // The download unloads the models, and an answer being written would keep its model in memory.
            await stopAnswer()
            do {
                try await ModelProvider.shared.download(choice, makingRoom: deleteFirst ? roomMaker(deleting: old) : nil) { fraction in
                    Task { @MainActor in
                        // A late report must not write "downloading" over the final status. The library reports ten
                        // times a second; the row shows whole percent, so the list is redrawn only when they change.
                        guard self.downloads.contains(choice) else { return }
                        if case .downloading(let shown)? = self.statuses[choice], Int(shown * 100) == Int(fraction * 100) { return }
                        self.statuses[choice] = .downloading(fraction)
                    }
                }
            } catch {
                downloads.remove(choice)
                statuses[choice] = .unavailable(t("Загрузка не удалась: ", "Download failed: ") + Self.describe(error, lang: lang))
                // The download unloaded the chosen model; it is loaded again.
                warmUp()
                return
            }
            downloads.remove(choice)
            await refreshStatuses()
            guard statuses[choice] == .ready else {
                // Without a connection the library can end without an error when part of the files was there before.
                statuses[choice] = .unavailable(t("Загрузка не закончилась: модель скачалась не целиком. Проверьте интернет и попробуйте снова.",
                                                  "The download did not finish: part of the model is missing. Check the internet and try again."))
                warmUp()
                return
            }
            afterDownload[choice] = AfterDownload(delete: deleteFirst ? [] : old, previous: previous)
            if modelChoice != choice { modelChoice = choice } else { warmUp() }
        }
    }

    // MARK: Lookup

    /// What the feed held when it was last cleared, kept until the confirmation line goes away.
    private var cleared: (blocks: [Block], groupStart: Int, input: String, entry: Entry?, context: ChatContext?)?

    /// Empties the feed and both fields. Favourites stay. It asks nothing (the owner's decision), and for a few
    /// seconds a line offers to bring the feed back: the button stands over the text, next to the speaker buttons,
    /// and one wrong tap must not cost what was collected.
    func next() {
        streamTask?.cancel()
        // A model answer that was still being written is kept as far as it got.
        let kept = blocks.map { block -> Block in
            guard case .model(let title, let text, true, let unverified) = block.kind else { return block }
            var done = block
            done.kind = .model(title: title, text: text, streaming: false, unverified: unverified)
            return done
        }
        cleared = kept.isEmpty ? nil : (kept, groupStart, input, currentEntry, chatContext)
        input = ""; question = ""; blocks = []; currentEntry = nil; chatContext = nil; chatSession = nil
        groupStart = 0
        groupSerial += 1
        feedEpoch += 1
        if cleared != nil { say(t("Лента очищена", "Feed cleared"), undo: true) }
    }

    /// Brings back the feed that was just cleared, unless something new has been looked up since.
    func undoClear() {
        guard let old = cleared, blocks.isEmpty, !busy else { return }
        cleared = nil
        toast = nil
        blocks = old.blocks
        groupStart = min(old.groupStart, blocks.count)
        input = old.input
        currentEntry = old.entry
        chatContext = old.context
        chatSession = nil
        groupSerial += 1
    }

    /// What is added from here on belongs to a new lookup.
    private func beginGroup() {
        groupStart = blocks.count
        groupSerial += 1
    }

    func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let engine, !busy else { return }
        streamTask?.cancel()
        // The buttons of the bottom bar and the question belong to the newest word only.
        currentEntry = nil; chatContext = nil; chatSession = nil; question = ""
        cleared = nil
        busy = true
        searching = lookupMode == .standard
        let model = activeModel
        let name = model == nil ? nil : modelChoice.displayName
        Task {
            let result = await engine.lookup(text, lang: lang, model: model, modelName: name, mode: lookupMode)
            busy = false
            searching = false
            beginGroup()
            if model == nil, modelChoice != .none {
                blocks.append(Block(kind: .notice(t("Модель «\(modelChoice.displayName)» не готова, показан мгновенный поиск без модели. Откройте настройки.", "Model “\(modelChoice.displayName)” is not ready; showing instant search without a model. Open settings."))))
            }
            if let note = result.modelNote { blocks.append(Block(kind: .notice(note))) }
            let timing = timingText(search: result.retrieval.elapsedMs, model: result.modelMs)
            switch result.outcome {
            case .entry(let c):
                showCard(c, typed: text, timing: timing, preposition: result.retrieval.typedPreposition)
            case .choose(let cs):
                blocks.append(Block(kind: .chooser(cs, typed: text), timing: timing))
            case .phrase:
                chatContext = .phrase(text, result.retrieval.wordHits)
                // The translation stands first, the words of the sentence under it (the owner's decision of
                // 15 December 2026). Function words are listed too. The words of a German sentence are added when
                // the translation is written, because the translation tells which meaning each word has
                // (`WordSenses`); every text of the card still comes from the dictionary.
                let hits = result.retrieval.wordHits
                let german = result.retrieval.kind == .german
                let lang = lang
                @MainActor func addWords(_ translation: String?) {
                    let rows: [DictRow]
                    if german {
                        rows = WordSenses.words(in: text, translation: translation, db: engine.db, lang: lang)
                            .map { DictRow(label: $0.entry.headword, value: $0.meaning, gender: $0.entry.gender) }
                    } else {
                        rows = hits.map { DictRow(label: $0.entry.headword, value: engine.db.displayGloss($0.entry, lang)?.text ?? "—", gender: $0.entry.gender) }
                    }
                    if !rows.isEmpty { blocks.append(Block(kind: .words(rows), timing: timing)) }
                }
                let prompt = engine.phrasePrompt(text, lang: lang)
                if activeModel != nil || demoText != nil {
                    runChat(prompt: prompt, title: t("Перевод", "Translation"), unverified: false, remindLanguage: false) { addWords($0) }
                } else {
                    // Without a model there is no translation; the words are shown with their first meanings.
                    runChat(prompt: prompt, title: t("Перевод", "Translation"), unverified: false, remindLanguage: false)
                    addWords(nil)
                }
            case .unknown:
                chatContext = .unknown(text)
                blocks.append(Block(kind: .notice(t("В словаре нет «\(text)».", "“\(text)” is not in the dictionary.")), timing: timing))
                runChat(prompt: text, title: nil, unverified: true)
            }
        }
    }

    /// The learner picked one of the offered words. The list he picked from goes away, and the card joins the feed
    /// as the newest lookup, wherever the list stood.
    func choose(_ c: Candidate, typed: String, from blockID: UUID? = nil) {
        guard !busy else { return }
        blocks.removeAll { block in
            guard case .chooser = block.kind else { return false }
            return blockID == nil || block.id == blockID
        }
        beginGroup()
        showCard(c, typed: typed, timing: nil)
    }

    private func showCard(_ c: Candidate, typed: String, timing: String?, preposition: String? = nil) {
        currentEntry = c.entry
        chatContext = .entry(c.entry)
        chatSession = nil
        var note: String?
        switch c.match {
        case .fuzzy:
            note = t("Вы ввели «\(typed)». Показано ближайшее слово.", "You typed “\(typed)”. Showing the closest word.")
        case .form(let f) where Norm.de(f) != Norm.de(c.entry.lemma):
            note = t("«\(f)» — форма слова «\(c.entry.lemma)».", "“\(f)” is a form of “\(c.entry.lemma)”.")
        case .reverse(_, let via):
            note = t("Немецкое слово для «\(via)».", "German for “\(via)”.")
        default: break
        }
        if c.articleMismatch, let a = c.entry.article {
            note = [note, t("Правильный артикль: \(a).", "The correct article is \(a).")].compactMap { $0 }.joined(separator: " ")
        }
        if preposition != nil, note == nil {
            note = t("Вы ввели «\(typed)». Показано слово «\(c.entry.lemma)».", "You typed “\(typed)”. Showing the word “\(c.entry.lemma)”.")
        }
        blocks.append(Block(kind: .card(c.entry, note: note, homonyms: c.homonyms), timing: timing))
        // The learner typed the word with a preposition ("abhängig von"): show what the dictionary knows about its
        // prepositions and cases straight away, the typed preposition first. Nothing is asked of the model here.
        if let preposition, let engine {
            let typedNorm = Norm.de(preposition)
            let gov = engine.db.government(entryID: c.entry.id)
            let rows = (gov.filter { Norm.de($0.pattern).hasPrefix(typedNorm + " ") } + gov.filter { !Norm.de($0.pattern).hasPrefix(typedNorm + " ") }).map {
                DictRow(label: $0.pattern, value: $0.exampleDe ?? "", translation: lang == .ru ? $0.exampleRu : $0.exampleEn, ai: $0.ai != 0, speak: !($0.exampleDe ?? "").isEmpty)
            }
            if !rows.isEmpty { blocks.append(Block(kind: .dictionary(title: t("Предлоги и падежи", "Prepositions and cases"), rows: rows))) }
        }
    }

    /// Another dictionary entry with the same spelling (for example strong and weak "abhängen").
    func switchTo(_ entry: Entry, from current: Entry, others: [Entry]) {
        open(entry, homonyms: [current] + others.filter { $0.id != entry.id })
    }

    /// Adds the card of a known entry to the feed as the newest lookup: a word from the favourites, or another word
    /// with the same spelling.
    func open(_ entry: Entry, homonyms: [Entry] = []) {
        streamTask?.cancel()
        beginGroup()
        currentEntry = entry
        chatContext = .entry(entry)
        chatSession = nil
        question = ""
        blocks.append(Block(kind: .card(entry, note: nil, homonyms: homonyms)))
    }

    // MARK: Favourites

    func isFavorite(_ entry: Entry) -> Bool {
        favorites.contains { $0.lemma == entry.lemma && $0.pos == entry.pos && $0.headword == entry.headword }
    }

    /// Adds the word to the favourites, or takes it out when it is there, and says which of the two happened: the
    /// card itself shows no mark.
    func toggleFavorite(_ entry: Entry) {
        if isFavorite(entry) {
            favorites.removeAll { $0.lemma == entry.lemma && $0.pos == entry.pos && $0.headword == entry.headword }
            say(t("Убрано из избранного", "Removed from favourites"))
        } else {
            favorites.insert(Favorite(id: entry.id, lemma: entry.lemma, pos: entry.pos, headword: entry.headword), at: 0)
            say(t("Добавлено в избранное", "Added to favourites"))
        }
    }

    func removeFavorites(at offsets: IndexSet) {
        favorites.remove(atOffsets: offsets)
    }

    /// The dictionary entry of a favourite word. The stored number is checked against the word, and the word is
    /// looked up again when the dictionary was rebuilt in between.
    func entry(for favorite: Favorite) -> Entry? {
        guard let db = engine?.db else { return nil }
        func same(_ e: Entry) -> Bool { e.lemma == favorite.lemma && e.pos == favorite.pos && e.headword == favorite.headword }
        if let e = db.entry(id: favorite.id), same(e) { return e }
        return db.formHits(norm: Norm.de(favorite.lemma), limit: 20).compactMap { db.entry(id: $0.entryID) }.first(where: same)
    }

    /// Shows a short confirmation for a moment and reads it to VoiceOver. A line that offers to take the action
    /// back stays longer.
    func say(_ text: String, undo: Bool = false) {
        let shown = Toast(text: text, undo: undo)
        toast = shown
        AccessibilityNotification.Announcement(text).post()
        // `-autofavorite` and `-autoclear` keep the line on screen, so that a screenshot taken later still shows it.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-autofavorite") || arguments.contains("-autoclear") { return }
        Task {
            try? await Task.sleep(for: .milliseconds(undo ? 5000 : 1800))
            if toast == shown {
                toast = nil
                if undo { cleared = nil }
            }
        }
    }

    // MARK: Shortcut buttons

    func shortcut(_ kind: SectionKind) {
        guard let engine, let e = currentEntry, !busy else { return }
        switch kind {
        case .forms:
            let rows = engine.db.formsTable(entryID: e.id).map { DictRow(label: $0.label, value: $0.value) }
            if rows.isEmpty { modelSection(kind, e) } else { blocks.append(Block(kind: .dictionary(title: t("Формы", "Forms"), rows: rows))) }
        case .examples:
            let ex = engine.db.examples(entryID: e.id)
            if ex.isEmpty { modelSection(kind, e); return }
            let rows = ex.map { r in DictRow(value: r.de, translation: r.translation(lang)?.text, ai: r.translation(lang)?.ai ?? false, speak: true) }
            let block = Block(kind: .dictionary(title: t("Примеры", "Examples"), rows: rows))
            blocks.append(block)
            translateMissing(in: block.id)
        case .government:
            let rows = engine.db.government(entryID: e.id).map {
                DictRow(label: $0.pattern, value: $0.exampleDe ?? "", translation: lang == .ru ? $0.exampleRu : $0.exampleEn, ai: $0.ai != 0, speak: !($0.exampleDe ?? "").isEmpty)
            }
            if !rows.isEmpty {
                blocks.append(Block(kind: .dictionary(title: t("Предлоги и падежи", "Prepositions and cases"), rows: rows)))
            } else if engine.db.noGovernment.contains(e.id) {
                // Prepared in advance: this word needs no particular preposition or case. Saying so beats letting the model invent one.
                let text = t("У этого слова нет обязательных предлогов или падежей, которые нужно запоминать.",
                             "This word has no fixed preposition or special case to memorise.")
                blocks.append(Block(kind: .dictionary(title: t("Предлоги и падежи", "Prepositions and cases"), rows: [DictRow(value: "", translation: text, ai: true)])))
            } else {
                modelSection(kind, e)
            }
        case .expressions:
            let ex = engine.db.expressions(entryID: e.id)
            if ex.isEmpty { modelSection(kind, e); return }
            let rows = ex.map { r in DictRow(value: r.de, translation: r.translation(lang)?.text, ai: r.translation(lang)?.ai ?? false, speak: true) }
            let block = Block(kind: .dictionary(title: t("Выражения", "Expressions"), rows: rows))
            blocks.append(block)
            translateMissing(in: block.id)
        }
    }

    private func sectionTitle(_ kind: SectionKind) -> String {
        switch kind {
        case .forms: return t("Формы", "Forms")
        case .examples: return t("Примеры", "Examples")
        case .government: return t("Предлоги и падежи", "Prepositions and cases")
        case .expressions: return t("Выражения", "Expressions")
        }
    }

    /// The dictionary has nothing for this section: the model writes it, marked as unverified.
    private func modelSection(_ kind: SectionKind, _ e: Entry) {
        if let demoText { runStream(demoStream(demoText), title: sectionTitle(kind), unverified: true); return }
        guard let engine, let model = activeModel else {
            blocks.append(Block(kind: .notice(t("В словаре этого раздела нет, а модель не готова.", "The dictionary has no such section and the model is not ready."))))
            return
        }
        runStream(engine.answer(.section(kind, entry: e), lang: lang, model: model), title: sectionTitle(kind), unverified: true)
    }

    /// How many sentences without a translation the model is given at once.
    static let translateAtOnce = 6

    /// Whether a block still has sentences without a translation that the model could translate.
    func canTranslateMore(in blockID: UUID) -> Bool {
        guard !busy, activeModel != nil || demoText != nil, let block = blocks.first(where: { $0.id == blockID }),
              case .dictionary(_, let rows) = block.kind else { return false }
        return rows.contains(where: Self.lacksTranslation)
    }

    /// A row the model may be asked to translate: a German sentence or expression (it has a speaker button) without
    /// a translation. A row of the forms table is neither, though it has no translation either: before this check the
    /// forms table offered "Translate more" (found on a screen recording, 16 December 2026).
    private static func lacksTranslation(_ row: DictRow) -> Bool {
        row.speak && row.translation == nil && !row.value.isEmpty
    }

    /// Sentences the dictionary has no translation for are translated by the model on the phone, and every
    /// translation is put under its own sentence, marked as the model's. Up to six sentences go at once; the button
    /// under the list asks for the next ones. The model gets the sentences numbered and answers with the same
    /// numbers; a sentence whose number did not come back is asked once more by itself.
    func translateMissing(in blockID: UUID) {
        guard !busy, let engine, case .dictionary(_, let rows)? = blocks.first(where: { $0.id == blockID })?.kind else { return }
        let missing = Array(rows.filter(Self.lacksTranslation).prefix(Self.translateAtOnce))
        guard !missing.isEmpty else { return }
        let demo = demoText
        guard demo != nil || activeModel != nil else { return }
        let model = activeModel
        let lang = lang
        func setRows(_ change: (inout DictRow) -> Void, where ids: Set<UUID>) {
            update(blockID) { block in
                guard case .dictionary(let title, var rows) = block.kind else { return }
                for i in rows.indices where ids.contains(rows[i].id) { change(&rows[i]) }
                block.kind = .dictionary(title: title, rows: rows)
            }
        }
        setRows({ $0.pending = true }, where: Set(missing.map(\.id)))
        busy = true
        streamTask = Task {
            let t0 = Date()
            @MainActor func ask(_ batch: [DictRow]) async {
                let stream: AsyncThrowingStream<String, Error>
                if let demo {
                    stream = demoStream(batch.indices.map { "\($0 + 1). \(demo)" }.joined(separator: "\n"))
                } else if let model {
                    stream = engine.answer(.translate(batch.map(\.value)), lang: lang, model: model)
                } else {
                    return
                }
                do {
                    for try await snapshot in stream {
                        let lines = NumberedLines.parse(snapshot, count: batch.count)
                        for (number, text) in lines {
                            setRows({ $0.translation = text; $0.live = true }, where: [batch[number - 1].id])
                        }
                    }
                } catch {}
            }
            await ask(missing)
            // A number that did not come back: that sentence alone, once.
            for row in missing where !Task.isCancelled {
                guard case .dictionary(_, let rows)? = blocks.first(where: { $0.id == blockID })?.kind,
                      rows.first(where: { $0.id == row.id })?.translation == nil else { continue }
                await ask([row])
            }
            setRows({ $0.pending = false }, where: Set(missing.map(\.id)))
            update(blockID) { $0.timing = String(format: t("модель: перевод за %.1f с", "model: translated in %.1f s"), Date().timeIntervalSince(t0)) }
            busy = false
        }
    }

    // MARK: Free questions

    /// Sends the question; false when there was nothing to send or the model is still busy (the text then stays).
    @discardableResult
    func ask() -> Bool {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, chatContext != nil, !busy else { return false }
        question = ""
        blocks.append(Block(kind: .user(q)))
        runChat(prompt: q, title: nil, unverified: false)
        return true
    }

    private func demoStream(_ text: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            Task {
                var shown = ""
                for word in text.split(separator: " ", omittingEmptySubsequences: false) {
                    try? await Task.sleep(for: .milliseconds(40))
                    shown += (shown.isEmpty ? "" : " ") + word
                    continuation.yield(shown)
                }
                continuation.finish()
            }
        }
    }

    /// `then` gets the finished answer, unless the feed was cleared while the model wrote.
    private func runChat(prompt: String, title: String?, unverified: Bool, remindLanguage: Bool = true, then: ((String) -> Void)? = nil) {
        if let demoText { runStream(demoStream(demoText), title: title, unverified: unverified, then: then); return }
        guard let engine, let context = chatContext else { return }
        guard let model = activeModel else {
            blocks.append(Block(kind: .notice(t("Для этого нужна модель. Скачайте или выберите её в настройках.", "This needs a model. Download or choose one in settings."))))
            return
        }
        if chatSession == nil { chatSession = engine.chatSession(for: context, lang: lang, model: model, useTools: false) }
        guard let session = chatSession else { return }
        runStream(engine.stream(session, prompt: prompt, lang: lang, remindLanguage: remindLanguage), title: title, unverified: unverified, then: then)
    }

    private func runStream(_ stream: AsyncThrowingStream<String, Error>, title: String?, unverified: Bool, then: ((String) -> Void)? = nil) {
        let block = Block(kind: .model(title: title, text: "", streaming: true, unverified: unverified))
        let id = block.id
        blocks.append(block)
        busy = true
        streamTask = Task {
            let t0 = Date(); var first: Double?; var text = ""
            var answer: String?
            do {
                for try await snapshot in stream {
                    if first == nil, !snapshot.isEmpty { first = Date().timeIntervalSince(t0) }
                    text = snapshot
                    update(id) { $0.kind = .model(title: title, text: text, streaming: true, unverified: unverified) }
                }
                answer = text
            } catch is CancellationError {
            } catch {
                text += (text.isEmpty ? "" : "\n") + t("Ошибка модели: ", "Model error: ") + error.localizedDescription
                chatSession = nil
            }
            let total = Date().timeIntervalSince(t0)
            update(id) {
                $0.kind = .model(title: title, text: text, streaming: false, unverified: unverified)
                if let first { $0.timing = String(format: t("модель: первый текст через %.1f с, всего %.1f с", "model: first text after %.1f s, %.1f s total"), first, total) }
            }
            busy = false
            if let answer, !Task.isCancelled, blocks.contains(where: { $0.id == id }) { then?(answer) }
        }
    }

    private func update(_ id: UUID, _ change: (inout Block) -> Void) {
        guard let i = blocks.firstIndex(where: { $0.id == id }) else { return }
        change(&blocks[i])
    }

    private func timingText(search: Double, model: Double?) -> String {
        let s = String(format: t("поиск %.0f мс", "search %.0f ms"), search)
        guard let model else {
            // With search alone as the mode there is nothing to say about the model: it is never asked.
            if lookupMode == .searchOnly { return s }
            return s + (activeModel == nil ? t(" · без модели", " · no model") : t(" · модель не понадобилась", " · model not needed"))
        }
        return s + String(format: t(" · модель %.1f с", " · model %.1f s"), model / 1000)
    }
}
