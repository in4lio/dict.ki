import Foundation
import FoundationModels

/// Experiment: when several words share spelling and part of speech, ask the model which one to show first.
/// Every group is asked twice, with the variants in opposite order, to see whether the answer depends on the order.
public enum HomonymJudge {
    public static let instructions = """
    You help a German dictionary app. A learner typed a German word with no context. The dictionary has several different words with this spelling. Choose the one a learner of German most likely wants: the most common, everyday word. Answer with its number only.
    """

    /// Second version of the instructions: the same task with four worked examples whose answers alternate between 1 and 2.
    /// The example words are outside the reference set used to score the experiment.
    public static func fewShotInstructions(_ lang: ExplainLang) -> String {
        let ru = lang == .ru
        return instructions + """


        Examples:

        The learner typed: Ton
        Words with this spelling:
        1. der Ton (des Tons · die Tone) — \(ru ? "глина" : "clay")
        2. der Ton (des Tons · die Töne) — \(ru ? "звук; тон" : "sound; tone")
        Number of the most likely word: 2

        The learner typed: schaffen
        Words with this spelling:
        1. schaffen (schafft · schaffte · hat geschafft) — \(ru ? "справляться; успевать" : "manage; get done")
        2. schaffen (schafft · schuf · hat geschaffen) — \(ru ? "создавать; творить" : "create")
        Number of the most likely word: 1

        The learner typed: Marsch
        Words with this spelling:
        1. die Marsch (der Marsch · die Marschen) — \(ru ? "заливной луг" : "marshland")
        2. der Marsch (des Marschs · die Märsche) — \(ru ? "марш" : "march")
        Number of the most likely word: 2

        The learner typed: umziehen
        Words with this spelling:
        1. umziehen (zieht um · zog um · ist/hat umgezogen) — \(ru ? "переезжать; переодеваться" : "move house; change clothes")
        2. umziehen (umzieht · umzog · hat umzogen) — \(ru ? "окружать" : "surround")
        Number of the most likely word: 1
        """
    }

    public static func prompt(_ entries: [Entry], lang: ExplainLang) -> String {
        var lines = ["The learner typed: \(entries[0].lemma)", "Words with this spelling:"]
        for (i, e) in entries.enumerated() {
            lines.append("\(i + 1). \(e.headword)\(e.keyForms.map { " (\($0))" } ?? "") — \(e.gloss(lang) ?? "?")")
        }
        lines.append("Number of the most likely word:")
        return lines.joined(separator: "\n")
    }

    public struct Pick: Sendable {
        public let entryID: Int64?
        public let raw: String
        public let ms: Double
    }

    public static func pick(_ entries: [Entry], lang: ExplainLang, model: any LanguageModel, fewShot: Bool = false) async -> Pick {
        let t0 = Date()
        do {
            let session = LanguageModelSession(model: model, instructions: fewShot ? fewShotInstructions(lang) : instructions)
            let response = try await session.respond(to: prompt(entries, lang: lang),
                                                     options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 12))
            let raw = response.content
            let number = raw.first(where: \.isNumber).flatMap { Int(String($0)) }
            let entry = number.flatMap { (1...entries.count).contains($0) ? entries[$0 - 1] : nil }
            return Pick(entryID: entry?.id, raw: raw, ms: Date().timeIntervalSince(t0) * 1000)
        } catch {
            return Pick(entryID: nil, raw: "ERROR: \(error.localizedDescription)", ms: Date().timeIntervalSince(t0) * 1000)
        }
    }

    /// One tab-separated line per group: lemma, part of speech, entry ids, pick in dictionary order, pick in reverse order, both times, both raw answers.
    public static func run(db: DictionaryDB, lang: ExplainLang, model: any LanguageModel, fewShot: Bool = false, lemmas: Set<String>? = nil, limit: Int? = nil,
                           progress: @Sendable ([String]) async -> Void = { _ in }) async -> [String] {
        var groups = db.homonymGroups()
        if let lemmas { groups = groups.filter { lemmas.contains($0[0].lemma) } }
        if let limit { groups = Array(groups.prefix(limit)) }
        var lines: [String] = []
        func clean(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ") }
        for group in groups {
            let forward = await pick(group, lang: lang, model: model, fewShot: fewShot)
            let backward = await pick(group.reversed(), lang: lang, model: model, fewShot: fewShot)
            lines.append([group[0].lemma, group[0].pos, group.map { String($0.id) }.joined(separator: ","),
                          forward.entryID.map(String.init) ?? "-", backward.entryID.map(String.init) ?? "-",
                          String(format: "%.0f", forward.ms), String(format: "%.0f", backward.ms),
                          clean(forward.raw), clean(backward.raw)].joined(separator: "\t"))
            if lines.count % 10 == 0 { await progress(lines) }
        }
        await progress(lines)
        return lines
    }
}
