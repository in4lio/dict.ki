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
    /// The German of the row was written by that model too, not only its translation.
    var written = false
    /// The value is German text, and the row gets a speaker button that reads it aloud.
    var speak = false
    /// The model on the phone is writing the translation right now.
    var pending = false
    /// The translation was written by the model on the phone, not taken from the dictionary.
    var live = false
    /// The dictionary's gender code of the word in `label`, for a row of the card "Words": Sapporo 72 writes the
    /// article of a noun in the ink of its gender.
    var gender: String?
    /// Which row of the dictionary this is, for "Sources". It is set when the row is made and stays with it: a
    /// translation that arrives later, or another order of the rows on screen, does not change it.
    var source: SourceRow?
    /// The language the row was made in. Its translation and the mark of a model beside it stay that language's
    /// when the app's language changes, and "Sources" says of the translation what the row shows.
    var madeIn: ExplainLang?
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

/// Waits until `task` has ended, or until the waiting task is cancelled, whichever comes first: awaiting `task.value`
/// alone goes on after a cancellation.
private func untilEnded(_ task: Task<Void, Never>) async {
    let once = OnceContinuation()
    await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            once.set(continuation)
            Task {
                await task.value
                once.resume()
            }
        }
    } onCancel: {
        once.resume()
    }
}

/// A continuation that is resumed once, by whichever of two paths comes first, also when that comes before the
/// continuation is set.
private final class OnceContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var resumed = false

    func set(_ continuation: CheckedContinuation<Void, Never>) {
        let now = lock.withLock { () -> Bool in
            if resumed { return true }
            self.continuation = continuation
            return false
        }
        if now { continuation.resume() }
    }

    func resume() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard !resumed else { return nil }
            resumed = true
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }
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
    /// Whether this build has the tools for development: the section "Debugging" of Settings, and the timing lines it
    /// turns on. A finished app shows App Review and learners no self-test, so only a build that says YES has them:
    /// the build setting DICTKI_DEVELOPMENT_TOOLS reaches the app as the key DictKIDevelopmentTools of its Info.plist.
    /// It is YES in the Debug configuration and for an install on the phone (scripts/install-on-iphone.sh), NO in the
    /// Release configuration and in the archive for the App Store, which checks it (scripts/archive-for-app-store.sh).
    static let developmentTools = Bundle.main.object(forInfoDictionaryKey: "DictKIDevelopmentTools") as? String == "YES"
    /// The look of the app. Munich 72 is the default since 15 December 2026, when the owner chose to try it.
    var style: AppStyle { didSet { UserDefaults.standard.set(style.rawValue, forKey: "style") } }
    var theme: Theme { Theme(style: style) }
    /// How a word is found. Settings offered a choice until 15 December 2026; since then the search alone finds the
    /// word, and nothing is stored. The launch argument `-automode` sets another mode for one run, for measurements.
    var lookupMode = LookupMode.standard

    // State
    var engine: DictEngine?
    /// Where the entries of the dictionary come from, when the app carries the file of this very dictionary
    /// (`dict-sources.sqlite`). Without it no card offers "Sources".
    private(set) var sources: SourcesDB?
    /// What the sheet "Sources" shows while it is up.
    var sourcesShown: SourcesTarget?
    var loadError: String?
    var statuses: [ModelChoice: ModelStatus] = [:]
    /// Bytes the downloaded files of each open model take on this device, whatever commit they belong to: what deleting
    /// the model frees.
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
        d.removeObject(forKey: "modelDownloadAnswers")
        // English is the default since 15 December 2026 (the owner's decision); a language chosen in Settings is kept.
        lang = ExplainLang(rawValue: d.string(forKey: "lang") ?? "") ?? .en
        modelChoice = ModelChoice(rawValue: d.string(forKey: "model") ?? "") ?? .gemma4_e2b
        // Timing lines are a debugging aid and are off until asked for. They were on by default until 16 December
        // 2026; the style review found them at a contrast of 1.7:1 under every block. A build without the tools for
        // development has no switch for them, so they stay off there whatever an earlier build stored.
        showTimings = Self.developmentTools && d.object(forKey: "timings") as? Bool ?? false
        style = AppStyle(rawValue: d.string(forKey: "style") ?? "") ?? .munich
        favorites = d.data(forKey: "favorites").flatMap { try? JSONDecoder().decode([Favorite].self, from: $0) } ?? []
        if let url = Bundle.main.url(forResource: "dict", withExtension: "sqlite") {
            do { engine = DictEngine(db: try DictionaryDB(path: url.path)) } catch { loadError = "\(error)" }
            // The sources of another dictionary, or a file that does not read, stay closed: credits of another release
            // must not be shown. `-autonosources` leaves the file closed, to see the app without it. They are opened
            // before the preload below starts: opening asks the dictionary, and would wait for the preload's long read.
            if let db = engine?.db, let file = Bundle.main.url(forResource: "dict-sources", withExtension: "sqlite"),
               !ProcessInfo.processInfo.arguments.contains("-autonosources") {
                do { sources = try SourcesDB(path: file.path, dictionary: db, dictionaryPath: url.path) } catch { print(error) }
            }
            // The list used to correct typos in short words takes a moment to load; do it now, off the main thread,
            // so the first mistyped word does not wait for it.
            if let db = engine?.db { Task.detached(priority: .utility) { _ = db.frequentNorms() } }
        } else {
            loadError = "В приложении нет файла словаря dict.sqlite"
        }
    }

    func t(_ ru: String, _ en: String) -> String { lang == .ru ? ru : en }

    /// Opens the sheet "Sources" for an entry, at one of its rows when a row is given, with the language that row
    /// of the feed was made in. Without the file of sources there is nothing to show, and nothing opens.
    func showSources(of entryID: Int64, at row: SourceRow? = nil, in lang: ExplainLang? = nil) {
        guard sources != nil else { return }
        sourcesShown = SourcesTarget(entryID: entryID, row: row, lang: lang)
    }

    /// The row of the feed that shows a row of the dictionary, the newest when the feed has it more than once.
    func feedRow(of source: SourceRow) -> DictRow? {
        for block in blocks.reversed() {
            if case .dictionary(_, let rows) = block.kind, let row = rows.first(where: { $0.source == source }) { return row }
        }
        return nil
    }

    // MARK: Models

    /// The chosen model when its files are ready. The screens decide by it what to offer; an answer takes the model
    /// from `usableModel`, which waits for its load.
    var activeModel: (any LanguageModel)? {
        guard statuses[modelChoice] == .ready else { return nil }
        return ModelProvider.shared.languageModel(for: modelChoice)
    }

    /// Downloads started with the Download button. `download` keeps their status itself, as the download reports
    /// progress, so a status read in between must not replace it with a snapshot that nobody updates afterwards.
    private var downloads: Set<ModelChoice> = []
    /// Why an open model did not load in this run. Its row says so, and the model is not used: an answer would load it
    /// without the memory check, and iOS ends an app that takes more memory than it may. Choosing the model again
    /// tries again, and so does the next launch, with the memory check; deleting or downloading the model clears the
    /// note.
    private var loadFailures: [ModelChoice: String] = [:]
    /// What the last download or deletion of a model said when it failed. The row shows it under the model's status,
    /// which stays what the files say, so a failed download keeps its Download button (the second review,
    /// 19 December 2026). The next download or deletion of the model clears it, and so does closing Settings, where
    /// it is read: it said "no internet connection" long after the internet was back (the owner, 26 December 2026).
    private(set) var modelNotes: [ModelChoice: String] = [:]
    func forgetModelNotes() { modelNotes.removeAll() }
    /// Whether the phone has a network: a download that waits for one says so (`NetworkWatch`).
    let network = NetworkWatch()
    /// The open models whose last download failed, until the model is downloaded again or deleted. The row of such a
    /// model offers to delete what is left of it, however little (`ModelProvider.offersToDeleteLeftovers`): the files
    /// may be why it fails. Kept apart from `modelNotes`, the line that says why, which goes when Settings is closed:
    /// the offer must not go with the line (the third review of 26 December 2026).
    private(set) var failedDownloads: Set<ModelChoice> = []
    /// The open models the learner agreed to delete for each download, from the start of the download until they are
    /// deleted or the agreement lapses. Downloading one of them, keeping it in a later question about another download,
    /// or deleting it takes it off every list, and choosing another model drops the lists. Each deletion reads the
    /// list anew just before it (the third review, 19 December 2026).
    private var agreedDeletions: [ModelChoice: Agreement] = [:] {
        // A download kept on the phone keeps what is agreed for it now, also what was called off. Only an agreement
        // that changed is written: one not read back from its record yet, at a launch, is not called off (the fourth
        // review, 19 December 2026).
        didSet {
            var pending = pendingDownloads
            var changed = false
            for key in pending.keys where oldValue[key]?.models != agreedDeletions[key]?.models {
                pending[key]?.agreed = agreedDeletions[key]?.models ?? []
                changed = true
            }
            if changed { pendingDownloads = pending }
        }
    }
    /// What the learner agreed to delete for one download. `id` tells two downloads of the same model apart, so that
    /// the deletions of an earlier one cannot take what was agreed for a later one (the fourth review).
    private struct Agreement {
        let id = UUID()
        var models: [ModelChoice]
    }
    /// The open models being deleted now. They cannot be chosen, downloaded or offered in a question meanwhile.
    private(set) var deleting: Set<ModelChoice> = []
    /// The part of each model's weights that a stopped download kept and the next one goes on from (`ModelDownloads`),
    /// in bytes. With `storedBytes` it makes what is on the phone of a model (`haveBytes`).
    private(set) var pausedBytes: [ModelChoice: Int64] = [:]
    /// The bytes the next download of each model goes on from: its files in place for its commit and the part of its
    /// weights a stopped download kept (`ModelProvider.resumableBytes`). The row of a model not downloaded in full
    /// shows them, and the space a download needs is counted from them, not from `storedBytes`: the files of another
    /// commit take room but spare the download nothing (the review of 26 December 2026).
    private(set) var resumableBytes: [ModelChoice: Int64] = [:]
    /// The key of the downloads the app began, each kept on the phone until what it began is settled
    /// (`PendingDownload`). The system downloads the weights on while the app is not running; when the app starts
    /// again, the download is finished as in one run (`resumeDownloads`): the model is chosen, unless another one was,
    /// and the models agreed for it are deleted once it answers (`loaded`), or the model chosen before comes back when
    /// it does not. A record is of one commit of its model, and only one of the commit the app loads now chooses or
    /// deletes anything (`takeUpRecords`).
    private static let pendingKey = "pendingModelDownloads"
    /// The learner's answer to the question of a download (`DownloadQuestion`): the other models to delete for it and
    /// the ones to keep. Continue on a download that stopped or was cut short goes on with it, and the question is not
    /// asked again while the answer still covers every other model and there is room for all (the owner, 19 December
    /// 2026: Continue asked it every time). What lapses for the agreements lapses here too: choosing a model drops the
    /// deletions of the other answers, and a model kept, downloaded or deleted since is taken off them, so Continue
    /// asks about it (the review of 19 December 2026). A consent to delete before the download, given for want of
    /// room, is not kept. The newest answer wins: the models it deletes are taken off the keeps of the earlier ones, as
    /// the ones it keeps are taken off their deletions. The answer goes once nothing is left to go on with: the model is
    /// in place, or nothing of it is on the phone to go on from. It is an answer about a download of one commit: one
    /// of another commit than the app loads now, or of none, is not taken, and the question is asked again.
    ///
    /// The second form of the key: what a build of that evening without the rules above kept is not read (`init`).
    private static let answersKey = "modelDownloadAnswers.2"
    private var downloadAnswers: [ModelChoice: DownloadAnswer] {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.answersKey) else { return [:] }
            return (try? JSONDecoder().decode([ModelChoice: DownloadAnswer].self, from: data)) ?? [:]
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.answersKey) }
    }

    /// The answer given when the download of `choice` began, if it still says what becomes of each of `others`.
    func earlierAnswer(for choice: ModelChoice, others: [ModelChoice]) -> DownloadAnswer? {
        guard let answer = downloadAnswers[choice], answer.covers(others, pin: choice.commit) else { return nil }
        return answer
    }
    /// The tasks of the downloads under way, so that the learner can stop one (`stopDownload`).
    private var downloadTasks: [ModelChoice: Task<Void, Never>] = [:]
    /// The downloads the learner stopped. They end without a note, and nothing is chosen or deleted for them.
    private var stoppedDownloads: Set<ModelChoice> = []
    private var pendingDownloads: [ModelChoice: PendingDownload] {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.pendingKey) else { return [:] }
            return (try? JSONDecoder().decode([ModelChoice: PendingDownload].self, from: data)) ?? [:]
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.pendingKey) }
    }
    /// The model chosen before a download, kept for the first load of the downloaded model. When that load fails, or
    /// the model loads but does not answer, the earlier model comes back and nothing agreed is deleted. Choosing
    /// another model, deleting this one or downloading it again drops the entry.
    private var chosenBefore: [ModelChoice: ModelChoice] = [:]
    /// Goes up each time a model is chosen. A download chooses its model at its end only when nothing was chosen while
    /// it ran, and only then deletes what was agreed for it: the later choice is the learner's.
    private var choiceSerial = 0
    /// Counts the loads. Only the newest one settles anything: an older one was replaced by another choice, a
    /// download or a deletion.
    private var loadSerial = 0
    /// The end of the chain of model operations: the loads, the unloading and the checks before a download, and the
    /// deletion of the chosen model. Each runs once the one before has ended, so that none overlaps another, and
    /// answers wait for the chain (the second and third reviews, 19 December 2026).
    private var preparation: Task<Void, Never>?
    /// The chosen open model, when its load in this run passed the memory check and it has not been unloaded since.
    private var prepared: ModelChoice?
    /// The chosen model was loaded but its first word was not written: the load left the chain before the app came in
    /// front, or was replaced. The next load writes it, also when it finds the model loaded (the third review,
    /// 19 December 2026).
    private var prewarmOwed: ModelChoice?
    /// The checks of the downloads of earlier runs (`resumeDownloads`, `resume`), one after another.
    private var resumeChain: Task<Void, Never>?
    /// Downloads whose files are complete and whose record is getting its end (`finishDownload`): a relaunch check of
    /// the model meanwhile must not finish it again (the fourth review, 19 December 2026).
    private var finishing: Set<ModelChoice> = []
    /// How many operations were put in the chain: a load that waits for the app to come in front sees from it that
    /// another operation waits behind it (`frontOrYield`).
    private var operationsQueued = 0
    /// Another model was chosen, and every model is to be unloaded before the next load. It stays set until a load
    /// does it: a load that a newer one replaced before it began does nothing.
    private var unloadPending = false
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

    /// Whether a tap on a model's row chooses it: it is ready or needs nothing, or it did not load, has all its files
    /// and is not downloading, and may be tried again.
    func canChoose(_ choice: ModelChoice) -> Bool {
        guard !deleting.contains(choice) else { return false }
        switch statuses[choice] {
        case .ready?, .notNeeded?: return true
        case .unavailable?: return loadFailures[choice] != nil && !downloads.contains(choice)
        default: return false
        }
    }

    /// What a model's row says when an operation on the model failed, in the language of the app: the app's own
    /// words for it (`ModelIssue`). The system's text of the error is English whatever the interface and names no
    /// step a learner can take; until 26 December 2026 it reached the row, and through the note of a failed load the
    /// feed (the review of that day). The caller writes it to the model log.
    nonisolated static func describe(_ error: Error, _ operation: ModelIssue.Operation, lang: ExplainLang) -> String {
        if let own = error as? ModelTaskError {
            return operation == .download ? (lang == .ru ? "Загрузка не удалась: " : "Download failed: ") + own.message : own.message
        }
        return ModelIssue(error).message(operation, lang)
    }

    /// The chosen model when it may answer: the load under way is awaited first, and an open model answers only after
    /// its load has passed the memory check. Before that, an answer would load it unchecked. Nil when the model did not
    /// load, or when the answer was stopped while it waited.
    /// A tap on the row of the model in use: it loads the model when it is not loaded, without choosing it again, which
    /// would call off what was agreed for the downloads of the other models. A download stopped just as its files were
    /// complete leaves the chosen model so (the third review of Continue, 19 December 2026).
    func loadChosenIfNeeded() {
        guard modelChoice.isMLX, prepared != modelChoice else { return }
        warmUp()
    }

    func usableModel() async -> (any LanguageModel)? {
        await loadsEnded()
        guard !Task.isCancelled, let model = activeModel else { return nil }
        if modelChoice.isMLX, prepared != modelChoice { return nil }
        return model
    }

    /// Waits until the operations of the chain have ended, also those that begin meanwhile. A stopped answer stops
    /// waiting at once: an operation may be waiting for that answer to end, and the screen must not stay busy until a
    /// load ends.
    private func loadsEnded() async {
        while let task = preparation, !Task.isCancelled {
            await untilEnded(task)
            if task == preparation { return }
        }
    }

    /// Runs `work` in the chain of model operations, once the operations before it have ended.
    @discardableResult
    private func serially<T: Sendable>(_ work: @escaping @MainActor () async -> T) -> Task<T, Never> {
        operationsQueued += 1
        let before = preparation
        let task = Task { await before?.value; return await work() }
        preparation = Task { _ = await task.value }
        return task
    }

    /// No answer begins with the model loaded now, and a load under way settles nothing: the models are about to be
    /// unloaded, or the chosen one deleted.
    private func closeAdmission() {
        streamTask?.cancel()
        loadSerial += 1
        prepared = nil
    }

    /// Stops the answer on the screen and every answer the models are writing (`Generations`). The task it returns
    /// ends when they all have ended: an answer holds its model in memory, so the models are unloaded and the memory is
    /// checked for another one only after that.
    private func stopAnswers() -> Task<Void, Never> {
        let task = streamTask
        task?.cancel()
        return Task {
            await task?.value
            await Generations.shared.stopAll()
        }
    }

    private func refreshStorage() async {
        typealias Bytes = [ModelChoice: Int64]
        let (stored, paused, resumable) = await Task.detached(priority: .utility) { () -> (Bytes, Bytes, Bytes) in
            var stored: Bytes = [:]
            var paused: Bytes = [:]
            var resumable: Bytes = [:]
            for choice in ModelChoice.allCases where choice.isMLX {
                stored[choice] = ModelProvider.shared.storedBytes(of: choice)
                paused[choice] = ModelProvider.shared.pausedBytes(of: choice)
                resumable[choice] = ModelProvider.shared.resumableBytes(of: choice)
            }
            return (stored, paused, resumable)
        }.value
        storedBytes = stored
        pausedBytes = paused
        resumableBytes = resumable
    }

    /// Deletes the downloaded files of an open model. The choice in Settings stays; the model then shows as not
    /// downloaded, and the word screen works without a model until it is downloaded again or another one is chosen.
    /// The deletion goes in the chain of model operations, so that no load of the model is under way while its files
    /// go (the fourth review), and for the chosen model after its answers have ended.
    func deleteModel(_ choice: ModelChoice) {
        ModelLog.note("delete \(choice.rawValue): asked\(deleting.contains(choice) ? ", being deleted already" : "")")
        guard !deleting.contains(choice) else { return }
        deleting.insert(choice)
        if choice == modelChoice {
            closeAdmission()
            // Outside the chain: a first word of the model that does not end would otherwise hold the deletion back.
            _ = stopAnswers()
        }
        serially { [self] in
            if choice == modelChoice { await Generations.shared.stopAll() }
            await deleteNow(choice)
        }
    }

    /// What `deleteModel` does, awaited. False when the model was not deleted; when that was a failure, its row says
    /// why. `stillAgreed` is asked once the model is unloaded, right before its files go, with no wait in between: a
    /// deletion agreed for a download may have been called off meanwhile. A note that the model did not load goes
    /// only with its files: while they are there, the model is not used.
    @discardableResult
    private func deleteNow(_ choice: ModelChoice, stillAgreed: (() -> Bool)? = nil) async -> Bool {
        if choice == modelChoice {
            chatSession = nil
            closeAdmission()
        }
        deleting.insert(choice)
        defer { deleting.remove(choice) }
        modelNotes[choice] = nil
        await ModelProvider.shared.unload(choice)
        // Before the files: a download of the model that ends meanwhile must not put its file back. The fence can be
        // undone; what the model's downloads kept goes only once the deletion is sure.
        let repo = ModelProvider.shared.repoID(of: choice)
        if let repo { await ModelDownloads.shared.fence(repo: repo) }
        if let stillAgreed, !stillAgreed() {
            // The model stays. It was unloaded: the chosen one is loaded again.
            if let repo { ModelDownloads.shared.unfence(repo: repo) }
            if choice == modelChoice { warmUp() }
            return false
        }
        if let repo { ModelDownloads.shared.forgetNow(repo: repo) }
        do {
            try ModelProvider.shared.removeFiles(of: choice)
            ModelLog.note("delete \(choice.rawValue): done")
            pendingDownloads[choice] = nil
            chosenBefore[choice] = nil
            loadFailures[choice] = nil
            failedDownloads.remove(choice)
            agreedDeletions[choice] = nil
            downloadAnswers[choice] = nil
            revokeDeletions(of: [choice])
            forgetInAnswers([choice])
            await refreshStatuses()
            return true
        } catch {
            ModelLog.note("delete \(choice.rawValue): failed, \(error.localizedDescription)")
            modelNotes[choice] = Self.describe(error, .delete, lang: lang)
            await refreshStatuses()
            // The deletion unloaded the model; while its files are there, it works on.
            if choice == modelChoice { warmUp() }
            return false
        }
    }

    /// The bytes of a model on the phone, with what a stopped download kept of its weights: what deleting the model or
    /// cancelling its download frees. What the next download goes on from is `resumableBytes`.
    func haveBytes(_ choice: ModelChoice) -> Int64 { (storedBytes[choice] ?? 0) + (pausedBytes[choice] ?? 0) }

    /// The other open models whose files are on the phone, best first: downloading `choice` offers to delete them
    /// (the owner, 19 December 2026). Leftovers of a failed download count too. A model that is downloading does not.
    func replaceableModels(for choice: ModelChoice) -> [ModelChoice] {
        ModelChoice.byQuality.filter { other in
            guard other != choice, other.isMLX, (storedBytes[other] ?? 0) > 1_000_000, !deleting.contains(other) else { return false }
            if case .downloading? = statuses[other] { return false }
            return true
        }
    }

    func start() async {
        takeUpRecords()
        // A download that no one in the app waits for, when it ends or begins anew, shows here as in one run: the
        // system may hand its reports over after the launch has looked at the downloads under way.
        ModelDownloads.shared.onUnattended { repo in
            Task { @MainActor [weak self] in self?.resumeUnattended(repo: repo) }
        }
        ModelDownloads.shared.connect()
        await refreshStatuses()
        chooseAtFirstLaunch()
        await inResumeChain { [self] in await resumeDownloads() }.value
        // The checks may have let go of the last record kept from an earlier run (the fourth review).
        chooseAtFirstLaunch()
        removeLeftoverDownloads()
        pruneAnswers()
        warmUp()
    }

    /// First launch: prefer a model that is already usable over the default that still needs a download, and do not
    /// start with a default that surely cannot run on this phone. Not while a download of an earlier run is kept: the
    /// app's own choice would stop it from choosing its model, nor while the learner's download is at its checks.
    /// Nothing once the learner has chosen a model.
    private func chooseAtFirstLaunch() {
        guard statuses[modelChoice] != .ready, pendingDownloads.isEmpty, downloads.isEmpty,
              !UserDefaults.standard.bool(forKey: "modelPicked") else { return }
        let fallback: ModelChoice? = modelChoice.surelyTooBig(forLimit: memoryLimit)
            ? (ModelProvider.appleIntelligenceSupported ? .apple : ModelChoice.none) : nil
        if let ready = [ModelChoice.gemma4_e2b, .gemma4_e4b, .qwen3_4b, .qwen35_2b, .apple].first(where: { statuses[$0] == .ready }) ?? fallback {
            modelChoice = ready
            UserDefaults.standard.set(false, forKey: "modelPicked")
        }
    }

    /// At launch, before anything reads them: the records of the downloads are held to the commit the app loads now.
    /// One of another commit, or of none (a build before 26 December 2026 named the model alone), chooses and deletes
    /// nothing from here on (`PendingDownload.takenUp`).
    private func takeUpRecords() {
        var pending = pendingDownloads
        let others = pending.keys.filter { pending[$0]?.commit != $0.commit }
        guard !others.isEmpty else { return }
        for choice in others {
            ModelLog.note("resume \(choice.rawValue): the record of its download is not of the commit the app loads, it decides nothing")
            pending[choice] = pending[choice]?.takenUp(pin: choice.commit)
        }
        pendingDownloads = pending
    }

    @discardableResult
    private func inResumeChain(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let before = resumeChain
        let task = Task { await before?.value; await work() }
        resumeChain = task
        return task
    }

    /// Takes `models` off every deletion agreed for a download: those of this run, and those kept in the records of
    /// earlier runs that the launch has not read back yet (the fifth review, 19 December 2026).
    private func revokeDeletions(of models: Set<ModelChoice>) {
        for key in agreedDeletions.keys { agreedDeletions[key]?.models.removeAll { models.contains($0) } }
        // Nor does an earlier answer to delete them: the next Continue asks again.
        var answers = downloadAnswers
        for key in answers.keys { answers[key]?.replacing.removeAll { models.contains($0) } }
        if answers != downloadAnswers { downloadAnswers = answers }
        var pending = pendingDownloads
        var changed = false
        for key in pending.keys where pending[key]?.agreed.contains(where: models.contains) == true {
            pending[key]?.agreed.removeAll { models.contains($0) }
            changed = true
        }
        if changed { pendingDownloads = pending }
    }

    /// Takes `models` off every answer kept for a download, the ones to keep too: a model deleted or downloaded since an
    /// answer was given is not covered by it. `keepsOnly`: off the keeps alone, for a newer answer that deletes them.
    private func forgetInAnswers(_ models: Set<ModelChoice>, keepsOnly: Bool = false) {
        var answers = downloadAnswers
        for key in answers.keys {
            if !keepsOnly { answers[key]?.replacing.removeAll { models.contains($0) } }
            answers[key]?.keeping.removeAll { models.contains($0) }
        }
        if answers != downloadAnswers { downloadAnswers = answers }
    }

    /// At launch, once the downloads of earlier runs are settled: the answers of downloads that have nothing left to go
    /// on with go. Files of another commit are nothing to go on with (`resumableBytes`).
    private func pruneAnswers() {
        var answers = downloadAnswers
        for key in answers.keys where !downloads.contains(key) && (statuses[key] == .ready || (resumableBytes[key] ?? 0) <= 1_000_000) {
            answers[key] = nil
        }
        if answers != downloadAnswers { downloadAnswers = answers }
    }

    /// Whether a model can answer when chosen now: its files are there, or it needs none.
    private func usable(_ choice: ModelChoice) -> Bool { statuses[choice] == .ready || statuses[choice] == .notNeeded }

    /// Downloads begun in an earlier run. One the system still goes on with shows its progress again and ends as in one
    /// run; one that ended while the app was not running ends now (`resume`). One that stopped shows how much of the
    /// model is on the phone, and its Continue button goes on from what the system kept. One whose model was chosen and
    /// has not answered yet settles at its first answer, as in one run (`loaded`).
    private func resumeDownloads() async {
        for choice in ModelChoice.allCases { await adoptUnrecorded(choice) }
        for choice in Array(pendingDownloads.keys) {
            guard let pending = pendingDownloads[choice], ModelProvider.shared.repoID(of: choice) != nil, !downloads.contains(choice)
            else { continue }
            guard pending.settling else {
                await resume(choice, atLaunch: true)
                continue
            }
            // Chosen at the end of its download; its first answer settles what was agreed, or brings the model chosen
            // before back.
            if modelChoice == choice, statuses[choice] == .ready {
                ModelLog.note("resume \(choice.rawValue): settles at its first answer")
                chosenBefore[choice] = pending.previous
                agreedDeletions[choice] = Agreement(models: pending.agreed.filter { $0 != choice })
            } else {
                // Still chosen but no longer complete: the model chosen before comes back, as after a failed load. The
                // choice first: an app ended in between finds the record and does it again.
                let previous = pending.previous
                if modelChoice == choice, previous != choice, usable(previous) {
                    ModelLog.note("resume \(choice.rawValue): not complete, \(previous.rawValue) comes back")
                    modelChoice = previous
                }
                pendingDownloads[choice] = nil
            }
        }
    }

    /// A download of an earlier run that is not settling, at launch and again whenever a download of its model ends
    /// with no one in the app waiting for it: the system may hand that end over after the launch has looked (the third
    /// review, 19 December 2026). One under way, or whose files are complete, ends as in one run. One with nothing under
    /// way and its files not complete goes, saying why it failed when that is known; at launch it stays until the next
    /// launch, in case its end is still to come. The row says how much of the model is on the phone.
    private func resume(_ choice: ModelChoice, atLaunch: Bool) async {
        guard let repo = ModelProvider.shared.repoID(of: choice) else { return }
        let underWay = await ModelDownloads.shared.jobsUnderWay(repo: repo)
        let complete = await ModelProvider.shared.status(of: choice) == .ready
        // Read after the waits: the learner may have begun, stopped or deleted the download meanwhile.
        guard let pending = pendingDownloads[choice], !pending.settling, !downloads.contains(choice), !finishing.contains(choice),
              !deleting.contains(choice) else { return }
        ModelLog.note("resume \(choice.rawValue): \(underWay.count) files under way, complete: \(complete)")
        let agreement = Agreement(models: pending.agreed.filter { $0 != choice })
        guard !underWay.isEmpty || complete else {
            let why = ModelDownloads.shared.takeFailure(repo: repo)
            // Chosen at the end of its download, but its files went since: the model chosen before comes back.
            let previous = pending.previous
            let gone = pending.choose && modelChoice == choice && previous != choice && usable(previous)
            if atLaunch, why == nil, !gone, !pending.foundIdle {
                pendingDownloads[choice]?.foundIdle = true
                agreedDeletions[choice] = agreement
                return
            }
            if gone {
                ModelLog.note("resume \(choice.rawValue): not complete, \(previous.rawValue) comes back")
                modelChoice = previous
            }
            pendingDownloads[choice] = nil
            agreedDeletions[choice] = nil
            if let why {
                modelNotes[choice] = why.message(.download, lang)
                failedDownloads.insert(choice)
            }
            return
        }
        downloads.insert(choice)
        pendingDownloads[choice]?.foundIdle = false
        let total = underWay.reduce(Int64(0)) { $0 + $1.size }
        let got = underWay.reduce(Int64(0)) { $0 + ModelDownloads.shared.receivedBytes($1) }
        statuses[choice] = .downloading(complete || total == 0 ? 1 : Double(got) / Double(total))
        agreedDeletions[choice] = agreement
        let serial = choiceSerial
        let lang = lang
        // Whether the model is chosen at the end is the record's `choose`, which a later choice cleared.
        downloadTasks[choice] = Task {
            await finishDownload(choice, previous: pending.previous, lang: lang, stillChosen: { [self] in choiceSerial == serial }) { report in
                try await ModelProvider.shared.fetchUnderWay(choice, progress: report)
            }
        }
    }

    /// A download of `repo` that no one in the app waits for ended or began anew.
    private func resumeUnattended(repo: String) {
        guard let choice = ModelChoice.allCases.first(where: { ModelProvider.shared.repoID(of: $0) == repo }) else { return }
        ModelLog.note("resume \(choice.rawValue): a download of it that no one waits for ended or began anew")
        reconcile(choice)
    }

    /// Shows what the system does with the weights of `choice` as in one run: a download under way gets its row, with
    /// its progress and Stop, also one the app has no record of; the row says how much of the model is on the phone,
    /// since a pause saved now counts against the room the next download needs. After a notice of an unattended
    /// download, and when a download ends in the app: a download of the weights begun anew meanwhile had no one to
    /// show it (the fifth review, 19 December 2026).
    private func reconcile(_ choice: ModelChoice) {
        inResumeChain { [self] in
            await adoptUnrecorded(choice)
            await resume(choice, atLaunch: false)
            await refreshStatuses()
        }
    }

    /// A download the system goes on with but the app kept no record of (it ended in the app meanwhile) shows on its
    /// row too, and can be stopped there. Nothing is chosen or deleted for it, also after another relaunch.
    private func adoptUnrecorded(_ choice: ModelChoice) async {
        guard choice.isMLX, let repo = ModelProvider.shared.repoID(of: choice), pendingDownloads[choice] == nil,
              !downloads.contains(choice) else { return }
        let underWay = await ModelDownloads.shared.jobsUnderWay(repo: repo)
        // Read after the wait: the learner may have begun a download of the model meanwhile (the fourth review).
        guard !underWay.isEmpty, pendingDownloads[choice] == nil, !downloads.contains(choice), !finishing.contains(choice),
              !deleting.contains(choice) else { return }
        ModelLog.note("resume \(choice.rawValue): a download under way without a record")
        pendingDownloads[choice] = PendingDownload(agreed: [], previous: modelChoice, choose: false, commit: choice.commit)
    }

    /// Waits until the app is in front. In the background the system gives no GPU, and it may end an app that holds
    /// gigabytes: a model is loaded only in front.
    private func untilInFront() async {
        while UIApplication.shared.applicationState == .background, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
    }

    private func modelChanged() {
        UserDefaults.standard.set(true, forKey: "modelPicked")
        chatSession = nil
        choiceSerial += 1
        // The chosen model is tried again even if it did not load before. What was agreed for the downloads of other
        // models lapses: the models the learner agreed to delete for them stay.
        loadFailures[modelChoice] = nil
        chosenBefore = chosenBefore.filter { $0.key == modelChoice }
        agreedDeletions = agreedDeletions.filter { $0.key == modelChoice }
        var pending = pendingDownloads
        for key in pending.keys where key != modelChoice {
            if pending[key]?.settling == true {
                pending[key] = nil
            } else {
                pending[key]?.choose = false
                pending[key]?.agreed = []
            }
        }
        if !pending.isEmpty || !pendingDownloads.isEmpty { pendingDownloads = pending }
        var answers = downloadAnswers
        for key in answers.keys where key != modelChoice { answers[key]?.replacing = [] }
        if answers != downloadAnswers { downloadAnswers = answers }
        prepared = nil
        prewarmOwed = nil
        unloadPending = true
        warmUp(after: stopAnswers())
    }

    /// Loads the chosen model in the chain of model operations, once `stopping` (the answers of the model chosen
    /// before) has ended, and then compiles its kernels. Every model is unloaded first when another one was chosen
    /// (`unloadPending`). A load replaced by a newer one before it began does nothing.
    private func warmUp(after stopping: Task<Void, Never>? = nil) {
        let lang = lang
        loadSerial += 1
        let serial = loadSerial
        // The number `serially` gives this load.
        let position = operationsQueued + 1
        serially { [self] in
            await stopping?.value
            guard serial == loadSerial else { return }
            if unloadPending {
                unloadPending = false
                await Generations.shared.stopAll()
                await ModelProvider.shared.unloadAll()
                await refreshStatuses()
                guard serial == loadSerial else { return }
            }
            let choice = modelChoice
            guard let model = activeModel else { return }
            var failure: String?
            var loadedNow = !choice.isMLX
            if choice.isMLX {
                // The system may start the app in the background for its downloads: no GPU and little memory there.
                guard await frontOrYield(serial: serial, position: position) else { return }
                ModelLog.note("load \(choice.rawValue): begins")
                do {
                    switch try await ModelProvider.shared.prepare(choice) {
                    case .loaded: loadedNow = true
                    case .wasLoaded: loadedNow = false
                    case .unloadedMeanwhile:
                        ModelLog.note("load \(choice.rawValue): unloaded meanwhile")
                        return
                    }
                } catch {
                    ModelLog.note("load \(choice.rawValue): failed, \(type(of: error)): \(error.localizedDescription)")
                    failure = Self.describe(error, .load, lang: lang)
                }
                if failure == nil { ModelLog.note("load \(choice.rawValue): " + (loadedNow ? "loaded" : "was loaded")) }
            }
            await loaded(choice, model: model, serial: serial, failure: failure, prewarm: loadedNow || prewarmOwed == choice, position: position)
        }
    }

    /// Waits in the chain of model operations until the app is in front: the system may start the app in the
    /// background for its downloads, and there it gives no GPU and little memory. False when the load was replaced
    /// meanwhile, or when another operation is queued behind it: then the load leaves the chain to that operation and
    /// comes again after it, so that the checks of a download begun just before the app went to the background are
    /// not held back (the second review, 19 December 2026).
    private func frontOrYield(serial: Int, position: Int) async -> Bool {
        while UIApplication.shared.applicationState == .background {
            guard serial == loadSerial else { return false }
            if operationsQueued > position {
                warmUp()
                return false
            }
            try? await Task.sleep(for: .seconds(1))
        }
        return serial == loadSerial
    }

    /// The end of a load that `warmUp` started. A failure stays on the model's row, and the model is not used until
    /// it is chosen again. The first load after a download settles what was agreed for it, once the model has written
    /// its first word: a model can load and still fail at its first answer (the third review, 19 December 2026).
    private func loaded(_ choice: ModelChoice, model: any LanguageModel, serial: Int, failure: String?, prewarm: Bool, position: Int) async {
        guard serial == loadSerial, choice == modelChoice else {
            // Loaded but not warmed: the load that replaced this one finds the model loaded, and writes the first word.
            if prewarm, failure == nil, choice == modelChoice { prewarmOwed = choice }
            return
        }
        var failure = failure
        if failure == nil {
            prepared = choice
            let settling = chosenBefore[choice] != nil
            if prewarm || settling, choice.isMLX {
                // The first word is GPU work too. A load that leaves the chain here comes again: it finds the model
                // loaded, and writes the first word then (`prewarmOwed`, or the download it settles).
                guard await frontOrYield(serial: serial, position: position), choice == modelChoice else {
                    if prewarm, choice == modelChoice { prewarmOwed = choice }
                    return
                }
            }
            let firstWord = prewarm || settling ? engine?.prewarm(model: model) : nil
            if firstWord != nil { prewarmOwed = nil }
            if settling {
                // Without the first answer nothing is settled, and nothing is deleted.
                guard let firstWord else { return }
                let answer = await Self.firstAnswer(of: firstWord, within: .seconds(120))
                guard serial == loadSerial, choice == modelChoice else { return }
                switch answer {
                case .answered?: break
                case .stopped?: return
                // Why is in the model log (`Chat.prewarm`).
                case .failed?: failure = ModelIssue.other.message(.firstAnswer, lang)
                case nil: failure = t("Модель загрузилась, но не ответила за две минуты.", "The model loaded but gave no answer in two minutes.")
                }
            }
        }
        if let failure {
            prepared = nil
            loadFailures[choice] = failure
            if !downloads.contains(choice) { statuses[choice] = .unavailable(failure) }
        } else if loadFailures.removeValue(forKey: choice) != nil {
            await refreshStatuses()
        }
        guard let previous = chosenBefore.removeValue(forKey: choice) else { return }
        if failure == nil {
            // Settled: the record of the download goes. Answers do not wait for the deletions.
            pendingDownloads[choice] = nil
            if let id = agreedDeletions[choice]?.id { Task { await deleteAgreed(for: choice, id: id) } }
        } else {
            // The model chosen before comes back before the record goes: an app ended in between finds the record and
            // tries the model again (the fourth review, 19 December 2026).
            agreedDeletions[choice] = nil
            if previous != choice, usable(previous) { modelChoice = previous }
            pendingDownloads[choice] = nil
        }
    }

    /// The first answer of `probe`, or nil when it has not come within `limit`: then the probe is stopped. A model
    /// whose first word never comes would otherwise hold the chain of model operations, and a deletion with it (the
    /// third review, 19 December 2026).
    private static func firstAnswer(of probe: Task<FirstAnswer, Never>, within limit: Duration) async -> FirstAnswer? {
        let timer = Task {
            try await Task.sleep(for: limit)
            probe.cancel()
        }
        let answer = await probe.value
        timer.cancel()
        // The timer ran out, and stopped the probe.
        let late = (try? await timer.value) != nil
        if late, case .stopped = answer { return nil }
        return answer
    }

    /// Deletes the open models agreed for the download of `choice` (the agreement `id`), once that model has answered.
    /// Each goes only if it is still agreed, neither chosen nor downloading, also when its files are about to go.
    private func deleteAgreed(for choice: ModelChoice, id: UUID) async {
        @MainActor func agreed(_ other: ModelChoice) -> Bool {
            agreedDeletions[choice]?.id == id && agreedDeletions[choice]?.models.contains(other) == true
                && other != modelChoice && !downloads.contains(other)
        }
        while agreedDeletions[choice]?.id == id, let other = agreedDeletions[choice]?.models.first {
            if agreed(other), (storedBytes[other] ?? 0) > 1_000_000 {
                await deleteNow(other, stillAgreed: { agreed(other) })
            }
            if agreedDeletions[choice]?.id == id { agreedDeletions[choice]?.models.removeAll { $0 == other } }
        }
        if agreedDeletions[choice]?.id == id { agreedDeletions[choice] = nil }
    }

    /// Downloads cut short in earlier runs leave files of up to several gigabytes in the temporary folder
    /// (`ModelProvider.removeLeftoverDownloads`). This run's downloads are newer and stay.
    private func removeLeftoverDownloads() {
        let launched = launched
        Task.detached(priority: .utility) {
            // The system may keep the part of a download it goes on with, or of a pause, there.
            guard await !ModelDownloads.shared.hasWork() else { return }
            ModelProvider.removeLeftoverDownloads(in: FileManager.default.temporaryDirectory, olderThan: launched)
        }
    }

    /// Deletes the models the learner agreed to delete before the download of `choice` (`checkDownload`'s
    /// `makingRoom`), if the phone still lacks room for it: free space can change while the question is open. With
    /// room by now, they go after the new model has answered, as with the other answer of the question. When deleting
    /// them would not make room, nothing is deleted, and the space check that follows says how much room the download
    /// needs. Before each deletion the agreement is read anew: when another model was chosen since the download began,
    /// or the model is wanted again, the download stops there. A deletion that fails stops it too; the deleted
    /// model's row says why.
    private func roomMaker(for choice: ModelChoice, agreement id: UUID, since choiceAtStart: Int) -> @Sendable () async throws -> Void {
        { @MainActor in
            @MainActor func agreed() -> [ModelChoice] {
                guard self.choiceSerial == choiceAtStart, let agreement = self.agreedDeletions[choice], agreement.id == id else { return [] }
                return agreement.models.filter { !self.downloads.contains($0) && (self.storedBytes[$0] ?? 0) > 1_000_000 }
            }
            let calledOff = ModelTaskError(self.t("удаление отменено: с тех пор выбрана или скачивается другая модель.",
                                                  "the deletion was called off: another model was chosen or is downloading since."))
            // Read now: a pause saved since the row was counted makes the download smaller (the fourth review).
            let have = await Task.detached(priority: .userInitiated) { ModelProvider.shared.resumableBytes(of: choice) }.value
            let lacking = ModelProvider.spaceShortfall(for: choice, fetched: have)
            guard lacking > 0 else { return }
            guard self.choiceSerial == choiceAtStart else { throw calledOff }
            let others = agreed()
            guard others.reduce(Int64(0), { $0 + (self.storedBytes[$1] ?? 0) }) >= lacking else { return }
            for other in others {
                guard agreed().contains(other) else { throw calledOff }
                guard await self.deleteNow(other, stillAgreed: { agreed().contains(other) }) else {
                    if !agreed().contains(other) { throw calledOff }
                    throw ModelTaskError(self.t("не удалось удалить \(other.displayName).", "could not delete \(other.displayName)."))
                }
            }
        }
    }

    /// Downloads an open model and then chooses it. `old` are the open models the learner agreed to delete for it:
    /// they go once the new model has loaded and answered (`chosenBefore`), or before the download when the phone has
    /// no room for both (`deleteFirst`), and then only after the memory check has passed. `kept` are the models the
    /// learner chose to keep in the question: no earlier agreement deletes them now. When another model is chosen
    /// while the download runs, that choice stays, and nothing is deleted for this download.
    func download(_ choice: ModelChoice, replacing old: [ModelChoice] = [], keeping kept: [ModelChoice] = [], deleteFirst: Bool = false) {
        ModelLog.note("download \(choice.rawValue): asked, replacing \(old.map(\.rawValue)), keeping \(kept.map(\.rawValue)), delete first: \(deleteFirst)")
        guard !downloads.contains(choice), !deleting.contains(choice) else {
            ModelLog.note("download \(choice.rawValue): not begun, " + (downloads.contains(choice) ? "it is downloading" : "it is being deleted"))
            return
        }
        downloads.insert(choice)
        stoppedDownloads.remove(choice)
        statuses[choice] = .downloading(0)
        loadFailures[choice] = nil
        modelNotes[choice] = nil
        failedDownloads.remove(choice)
        chosenBefore[choice] = nil
        // Downloading a model, or keeping it in the question, means the learner wants it.
        revokeDeletions(of: Set(kept + [choice]))
        forgetInAnswers([choice])
        if !old.isEmpty { forgetInAnswers(Set(old), keepsOnly: true) }
        // A download without a question, when there was nothing to ask or no room even for it alone, keeps the answer
        // there was.
        if deleteFirst {
            downloadAnswers[choice] = nil
        } else if !old.isEmpty || !kept.isEmpty {
            downloadAnswers[choice] = DownloadAnswer(replacing: old, keeping: kept, commit: choice.commit)
        }
        let agreement = Agreement(models: old)
        agreedDeletions[choice] = agreement
        let choiceAtStart = choiceSerial
        let previous = modelChoice
        let lang = lang
        // The checks unload the models: the answer being written stops, and no answer begins until the model in use
        // is back.
        let stopping = stopAnswers()
        closeAdmission()
        downloadTasks[choice] = Task {
            await stopping.value
            // The unloading, the checks and the deletions before the download run in the chain: no load overlaps them.
            let refused: String? = await serially { [self] in
                closeAdmission()
                await Generations.shared.stopAll()
                do {
                    try await ModelProvider.shared.checkDownload(
                        choice, makingRoom: deleteFirst ? roomMaker(for: choice, agreement: agreement.id, since: choiceAtStart) : nil)
                    return nil
                } catch {
                    ModelLog.note("download \(choice.rawValue): refused, \(type(of: error)): \(error.localizedDescription)")
                    return Self.describe(error, .download, lang: lang)
                }
            }.value
            // The download itself takes no memory: the model in use comes back while it runs.
            warmUp()
            if stoppedDownloads.contains(choice) {
                await downloadStopped(choice)
                return
            }
            if let refused {
                await downloadFailed(choice, refused)
                return
            }
            ModelLog.note("download \(choice.rawValue): the checks passed")
            pendingDownloads[choice] = PendingDownload(agreed: agreedDeletions[choice]?.models ?? [], previous: previous,
                                                       choose: choiceSerial == choiceAtStart, commit: choice.commit)
            await finishDownload(choice, previous: previous, lang: lang, stillChosen: { [self] in choiceSerial == choiceAtStart }) { report in
                try await ModelProvider.shared.fetch(choice, progress: report)
            }
        }
    }

    /// The rest of a download once its checks have passed: the files, and then, with the app in front, the choice of
    /// the model. `fetch` gets what reports the progress. `stillChosen` says whether nothing else was chosen since the
    /// download began: only then is the model chosen and what was agreed for it deleted.
    private func finishDownload(_ choice: ModelChoice, previous: ModelChoice, lang: ExplainLang, stillChosen: @escaping () -> Bool,
                                fetch: (@escaping @Sendable (Double) -> Void) async throws -> Void) async {
        let report: @Sendable (Double) -> Void = { fraction in
            Task { @MainActor in
                // A late report must not write "downloading" over the final status. The row shows whole percent, so the
                // list is redrawn only when they change.
                guard self.downloads.contains(choice) else { return }
                if case .downloading(let shown)? = self.statuses[choice], Int(shown * 100) == Int(fraction * 100) { return }
                self.statuses[choice] = .downloading(fraction)
            }
        }
        do {
            try await fetch(report)
        } catch {
            if stoppedDownloads.contains(choice) {
                await downloadStopped(choice)
                return
            }
            ModelLog.note("download \(choice.rawValue): failed, \(type(of: error)): \(error.localizedDescription)")
            await downloadFailed(choice, Self.describe(error, .download, lang: lang))
            return
        }
        // Stopped just as the files were complete: the model stays on the phone, and nothing is chosen.
        if stoppedDownloads.contains(choice) {
            await downloadStopped(choice)
            return
        }
        // Without a connection the library can end without an error when part of the files was there before.
        guard await ModelProvider.shared.status(of: choice) == .ready else {
            ModelLog.note("download \(choice.rawValue): ended, but the model is not complete")
            // A download that ended before the app came to wait for it left why it failed.
            let why = ModelProvider.shared.repoID(of: choice).flatMap { ModelDownloads.shared.takeFailure(repo: $0) }
            await downloadFailed(choice, (why ?? .incomplete).message(.download, lang))
            return
        }
        // The model is loaded, and the models agreed for it go, only with the app in front.
        await untilInFront()
        // A stop that came meanwhile still wins: nothing is chosen.
        if stoppedDownloads.contains(choice) || Task.isCancelled {
            await downloadStopped(choice)
            return
        }
        ModelLog.note("download \(choice.rawValue): done")
        downloadAnswers[choice] = nil
        downloadTasks[choice] = nil
        finishing.insert(choice)
        defer { finishing.remove(choice) }
        downloads.remove(choice)
        await refreshStatuses()
        // The record says whether the model is chosen; without one, it is not.
        guard stillChosen(), pendingDownloads[choice]?.choose == true else {
            pendingDownloads[choice] = nil
            agreedDeletions[choice] = nil
            // The model in use became ready only now, and the load at launch found nothing to load: it is loaded, as
            // a tap on its row would. Nothing is chosen and nothing deleted for it (the third review of 26 December
            // 2026: a record that may not choose left such a model ready and unable to answer until the next launch).
            if modelChoice == choice { loadChosenIfNeeded() }
            return
        }
        chosenBefore[choice] = previous
        if modelChoice != choice { modelChoice = choice } else { warmUp() }
        pendingDownloads[choice]?.settling = true
    }

    /// A download that did not finish. Its row says why and offers the download again, and the files it left count on
    /// the row. The model stays registered as downloading until its row is set, so that a retry cannot begin in between
    /// and lose its own state (the third review, 19 December 2026).
    private func downloadFailed(_ choice: ModelChoice, _ why: String) async {
        failedDownloads.insert(choice)
        await downloadEnded(choice, note: why)
    }

    /// A download the learner stopped. What the system downloaded of the weights stays as a pause, and the row says
    /// how much of the model is on the phone.
    private func downloadStopped(_ choice: ModelChoice) async {
        ModelLog.note("download \(choice.rawValue): stopped")
        // The stop of the weights ends first, joined if it is under way: until what the system kept is saved, a download
        // of them is still under way, and the row must not hand it on as one no one stopped (the sixth review,
        // 19 December 2026).
        if let repo = ModelProvider.shared.repoID(of: choice) { await ModelDownloads.shared.pause(repo: repo) }
        await downloadEnded(choice, note: nil)
    }

    private func downloadEnded(_ choice: ModelChoice, note: String?) async {
        pendingDownloads[choice] = nil
        agreedDeletions[choice] = nil
        stoppedDownloads.remove(choice)
        downloadTasks[choice] = nil
        modelNotes[choice] = note
        statuses[choice] = await ModelProvider.shared.status(of: choice)
        downloads.remove(choice)
        await refreshStatuses()
        // Nothing left to go on with: the model is in place (stopped just as its files were complete), or nothing of it
        // is on the phone to go on from. Not when a new download of it began meanwhile: its answer is its own.
        if !downloads.contains(choice), statuses[choice] == .ready || (resumableBytes[choice] ?? 0) <= 1_000_000 {
            downloadAnswers[choice] = nil
        }
        reconcile(choice)
    }

    /// Stops a download under way (the owner, 19 December 2026: the download goes on in the background, so it must be
    /// possible to stop it). What the system downloaded of the weights is kept: the row then says how much of the model
    /// is on the phone, and its Continue button goes on from there. The models agreed for the download stay.
    func stopDownload(_ choice: ModelChoice) {
        guard downloads.contains(choice) else { return }
        ModelLog.note("download \(choice.rawValue): the learner stops it")
        stoppedDownloads.insert(choice)
        agreedDeletions[choice] = nil
        // This download's task: once it has ended, a new download of the model may have begun.
        let task = downloadTasks[choice]
        Task {
            // The weights first, keeping what the system has of them; then the rest of the download, which may be
            // fetching the small files or waiting for its checks.
            if let repo = ModelProvider.shared.repoID(of: choice) { await ModelDownloads.shared.pause(repo: repo) }
            task?.cancel()
            await refreshStorage()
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
        // A model answer that was still being written is kept as far as it got; one without a word yet is not kept.
        var kept: [Block] = []
        var start = groupStart
        for (i, block) in blocks.enumerated() {
            if case .dictionary(let title, let rows) = block.kind, rows.contains(where: \.pending) {
                // The translation being written stops: what it wrote of the sentences is not sure to be whole, and they
                // are translated again after Undo (the fifth review, 19 December 2026).
                var done = block
                done.kind = .dictionary(title: title, rows: rows.map { row in
                    guard row.pending else { return row }
                    var row = row
                    row.pending = false
                    if row.live { row.translation = nil; row.live = false }
                    return row
                })
                kept.append(done)
                continue
            }
            guard case .model(let title, let text, true, let unverified) = block.kind else { kept.append(block); continue }
            if text.isEmpty {
                if i < groupStart { start -= 1 }
                continue
            }
            var done = block
            done.kind = .model(title: title, text: text, streaming: false, unverified: unverified)
            kept.append(done)
        }
        // When nothing is kept but there was a lookup (a phrase cleared before its first word), Undo brings back what
        // was typed.
        cleared = blocks.isEmpty ? nil : kept.isEmpty ? ([], 0, input, nil, nil) : (kept, start, input, currentEntry, chatContext)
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
                        // The meaning comes from the entry's gloss, so the gloss says whether a model prepared it.
                        rows = WordSenses.words(in: text, translation: translation, db: engine.db, lang: lang)
                            .map { DictRow(label: $0.entry.headword, value: $0.meaning, ai: engine.db.displayGloss($0.entry, lang)?.ai ?? false,
                                           gender: $0.entry.gender) }
                    } else {
                        rows = hits.map {
                            let gloss = engine.db.displayGloss($0.entry, lang)
                            return DictRow(label: $0.entry.headword, value: gloss?.text ?? "—", ai: gloss?.ai ?? false, gender: $0.entry.gender)
                        }
                    }
                    if !rows.isEmpty { blocks.append(Block(kind: .words(rows), timing: timing)) }
                }
                let prompt = engine.phrasePrompt(text, lang: lang)
                if activeModel != nil || demoText != nil {
                    // A translation that stops or fails leaves the words with their first meanings, unless another
                    // lookup has begun since.
                    let group = groupSerial
                    runChat(prompt: prompt, title: t("Перевод", "Translation"), unverified: false, remindLanguage: false,
                            then: { addWords($0) }, otherwise: { [self] in if groupSerial == group { addWords(nil) } })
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
            // Each row keeps its place in the dictionary's order, which "Sources" finds it by.
            let gov = governmentRows(of: c.entry, in: engine.db)
            let rows = gov.filter { Norm.de($0.label ?? "").hasPrefix(typedNorm + " ") } + gov.filter { !Norm.de($0.label ?? "").hasPrefix(typedNorm + " ") }
            if !rows.isEmpty { blocks.append(Block(kind: .dictionary(title: t("Предлоги и падежи", "Prepositions and cases"), rows: rows))) }
        }
    }

    /// The rows of "Prepositions and cases" in the dictionary's order. A pattern without a sentence has no source
    /// of its own.
    private func governmentRows(of entry: Entry, in db: DictionaryDB) -> [DictRow] {
        db.government(entryID: entry.id).enumerated().map { ordinal, row in
            let sentence = row.exampleDe ?? ""
            return DictRow(label: row.pattern, value: sentence, translation: lang == .ru ? row.exampleRu : row.exampleEn, ai: row.ai != 0,
                           written: row.ai == 1, speak: !sentence.isEmpty,
                           source: sentence.isEmpty ? nil : SourceRow(entryID: entry.id, section: .government, ordinal: ordinal), madeIn: lang)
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

    /// A favourite keeps its word when a later release of the dictionary has no such entry any more. Wherever the
    /// word is tapped, the app says so and does not stay silent.
    func sayGone() { say(t("Этого слова больше нет в словаре", "This word is no longer in the dictionary")) }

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
            let rows = ex.enumerated().map { n, r in
                DictRow(value: r.de, translation: r.translation(lang)?.text, ai: r.translation(lang)?.ai ?? false, speak: true,
                        source: SourceRow(entryID: e.id, section: .example, ordinal: n), madeIn: lang)
            }
            let block = Block(kind: .dictionary(title: t("Примеры", "Examples"), rows: rows))
            blocks.append(block)
            translateMissing(in: block.id)
        case .government:
            let rows = governmentRows(of: e, in: engine.db)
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
            let rows = ex.enumerated().map { n, r in
                DictRow(value: r.de, translation: r.translation(lang)?.text, ai: r.translation(lang)?.ai ?? false, speak: true,
                        source: SourceRow(entryID: e.id, section: .expression, ordinal: n), madeIn: lang)
            }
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
        if let demoText { runStream(title: sectionTitle(kind), unverified: true) { [self] in demoStream(demoText) }; return }
        guard let engine, activeModel != nil else {
            blocks.append(Block(kind: .notice(t("В словаре этого раздела нет, а модель не готова.", "The dictionary has no such section and the model is not ready."))))
            return
        }
        let lang = lang
        runStream(title: sectionTitle(kind), unverified: true) { [self] in
            guard let model = await usableModel() else { return nil }
            return engine.answer(.section(kind, entry: e), lang: lang, model: model)
        }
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
            let model = demo == nil ? await usableModel() : nil
            @MainActor func ask(_ batch: [DictRow]) async {
                let stream: AsyncThrowingStream<String, Error>
                if let demo {
                    stream = demoStream(batch.indices.map { "\($0 + 1). \(demo)" }.joined(separator: "\n"))
                } else if let model {
                    stream = engine.answer(.translate(batch.map(\.value)), lang: lang, model: model)
                } else {
                    return
                }
                var open: Int?
                var ended = false
                do {
                    for try await snapshot in stream {
                        let read = NumberedLines.read(snapshot, count: batch.count)
                        open = read.open
                        for (number, text) in read.lines {
                            setRows({ $0.translation = text; $0.live = true }, where: [batch[number - 1].id])
                        }
                    }
                    ended = !Task.isCancelled
                } catch {}
                // Stopped before its end: the line being written is not whole. Its sentence stays without a translation,
                // and the next "translate" asks for it again (the fourth and fifth reviews, 19 December 2026).
                if !ended, let open {
                    setRows({ $0.translation = nil; $0.live = false }, where: [batch[open - 1].id])
                }
                // What came back is whole: Clear and Undo during the retries that follow keep it (the sixth review).
                setRows({ if $0.translation != nil { $0.pending = false } }, where: Set(batch.map(\.id)))
            }
            await ask(missing)
            // A number that did not come back: that sentence alone, once.
            for row in missing where !Task.isCancelled {
                guard case .dictionary(_, let rows)? = blocks.first(where: { $0.id == blockID })?.kind,
                      rows.first(where: { $0.id == row.id })?.translation == nil else { continue }
                await ask([row])
            }
            setRows({ $0.pending = false }, where: Set(missing.map(\.id)))
            if demo != nil || model != nil {
                update(blockID) { $0.timing = String(format: t("модель: перевод за %.1f с", "model: translated in %.1f s"), Date().timeIntervalSince(t0)) }
            }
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
        runChat(prompt: q, title: nil, unverified: false, followUp: true)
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

    /// `then` gets the finished answer, unless the feed was cleared while the model wrote; `otherwise` runs when the
    /// answer did not finish (it was stopped, or the model failed or did not load) and the feed still shows it.
    /// `followUp` marks a question asked under the first answer: a dialogue started anew for it gets it with what it
    /// is about (`followUpPrompt`).
    private func runChat(prompt: String, title: String?, unverified: Bool, remindLanguage: Bool = true, followUp: Bool = false,
                         then: ((String) -> Void)? = nil, otherwise: (() -> Void)? = nil) {
        if let demoText {
            runStream(title: title, unverified: unverified, then: then, otherwise: otherwise) { [self] in demoStream(demoText) }
            return
        }
        guard let engine, let context = chatContext else { return }
        guard activeModel != nil else {
            blocks.append(Block(kind: .notice(t("Для этого нужна модель. Скачайте или выберите её в настройках.", "This needs a model. Download or choose one in settings."))))
            return
        }
        let lang = lang
        runStream(title: title, unverified: unverified, then: then, otherwise: otherwise) { [self] in
            guard let model = await usableModel() else { return nil }
            var prompt = prompt
            if chatSession == nil {
                chatSession = engine.chatSession(for: context, lang: lang, model: model, useTools: false)
                if followUp { prompt = engine.followUpPrompt(prompt, context: context, lang: lang) }
            }
            guard let session = chatSession else { return nil }
            return engine.stream(session, prompt: prompt, lang: lang, remindLanguage: remindLanguage)
        }
    }

    /// Writes a model's answer into a new block. `make` gives the answer once the model may write it
    /// (`usableModel`), or nil when the model did not load: the block then says so.
    private func runStream(title: String?, unverified: Bool, then: ((String) -> Void)? = nil, otherwise: (() -> Void)? = nil,
                           _ make: @escaping @MainActor () async -> AsyncThrowingStream<String, Error>?) {
        let block = Block(kind: .model(title: title, text: "", streaming: true, unverified: unverified))
        let id = block.id
        blocks.append(block)
        busy = true
        // The model that is asked. Choosing another one stops this answer, but a failure of it that is on its way
        // still arrives, and the record and the message are about the model that failed, not the one chosen since
        // (the review of 26 December 2026).
        let asked = modelChoice
        streamTask = Task {
            let t0 = Date(); var first: Double?; var text = ""
            var answer: String?
            let stream = await make()
            if let stream {
                // The rules of the end are `AnswerFailure.read`'s, where the self-check tries them: a failure of an
                // answer that was stopped is not shown, and the dialogue is left alone then, which may be one with the
                // model chosen since.
                let end = await AnswerFailure.read(stream, from: asked, message: { failureMessage($0) }) { snapshot in
                    if first == nil, !snapshot.isEmpty { first = Date().timeIntervalSince(t0) }
                    update(id) { $0.kind = .model(title: title, text: snapshot, streaming: true, unverified: unverified) }
                }
                text = end.text
                if end.completed { answer = text }
                if end.failure != nil { chatSession = nil }
            }
            let total = Date().timeIntervalSince(t0)
            let shown = blocks.contains(where: { $0.id == id })
            let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let finished = answer != nil && !Task.isCancelled && !empty
            if stream == nil, !Task.isCancelled {
                update(id) { $0.kind = .notice(loadFailures[asked] ?? t("Модель не готова.", "The model is not ready.")) }
            } else if empty, answer != nil, !Task.isCancelled {
                // The model ended its answer without a word: an empty block would stay in the feed, and Undo after
                // Clear would bring it back.
                update(id) { $0.kind = .notice(t("Модель ничего не ответила.", "The model gave no answer.")) }
            } else if empty, let i = blocks.firstIndex(where: { $0.id == id }) {
                // Stopped before the first word: nothing to keep.
                blocks.remove(at: i)
                if i < groupStart { groupStart -= 1 }
            } else {
                update(id) {
                    $0.kind = .model(title: title, text: text, streaming: false, unverified: unverified)
                    if let first { $0.timing = String(format: t("модель: первый текст через %.1f с, всего %.1f с", "model: first text after %.1f s, %.1f s total"), first, total) }
                }
            }
            busy = false
            guard shown else { return }
            if finished, let answer { then?(answer) } else { otherwise?() }
        }
    }

    /// What the feed says when a model's answer fails: that Apple's model declined the question, or that the model
    /// could not answer (`AnswerFailure`, which tells the two apart).
    private func failureMessage(_ failure: AnswerFailure) -> String {
        switch failure {
        case .declined: return t("Модель Apple не стала отвечать на этот вопрос.", "Apple's model declined to answer this question.")
        case .failed: return t("Модель не смогла ответить.", "The model could not answer.")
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
