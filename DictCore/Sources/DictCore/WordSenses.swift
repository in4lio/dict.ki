import Foundation

/// One word of a typed German sentence, as the card "Words" shows it.
public struct SentenceWord: Sendable, Equatable {
    /// The word as it was typed.
    public let token: String
    public let entry: Entry
    /// One meaning when the translation of the sentence pointed at it; otherwise the first meanings of the entry.
    public let meaning: String
    /// The translation pointed at this one meaning.
    public let narrowed: Bool
}

/// Chooses, for every word of a typed German sentence, the dictionary entry and the meaning it has in that sentence.
///
/// The owner asked on 15 December 2026 that the model choose the meanings, so that the card shows only the fitting
/// one. Small models are poor at picking from a list (see docs/decisions.md, the homonym experiment), so the model is
/// not asked a second question. Its translation of the sentence is the evidence: a meaning whose words appear in
/// the translation is the one meant. Every text shown still comes from the dictionary.
///
/// Two rules need no translation. A separable prefix at the end of a clause joins its verb ("rufe … an" is
/// "anrufen"). Where the learner writes nouns with a capital letter, the typed case decides between a noun and
/// another word with the same spelling ("morgen" is not "der Morgen").
public enum WordSenses {
    /// Prefixes that stand apart from their verb at the end of a clause, spelled as the search spells words
    /// (`Norm.de`: "zurück" is "zuruck" there).
    static let separablePrefixes: Set<String> = Set(separablePrefixList.map(Norm.de))
    static let separablePrefixList = [
        "ab", "an", "auf", "aus", "bei", "ein", "fest", "fort", "her", "heraus", "herein", "hin", "hinaus", "hinein", "los",
        "mit", "nach", "statt", "teil", "um", "vor", "vorbei", "weg", "weiter", "zu", "zurück", "zusammen", "durch", "frei",
        "hoch", "kennen", "wieder", "heim", "nieder", "entgegen", "gegenüber", "hinzu", "voraus", "vorher", "dar", "empor",
    ]

    /// Parts of speech whose words are shown with the dictionary's line as it is.
    static let functionWords: Set<String> = ["pron", "det", "prep", "conj", "particle"]

    /// Words that carry no meaning of their own in a gloss or a translation.
    static let stopWords: Set<String> = [
        "что", "как", "или", "это", "кто", "для", "при", "над", "под", "без", "его", "она", "они", "оно", "чем", "тот", "так",
        "the", "and", "for", "you", "sth", "etw", "that", "with", "from", "one",
    ]

    struct Token {
        let text: String
        let norm: String
        /// The clause ends after this word: it is the last one, or a comma or full stop follows it.
        let endsClause: Bool
        let capitalized: Bool
    }

    struct Option {
        let entry: Entry
        let meanings: [String]
        /// For a separable verb: the position of the prefix it was joined from, and the bare verb it was joined with.
        var prefixIndex: Int?
        var bareVerb: Int64?
    }

    static func tokens(_ sentence: String) -> [Token] {
        let raw = sentence.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let marks = CharacterSet(charactersIn: ",.;:!?…")
        let trim = CharacterSet.punctuationCharacters.union(.symbols)
        return raw.enumerated().compactMap { index, piece in
            let text = piece.trimmingCharacters(in: trim)
            guard !text.isEmpty else { return nil }
            let ends = index == raw.count - 1 || piece.unicodeScalars.last.map { marks.contains($0) } ?? false
            let capital = text.unicodeScalars.first.map { CharacterSet.uppercaseLetters.contains($0) } ?? false
            return Token(text: text, norm: Norm.de(text), endsClause: ends, capitalized: capital)
        }
    }

    /// The meanings of an entry in the learner's language, as the dictionary lists them.
    static func meanings(of entry: Entry, db: DictionaryDB, lang: ExplainLang) -> [String] {
        guard let line = db.displayGloss(entry, lang)?.text else { return [] }
        return line.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The dictionary entries a typed word can be, the likeliest first.
    /// The search folds umlauts, so "hält" also finds the particle "halt" and "schön" finds "schon". Here the word is
    /// read as it was typed: an entry that has exactly this spelling among its forms comes first. Among those, how
    /// common the word is decides, and being the dictionary form itself counts only a little: "blauen" is far more
    /// often a form of "blau" than the rare verb "blauen".
    static func options(for token: Token, db: DictionaryDB, lang: ExplainLang) -> [Option] {
        let typed = token.text.lowercased()
        var ranks: [Int64: Double] = [:]
        var entries: [Entry] = []
        for hit in db.formHits(norm: token.norm, limit: 24) {
            guard let e = db.entry(id: hit.entryID) else { continue }
            // A pronoun or article form with an entry of its own is shown as that entry: "dich" is "dich", not "du",
            // and "ihn" is not one of the forms listed under "sie".
            // The forms of the article "ein" have entries as pronouns ("einer": someone); before a noun, which is
            // where a sentence has them, they are the article.
            let ownEntry = e.lemma.lowercased() == typed && !["eine", "einen", "einem", "einer", "eines"].contains(typed)
            let rank = Retriever.freqBonus(rank: e.freqRank) + (e.en == nil && e.ru == nil ? -6 : 0)
                + (hit.form.lowercased() == typed ? 12 : 0) + (ownEntry ? (Retriever.closedClass.contains(e.pos) ? 10 : 1) : 0)
            if let old = ranks[e.id] {
                ranks[e.id] = max(old, rank)
            } else {
                ranks[e.id] = rank
                entries.append(e)
            }
        }
        // Words that share spelling and part of speech (die Bank: a bench, a bank) all stay: they are what the
        // translation has to tell apart.
        return entries.sorted { (ranks[$0.id] ?? 0) > (ranks[$1.id] ?? 0) }
            .prefix(6)
            .map { Option(entry: $0, meanings: meanings(of: $0, db: db, lang: lang)) }
    }

    /// Which genders a noun can have after an article or a word declined like one, the likelier first: "der See" is
    /// far more often the masculine lake in the nominative than the feminine sea in the dative.
    static let genderAfter: [String: [String]] = {
        var table: [String: [String]] = [
            "der": ["m", "f"], "die": ["f", "pl"], "das": ["n"], "den": ["m"], "dem": ["m", "n"], "des": ["m", "n"],
            "im": ["m", "n"], "am": ["m", "n"], "vom": ["m", "n"], "zum": ["m", "n"], "beim": ["m", "n"], "zur": ["f"],
            "ins": ["n"], "ans": ["n"], "aufs": ["n"], "fürs": ["n"],
        ]
        let endings: [(String, [String])] = [("", ["m", "n"]), ("e", ["f", "pl"]), ("en", ["m"]), ("em", ["m", "n"]), ("er", ["f"]), ("es", ["m", "n"])]
        for stem in ["ein", "kein", "mein", "dein", "sein", "ihr", "unser"] {
            for (ending, genders) in endings { table[Norm.de(stem + ending)] = genders }
        }
        for stem in ["dies", "jed", "welch"] {
            table[stem + "er"] = ["m", "f"]; table[stem + "e"] = ["f", "pl"]; table[stem + "es"] = ["n", "m"]
            table[stem + "en"] = ["m"]; table[stem + "em"] = ["m", "n"]
        }
        return table
    }()

    /// The words of a German sentence, each with its entry and meaning. `translation` is what the model wrote for
    /// the whole sentence, in the learner's language; without it nothing is narrowed to one meaning.
    public static func words(in sentence: String, translation: String?, db: DictionaryDB, lang: ExplainLang) -> [SentenceWord] {
        let used = Array(tokens(sentence).prefix(10))
        var options = used.map { $0.norm.count >= 2 ? options(for: $0, db: db, lang: lang) : [] }

        // Does this learner write capital letters? The keyboard adds none in this app, so one capital says so.
        let usesCapitals = used.contains { $0.capitalized }
        /// The entry a word is taken for before any translation is looked at. A joined separable verb leads. Where
        /// capitals are written, a lower-case word inside the sentence is no noun, and a capital one is.
        func lead(_ i: Int) -> Int {
            if options[i][0].prefixIndex != nil { return 0 }
            if usesCapitals, i > 0, let k = options[i].firstIndex(where: { ($0.entry.pos == "noun") == used[i].capitalized }) { return k }
            return 0
        }

        // A separable prefix at the end of a clause joins the first verb of that clause ("rufe … an" is "anrufen").
        var clauseStart = 0
        for j in used.indices {
            defer { if used[j].endsClause { clauseStart = j + 1 } }
            guard used[j].endsClause, j > clauseStart, separablePrefixes.contains(used[j].norm) else { continue }
            guard let i = (clauseStart..<j).first(where: { !options[$0].isEmpty && options[$0][lead($0)].entry.pos == "verb" }) else { continue }
            let verb = options[i][lead(i)].entry
            let joined = Norm.de(used[j].norm + verb.lemma)
            if let found = db.formHits(norm: joined, limit: 8).compactMap({ db.entry(id: $0.entryID) }).first(where: { $0.pos == "verb" && Norm.de($0.lemma) == joined }) {
                options[i].insert(Option(entry: found, meanings: meanings(of: found, db: db, lang: lang), prefixIndex: j, bareVerb: verb.id), at: 0)
            }
        }

        /// The genders the article before a noun allows; an adjective may stand between them ("einen blauen Mantel").
        func genders(before i: Int) -> [String]? {
            guard i > 0 else { return nil }
            if let found = genderAfter[used[i - 1].norm] { return found }
            guard i > 1, !options[i - 1].isEmpty, options[i - 1][lead(i - 1)].entry.pos == "adj" else { return nil }
            return genderAfter[used[i - 2].norm]
        }
        /// What the article adds for a noun of a fitting gender. It only tells nouns apart: where the word is not
        /// taken for a noun in the first place, the article decides nothing.
        func articleBonus(_ option: Option, _ i: Int) -> Double {
            guard options[i][lead(i)].entry.pos == "noun", option.entry.pos == "noun", let gender = option.entry.gender,
                  let allowed = genders(before: i) else { return 0 }
            // A noun may have two genders ("der/das Kiefer" is stored as "m/n"): the better placed one counts.
            guard let place = gender.components(separatedBy: "/").compactMap({ allowed.firstIndex(of: $0) }).min() else { return 0 }
            return place == 0 ? 0.1 : 0.06
        }

        let evidence = translation.map { contentWords(translationOnly($0, of: sentence, lang: lang)) } ?? []
        var consumed = Set<Int>()
        var rows: [(index: Int, word: SentenceWord)] = []
        for i in used.indices where !options[i].isEmpty {
            // The translation chooses a meaning, and it chooses among words that share spelling and part of speech
            // with the word taken (die Bank: a bench, a bank), or between a joined verb and its bare verb. It does
            // not turn the word into another one: measured on 16 December 2026, letting it do so made "Miete" the
            // verb "mieten" and "blauen" the rare verb "blauen" instead of "blau".
            let taken = options[i][lead(i)]
            // Articles, pronouns, prepositions and conjunctions are not narrowed: their translations are short words
            // that turn up in any sentence ("этот" for "der" because "dieser" stood beside it).
            let pool = Self.functionWords.contains(taken.entry.pos) ? [] : options[i].filter { option in
                option.entry.id == taken.entry.id || option.entry.id == taken.bareVerb
                    || (option.entry.lemma == taken.entry.lemma && option.entry.pos == taken.entry.pos)
            }
            var best: (option: Option, meaning: String, score: Double)?
            var rival = 0.0
            for option in pool {
                // A joined separable verb wins a tie with its bare verb, and a noun that fits the article wins a tie
                // with a noun that does not.
                let bonus = (option.prefixIndex != nil ? 0.05 : 0) + articleBonus(option, i)
                for meaning in option.meanings {
                    let evidenceScore = Self.score(meaning: meaning, in: evidence)
                    guard evidenceScore >= 0.3 else { continue }
                    let score = evidenceScore + bonus
                    if let b = best {
                        if score > b.score {
                            if b.meaning != meaning { rival = max(rival, b.score) }
                            best = (option, meaning, score)
                        } else if b.meaning != meaning {
                            rival = max(rival, score)
                        }
                    } else {
                        best = (option, meaning, score)
                    }
                }
            }
            let chosen: Option
            let meaning: String
            let narrowed: Bool
            if let best, best.score - rival >= 0.08 {
                (chosen, meaning, narrowed) = (best.option, best.meaning, true)
            } else {
                // The translation does not decide: the entry the word was taken for stands, and among nouns with
                // this spelling the one that fits the article.
                var fallback = options[i][lead(i)]
                if fallback.entry.pos == "noun" {
                    let same = options[i].filter { $0.entry.pos == "noun" && $0.entry.lemma == fallback.entry.lemma }
                    if let fitting = same.max(by: { articleBonus($0, i) < articleBonus($1, i) }), articleBonus(fitting, i) > articleBonus(fallback, i) {
                        fallback = fitting
                    }
                }
                chosen = fallback
                meaning = chosen.meanings.isEmpty ? "—" : chosen.meanings.prefix(3).joined(separator: "; ")
                narrowed = false
            }
            if let prefix = chosen.prefixIndex { consumed.insert(prefix) }
            rows.append((i, SentenceWord(token: used[i].text, entry: chosen.entry, meaning: meaning, narrowed: narrowed)))
        }
        return rows.filter { !consumed.contains($0.index) }.map(\.word)
    }

    // MARK: Matching a meaning against the translation

    /// The translation without what the model adds to it. The model is told to put the translation on the first line
    /// and a note after it, and it often puts the note on the same line; when one sentence was typed, the first
    /// sentence of the answer is the translation.
    /// Some models repeat the German sentence before they translate it. For a Russian translation everything before
    /// the first Cyrillic letter is dropped; for an English one, a line that is the typed sentence itself.
    static func translationOnly(_ answer: String, of sentence: String, lang: ExplainLang) -> String {
        var answer = answer
        if lang == .ru {
            let cyrillic = CharacterSet(charactersIn: "\u{0400}"..."\u{04FF}")
            guard let start = answer.unicodeScalars.firstIndex(where: { cyrillic.contains($0) }) else { return "" }
            answer = String(answer.unicodeScalars[start...])
        }
        func bare(_ s: String) -> String { s.lowercased().filter { $0.isLetter } }
        let line = answer.components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty && bare($0) != bare(sentence) } ?? ""
        let ends = CharacterSet(charactersIn: ".!?")
        let inner = sentence.trimmingCharacters(in: .whitespaces).dropLast().unicodeScalars.filter { ends.contains($0) }.count
        guard inner == 0, let stop = line.unicodeScalars.firstIndex(where: { ends.contains($0) }) else { return line }
        return String(line.unicodeScalars[..<stop])
    }

    /// The words of a text that carry meaning: lower case, letters only, three letters or more.
    static func contentWords(_ text: String) -> [String] {
        // What stands in brackets in a gloss is a note, not a translation.
        let plain = text.replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
        return plain.lowercased().replacingOccurrences(of: "ё", with: "е")
            .components(separatedBy: CharacterSet.letters.inverted.subtracting(CharacterSet(charactersIn: "-")))
            // "что-либо", "кого-л.", "sth", "sb" stand for the object of a verb, not for a meaning.
            .filter { word in !word.contains("-либо") && !word.hasSuffix("-л") && !word.contains("-нибудь") }
            .flatMap { $0.components(separatedBy: "-") }
            .filter { $0.count >= 3 && !stopWords.contains($0) }
    }

    /// Endings of Russian and English words, the longest first. One of them is taken off a word before it is
    /// compared, so that "синее" and "синий", "налоги" and "налог" come out as the same word.
    static let endings: [String] = [
        "иями", "ями", "ами", "ыми", "ими", "ого", "его", "ому", "ему", "ешь", "ишь", "ете", "ите", "ing",
        "ый", "ий", "ой", "ая", "яя", "ое", "ее", "ые", "ие", "ым", "им", "ую", "юю", "ых", "их", "ом", "ем", "ей", "ам", "ям",
        "ах", "ях", "ов", "ев", "ть", "ти", "чь", "ет", "ут", "ют", "ит", "ат", "ят", "ла", "ло", "ли", "ed", "es",
        "а", "я", "о", "е", "ы", "и", "у", "ю", "ь", "й", "л", "s",
    ]

    /// A word without its reflexive ending and without one grammatical ending, when at least three letters remain.
    static func stem(_ word: String) -> String {
        var w = word
        if w.count > 5, w.hasSuffix("ся") || w.hasSuffix("сь") { w = String(w.dropLast(2)) }
        for ending in endings where w.hasSuffix(ending) && w.count - ending.count >= 3 {
            // "л" ends a verb in the past ("потерял"), and it ends short nouns too: "стол" keeps it.
            if ending == "л", w.count - 1 < 4 { continue }
            return String(w.dropLast(ending.count))
        }
        return w
    }

    /// The letter triples of a word, with its start and end marked, so that a shared beginning counts.
    static func grams(_ word: String) -> Set<String> {
        let padded = Array("^" + word + "$")
        guard padded.count >= 3 else { return [] }
        return Set((0...(padded.count - 3)).map { String(padded[$0..<($0 + 3)]) })
    }

    /// How alike two words are, 0 to 1: the share of letter triples they have in common. Inflected forms of one word
    /// score high ("утро" and "утром" 0.67), words of one root lower ("звонить" and "позвоню" 0.29).
    /// A Russian verb and its perfective partner differ by a prefix ("звонить", "позвонить"), so each word is also
    /// compared without such a prefix, and the best of the comparisons counts ("звонить" and "позвоню" then 0.5).
    static func likeness(_ a: String, _ b: String) -> Double {
        var best = 0.0
        let va = variants(a), vb = variants(b)
        for (i, x) in va.enumerated() {
            for (j, y) in vb.enumerated() {
                // Forms of one word begin alike: they share at least four fifths of the shorter stem, and never
                // fewer than three letters. Without this a shared ending is taken for likeness ("проводник" and
                // "начальник" have nothing in common but "-ник"), and so is a shared first syllable ("курица" is
                // not "курок", "стол" is not "стойка").
                let shorter = min(x.count, y.count)
                guard x.commonPrefix(with: y).count >= max(3, (shorter * 4 + 4) / 5) else { continue }
                let gx = grams(x), gy = grams(y)
                guard !gx.isEmpty, !gy.isEmpty else { continue }
                // A match found only after a prefix was taken off counts a little less, so that "носит" points at
                // "носить" and not equally at "переносить".
                let direct = i == 0 && j == 0
                best = max(best, (direct ? 1 : 0.85) * 2 * Double(gx.intersection(gy).count) / Double(gx.count + gy.count))
            }
        }
        return best
    }

    static let verbalPrefixes = ["пере", "при", "про", "раз", "рас", "под", "от", "до", "за", "на", "вы", "по", "из", "ис"]

    /// The stem of the word and, when it begins with a Russian verbal prefix and at least four letters follow, the
    /// rest of the stem.
    static func variants(_ word: String) -> [String] {
        let stem = stem(word)
        for prefix in verbalPrefixes where stem.hasPrefix(prefix) && stem.count - prefix.count >= 4 {
            return [stem, String(stem.dropFirst(prefix.count))]
        }
        return [stem]
    }

    /// How well a meaning is backed by the translation: each of its words finds its best match there, and the
    /// meaning scores their average. A meaning of several words needs every one of them: "вершина угла" is not
    /// meant because the translation says "на углу".
    static func score(meaning: String, in evidence: [String]) -> Double {
        let words = contentWords(meaning)
        guard !words.isEmpty, !evidence.isEmpty else { return 0 }
        let found = words.map { word in evidence.map { likeness(word, $0) }.max() ?? 0 }
        guard let weakest = found.min(), weakest >= 0.3 else { return 0 }
        return found.reduce(0, +) / Double(found.count)
    }
}
