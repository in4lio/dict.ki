import DictCore
import SwiftUI

/// The two sources a learner must be able to tell apart at a glance.
enum SourceStyle {
    case dictionary, model

    func tint(_ theme: Theme) -> Color { self == .dictionary ? theme.dictionary : theme.model }
    var icon: String { self == .dictionary ? "book.closed.fill" : "sparkles" }
}

/// Header line of a block: the source icon and, when there is one, the section title.
/// The book names the dictionary. A model block also says "Model" in words: the EU AI Act (art. 50) asks that people
/// know when an AI answers them, and an icon alone may not say it (second review, 26 December 2026).
struct SourceHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let style: SourceStyle
    var title: String?

    var body: some View {
        HStack(spacing: 6) {
            if style == .model {
                Image(systemName: style.icon).accessibilityHidden(true)
                Text([model.t("Модель", "Model"), title].compactMap { $0 }.joined(separator: " · "))
            } else {
                Image(systemName: style.icon).accessibilityLabel(model.t("Словарь", "Dictionary"))
                if let title { Text(title) }
            }
            Spacer(minLength: 0)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(style.tint(theme))
    }
}

/// Shared frame of a block with its source icon, so the origin is never carried by colour alone.
/// A dictionary block has the theme's surface: white in Munich 72, icy blue in Sapporo 72. A model block is tinted
/// violet in both, and Munich 72 adds a violet outline.
struct SourceFrame<Content: View>: View {
    @Environment(\.theme) private var theme
    let style: SourceStyle
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        let tint = style.tint(theme)
        let shape = RoundedRectangle(cornerRadius: theme.radius)
        VStack(alignment: .leading, spacing: 8) {
            SourceHeader(style: style, title: title)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill(tint), in: shape)
        .overlay {
            if style == .model && theme.isMunich { shape.strokeBorder(tint, lineWidth: 2) }
        }
    }

    private func fill(_ tint: Color) -> Color {
        style == .dictionary ? theme.surface : tint.opacity(0.10)
    }
}

struct BlockView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let block: Block

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch block.kind {
            case .card(let entry, let note, let homonyms):
                CardView(entry: entry, note: note, homonyms: homonyms)
            case .chooser(let candidates, let typed):
                ChooserView(candidates: candidates, typed: typed, blockID: block.id)
            case .dictionary(let title, let rows):
                SourceFrame(style: .dictionary, title: title) {
                    RowsView(rows: rows)
                    if model.canTranslateMore(in: block.id) {
                        // Sentences beyond the first six stay untranslated until the learner asks for them.
                        Button(model.t("Перевести ещё", "Translate more")) { model.translateMissing(in: block.id) }
                            .buttonStyle(CapsuleButtonStyle())
                            .accessibilityIdentifier("translateMoreButton")
                    }
                }
            case .words(let rows):
                SourceFrame(style: .dictionary, title: model.t("Слова", "Words")) { WordsView(rows: rows) }
            case .model(let title, let text, let streaming, _):
                // No extra "not checked" tag: being in the model block already says the model wrote it.
                SourceFrame(style: .model, title: title) {
                    if text.isEmpty && streaming {
                        ProgressView()
                    } else {
                        Text(Self.inline(text)).textSelection(.enabled)
                    }
                }
            case .user(let text):
                Text(text)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(theme.bubble, in: RoundedRectangle(cornerRadius: theme.radius))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            case .notice(let text):
                NoticeView(text: text)
            }
            if model.showTimings, let timing = block.timing {
                Text(timing).font(.caption2).foregroundStyle(theme.secondaryInk).monospacedDigit()
            }
        }
    }

    /// Models sometimes emit inline Markdown despite instructions; render it instead of showing asterisks.
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

struct CardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let entry: Entry
    let note: String?
    var homonyms: [Entry] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let note { Text(note).font(.footnote).foregroundStyle(theme.secondaryInk) }
            if let field = theme.field(Gender(code: entry.gender)) {
                // Munich 72: the word on the field of its gender, then the meaning and the key forms on white.
                VStack(alignment: .leading, spacing: 0) {
                    WordHeader(label: headerLabel, word: entry.lemma, spoken: entry.headword, field: field, fromDictionary: true)
                    VStack(alignment: .leading, spacing: 10) {
                        gloss(font: .title3)
                        if !labelledForms.isEmpty {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 6) { formCells }
                                VStack(alignment: .leading, spacing: 6) { formCells }
                            }
                        }
                        SourcesLink(entry: entry)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: theme.radius))
                .modifier(FavoriteSwipe(entry: entry))
            } else {
                // Sapporo 72: the part of speech stands where the word "Translation" used to be, as in Munich 72.
                SourceFrame(style: .dictionary, title: plainLabel) {
                    HStack(alignment: .center, spacing: Theme.speakerGap) {
                        FittedWord(text: entry.headword, size: 28, style: .title, shown: theme.worded(entry.headword, gender: entry.gender))
                        SpeakButton(text: entry.headword, font: .title3)
                    }
                    gloss(font: .body)
                    if !labelledForms.isEmpty {
                        Text(labelledForms.map { ($0.label.map { $0 + " " } ?? "") + $0.value }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(theme.secondaryInk).textSelection(.enabled)
                    }
                    SourcesLink(entry: entry)
                }
                .modifier(FavoriteSwipe(entry: entry))
            }
            if !homonyms.isEmpty {
                // One block for all other words with this spelling, under the same kind of header as the main card.
                VStack(alignment: .leading, spacing: 6) {
                    SourceHeader(style: .dictionary, title: model.t("Другие варианты перевода", "Other translations"))
                    ForEach(homonyms) { other in
                        if other.id != homonyms.first?.id { Divider() }
                        Button { model.switchTo(other, from: entry, others: homonyms) } label: {
                            // A small copy of the card: translation first, key forms in grey under it.
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .firstTextBaseline, spacing: 5) {
                                    variantTitle(other).font(.subheadline).multilineTextAlignment(.leading).lineLimit(2)
                                    if model.engine?.db.displayGloss(other, model.lang)?.ai == true { PreparedMark() }
                                }
                                if let forms = other.keyForms {
                                    Text(forms).font(.footnote).foregroundStyle(theme.secondaryInk).multilineTextAlignment(.leading)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(model.t("Открыть это слово", "Open this word"))
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
            }
        }
    }

    private var posName: String { PartOfSpeech.name(entry.pos, model.lang) }

    /// The line above the word in Sapporo 72: the part of speech, and for a noun its gender in words. The article
    /// is not repeated here, because this look writes it with the word itself ("die Arbeit").
    private var plainLabel: String {
        guard entry.pos == "noun" else { return posName }
        switch entry.gender {
        case "m": return posName + " · " + model.t("мужской род", "masculine")
        case "f": return posName + " · " + model.t("женский род", "feminine")
        case "n": return posName + " · " + model.t("средний род", "neuter")
        case "pl": return posName + " · " + model.t("только множественное число", "plural only")
        default: return posName
        }
    }

    @ViewBuilder private func gloss(font: Font) -> some View {
        if let gloss = model.engine?.db.displayGloss(entry, model.lang) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(gloss.text).font(font).textSelection(.enabled)
                if gloss.ai { PreparedMark() }
            }
        } else {
            Text(model.t("Перевода в словаре нет", "No translation in the dictionary")).font(.body).foregroundStyle(theme.secondaryInk)
        }
    }

    /// The line above the word in Munich 72: the article with the gender in words for a noun, else the part of speech.
    private var headerLabel: String {
        guard let article = entry.article else { return posName }
        switch entry.gender {
        case "m": return article + " · " + model.t("мужской род", "masculine")
        case "f": return article + " · " + model.t("женский род", "feminine")
        case "n": return article + " · " + model.t("средний род", "neuter")
        case "pl": return article + " · " + model.t("только множественное число", "plural only")
        default: return article + " · " + posName
        }
    }

    /// The key forms with what each one is. The dictionary stores them as one line in a fixed order: genitive and
    /// plural for a noun, present, past and perfect for a verb, comparative and superlative for an adjective.
    private var labelledForms: [(label: String?, value: String)] {
        guard let forms = entry.keyForms else { return [] }
        let parts = forms.components(separatedBy: " · ")
        let labels: [String]
        switch (entry.pos, parts.count) {
        case ("noun", 2): labels = ["Gen.", "Pl."]
        case ("noun", 1) where entry.gender == "pl": labels = ["Pl."]
        case ("verb", 3): labels = ["Präs.", "Prät.", "Perf."]
        case ("adj", 2): labels = ["Komp.", "Sup."]
        default: labels = []
        }
        return parts.enumerated().map { (labels.indices.contains($0.offset) ? labels[$0.offset] : nil, $0.element) }
    }

    @ViewBuilder private var formCells: some View {
        ForEach(Array(labelledForms.enumerated()), id: \.offset) { _, form in
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let label = form.label { Text(label).fontWeight(.semibold).foregroundStyle(theme.tint) }
                Text(form.value).textSelection(.enabled)
            }
            .font(.subheadline)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(theme.well, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    /// First line of a row in the "other variants" block: the translation, led by the word itself when its article
    /// differs from the card's (das Band next to die Band).
    private func variantTitle(_ other: Entry) -> Text {
        let gloss = model.engine?.db.displayGloss(other, model.lang)?.text
        guard other.headword != entry.headword else { return Text(gloss ?? other.headword) }
        let head = theme.worded(other.headword, gender: other.gender).fontWeight(.semibold)
        guard let gloss else { return head }
        return Text("\(head) — \(gloss)")
    }
}

enum PartOfSpeech {
    static func name(_ pos: String, _ lang: ExplainLang) -> String {
        let ru = ["noun": "существительное", "verb": "глагол", "adj": "прилагательное", "adv": "наречие", "prep": "предлог", "conj": "союз",
                  "pron": "местоимение", "det": "артикль/определитель", "num": "числительное", "intj": "междометие", "particle": "частица",
                  "phrase": "выражение", "other": "другое"]
        let en = ["adj": "adjective", "adv": "adverb", "prep": "preposition", "conj": "conjunction", "pron": "pronoun", "det": "determiner",
                  "num": "numeral", "intj": "interjection"]
        return lang == .ru ? (ru[pos] ?? pos) : (en[pos] ?? pos)
    }
}

struct ChooserView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let candidates: [Candidate]
    /// What the learner typed, and which block of the feed this list is: the pick replaces this list only.
    let typed: String
    let blockID: UUID

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.t("Что вы имели в виду?", "Which one did you mean?")).font(.headline)
            ForEach(candidates) { c in
                Button { model.choose(c, typed: typed, from: blockID) } label: {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                theme.worded(c.entry.headword, gender: c.entry.gender).font(.body.weight(.semibold))
                                Text(PartOfSpeech.name(c.entry.pos, model.lang)).font(.caption).foregroundStyle(theme.secondaryInk)
                            }
                            if let form = matchedForm(c) {
                                // Why this word is offered: the input resembles, or is, one of its forms.
                                Text(model.t("форма: \(form)", "form: \(form)")).font(.caption).foregroundStyle(theme.secondaryInk)
                            }
                            if let g = model.engine?.db.displayGloss(c.entry, model.lang) {
                                HStack(alignment: .firstTextBaseline, spacing: 5) {
                                    Text(g.text).font(.subheadline).foregroundStyle(theme.secondaryInk).lineLimit(2).multilineTextAlignment(.leading)
                                    if g.ai { PreparedMark() }
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

extension ChooserView {
    /// The spelling the search matched, when it is an inflected form and not the word's dictionary form
    /// ("jenen" for jener, "Hexen" for die Hexe).
    func matchedForm(_ c: Candidate) -> String? {
        let form: String
        switch c.match {
        case .form(let f): form = f
        case .fuzzy(_, let f): form = f
        default: return nil
        }
        return Norm.de(form) == Norm.de(c.entry.lemma) ? nil : form
    }
}

/// The words of a typed sentence, each with its meaning. The German words are bold and of the size of the meanings
/// beside them: in the list of rows they were hard to make out (the owner's review of 15 December 2026), and one
/// size larger they were too heavy (the owner, 16 December 2026).
struct WordsView: View {
    @Environment(\.theme) private var theme
    let rows: [DictRow]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
            ForEach(rows) { row in
                GridRow {
                    theme.worded(row.label ?? "", gender: row.gender).font(.body.weight(.semibold))
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(row.value).font(.body).foregroundStyle(theme.secondaryInk)
                        if row.ai { PreparedMark() }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .textSelection(.enabled)
    }
}

struct RowsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let rows: [DictRow]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if let label = row.label, !label.isEmpty {
                            if row.value.isEmpty {
                                Text(label).font(.body.weight(.medium))
                            } else {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                                        Text(label).font(.footnote).foregroundStyle(theme.secondaryInk)
                                        // The model wrote this row's German too, not only its translation, and the
                                        // mark says so where the row begins. The translation keeps its own mark.
                                        if row.written { PreparedMark() }
                                    }
                                    .frame(minWidth: 96, alignment: .leading)
                                    sentence(row)
                                    if row.speak {
                                        Spacer(minLength: 0)
                                        SpeakButton(text: row.value)
                                    }
                                }
                            }
                        } else if !row.value.isEmpty {
                            if row.speak {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    sentence(row)
                                    Spacer(minLength: 0)
                                    SpeakButton(text: row.value)
                                }
                            } else {
                                sentence(row)
                            }
                        }
                    }
                    // In front of the translation under it. The system's selection of that translation reaches a
                    // little over its own frame, and from the front it would take the long presses on the last
                    // line of the German above.
                    .zIndex(1)
                    // A translation the model on the phone writes stands in the same place as one from the
                    // dictionary, under its own sentence, with the model's mark.
                    if let tr = row.translation {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(tr).font(.subheadline).foregroundStyle(theme.secondaryInk)
                            if row.live { PreparedMark(live: true) } else if row.ai { PreparedMark() }
                        }
                    } else if row.pending {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(model.t("переводится…", "translating…")).font(.subheadline).foregroundStyle(theme.secondaryInk)
                            PreparedMark(live: true)
                        }
                    }
                }
                .textSelection(.enabled)
                .modifier(SourcesRowAction(row: row))
            }
        }
    }

    /// The German of a row. Where the dictionary's sources know the row, a long press on a word selects it as
    /// anywhere, and the menu that comes up offers "Sources" after the system's own items: the sheet opens at this
    /// row. No control is added to the row for it (the owner, 26 December 2026).
    @ViewBuilder private func sentence(_ row: DictRow) -> some View {
        if let source = row.source, model.sources != nil {
            MenuText(text: row.value, tint: theme.tint,
                     item: .init(title: model.t("Источники", "Sources"), symbol: "text.book.closed") {
                         model.showSources(of: source.entryID, at: source, in: row.madeIn)
                     })
        } else {
            Text(row.value).font(.body)
        }
    }
}

/// The way from a card to where its entry comes from: the sheet "Sources" lists the Wiktionary pages the entry is
/// made of and, for a quotation among its examples, the source where the Wiktionary data has one. The owner chose it
/// over a list on the card (26 December 2026): the card stays readable. It is shown only when the app carries the
/// sources of this very dictionary (`AppModel.sources`).
struct SourcesLink: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let entry: Entry

    var body: some View {
        if model.sources != nil {
            Button { model.showSources(of: entry.id) } label: {
                Text(model.t("Источники", "Sources")).font(.footnote).tapArea()
            }
            .tint(theme.tint)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityHint(model.t("Показывает, откуда взята статья", "Shows where this entry comes from"))
            .accessibilityIdentifier("sourcesLink")
        }
    }
}

/// Marks dictionary content that a large language model prepared when the dictionary was built
/// (a translation, a gloss, a government pattern). The same sparkles as the model block, small.
struct PreparedMark: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    /// The model on the phone wrote this just now; otherwise a large model prepared it when the dictionary was built.
    var live = false
    var body: some View {
        Image(systemName: SourceStyle.model.icon)
            .font(.caption2)
            .foregroundStyle(theme.model)
            .accessibilityLabel(live ? model.t("перевод модели", "translated by the model") : model.t("подготовлено ИИ", "prepared by AI"))
    }
}

struct NoticeView: View {
    @Environment(\.theme) private var theme
    let text: String
    var body: some View {
        Label(text, systemImage: "info.circle")
            .font(.footnote)
            .foregroundStyle(theme.secondaryInk)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.bubble, in: RoundedRectangle(cornerRadius: theme.radius))
    }
}
