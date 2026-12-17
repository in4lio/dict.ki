import Foundation

// The word trainer: the owner's word sets, kept apart from the dictionary. The data comes from
// DictKI/Resources/wortschatz.json, which scripts/build-wortschatz.py writes. Nothing here touches the dictionary
// database or a language model.

// MARK: Data

/// A set, a group or a block. Blocks hold units; the levels above hold other nodes.
public struct TrainerNode: Codable, Identifiable, Sendable, Hashable {
    public let id: String
    public let de: String
    public let ru: String?
    public let en: String?
    public let children: [TrainerNode]
    public let units: [String]

    public func title(_ lang: ExplainLang) -> String? { lang == .ru ? ru : (en ?? ru) }
}

/// A wrong option of the second exercise: another unit, written in the form the sentence uses.
public struct WrongOption: Codable, Sendable, Hashable {
    public let unit: String
    public let text: String
}

/// One thing to learn: a word or a phrase with its meaning and one sentence.
public struct TrainerUnit: Codable, Identifiable, Sendable, Hashable {
    public let id: String
    /// The word as the set writes it: "aufgeben", "die Beziehung, -en", "bereuen + Akk.".
    public let de: String
    public let forms: String?
    /// Prepositions with their cases, for a word of the prepositions set.
    public let gov: String?
    /// The whole line of the word family, for a word of the prepositions set.
    public let line: String?
    public let ru: String
    public let en: String
    public let kind: String
    /// The sentence. Square brackets mark the word, curly braces the preposition with its case.
    public let sDe: String
    public let sRu: String
    public let sEn: String
    /// A very short sentence for translation into German; verbs only.
    public let shortRu: String?
    public let shortDe: String?
    /// Units of the same kind and topic; their meanings are the wrong options of the first exercise.
    public let near: [String]
    /// The right option of the second exercise: "gab auf (aufgeben)"; for a word of the prepositions set with its
    /// preposition, "führte zu (führen)", "das Gespräch über".
    public let answer: String
    public let wrong: [WrongOption]
    /// The preposition a word of the prepositions set takes in its sentence: "zu"; "mit … über" when there are two.
    public let prep: String?

    public func meaning(_ lang: ExplainLang) -> String { lang == .ru ? ru : en }
    public func translation(_ lang: ExplainLang) -> String { lang == .ru ? sRu : sEn }

    /// The word as a voice should read it: the dictionary form without the notation of the set.
    /// "Ansprüche (der Anspruch)" gives "der Anspruch"; "der Täter, – / die Täterin, -nen" gives "der Täter, die Täterin";
    /// "in der Lage sein, … zu" gives "in der Lage sein, zu".
    public var spoken: String {
        var text = answer
        if text.hasSuffix(")") {
            // "form (dictionary form)": take what the last pair of brackets holds; the form inside may have its own.
            var depth = 0
            var open = text.endIndex
            while open > text.startIndex {
                open = text.index(before: open)
                if text[open] == ")" { depth += 1 }
                if text[open] == "(" { depth -= 1; if depth == 0 { break } }
            }
            if depth == 0, open > text.startIndex {
                text = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
            }
        } else if let prep, text.hasSuffix(" " + prep) {
            // "das Gespräch über" names the word with its preposition only as an answer option
            text = String(text.dropLast(prep.count + 1))
        }
        return Spoken.text(text)
    }
}

public struct TrainerData: Sendable {
    public let nodes: [TrainerNode]
    public let units: [String: TrainerUnit]

    private struct File: Codable {
        let version: Int
        let nodes: [TrainerNode]
        let units: [TrainerUnit]
    }

    public init(contentsOf url: URL) throws {
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        nodes = file.nodes
        units = Dictionary(file.units.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The units below a node, in the order of the sets, each once.
    public func unitIDs(under node: TrainerNode) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        func walk(_ node: TrainerNode) {
            for id in node.units where units[id] != nil && seen.insert(id).inserted { result.append(id) }
            node.children.forEach(walk)
        }
        walk(node)
        return result
    }
}

// MARK: Marked text

/// A sentence with its marks taken apart: "[gab] es [auf]" becomes pieces the screen can highlight.
public struct MarkedText: Sendable, Equatable {
    public enum Mark: Sendable, Equatable { case none, word, government }
    public struct Piece: Sendable, Equatable {
        public let text: String
        public let mark: Mark
    }
    public let pieces: [Piece]

    public init(_ raw: String) {
        var pieces: [Piece] = []
        var current = ""
        var mark = Mark.none
        func flush() {
            if !current.isEmpty { pieces.append(Piece(text: current, mark: mark)) }
            current = ""
        }
        for character in raw {
            switch character {
            case "[": flush(); mark = .word
            case "{": flush(); mark = .government
            case "]", "}": flush(); mark = .none
            default: current.append(character)
            }
        }
        flush()
        self.pieces = pieces
    }

    public var plain: String { pieces.map(\.text).joined() }
    public var hasWord: Bool { pieces.contains { $0.mark == .word } }
}

// MARK: Progress

/// What the learner has done with one unit.
public struct UnitProgress: Codable, Sendable, Equatable {
    /// The unit was looked at in the viewing pass before learning. Looking does not move the schedule.
    public var seen = false
    /// 0: not started. 1: the first exercise is passed. 2 and up: the rungs of the ladder. `Ladder.learned`: learned.
    public var step = 0
    /// When the next exercise is due; nil for a learned unit. A unit not started has a date only after wrong answers.
    public var due: Date?
    public var answers = 0
    public var mistakes = 0

    public init() {}

    /// A saved file from a version that knew fewer fields still opens: a missing field takes its default.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        seen = try values.decodeIfPresent(Bool.self, forKey: .seen) ?? false
        step = try values.decodeIfPresent(Int.self, forKey: .step) ?? 0
        due = try values.decodeIfPresent(Date.self, forKey: .due)
        answers = try values.decodeIfPresent(Int.self, forKey: .answers) ?? 0
        mistakes = try values.decodeIfPresent(Int.self, forKey: .mistakes) ?? 0
    }

    public enum State: Sendable, Equatable { case fresh, learning, learned }
    public var state: State { step == 0 ? .fresh : (step >= Ladder.learned ? .learned : .learning) }
}

public enum ExerciseKind: String, Sendable, Codable {
    /// A German sentence with the word marked: choose its meaning.
    case meaning
    /// A sentence in the learner's language with the word marked: choose the German word.
    case word
}

/// The schedule of one unit: two exercises on the first day, then repetitions after 1, 3, 7, 14 and 30 days.
public enum Ladder {
    public static let days = [1, 3, 7, 14, 30]
    /// The step of a unit that passed the last repetition.
    public static let learned = days.count + 2

    /// The two exercises take turns, starting with the meaning.
    public static func exercise(atStep step: Int) -> ExerciseKind { step % 2 == 0 ? .meaning : .word }

    /// The ladder counts calendar days: a unit answered late in the evening is due from the start of its day,
    /// not from the same hour.
    static func due(afterReaching step: Int, now: Date) -> Date? {
        if step <= 0 || step >= learned { return nil }
        if step == 1 { return now }
        return Calendar.current.date(byAdding: .day, value: days[step - 2], to: Calendar.current.startOfDay(for: now))
    }
}

public struct NodeCounts: Sendable, Equatable {
    public var total: Int
    /// Not started.
    public var fresh: Int
    public var learning: Int
    public var learned: Int
    /// Started, and the next exercise is due now.
    public var due: Int
    public var started: Int { learning + learned }

    public init(total: Int = 0, fresh: Int = 0, learning: Int = 0, learned: Int = 0, due: Int = 0) {
        self.total = total
        self.fresh = fresh
        self.learning = learning
        self.learned = learned
        self.due = due
    }
}

/// The learner's progress over all units. A value type: the app saves it after every change.
public struct TrainerProgress: Codable, Sendable, Equatable {
    public private(set) var units: [String: UnitProgress] = [:]

    public init() {}

    public subscript(id: String) -> UnitProgress { units[id] ?? UnitProgress() }

    public mutating func markSeen(_ id: String) {
        var p = self[id]
        p.seen = true
        units[id] = p
    }

    /// "I already know this": the unit is learned for good and the trainer leaves it alone. Until 15 December 2026 it
    /// came back for a check after a week; the owner chose the plain rule, because the mark can be taken back
    /// (`reset`), which makes the unit new again.
    public mutating func markKnown(_ id: String) {
        var p = self[id]
        p.seen = true
        p.step = Ladder.learned
        p.due = nil
        units[id] = p
    }

    /// The earliest date after `now` on which one of these units has something to do: a repetition, or a new unit
    /// that was put off after wrong answers. nil when nothing is scheduled.
    public func nextDue(among ids: [String], after now: Date) -> Date? {
        ids.compactMap { id -> Date? in
            let p = self[id]
            guard p.step < Ladder.learned, let due = p.due, due > now else { return nil }
            return due
        }.min()
    }

    /// Records an answer. A right answer moves the unit one step up; a wrong one moves it one step back and makes it
    /// due at once, so the session can bring it back.
    /// `returned`: the unit came back after a mistake in the same session. The learner has just seen the answer, so a
    /// right answer keeps the step the mistake left and only sets its date. A unit still on the two exercises of the
    /// first day moves on as usual.
    public mutating func record(_ id: String, correct: Bool, now: Date, returned: Bool = false) {
        var p = self[id]
        p.seen = true
        p.answers += 1
        if correct {
            if !(returned && p.step >= 2) { p.step = min(p.step + 1, Ladder.learned) }
            p.due = Ladder.due(afterReaching: p.step, now: now)
        } else {
            p.mistakes += 1
            p.step = p.step <= 1 ? p.step : p.step - 1
            p.due = now
        }
        units[id] = p
    }

    /// Forgets everything saved about these units: they are new again, and the viewing pass shows them again.
    public mutating func reset(_ ids: [String]) {
        for id in ids { units[id] = nil }
    }

    /// How many of these units have anything saved: viewed, started or learned.
    public func saved(among ids: [String]) -> Int {
        ids.count { units[$0] != nil }
    }

    /// Puts off a unit the session will not bring back today.
    public mutating func postpone(_ id: String, now: Date) {
        var p = self[id]
        p.due = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))
        units[id] = p
    }

    public func isDue(_ id: String, now: Date) -> Bool {
        let p = self[id]
        guard p.step >= 1, let due = p.due else { return false }
        return due <= now
    }

    public func counts(_ ids: [String], now: Date) -> NodeCounts {
        var c = NodeCounts()
        for id in ids {
            let p = self[id]
            c.total += 1
            switch p.state {
            case .fresh: c.fresh += 1
            case .learning: c.learning += 1
            case .learned: c.learned += 1
            }
            if isDue(id, now: now) { c.due += 1 }
        }
        return c
    }
}

// MARK: Session

/// What a session will hold: the repetitions that are due, then some new units.
public struct TrainerPlan: Sendable, Equatable, Identifiable {
    public let review: [String]
    public let fresh: [String]
    public var isEmpty: Bool { review.isEmpty && fresh.isEmpty }
    public var id: String { (review + ["|"] + fresh).joined(separator: ",") }

    public static let newUnitsPerSession = 7

    public init(review: [String], fresh: [String]) {
        self.review = review
        self.fresh = fresh
    }

    public init(ids: [String], progress: TrainerProgress, now: Date, newLimit: Int = TrainerPlan.newUnitsPerSession) {
        review = ids.filter { progress.isDue($0, now: now) }
            .sorted { (progress[$0].due ?? now) < (progress[$1].due ?? now) }
        // A new unit put off until tomorrow after wrong answers is not offered again today.
        fresh = Array(ids.filter { progress[$0].step == 0 && (progress[$0].due ?? now) <= now }.prefix(newLimit))
    }
}

/// What the study button of a set, group or block says: the button is the status, with no line under it.
public enum StudyState: Sendable, Equatable {
    /// Only new units wait.
    case learn
    /// Repetitions are due and new units wait; the session takes the repetitions first.
    case repeatAndLearn
    /// Only repetitions are due.
    case repeatOnly
    /// Nothing to do now; the date of the next repetition when one is scheduled.
    case pause(until: Date?)
    case allLearned

    public init(ids: [String], progress: TrainerProgress, now: Date) {
        let plan = TrainerPlan(ids: ids, progress: progress, now: now)
        switch (plan.review.isEmpty, plan.fresh.isEmpty) {
        case (false, false): self = .repeatAndLearn
        case (false, true): self = .repeatOnly
        case (true, false): self = .learn
        case (true, true):
            let counts = progress.counts(ids, now: now)
            self = counts.total > 0 && counts.learned == counts.total ? .allLearned : .pause(until: progress.nextDue(among: ids, after: now))
        }
    }
}

public struct Exercise: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let unit: TrainerUnit
    public let kind: ExerciseKind
    public let prompt: MarkedText
    public let options: [String]
    public let correct: Int

    /// Builds an exercise for a unit. The wrong options are drawn at random from the unit's prepared neighbours.
    public init<G: RandomNumberGenerator>(unit: TrainerUnit, kind: ExerciseKind, lang: ExplainLang, data: TrainerData, using generator: inout G) {
        let right: String
        var pool: [String]
        switch kind {
        case .meaning:
            prompt = MarkedText(unit.sDe)
            right = unit.meaning(lang)
            pool = unit.near.compactMap { data.units[$0]?.meaning(lang) }
        case .word:
            prompt = MarkedText(unit.translation(lang))
            right = unit.answer
            pool = unit.wrong.map(\.text)
        }
        var seen: Set<String> = [right]
        pool = pool.filter { seen.insert($0).inserted }.shuffled(using: &generator)
        var options = Array(pool.prefix(3))
        let place = Int.random(in: 0...options.count, using: &generator)
        options.insert(right, at: place)
        self.id = UUID()
        self.unit = unit
        self.kind = kind
        self.options = options
        self.correct = place
    }
}

/// The order of work in one session. It holds unit identifiers; which exercise a unit gets follows from its step,
/// except that a unit answered wrongly comes back with the exercise it failed.
public struct TrainerSession: Sendable, Equatable {
    /// A unit answered wrongly comes back this many times at most; after that it waits until tomorrow.
    public static let returnsPerUnit = 2
    /// A unit answered wrongly comes back after this many other units.
    public static let returnDistance = 3

    public private(set) var queue: [String]
    public private(set) var answered = 0
    public private(set) var mistakes = 0
    private var returns: [String: Int] = [:]
    /// The exercise each unit answered wrongly has to pass when it comes back.
    private var failed: [String: ExerciseKind] = [:]

    /// Repetitions come first, the one due longest at the front. New units follow in a random order: a block often
    /// lists its words alphabetically, and that order would hint at the answer.
    public init(plan: TrainerPlan) {
        queue = plan.review + plan.fresh.shuffled()
    }

    public var current: String? { queue.first }
    public var isFinished: Bool { queue.isEmpty }

    /// Which exercise a unit of this session gets now.
    public func exercise(for id: String, progress: TrainerProgress) -> ExerciseKind {
        failed[id] ?? Ladder.exercise(atStep: progress[id].step)
    }

    /// Records the answer to the current unit in the progress and decides when the unit comes again.
    public mutating func answer(correct: Bool, progress: inout TrainerProgress, now: Date) {
        guard let id = queue.first else { return }
        queue.removeFirst()
        answered += 1
        let kind = exercise(for: id, progress: progress)
        progress.record(id, correct: correct, now: now, returned: failed[id] != nil)
        if correct {
            failed[id] = nil
            // A new unit that passed the first exercise gets the second one later in the same session.
            if progress[id].step == 1 { queue.append(id) }
            return
        }
        mistakes += 1
        failed[id] = kind
        let count = (returns[id] ?? 0) + 1
        returns[id] = count
        if count <= Self.returnsPerUnit {
            queue.insert(id, at: min(Self.returnDistance, queue.count))
        } else {
            progress.postpone(id, now: now)
        }
    }
}
