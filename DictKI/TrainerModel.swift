import DictCore
import Foundation
import Observation

/// The trainer's state in the app: the word sets and the learner's progress, saved after every change.
/// The sets are the files the app ships with (DictKI/Resources/*.wortschatz) and files opened on the phone, kept in
/// Application Support/Sets; `TrainerLibrary` decides which copy of a set is shown. Taking a set away hides a set the
/// app ships with and deletes the phone's copy of any other. The progress stays, so a set that comes back has it.
/// Reading the sets never deletes progress: an exercise the shown copy of a set lacks only waits
/// (`TrainerProgress.pauseChecks`).
/// The rules live in DictCore (`Trainer.swift`, `TrainerSets.swift`); nothing here uses the dictionary or a model.
@MainActor
@Observable
final class TrainerModel {
    private(set) var data: TrainerData?
    /// The sets shown, in their order, with where each copy comes from.
    private(set) var shelf: [TrainerLibrary.Entry] = []
    /// The sets that could not be opened, the app's own or the phone's, or whose words are those of a set shown before
    /// them.
    private(set) var unreadableSets: [String] = []
    /// The sets the app ships with that the learner took away.
    private(set) var hiddenSets: Set<String> {
        didSet { UserDefaults.standard.set(hiddenSets.sorted(), forKey: Self.hiddenKey) }
    }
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
    /// The sets the app ships with, and the names of its files of sets that did not open.
    private var builtIn: (files: [TrainerSetFile], broken: [String])?
    /// The copies of sets on the phone that opened when the sets were read last, with their files. Adding a set goes by
    /// them too, so that it sees the folder as the shelf does.
    private var imported: [(url: URL, file: TrainerSetFile)] = []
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
        guard data == nil || readState != state() else { return }
        read()
    }

    private func read() {
        let shipped = builtInSets()
        var unreadable = shipped.broken
        imported = []
        for url in importedFiles() {
            if let file = try? TrainerSetFile(contentsOf: url) {
                imported.append((url, file))
            } else {
                unreadable.append(url.deletingPathExtension().lastPathComponent)
            }
        }
        let library = TrainerLibrary.shown(builtIn: shipped.files, imported: imported.map(\.file), hidden: hiddenSets)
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
        // An exercise the shown copy of a set lacks waits with its ladder; words past their first day before a check
        // of their own existed get it from tomorrow. The words of a set taken away keep everything.
        progress.pauseChecks(except: extraChecks, shown: { data.units[$0] != nil })
        if progress.openChecks(extraChecks, now: Date()) { save() }
        readState = state()
    }

    /// The sets the app ships with, read once. A file of them that does not open is a mistake of the build: the
    /// trainer's page names it, and the other sets work.
    private func builtInSets() -> (files: [TrainerSetFile], broken: [String]) {
        if let builtIn { return builtIn }
        var files: [TrainerSetFile] = []
        var broken: [String] = []
        let urls = (Bundle.main.urls(forResourcesWithExtension: TrainerSetFile.fileExtension, subdirectory: nil) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for url in urls {
            if let file = try? TrainerSetFile(contentsOf: url) { files.append(file) } else { broken.append(url.deletingPathExtension().lastPathComponent) }
        }
        builtIn = (files, broken)
        return (files, broken)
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
    /// a set the phone has replaces it, and the progress of its words stays. A set taken away comes back.
    func importSet(from url: URL) -> ImportOutcome {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            Self.removeInboxCopy(url)
        }
        let bytes: Data
        let file: TrainerSetFile
        do {
            bytes = try TrainerSetFile.bytes(at: url)
            file = try TrainerSetFile(data: bytes)
        } catch {
            return .refused(error as? TrainerSetError ?? .unreadable)
        }
        // The folder as it is now: a copy that did not open when the sets were read last may open now.
        read()
        let shipped = builtInSets().files
        let own = imported
        let others = shipped + own.map(\.file)
        let newest = others.filter { $0.id == file.id }.map(\.revision).max()
        if let newest, file.revision <= newest {
            // Nothing to keep: the phone has this revision or a newer one. A set taken away comes back as the copy the
            // trainer picks when it reads the sets, whichever file was opened.
            let back = TrainerLibrary.shown(builtIn: shipped, imported: own.map(\.file), hidden: hiddenSets.subtracting([file.id]))
            if let entry = back.shown.first(where: { $0.id == file.id }) {
                guard hiddenSets.contains(file.id) else { return file.revision < newest ? .older(file) : .present(file) }
                hiddenSets.remove(file.id)
                read()
                return .restored(entry.file)
            }
            // Its words are those of a set shown before it.
            let left = back.clashing.first { $0.id == file.id } ?? file
            if let other = TrainerLibrary.conflict(of: left, with: back.shown.map(\.file)) { return .clash(left, with: other) }
            return file.revision < newest ? .older(file) : .present(file)
        }
        // Checked against the sets taken away too: they can come back.
        if let other = TrainerLibrary.conflict(of: file, with: others) { return .clash(file, with: other) }
        let target = target(for: file)
        do {
            try FileManager.default.createDirectory(at: setsFolder, withIntermediateDirectories: true)
            try bytes.write(to: target, options: .atomic)
        } catch {
            return .notSaved(error.localizedDescription)
        }
        for old in own where old.file.id == file.id && old.url.standardizedFileURL != target.standardizedFileURL {
            try? FileManager.default.removeItem(at: old.url)
        }
        hiddenSets.remove(file.id)
        read()
        return newest == nil ? .added(file) : .updated(file)
    }

    /// "<set id>.wortschatz" in the folder of sets. Only an older copy of the same set or a damaged file is replaced
    /// there. A file of another set, one copied in by hand, stays, and so does one a newer version of the app wrote or
    /// one that is no file of a set at all: this set then takes "<set id>-2.wortschatz", and so on.
    private func target(for file: TrainerSetFile) -> URL {
        var name = file.id
        var number = 1
        while true {
            let url = setsFolder.appending(path: name + "." + TrainerSetFile.fileExtension)
            guard FileManager.default.fileExists(atPath: url.path) else { return url }
            do {
                let other = try TrainerSetFile(contentsOf: url)
                if other.id == file.id && other.revision < file.revision { return url }
            } catch TrainerSetError.damaged(_) {
                return url
            } catch {}
            number += 1
            name = "\(file.id)-\(number)"
        }
    }

    /// A file opened from Files or by AirDrop comes as a copy in the app's own folders; the app keeps its own copy.
    /// Only a plain file inside the inbox or tmp is deleted. Only the folders are resolved: on the phone one path
    /// may start with /private/var and the other with /var.
    private static func removeInboxCopy(_ url: URL) {
        let folder = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        let places = [URL.documentsDirectory.appending(path: "Inbox"), URL.temporaryDirectory].map { $0.resolvingSymlinksInPath().path }
        guard places.contains(where: { folder == $0 || folder.hasPrefix($0 + "/") }),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Takes a set off the trainer. A set the app ships with is only hidden, with a newer copy of it the phone holds, so
    /// that it comes back as it was; the phone's copy of any other set is deleted. The progress stays.
    func remove(_ entry: TrainerLibrary.Entry) {
        if entry.hasBuiltIn {
            hiddenSets.insert(entry.id)
        } else {
            for copy in imported where copy.file.id == entry.id { try? FileManager.default.removeItem(at: copy.url) }
        }
        read()
    }

    /// Some set the app ships with was taken away, and the "…" menu offers to bring it back. A copy the phone holds
    /// counts too: a later version of the app may no longer ship the set.
    var canRestoreBuiltIn: Bool { !hiddenSets.isDisjoint(with: (builtIn?.files ?? []).map(\.id) + imported.map(\.file.id)) }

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
