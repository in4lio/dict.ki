import DictCore
import SwiftUI

/// What the sheet "Sources" opens with: an entry of the dictionary and, when it is opened from a row, that row.
struct SourcesTarget: Identifiable, Hashable {
    let entryID: Int64
    var row: SourceRow?
    /// The language the row's block of the feed was made in. The block keeps its translations when the app's
    /// language changes, so what the sheet says of a translation is said of that language's. nil: the app's own.
    var lang: ExplainLang?
    var id: Self { self }
}

/// The sheet "Sources": where an entry of the dictionary comes from. It shows what the page of our website showed and
/// reads it from a file in the app, so it needs no network; only the links to Wiktionary's pages and to their
/// histories open the browser (docs/decisions.md, 26 December 2026).
struct SourcesScreen: View {
    @Environment(\.dismiss) private var dismiss
    let target: SourcesTarget

    var body: some View {
        NavigationStack {
            SourcesPage(target: target, close: { dismiss() })
                // An expression leads one page deeper, to the sources of its own entry.
                .navigationDestination(for: SourcesTarget.self) { SourcesPage(target: $0, close: { dismiss() }) }
        }
    }
}

private struct SourcesPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let target: SourcesTarget
    /// Closes the sheet. A page pushed onto the stack cannot ask for it itself: its own `dismiss` goes one page back.
    let close: () -> Void
    @State private var content = Loaded.loading
    /// The page has been brought to its row. It is done once: a return from a deeper page leaves the place alone.
    @State private var placed = false
    /// What the page goes to is laid out, and can be found from now on.
    @State private var found = false
    /// The height of the row the page goes to, and of the part of the page in sight under the navigation bar. A row
    /// that fits there is brought to the middle. A taller one begins at the top: in the middle, its sentence was
    /// out of sight above.
    @State private var rowHeight: CGFloat?
    @State private var sight: CGFloat?
    /// Where VoiceOver stands on the page: it is sent to the row the sheet was opened at.
    @AccessibilityFocusState private var spoken: SourceRow?
    /// A sheet that comes up takes VoiceOver to its first element by itself, which may happen before VoiceOver
    /// follows to the row it was sent to. So the first place VoiceOver comes to is looked at, for a moment: when it
    /// is not the row, the row is asked for once more. Once VoiceOver has been on the row nothing sends it back:
    /// whatever moves it then is the reader, to another row, the heading, a link or Done.
    @State private var settling: (row: SourceRow, until: Date)?
    /// The name a section is found by when the page is brought to it.
    private static func block(_ section: SourceRow.Section) -> String { "sources." + section.rawValue }

    enum Loaded: Sendable {
        case loading
        /// With every expression of the entry, in the card's order.
        case record(SourceRecord, expressions: [ShownExpression])
        case missing, failed
    }

    /// The word the page is about, for the navigation bar: opened at a row, the page's own heading is out of sight.
    private var word: String {
        if case .record(let record, _) = content { record.word } else { "" }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch content {
                    case .loading:
                        Color.clear.frame(height: 1)
                    case .record(let record, let expressions):
                        sections(record, expressions: expressions, proxy: proxy)
                    case .missing:
                        NoticeView(text: model.t("Для этой статьи источников нет.", "No sources are available for this entry."))
                    case .failed:
                        // No advice to reinstall: the trainer's progress lives in the app's folder.
                        NoticeView(text: model.t("Не удалось загрузить источники этой статьи. Проверьте, нет ли обновления приложения.",
                                                 "Couldn't load the sources for this entry. Check for an app update."))
                    }
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height - $0.contentInsets.top - $0.contentInsets.bottom } action: { _, height in
                sight = height
                place(proxy)
            }
            .task { await load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.elementFocusedNotification)) { note in
            // The first place VoiceOver comes to ends the waiting, whichever it is.
            guard let waiting = settling else { return }
            settling = nil
            guard Date() < waiting.until else { return }
            // The row is known by the trait it alone has on the page: it is the selected one. The element itself is
            // asked, as `spoken` holds the row from the moment VoiceOver was sent there.
            let focused = note.userInfo?[UIAccessibility.focusedElementUserInfoKey] as? NSObject
            guard focused?.accessibilityTraits.contains(.selected) != true else { return }
            // Asked for again: the value has to change for that.
            spoken = nil
            Task { @MainActor in spoken = waiting.row }
        }
        .themedGround(theme)
        .navigationTitle(model.t("Источники", "Sources"))
        .navigationSubtitle(word)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(model.t("Готово", "Done"), action: close) } }
    }

    /// A chunk holds the records of about a thousand entries, so it is unpacked and read off the main thread.
    private func load() async {
        guard case .loading = content else { return }
        guard let sources = model.sources, let db = model.engine?.db else { content = .failed; return }
        let id = target.entryID
        let lang = target.lang ?? model.lang
        let loaded = await Task.detached(priority: .userInitiated) { () -> Loaded in
            do {
                // The record is shown only as the record of the entry on screen: `record(of:)` refuses another's.
                guard let entry = db.entry(id: id) else { return .missing }
                guard let record = try sources.record(of: entry) else { return .missing }
                return .record(record, expressions: record.shown(db.expressions(entryID: id), lang))
            } catch {
                ModelLog.note("sources of entry \(id): \(error)")
                return .failed
            }
        }.value
        // A sheet closed meanwhile has nothing to show.
        guard !Task.isCancelled else { return }
        content = loaded
    }

    // MARK: The row the sheet was opened at

    /// The row to mark: the one the sheet was opened at, when the page lists it.
    private func marked(_ record: SourceRecord, expressions: [ShownExpression]) -> SourceRow? {
        guard let row = target.row, row.entryID == target.entryID else { return nil }
        switch row.section {
        case .example: return record.examples.indices.contains(row.ordinal) ? row : nil
        case .government: return record.government.indices.contains(row.ordinal) && record.government[row.ordinal].isListed ? row : nil
        case .expression: return expressions.indices.contains(row.ordinal) ? row : nil
        }
    }

    /// Where the page goes when it opens: to the row the sheet was opened at, or to the section
    /// `-autosourcesscroll <x | gv | xp>` names, to see it on a screenshot.
    private func goal(_ marked: SourceRow?) -> AnyHashable? {
        if let section = Automation.value("-autosourcesscroll").flatMap(SourceRow.Section.init(rawValue:)) { return Self.block(section) }
        return marked
    }

    /// Every row and section says here that it is laid out. For the one the page goes to, it can be found from now on.
    private func arrived(_ id: AnyHashable?, goal: AnyHashable?, _ proxy: ScrollViewProxy) {
        guard !found, let goal, id == goal else { return }
        found = true
        place(proxy)
    }

    /// Brings the page to where it opens, as soon as that is laid out and, for a row, measured. A section goes to the
    /// top. A row goes to the middle when it fits in sight, and begins at the top when it is taller.
    private func place(_ proxy: ScrollViewProxy) {
        guard !placed, found, case .record(let record, let expressions) = content,
              let aim = goal(marked(record, expressions: expressions)) else { return }
        guard let row = aim.base as? SourceRow else {
            placed = true
            proxy.scrollTo(aim, anchor: .top)
            return
        }
        guard let rowHeight, let sight else { return }
        placed = true
        proxy.scrollTo(aim, anchor: rowHeight <= sight ? .center : .top)
        spoken = row
        settling = (row, Date().addingTimeInterval(1))
    }

    // MARK: Sections

    @ViewBuilder private func sections(_ record: SourceRecord, expressions: [ShownExpression], proxy: ScrollViewProxy) -> some View {
        let marked = marked(record, expressions: expressions)
        let goal = goal(marked)
        VStack(alignment: .leading, spacing: 2) {
            Text(record.word).font(.title2.weight(.bold)).textSelection(.enabled)
            Text(PartOfSpeech.name(record.pos, model.lang) + " · " + model.t("выпуск словаря", "dictionary release") + " "
                 + (model.sources?.info.release ?? ""))
                .font(.footnote).foregroundStyle(theme.secondaryInk)
        }
        .padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)

        SourcesSection(title: model.t("Страницы Викисловаря", "Wiktionary pages")) {
            note(model.t("Ссылки открывают Викисловарь в браузере.", "Links open Wiktionary in the browser."))
            ForEach(Array(record.pages.enumerated()), id: \.offset) { n, page in
                if n > 0 { Divider() }
                PageRow(page: page, headword: record.word)
            }
        }

        let landing = Landing.Calls(spoken: $spoken, landed: { arrived($0, goal: goal, proxy) }, measured: { rowHeight = $0; place(proxy) })
        items(model.t("Примеры", "Examples"), Array(record.examples.enumerated()), of: .example, marked: marked, landing: landing)
        // A pattern without a sentence has nothing to cite. The numbers stay those of the card's rows.
        items(model.t("Предлоги и падежи", "Prepositions and cases"), record.government.enumerated().filter(\.element.isListed),
              of: .government, marked: marked, landing: landing)

        if !expressions.isEmpty {
            SourcesSection(title: model.t("Выражения", "Expressions")) {
                if expressions.contains(where: { $0.entryID != nil }) {
                    note(model.t("Нажмите на выражение со стрелкой, чтобы посмотреть его источники.",
                                 "Open an expression with a chevron to see its sources."))
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(expressions.enumerated()), id: \.offset) { n, expression in
                        let row = SourceRow(entryID: target.entryID, section: .expression, ordinal: n)
                        if n > 0 { Divider() }
                        ExpressionLine(expression: expression, marked: row == marked, lang: target.lang)
                            .modifier(Landing(row: row, marked: row == marked, calls: landing))
                    }
                }
            }
            .id(Self.block(.expression))
            .onAppear { landing.landed(Self.block(.expression)) }
        }

        VStack(alignment: .leading, spacing: 8) {
            note(model.t("Для dict.ki отобраны и объединены статьи участников Викисловаря. Словарь распространяется по лицензии CC BY-SA 4.0.",
                         "For dict.ki, we selected and combined entries written by Wiktionary contributors. The dictionary is licensed under CC BY-SA 4.0."))
            note(model.t("Часть примеров, переводов и пояснений подготовили языковые модели. Права на цитируемые произведения остаются у правообладателей.",
                         "Language models prepared some examples, translations and notes for the dictionary. Rights to quoted works remain with their respective holders."))
            // The one place that tells of the way through the selection menu.
            note(model.t("В карточке выделите слово в примере и выберите «Источники» в меню: список откроется на этом примере.",
                         "On a dictionary card, select a word in an example and choose Sources from the menu. The list opens at that example."))
        }
        .padding(.horizontal, 12).padding(.top, 4)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(theme.secondaryInk)
    }

    @ViewBuilder
    private func items(_ title: String, _ rows: [(offset: Int, element: SourceRecord.Item)], of section: SourceRow.Section,
                       marked: SourceRow?, landing: Landing.Calls) -> some View {
        if !rows.isEmpty {
            SourcesSection(title: title) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows, id: \.offset) { n, item in
                        let row = SourceRow(entryID: target.entryID, section: section, ordinal: n)
                        if n != rows.first?.offset { Divider() }
                        SourceItemView(number: n + 1, item: item, section: section, marked: row == marked)
                            .modifier(Landing(row: row, marked: row == marked, calls: landing))
                    }
                }
            }
            .id(Self.block(section))
            .onAppear { landing.landed(Self.block(section)) }
        }
    }
}

/// A row the page can be brought to and VoiceOver sent to: it has the row's name, and says when it is laid out. The
/// row the sheet was opened at says how tall it is, too.
private struct Landing: ViewModifier {
    struct Calls {
        let spoken: AccessibilityFocusState<SourceRow?>.Binding
        let landed: (AnyHashable?) -> Void
        let measured: (CGFloat) -> Void
    }

    let row: SourceRow
    let marked: Bool
    let calls: Calls

    func body(content: Content) -> some View {
        let named = content.id(row).accessibilityFocused(calls.spoken, equals: row).onAppear { calls.landed(row) }
        if marked {
            named.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { calls.measured($0) }
        } else {
            named
        }
    }
}

/// An expression of the entry as the page lists it.
struct ShownExpression: Sendable, Hashable {
    let text: String
    /// The entry of the same words, whose sources are this expression's own. nil when the dictionary has none.
    let entryID: Int64?
    /// The translation the card shows was prepared by a language model when the dictionary was built.
    let modelTranslation: Bool
}

private extension SourceRecord {
    /// Every expression of the entry, in the dictionary's order. The index lists the linked ones alone, in that
    /// order; when the two do not go together, no expression is shown as linked.
    func shown(_ rows: [ExpressionRow], _ lang: ExplainLang) -> [ShownExpression] {
        var linked: [Int: Int64] = [:]
        var next = 0
        for (ordinal, row) in rows.enumerated() where next < expressions.count && expressions[next].text == row.de {
            linked[ordinal] = expressions[next].entryID
            next += 1
        }
        if next != expressions.count { linked = [:] }
        return rows.enumerated().map { ordinal, row in
            ShownExpression(text: row.de, entryID: linked[ordinal], modelTranslation: row.translation(lang)?.ai ?? false)
        }
    }
}

private extension SourceRecord.Item {
    /// A row of prepositions and cases is listed when it has a sentence, or had one.
    var isListed: Bool { opening != nil || removed }
}

/// A section of the sheet under the dictionary's mark, as a block of the feed has it.
private struct SourcesSection<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SourceHeader(style: .dictionary, title: title)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
    }
}

/// One Wiktionary page of the entry on one line: the Wiktionary's name opens the page, and "Page authors" its
/// history, where they are listed. The headword is not repeated: a title is shown only when it is another word.
private struct PageRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let page: SourceRecord.Page
    let headword: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                pageLink
                Spacer(minLength: 0)
                authorsLink
            }
            VStack(alignment: .leading, spacing: 12) {
                pageLink
                authorsLink
            }
        }
        .padding(.vertical, 4)
    }

    private var site: String { Wiktionary.name(page.site, model.lang) }

    /// The page's title is shown only when it says more than the headword above. A few titles of the Russian
    /// Wiktionary differ from it by soft hyphens alone, which nobody sees.
    private var ownTitle: Bool { page.title.replacingOccurrences(of: "\u{00AD}", with: "") != headword }

    private var pageLink: some View {
        link(ownTitle ? site + " · " + page.title : site, to: page.url,
             label: model.t("\(site), страница \(page.title)", "\(site), the page \(page.title)"))
    }

    /// "Page authors", not "authors" alone: beside a list of quotations that reads as the authors of the quotations.
    private var authorsLink: some View {
        link(model.t("Авторы статьи", "Page authors"), to: page.historyURL,
             label: model.t("Авторы страницы \(page.title), \(site)", "Authors of the page \(page.title), \(site)"))
    }

    /// The arrow says that the link leaves the app for the browser.
    @ViewBuilder private func link(_ title: String, to url: URL?, label: String) -> some View {
        if let url {
            Link(destination: url) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(title).multilineTextAlignment(.leading)
                    Image(systemName: "arrow.up.right").imageScale(.small).accessibilityHidden(true)
                }
                .tapArea(11)
            }
            .tint(theme.tint)
            .accessibilityLabel(label)
            .accessibilityHint(model.t("Открывает страницу в браузере", "Opens the page in the browser"))
        }
    }
}

enum Wiktionary {
    static func name(_ site: String, _ lang: ExplainLang) -> String {
        switch (site, lang) {
        case ("de", .ru): return "Немецкий Викисловарь"
        case ("en", .ru): return "Английский Викисловарь"
        case ("ru", .ru): return "Русский Викисловарь"
        case ("de", _): return "German Wiktionary"
        case ("en", _): return "English Wiktionary"
        case ("ru", _): return "Russian Wiktionary"
        default: return site + ".wiktionary.org"
        }
    }
}

/// An expression of the entry. One that has an entry of its own in the dictionary opens the sources of that entry.
/// Another is a plain row that says the little that is known of it, and promises no way further.
private struct ExpressionLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let expression: ShownExpression
    let marked: Bool
    /// The language of the page's own target, which a page one step deeper keeps.
    let lang: ExplainLang?

    var body: some View {
        if let entryID = expression.entryID {
            NavigationLink(value: SourcesTarget(entryID: entryID, lang: lang)) {
                HStack(alignment: .firstTextBaseline) {
                    Text(expression.text).multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote).accessibilityHidden(true)
                }
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .tint(theme.tint)
            .modifier(MarkedRow(marked: marked))
            .accessibilityHint(model.t("Показывает источники этой статьи", "Shows the sources of that entry"))
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(expression.text).textSelection(.enabled)
                // Every expression is taken from a page of the entry: the build has no other place to find one.
                Text(model.t("Со страниц Викисловаря, из которых составлена статья", "From the Wiktionary pages used for this entry"))
                    .font(.footnote).foregroundStyle(theme.secondaryInk)
                if expression.modelTranslation {
                    ModelLine(text: model.t("Перевод подготовлен языковой моделью", "Translation prepared by a language model"))
                }
            }
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MarkedRow(marked: marked))
            .accessibilityElement(children: .combine)
        }
    }
}

/// What a language model wrote or prepared: the sparkles of the model, as on a row of the feed, and the same in words.
private struct ModelLine: View {
    @Environment(\.theme) private var theme
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: SourceStyle.model.icon).font(.caption2).accessibilityHidden(true)
            Text(text).font(.footnote)
        }
        .foregroundStyle(theme.model)
    }
}

/// The row the sheet was opened at stands on a quiet fill, with a bar of the dictionary's colour before it.
private struct MarkedRow: ViewModifier {
    @Environment(\.theme) private var theme
    let marked: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .background {
                if marked {
                    RoundedRectangle(cornerRadius: 8).fill(theme.markedFill)
                        .overlay(alignment: .leading) { theme.dictionary.frame(width: 3) }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, -8)
            .accessibilityAddTraits(marked ? .isSelected : [])
    }
}

/// One example, or one row of prepositions and cases: the sentence, under it where it is from, and last, quietly,
/// which Wiktionary and which meaning it stands under there. The reference is what the page is opened for, so
/// nothing stands between the sentence and it (the two design reviews of 26 December 2026).
private struct SourceItemView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let number: Int
    let item: SourceRecord.Item
    let section: SourceRow.Section
    let marked: Bool
    @ScaledMetric(relativeTo: .body) private var gutter: CGFloat = 18

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(String(number)).monospacedDigit().foregroundStyle(theme.secondaryInk)
                .frame(minWidth: gutter, alignment: .leading)
                .accessibilityLabel(section == .example ? model.t("Пример \(number)", "Example \(number)") : model.t("Строка \(number)", "Row \(number)"))
            VStack(alignment: .leading, spacing: 4) {
                if let pattern = item.pattern { Text(pattern).font(.subheadline.weight(.semibold)) }
                if let sentence = item.sentence { Text(Quotation.marked(sentence)).textSelection(.enabled) }
                lines
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
        .modifier(MarkedRow(marked: marked))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(marked ? .isSelected : [])
    }

    @ViewBuilder private var lines: some View {
        if item.removed {
            note(model.t("Удалено по просьбе правообладателя", "Removed at the request of the rights holder"))
        } else if item.model {
            // A row of prepositions and cases that a model wrote is the model's whole: the builder takes its pattern
            // and its sentence from the same line of the model's answer (dict-build/apply_ai_data.py). Many of these
            // patterns have no preposition ("+ Akkusativ") and some no case ("zu + Infinitiv"): the line names neither.
            ModelLine(text: section == .government
                      ? model.t("Конструкция и пример подготовлены языковой моделью", "Pattern and example prepared by a language model")
                      : model.t("Написано языковой моделью", "Written by a language model"))
        } else {
            // One place and one label for the source, also where there is none: a reader running down the list sees
            // at once which examples are quotations.
            let source = model.t("Источник", "Source")
            if let reference = item.reference {
                line(source, reference)
            } else if let end = item.separateEnd {
                // The end of the sentence often names an author, but nobody has decided that it does: not "Source".
                line(model.t("Конец примера", "Ends with"), "… " + end)
            } else {
                // The line speaks of this index and not of Wiktionary: a page can cite a source that the build
                // could not carry over.
                line(source, model.t("не указан в этом выпуске", "not listed in this index"), quiet: true)
            }
            let from = item.sites.map { Wiktionary.name($0, model.lang) }
                + [item.sense.map { model.t("Значение", "Meaning") + ": " + Meaning.short($0) }].compactMap { $0 }
            if !from.isEmpty { note(from.joined(separator: " · ")) }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(theme.secondaryInk)
    }

    private func line(_ label: String, _ value: String, quiet: Bool = false) -> some View {
        let ink = quiet ? AnyShapeStyle(theme.secondaryInk) : AnyShapeStyle(.primary)
        return Text("\(Text(label + ": ").foregroundStyle(theme.secondaryInk))\(Text(value).foregroundStyle(ink))")
            .font(.subheadline).textSelection(.enabled)
    }
}

/// A sentence of the sheet as a quotation.
enum Quotation {
    /// The mark that closes what each mark opens.
    private static let closing: [Character: Character] = ["„": "“", "‚": "‘", "»": "«", "«": "»", "“": "”", "\"": "\"", "'": "'"]

    /// A sentence without marks of its own is put in German ones. One that begins with a mark is shown as it is; when
    /// it was cut before its closing mark, that mark follows the "…": a mark left open on a page about quotations
    /// looks like a fault. A word joiner holds the added mark to the last word: the system breaks a line before "“"
    /// as before an opening mark, and the mark then stood alone on a line of its own.
    static func marked(_ text: String) -> String {
        guard let first = text.first, let close = closing[first] else { return "„" + text + "\u{2060}“" }
        guard text.hasSuffix("…") else { return text }
        let rest = text.dropFirst()
        let open = close == first ? rest.filter { $0 == close }.count % 2 == 0 : !rest.contains(close)
        return open ? text + "\u{2060}" + String(close) : text
    }
}

/// A row of the feed that the dictionary's sources know offers "Sources" to VoiceOver as an action of its own. For
/// the eye the way is the selection menu of the row's German text (`MenuText`).
struct SourcesRowAction: ViewModifier {
    @Environment(AppModel.self) private var model
    let row: DictRow

    func body(content: Content) -> some View {
        if let source = row.source, model.sources != nil {
            content
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: model.t("Источники", "Sources")) { model.showSources(of: source.entryID, at: source, in: row.madeIn) }
        } else {
            content
        }
    }
}
