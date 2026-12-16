import Foundation

public enum MatchKind: Sendable, Hashable {
    case exact                              // the input is the dictionary form
    case form(String)                       // the input is an inflected form of the entry
    case fuzzy(distance: Int, matched: String)  // similar spelling
    case reverse(lang: String, via: String) // the input is a Russian/English translation of the entry
}

public struct Candidate: Sendable, Identifiable, Hashable {
    public var id: Int64 { entry.id }
    public let entry: Entry
    public let match: MatchKind
    public let score: Double
    /// The learner typed an article that disagrees with the dictionary.
    public let articleMismatch: Bool
    /// Other dictionary entries with the same spelling and part of speech (for example strong and weak "abhängen").
    public var homonyms: [Entry] = []
}

public enum InputKind: Sendable { case german, russian }

public struct WordHit: Sendable, Hashable {
    public let token: String
    public let entry: Entry
}

public struct Retrieval: Sendable {
    public let input: String
    public let kind: InputKind
    /// Normalised query after removing a leading article or particle.
    public let query: String
    public let typedArticle: String?
    public let candidates: [Candidate]
    /// Several content words and no dictionary entry for the whole string.
    public let looksLikePhrase: Bool
    /// For phrases: the best entry per word, used to ground the translation.
    public let wordHits: [WordHit]
    public let elapsedMs: Double
    /// The learner typed the word together with a preposition ("abhängig von"); the candidates are for the word alone.
    public var typedPreposition: String? = nil
}

/// Spelling-tolerant candidate search. No model involved: this is the "consult the dictionary" step
/// whose result the model judges, and on its own it is the instant lookup of approach B.
public struct Retriever: Sendable {
    public let db: DictionaryDB
    public var maxCandidates = 8

    public init(db: DictionaryDB) { self.db = db }

    public func retrieve(_ raw: String) -> Retrieval {
        let t0 = Date()
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = Norm.containsCyrillic(input) ? retrieveRussian(input) : retrieveLatin(input)
        return Retrieval(input: input, kind: result.kind, query: result.query, typedArticle: result.typedArticle,
                         candidates: result.candidates, looksLikePhrase: result.looksLikePhrase,
                         wordHits: result.wordHits, elapsedMs: Date().timeIntervalSince(t0) * 1000,
                         typedPreposition: result.typedPreposition)
    }

    // MARK: German (and English) input

    private func retrieveLatin(_ input: String) -> Retrieval {
        let full = Norm.de(input)
        var tokens = full.split(separator: " ").map(String.init)
        var words = input.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        var typedArticle: String?
        if tokens.count >= 2, let first = tokens.first, Norm.articles.contains(first) {
            typedArticle = first
            tokens.removeFirst()
            if words.count >= 2 { words.removeFirst() }
        }
        var stripped = tokens
        var surfaceWords = words
        if stripped.count >= 2, let first = stripped.first, Norm.leadingParticles.contains(first) {
            stripped.removeFirst()
            if surfaceWords.count >= 2 { surfaceWords.removeFirst() }
        }
        /// What the learner typed, in their own capitalisation, without the leading article or particle.
        let surface = surfaceWords.joined(separator: " ")
        let query = tokens.joined(separator: " ")
        var queries = [full, query, stripped.joined(separator: " ")]
        for q in queries { if let v = Norm.umlautDigraphVariant(q) { queries.append(v) } }
        queries = unique(queries.filter { !$0.isEmpty })
        var nounHint = caseHint(input, typedArticle: typedArticle)
        /// The spelling the candidates are compared with; narrowed to the word alone when a preposition is split off.
        var matchSurface = surface

        var found: [Int64: Candidate] = [:]
        func add(_ c: Candidate) {
            if let old = found[c.entry.id], old.score >= c.score { return }
            found[c.entry.id] = c
        }
        func commonBonus(_ e: Entry, form: String) -> Double {
            var b = freqBonus(e) + quality(e)
            // The exact spelling the learner typed, including capitals and umlauts, is the strongest signal.
            if form == matchSurface { b += 5 } else if form.lowercased() == matchSurface.lowercased() { b += 2 }
            if let typedArticle, let article = e.article, ["der", "die", "das"].contains(typedArticle) { b += typedArticle == article ? 4 : -3 }
            if let nounHint { b += (e.pos == "noun") == nounHint ? 8 : -8 }
            return b
        }

        // 1. Exact dictionary forms and inflected forms.
        for q in queries {
            for hit in db.formHits(norm: q) {
                guard let e = db.entry(id: hit.entryID) else { continue }
                let isLemma = Norm.de(e.lemma) == q
                let score = (isLemma ? 100.0 : 96.0) + commonBonus(e, form: isLemma ? e.lemma : hit.form)
                add(Candidate(entry: e, match: isLemma ? .exact : .form(hit.form), score: score,
                              articleMismatch: articleMismatch(typed: typedArticle, entry: e)))
            }
        }

        // 1b. A word typed with its preposition ("abhängig von", "warten auf", "Angst vor") is a lookup of the word,
        //     not a phrase to translate: search for the word alone, spelling mistakes included.
        //     The whole input may also be a form of a separable verb ("warten auf" = wir warten auf, of the rare "aufwarten").
        //     Then the word alone is added only when it was typed in its dictionary form; a conjugated form with a
        //     separated prefix ("hängt ab", "rufe an") stays with the separable verb.
        var head: String?
        var typedPreposition: String?
        let onlySeparableForms = !found.isEmpty && found.values.allSatisfy { if case .form = $0.match { return true } else { return false } }
        if found.isEmpty || onlySeparableForms, stripped.count == 2, Norm.prepositions.contains(stripped[1]),
           !Norm.prepositions.contains(stripped[0]), !Norm.articles.contains(stripped[0]) {
            let wholeInputMatched = !found.isEmpty
            matchSurface = surfaceWords.first ?? stripped[0]
            if nounHint == nil, let first = matchSurface.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first) { nounHint = true }
            var added = false
            for q in unique([stripped[0]] + (Norm.umlautDigraphVariant(stripped[0]).map { [$0] } ?? [])) {
                for hit in db.formHits(norm: q) {
                    guard let e = db.entry(id: hit.entryID) else { continue }
                    let isLemma = Norm.de(e.lemma) == q
                    if wholeInputMatched && !isLemma { continue }
                    add(Candidate(entry: e, match: isLemma ? .exact : .form(hit.form),
                                  score: (isLemma ? 100.0 : 96.0) + commonBonus(e, form: isLemma ? e.lemma : hit.form),
                                  articleMismatch: articleMismatch(typed: typedArticle, entry: e)))
                    added = true
                }
            }
            if added || !wholeInputMatched {
                head = stripped[0]
                typedPreposition = surfaceWords.count == 2 ? surfaceWords[1] : stripped[1]
            }
            matchSurface = surface
        }

        let looksLikePhrase = found.isEmpty && stripped.count >= 2 && head == nil

        // 2. Similar spellings, only when nothing matched exactly.
        if found.isEmpty && !looksLikePhrase {
            let q = head ?? stripped.joined(separator: " ")
            let limit = q.count <= 4 ? 1 : (q.count <= 8 ? 2 : 3)
            // A short word has so few trigrams that one typo in the middle leaves none in common with the intended word,
            // so short single words are also compared directly with the spellings of the frequent words.
            let frequent = q.count <= 8 && !q.contains(" ") ? db.frequentNorms() : nil
            var seen = Set<String>()
            for variant in unique([q] + (Norm.umlautDigraphVariant(q).map { [$0] } ?? [])) {
                var near: [(norm: String, d: Int, estimate: Double)] = []
                func consider(_ norm: String) {
                    guard seen.insert(norm).inserted else { return }
                    let d = Norm.editDistance(variant, norm, cap: limit)
                    guard d <= limit else { return }
                    near.append((norm, d, Self.freqBonus(rank: frequent?.rank[norm]) - Self.fuzzyStep * Double(d)))
                }
                for norm in db.fuzzyNorms(for: variant, maxDistance: limit) { consider(norm) }
                if let frequent {
                    for length in max(2, variant.count - limit)...(variant.count + limit) {
                        for norm in frequent.byLength[length] ?? [] { consider(norm) }
                    }
                }
                // Closest and most frequent first, so that the cut below never drops a common word for a rare one.
                near.sort { $0.estimate != $1.estimate ? $0.estimate > $1.estimate : $0.norm < $1.norm }
                for (norm, d, _) in near.prefix(40) {
                    let hits = db.formHits(norm: norm, limit: 8).compactMap { hit in db.entry(id: hit.entryID).map { (hit: hit, entry: $0) } }
                    // A form such as "denen" belongs to the tables of several pronouns and articles (das, der, dessen…).
                    // Offering each of them for a misspelling looks unrelated to what was typed. When the form has its own
                    // entry, that entry stands for all of them; otherwise only the best of them is offered.
                    let hasOwnEntry = hits.contains { Norm.de($0.entry.lemma) == norm && ($0.entry.ru != nil || $0.entry.en != nil) }
                    var bestClosedClass: Candidate?
                    for (hit, e) in hits {
                        let isLemma = Norm.de(e.lemma) == norm
                        // The same evidence as for exact matches: how common the word is, a typed article, and a capital
                        // first letter, which the keyboard never adds by itself here and so points to a noun ("Arbiet").
                        let score = 60.0 - Self.fuzzyStep * Double(d - 1) + commonBonus(e, form: hit.form) + (isLemma ? 2 : 0)
                        let candidate = Candidate(entry: e, match: .fuzzy(distance: d, matched: hit.form), score: score,
                                                  articleMismatch: articleMismatch(typed: typedArticle, entry: e))
                        if !isLemma && Self.closedClass.contains(e.pos) {
                            if !hasOwnEntry, candidate.score > (bestClosedClass?.score ?? -.infinity) { bestClosedClass = candidate }
                        } else {
                            add(candidate)
                        }
                    }
                    if let bestClosedClass { add(bestClosedClass) }
                }
            }
        }

        // 3. The input may be an English word the learner wants in German.
        if found.isEmpty || found.values.allSatisfy({ if case .fuzzy = $0.match { return true } else { return false } }) {
            let en = Norm.en(input)
            for hit in db.reverse(lang: "en", norm: en) {
                guard let e = db.entry(id: hit.entryID) else { continue }
                add(Candidate(entry: e, match: .reverse(lang: "en", via: en), score: 62.0 + 20 * hit.weight + freqBonus(e), articleMismatch: false))
            }
        }

        var wordHits: [WordHit] = []
        var ranked = foldPronounForms(mergeHomonyms(found.values.sorted { $0.score > $1.score }))
        if typedArticle == nil { ranked = attachCaseTwins(ranked) }
        if looksLikePhrase && ranked.isEmpty {
            for token in full.split(separator: " ").map(String.init).prefix(10) where token.count >= 2 {
                if let best = bestEntry(forToken: token) { wordHits.append(WordHit(token: token, entry: best)) }
            }
        }
        // Nothing found for the word either: it is a phrase after all.
        let phrase = (looksLikePhrase || head != nil) && ranked.isEmpty
        if phrase && wordHits.isEmpty && head != nil {
            for token in full.split(separator: " ").map(String.init).prefix(10) where token.count >= 2 {
                if let best = bestEntry(forToken: token) { wordHits.append(WordHit(token: token, entry: best)) }
            }
        }
        return Retrieval(input: input, kind: .german, query: query, typedArticle: typedArticle,
                         candidates: Array(ranked.prefix(maxCandidates)),
                         looksLikePhrase: phrase, wordHits: wordHits, elapsedMs: 0,
                         typedPreposition: ranked.isEmpty ? nil : typedPreposition)
    }

    // MARK: Russian input

    private func retrieveRussian(_ input: String) -> Retrieval {
        let query = Norm.ru(input)
        let tokens = query.split(separator: " ").map(String.init)
        var found: [Int64: Candidate] = [:]
        func add(_ c: Candidate) {
            if let old = found[c.entry.id], old.score >= c.score { return }
            found[c.entry.id] = c
        }
        // A weight below 0.3 means the word only occurs inside a longer translation ("столы" in "ставить стулья на столы"):
        // a weak hit, ranked below a direct translation of a nearby word.
        var hasDirect = false
        for hit in db.reverse(lang: "ru", norm: query, limit: 16) {
            guard let e = db.entry(id: hit.entryID) else { continue }
            let direct = hit.weight >= 0.3
            hasDirect = hasDirect || direct
            add(Candidate(entry: e, match: .reverse(lang: "ru", via: query), score: (direct ? 80.0 : 58.0) + 20 * hit.weight + freqBonus(e), articleMismatch: false))
        }
        // Inflected Russian input ("зависит", "работаю", "столы"): fall back to direct translations that share the stem.
        if !hasDirect, tokens.count == 1, query.count >= 4 {
            let prefix = String(query.prefix(max(3, min(query.count - 1, max(4, query.count - 2)))))
            for hit in db.reversePrefix(lang: "ru", prefix: prefix) {
                // How far the typed form is from the dictionary form of the translation ("зависит" → "зависеть").
                let d = Norm.editDistance(query, hit.norm, cap: 3)
                guard d <= 3, let e = db.entry(id: hit.entryID) else { continue }
                add(Candidate(entry: e, match: .reverse(lang: "ru", via: hit.norm), score: 64.0 + 20 * hit.weight - Double(d) * 3 + freqBonus(e), articleMismatch: false))
            }
        }
        var wordHits: [WordHit] = []
        let looksLikePhrase = found.isEmpty && tokens.count >= 2
        if looksLikePhrase {
            for token in tokens.prefix(10) where token.count >= 3 {
                if let hit = db.reverse(lang: "ru", norm: token, limit: 1).first, let e = db.entry(id: hit.entryID) {
                    wordHits.append(WordHit(token: token, entry: e))
                }
            }
        }
        let ranked = mergeHomonyms(found.values.sorted { $0.score > $1.score })
        return Retrieval(input: input, kind: .russian, query: query, typedArticle: nil,
                         candidates: Array(ranked.prefix(maxCandidates)), looksLikePhrase: looksLikePhrase,
                         wordHits: wordHits, elapsedMs: 0)
    }

    // MARK: Helpers

    /// Entries that share spelling and part of speech become one candidate; the rest ride along as homonyms.
    /// A spelling such as "denen" has its own dictionary entry and is also a form in the tables of several pronouns
    /// and articles (das, der, dessen). Offering those under their own headwords looks unrelated to what was typed, so
    /// the entry for the spelling itself opens and the others stay reachable under its card, as other variants.
    /// Only pronoun and article entries are treated this way: "einen" the verb does not hide "ein".
    private func foldPronounForms(_ ranked: [Candidate]) -> [Candidate] {
        func real(_ e: Entry) -> Bool { e.ru != nil || e.en != nil }
        guard let own = ranked.first(where: {
            if case .exact = $0.match { return Self.closedClass.contains($0.entry.pos) && real($0.entry) }
            return false
        }) else { return ranked }
        var folded: [Entry] = []
        var kept: [Candidate] = []
        for c in ranked {
            if c.id != own.id, case .form = c.match, Self.closedClass.contains(c.entry.pos) {
                folded += ([c.entry] + c.homonyms).filter(real)
            } else {
                kept.append(c)
            }
        }
        guard !folded.isEmpty else { return ranked }
        return kept.map { c in
            guard c.id == own.id else { return c }
            var lead = c
            lead.homonyms += folded.filter { f in !lead.homonyms.contains { $0.id == f.id } }
            return lead
        }
    }

    /// A word typed without an article may be a noun or the same spelling in small letters: "Wiederholen" is
    /// das Wiederholen and also the verb wiederholen, and a capital letter proves little (the owner's remark of
    /// 16 December 2026: he typed the verb with a capital and was shown the noun alone). The ranking is left as it
    /// is, so the best match still opens. The same spelling of another part of speech rides along under its card as
    /// another variant, when the dictionary has a translation of its own for it. A typed article leaves no doubt,
    /// and then nothing is added.
    private func attachCaseTwins(_ ranked: [Candidate]) -> [Candidate] {
        guard var lead = ranked.first, case .exact = lead.match else { return ranked }
        func real(_ e: Entry) -> Bool { e.ru != nil || e.en != nil }
        let spelling = lead.entry.lemma.lowercased()
        var twins: [Entry] = []
        for c in ranked.dropFirst() {
            guard case .exact = c.match, c.entry.pos != lead.entry.pos, c.entry.lemma.lowercased() == spelling else { continue }
            twins += ([c.entry] + c.homonyms).filter(real)
        }
        twins.removeAll { twin in lead.homonyms.contains { $0.id == twin.id } }
        guard !twins.isEmpty else { return ranked }
        lead.homonyms += twins
        return [lead] + ranked.dropFirst()
    }

    private func mergeHomonyms(_ sorted: [Candidate]) -> [Candidate] {
        var groups: [[Candidate]] = []
        var index: [String: Int] = [:]
        for c in sorted {
            let key = c.entry.lemma + "\u{1}" + c.entry.pos
            if let i = index[key] {
                groups[i].append(c)
            } else {
                index[key] = groups.count
                groups.append([c])
            }
        }
        return groups.map { group in
            var members = group
            let top = members[0].score
            // Without editorial data the richer dictionary entry leads (that order is baked into the frequency ranks).
            // The word chosen when the dictionary was built leads instead, unless the search has its own reason to prefer
            // another one (a typed article, or an inflected form that only the other word has): those differ by 2 points or more.
            if let i = members.firstIndex(where: { db.homonymMain.contains($0.entry.id) }), i > 0, top - members[i].score < 1.0 {
                members.insert(members.remove(at: i), at: 0)
            }
            let lead = members[0]
            return Candidate(entry: lead.entry, match: lead.match, score: top, articleMismatch: lead.articleMismatch,
                             homonyms: members.dropFirst().map(\.entry))
        }
    }

    private func bestEntry(forToken token: String) -> Entry? {
        let entries = db.formHits(norm: token, limit: 12).compactMap { db.entry(id: $0.entryID) }
        func rank(_ e: Entry) -> Double { freqBonus(e) + quality(e) + (Norm.de(e.lemma) == token ? 10 : 0) }
        return entries.max { rank($0) < rank($1) }
    }

    private func freqBonus(_ e: Entry) -> Double { Self.freqBonus(rank: e.freqRank) }

    static func freqBonus(rank: Int?) -> Double {
        guard let r = rank, r > 0 else { return 0 }
        return max(0, 10.0 - 2.0 * log10(Double(r)))
    }

    /// What each further differing letter costs a similar spelling. One letter apart scores 60 plus how common the word is
    /// (0 to 10). The step is smaller than that range on purpose: a learner who mistypes a word far more often means a
    /// very common one two letters away ("haben" for "henen") than a rare one that happens to be one letter away ("henken").
    static let fuzzyStep = 6.0

    /// Parts of speech whose forms are shared by several dictionary entries (pronoun and article tables).
    static let closedClass: Set<String> = ["pron", "det"]

    /// Entries without any translation are usually stubs; keep them below real entries.
    private func quality(_ e: Entry) -> Double { e.en == nil && e.ru == nil ? -6 : 0 }

    private func articleMismatch(typed: String?, entry: Entry) -> Bool {
        guard let typed, let article = entry.article, ["der", "die", "das"].contains(typed) else { return false }
        return typed != article
    }

    /// true = the spelling suggests a noun, nil = no signal.
    private func caseHint(_ input: String, typedArticle: String?) -> Bool? {
        if typedArticle != nil { return true }
        let words = input.split(separator: " ")
        guard words.count == 1, let first = words[0].unicodeScalars.first else { return nil }
        // Lowercase is no evidence: learners often skip capitals on a phone keyboard.
        return CharacterSet.uppercaseLetters.contains(first) ? true : nil
    }

    private func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
