import Foundation
import FoundationModels

/// Fixed set of realistic inputs used to answer the prototype question:
/// does the model resolve imprecise input correctly, and how long does it take?
public struct TestCase: Sendable, Identifiable {
    public enum Expect: Sendable {
        case lemma(String)            // the card must be this word
        case offers([String])         // a single card or a chooser, containing at least one of these words…
        case chooser([String])        // …or a chooser that must contain all of these
        case phrase
        case unknown
    }
    public let id: Int
    public let category: String
    public let input: String
    public let expect: Expect
    /// Written after the search and the prompt were tuned on the first set, and never used for tuning.
    public var heldOut = false
}

public struct TestResult: Sendable, Identifiable {
    public var id: Int { test.id }
    public let test: TestCase
    public let passed: Bool
    public let instantPassed: Bool
    public let got: String
    public let totalMs: Double
    public let modelMs: Double?
    public let note: String?
}

public struct TestSummary: Sendable {
    public let results: [TestResult]
    public init(results: [TestResult]) { self.results = results }
    public var total: Int { results.count }
    public var passed: Int { results.filter(\.passed).count }
    public var instantPassed: Int { results.filter(\.instantPassed).count }
    public var times: [Double] { results.map(\.totalMs).sorted() }
    public var medianMs: Double { times.isEmpty ? 0 : times[times.count / 2] }
    public var p90Ms: Double { times.isEmpty ? 0 : times[min(times.count - 1, Int(Double(times.count) * 0.9))] }
    public var maxMs: Double { times.last ?? 0 }
    public var overBudget: Int { results.filter { $0.totalMs > 5000 }.count }
    /// The part of the results that comes from inputs never used for tuning.
    public var heldOut: TestSummary { TestSummary(results: results.filter { $0.test.heldOut }) }
    public var byCategory: [(category: String, passed: Int, total: Int)] {
        var order: [String] = []
        var acc: [String: (Int, Int)] = [:]
        for r in results {
            if acc[r.test.category] == nil { order.append(r.test.category) }
            let (p, t) = acc[r.test.category] ?? (0, 0)
            acc[r.test.category] = (p + (r.passed ? 1 : 0), t + 1)
        }
        return order.map { ($0, acc[$0]!.0, acc[$0]!.1) }
    }
}

public enum SelfTest {
    public static let cases: [TestCase] = {
        let raw: [(String, String, TestCase.Expect)] = [
            // Typos
            ("опечатка", "abhengen", .lemma("abhängen")),
            ("опечатка", "Entschuldigun", .lemma("Entschuldigung")),
            ("опечатка", "Geschwindikeit", .lemma("Geschwindigkeit")),
            ("опечатка", "verstehn", .lemma("verstehen")),
            ("опечатка", "Wonung", .lemma("Wohnung")),
            ("опечатка", "abhaengen", .lemma("abhängen")),
            ("опечатка", "Strasse", .lemma("Straße")),
            ("опечатка", "Fruhstuck", .lemma("Frühstück")),
            // Articles
            ("артикль", "der Mädchen", .lemma("Mädchen")),
            ("артикль", "die Tisch", .lemma("Tisch")),
            ("артикль", "das Haus", .lemma("Haus")),
            ("артикль", "das Essen", .lemma("Essen")),
            // Inflected forms
            ("словоформа", "gegangen", .lemma("gehen")),
            ("словоформа", "Häusern", .lemma("Haus")),
            ("словоформа", "hängt ab", .lemma("abhängen")),
            ("словоформа", "schöner", .lemma("schön")),
            ("словоформа", "ist", .lemma("sein")),
            ("словоформа", "Kinder", .lemma("Kind")),
            // Ambiguity: the app should ask
            ("неоднозначность", "essen", .chooser(["essen", "Essen"])),
            ("неоднозначность", "leben", .chooser(["leben", "Leben"])),
            // Russian input
            ("русский", "зависеть", .offers(["abhängen"])),
            ("русский", "девочка", .offers(["Mädchen"])),
            ("русский", "квартира", .offers(["Wohnung"])),
            ("русский", "понимать", .offers(["verstehen"])),
            // English input
            ("английский", "to depend", .offers(["abhängen"])),
            ("английский", "breakfast", .offers(["Frühstück"])),
            // Phrases
            ("фраза", "es hängt davon ab", .phrase),
            ("фраза", "ich habe keine Zeit", .phrase),
            ("фраза", "ich möchte einen Kaffee bestellen", .phrase),
            // Not in the dictionary
            ("нет в словаре", "xqzvbnm", .unknown),
            ("нет в словаре", "Blorfenschtrumpf", .unknown),
            // A word typed together with its preposition (added after a report from the phone: "abhandig von" was taken for a phrase)
            ("слово с предлогом", "abhängig von", .lemma("abhängig")),
            ("слово с предлогом", "abhandig von", .lemma("abhängig")),
            ("слово с предлогом", "warten auf", .lemma("warten")),
            ("слово с предлогом", "Angst vor", .lemma("Angst")),
            ("слово с предлогом", "sich freuen auf", .lemma("freuen")),
            ("слово с предлогом", "denken an", .lemma("denken")),
            // Reported on 11 December: the list for this input offered das, der, dessen instead of words that look like it.
            ("опечатка", "henen", .offers(["haben"])),
            // Reported the same day: the exact pronoun form offered das, der, dessen and left out its own entry.
            ("словоформа", "denen", .lemma("denen")),
            // Russian words typed in an inflected form used to return unrelated compounds.
            ("русский", "работаю", .offers(["arbeiten"])),
            ("русский", "столы", .offers(["Tisch"])),
        ]
        // Second set: fixed before its first run; nothing was adjusted after seeing its results.
        let heldOut: [(String, String, TestCase.Expect)] = [
            ("опечатка", "Krankenhous", .lemma("Krankenhaus")),
            ("опечатка", "Arbiet", .lemma("Arbeit")),
            ("опечатка", "Schmeterling", .lemma("Schmetterling")),
            ("опечатка", "vieleicht", .lemma("vielleicht")),
            ("опечатка", "Wochenennde", .lemma("Wochenende")),
            ("опечатка", "gestren", .lemma("gestern")),
            ("опечатка", "Fahrad", .lemma("Fahrrad")),
            ("опечатка", "intresant", .lemma("interessant")),
            ("опечатка", "Bibliotek", .lemma("Bibliothek")),
            ("опечатка", "enschuldigen", .lemma("entschuldigen")),
            ("артикль", "die Auto", .lemma("Auto")),
            ("артикль", "der Buch", .lemma("Buch")),
            ("артикль", "das Lampe", .lemma("Lampe")),
            ("артикль", "ein Hund", .lemma("Hund")),
            ("словоформа", "ging", .lemma("gehen")),
            ("словоформа", "gesehen", .lemma("sehen")),
            ("словоформа", "Büchern", .lemma("Buch")),
            ("словоформа", "größer", .lemma("groß")),
            ("словоформа", "kam an", .lemma("ankommen")),
            ("словоформа", "wusste", .lemma("wissen")),
            ("неоднозначность", "schreiben", .chooser(["schreiben", "Schreiben"])),
            ("неоднозначность", "treffen", .chooser(["treffen", "Treffen"])),
            ("неоднозначность", "wissen", .chooser(["wissen", "Wissen"])),
            ("русский", "собака", .offers(["Hund"])),
            ("русский", "работать", .offers(["arbeiten"])),
            ("русский", "красивый", .offers(["schön", "hübsch"])),
            ("русский", "школа", .offers(["Schule"])),
            ("английский", "house", .offers(["Haus"])),
            ("английский", "to eat", .offers(["essen"])),
            ("фраза", "kannst du mir bitte helfen", .phrase),
            ("фраза", "ich komme morgen nicht", .phrase),
            ("фраза", "das Wetter ist heute schön", .phrase),
            ("нет в словаре", "Flurbnitz", .unknown),
            ("нет в словаре", "grmplfx", .unknown),
        ]
        let first = raw.enumerated().map { TestCase(id: $0.offset, category: $0.element.0, input: $0.element.1, expect: $0.element.2) }
        let second = heldOut.enumerated().map { TestCase(id: raw.count + $0.offset, category: $0.element.0, input: $0.element.1, expect: $0.element.2, heldOut: true) }
        return first + second
    }()

    static func check(_ outcome: Outcome, _ expect: TestCase.Expect) -> Bool {
        switch (outcome, expect) {
        case (.entry(let c), .lemma(let l)): return c.entry.lemma == l
        case (.entry(let c), .offers(let ls)): return ls.contains(c.entry.lemma)
        case (.choose(let cs), .offers(let ls)): return cs.contains { ls.contains($0.entry.lemma) }
        case (.choose(let cs), .chooser(let ls)): return ls.allSatisfy { l in cs.contains { $0.entry.lemma == l } }
        case (.phrase, .phrase), (.unknown, .unknown): return true
        default: return false
        }
    }

    public static func describe(_ outcome: Outcome) -> String {
        switch outcome {
        case .entry(let c): return c.entry.headword + " (" + c.entry.pos + ")"
        case .choose(let cs): return "выбор: " + cs.map { "\($0.entry.headword) (\($0.entry.pos))" }.joined(separator: " | ")
        case .phrase: return "фраза"
        case .unknown: return "нет в словаре"
        }
    }

    public static func run(engine: DictEngine, lang: ExplainLang, model: (any LanguageModel)?, modelName: String?, mode: LookupMode = .standard,
                           progress: (@Sendable (TestResult) async -> Void)? = nil) async -> TestSummary {
        var results: [TestResult] = []
        for test in cases {
            let r = await engine.lookup(test.input, lang: lang, model: model, modelName: modelName, mode: mode)
            let result = TestResult(test: test, passed: check(r.outcome, test.expect), instantPassed: check(r.instantOutcome, test.expect),
                                    got: describe(r.outcome), totalMs: r.totalMs, modelMs: r.modelMs, note: r.modelNote)
            results.append(result)
            await progress?(result)
        }
        return TestSummary(results: results)
    }
}
