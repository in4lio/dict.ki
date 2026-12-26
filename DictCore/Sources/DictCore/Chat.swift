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

    /// A question about a phrase or about a word the dictionary lacks, sent to a dialogue that starts anew: after
    /// another model was chosen, after an error, or when the phrase was looked up without a model. That dialogue has
    /// not seen the first turn, so the question names what it is about (the second review, 19 December 2026). A word
    /// of the dictionary needs nothing: its record is in the instructions.
    public func followUpPrompt(_ question: String, context: ChatContext, lang: ExplainLang) -> String {
        switch context {
        case .entry: return question
        case .phrase(let phrase, _):
            return lang == .ru ? "Вопрос о фразе «\(phrase)»: \(question)" : "A question about the phrase “\(phrase)”: \(question)"
        case .unknown(let word):
            return lang == .ru ? "Вопрос о слове «\(word)»: \(question)" : "A question about the word “\(word)”: \(question)"
        }
    }

    /// Streams cumulative text for one turn of a session.
    public func stream(_ session: LanguageModelSession, prompt: String, lang: ExplainLang, maxTokens: Int = 260,
                       remindLanguage: Bool = true) -> AsyncThrowingStream<String, Error> {
        // Smaller models drift into German when the record and the word are German; a closing reminder keeps the language.
        let prompt = remindLanguage ? prompt + (lang == .ru ? "\n(Ответь по-русски.)" : "\n(Answer in English.)") : prompt
        return AsyncThrowingStream { continuation in
            let id = UUID()
            let task = Task {
                defer { Generations.shared.remove(id) }
                do {
                    let stream = session.streamResponse(to: prompt, options: GenerationOptions(temperature: 0.3, maximumResponseTokens: maxTokens))
                    for try await snapshot in stream { continuation.yield(snapshot.content) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            Generations.shared.add(id, task)
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Compiles the model's kernels ahead of the first query. Apple's model gets the system's prewarm. An open model
    /// writes a word to a short prompt instead: the library's own prewarm runs out of reach to its end, and it loads
    /// the model again if the model was unloaded meanwhile (the second review, 19 December 2026). The word is written
    /// as an answer (`Generations`), so choosing another model stops it and waits for it. Call it once the model has
    /// loaded. The task tells whether the model answered. A model that has just downloaded must answer before the
    /// models it replaces are deleted, because a model can load and still fail at its first answer (the third review).
    /// Why it failed goes to the model log: the app tells the learner in its own words (`ModelIssue`).
    @discardableResult
    public func prewarm(model: any LanguageModel) -> Task<FirstAnswer, Never> {
        let session = LanguageModelSession(model: model, instructions: Self.resolverInstructions)
        guard !(model is SystemLanguageModel) else {
            session.prewarm()
            return Task { .answered }
        }
        let probe = LanguageModelSession(model: model, instructions: "Reply with one word.")
        let word = stream(probe, prompt: "Hallo", lang: .en, maxTokens: 8, remindLanguage: false)
        return Task {
            do {
                var text = ""
                for try await snapshot in word { text = snapshot }
                if Task.isCancelled { return .stopped }
                // A model can end its answer at once, without a word: that is no answer.
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    ModelLog.note("first answer: no text")
                    return .failed
                }
                return .answered
            } catch is CancellationError {
                return .stopped
            } catch {
                ModelLog.note("first answer: \(ModelLog.clean(error.localizedDescription))")
                return .failed
            }
        }
    }
}

/// How the one-word answer of `prewarm` ended.
public enum FirstAnswer: Sendable {
    case answered
    /// Stopped before it ended: another model was chosen, or the models are about to be unloaded.
    case stopped
    case failed
}

/// The answers the models are writing now, from `stream` and `answer`. A model stays in memory until its answer has
/// ended, also after it is unloaded, so the app stops them and waits before it checks the memory for another model
/// (19 December 2026).
public final class Generations: @unchecked Sendable {
    public static let shared = Generations()
    private let lock = NSLock()
    private var running: [UUID: Task<Void, Never>] = [:]

    func add(_ id: UUID, _ task: Task<Void, Never>) { lock.withLock { running[id] = task } }
    func remove(_ id: UUID) { _ = lock.withLock { running.removeValue(forKey: id) } }

    /// Cancels every answer being written and waits until all of them have ended. An answer that ended before it was
    /// added stays listed until this runs; waiting for it costs nothing.
    public func stopAll() async {
        let tasks = lock.withLock { running }
        for task in tasks.values { task.cancel() }
        for task in tasks.values { await task.value }
        lock.withLock { for id in tasks.keys { running[id] = nil } }
    }
}
