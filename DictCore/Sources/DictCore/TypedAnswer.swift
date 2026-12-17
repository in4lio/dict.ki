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

    public init(article: String? = nil, sich: Reflexive? = nil, word: String, prep: String? = nil, near: [String]? = nil) {
        self.article = article
        self.sich = sich
        self.word = word
        self.prep = prep
        self.near = near
    }

    /// The answer as the feedback shows it: "der Eindruck", "sich freuen auf", "(sich) entfernen".
    public var text: String {
        [article, sich.map { $0 == .required ? "sich" : "(sich)" }, word, prep].compactMap { $0 }.joined(separator: " ")
    }
}

/// A typed answer, checked against its reference. Letter case and extra spaces do not count, and "ae", "oe", "ue" and
/// "ss" stand for "ä", "ö", "ü" and "ß". The article, "sich" and the preposition have to be right as they are; the
/// word may have one wrong letter, unless that letter is an umlaut or ß, the word is shorter than four letters, or the
/// wrong letter makes another frequent word.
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
    public func piece(_ part: Part) -> Piece? { pieces.first { $0.part == part } }

    public init(checking typed: String, against reference: TypedReference) {
        var rest = typed.split(whereSeparator: \.isWhitespace).map(String.init)
        // A full stop or comma at the end is not part of the answer.
        if let last = rest.last {
            let cut = last.trimmingCharacters(in: CharacterSet(charactersIn: ".,;!?"))
            if cut.isEmpty { rest.removeLast() } else { rest[rest.count - 1] = cut }
        }
        let wordCount = reference.word.split(separator: " ").count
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
        if let first = rest.first?.lowercased(), Self.reflexives.contains(first),
           reference.word.split(separator: " ").first?.lowercased() != first {
            let right = reference.sich != nil && first == "sich"
            pieces.append(Piece(text: rest.removeFirst(), part: .sich, right: right))
            if !right { wrong.insert(.sich) }
        } else if reference.sich == .required {
            wrong.insert(.sich)
        }

        // The preposition comes last: a word typed beyond the word itself is taken for it, whatever it is.
        var preposition: Piece?
        if let prep = reference.prep {
            if rest.count > wordCount, let last = rest.last {
                preposition = Piece(text: rest.removeLast(), part: .preposition, right: last.lowercased() == prep.lowercased())
            }
            if preposition?.right != true { wrong.insert(.preposition) }
        } else if rest.count > wordCount, let last = rest.last?.lowercased(), Self.prepositions.contains(last) {
            // "umsteigen in": a preposition where the reference has none
            preposition = Piece(text: rest.removeLast(), part: .preposition, right: false)
            wrong.insert(.preposition)
        }

        let (spelling, capital) = Self.spelling(of: rest, as: reference.word, near: reference.near ?? [])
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

    /// Compares the typed words with the reference word by word: a phrase may have one typo in one of its words, not
    /// a word too many or too few.
    static func spelling(of typed: [String], as reference: String, near: [String]) -> (Spelling, capital: Bool) {
        let words = reference.split(separator: " ").map(String.init)
        guard !typed.isEmpty, typed.count == words.count else { return (.different, false) }
        var typos: [(typed: String, reference: String)] = []
        var umlaut = false
        var capital = false
        for (mine, theirs) in zip(typed, words) {
            if theirs.first?.isUppercase == true && mine.first?.isLowercase == true { capital = true }
            let d = distance(mine, to: theirs)
            if d.edits == 0 { continue }
            if d.umlauts > 0 && d.edits <= 2 {
                umlaut = true
            } else if d.edits == 1 {
                typos.append((mine, theirs))
            } else {
                return (.different, false)
            }
        }
        if umlaut { return (.umlaut, false) }
        guard let typo = typos.first else { return (.exact, capital) }
        if typos.count > 1 { return (.different, false) }
        if typo.reference.count < 4 { return (.short, false) }
        if near.contains(where: { distance(typo.typed, to: $0).edits == 0 }) { return (.otherWord, false) }
        return (.typo, capital)
    }

    /// The fewest edits that turn the typed word into the reference (a letter added, left out or replaced, two
    /// neighbours swapped), and the fewest of them that touch an umlaut or ß. "ae", "oe", "ue" and "ss" typed for an
    /// umlaut or ß of the reference are no edit. Letter case does not count.
    static func distance(_ typed: String, to reference: String) -> (edits: Int, umlauts: Int) {
        let t = Array(typed.lowercased()), r = Array(reference.lowercased())
        typealias Cost = (edits: Int, umlauts: Int)
        let none: Cost = (Int.max / 2, 0)
        var d = Array(repeating: Array(repeating: none, count: t.count + 1), count: r.count + 1)
        d[0][0] = (0, 0)
        for i in 0...r.count {
            for j in 0...t.count where i > 0 || j > 0 {
                var best = none
                func consider(_ from: Cost, _ edits: Int, umlaut: Bool) {
                    let cost: Cost = (from.edits + edits, from.umlauts + (umlaut ? 1 : 0))
                    if cost.edits < best.edits || (cost.edits == best.edits && cost.umlauts < best.umlauts) { best = cost }
                }
                if i > 0 && j > 0 {
                    let same = r[i - 1] == t[j - 1]
                    consider(d[i - 1][j - 1], same ? 0 : 1, umlaut: !same && (isUmlaut(r[i - 1]) || isUmlaut(t[j - 1])))
                }
                if i > 0, j > 1, let spelled = spelledOut[r[i - 1]], t[j - 2] == spelled.0, t[j - 1] == spelled.1 {
                    consider(d[i - 1][j - 2], 0, umlaut: false)
                }
                if i > 0 { consider(d[i - 1][j], 1, umlaut: isUmlaut(r[i - 1])) }
                if j > 0 { consider(d[i][j - 1], 1, umlaut: isUmlaut(t[j - 1]) || spellsUmlaut(t, at: j - 1)) }
                if i > 1, j > 1, r[i - 1] == t[j - 2], r[i - 2] == t[j - 1], r[i - 1] != r[i - 2] {
                    consider(d[i - 2][j - 2], 1, umlaut: isUmlaut(r[i - 1]) || isUmlaut(r[i - 2]))
                }
                d[i][j] = best
            }
        }
        return d[r.count][t.count]
    }

    private static let spelledOut: [Character: (Character, Character)] = ["ä": ("a", "e"), "ö": ("o", "e"), "ü": ("u", "e"), "ß": ("s", "s")]

    private static func isUmlaut(_ c: Character) -> Bool { "äöüß".contains(c) }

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
        self.typed = typed
        self.date = date
    }
}

extension TrainerProgress {
    public mutating func recordDisagreement(_ unit: String, typed: String, now: Date) {
        disagreements = (disagreements ?? []) + [TypedDisagreement(unit: unit, typed: typed, date: now)]
    }
}

extension TrainerData {
    /// The units whose second exercise is typed from the first repetition on.
    public var typeable: Set<String> { Set(units.values.filter { $0.typed != nil }.map(\.id)) }
}
