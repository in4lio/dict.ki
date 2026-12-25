import CryptoKit
import DictCore
import Foundation
import Observation

/// The trainer's state in the app: the word sets and the learner's progress, saved after every change.
/// The sets are the files the app ships with (DictKI/Resources/*.wortschatz) and files opened on the phone or downloaded
/// from the catalog of the server (`SetCatalog`), kept in Application Support/Sets; `TrainerLibrary` decides which copy
/// of a set is shown. Settings lists them all: a set the
/// app ships with can be hidden and shown again, the phone's copy of any other set can be deleted. The progress stays,
/// so a set that comes back has it.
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
    /// The sets the app ships with that the learner hid in Settings.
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
    /// The files in the folder of sets that did not open when the sets were read last, with the reason when it is known.
    private var brokenFiles: [(url: URL, error: TrainerSetError?)] = []
    /// The size, date and content of each file of a set on the phone when the sets were read last: a set is deleted
    /// only while its files are still these.
    private var fingerprints: [URL: String] = [:]
    /// The sets left out when the sets were read last, because their words are those of a set shown before them.
    private var clashing: [TrainerSetFile] = []
    /// The folder of sets and the hidden sets as they were when the sets were read last.
    private var readState: String?
    /// The sets whose copy on the phone came from the catalog of the server, not from a file: Settings says so, and
    /// how to bring the set back after it is deleted.
    private var catalogSets: Set<String> {
        didSet { UserDefaults.standard.set(catalogSets.sorted(), forKey: Self.catalogKey) }
    }
    /// Of those, the sets that came from the catalog behind a link, not from the public one.
    private var linkSets: Set<String> {
        didSet { UserDefaults.standard.set(linkSets.sorted(), forKey: Self.linkKey) }
    }
    private let progressURL = URL.applicationSupportDirectory.appending(path: "trainer-progress.json")
    private let setsFolder = URL.applicationSupportDirectory.appending(path: "Sets", directoryHint: .isDirectory)
    private static let hiddenKey = "trainerHiddenSets"
    private static let catalogKey = "trainerCatalogSets"
    private static let linkKey = "trainerLinkSets"

    init() {
        hiddenSets = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? [])
        catalogSets = Set(UserDefaults.standard.stringArray(forKey: Self.catalogKey) ?? [])
        linkSets = Set(UserDefaults.standard.stringArray(forKey: Self.linkKey) ?? [])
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
        brokenFiles = []
        fingerprints = [:]
        var seen: [String] = []
        for url in importedFiles() {
            // Size and date first, then the bytes: a file that changes in between reads as changed the next time.
            let stamp = Self.stamp(of: url)
            seen.append("\(url.lastPathComponent) \(stamp)")
            let bytes = Self.head(of: url)
            fingerprints[url] = Self.fingerprint(stamp: stamp, bytes: bytes)
            do {
                guard let bytes else { throw TrainerSetError.unreadable }
                imported.append((url, try TrainerSetFile(data: bytes)))
            } catch {
                unreadable.append(url.deletingPathExtension().lastPathComponent)
                brokenFiles.append((url, error as? TrainerSetError))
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
        clashing = library.clashing
        unreadableSets = unreadable + library.clashing.map(\.id)
        extraChecks = data.extraChecks
        progress.setLanguage(lang, data: data)
        // An exercise the shown copy of a set lacks waits with its ladder; words past their first day before a check
        // of their own existed get it from tomorrow. The words of a hidden or deleted set keep everything.
        progress.pauseChecks(except: extraChecks, shown: { data.units[$0] != nil })
        if progress.openChecks(extraChecks, now: Date()) { save() }
        // The folder as it was read, not as it is now: a file replaced meanwhile makes the next look read again.
        readState = (seen + hiddenSets.sorted()).joined(separator: "\n")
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
            .filter { $0.pathExtension == TrainerSetFile.fileExtension && Self.isFile($0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// A plain file, not a folder or a link: only such a file is listed, and only such a file is deleted, so that
    /// deleting never takes a folder with everything in it.
    private static func isFile(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeRegular
    }

    /// The names, sizes and dates of the files of sets on the phone, and the hidden sets.
    private func state() -> String {
        let files = importedFiles().map { "\($0.lastPathComponent) \(Self.stamp(of: $0))" }
        return (files + hiddenSets.sorted()).joined(separator: "\n")
    }

    /// The number, size, date and status time of a file, as they are now. A file put in place of another has another
    /// number, and a file written in place another status time, which no tool sets back.
    private static func stamp(of url: URL) -> String {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return "-" }
        func time(_ spec: timespec) -> String { "\(spec.tv_sec).\(spec.tv_nsec)" }
        return "\(info.st_ino) \(info.st_size) \(time(info.st_mtimespec)) \(time(info.st_ctimespec))"
    }

    /// The bytes of a file as far as a set may reach and one more, as `TrainerSetFile.bytes(at:)` reads them, but of a
    /// file too large as well; nil when the file does not open or is empty.
    private static func head(of url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: TrainerSetFile.maxBytes + 1)
    }

    /// The number, size, date and content of a file. A file that does not open has no content here; the rest stands
    /// for it.
    private static func fingerprint(stamp: String, bytes: Data?) -> String {
        stamp + " " + (bytes.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "-")
    }

    /// The fingerprint of a file as it is on the disk now.
    private static func fingerprint(of url: URL) -> String {
        fingerprint(stamp: stamp(of: url), bytes: head(of: url))
    }

    // MARK: Adding, hiding and deleting sets

    enum ImportOutcome {
        case added(TrainerSetFile)
        case updated(TrainerSetFile)
        /// A set the app ships with that was hidden is back.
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

    /// Takes a file of a set opened on the phone, from Files or by AirDrop, or chosen in Settings, and keeps a copy of it.
    /// A newer revision of a set the phone has replaces it, and the progress of its words stays. A hidden set comes back.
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
        return take(bytes, file, from: nil)
    }

    /// Takes a set downloaded from a catalog of the server and checked against it (`TrainerCatalog.set`), as a file
    /// opened on the phone is taken. `fromLink`: from the catalog behind a link, not from the public one.
    func addDownloaded(_ bytes: Data, _ file: TrainerSetFile, fromLink: Bool) -> ImportOutcome {
        take(bytes, file, from: fromLink ? .link : .catalog)
    }

    /// Where a set's copy on the phone came from, when it was downloaded.
    private enum Origin { case catalog, link }

    /// The highest revision of a set the phone has, the app's own copy and the phone's together, hidden or not; nil when
    /// it has none. The catalog compares its revision with it.
    func phoneRevision(of id: String) -> Int? {
        ((builtIn?.files ?? []) + imported.map(\.file)).filter { $0.id == id }.map(\.revision).max()
    }

    private func take(_ bytes: Data, _ file: TrainerSetFile, from origin: Origin?) -> ImportOutcome {
        // The folder as it is now: a copy that did not open when the sets were read last may open now.
        read()
        let shipped = builtInSets().files
        let own = imported
        let others = shipped + own.map(\.file)
        let newest = others.filter { $0.id == file.id }.map(\.revision).max()
        if let newest, file.revision <= newest {
            // Nothing to keep: the phone has this revision or a newer one. A hidden set comes back as the copy the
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
        // Checked against the hidden sets too: they can come back.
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
        if origin == nil { catalogSets.remove(file.id) } else { catalogSets.insert(file.id) }
        if origin == .link { linkSets.insert(file.id) } else { linkSets.remove(file.id) }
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

    /// A set as Settings lists it.
    struct ListedSet: Identifiable, Equatable {
        enum State: Equatable {
            case shown
            /// Hidden by the learner. A copy the phone holds can be hidden too, when a later version of the app no
            /// longer ships the set.
            case hidden
            /// Left out: its words are those of the set named here, shown before it.
            case clashing(String)
            /// The file did not open, for this reason when it is known.
            case unreadable(TrainerSetError?)
        }

        /// The set's id; "file:<name>" for a file of the phone that did not open, "app:<name>" for one of the app's.
        let id: String
        /// The set's German title, or the name of a file that did not open.
        let title: String
        let words: Int
        /// The app ships with the set: it can be hidden and shown again, not deleted.
        let builtIn: Bool
        let state: State
        /// The file of the phone that did not open, to be deleted.
        let brokenFile: URL?
        /// The files of the phone that deleting the set removes, the one the trainer shows last, each with its
        /// fingerprint when the sets were read.
        let copies: [Copy]
        /// "A1", "B2", when the set names its level; Settings groups the sets by it, as the trainer does.
        var level: String? = nil
        /// The revision of the copy the trainer shows.
        var revision: Int = 0
        /// The phone's copy came from a catalog of the server.
        var fromCatalog = false
        /// That catalog was the one behind a link.
        var fromLink = false
        /// The app ships with the set, and the trainer shows a newer copy of it the phone holds.
        var updated = false

        struct Copy: Equatable {
            let url: URL
            let fingerprint: String
        }

        var isBroken: Bool {
            if case .unreadable = state { return true }
            return false
        }
    }

    /// Whether the sets have been read (`load`): until then the app's own sets are not known either.
    var setsRead: Bool { builtIn != nil }

    /// Every set, the hidden ones in their places, in the trainer's order; then the files that did not open. Empty
    /// until the sets are read (`load`).
    var listedSets: [ListedSet] {
        guard let builtIn else { return [] }
        let shownFiles = shelf.map(\.file)
        func copy(_ url: URL) -> ListedSet.Copy { ListedSet.Copy(url: url, fingerprint: fingerprints[url] ?? "") }
        let sets = TrainerLibrary.all(builtIn: builtIn.files, imported: imported.map(\.file)).map { entry in
            var state = ListedSet.State.shown
            if hiddenSets.contains(entry.id) {
                state = .hidden
            } else if clashing.contains(where: { $0.id == entry.id }), let other = TrainerLibrary.conflict(of: entry.file, with: shownFiles) {
                state = .clashing(other.node.de)
            }
            // Older copies first and the one the trainer shows last, so that a file which is not deleted leaves the set
            // as the trainer showed it.
            var mine = imported.filter { $0.file.id == entry.id }.sorted { $0.file.revision < $1.file.revision }
            if let shown = mine.firstIndex(where: { $0.file == entry.file }) { mine.append(mine.remove(at: shown)) }
            let copies = mine.map { copy($0.url) }
            return ListedSet(id: entry.id, title: entry.file.node.de, words: entry.file.units.count,
                             builtIn: entry.hasBuiltIn, state: state, brokenFile: nil, copies: entry.hasBuiltIn ? [] : copies,
                             level: entry.file.level, revision: entry.file.revision,
                             fromCatalog: entry.hasImported && catalogSets.contains(entry.id),
                             fromLink: entry.hasImported && catalogSets.contains(entry.id) && linkSets.contains(entry.id),
                             // a copy of a higher revision than the app's own; at the same revision the phone's is shown
                             updated: entry.file.revision > (builtIn.files.filter { $0.id == entry.id }.map(\.revision).max() ?? .max))
        }
        let files = brokenFiles.map {
            ListedSet(id: "file:" + $0.url.lastPathComponent, title: $0.url.deletingPathExtension().lastPathComponent, words: 0,
                      builtIn: false, state: .unreadable($0.error), brokenFile: $0.url, copies: [copy($0.url)])
        }
        let own = builtIn.broken.map {
            ListedSet(id: "app:" + $0, title: $0, words: 0, builtIn: true, state: .unreadable(nil), brokenFile: nil,
                      copies: [])
        }
        return sets + files + own
    }

    /// Hides a set in Settings. Only a set the app ships with is hidden; the phone's copy of another set is deleted
    /// (`delete`). A newer copy of it the phone holds stays, so that the set comes back as it was.
    func hide(_ id: String) {
        guard builtIn?.files.contains(where: { $0.id == id }) == true else { return }
        hiddenSets.insert(id)
        read()
    }

    /// Shows a hidden set again.
    func show(_ id: String) {
        hiddenSets.remove(id)
        read()
    }

    /// The set changed after Settings asked about deleting it, and nothing was deleted.
    struct SetChanged: Error {}

    /// Deletes the files of a set on the phone, or a file of the phone that did not open, as Settings listed them when
    /// it asked. A set the app ships with has no such files and is never deleted: Settings offers to hide it. The
    /// progress of the words stays, so the set has it when its file is added again. Throws `SetChanged` when the files
    /// are no longer those that were listed, and the error of the file system when a file is not deleted.
    func delete(_ set: ListedSet) throws {
        guard !set.copies.isEmpty else { return }
        // A newer revision opened by AirDrop while the question was open, or a file put in place of another, is not
        // what the learner agreed to delete. What the row says may change meanwhile (a clash that ended): the files
        // decide, as they are on the disk now.
        if readState != state() { read() }
        // Read again afterwards, deleted or not: a set refused because its file changed is listed as it is now.
        defer { read() }
        guard listedSets.first(where: { $0.id == set.id })?.copies == set.copies,
              set.copies.allSatisfy({ Self.isFile($0.url) && Self.fingerprint(of: $0.url) == $0.fingerprint }) else {
            throw SetChanged()
        }
        for copy in set.copies { try FileManager.default.removeItem(at: copy.url) }
        if set.brokenFile == nil {
            hiddenSets.remove(set.id)
            catalogSets.remove(set.id)
            linkSets.remove(set.id)
        }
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
