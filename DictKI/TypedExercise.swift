import DictCore
import SwiftUI

// The typed exercise on the session screen: the field with its buttons at the bottom, above the keyboard, and what
// the checker found under the verdict. The rules of the check live in DictCore (`TypedResult`).

/// One typed answer on the session screen, from the first letter to "My answer is right too".
struct TypedAttempt {
    var text = ""
    var result: TypedResult?
    /// The learner counted the answer as right after the checker had not.
    var overruled = false
    /// The session and the progress before the answer, for "My answer is right too".
    var before: (session: TrainerSession, progress: TrainerProgress)?
    /// A right noun was typed without its article: der, die and das are offered before the answer is checked.
    var choosingArticle = false
    /// What the summary counted for this answer, taken back if the learner counts the answer as right.
    var counted: [MistakeKind] = []

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// The field for the answer, the letters a phone keyboard hides behind a long press, and the button that checks.
/// It stands at the bottom of the screen, where the "Next" button stands after the answer, so the keyboard pushes it
/// up and never covers it.
struct TypedInputBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @Binding var text: String
    let reference: TypedReference
    let check: () -> Void
    @State private var selection: TextSelection? = nil
    @FocusState private var focused: Bool
    /// When the bar came up. "I don't know" stands where "Next" stood, so the second tap of a quick double tap on
    /// "Next" would land on it and count a mistake the learner never made.
    @State private var shownAt = ContinuousClock.now

    private static let letters = ["ä", "ö", "ü", "ß"]

    var body: some View {
        VStack(spacing: 10) {
            // No autocorrection, capitals or suggestions: the learner's own spelling is what is checked.
            TextField("", text: $text, selection: $selection, prompt: Text(hint).foregroundStyle(theme.placeholder))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .writingToolsBehavior(.disabled)
                .submitLabel(.done)
                .focused($focused)
                .onSubmit(submit)
                // A pasted page is cut to what the checker reads at all, so that it is not kept, shown or read out whole.
                .onChange(of: text) { _, new in
                    if new.utf8.count > TypedResult.maxBytes { text = TypedResult.clipped(new, to: TypedResult.maxBytes / 4 - 1) }
                }
                .accessibilityLabel(app.t("Ответ по-немецки", "Answer in German"))
                .accessibilityIdentifier("typedAnswerField")
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: radius))
                .overlay {
                    // The search field's look: in Munich 72 a field for typing has the outline of everything tappable.
                    if theme.isMunich { RoundedRectangle(cornerRadius: radius).strokeBorder(theme.tint, lineWidth: 2) }
                }
            // The letters beside the button while they fit; at a large text size the button goes under them.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    letterButtons
                    checkButton
                }
                VStack(spacing: 10) {
                    HStack(spacing: 6) {
                        letterButtons
                        Spacer(minLength: 0)
                    }
                    checkButton
                }
            }
        }
        .padding(16)
        .task {
            // The keyboard comes up by itself: typing is the whole exercise. A moment later, once the screen is in place.
            try? await Task.sleep(for: .milliseconds(300))
            focused = true
        }
    }

    private var radius: CGFloat { theme.isMunich ? theme.radius : 12 }

    /// What to type, in the empty field. It names the parts and not the words, so it does not give "sich" away.
    private var hint: String {
        switch (reference.article != nil, reference.prep != nil) {
        case (true, true): return app.t("Артикль, слово, предлог", "Article, word, preposition")
        case (true, false): return app.t("Артикль и слово", "Article and word")
        case (false, true): return app.t("Слово и предлог", "Word and preposition")
        case (false, false): return app.t("По-немецки", "In German")
        }
    }

    @ViewBuilder private var letterButtons: some View {
        ForEach(Self.letters, id: \.self) { letter in
            Button { insert(letter) } label: { Text(letter).frame(minWidth: 22) }
                .buttonStyle(CapsuleButtonStyle())
                .accessibilityLabel(app.t("Вставить \(letter)", "Insert \(letter)"))
        }
    }

    /// The screen's one main action. With nothing typed it says "I don't know": the answer then counts as wrong and
    /// the right one is shown, without making the learner type something to get there.
    private var checkButton: some View {
        Button {
            // the monotonic clock: a clock set back while the field is open would hold the button for that long
            if ContinuousClock.now - shownAt >= .milliseconds(500) { check() }
        } label: {
            Text(text.trimmingCharacters(in: .whitespaces).isEmpty ? app.t("Не знаю", "I don't know") : app.t("Проверить", "Check"))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).tint(theme.buttonFill)
        .controlSize(.large)
        .accessibilityIdentifier("typedCheckButton")
    }

    /// Return checks too, but not an empty field: a stray tap on return is not "I don't know".
    private func submit() {
        if text.trimmingCharacters(in: .whitespaces).isEmpty { focused = true } else { check() }
    }

    /// Puts the letter where the cursor is, in place of a selection, or at the end when the field has no cursor.
    private func insert(_ letter: String) {
        // UTF-16 offsets: the field's indices may come from a string bridged from UIKit.
        let length = text.utf16.count
        if case .selection(let range) = selection?.indices {
            let lower = range.lowerBound.utf16Offset(in: text), upper = range.upperBound.utf16Offset(in: text)
            if 0 <= lower && lower <= upper && upper <= length {
                text.replaceSubrange(String.Index(utf16Offset: lower, in: text)..<String.Index(utf16Offset: upper, in: text), with: letter)
                selection = TextSelection(insertionPoint: String.Index(utf16Offset: lower + letter.utf16.count, in: text))
                focused = true
                return
            }
        }
        text += letter
        selection = TextSelection(insertionPoint: text.endIndex)
        focused = true
    }
}

/// What the checker found, under the verdict: the answer as typed with its wrong parts struck through, the right
/// answer with the parts that differ in bold, a line for each thing to know, and "My answer is right too".
struct TypedFeedback: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    let reference: TypedReference
    let attempt: TypedAttempt
    let overrule: () -> Void

    var body: some View {
        if let result = attempt.result {
            VStack(alignment: .leading, spacing: 6) {
                // A right answer typed as the reference has it needs no more than the verdict.
                if !result.isRight || result.spelling != .exact || result.capital || attempt.overruled {
                    if !attempt.isEmpty {
                        Text(typedLine(result))
                            .accessibilityLabel(typedLabel(result))
                    }
                    Text(referenceLine(result))
                }
                ForEach(remarks(result), id: \.self) { remark in
                    Text(remark).font(.footnote).foregroundStyle(theme.secondaryInk)
                }
                if attempt.overruled {
                    Text(app.t("Засчитано как верный ответ. Он сохранён, чтобы проверку можно было поправить.",
                               "Counted as right. Your answer is kept, so that the check can be corrected."))
                        .font(.footnote).foregroundStyle(theme.secondaryInk)
                } else if !result.isRight && !attempt.isEmpty {
                    // A secondary action: the screen's main one stays "Next".
                    Button(app.t("Мой ответ тоже верен", "My answer is right too"), action: overrule)
                        .buttonStyle(CapsuleButtonStyle())
                        .padding(.top, 4)
                        .accessibilityIdentifier("typedOverruleButton")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func label(_ text: String) -> AttributedString {
        var label = AttributedString(text + "  ")
        label.font = Font.subheadline
        label.foregroundColor = theme.secondaryInk
        return label
    }

    /// The answer as typed. A wrong part is struck through on a red wash, so the mark does not rest on colour alone;
    /// an accepted typo is underlined.
    private func typedLine(_ result: TypedResult) -> AttributedString {
        var line = label(app.t("Ваш ответ:", "Your answer:"))
        for (index, piece) in result.pieces.enumerated() {
            // The space stays out of the marks, so a struck-through word does not reach for its neighbour.
            if index > 0 { line.append(AttributedString(" ")) }
            var part = AttributedString(piece.text)
            part.font = Font.body.weight(.medium)
            if !piece.right {
                part.strikethroughStyle = Text.LineStyle.single
                part.backgroundColor = Color.red.opacity(0.12)
            } else if piece.part == .word && result.spelling == .typo {
                part.underlineStyle = Text.LineStyle.single
            }
            line.append(part)
        }
        return line
    }

    /// The right answer. The parts the learner got wrong, or spelled otherwise, are bold on a green wash.
    private func referenceLine(_ result: TypedResult) -> AttributedString {
        var line = label(app.t("Правильно:", "Right answer:"))
        let word = result.wrong.contains(.word) || result.spelling == .typo || result.capital
        let parts: [(String?, Bool)] = [
            (reference.article, result.wrong.contains(.article)),
            (reference.sich.map { $0 == .required ? "sich" : "(sich)" }, result.wrong.contains(.sich)),
            (reference.word, word),
            (reference.prep, result.wrong.contains(.preposition)),
        ]
        var first = true
        for case let (text?, marked) in parts {
            if !first { line.append(AttributedString(" ")) }
            var part = AttributedString(text)
            part.font = Font.body.weight(marked ? .bold : .medium)
            if marked { part.backgroundColor = Color.green.opacity(0.14) }
            line.append(part)
            first = false
        }
        return line
    }

    private func typedLabel(_ result: TypedResult) -> String {
        let names: [TypedResult.Part: String] = [
            .article: app.t("артикль", "article"), .sich: "sich", .word: app.t("слово", "word"), .preposition: app.t("предлог", "preposition"),
        ]
        let answer = app.t("Ваш ответ: ", "Your answer: ") + TypedResult.clipped(attempt.text)
        guard !result.wrong.isEmpty else { return answer }
        return answer + ". " + app.t("Неверно: ", "Wrong: ") + result.wrong.compactMap { names[$0] }.joined(separator: ", ")
    }

    /// A line for each thing the learner should know: which part was wrong and why, or that a typo or a small letter
    /// was let through.
    private func remarks(_ result: TypedResult) -> [String] {
        guard !attempt.isEmpty else { return [] }
        var lines: [String] = []
        let mine = { (part: TypedResult.Part) in result.piece(part)?.text }
        if result.wrong.contains(.article) {
            if let article = reference.article {
                if let typed = mine(.article) {
                    lines.append(app.t("Артикль — \(article), а не \(typed).", "The article is \(article), not \(typed)."))
                } else {
                    lines.append(app.t("Существительное пишется с артиклем: \(article).", "A noun is typed with its article: \(article)."))
                }
            } else {
                lines.append(app.t("Артикль здесь не нужен.", "No article here."))
            }
        }
        if result.wrong.contains(.sich) {
            if reference.sich == nil {
                lines.append(app.t("Глагол не возвратный: sich не нужен.", "The verb is not reflexive: no sich."))
            } else if let typed = mine(.sich) {
                lines.append(app.t("В начальной форме — sich, а не \(typed).", "The dictionary form has sich, not \(typed)."))
            } else {
                lines.append(app.t("Глагол возвратный: нужен sich.", "The verb is reflexive: it takes sich."))
            }
        }
        if result.wrong.contains(.word) {
            switch result.spelling {
            case .umlaut:
                lines.append(app.t("Умлаут и ß — отдельные буквы: ошибка в них не опечатка.",
                                   "An umlaut or ß is a letter of its own: a mistake in it is not a typo."))
            case .otherWord:
                if let typed = mine(.word) { lines.append(app.t("«\(typed)» — другое слово.", "“\(typed)” is another word.")) }
            case .short:
                lines.append(app.t("В коротком слове одна буква уже делает другое слово.", "In a short word one letter makes another word."))
            case .grammar:
                lines.append(app.t("Артикль или предлог во фразе пишется точно: ошибка в нём не опечатка.",
                                   "An article or a preposition in a phrase is typed exactly: a slip in it is not a typo."))
            default:
                if mine(.word) == nil { lines.append(app.t("Не хватает самого слова.", "The word itself is missing.")) }
            }
        }
        if result.wrong.contains(.preposition) {
            if let prep = reference.prep {
                if let typed = mine(.preposition) {
                    lines.append(app.t("Предлог — \(prep), а не \(typed).", "The preposition is \(prep), not \(typed)."))
                } else {
                    lines.append(app.t("Нужен предлог: \(prep).", "The preposition is missing: \(prep)."))
                }
            } else {
                lines.append(app.t("Предлог здесь не нужен.", "No preposition here."))
            }
        }
        if result.spelling == .typo {
            lines.append(app.t("Опечатка засчитана. Пишется: \(reference.word).", "Typo let through. It is spelled \(reference.word)."))
        }
        if result.capital {
            lines.append(app.t("Существительные пишутся с большой буквы: \(reference.word).", "Nouns take a capital letter: \(reference.word)."))
        }
        return lines
    }
}
