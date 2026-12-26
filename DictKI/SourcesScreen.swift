import DictCore
import SwiftUI

/// What the sheet "Sources" opens with: an entry of the dictionary and, after a long press on a row, that row.
struct SourcesTarget: Identifiable, Hashable {
    let entryID: Int64
    var row: SourceRow?
    var id: Self { self }
}

/// How the examples are laid out on the sheet. `-autosourceslayout b` shows the second one, to compare the two.
enum SourcesLayout {
    /// One block a section: numbered rows of running text, the labels written into the lines.
    case list
    /// A card a row, its fields under one another with the labels in a column.
    case cards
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
    /// Where VoiceOver stands on the page: it is sent to the row the sheet was opened at.
    @AccessibilityFocusState private var spoken: SourceRow?
    /// A sheet that comes up takes VoiceOver to its first element by itself, which may happen after the row was laid
    /// out and VoiceOver sent to it. So while the sheet settles, VoiceOver landing elsewhere is sent to the row again.
    @State private var settling: (row: SourceRow, until: Date)?
    private let layout: SourcesLayout = Automation.value("-autosourceslayout") == "b" ? .cards : .list
    /// The name a section is found by when the page is brought to it.
    private static func block(_ section: SourceRow.Section) -> String { "sources." + section.rawValue }

    enum Loaded: Sendable {
        case loading
        /// `links` gives, for each linked expression, its place among the entry's expressions in the dictionary.
        case record(SourceRecord, links: [Int])
        case missing, failed
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch content {
                    case .loading:
                        Color.clear.frame(height: 1)
                    case .record(let record, let links):
                        sections(record, links: links, proxy: proxy)
                    case .missing:
                        NoticeView(text: model.t("В этом выпуске словаря нет статьи с таким номером.",
                                                 "This release of the dictionary has no entry with this number."))
                    case .failed:
                        NoticeView(text: model.t("Источники этой статьи не читаются.", "The sources of this entry cannot be read."))
                    }
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task { await load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.elementFocusedNotification)) { _ in
            guard let waiting = settling else { return }
            guard Date() < waiting.until else { settling = nil; return }
            // On the next turn, when `spoken` says where VoiceOver has landed.
            Task { @MainActor in if spoken != waiting.row { spoken = waiting.row } }
        }
        .themedGround(theme)
        .navigationTitle(model.t("Источники", "Sources"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(model.t("Готово", "Done"), action: close) } }
    }

    /// A chunk holds the records of about a thousand entries, so it is unpacked and read off the main thread.
    private func load() async {
        guard case .loading = content else { return }
        guard let sources = model.sources, let db = model.engine?.db else { content = .failed; return }
        let id = target.entryID
        let loaded = await Task.detached(priority: .userInitiated) { () -> Loaded in
            do {
                // The record is shown only as the record of the entry on screen: `record(of:)` refuses another's.
                guard let entry = db.entry(id: id) else { return .missing }
                guard let record = try sources.record(of: entry) else { return .missing }
                return .record(record, links: record.expressionOrdinals(among: db.expressions(entryID: id).map(\.de)))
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

    /// The row to mark: the one the sheet was opened at, when the sources list it.
    private func marked(_ record: SourceRecord, links: [Int]) -> SourceRow? {
        guard let row = target.row, row.entryID == target.entryID else { return nil }
        switch row.section {
        case .example: return record.examples.indices.contains(row.ordinal) ? row : nil
        case .government: return record.government.indices.contains(row.ordinal) && record.government[row.ordinal].isListed ? row : nil
        case .expression: return links.contains(row.ordinal) ? row : nil
        }
    }

    /// What to bring into view. An expression without a link has no row of its own, and its section stands for it.
    private func anchor(_ record: SourceRecord, links: [Int]) -> AnyHashable? {
        if let row = marked(record, links: links) { return row }
        guard target.row?.section == .expression, !record.expressions.isEmpty else { return nil }
        return Self.block(.expression)
    }

    /// Where the page goes when it opens: to the row the sheet was opened at, in the middle of the screen, or to the
    /// section `-autosourcesscroll <x | gv | xp>` names, at the top, to see it on a screenshot.
    private func goal(_ record: SourceRecord, links: [Int]) -> (id: AnyHashable, anchor: UnitPoint)? {
        if let section = Automation.value("-autosourcesscroll").flatMap(SourceRow.Section.init(rawValue:)) {
            return (Self.block(section), .top)
        }
        return anchor(record, links: links).map { ($0, .center) }
    }

    /// Every row and section says here that it is laid out. For the one the page goes to, this is the moment: it
    /// can be found from now on, and there is nothing more to wait for.
    private func arrived(_ id: AnyHashable?, goal: (id: AnyHashable, anchor: UnitPoint)?, _ proxy: ScrollViewProxy) {
        guard !placed, let goal, id == goal.id else { return }
        placed = true
        proxy.scrollTo(goal.id, anchor: goal.anchor)
        if let row = goal.id.base as? SourceRow {
            spoken = row
            settling = (row, Date().addingTimeInterval(1))
        }
    }

    // MARK: Sections

    @ViewBuilder private func sections(_ record: SourceRecord, links: [Int], proxy: ScrollViewProxy) -> some View {
        let marked = marked(record, links: links)
        let goal = goal(record, links: links)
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
            ForEach(Array(record.pages.enumerated()), id: \.offset) { n, page in
                if n > 0 { Divider() }
                PageRow(page: page)
            }
        }

        let landed: (AnyHashable?) -> Void = { arrived($0, goal: goal, proxy) }
        items(model.t("Примеры", "Examples"), Array(record.examples.enumerated()), of: .example, marked: marked, landed: landed)
        // A pattern without a sentence has nothing to cite. The numbers stay those of the card's rows.
        items(model.t("Предлоги и падежи", "Prepositions and cases"), record.government.enumerated().filter(\.element.isListed),
              of: .government, marked: marked, landed: landed)

        if !record.expressions.isEmpty {
            SourcesSection(title: model.t("Выражения", "Expressions")) {
                // Only what holds for every one of them: the translation on the card may be a model's.
                Text(model.t("У этих выражений есть свои статьи в словаре. Откройте любое, чтобы увидеть источники его статьи.",
                             "These expressions have dictionary entries of their own. Open one to see the sources of its entry."))
                    .font(.footnote).foregroundStyle(theme.secondaryInk)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(record.expressions.enumerated()), id: \.offset) { n, expression in
                        let row = links.indices.contains(n) ? SourceRow(entryID: target.entryID, section: .expression, ordinal: links[n]) : nil
                        if n > 0 { Divider() }
                        ExpressionRow(expression: expression, marked: row != nil && row == marked)
                            .modifier(Landing(row: row, spoken: $spoken, landed: landed))
                    }
                }
            }
            .id(Self.block(.expression))
            .onAppear { landed(Self.block(.expression)) }
        }

        Text(model.t("Страницы Викисловаря пишут его участники, и распространяются они по лицензии CC BY-SA 4.0. Авторы страницы перечислены в её истории правок. Статьи отобраны и объединены для dict.ki, а часть переводов и пояснений подготовили языковые модели. Права на цитаты остаются у их авторов. Ссылки открывают Викисловарь в браузере, всё остальное на этом экране хранится в приложении.",
                     "Wiktionary's pages are written by its contributors and shared under CC BY-SA 4.0. The history of a page lists its authors. dict.ki selected and combined the entries, and language models prepared some translations and notes. The rights to quotations stay with their authors. The links open Wiktionary in the browser, and everything else on this screen is stored in the app."))
            .font(.footnote).foregroundStyle(theme.secondaryInk)
            .padding(.horizontal, 12).padding(.top, 4)
    }

    @ViewBuilder
    private func items(_ title: String, _ rows: [(offset: Int, element: SourceRecord.Item)], of section: SourceRow.Section,
                       marked: SourceRow?, landed: @escaping (AnyHashable?) -> Void) -> some View {
        if !rows.isEmpty {
            switch layout {
            case .list:
                SourcesSection(title: title) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows, id: \.offset) { n, item in
                            let row = SourceRow(entryID: target.entryID, section: section, ordinal: n)
                            if n != rows.first?.offset { Divider() }
                            SourceItemView(number: n + 1, item: item, section: section, layout: layout, marked: row == marked)
                                .modifier(Landing(row: row, spoken: $spoken, landed: landed))
                        }
                    }
                }
                .id(Self.block(section))
                .onAppear { landed(Self.block(section)) }
            case .cards:
                SourcesSection(title: title, framed: false) {
                    ForEach(rows, id: \.offset) { n, item in
                        let row = SourceRow(entryID: target.entryID, section: section, ordinal: n)
                        SourceItemView(number: n + 1, item: item, section: section, layout: layout, marked: row == marked)
                            .modifier(Landing(row: row, spoken: $spoken, landed: landed))
                    }
                }
                .id(Self.block(section))
                .onAppear { landed(Self.block(section)) }
            }
        }
    }
}

/// A row the page can be brought to and VoiceOver sent to: it has the row's name, and says when it is laid out.
private struct Landing: ViewModifier {
    let row: SourceRow?
    let spoken: AccessibilityFocusState<SourceRow?>.Binding
    let landed: (AnyHashable?) -> Void

    func body(content: Content) -> some View {
        if let row {
            content.id(row).accessibilityFocused(spoken, equals: row).onAppear { landed(row) }
        } else {
            content
        }
    }
}

private extension SourceRecord {
    /// For each linked expression, its place among the entry's expressions in the dictionary. The index lists the
    /// linked ones alone, in the dictionary's order. Empty when the two do not go together.
    func expressionOrdinals(among texts: [String]) -> [Int] {
        var found: [Int] = []
        for (ordinal, text) in texts.enumerated() where found.count < expressions.count && expressions[found.count].text == text {
            found.append(ordinal)
        }
        return found.count == expressions.count ? found : []
    }
}

private extension SourceRecord.Item {
    /// A row of prepositions and cases is listed when it has a sentence, or had one.
    var isListed: Bool { opening != nil || removed }
}

/// A section of the sheet under the dictionary's mark, as a block of the feed has it. With `framed` off the rows
/// stand on the ground themselves, each a block of its own.
private struct SourcesSection<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    var framed = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SourceHeader(style: .dictionary, title: title)
                .padding(.horizontal, framed ? 0 : 12)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(framed ? 12 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(framed ? theme.surface : .clear, in: RoundedRectangle(cornerRadius: theme.radius))
    }
}

/// One Wiktionary page of the entry: a link to the page and a link to its history, where its authors are listed.
private struct PageRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let page: SourceRecord.Page

    var body: some View {
        let site = Wiktionary.name(page.site, model.lang)
        VStack(alignment: .leading, spacing: 4) {
            Text(site).font(.footnote).foregroundStyle(theme.secondaryInk).accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    link(page.title, to: page.url, label: page.title + ", " + site)
                    Spacer(minLength: 0)
                    link(model.t("авторы", "authors"), to: page.historyURL,
                         label: model.t("Авторы страницы \(page.title), \(site)", "Authors of the page \(page.title), \(site)"))
                }
                VStack(alignment: .leading, spacing: 12) {
                    link(page.title, to: page.url, label: page.title + ", " + site)
                    link(model.t("авторы", "authors"), to: page.historyURL,
                         label: model.t("Авторы страницы \(page.title), \(site)", "Authors of the page \(page.title), \(site)"))
                }
            }
        }
        .padding(.vertical, 4)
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

    /// The language alone, for a line that has named Wiktionary already.
    static func language(_ site: String, _ lang: ExplainLang) -> String {
        switch (site, lang) {
        case ("de", .ru): return "немецкий"
        case ("en", .ru): return "английский"
        case ("ru", .ru): return "русский"
        case ("de", _): return "German"
        case ("en", _): return "English"
        case ("ru", _): return "Russian"
        default: return site
        }
    }
}

/// An expression that has an entry of its own in the dictionary: a tap shows the sources of that entry.
private struct ExpressionRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let expression: SourceRecord.Expression
    let marked: Bool

    var body: some View {
        NavigationLink(value: SourcesTarget(entryID: expression.entryID)) {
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
    }
}

/// The row the sheet was opened at stands on the quiet fill, with a bar of the dictionary's colour before it.
private struct MarkedRow: ViewModifier {
    @Environment(\.theme) private var theme
    let marked: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .background {
                if marked {
                    RoundedRectangle(cornerRadius: 8).fill(theme.well)
                        .overlay(alignment: .leading) { theme.dictionary.frame(width: 3) }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, -8)
            .accessibilityAddTraits(marked ? .isSelected : [])
    }
}

/// One example, or one row of prepositions and cases, with what the sources say of it.
private struct SourceItemView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let number: Int
    let item: SourceRecord.Item
    let section: SourceRow.Section
    let layout: SourcesLayout
    let marked: Bool
    @ScaledMetric(relativeTo: .body) private var gutter: CGFloat = 18
    @ScaledMetric(relativeTo: .footnote) private var labels: CGFloat = 96

    var body: some View {
        Group {
            switch layout {
            case .list:
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(String(number)).monospacedDigit().foregroundStyle(theme.secondaryInk)
                        .frame(minWidth: gutter, alignment: .leading)
                        .accessibilityLabel(spokenNumber)
                    VStack(alignment: .leading, spacing: 4) {
                        if let pattern = item.pattern { Text(pattern).font(.subheadline.weight(.semibold)) }
                        sentence
                        lines
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 10)
                .modifier(MarkedRow(marked: marked))
            case .cards:
                VStack(alignment: .leading, spacing: 8) {
                    Text([model.t(section == .example ? "Пример \(number)" : String(number), section == .example ? "Example \(number)" : String(number)),
                          item.pattern].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption.weight(.semibold)).foregroundStyle(theme.secondaryInk)
                        .accessibilityLabel([spokenNumber, item.pattern].compactMap { $0 }.joined(separator: ", "))
                    sentence
                    fields
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
                .overlay { if marked { RoundedRectangle(cornerRadius: theme.radius).strokeBorder(theme.dictionary, lineWidth: 2) } }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(marked ? .isSelected : [])
    }

    private var spokenNumber: String {
        section == .example ? model.t("Пример \(number)", "Example \(number)") : model.t("Строка \(number)", "Row \(number)")
    }

    /// The opening of the sentence as a quotation, or the whole sentence where its end completes it. A word joiner
    /// holds the closing mark to the last word: the system breaks a line before "“" as before an opening mark, and the
    /// mark then stood alone on a line of its own.
    @ViewBuilder private var sentence: some View {
        if let text = item.sentence {
            Text(text.first.map { "„“\"»«‚'".contains($0) } == true ? text : "„" + text + "\u{2060}“").textSelection(.enabled)
        }
    }

    private var from: [String] { item.sites.map { Wiktionary.name($0, model.lang) } }
    private var noReference: String {
        model.t("В данных Викисловаря отдельный источник не указан", "No separate reference in the Wiktionary data")
    }

    // MARK: The list: running lines

    @ViewBuilder private var lines: some View {
        if item.removed {
            note(model.t("Удалено по просьбе правообладателя", "Removed at the request of the rights holder"))
        } else if item.model {
            modelMark
        } else {
            note((from + [item.sense.map { model.t("Значение", "Sense") + ": " + $0 }].compactMap { $0 }).joined(separator: " · "))
            if let reference = item.reference {
                line(model.t("Источник", "Source"), reference)
            } else if let end = item.separateEnd {
                line(model.t("Пример заканчивается так", "The example ends with"), "… " + end)
            } else {
                note(noReference)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(theme.secondaryInk)
    }

    private func line(_ label: String, _ value: String) -> some View {
        Text("\(Text(label + ": ").foregroundStyle(theme.secondaryInk))\(value)").font(.subheadline).textSelection(.enabled)
    }

    /// The sparkles of the model, as on a row of the feed, and the same in words.
    private var modelMark: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: SourceStyle.model.icon).font(.caption2).accessibilityHidden(true)
            Text(model.t("Написан языковой моделью для dict.ki", "Written by a language model for dict.ki")).font(.footnote)
        }
        .foregroundStyle(theme.model)
    }

    // MARK: The cards: fields with their labels in a column

    @ViewBuilder private var fields: some View {
        if item.removed {
            note(model.t("Удалено по просьбе правообладателя", "Removed at the request of the rights holder"))
        } else if item.model {
            modelMark
        } else {
            let from = item.sites.map { Wiktionary.language($0, model.lang) }.joined(separator: ", ")
            let rows: [(label: String, value: String, quiet: Bool)] = [
                (model.t("Викисловарь", "Wiktionary"), from, false),
                item.sense.map { (model.t("Значение", "Sense"), $0, false) },
                item.reference.map { (model.t("Источник", "Source"), $0, false) }
                    ?? item.separateEnd.map { (model.t("Окончание", "Ends with"), "… " + $0, false) }
                    ?? (model.t("Источник", "Source"), noReference, true),
            ].compactMap { $0 }
            Divider()
            if typeSize.isAccessibilitySize {
                // At the largest sizes a column of labels leaves the values a few letters a line.
                ForEach(rows, id: \.label) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.label).font(.footnote).foregroundStyle(theme.secondaryInk)
                        value(row)
                    }
                }
            } else {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                    ForEach(rows, id: \.label) { row in
                        GridRow {
                            Text(row.label).font(.footnote).foregroundStyle(theme.secondaryInk).frame(minWidth: labels, alignment: .leading)
                            value(row)
                        }
                    }
                }
            }
        }
    }

    private func value(_ row: (label: String, value: String, quiet: Bool)) -> some View {
        Text(row.value).font(.subheadline).foregroundStyle(row.quiet ? AnyShapeStyle(theme.secondaryInk) : AnyShapeStyle(.primary))
            .textSelection(.enabled)
    }
}

/// On a row of the feed that the dictionary's sources know, a long press offers "Sources", which opens the sheet at
/// that row: no new control on the row (the owner, 26 December 2026). The menu takes the place of the system's own
/// "Copy" there, so it offers that too. Other rows keep the system's text selection.
struct SourcesRowMenu: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let row: DictRow

    func body(content: Content) -> some View {
        if let source = row.source, model.sources != nil {
            content
                // The row lifted over the dimmed screen needs a ground of its own: the block's, which it stands on
                // anyway. Without it the text hung in the air with a shadow.
                .padding(8)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 8))
                .contextMenu {
                    Button { model.showSources(of: source.entryID, at: source) } label: {
                        Label(model.t("Источники", "Sources"), systemImage: "text.book.closed")
                    }
                    Button { UIPasteboard.general.string = row.value } label: {
                        Label(model.t("Скопировать", "Copy"), systemImage: "doc.on.doc")
                    }
                    if let translation = row.translation {
                        Button { UIPasteboard.general.string = translation } label: {
                            Label(model.t("Скопировать перевод", "Copy translation"), systemImage: "doc.on.doc")
                        }
                    }
                }
                .padding(-8)
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: model.t("Источники", "Sources")) { model.showSources(of: source.entryID, at: source) }
        } else {
            content.textSelection(.enabled)
        }
    }
}
