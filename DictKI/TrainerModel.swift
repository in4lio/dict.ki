import DictCore
import Foundation
import Observation

/// The trainer's state in the app: the bundled word sets and the learner's progress, saved after every change.
/// The rules live in DictCore (`Trainer.swift`); nothing here uses the dictionary or a model.
@MainActor
@Observable
final class TrainerModel {
    private(set) var data: TrainerData?
    /// Why the word sets could not be opened; the screen puts its own words before it.
    private(set) var loadError: String?
    /// Why the progress could not be saved.
    private(set) var saveError: String?
    /// The saved progress could not be read at start: the trainer began anew, and the old file was kept beside it.
    private(set) var unreadableProgress = false
    private(set) var progress = TrainerProgress()
    private var unitIDs: [String: [String]] = [:]
    /// The checks each unit has beside its meaning.
    private var extraChecks: [String: [CheckKind]] = [:]
    private let progressURL = URL.applicationSupportDirectory.appending(path: "trainer-progress.json")

    init() {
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
    /// at every start of the app.
    func load(lang: ExplainLang) {
        // Settings can change while the loaded sets stay in memory.
        defer { if let data { progress.setLanguage(lang, data: data) } }
        guard data == nil, loadError == nil else { return }
        // The owner's own sets when the app was built with them: that file is kept out of the public repository.
        // Otherwise the demo set that ships with the code. Later the sets are to come from a server (public ones for
        // everyone, personal ones by a link with a key); the bundled file then stays as what the app starts with.
        guard let url = Bundle.main.url(forResource: "wortschatz", withExtension: "json")
            ?? Bundle.main.url(forResource: "wortschatz-demo", withExtension: "json") else {
            loadError = "wortschatz.json"
            return
        }
        do {
            let data = try TrainerData(contentsOf: url)
            func remember(_ node: TrainerNode) {
                unitIDs[node.id] = data.unitIDs(under: node)
                node.children.forEach(remember)
            }
            data.nodes.forEach(remember)
            self.data = data
            extraChecks = data.extraChecks
            // Words past their first day before a check of their own existed get it from tomorrow; a word whose
            // exercise the new file took away loses its check.
            let forgot = progress.forgetChecks(except: extraChecks)
            if progress.openChecks(extraChecks, now: Date()) || forgot { save() }
        } catch {
            loadError = "\(error)"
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

    func answer(_ session: inout TrainerSession, correct: Bool, confusedWith other: String? = nil) {
        session.answer(correct: correct, progress: &progress, now: Date(), confusedWith: other)
        // A word that has just passed its first day gets its other checks, due tomorrow.
        progress.openChecks(extraChecks, now: Date())
        save()
    }

    /// "My answer is right too": a typed answer the checker took as wrong counts as right. The session and the progress
    /// go back to where they stood before that answer (the feedback screen changes nothing in between), the answer
    /// counts again, as right, and the disagreement is kept in the progress.
    func overrule(_ session: inout TrainerSession, before: (session: TrainerSession, progress: TrainerProgress), unit: String, typed: String) {
        session = before.session
        progress = before.progress
        progress.recordDisagreement(unit, typed: typed, now: Date())
        answer(&session, correct: true)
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
