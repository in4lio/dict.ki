import DictCore
import Foundation
import Observation

/// The trainer's state in the app: the word sets and the learner's progress, saved after every change.
/// The sets are the files the app ships with (DictKI/Resources/*.wortschatz) and files opened on the phone, kept in
/// Application Support/Sets; `TrainerLibrary` decides which copy of a set is shown. Taking a set away deletes the
/// phone's copy and hides the app's own. The progress stays, so a set that comes back has it.
/// The rules live in DictCore (`Trainer.swift`, `TrainerSets.swift`); nothing here uses the dictionary or a model.
@MainActor
@Observable
final class TrainerModel {
    private(set) var data: TrainerData?
    /// The sets shown, in their order, with where each copy comes from.
    private(set) var shelf: [TrainerLibrary.Entry] = []
    /// The sets on the phone that could not be opened, or whose words are those of a set shown before them.
    private(set) var unreadableSets: [String] = []
    /// The sets the app ships with that the learner took away.
    private(set) var hiddenSets: Set<String> {
        didSet { UserDefaults.standard.set(hiddenSets.sorted(), forKey: Self.hiddenKey) }
    }
    /// Why the word sets could not be opened; the screen puts its own words before it.
    private(set) var loadError: String?
    /// Why the progress could not be saved.
    private(set) var saveError: String?
    /// The saved progress could not be read at start: the trainer began anew, and the old file was kept beside it.
    private(set) var unreadableProgress = false
    private(set) var progress = TrainerProgress()
    /// A study session is on screen. What became of a file of a set opened meanwhile is told after it: an alert from the
    /// screen below would close the session.
    var studyOnScreen = false
    private var unitIDs: [String: [String]] = [:]
    /// The checks each unit has beside its meaning.
    private var extraChecks: [String: [CheckKind]] = [:]
    private var lang = ExplainLang.ru
    private var builtIn: [TrainerSetFile]?
    /// The files on the phone that hold a copy of each set.
    private var importedURLs: [String: [URL]] = [:]
    /// The folder of sets and the hidden sets as they were when the sets were read last.
    private var readState: String?
    private let progressURL = URL.applicationSupportDirectory.appending(path: "trainer-progress.json")
    private let setsFolder = URL.applicationSupportDirectory.appending(path: "Sets", directoryHint: .isDirectory)
    private static let hiddenKey = "trainerHiddenSets"

    init() {
        hiddenSets = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? [])
        try? FileManager.default.createDirectory(at: progressURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let saved = try? Data(contentsOf: progressURL) else { return }    // no file yet
        do {
            progress = try JSONDecoder().decode(TrainerProgress.self, from: saved)
        } catch {
            // The next save would overwrite the learner's history, so the file the app cannot read is kept.
            let kept = progressURL.deletingLastPathComponent().appending(path: "trainer-progress-unreadable.json")
            try? FileManager.default.removeItem(at: kept)
            try? FileManager.default.moveItem(at: progressURL, to: kept)
            unreadableProgress = true
        }
    }

    /// Reads the word sets. The trainer screen calls this when it opens, so the dictionary screen does not pay for it
    /// at every start of the app. It reads them again when the folder of sets changed in between.
    func load(lang: ExplainLang) {
        self.lang = lang
        // Settings can change while the loaded sets stay in memory.
        defer { if let data { progress.setLanguage(lang, data: data) } }
        guard loadError == nil, data == nil || readState != state() else { return }
        read()
    }

    private func read() {
        let shipped: [TrainerSetFile]
        do {
            shipped = try builtInSets()
        } catch {
            // A file the app ships with that does not open is a mistake of the build.
            loadError = "\(error)"
            return
        }
        var own: [TrainerSetFile] = []
        var unreadable: [String] = []
        importedURLs = [:]
        for url in importedFiles() {
            if let file = try? TrainerSetFile(contentsOf: url) {
                own.append(file)
                importedURLs[file.id, default: []].append(url)
            } else {
                unreadable.append(url.deletingPathExtension().lastPathComponent)
            }
        }
        let library = TrainerLibrary.shown(builtIn: shipped, imported: own, hidden: hiddenSets)
        let data = TrainerData(sets: library.shown.map(\.file))
        unitIDs = [:]
        func remember(_ node: TrainerNode) {
            unitIDs[node.id] = data.unitIDs(under: node)
            node.children.forEach(remember)
        }
        data.nodes.forEach(remember)
        self.data = data
        shelf = library.shown
        unreadableSets = unreadable + library.clashing.map(\.id)
        extraChecks = data.extraChecks
        progress.setLanguage(lang, data: data)
        // Words past their first day before a check of their own existed get it from tomorrow; a word whose exercise
        // the new file took away loses its check. The words of a set taken away keep theirs.
        let forgot = progress.forgetChecks(except: extraChecks, shown: { data.units[$0] != nil })
        if progress.openChecks(extraChecks, now: Date()) || forgot { save() }
        readState = state()
    }

    private func builtInSets() throws -> [TrainerSetFile] {
        if let builtIn { return builtIn }
        let urls = (Bundle.main.urls(forResourcesWithExtension: TrainerSetFile.fileExtension, subdirectory: nil) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let files = try urls.map { try TrainerSetFile(contentsOf: $0) }
        builtIn = files
        return files
    }

    private func importedFiles() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: setsFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == TrainerSetFile.fileExtension }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The names, sizes and dates of the files of sets on the phone, and the hidden sets.
    private func state() -> String {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = importedFiles().map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return "\(url.lastPathComponent) \(values?.fileSize ?? 0) \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return (files + hiddenSets.sorted()).joined(separator: "\n")
    }

    // MARK: Adding and taking away sets

    enum ImportOutcome {
        case added(TrainerSetFile)
        case updated(TrainerSetFile)
        /// A set the app ships with that was taken away is back.
        case restored(TrainerSetFile)
        /// The phone has this set in this revision already.
        case present(TrainerSetFile)
        /// The phone has a newer revision of this set.
        case older(TrainerSetFile)
        case clash(TrainerSetFile, with: TrainerSetFile)
        case refused(TrainerSetError)
        case notSaved(String)

        var opensTrainer: Bool {
            switch self {
            case .added, .updated, .restored: return true
            default: return false
            }
        }
    }

    /// Takes a file of a set opened on the phone, from Files or by AirDrop, and keeps a copy of it. A newer revision of
    /// a set the phone has replaces it, and the progress of its words stays.
    func importSet(from url: URL) -> ImportOutcome {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            Self.removeInboxCopy(url)
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= TrainerSetFile.maxBytes else { return .refused(.tooLarge) }
        guard let bytes = try? Data(contentsOf: url) else { return .refused(.unreadable) }
        let file: TrainerSetFile
        do {
            file = try TrainerSetFile(data: bytes)
        } catch {
            return .refused(error as? TrainerSetError ?? .unreadable)
        }
        if data == nil { read() }
        let shipped = (try? builtInSets()) ?? []
        let own = importedFiles().compactMap { try? TrainerSetFile(contentsOf: $0) }
        let copies = (shipped + own).filter { $0.id == file.id }
        let newest = copies.map(\.revision).max() ?? 0
        if file.revision < newest { return .older(file) }
        if file.revision == newest {
            guard hiddenSets.contains(file.id) else { return .present(file) }
            hiddenSets.remove(file.id)
            read()
            return .restored(file)
        }
        // Checked against the sets taken away too: they can come back.
        if let other = TrainerLibrary.conflict(of: file, with: shipped + own) { return .clash(file, with: other) }
        let target = setsFolder.appending(path: file.id + "." + TrainerSetFile.fileExtension)
        do {
            try FileManager.default.createDirectory(at: setsFolder, withIntermediateDirectories: true)
            try bytes.write(to: target, options: .atomic)
        } catch {
            return .notSaved(error.localizedDescription)
        }
        for old in importedURLs[file.id] ?? [] where old.standardizedFileURL != target.standardizedFileURL {
            try? FileManager.default.removeItem(at: old)
        }
        hiddenSets.remove(file.id)
        read()
        return copies.isEmpty ? .added(file) : .updated(file)
    }

    /// A file opened from Files or by AirDrop comes as a copy in the app's own folders; the app keeps its own copy.
    /// On the phone one path may start with /private/var and the other with /var, so both are resolved first.
    private static func removeInboxCopy(_ url: URL) {
        let path = url.resolvingSymlinksInPath().path
        let places = [URL.documentsDirectory.resolvingSymlinksInPath().appending(path: "Inbox"),
                      URL.temporaryDirectory.resolvingSymlinksInPath()].map { $0.path + "/" }
        if places.contains(where: path.hasPrefix) { try? FileManager.default.removeItem(at: url) }
    }

    /// Takes a set off the trainer: the phone's copy is deleted, the app's own is hidden. The progress stays.
    func remove(_ entry: TrainerLibrary.Entry) {
        for url in importedURLs[entry.id] ?? [] { try? FileManager.default.removeItem(at: url) }
        if entry.hasBuiltIn { hiddenSets.insert(entry.id) }
        read()
    }

    /// Some set the app ships with was taken away, and the "…" menu offers to bring it back.
    var canRestoreBuiltIn: Bool { (builtIn ?? []).contains { hiddenSets.contains($0.id) } }

    /// Brings back the sets the app ships with that were taken away.
    func restoreBuiltIn() {
        hiddenSets.removeAll()
        read()
    }

    // MARK: Reading

    func units(under node: TrainerNode) -> [TrainerUnit] {
        (unitIDs[node.id] ?? []).compactMap { data?.units[$0] }
    }

    func counts(_ node: TrainerNode, now: Date = Date()) -> NodeCounts {
        progress.counts(unitIDs[node.id] ?? [], now: now)
    }

    func plan(_ node: TrainerNode, now: Date = Date()) -> TrainerPlan {
        TrainerPlan(ids: unitIDs[node.id] ?? [], progress: progress, now: now, data: data)
    }

    /// One session of reviews across all sets, the longest overdue first.
    func duePlan(now: Date = Date()) -> TrainerPlan {
        var seen = Set<String>()
        let ids = (data?.nodes ?? []).flatMap { unitIDs[$0.id] ?? [] }.filter { seen.insert($0).inserted }
        return TrainerPlan(ids: ids, progress: progress, now: now, newLimit: 0)
    }

    // MARK: Changing

    func markSeen(_ id: String) {
        guard !progress[id].seen else { return }
        progress.markSeen(id)
        save()
    }

    /// "I already know this" switched on: the unit is learned for good.
    func markKnown(_ id: String) {
        progress.markKnown(id, also: extraChecks[id] ?? [])
        save()
    }

    /// "I already know this" switched off: the unit is new again.
    func resetUnit(_ id: String) {
        progress.reset([id])
        save()
    }

    /// What the study button of a set, group or block says.
    func studyState(_ node: TrainerNode, plan: TrainerPlan, now: Date = Date()) -> StudyState {
        StudyState(ids: unitIDs[node.id] ?? [], progress: progress, now: now, plan: plan)
    }

    /// How many units of a set, group or block have anything saved.
    func saved(under node: TrainerNode) -> Int {
        progress.saved(among: unitIDs[node.id] ?? [])
    }

    /// Makes every unit of a set, group or block new again.
    func reset(_ node: TrainerNode) {
        progress.reset(unitIDs[node.id] ?? [])
        save()
    }

    /// Forgets the progress of every unit, also of units that are no longer in the word sets.
    func resetAll() {
        progress.resetAll()
        save()
    }

    func answer(_ session: inout TrainerSession, correct: Bool, confusedWith other: String? = nil, now: Date = Date()) {
        session.answer(correct: correct, progress: &progress, now: now, confusedWith: other)
        afterAnswer(now: now)
    }

    /// "My answer is right too": a typed answer the checker took as wrong counts as right. The session and the progress
    /// go back to where they stood before that answer (the feedback screen changes nothing in between), the answer
    /// counts again, as right, and the disagreement is kept in the progress.
    func overrule(_ session: inout TrainerSession, before: TypedSubmission) {
        before.overrule(&session, progress: &progress)
        afterAnswer(now: before.date)
    }

    private func afterAnswer(now: Date) {
        // A word that has just passed its first day gets its other checks, due tomorrow.
        progress.openChecks(extraChecks, now: now)
        save()
    }

    private func save() {
        do {
            try JSONEncoder().encode(progress).write(to: progressURL, options: .atomic)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }
}
