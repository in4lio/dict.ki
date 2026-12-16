import Foundation
import FoundationModels
import HuggingFace
import MLXFoundationModels
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

@Generable
struct Pick {
    @Guide(description: "Number of the candidate the user meant, or 0 if none fits")
    let choice: Int
}

func run(_ name: String, _ cfg: ModelConfiguration) async {
    print("=== \(name) ===")
    let model = #huggingFaceLanguageModel(configuration: cfg, capabilities: [.guidedGeneration])
    let t0 = Date()
    do {
        let s1 = LanguageModelSession(model: model, instructions: "You are a German dictionary assistant. Answer briefly.")
        let r1 = try await s1.respond(to: "Переведи на русский: «Es hängt davon ab, ob er kommt.» Ответь только переводом.",
                                      options: GenerationOptions(temperature: 0.1, maximumResponseTokens: 80))
        print(String(format: "load+first answer %.1fs", Date().timeIntervalSince(t0)), "::", r1.content, "| out tok", r1.usage.output.totalTokenCount)
        for q in ["Что значит «abhängen» и с каким предлогом употребляется? Одно предложение по-русски.",
                  "What does the German noun 'Mädchen' mean and what is its article? One sentence."] {
            let s = LanguageModelSession(model: model, instructions: "You are a German dictionary assistant. Answer briefly.")
            let t = Date()
            let r = try await s.respond(to: q, options: GenerationOptions(temperature: 0.1, maximumResponseTokens: 80))
            let dt = Date().timeIntervalSince(t)
            print(String(format: "%.2fs, %d out tok (%.0f tok/s)", dt, r.usage.output.totalTokenCount, Double(r.usage.output.totalTokenCount) / dt), "::", r.content)
        }
        let s3 = LanguageModelSession(model: model, instructions: "You match a learner's possibly misspelled German input to dictionary candidates.")
        let t3 = Date()
        let r3 = try await s3.respond(to: "Input: \"abhengen\"\nCandidates:\n1. abhängen (verb) — to depend\n2. anhängen (verb) — to attach\n3. abfangen (verb) — to intercept\nWhich candidate did the user mean?", generating: Pick.self,
                                      options: GenerationOptions(temperature: 0.0, maximumResponseTokens: 20))
        print(String(format: "guided %.2fs", Date().timeIntervalSince(t3)), "choice =", r3.content.choice, "| in tok", r3.usage.input.totalTokenCount, "out tok", r3.usage.output.totalTokenCount)
    } catch {
        print("ERROR:", error)
    }
}

let which = CommandLine.arguments.dropFirst().first ?? "qwen35"
switch which {
case "qwen35": await run("Qwen3.5-2B-4bit", LLMRegistry.qwen3_5_2b_4bit)
case "gemma4e2b": await run("gemma-4-e2b-it-4bit", LLMRegistry.gemma4_e2b_it_4bit)
case "gemma4e4b": await run("gemma-4-e4b-it-4bit", LLMRegistry.gemma4_e4b_it_4bit)
case "qwen3_4b": await run("Qwen3-4B-4bit", LLMRegistry.qwen3_4b_4bit)
default: print("unknown model key")
}
