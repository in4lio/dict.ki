import Foundation

// The word trainer: word sets, kept apart from the dictionary. The data comes from one file per set
// (TrainerSets.swift), which scripts/build-wortschatz.py writes. Nothing here touches the dictionary database or a
// language model.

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

/// Another unit's meaning or its German form as a wrong option.
public struct WrongOption: Codable, Sendable, Hashable {
    public let unit: String
    public let text: String
}

/// The missing word and alternatives a model checked as wrong in this sentence.
public struct GapOptions: Codable, Sendable, Hashable {
    public let right: String
    public let wrong: [String]
    /// Other prepositions of this word checked as wrong here. Keep them when sampling three options.
    public let siblings: [String]?
}

public struct CaseGap: Codable, Sendable, Hashable {
    public let sentence: String
    public let right: String
    public let wrong: [String]
}

public struct PrepQuestion: Codable, Sendable, Hashable {
    public let text: String
    public let answer: String
    public let right: String
    public let wrong: [String]
    public let followUp: String

    /// Save "darauf" or "auf ihn" for feedback so it cannot give the question word away.
    public var feedback: String {
        text.replacingOccurrences(of: TrainerUnit.blank, with: right) + " — " + followUp
    }
}

public struct RussianNote: Codable, Sendable, Hashable {
    public let ru: String
    public let en: String
}

/// Third person singular. Other readings of the verb must never turn up as mistakes.
public struct VerbTenses: Codable, Sendable, Hashable {
    public let present: String
    public let past: String
    public let perfect: String
    public let variants: [String]
    public let wrongPresent: [String]?
    public let wrongPast: [String]
    public let wrongPerfect: [String]
}

/// Keep repeated words as separate tiles. Drop the final punctuation so it cannot give away the last tile.
public struct PhraseTiles: Sendable, Equatable {
    public let words: [String]
    public let extras: [String]

    public init?(reference: String, extras: [String]) {
        var words = reference.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (2...8).contains(words.count), (1...2).contains(extras.count) else { return nil }
        words[words.count - 1] = Self.withoutEnding(words[words.count - 1])
        guard words.allSatisfy({ $0.contains(where: \.isLetter) }) else { return nil }
        var used = Set(words.map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() })
        for extra in extras {
            guard !extra.isEmpty, extra.allSatisfy(\.isLetter), used.insert(extra.lowercased()).inserted else { return nil }
        }
        self.words = words
        self.extras = extras
    }

    private static func withoutEnding(_ word: String) -> String {
        var word = word
        while word.last?.isPunctuation == true { word.removeLast() }
        return word
    }

    public func accepts(_ answer: [String]) -> Bool {
        guard answer.count == words.count, answer[0].lowercased() == words[0].lowercased() else { return false }
        var answer = answer
        answer[answer.count - 1] = Self.withoutEnding(answer[answer.count - 1])
        return answer.dropFirst() == words.dropFirst()
    }
}

/// A tile's position in the shuffled row distinguishes two copies of the same word.
public struct PhraseAnswer: Sendable, Equatable {
    public let tiles: [String]
    public let count: Int
    public private(set) var selected: [Int] = []

    public init(tiles: [String], count: Int) {
        self.tiles = tiles
        self.count = count
    }

    public var words: [String]? {
        selected.count == count ? selected.map { tiles[$0] } : nil
    }

    public mutating func add(_ index: Int) {
        guard selected.count < count, tiles.indices.contains(index), !selected.contains(index) else { return }
        selected.append(index)
    }

    public mutating func remove(_ index: Int) {
        selected.removeAll { $0 == index }
    }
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
    public let question: PrepQuestion?
    public let ruNote: RussianNote?
    public let ru: String
    public let en: String
    public let kind: String
    /// The base verb shared by words such as "schlafen" and "einschlafen".
    public let family: String?
    /// The sentence. Square brackets mark the word, curly braces the preposition with its case.
    public let sDe: String
    public let sRu: String
    public let sEn: String
    /// Older sets have the short sentence in Russian and German only.
    public let shortRu: String?
    public let shortDe: String?
    public let shortEn: String?
    public let phraseExtras: [String]?
    /// Units of the same kind and topic; their meanings are the wrong options of the first exercise.
    public let near: [String]
    /// The right option of the second exercise: "gab auf (aufgeben)"; for a word of the prepositions set with its
    /// preposition, "führte zu (führen)", "das Gespräch über".
    public let answer: String
    public let wrong: [WrongOption]
    /// The preposition a word of the prepositions set takes in its sentence: "zu"; "mit … über" when there are two.
    public let prep: String?
    /// For a word whose preposition is checked on its own: the options of that exercise. The first preposition of the
    /// sentence is the one left out.
    public let gap: GapOptions?
    /// The same check can also ask for the form after the preposition.
    public let caseGap: CaseGap?
    /// The verb of a set phrase, in the form used in the sentence.
    public let verbGap: GapOptions?
    public let tenses: VerbTenses?
    /// What the typed exercise checks against; nil for a unit whose second exercise stays a choice.
    public let typed: TypedReference?

    public func meaning(_ lang: ExplainLang) -> String { lang == .ru ? ru : en }

    public func shortTranslation(_ lang: ExplainLang) -> String? {
        guard let text = lang == .ru ? shortRu : shortEn, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    public var phrase: PhraseTiles? {
        guard let shortDe, shortTranslation(.ru) != nil, let phraseExtras else { return nil }
        return PhraseTiles(reference: shortDe, extras: phraseExtras)
    }

    /// The German sentence of the preposition exercise: the first preposition is left out, the article after it
    /// stays. "Der Unfall [führte] {zu einem} Stau." gives "Der Unfall [führte] ___ einem Stau."; a contracted "{zum}"
    /// goes as a whole, since the article is in it.
    public var gapped: String { Self.gapped(sDe) }

    public static func gapped(_ sentence: String) -> String {
        guard let open = sentence.firstIndex(of: "{"), let close = sentence[open...].firstIndex(of: "}") else { return sentence }
        let rest = sentence[sentence.index(after: open)..<close].split(separator: " ").dropFirst().joined(separator: " ")
        return String(sentence[..<open]) + blank + (rest.isEmpty ? "" : " " + rest) + String(sentence[sentence.index(after: close)...])
    }

    public var verbGapped: String {
        guard let verbGap else { return sDe }
        return Self.verbGapped(sDe, verb: verbGap.right)
    }

    /// The same form may occur elsewhere in the sentence. Only the marked phrase supplies the verb.
    public static func verbGapped(_ sentence: String, verb: String) -> String {
        for span in sentence.matches(of: #/\[([^\]]+)\]/#) {
            let words = span.1.split(whereSeparator: \.isWhitespace)
            guard let index = words.firstIndex(where: { $0 == verb }) else { continue }
            let before = words[..<index].joined(separator: " ")
            let after = words[(index + 1)...].joined(separator: " ")
            let gap = (before.isEmpty ? "" : "[\(before)] ") + blank + (after.isEmpty ? "" : " [\(after)]")
            return sentence.replacingCharacters(in: span.range, with: gap)
        }
        return sentence
    }

    /// What stands for the missing word.
    public static let blank = "___"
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

/// The units and tree of the sets the trainer shows, read from their files (`TrainerSetFile`, `TrainerLibrary`).
public struct TrainerData: Sendable {
    public let nodes: [TrainerNode]
    public let units: [String: TrainerUnit]

    init(nodes: [TrainerNode], units: [TrainerUnit]) {
        self.nodes = nodes
        self.units = Dictionary(units.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The checks each unit has beside its meaning. A unit missing here has only its meaning.
    public var extraChecks: [String: [CheckKind]] {
        var checks: [String: [CheckKind]] = [:]
        for unit in units.values {
            let kinds = CheckKind.allCases.filter { kind in
                switch kind {
                case .preposition: return unit.gap != nil
                case .verb: return unit.verbGap != nil
                case .form: return unit.tenses != nil
                case .phrase: return unit.phrase != nil
                case .question: return unit.question != nil
                }
            }
            if !kinds.isEmpty { checks[unit.id] = kinds }
        }
        return checks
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

/// A check of a unit beside its meaning, on a schedule of its own and with an exercise of its own (the plan of
/// 17 December 2026). It opens the day after the unit's first day. A new exercise that checks something of its own adds
/// a case here, named by the suffix its progress is saved under, and says which units have it in
/// `TrainerData.extraChecks`.
public enum CheckKind: String, CaseIterable, Sendable, Hashable {
    /// The preposition of a word of the prepositions set: "<unit>#prep".
    case preposition = "prep"
    case verb = "verb"
    case form = "form"
    case phrase = "phrase"
    case question = "question"

    /// The first exercise of this check.
    public var exercise: ExerciseKind {
        switch self {
        case .preposition: return .preposition
        case .verb: return .verbGap
        case .form: return .form
        case .phrase: return .phrase
        case .question: return .question
        }
    }
}

/// The identifier a check is saved and queued under. The meaning is checked under the unit's own identifier, so
/// progress saved before checks existed keeps its meaning; any other check is "<unit>#<kind>".
public enum Check {
    public static func id(_ unit: String, _ kind: CheckKind) -> String { unit + "#" + kind.rawValue }
    /// The kind of a check; nil for the meaning.
    public static func kind(_ check: String) -> CheckKind? {
        guard let hash = check.lastIndex(of: "#") else { return nil }
        return CheckKind(rawValue: String(check[check.index(after: hash)...]))
    }
    /// The unit a check belongs to.
    public static func unit(_ check: String) -> String {
        guard kind(check) != nil, let hash = check.lastIndex(of: "#") else { return check }
        return String(check[..<hash])
    }
    /// A check of something beside the meaning.
    public static func isExtra(_ check: String) -> Bool { kind(check) != nil }
    public static func preposition(_ unit: String) -> String { id(unit, .preposition) }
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
    public var reviews = 0
    public var recalledOnTime = 0
    // Closing a session after a mistake must not turn its immediate retry into another review.
    fileprivate var retryPending = false
    /// How often each other unit was chosen instead of this one.
    public var confusions: [String: Int] = [:]

    public init() {}

    /// A saved file from a version that knew fewer fields still opens: a missing field takes its default.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        seen = try values.decodeIfPresent(Bool.self, forKey: .seen) ?? false
        step = try values.decodeIfPresent(Int.self, forKey: .step) ?? 0
        due = try values.decodeIfPresent(Date.self, forKey: .due)
        answers = try values.decodeIfPresent(Int.self, forKey: .answers) ?? 0
        mistakes = try values.decodeIfPresent(Int.self, forKey: .mistakes) ?? 0
        reviews = try values.decodeIfPresent(Int.self, forKey: .reviews) ?? 0
        recalledOnTime = try values.decodeIfPresent(Int.self, forKey: .recalledOnTime) ?? 0
        retryPending = try values.decodeIfPresent(Bool.self, forKey: .retryPending) ?? false
        confusions = try values.decodeIfPresent([String: Int].self, forKey: .confusions) ?? [:]
    }

    public enum State: Sendable, Equatable { case fresh, learning, learned }
    public var state: State { step == 0 ? .fresh : (step >= Ladder.learned ? .learned : .learning) }
}

public enum ExerciseKind: String, Sendable, Codable {
    /// A German sentence with the word marked: choose its meaning.
    case meaning
    /// The same choice of meanings after hearing just the word.
    case listen
    /// A sentence in the learner's language with the word marked: choose the German word.
    case word
    /// A German sentence with the word's preposition left out: choose the preposition.
    case preposition
    /// Choose the form of the article or pronoun after the preposition.
    case prepositionCase
    /// Choose the missing verb of a set phrase.
    case verbGap
    /// An infinitive and its meaning: choose the form for "er".
    case form
    /// Put the words of the short German sentence in order.
    case phrase
    /// The second exercise from the first repetition on: type the German word instead of choosing it.
    case typed
    /// Choose "Worauf" for a thing or "Auf wen" for a person.
    case question
}

/// The parts of an answer whose mistakes the session summary counts (point 9 of the plan).
public enum MistakeKind: String, CaseIterable, Sendable {
    case article, preposition, grammaticalCase, umlaut, sich, verbForm
}

/// The schedule of one unit: two exercises on the first day, then repetitions after 1, 3, 7, 14 and 30 days.
public enum Ladder {
    public static let days = [1, 3, 7, 14, 30]
    /// The step of a unit that passed the last repetition.
    public static let learned = days.count + 2

    /// The two exercises take turns, starting with the meaning. `typed`: the unit can be typed; its second exercise is
    /// then typed from rung `typedFrom` on.
    public static func exercise(atStep step: Int, typed: Bool = false) -> ExerciseKind {
        if step == 4 || step == 6 { return .listen }
        if step % 2 == 0 { return .meaning }
        return typed && step >= typedFrom ? .typed : .word
    }

    /// The first day keeps the choice of four, and the word is typed from the first repetition on. Provisional
    /// (18 December 2026): the owner has not chosen the rung.
    public static let typedFrom = 2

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
    // Changing language hides untranslated exercises without discarding their ladders.
    private enum CodingKeys: CodingKey { case units, disagreements }
    private var hiddenChecks: Set<String> = []
    /// Checks of shown units whose exercise the shown file of their set does not have. They keep their ladders, which
    /// go on when the exercise comes back, but nothing schedules them meanwhile (`pauseChecks`).
    private var pausedChecks: Set<String> = []
    /// Typed answers the learner counted as right against the checker. Optional, so that progress saved before it
    /// existed still opens.
    public internal(set) var disagreements: [TypedDisagreement]?

    public init() {}

    public mutating func setLanguage(_ lang: ExplainLang, data: TrainerData) {
        hiddenChecks = Set(data.units.values.compactMap { unit in
            guard unit.phraseExtras != nil, unit.shortTranslation(lang) == nil else { return nil }
            return Check.id(unit.id, .phrase)
        })
    }

    public subscript(id: String) -> UnitProgress { units[id] ?? UnitProgress() }

    public mutating func markSeen(_ id: String) {
        var p = self[id]
        p.seen = true
        units[id] = p
    }

    /// "I already know this": the unit is learned for good and the trainer leaves it alone. Until 15 December 2026 it
    /// came back for a check after a week; the owner chose the plain rule, because the mark can be taken back
    /// (`reset`), which makes the unit new again.
    /// `also`: the unit's other checks; "I already know this" covers them too, and every check the unit already has,
    /// a paused one among them: another copy of the set must not bring it back unfinished.
    public mutating func markKnown(_ id: String, also kinds: [CheckKind] = []) {
        let saved = CheckKind.allCases.filter { units[Check.id(id, $0)] != nil }
        for check in [id] + Set(kinds + saved).map({ Check.id(id, $0) }) {
            var p = self[check]
            p.seen = true
            p.step = Ladder.learned
            p.due = nil
            units[check] = p
        }
    }

    /// Opens the other checks of these units once a unit has passed the two exercises of its first day: each is due
    /// from the start of the next day, not in the same session (the owner's choice of 17 December 2026 for the
    /// preposition). It starts on the first rung, as a unit does after its first exercise. A unit learned before the
    /// check existed opens it too, unless it was only switched to "I already know this" without answering, which covers
    /// all its checks. -> whether anything was opened.
    @discardableResult
    public mutating func openChecks(_ extra: [String: [CheckKind]], now: Date) -> Bool {
        var opened = false
        for (id, kinds) in extra {
            let meaning = self[id]
            guard meaning.step >= 2 else { continue }
            for kind in kinds where units[Check.id(id, kind)] == nil {
                var p = UnitProgress()
                p.seen = true
                if meaning.state == .learned && meaning.answers == 0 {
                    p.step = Ladder.learned
                } else {
                    p.step = 1
                    p.due = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))
                }
                units[Check.id(id, kind)] = p
                opened = true
            }
        }
        return opened
    }

    /// Pauses the checks of units that no longer have them: a file of a set can take an exercise away from a word. It
    /// deletes nothing. Another file of the set can bring the exercise back, and its ladder goes on where it stood: the
    /// trainer reads a set from whichever copy is newest, so a copy that is shown for a while must cost no progress.
    /// A unit that is not shown keeps all its checks as they are. Before 18 December 2026 such checks were deleted.
    /// `kept`: the checks each shown unit has; `shown`: whether a unit is in the sets the trainer shows.
    /// -> whether this changed which checks are paused.
    @discardableResult
    public mutating func pauseChecks(except kept: [String: [CheckKind]], shown: (String) -> Bool) -> Bool {
        let paused = Set(units.keys.filter { check in
            guard let kind = Check.kind(check), shown(Check.unit(check)) else { return false }
            return !(kept[Check.unit(check)] ?? []).contains(kind)
        })
        defer { pausedChecks = paused }
        return paused != pausedChecks
    }

    /// Whether a check counts now: not hidden by the language, not paused by the file of its set.
    private func isActive(_ check: String) -> Bool {
        !hiddenChecks.contains(check) && !pausedChecks.contains(check)
    }

    /// The checks of a unit that have a schedule: its meaning, and each other check once that is open.
    public func checks(of id: String) -> [String] {
        [id] + CheckKind.allCases.map { Check.id(id, $0) }.filter { units[$0] != nil && isActive($0) }
    }

    /// The state of a unit as a whole: new until its meaning is started, learned when every open check is learned.
    public func unitState(_ id: String) -> UnitProgress.State {
        let states = checks(of: id).map { self[$0].state }
        if states.first == .fresh { return .fresh }
        return states.allSatisfy { $0 == .learned } ? .learned : .learning
    }

    /// Whether any check of the unit is due.
    public func isUnitDue(_ id: String, now: Date) -> Bool {
        checks(of: id).contains { isDue($0, now: now) }
    }

    /// The earliest date among the unit's checks that are not learned.
    public func unitDue(_ id: String) -> Date? {
        checks(of: id).compactMap { self[$0].step < Ladder.learned ? self[$0].due : nil }.min()
    }

    /// The earliest date after `now` on which one of these units has something to do: a repetition, or a new unit
    /// that was put off after wrong answers. nil when nothing is scheduled.
    public func nextDue(among ids: [String], after now: Date) -> Date? {
        ids.flatMap(checks(of:)).compactMap { id -> Date? in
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
    public mutating func record(_ id: String, correct: Bool, now: Date, returned: Bool = false, confusedWith other: String? = nil) {
        var p = self[id]
        // Rung 1 can also be an extra check or a review that slipped back and was postponed.
        let review = p.step >= 2 || (p.step == 1 && (Check.isExtra(id) || p.reviews > 0))
        if review, !returned, !p.retryPending, let due = p.due, due <= now {
            p.reviews += 1
            if correct && Calendar.current.isDate(due, inSameDayAs: now) { p.recalledOnTime += 1 }
        }
        p.retryPending = !correct
        p.seen = true
        p.answers += 1
        if correct {
            if !(returned && p.step >= 2) { p.step = min(p.step + 1, Ladder.learned) }
            p.due = Ladder.due(afterReaching: p.step, now: now)
        } else {
            p.mistakes += 1
            if let other, other != id, !Check.isExtra(id) { p.confusions[other, default: 0] += 1 }
            p.step = p.step <= 1 ? p.step : p.step - 1
            p.due = now
        }
        units[id] = p
    }

    /// Forgets everything saved about these units, their other checks too: they are new again, and the viewing pass
    /// shows them again.
    public mutating func reset(_ ids: [String]) {
        for id in ids {
            units[id] = nil
            for kind in CheckKind.allCases { units[Check.id(id, kind)] = nil }
        }
        forgetDisagreements(ids)
    }

    public mutating func resetAll() {
        units.removeAll()
        disagreements = nil
    }

    /// How many of these units have anything saved: viewed, started or learned.
    public func saved(among ids: [String]) -> Int {
        ids.count { units[$0] != nil }
    }

    /// Puts off a unit the session will not bring back today.
    public mutating func postpone(_ id: String, now: Date) {
        var p = self[id]
        p.retryPending = false
        p.due = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))
        units[id] = p
    }

    public func isDue(_ id: String, now: Date) -> Bool {
        let p = self[id]
        guard p.step >= 1, let due = p.due else { return false }
        return due <= now
    }

    public var recalledOnTimePercent: Int? {
        var reviews = 0, right = 0
        for p in units.values {
            reviews += p.reviews
            right += p.recalledOnTime
        }
        guard reviews > 0 else { return nil }
        return Int((100 * Double(right) / Double(reviews)).rounded())
    }

    /// Count checks across sets, leaving out progress for words no longer in the file.
    public func dueCount(in data: TrainerData? = nil, now: Date) -> Int {
        units.keys.count { isDue($0, now: now) && isActive($0) && (data == nil || data?.units[Check.unit($0)] != nil) }
    }

    /// Counts units, not checks: a word due with its meaning and with its preposition is one word due.
    public func counts(_ ids: [String], now: Date) -> NodeCounts {
        var c = NodeCounts()
        for id in ids {
            c.total += 1
            switch unitState(id) {
            case .fresh: c.fresh += 1
            case .learning: c.learning += 1
            case .learned: c.learned += 1
            }
            if isUnitDue(id, now: now) { c.due += 1 }
        }
        return c
    }
}

// MARK: Session

/// What a session will hold: the repetitions that are due, then some new units.
public struct TrainerPlan: Sendable, Equatable, Identifiable {
    /// Checks, not units: a word can be due with its meaning and with its preposition.
    public let review: [String]
    public let fresh: [String]
    /// The trainer's first page counts words before the session limit.
    public let dueWords: Int
    public let newWordsPaused: Bool
    public var isEmpty: Bool { review.isEmpty && fresh.isEmpty }
    public var id: String { (review + ["|"] + fresh).joined(separator: ",") }

    public static let newUnitsPerSession = 7
    public static let reviewsPerSession = 40
    public static let pauseNewAt = 30
    /// Two checks of one word stand at least this many checks of other words apart, where the session has them. Side
    /// by side, the preposition exercise gave away the typed word, and its card the meaning (the owner, 18 December
    /// 2026).
    public static let wordGap = 5

    public init(review: [String], fresh: [String], dueAcrossSets: Int? = nil) {
        dueWords = Set(review.map(Check.unit)).count
        // Choose the oldest checks before reordering, so a newer check cannot displace an older one.
        let selected = review.prefix(Self.reviewsPerSession)
        var pending = Set(selected)
        var order: [String] = []
        for check in selected where pending.remove(check) != nil {
            // The meaning exercise would give away the answers to the word's other checks.
            if !Check.isExtra(check) {
                order += CheckKind.allCases.map { Check.id(check, $0) }.filter { pending.remove($0) != nil }
            }
            order.append(check)
        }
        self.review = Self.spread(order, gap: Self.wordGap)
        // A block with nothing due still lets the learner start new words on purpose.
        newWordsPaused = !review.isEmpty && !fresh.isEmpty && (dueAcrossSets ?? review.count) >= Self.pauseNewAt
        self.fresh = newWordsPaused ? [] : fresh
    }

    /// Keeps the order, except that a check whose word came up within the last `gap` checks waits for a check of
    /// another word. When every word left came up that recently, the one seen longest ago goes next. The checks of one
    /// word keep their own order, so the meaning still comes after the word's other checks.
    public static func spread(_ order: [String], gap: Int) -> [String] {
        var pending = order
        var result: [String] = []
        var seenAt: [String: Int] = [:]
        while !pending.isEmpty {
            let position = result.count
            // The first pending check of each word, in order.
            var words = Set<String>()
            let firsts = pending.indices.filter { words.insert(Check.unit(pending[$0])).inserted }
            let distance = { (index: Int) in seenAt[Check.unit(pending[index])].map { position - $0 } ?? Int.max }
            let index = firsts.first { distance($0) > gap }
                ?? firsts.max { distance($0) < distance($1) || (distance($0) == distance($1) && $0 > $1) }!
            let check = pending.remove(at: index)
            seenAt[Check.unit(check)] = position
            result.append(check)
        }
        return result
    }

    public init(ids: [String], progress: TrainerProgress, now: Date, newLimit: Int = TrainerPlan.newUnitsPerSession,
                data: TrainerData? = nil) {
        // On a tie take the other checks first, even if only one slot is left.
        let due = ids.flatMap { id in progress.checks(of: id).dropFirst() + [id] }
            .filter { progress.isDue($0, now: now) }
            .sorted { (progress[$0].due ?? now) < (progress[$1].due ?? now) }
        // Skip relatives before counting new words, so another word can take the place.
        var families = Set<String>()
        var fresh: [String] = []
        for id in ids {
            if fresh.count >= newLimit { break }
            guard progress[id].step == 0, (progress[id].due ?? now) <= now else { continue }
            if let family = data?.units[id]?.family, !families.insert(family).inserted { continue }
            fresh.append(id)
        }
        let total = due.isEmpty || fresh.isEmpty ? nil : progress.dueCount(in: data, now: now)
        self.init(review: due, fresh: fresh, dueAcrossSets: total)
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

    public init(ids: [String], progress: TrainerProgress, now: Date, plan: TrainerPlan? = nil) {
        let plan = plan ?? TrainerPlan(ids: ids, progress: progress, now: now)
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
    public private(set) var kind: ExerciseKind
    public private(set) var prompt: MarkedText
    /// The choices, or all the shuffled tiles for a phrase.
    public let options: [String]
    /// Index of the right choice. A phrase has no single right tile.
    public let correct: Int
    private var neighbours: [WrongOption] = []

    /// Switching the sound off mid-question keeps the choices in place.
    public func presented(muted: Bool, speechAvailable: Bool, voiceOver: Bool) -> Exercise {
        guard kind == .listen, muted || !speechAvailable || voiceOver || unit.spoken.isEmpty else { return self }
        var written = self
        written.kind = .meaning
        written.prompt = MarkedText(unit.sDe)
        return written
    }

    /// The first unit with a given text supplies that option when duplicates are dropped.
    public func confusedUnit(at index: Int) -> String? {
        guard index != correct, options.indices.contains(index) else { return nil }
        return neighbours.first { $0.text == options[index] }?.unit
    }

    /// What a wrong answer got wrong, for the session summary: the parts of German grammar one can work on. A meaning
    /// or a word that was not recalled is no such part and gives nothing.
    public func mistakes(typed: TypedResult? = nil) -> [MistakeKind] {
        switch kind {
        case .typed:
            guard let typed else { return [] }
            return typed.wrong.compactMap { part in
                switch part {
                case .article: return .article
                case .sich: return .sich
                case .preposition: return .preposition
                case .word: return typed.spelling == .umlaut ? .umlaut : nil
                }
            }
        case .preposition: return [.preposition]
        case .prepositionCase: return [.grammaticalCase]
        case .form: return [.verbForm]
        default: return []
        }
    }

    public func feedbackNote(correct: Bool) -> RussianNote? {
        guard !correct, kind == .preposition || kind == .prepositionCase || kind == .question else { return nil }
        return unit.ruNote
    }

    /// Builds an exercise for a unit. The wrong options are drawn at random from the unit's prepared neighbours.
    public init<G: RandomNumberGenerator>(unit: TrainerUnit, kind: ExerciseKind, lang: ExplainLang, data: TrainerData,
                                          step: Int = 1, using generator: inout G) {
        self.id = UUID()
        self.unit = unit
        self.kind = kind
        let right: String
        var pool: [String]
        switch kind {
        case .meaning, .listen:
            prompt = MarkedText(kind == .listen ? "" : unit.sDe)
            right = unit.meaning(lang)
            neighbours = unit.near.compactMap { id in
                data.units[id].map { WrongOption(unit: id, text: $0.meaning(lang)) }
            }
            pool = neighbours.map(\.text)
        case .word:
            prompt = MarkedText(unit.translation(lang))
            right = unit.answer
            neighbours = unit.wrong
            pool = neighbours.map(\.text)
        case .preposition:
            prompt = MarkedText(unit.gapped)
            right = unit.gap?.right ?? ""
            pool = unit.gap?.wrong ?? []
            if pool.count > 3, let siblings = unit.gap?.siblings {
                let keep = pool.filter { siblings.contains($0) }
                let rest = pool.filter { !siblings.contains($0) }.shuffled(using: &generator)
                pool = Array((keep + rest).prefix(3))
            }
        case .prepositionCase:
            prompt = MarkedText(unit.caseGap?.sentence ?? unit.sDe)
            right = unit.caseGap?.right ?? ""
            pool = unit.caseGap?.wrong ?? []
        case .verbGap:
            prompt = MarkedText(unit.verbGapped)
            right = unit.verbGap?.right ?? ""
            pool = unit.verbGap?.wrong ?? []
        case .form:
            // A preview before the check opens asks the same tense as the first rung.
            let tense: String
            if step > 0, step.isMultiple(of: 2) {
                tense = "Perfekt"
                right = unit.tenses?.perfect ?? ""
                pool = unit.tenses?.wrongPerfect ?? []
            } else if let tenses = unit.tenses, let wrong = tenses.wrongPresent {
                tense = "Präsens"
                right = tenses.present
                pool = wrong
            } else {
                tense = "Präteritum"
                right = unit.tenses?.past ?? ""
                pool = unit.tenses?.wrongPast ?? []
            }
            prompt = MarkedText("\(unit.spoken) → er … (\(tense))")
        case .phrase:
            prompt = MarkedText(unit.shortTranslation(lang) ?? "")
            let phrase = unit.phrase
            options = ((phrase?.words ?? []) + (phrase?.extras ?? [])).shuffled(using: &generator)
            correct = -1
            return
        case .typed:
            // Nothing to choose from: the one option is the answer the feedback shows.
            prompt = MarkedText(unit.translation(lang))
            right = unit.typed?.text ?? unit.answer
            pool = []
        case .question:
            prompt = MarkedText(unit.question.map { $0.text + " — " + $0.answer } ?? "")
            right = unit.question?.right ?? ""
            pool = unit.question?.wrong ?? []
        }
        var seen: Set<String> = [right]
        pool = pool.filter { seen.insert($0).inserted }.shuffled(using: &generator)
        var options = Array(pool.prefix(3))
        let place = Int.random(in: 0...options.count, using: &generator)
        options.insert(right, at: place)
        self.options = options
        self.correct = place
    }
}

/// The order of work in one session. It holds checks (`Check`): a unit's own identifier for its meaning,
/// "<unit>#prep" for its preposition and "<unit>#form" for its verb forms.
public struct TrainerSession: Sendable, Equatable {
    /// A unit answered wrongly comes back this many times at most; after that it waits until tomorrow.
    public static let returnsPerUnit = 2
    /// A unit answered wrongly comes back after this many other units.
    public static let returnDistance = 3

    public private(set) var queue: [String]
    public private(set) var answered = 0
    public private(set) var mistakes = 0
    private var attempted: Set<String> = []
    private var missedUnits: [String] = []
    private var returns: [String: Int] = [:]
    /// Keep the original step for a retry: stepping back would change the exercise or the tense.
    private var failed: [String: Int] = [:]
    /// The units whose second exercise is typed from the first repetition on (`TrainerData.typeable`).
    public var typeable: Set<String> = []

    /// Repetitions come first, the one due longest at the front. New units follow in a random order: a block often
    /// lists its words alphabetically, and that order would hint at the answer.
    public init(plan: TrainerPlan) {
        queue = plan.review + plan.fresh.shuffled()
    }

    public var current: String? { queue.first }
    public var isFinished: Bool { queue.isEmpty }

    /// Both first-day exercises belong to one check. Missing either puts the word on the list once.
    public var summary: (checks: Int, rightFirstTime: Int, missed: [String], more: Int) {
        let shown = Array(missedUnits.prefix(4))
        return (attempted.count, attempted.count - returns.count, shown, missedUnits.count - shown.count)
    }

    public func exerciseStep(for id: String, progress: TrainerProgress) -> Int {
        failed[id] ?? progress[id].step
    }

    /// Which exercise a check of this session gets now.
    public func exercise(for id: String, progress: TrainerProgress, hasCaseGap: Bool = false) -> ExerciseKind {
        let step = exerciseStep(for: id, progress: progress)
        if let kind = Check.kind(id) {
            if kind == .preposition, hasCaseGap, step > 0, step.isMultiple(of: 2) { return .prepositionCase }
            return kind.exercise
        }
        return Ladder.exercise(atStep: step, typed: typeable.contains(id))
    }

    /// Records the answer to the current unit in the progress and decides when the unit comes again.
    public mutating func answer(correct: Bool, progress: inout TrainerProgress, now: Date, confusedWith other: String? = nil) {
        guard let id = queue.first else { return }
        queue.removeFirst()
        answered += 1
        attempted.insert(id)
        let step = exerciseStep(for: id, progress: progress)
        progress.record(id, correct: correct, now: now, returned: failed[id] != nil, confusedWith: other)
        if correct {
            failed[id] = nil
            // A new unit that passed the first exercise gets the second one later in the same session.
            if progress[id].step == 1 { queue.append(id) }
            return
        }
        mistakes += 1
        let unit = Check.unit(id)
        if !missedUnits.contains(unit) { missedUnits.append(unit) }
        failed[id] = step
        let count = (returns[id] ?? 0) + 1
        returns[id] = count
        if count <= Self.returnsPerUnit {
            // Not right beside another check of the same word, whose card shows the answer: as far from it as the
            // session keeps two checks of one word, or at the end (the owner, 18 December 2026).
            let gap = TrainerPlan.wordGap
            let position = (min(Self.returnDistance, queue.count)...queue.count).first { p in
                !queue[max(0, p - gap)..<min(queue.count, p + gap)].contains { Check.unit($0) == unit }
            } ?? queue.count
            queue.insert(id, at: position)
        } else {
            progress.postpone(id, now: now)
        }
    }
}
