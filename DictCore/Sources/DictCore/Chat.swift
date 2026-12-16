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

    /// Streams cumulative text for one turn of a session.
    public func stream(_ session: LanguageModelSession, prompt: String, lang: ExplainLang, maxTokens: Int = 260) -> AsyncThrowingStream<String, Error> {
        // Smaller models drift into German when the record and the word are German; a closing reminder keeps the language.
        let prompt = prompt + (lang == .ru ? "\n(Ответь по-русски.)" : "\n(Answer in English.)")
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
