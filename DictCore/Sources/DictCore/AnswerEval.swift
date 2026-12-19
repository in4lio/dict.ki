import Foundation
import FoundationModels

/// Experiment: what is left for the model on the phone once the dictionary carries prepared content —
/// translating a phrase the learner typed and answering a free question about a word.
/// The answers are written out and scored on the Mac against reference answers (answer-experiment/).
public enum AnswerEval {
    public struct Item: Sendable {
        public let id: String
        public let word: String?      // nil = a phrase to translate
        public let text: String       // the phrase, or the question in the learner's language
    }

    public static let phrases: [String] = [
        "Ich habe keine Zeit.", "Es hängt davon ab, ob er kommt.", "Kannst du mir bitte helfen?", "Ich freue mich auf das Wochenende.",
        "Er hat mich gestern angerufen.", "Wir müssen morgen früh aufstehen.", "Das kommt nicht in Frage.", "Ich bin damit einverstanden.",
        "Sie kümmert sich um ihre Eltern.", "Könnten Sie das bitte wiederholen?", "Ich habe mich an das Wetter gewöhnt.",
        "Der Zug fährt um halb neun ab.", "Obwohl es regnet, gehen wir spazieren.", "Ich hätte gern einen Kaffee.",
        "Er tut so, als ob er nichts wüsste.", "Das ist mir egal.", "Ich drücke dir die Daumen.", "Wir haben uns lange nicht gesehen.",
        "Worauf wartest du?", "Ich bin gerade dabei, das Essen zu kochen.", "Sie hat den Termin leider absagen müssen.",
        "Je mehr ich lerne, desto besser verstehe ich.", "Mach dir keine Sorgen.", "Das Buch, das ich gerade lese, ist spannend.",
        "Ich bin auf dem Weg nach Hause.", "Er ist mit dem falschen Fuß aufgestanden.", "Wann sind Sie geboren?",
        "Ich nehme an dem Kurs teil.", "Lass uns das auf morgen verschieben.", "Es tut mir leid, dass ich zu spät bin.",
    ]

    public static let questions: [(word: String, ru: String, en: String)] = [
        ("warten", "С каким предлогом и падежом употребляется этот глагол?", "Which preposition and case does this verb take?"),
        ("Mädchen", "Почему это слово среднего рода?", "Why is this word neuter?"),
        ("helfen", "Какой падеж требует этот глагол?", "Which case does this verb take?"),
        ("gehen", "Как образуется Perfekt этого глагола?", "How is the Perfekt of this verb formed?"),
        ("kennen", "Чем этот глагол отличается от wissen?", "How does this verb differ from wissen?"),
        ("interessieren", "С каким предлогом употребляется sich interessieren?", "Which preposition goes with sich interessieren?"),
        ("Tisch", "Какое у этого слова множественное число?", "What is the plural of this word?"),
        ("weil", "Какой порядок слов после этого союза?", "What is the word order after this conjunction?"),
        ("denken", "Какие у этого глагола формы прошедшего времени?", "What are the past forms of this verb?"),
        ("Angst", "С каким предлогом употребляется это слово?", "Which preposition goes with this word?"),
        ("anrufen", "Это отделяемый глагол? Приведи пример.", "Is this a separable verb? Give an example."),
        ("seit", "Какой падеж после этого предлога?", "Which case follows this preposition?"),
    ]

    public static func items(_ lang: ExplainLang) -> [Item] {
        phrases.enumerated().map { Item(id: "P\($0.offset + 1)", word: nil, text: $0.element) } +
        questions.enumerated().map { Item(id: "Q\($0.offset + 1)", word: $0.element.word, text: lang == .ru ? $0.element.ru : $0.element.en) }
    }

    /// One tab-separated line per item: id, input, answer on one line, milliseconds.
    public static func run(engine: DictEngine, lang: ExplainLang, model: any LanguageModel,
                           progress: @Sendable ([String]) async -> Void = { _ in }) async -> [String] {
        var lines: [String] = []
        func oneLine(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: " ⏎ ").replacingOccurrences(of: "\t", with: " ") }
        for item in items(lang) {
            let context: ChatContext
            if let word = item.word {
                guard let entry = engine.retriever.retrieve(word).candidates.first?.entry else { continue }
                context = .entry(entry)
            } else {
                context = .phrase(item.text, engine.retriever.retrieve(item.text).wordHits)
            }
            let t0 = Date()
            var answer = ""
            do {
                let session = engine.chatSession(for: context, lang: lang, model: model, useTools: false)
                // A phrase goes as the app sends it (`phrasePrompt`, no reminder of the language).
                let phrase = item.word == nil
                let prompt = phrase ? engine.phrasePrompt(item.text, lang: lang) : item.text
                for try await snapshot in engine.stream(session, prompt: prompt, lang: lang, remindLanguage: !phrase) { answer = snapshot }
            } catch {
                answer = "ERROR: \(error.localizedDescription)"
            }
            lines.append([item.id, item.word.map { "\($0): \(item.text)" } ?? item.text, oneLine(answer),
                          String(format: "%.0f", Date().timeIntervalSince(t0) * 1000)].joined(separator: "\t"))
            await progress(lines)
        }
        return lines
    }
}
