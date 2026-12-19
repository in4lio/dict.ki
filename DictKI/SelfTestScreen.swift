import DictCore
import Observation
import SwiftUI

@MainActor
@Observable
final class SelfTestRunner {
    var results: [TestResult] = []
    var summary: TestSummary?
    var running = false
    var modelName = ""

    func run(_ model: AppModel) async {
        guard let engine = model.engine, !running else { return }
        running = true; results = []; summary = nil
        let lm = await model.usableModel()
        modelName = lm == nil ? model.t("без модели", "no model") : model.modelChoice.displayName
        if lm != nil {
            switch model.lookupMode {
            case .searchOnly: modelName += model.t(" (только поиск по словарю)", " (dictionary search only)")
            case .hybrid: modelName += model.t(" (модель при сомнении)", " (model when unsure)")
            case .modelAlways: modelName += model.t(" (модель решает каждый запрос)", " (model decides every query)")
            }
        }
        let s = await SelfTest.run(engine: engine, lang: model.lang, model: lm, modelName: modelName, mode: model.lookupMode) { r in
            await MainActor.run { self.results.append(r) }
        }
        summary = s
        running = false
        try? report(s).write(to: URL.documentsDirectory.appending(path: "selftest.txt"), atomically: true, encoding: .utf8)
    }

    func report(_ s: TestSummary) -> String {
        var lines = ["model: \(modelName)", "correct: \(s.passed)/\(s.total); instant search alone: \(s.instantPassed)/\(s.total)",
                     "held-out inputs only: \(s.heldOut.passed)/\(s.heldOut.total); instant search alone: \(s.heldOut.instantPassed)/\(s.heldOut.total)",
                     String(format: "time per lookup ms: median %.0f, p90 %.0f, max %.0f; over 5 s: %d", s.medianMs, s.p90Ms, s.maxMs, s.overBudget)]
        for c in s.byCategory { lines.append("  \(c.category): \(c.passed)/\(c.total)") }
        for r in s.results { lines.append(String(format: "%@ %@ -> %@ (%.0f ms)", r.passed ? "OK  " : "FAIL", r.test.input, r.got, r.totalMs)) }
        return lines.joined(separator: "\n")
    }
}

struct SelfTestScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var runner = SelfTestRunner()

    var body: some View {
        List {
            Section {
                Button(runner.running ? model.t("Идёт проверка…", "Running…") : model.t("Запустить", "Run")) { Task { await runner.run(model) } }
                    .disabled(runner.running)
                ModelStatusLine()
            } footer: {
                Text(model.t("Проверяет поиск на наборе неточных вводов. Показывает точность и время с выбранной моделью.",
                             "Checks the search on a set of imprecise inputs. Shows accuracy and timing with the selected model."))
                    .foregroundStyle(theme.secondaryInk)
            }
            .listRowBackground(theme.surface)
            if let s = runner.summary {
                Section(model.t("Итог", "Summary")) {
                    LabeledContent(model.t("Верно", "Correct"), value: "\(s.passed) / \(s.total)")
                    LabeledContent(model.t("Мгновенный поиск без модели", "Instant search without a model"), value: "\(s.instantPassed) / \(s.total)")
                    LabeledContent(model.t("Из них слепой набор", "Of these, the held-out set"), value: "\(s.heldOut.passed) / \(s.heldOut.total)")
                    LabeledContent(model.t("Время: медиана", "Time: median"), value: seconds(s.medianMs))
                    LabeledContent(model.t("Время: 90% запросов до", "Time: 90% of lookups under"), value: seconds(s.p90Ms))
                    LabeledContent(model.t("Время: максимум", "Time: maximum"), value: seconds(s.maxMs))
                    LabeledContent(model.t("Дольше 5 секунд", "Over 5 seconds"), value: "\(s.overBudget)")
                    ForEach(s.byCategory, id: \.category) { c in
                        LabeledContent(c.category, value: "\(c.passed) / \(c.total)")
                    }
                }
                .listRowBackground(theme.surface)
            }
            if !runner.results.isEmpty {
                Section(model.t("Запросы", "Lookups")) {
                    ForEach(runner.results) { r in
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: r.passed ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(r.passed ? .green : .red)
                                .accessibilityLabel(r.passed ? model.t("верно", "correct") : model.t("ошибка", "wrong"))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.test.input).font(.body.weight(.medium))
                                Text("→ \(r.got)").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Text(seconds(r.totalMs)).font(.footnote).monospacedDigit().foregroundStyle(r.totalMs > 5000 ? .red : .secondary)
                        }
                    }
                }
                .listRowBackground(theme.surface)
            }
        }
        .themedList(theme)
        .navigationTitle(model.t("Самопроверка", "Self-test"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func seconds(_ ms: Double) -> String {
        ms < 1000 ? String(format: model.t("%.0f мс", "%.0f ms"), ms) : String(format: model.t("%.1f с", "%.1f s"), ms / 1000)
    }
}
