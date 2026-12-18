import Foundation

// The typed exercise (18 December 2026): from the first repetition on, the second exercise of a unit asks the learner
// to type the German word instead of choosing it among four, since recalling a word is harder than recognising it.
// What is typed is short, the dictionary form: a noun with its article, a verb with "sich" and, in the prepositions
// set, with its preposition. The answer is checked part by part, so the feedback can say which part was wrong.

/// What a typed answer is checked against: the dictionary form in parts. The build script writes it for every unit
/// that is short enough to type on a phone; a unit without it keeps the choice of four.
public struct TypedReference: Codable, Sendable, Hashable {
    public enum Reflexive: String, Codable, Sendable {
        /// "sich freuen": "sich" has to be typed.
        case required
        /// "(sich) entfernen": "sich" may be typed or left out.
        case optional
    }

    /// "der", "die" or "das" for a noun.
    public let article: String?
    public let sich: Reflexive?
    /// The word, or a short phrase: "Eindruck", "freuen", "nach dem Weg fragen".
    public let word: String
    /// The preposition a word of the prepositions set takes: "auf".
    public let prep: String?
    /// Frequent words of the dictionary one letter away from the word: typing one of them is another word, not a typo.
    public let near: [String]?
    /// A phrase keeps a separate list for each position. Older files use one list for the whole phrase.
    public let nearByWord: [[String]]?
    /// The words of a phrase typed only as they are, its articles, prepositions and pronouns, as the build script found
    /// them with the dictionary: "seit" in "seit Jahren arbeiten". Without it the checker goes by its own list.
    public let exact: [String]?

    public init(article: String? = nil, sich: Reflexive? = nil, word: String, prep: String? = nil, near: [String]? = nil,
                exact: [String]? = nil, nearByWord: [[String]]? = nil) {
        self.article = article
        self.sich = sich
        self.word = word
        self.prep = prep
        self.near = near
        self.nearByWord = nearByWord
        self.exact = exact
    }

    /// The answer as the feedback shows it: "der Eindruck", "sich freuen auf", "(sich) entfernen".
    public var text: String {
        [article, sich.map { $0 == .required ? "sich" : "(sich)" }, word, prep].compactMap { $0 }.joined(separator: " ")
    }

    /// The positions used by nearByWord. A sign before a preposition is inside the answer.
    public var words: [String] { TypedResult.tokens(word, final: prep == nil) }
}

/// A typed answer, checked against its reference. Letter case and extra spaces do not count, and "ae", "oe", "ue" and
/// "ss" stand for "ä", "ö", "ü" and "ß" everywhere. The article, "sich" and the preposition have to be right as they
/// are; the word may have one wrong letter, unless that letter is an umlaut or ß, the word is shorter than four
/// letters, the letter makes another frequent word, or the word is an article, a preposition or a pronoun of a phrase.
public struct TypedResult: Sendable, Equatable {
    public enum Part: String, Sendable, CaseIterable {
        case article, sich, word, preposition
    }

    /// How the typed word compares with the reference's.
    public enum Spelling: Sendable, Equatable {
        /// The same word.
        case exact
        /// One letter added, left out, replaced, or two neighbours swapped: accepted, with a remark.
        case typo
        /// An umlaut or ß missing, wrong or added: a mistake, not a typo ("schon" for "schön").
        case umlaut
        /// One letter off, but that makes another frequent word ("Kopf" for "Topf").
        case otherWord
        /// One letter off in a word shorter than four letters, where one letter often makes another word.
        case short
        /// One letter off in an article, a preposition or a pronoun of a phrase: "einem Antrag stellen" for "einen
        /// Antrag stellen" is a mistake of grammar, not a typo.
        case grammar
        /// Further off, or no word typed.
        case different
    }

    /// A part of the answer as it was typed.
    public struct Piece: Sendable, Equatable {
        public let text: String
        public let part: Part
        public let right: Bool

        public init(text: String, part: Part, right: Bool) {
            self.text = text
            self.part = part
            self.right = right
        }
    }

    /// The answer as typed, cut into its parts in the order of the reference. A part that was not typed has no piece.
    public let pieces: [Piece]
    /// The parts that make the answer wrong: typed wrongly, missing, or typed where the reference has none.
    public let wrong: [Part]
    public let spelling: Spelling
    /// A word the reference writes with a capital letter was typed with a small one: a remark, not a mistake.
    public let capital: Bool

    public var isRight: Bool { wrong.isEmpty }
    /// Right but for the article, which was not typed at all: "Eindruck" for "der Eindruck". The learner then chooses
    /// the article among der, die and das, and the answer is checked with it (the owner, 18 December 2026).
    public var lacksOnlyArticle: Bool { wrong == [.article] && piece(.article) == nil }
    public func piece(_ part: Part) -> Piece? { pieces.first { $0.part == part } }

    public init(checking typed: String, against reference: TypedReference) {
        // An answer far longer than the reference cannot be right, and comparing it letter by letter would cost time
        // and memory for nothing: a pasted page is simply wrong. First a limit in bytes, before anything is cut into
        // letters, since one letter can carry any number of combining marks; then one in letters, spaces aside.
        var rest = typed.utf8.count <= Self.maxBytes ? Self.tokens(typed) : []
        let length = rest.reduce(rest.count) { $0 + $1.count }
        guard typed.utf8.count <= Self.maxBytes, length <= reference.text.count * 2 + 16 else {
            pieces = [Piece(text: Self.clipped(typed), part: .word, right: false)]
            wrong = Part.allCases.filter { part in
                switch part {
                case .article: return reference.article != nil
                case .sich: return reference.sich == .required
                case .word: return true
                case .preposition: return reference.prep != nil
                }
            }
            spelling = .different
            capital = false
            return
        }
        let words = reference.words
        let wordCount = words.count
        var pieces: [Piece] = []
        var wrong = Set<Part>()

        // The article comes first: any form of one is taken for it, so that "den Eindruck" names the wrong article.
        if let first = rest.first?.lowercased() {
            if let article = reference.article {
                if Self.articles.contains(first) {
                    pieces.append(Piece(text: rest.removeFirst(), part: .article, right: first == article))
                }
            } else if ["der", "die", "das"].contains(first) && rest.count > wordCount {
                // "die pünktlich": an article where the reference has none
                pieces.append(Piece(text: rest.removeFirst(), part: .article, right: false))
            }
        }
        if (reference.article != nil && pieces.isEmpty) || pieces.first?.right == false { wrong.insert(.article) }

        // "sich", or another reflexive pronoun in its place, unless the phrase itself starts with that word.
        if reference.sich == .optional, rest.first?.lowercased() == "(sich)" {
            pieces.append(Piece(text: rest.removeFirst(), part: .sich, right: true))
        } else if let first = rest.first?.lowercased(), Self.reflexives.contains(first),
                  words.first?.lowercased() != first {
            let right = reference.sich != nil && first == "sich"
            pieces.append(Piece(text: rest.removeFirst(), part: .sich, right: right))
            if !right { wrong.insert(.sich) }
        } else if reference.sich == .required {
            wrong.insert(.sich)
        }

        // The preposition comes last: a word typed beyond the word itself is taken for it, whatever it is. So is the
        // right preposition when the word itself is missing ("sich auf"), so that the word is named as what is missing.
        var preposition: Piece?
        if let prep = reference.prep {
            if let last = rest.last,
               rest.count > wordCount || (Self.same(last, prep) && words.last.map { !Self.same($0, prep) } ?? true) {
                preposition = Piece(text: rest.removeLast(), part: .preposition, right: Self.same(last, prep))
            }
            if preposition?.right != true { wrong.insert(.preposition) }
        } else if rest.count > wordCount, let last = rest.last, Self.prepositions.contains(where: { Self.same(last, $0) }) {
            // "umsteigen in": a preposition where the reference has none
            preposition = Piece(text: rest.removeLast(), part: .preposition, right: false)
            wrong.insert(.preposition)
        }

        let (spelling, capital) = Self.spelling(of: rest, as: words, reference: reference)
        let wordRight = spelling == .exact || spelling == .typo
        if !rest.isEmpty { pieces.append(Piece(text: rest.joined(separator: " "), part: .word, right: wordRight)) }
        if !wordRight { wrong.insert(.word) }
        if let preposition { pieces.append(preposition) }

        self.pieces = pieces
        self.wrong = Part.allCases.filter { wrong.contains($0) }
        self.spelling = spelling
        self.capital = capital && wordRight
    }

    /// Words taken for an article: a wrong case or an indefinite article is a wrong article, not a part of the word.
    static let articles: Set<String> = ["der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "eines"]
    static let reflexives: Set<String> = ["sich", "mich", "dich", "uns", "euch", "mir", "dir"]
    static let prepositions: Set<String> = ["als", "an", "auf", "aus", "bei", "durch", "für", "gegen", "gegenüber", "hinter", "in",
                                            "mit", "nach", "neben", "ohne", "über", "um", "unter", "von", "vor", "wegen", "zu", "zwischen"]
    /// Words of a phrase that carry its grammar: one letter off in them is a mistake, not a typo. For a reference
    /// without `exact`. The build script keeps the same list, FUNCTION_WORDS, and its self-test compares the two; "sein"
    /// is left out, since it is the verb of many phrases.
    // function words: begin
    public static let grammatical: Set<String> = [
        "der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "eines",
        "kein", "keine", "keinen", "keinem", "keiner", "keines",
        "ab", "an", "auf", "aus", "außer", "außerhalb", "bei", "bis", "durch", "entlang", "für", "gegen", "gegenüber", "hinter",
        "in", "innerhalb", "mit", "nach", "neben", "ohne", "seit", "statt", "trotz", "über", "um", "unter", "von", "vor",
        "während", "wegen", "zu", "zwischen",
        "am", "ans", "aufs", "beim", "durchs", "fürs", "hinterm", "hinters", "im", "ins", "übers", "ums", "unterm", "unters",
        "vom", "vorm", "vors", "zum", "zur",
        "ich", "du", "er", "sie", "es", "wir", "ihr", "mich", "dich", "ihn", "uns", "euch", "mir", "dir", "ihm", "ihnen",
        "sich", "man",
        "meine", "meinen", "meinem", "meiner", "meines", "mein", "deine", "deinen", "deinem", "deiner", "deines", "dein",
        "seine", "seinen", "seinem", "seiner", "seines", "ihre", "ihren", "ihrem", "ihrer", "ihres",
        "unser", "unsere", "unseren", "unserem", "unserer", "unseres", "euer", "eure", "euren", "eurem", "eurer", "eures",
        "dieser", "diese", "diesen", "diesem", "dieses",
        "und", "oder", "aber", "dass", "ob", "wenn", "weil", "als", "wie", "denn", "sondern",
    ]
    // function words: end
    /// The most an answer may hold, in bytes: far more than any reference with spaces around it.
    public static let maxBytes = 1000

    /// Ignore punctuation only at the end of the answer, on both sides of the comparison.
    fileprivate static func tokens(_ text: String, final: Bool = true) -> [String] {
        var text = text[...]
        if final {
            while let last = text.last, last.isWhitespace || ".,;!?".contains(last) { text.removeLast() }
        }
        return text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Text as the feedback, VoiceOver and the saved disagreements keep it: a pasted page is cut to its start.
    public static func clipped(_ text: String, to scalars: Int = 80) -> String {
        var kept = String.UnicodeScalarView()
        var bytes = 0
        var space = false
        for scalar in text.unicodeScalars {
            bytes += scalar.utf8.count
            if bytes > maxBytes { return String(kept) + "…" }
            if scalar.properties.isWhitespace {
                space = !kept.isEmpty
                continue
            }
            if kept.count + (space ? 1 : 0) >= scalars { return String(kept) + "…" }
            if space { kept.append(" "); space = false }
            kept.append(scalar)
        }
        return String(kept)
    }
    /// The same word, but for letter case and "ae", "oe", "ue", "ss" for "ä", "ö", "ü", "ß": "fuer" is "für".
    static func same(_ typed: String, _ reference: String) -> Bool { distance(typed, to: reference).edits == 0 }

    /// Compares the typed words with the reference word by word: a phrase may have one typo in one of its words, not
    /// a word too many or too few.
    static func spelling(of typed: [String], as words: [String], reference: TypedReference) -> (Spelling, capital: Bool) {
        guard !typed.isEmpty, typed.count == words.count else { return (.different, false) }
        var typos: [Int] = []
        // The build lists occurrences in order. A pronoun and the final verb can both read "meinen".
        var exact = reference.exact?.map { $0.lowercased() }
        var umlaut = false
        var grammar = false
        var capital = false
        for index in words.indices {
            let mine = typed[index], theirs = words[index]
            let needsExact = exact.map { $0.first == theirs.lowercased() } ?? grammatical.contains(theirs.lowercased())
            if needsExact { exact?.removeFirst() }
            if theirs.first?.isUppercase == true && mine.first?.isLowercase == true { capital = true }
            let d = distance(mine, to: theirs)
            if d.edits == 0 { continue }
            if d.umlauts > 0 && d.edits <= 2 {
                umlaut = true
            } else if d.edits == 1 {
                typos.append(index)
                if words.count > 1 && needsExact { grammar = true }
            } else {
                return (.different, false)
            }
        }
        if umlaut { return (.umlaut, false) }
        guard let typo = typos.first else { return (.exact, capital) }
        if typos.count > 1 { return (.different, false) }
        if grammar { return (.grammar, false) }
        if words[typo].count < 4 { return (.short, false) }
        let near = reference.nearByWord.flatMap { $0.indices.contains(typo) ? $0[typo] : nil } ?? reference.near ?? []
        if near.contains(where: { distance(typed[typo], to: $0).edits == 0 }) { return (.otherWord, false) }
        return (.typo, capital)
    }

    /// The fewest edits that turn the typed word into the reference (a letter added, left out or replaced, two
    /// neighbours swapped), and the fewest of them that touch an umlaut or ß. "ae", "oe", "ue" and "ss" typed for an
    /// umlaut or ß of the reference are no edit. Letter case does not count. A digit, a sign or an emoji is never a
    /// typo: an edit may only bring in a letter, or replace or leave out a letter of the reference, whose hyphen stays.
    /// Words too far apart in length to be one or two edits away come back as three edits at once; only up to two
    /// matter to the checker.
    static func distance(_ typed: String, to reference: String) -> (edits: Int, umlauts: Int) {
        let t = Array(typed.lowercased()), r = Array(reference.lowercased())
        typealias Cost = (edits: Int, umlauts: Int)
        let far: Cost = (3, 0)
        let spelled = r.filter { spelledOut[$0] != nil }.count
        guard t.count <= r.count + spelled + 2, t.count + 2 >= r.count else { return far }
        let tLetter = t.map(isLetter), rLetter = r.map(isLetter)
        let none: Cost = (Int.max / 2, 0)
        // Three rolling rows: a swap of neighbours looks two rows back, a spelled-out umlaut one row back.
        var before = Array(repeating: none, count: t.count + 1)
        var previous = before
        var current = before
        for i in 0...r.count {
            for j in 0...t.count {
                if i == 0 && j == 0 { current[0] = (0, 0); continue }
                var best = none
                func consider(_ from: Cost, _ edits: Int, umlaut: Bool) {
                    let cost: Cost = (from.edits + edits, from.umlauts + (umlaut ? 1 : 0))
                    if cost.edits < best.edits || (cost.edits == best.edits && cost.umlauts < best.umlauts) { best = cost }
                }
                if i > 0 && j > 0 {
                    let same = r[i - 1] == t[j - 1]
                    if same || (tLetter[j - 1] && rLetter[i - 1]) {
                        consider(previous[j - 1], same ? 0 : 1, umlaut: !same && (isUmlaut(r[i - 1]) || isUmlaut(t[j - 1])))
                    }
                }
                if i > 0, j > 1, let spelled = spelledOut[r[i - 1]], t[j - 2] == spelled.0, t[j - 1] == spelled.1 {
                    consider(previous[j - 2], 0, umlaut: false)
                }
                if i > 0, rLetter[i - 1] { consider(previous[j], 1, umlaut: isUmlaut(r[i - 1])) }
                if j > 0, tLetter[j - 1] { consider(current[j - 1], 1, umlaut: isUmlaut(t[j - 1]) || spellsUmlaut(t, at: j - 1)) }
                if i > 1, j > 1, r[i - 1] == t[j - 2], r[i - 2] == t[j - 1], r[i - 1] != r[i - 2], rLetter[i - 1], rLetter[i - 2] {
                    consider(before[j - 2], 1, umlaut: isUmlaut(r[i - 1]) || isUmlaut(r[i - 2]))
                }
                current[j] = best
            }
            (before, previous, current) = (previous, current, before)
        }
        let result = previous[t.count]
        return result.edits > 2 ? far : result
    }

    private static let spelledOut: [Character: (Character, Character)] = ["ä": ("a", "e"), "ö": ("o", "e"), "ü": ("u", "e"), "ß": ("s", "s")]

    private static func isUmlaut(_ c: Character) -> Bool { "äöüß".contains(c) }

    /// One letter of an alphabet, checked on its Unicode scalars: not a digit, a sign or an emoji such as "🅰️", and not
    /// a letter with marks heaped on it. "ü" typed as "u" and a combining mark is one letter.
    private static func isLetter(_ c: Character) -> Bool {
        let scalars = String(c).precomposedStringWithCanonicalMapping.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter: return true
        default: return false
        }
    }

    /// An "e" added after "a", "o" or "u" spells an umlaut the reference does not have: "schoen" for "schon". Not
    /// after "eu", "au", "äu" or "qu", where "e" is a letter of its own: "neue", "blaue", "Quelle".
    private static func spellsUmlaut(_ t: [Character], at k: Int) -> Bool {
        guard t[k] == "e", k > 0, "aou".contains(t[k - 1]) else { return false }
        return k < 2 || !"eaäq".contains(t[k - 2])
    }
}

/// "My answer is right too": a typed answer the checker took as wrong and the learner counted as right. Kept in the
/// progress, so that the checker and the references can be looked at again.
public struct TypedDisagreement: Codable, Sendable, Equatable {
    public let unit: String
    public let typed: String
    public let date: Date

    public init(unit: String, typed: String, date: Date) {
        self.unit = unit
        self.typed = TypedResult.clipped(typed)
        self.date = date
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(unit: values.decode(String.self, forKey: .unit), typed: values.decode(String.self, forKey: .typed),
                      date: values.decode(Date.self, forKey: .date))
    }
}

extension TrainerProgress {
    public mutating func recordDisagreement(_ unit: String, typed: String, now: Date) {
        // a pasted page is kept as its start: the progress is written again after every answer
        disagreements = (disagreements ?? []) + [TypedDisagreement(unit: unit, typed: typed, date: now)]
    }

    /// A unit made new again takes its disagreements with it: they were about answers that no longer count.
    mutating func forgetDisagreements(_ ids: [String]) {
        let gone = Set(ids)
        let kept = (disagreements ?? []).filter { !gone.contains($0.unit) }
        disagreements = kept.isEmpty ? nil : kept
    }
}

/// An override after midnight still belongs to the day the learner answered.
public struct TypedSubmission: Sendable {
    private let session: TrainerSession
    private let progress: TrainerProgress
    private let typed: String
    public let date: Date

    public init(session: TrainerSession, progress: TrainerProgress, typed: String, date: Date) {
        self.session = session
        self.progress = progress
        self.typed = TypedResult.clipped(typed)
        self.date = date
    }

    public func overrule(_ session: inout TrainerSession, progress: inout TrainerProgress) {
        guard let id = self.session.current else { return }
        session = self.session
        progress = self.progress
        progress.recordDisagreement(Check.unit(id), typed: typed, now: date)
        session.answer(correct: true, progress: &progress, now: date)
    }
}

extension TrainerData {
    /// The units whose second exercise is typed from the first repetition on.
    public var typeable: Set<String> { Set(units.values.filter { $0.typed != nil }.map(\.id)) }
}
