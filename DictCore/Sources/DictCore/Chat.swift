import Foundation
import FoundationModels

/// What the dialogue under the card is about. One dialogue per word; Next starts a new one.
public enum ChatContext: Sendable {
    case entry(Entry)
    case phrase(String, [WordHit])
    case unknown(String)
}

extension DictEngine {
    /// A session that keeps the dialogue about one word, so follow-up questions see earlier answers.
    public func chatSession(for context: ChatContext, lang: ExplainLang, model: any LanguageModel, useTools: Bool) -> LanguageModelSession {
        let instructions: String
        switch context {
        case .entry(let entry): instructions = answerPrompt(.question("", entry: entry), lang: lang).instructions
        case .phrase(let phrase, let hits): instructions = answerPrompt(.phrase(phrase, wordHits: hits), lang: lang).instructions
        case .unknown(let word): instructions = answerPrompt(.unknownWord(word), lang: lang).instructions
        }
        let tools: [any Tool] = useTools ? [DictionaryLookupTool(engine: self, lang: lang)] : []
        return LanguageModelSession(model: model, tools: tools, instructions: instructions)
    }

    /// The first turn of a dialogue about a phrase. The phrase is marked as text to translate, so that a question or a
    /// request in it is translated, not answered ("Kannst du mir bitte helfen?" got "Конечно, помогу."); with a bare
    /// "Переведи:" Gemma 4 E2B returned "Wie spät ist es?" untranslated. The turn goes to `stream` without the reminder
    /// of the answer language: a Russian or English phrase is put into German.
    public func phrasePrompt(_ phrase: String, lang: ExplainLang) -> String {
        lang == .ru ? "Переведи эту фразу: «\(phrase)»" : "Translate this phrase: “\(phrase)”"
    }

    /// Streams cumulative text for one turn of a session.
    public func stream(_ session: LanguageModelSession, prompt: String, lang: ExplainLang, maxTokens: Int = 260,
                       remindLanguage: Bool = true) -> AsyncThrowingStream<String, Error> {
        // Smaller models drift into German when the record and the word are German; a closing reminder keeps the language.
        let prompt = remindLanguage ? prompt + (lang == .ru ? "\n(Ответь по-русски.)" : "\n(Answer in English.)") : prompt
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let stream = session.streamResponse(to: prompt, options: GenerationOptions(temperature: 0.3, maximumResponseTokens: maxTokens))
                    for try await snapshot in stream { continuation.yield(snapshot.content) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Loads the model's weights and compiles its kernels ahead of the first query.
    public func prewarm(model: any LanguageModel) {
        LanguageModelSession(model: model, instructions: Self.resolverInstructions).prewarm()
    }
}
