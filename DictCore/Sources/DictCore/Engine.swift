import Foundation
import FoundationModels

// MARK: - What the model returns

@Generable
public enum Verdict: String, Sendable {
    case one, several, phrase, none
}

@Generable
public struct Resolution: Sendable {
    @Guide(description: "one = a single candidate is what the learner meant. several = two or more candidates fit equally and the learner must choose. phrase = the input is a phrase or sentence, not one dictionary word. none = no candidate fits.")
    public let verdict: Verdict
    @Guide(description: "Numbers of all fitting candidates separated by commas, best first, for example \"1\" for the verdict one or \"1, 2\" for several. Empty for phrase and none.")
    public let picks: String

    public init(verdict: Verdict, picks: String) {
        self.verdict = verdict
        self.picks = picks
    }
}

// MARK: - Results

public enum Outcome: Sendable {
    case entry(Candidate)
    case choose([Candidate])
    case phrase
    case unknown
}

public struct LookupResult: Sendable {
    public let retrieval: Retrieval
    public let outcome: Outcome
    /// What the instant, model-free lookup (approach B) decides for the same input.
    public let instantOutcome: Outcome
    public let modelName: String?
    public let modelMs: Double?
    public let modelNote: String?
    public var totalMs: Double { retrieval.elapsedMs + (modelMs ?? 0) }
}

/// How much the model takes part in finding the word.
public enum LookupMode: String, Sendable, CaseIterable, Codable {
    /// Approach A: the model judges the candidates on every query.
    case modelAlways
    /// Step towards approach B: the search answers when it is sure; the model is asked only to choose among similar spellings.
    case hybrid
    /// Approach B for finding the word: the search alone decides, and shows a list when it cannot. The model is not
    /// consulted for lookup; it still translates phrases and answers questions.
    case searchOnly

    /// The mode used unless the learner picks another one. Search alone since 11 December 2026 (the product owner's
    /// decision): where the search is unsure, the model took 2 to 3 seconds and mostly returned the same list.
    /// Measured that day on 72 inputs: search alone opened the right word in 68, hybrid with Gemma 4 E4B in 70 before
    /// capital letters were taken into account for typos.
    public static let standard: LookupMode = .searchOnly
}

public enum SectionKind: String, Sendable, CaseIterable {
    case forms, examples, government, expressions
}

public enum AnswerRequest: Sendable {
    /// Free question about the word on screen.
    case question(String, entry: Entry)
    /// Translate a phrase the learner typed.
    case phrase(String, wordHits: [WordHit])
    /// The word is not in the dictionary: answer from the model's own knowledge.
    case unknownWord(String)
    /// The dictionary has no data for this section of the word.
    case section(SectionKind, entry: Entry)
    /// Translate German lines (examples, expressions) into the explanation language.
    case translate([String])
}

// MARK: - Engine

public final class DictEngine: @unchecked Sendable {
    public let db: DictionaryDB
    public let retriever: Retriever

    public init(db: DictionaryDB) {
        self.db = db
        self.retriever = Retriever(db: db)
    }

    // MARK: Lookup

    /// Approach A: the model judges the dictionary candidates on every query.
    /// With `model == nil` this is approach B: the instant decision alone.
    public func lookup(_ input: String, lang: ExplainLang, model: (any LanguageModel)?, modelName: String?, mode: LookupMode = .standard) async -> LookupResult {
        let retrieval = retriever.retrieve(input)
        let instant = Self.instantOutcome(retrieval)
        guard let model, mode != .searchOnly, mode == .modelAlways || Self.needsModel(instant) else {
            return LookupResult(retrieval: retrieval, outcome: instant, instantOutcome: instant, modelName: nil, modelMs: nil, modelNote: nil)
        }
        let t0 = Date()
        do {
            let session = LanguageModelSession(model: model, instructions: Self.resolverInstructions)
            let prompt = Self.resolverPrompt(retrieval, lang: lang)
            let resolution: Resolution
            var raw = ""
            if Self.useGuidedResolver {
                let response = try await session.respond(to: prompt, generating: Resolution.self,
                                                         options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 60))
                resolution = response.content
                raw = "\(response.rawContent)"
            } else {
                // A short plain-text answer in the format of the examples; the app parses it.
                let response = try await session.respond(to: prompt, options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 24))
                raw = response.content
                resolution = Self.parseResolution(raw)
            }
            let ms = Date().timeIntervalSince(t0) * 1000
            if ProcessInfo.processInfo.environment["DICT_DEBUG"] != nil {
                print("----- prompt -----\n\(prompt)\n----- raw -----\n\(raw)\n-----")
            }
            let (outcome, note) = Self.interpret(resolution, retrieval: retrieval, fallback: instant, lang: lang)
            return LookupResult(retrieval: retrieval, outcome: outcome, instantOutcome: instant, modelName: modelName, modelMs: ms, modelNote: note)
        } catch {
            let ms = Date().timeIntervalSince(t0) * 1000
            // The system's text of the error is for the model log, not for the feed (the review of 26 December 2026).
            ModelLog.note("lookup: the model did not answer, \(ModelLog.clean(error.localizedDescription))")
            return LookupResult(retrieval: retrieval, outcome: instant, instantOutcome: instant, modelName: modelName, modelMs: ms,
                                modelNote: lang == .ru ? "Модель не ответила, показан результат поиска."
                                                       : "The model did not answer; showing the search result.")
        }
    }

    public static let resolverInstructions = """
    You are the lookup step of a German dictionary app. A learner typed something. A spelling-tolerant search found numbered dictionary candidates and listed the most likely first. Decide what the learner meant and answer in the format of the examples.

    Verdicts:
    - one: the normal case. One candidate is meant, usually candidate 1. Pick another candidate only when it completes a cut-off or misspelled word more naturally than candidate 1.
    - several: only in two situations. (a) Candidates 1 and 2 are both exact matches, one a verb and one a noun, and the input is lowercase with no article. (b) The input is Russian or English and several candidates are German words for it.
    - phrase: the input is several words forming a phrase or sentence, and there are no candidates.
    - none: there are no candidates and the input is a single word.

    Examples:
    Input: «gegangen»
    Candidates:
    1. gehen — verb — to go [«gegangen» is a form of this word]
    Answer: one, picks 1

    Input: «laufen»
    Candidates:
    1. laufen — verb — to run [exact match]
    2. das Laufen — noun — running [exact match]
    Answer: several, picks 1, 2

    Input: «das Laufen»
    Candidates:
    1. das Laufen — noun — running [exact match]
    2. laufen — verb — to run [exact match]
    Answer: one, picks 1

    Input: «Strasse»
    Candidates:
    1. die Straße — noun — street [exact match]
    2. der Strass — noun — rhinestone [«Strasse» is a form of this word]
    Answer: one, picks 1

    Input: «Fahrad»
    Candidates:
    1. das Fahrrad — noun — bicycle [similar spelling «Fahrrad», 1 letter differs]
    2. der Fahrer — noun — driver [similar spelling «Fahrer», 2 letters differ]
    3. fahren — verb — to drive [similar spelling «fahren», 2 letters differ]
    Answer: one, picks 1

    Input: «Verspätun»
    Candidates:
    1. verspäten — verb — to be late [similar spelling «verspäten», 1 letter differs]
    2. die Verspätung — noun — delay [similar spelling «Verspätung», 1 letter differs]
    Answer: one, picks 2

    Input: «дом»
    Candidates:
    1. das Haus — noun — дом [German for «дом»]
    2. das Heim — noun — дом; приют [German for «дом»]
    3. das Gebäude — noun — здание; дом [German for «дом»]
    Answer: several, picks 1, 2, 3

    Input: «wo ist der Bahnhof»
    Candidates: none. The input has 4 words.
    Answer: phrase, no picks

    Input: «qwrtz»
    Candidates: none. The input has 1 word.
    Answer: none, no picks
    """

    static func resolverPrompt(_ r: Retrieval, lang: ExplainLang) -> String {
        var lines = ["Input: «\(r.input)»"]
        if r.candidates.isEmpty {
            let n = r.input.split(separator: " ").count
            lines.append("Candidates: none. The input has \(n) word\(n == 1 ? "" : "s").")
        } else {
            lines.append("Candidates:")
            for (i, c) in r.candidates.enumerated() {
                lines.append("\(i + 1). \(c.entry.headword) — \(c.entry.pos) — \(shortGloss(c.entry, lang)) [\(matchNote(c))]")
            }
        }
        lines.append("Answer:")
        return lines.joined(separator: "\n")
    }

    static func shortGloss(_ e: Entry, _ lang: ExplainLang) -> String {
        let g = e.gloss(lang) ?? "—"
        return g.count > 70 ? String(g.prefix(70)) + "…" : g
    }

    static func matchNote(_ c: Candidate) -> String {
        var note: String
        switch c.match {
        case .exact: note = "exact match"
        case .form(let f): note = "«\(f)» is a form of this word"
        case .fuzzy(let d, let matched): note = "similar spelling «\(matched)», \(d) letter\(d == 1 ? "" : "s") differ"
        case .reverse(_, let via): note = "German for «\(via)»"
        }
        if c.articleMismatch, let a = c.entry.article { note += "; typed article is wrong, correct is \(a)" }
        return note
    }

    /// Guided (schema-constrained) generation made every tested model return the same answer for any input,
    /// so the default is a plain-text answer. Kept switchable for comparison.
    public static var useGuidedResolver = ProcessInfo.processInfo.environment["DICT_GUIDED"] != nil

    /// Parses answers like "one, picks 1", "several, picks 1, 2", "phrase, no picks", "none".
    static func parseResolution(_ text: String) -> Resolution {
        let line = text.lowercased()
        let verdicts: [(String, Verdict)] = [("several", .several), ("phrase", .phrase), ("none", .none), ("one", .one)]
        var verdict: Verdict?
        var position = line.endIndex
        for (word, v) in verdicts {
            if let r = line.range(of: word), r.lowerBound < position { position = r.lowerBound; verdict = v }
        }
        let numbers = line.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.map(String.init).joined(separator: ", ")
        return Resolution(verdict: verdict ?? (numbers.isEmpty ? .none : .one), picks: numbers)
    }

    static func interpret(_ res: Resolution, retrieval r: Retrieval, fallback: Outcome, lang: ExplainLang) -> (Outcome, String?) {
        var seen = Set<Int>()
        // Guided generation of integer lists proved unreliable across models, so the numbers arrive as text.
        let numbers = res.picks.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        let picked = numbers.filter { $0 >= 1 && $0 <= r.candidates.count && seen.insert($0).inserted }.map { r.candidates[$0 - 1] }
        switch res.verdict {
        case .phrase: return (.phrase, nil)
        case .none: return (.unknown, nil)
        case .one, .several:
            if picked.isEmpty {
                return (fallback, lang == .ru ? "Модель не указала кандидата, показан результат поиска."
                                              : "The model named no candidate; showing the search result.")
            }
            if res.verdict == .one || picked.count == 1 { return (.entry(picked[0]), nil) }
            return (.choose(picked), nil)
        }
    }

    /// In hybrid mode the model is consulted only when the search found several similar spellings and cannot rank them.
    static func needsModel(_ instant: Outcome) -> Bool {
        guard case .choose(let cs) = instant, let first = cs.first else { return false }
        if case .fuzzy = first.match { return true }
        return false
    }

    /// Approach B: decide from the search ranking alone.
    public static func instantOutcome(_ r: Retrieval) -> Outcome {
        guard let top = r.candidates.first else { return r.looksLikePhrase ? .phrase : .unknown }
        func rank(_ m: MatchKind) -> Int {
            switch m {
            case .exact: return 0
            case .form: return 1
            // All similar spellings compete together: the score already weighs distance against how common the word is.
            case .fuzzy: return 10
            case .reverse: return 5
            }
        }
        var peers = r.candidates.filter { rank($0.match) == rank(top.match) && top.score - $0.score < 6 }
        if case .fuzzy(let topDistance, _) = top.match {
            // A common word further from the input may lead the list, but it never opens by itself while a closer
            // spelling exists: then the learner chooses, and the closer spellings are among the options.
            let closer = r.candidates.filter { if case .fuzzy(let d, _) = $0.match { return d < topDistance } else { return false } }
            if closer.isEmpty {
                if peers.count == 1 || top.score - peers[1].score >= 2.5 { return .entry(top) }
            } else {
                for c in closer where !peers.contains(where: { $0.id == c.id }) { peers.append(c) }
            }
            return .choose(Array(peers.prefix(5)))
        }
        if peers.count > 1 { return .choose(Array(peers.prefix(5))) }
        return .entry(top)
    }

    // MARK: Dictionary record as model context

    public func record(for e: Entry, lang: ExplainLang) -> String {
        var lines = ["Word: \(e.headword) (\(e.pos))"]
        if let k = e.keyForms { lines.append("Key forms: \(k)") }
        if let t = e.en { lines.append("English: \(t)") }
        if let t = e.ru { lines.append("Russian: \(t)") }
        let gov = db.government(entryID: e.id).prefix(4)
        if !gov.isEmpty {
            lines.append("Governs: " + gov.map { g in g.exampleDe.map { ex in "\(g.pattern) (\(ex))" } ?? g.pattern }.joined(separator: "; "))
        } else if db.noGovernment.contains(e.id) {
            lines.append("Governs: no fixed preposition and no special case to memorise.")
        }
        let senses = db.senses(entryID: e.id).prefix(4)
        for s in senses {
            let parts = [s.de, lang == .ru ? s.ru : s.en].compactMap { $0 }
            if !parts.isEmpty { lines.append("Sense \(s.n): " + parts.joined(separator: " — ").prefix(160)) }
        }
        for ex in db.examples(entryID: e.id).prefix(3) { lines.append("Example: \(ex.de)") }
        let expr = db.expressions(entryID: e.id).prefix(5)
        if !expr.isEmpty { lines.append("Expressions: " + expr.map(\.de).joined(separator: "; ")) }
        return lines.joined(separator: "\n")
    }

    // MARK: Free-text answers (always shown as model content)

    public func answer(_ request: AnswerRequest, lang: ExplainLang, model: any LanguageModel, useTools: Bool = false) -> AsyncThrowingStream<String, Error> {
        var (instructions, prompt, maxTokens) = answerPrompt(request, lang: lang)
        switch request {
        case .translate, .phrase: break  // the language of a translation is its target language
        default: prompt += lang == .ru ? "\n(Ответь по-русски.)" : "\n(Answer in English.)"
        }
        let tools: [any Tool] = {
            if useTools, case .question = request { return [DictionaryLookupTool(engine: self, lang: lang)] }
            return []
        }()
        return AsyncThrowingStream { continuation in
            let id = UUID()
            let task = Task {
                defer { Generations.shared.remove(id) }
                do {
                    let session = LanguageModelSession(model: model, tools: tools, instructions: instructions)
                    let stream = session.streamResponse(to: prompt, options: GenerationOptions(temperature: 0.3, maximumResponseTokens: maxTokens))
                    for try await snapshot in stream {
                        continuation.yield(snapshot.content)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            Generations.shared.add(id, task)
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func answerPrompt(_ request: AnswerRequest, lang: ExplainLang) -> (instructions: String, prompt: String, maxTokens: Int) {
        // Small models follow the language of the instruction better than an instruction about the language.
        let ru = lang == .ru
        let role = ru
            ? "Ты преподаватель немецкого языка в приложении-словаре. Отвечай только по-русски, коротко: не больше пяти коротких строк. Обычный текст без Markdown и заголовков. Немецкие слова и примеры оставляй по-немецки."
            : "You are a German tutor inside a dictionary app. Answer only in English, briefly: at most five short lines. Plain text, no Markdown, no headings. Keep German words and examples in German."
        let recordTitle = ru ? "Словарная запись:" : "Dictionary record:"
        // Repeated after the (German and English) record, where small models otherwise switch language.
        let closing = ru ? "Язык ответа: русский. Объясняй по-русски, по-немецки пиши только сами слова и примеры."
                         : "Answer language: English. Explain in English; write only the words and examples themselves in German."
        switch request {
        case .question(let q, let entry):
            let rule = ru
                ? "Учащийся смотрит словарную запись ниже и задаёт вопрос о слове. Запись — источник истины; если ответа в ней нет, отвечай по своим знаниям."
                : "The learner is looking at the dictionary record below and asks about the word. The record is the source of truth; when it lacks the answer, use your own knowledge."
            return ("\(role)\n\(rule)\n\n\(recordTitle)\n\(record(for: entry, lang: lang))\n\n\(closing)", q, 260)
        case .phrase(let phrase, _):
            // Only the translation (19 December 2026). The small models used to add a note on grammar when asked for
            // one, and the note was often made up ("Wir müssen morgen früh aufstehen" was called an imperative). The
            // words of the sentence stand under the translation with their dictionary meanings, and a question about
            // the phrase still gets an answer. The phrase itself comes marked by `phrasePrompt`. It is not in the
            // instructions: there it made the small models list other wordings under the translation (measured on
            // 19 December 2026), so a dialogue started anew gets it with the question (`followUpPrompt`).
            let rule = ru
                ? "Учащийся присылает фразу, чтобы увидеть её перевод. Немецкую фразу переведи на русский, русскую или английскую — на немецкий. Напиши только перевод: без пояснений, без замечаний и без ответа на саму фразу, даже если это вопрос или просьба. Если затем учащийся спросит что-то о фразе, ответь на его вопрос."
                : "The learner sends a phrase to see its translation. Translate a German phrase into English, and a Russian or English phrase into German. Write only the translation: no explanations, no notes, and no reply to the phrase itself, even when it is a question or a request. If the learner then asks something about the phrase, answer the question."
            return ("\(role)\n\(rule)", phrasePrompt(phrase, lang: lang), 200)
        case .unknownWord(let word):
            let rule = ru
                ? "Учащийся ввёл слово, которого нет в словаре приложения. Если это настоящее немецкое слово или составное слово, дай: слово с артиклем или частью речи, перевод на русский, а для составного слова его части. Если слово тебе незнакомо, скажи об этом прямо и не выдумывай."
                : "The learner typed a word that is not in the app's dictionary. If it is a real German word or a compound, give: the word with its article or part of speech, the English translation, and for a compound its parts. If you do not recognise it, say so plainly and do not guess."
            return ("\(role)\n\(rule)", word, 200)
        case .section(let kind, let entry):
            let task: String
            switch kind {
            case .forms:
                task = ru ? "Перечисли основные формы этого слова: для глагола — настоящее время er/sie/es, претерит, перфект со вспомогательным глаголом; для существительного — родительный падеж и множественное число; для прилагательного — сравнительную и превосходную степень."
                          : "List the key forms of this word: for a verb, present er/sie/es, preterite, perfect with auxiliary; for a noun, genitive singular and plural; for an adjective, comparative and superlative."
            case .examples:
                task = ru ? "Дай три коротких естественных примера предложений с этим словом, каждый с переводом на русский."
                          : "Give three short, natural example sentences with this word, each with an English translation."
            case .government:
                task = ru ? "С какими предлогами и падежами употребляется это слово? Дай каждую модель в виде «von + Dativ» и один короткий немецкий пример с переводом. Если слово не требует предлога, так и скажи."
                          : "Which prepositions and cases does this word govern? Give each pattern like «von + Dativ» with one short German example and its translation. If it governs none, say so."
            case .expressions:
                task = ru ? "Дай до четырёх распространённых устойчивых выражений с этим словом, каждое с переводом на русский. Если таких нет, так и скажи."
                          : "Give up to four common set expressions with this word, each with an English translation. If there are none, say so."
            }
            return ("\(role)\n\n\(recordTitle)\n\(record(for: entry, lang: lang))\n\n\(closing)", task, 260)
        case .translate(let lines):
            let ins = ru
                ? "Переведи каждую пронумерованную немецкую строку на русский. Выведи те же номера, по одному переводу на строку, и больше ничего."
                : "Translate each numbered German line into English. Output the same numbers, one translation per line, nothing else."
            return (ins, lines.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"), 60 + lines.count * 50)
        }
    }
}

// MARK: - Tool: lets the model look up another word while answering a free question

@Generable
public struct LookupArguments: Sendable {
    @Guide(description: "A German word to look up in the dictionary")
    public let word: String
}

public struct DictionaryLookupTool: Tool {
    public let name = "lookupWord"
    public let description = "Looks up a German word in the built-in dictionary and returns its record: article, forms, translations, governed prepositions."
    let engine: DictEngine
    let lang: ExplainLang

    public func call(arguments: LookupArguments) async throws -> String {
        // Logged so a test run can tell whether the model used the dictionary at all.
        FileHandle.standardError.write(Data("[tool lookupWord: \(arguments.word)]\n".utf8))
        let r = engine.retriever.retrieve(arguments.word)
        guard let top = r.candidates.first else { return "Not in the dictionary: \(arguments.word)" }
        return engine.record(for: top.entry, lang: lang)
    }
}
