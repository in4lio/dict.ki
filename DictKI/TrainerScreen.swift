import DictCore
import SwiftUI

/// The trainer's entry screen: the sets, then groups and blocks, each with its progress and a mark when words are due.
/// It is a page of the word screen's navigation, and the system's back button leaves it.
struct TrainerScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(TrainerModel.self) private var trainer
    @Environment(\.theme) private var theme
    @Binding var path: NavigationPath
    @State private var argumentsApplied = false
    @State private var confirmingReset = false
    @State private var studying: TrainerPlan?
    /// The set whose removal waits for the learner's word.
    @State private var removing: TrainerLibrary.Entry?

    var body: some View {
        let due = trainer.duePlan()
        Group {
            if trainer.data != nil {
                List {
                    if !due.isEmpty {
                        // Today's repetitions from every set, one session at a time.
                        // Built like the card of a block: a title line above, the button below with no line under it.
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(alignment: .firstTextBaseline) {
                                    // A plain row, not a Label: a list draws a Label's icon larger than the mark on
                                    // the sets below, and the two must look the same.
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Image(systemName: DueIcon.name).imageScale(.small).foregroundStyle(theme.due)
                                            .accessibilityHidden(true)
                                        Text(app.t("Пора повторить", "Due for repetition"))
                                    }
                                    .font(.subheadline)
                                    Spacer(minLength: 8)
                                    // Words, not checks: a word due with its meaning and its preposition is one.
                                    Text(WordCount.text(due.dueWords, lang: app.lang))
                                        .font(.subheadline).monospacedDigit()
                                }
                                .foregroundStyle(theme.secondaryInk)
                                .accessibilityElement(children: .combine)
                                Button { studying = due } label: {
                                    Text(app.t("Повторить сегодня", "Repeat today")).font(.headline).frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent).tint(theme.buttonFill)
                                .accessibilityIdentifier("repeatTodayButton")
                            }
                            .padding(.vertical, 4)
                            .listRowBackground(theme.surface)
                        }
                    }
                    if let error = trainer.saveError {
                        Label(app.t("Не удалось сохранить прогресс: ", "Could not save the progress: ") + error, systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.red)
                    }
                    if trainer.unreadableProgress {
                        Label(app.t("Сохранённый прогресс не прочитался, занятия начаты заново. Старый файл оставлен в данных приложения.",
                                    "The saved progress could not be read, so the trainer started anew. The old file is kept in the app's data."),
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.red)
                    }
                    if !trainer.unreadableSets.isEmpty {
                        Label(app.t("Не открылись наборы: ", "Some sets did not open: ") + trainer.unreadableSets.joined(separator: ", "),
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.red)
                    }
                    // Only the sets are listed here, and data holds them in the same order.
                    ForEach(trainer.shelf) { entry in
                        NavigationLink(value: entry.file.node) { NodeRow(node: entry.file.node) }
                            .listRowBackground(theme.surface)
                            // A swipe takes a set away, with no control of its own on the row (the owner prefers
                            // gestures to more buttons). The progress stays.
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button { removing = entry } label: { Label(app.t("Убрать", "Remove"), systemImage: "minus.circle") }
                                    .tint(.red)
                            }
                    }
                    if trainer.shelf.isEmpty {
                        // The same condition as the menu's item, so the text never names an item that is not there.
                        Text(trainer.canRestoreBuiltIn
                             ? app.t("Наборов нет. Встроенные наборы можно вернуть в меню «…», свой набор — открыв его файл (.wortschatz) из «Файлов» или по AirDrop.",
                                     "There are no sets. The built-in sets come back from the “…” menu. A set of your own comes from its file (.wortschatz), opened from Files or by AirDrop.")
                             : app.t("Наборов нет. Чтобы добавить набор, откройте его файл (.wortschatz) из «Файлов» или по AirDrop.",
                                     "There are no sets. To add one, open its file (.wortschatz) from Files or by AirDrop."))
                            .font(.subheadline).foregroundStyle(theme.secondaryInk)
                            .listRowBackground(theme.surface)
                    }
                }
                .themedList(theme)
            } else if let error = trainer.loadError {
                Text(app.t("Не удалось открыть наборы слов: ", "Could not open the word sets: ") + error).foregroundStyle(theme.secondaryInk).padding()
            }
        }
        .navigationTitle(app.t("Тренажёр", "Trainer"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: TrainerNode.self) { NodeScreen(node: $0) }
        // The same menu as on a set, group or block; here it resets all of them.
        .modifier(ResetMenu(question: app.t("Сбросить весь прогресс обучения?", "Reset all learning progress?"),
                            saved: trainer.progress.units.keys.count { !Check.isExtra($0) }, confirming: $confirmingReset,
                            restore: trainer.canRestoreBuiltIn ? { trainer.restoreBuiltIn() } : nil) { trainer.resetAll() })
        .confirmationDialog(removing.map { app.t("Убрать набор «\($0.file.node.de)»?", "Remove the set “\($0.file.node.de)”?") } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { entry in
            Button(app.t("Убрать набор", "Remove the set"), role: .destructive) { trainer.remove(entry) }
            Button(app.t("Отмена", "Cancel"), role: .cancel) {}
        } message: { entry in
            Text(entry.hasBuiltIn
                 ? app.t("Прогресс сохранится. Вернуть набор можно в меню «…».", "The progress is kept. The set comes back from the “…” menu.")
                 : app.t("Прогресс сохранится. Чтобы вернуть набор, снова откройте его файл.", "The progress is kept. To bring the set back, open its file again."))
        }
        .fullScreenCover(item: $studying) { plan in
            StudyScreen(plan: plan).environment(\.theme, theme).tint(theme.controlTint)
        }
        .onAppear {
            trainer.load(lang: app.lang)
            openNodeFromArguments()
            // `-autotrainerremove <set>` asks to take that set away, for screenshots; `-autotrainerremovenow <set>`
            // takes it away without asking, to check the removal where nothing can swipe.
            if let id = Automation.value("-autotrainerremove") { removing = trainer.shelf.first { $0.id == id } }
            if let id = Automation.value("-autotrainerremovenow"), let entry = trainer.shelf.first(where: { $0.id == id }) {
                trainer.remove(entry)
            }
        }
    }

    /// `-autotrainernode <id>` opens a group or block at start, for screenshots.
    private func openNodeFromArguments() {
        guard !argumentsApplied else { return }
        argumentsApplied = true
        guard let id = Automation.value("-autotrainernode") else { return }
        func chain(to id: String, in nodes: [TrainerNode]) -> [TrainerNode]? {
            for node in nodes {
                if node.id == id { return [node] }
                if let rest = chain(to: id, in: node.children) { return [node] + rest }
            }
            return nil
        }
        for node in chain(to: id, in: trainer.data?.nodes ?? []) ?? [] { path.append(node) }
    }
}

/// "12 слов", "1 слово", "3 слова"; "12 words" in English.
enum WordCount {
    static func text(_ n: Int, lang: ExplainLang) -> String {
        guard lang == .ru else { return n == 1 ? "1 word" : "\(n) words" }
        let tens = n % 100, ones = n % 10
        let word = (11...14).contains(tens) ? "слов" : ones == 1 ? "слово" : (2...4).contains(ones) ? "слова" : "слов"
        return "\(n) \(word)"
    }
}

/// The "…" menu of a trainer page with the reset of the progress below that page, and the question asked before it.
/// On the first page it also brings back the built-in sets the learner took away, when there are any.
private struct ResetMenu: ViewModifier {
    @Environment(AppModel.self) private var app
    let question: String
    /// How many units have anything saved; with none the action is greyed out.
    let saved: Int
    @Binding var confirming: Bool
    var restore: (() -> Void)? = nil
    let reset: () -> Void

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let restore {
                            Button(app.t("Вернуть встроенные наборы", "Restore the built-in sets"), systemImage: "arrow.uturn.backward",
                                   action: restore)
                        }
                        Button(app.t("Сбросить прогресс", "Reset progress"), systemImage: "arrow.counterclockwise", role: .destructive) {
                            confirming = true
                        }
                        .disabled(saved == 0)
                    } label: {
                        Image(systemName: "ellipsis").thinLine()
                    }
                    .accessibilityLabel(app.t("Действия", "Actions"))
                    .accessibilityIdentifier("nodeMenu")
                }
            }
            .confirmationDialog(question, isPresented: $confirming, titleVisibility: .visible) {
                Button(app.t("Сбросить, слов: \(saved)", "Reset \(saved) words"), role: .destructive, action: reset)
                Button(app.t("Отмена", "Cancel"), role: .cancel) {}
            } message: {
                Text(app.t("Эти слова снова станут новыми: просмотр, ступени и даты повторений пропадут. Отменить нельзя.",
                           "These words become new again: the viewing, the steps and the repetition dates are lost. This cannot be undone."))
            }
    }
}

// MARK: A set, group or block

struct NodeScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(TrainerModel.self) private var trainer
    @Environment(\.theme) private var theme
    let node: TrainerNode
    @State private var studying: TrainerPlan?
    @State private var confirmingReset = false

    var body: some View {
        let counts = trainer.counts(node)
        let saved = trainer.saved(under: node)
        let plan = trainer.plan(node)
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if let title = node.title(app.lang) { Text(title).font(.subheadline).foregroundStyle(theme.secondaryInk) }
                    ProgressSquares(node: node)
                    ProgressLine(counts: counts)
                    // The button is the status: it names what the session will hold, or why there is none now. While
                    // new words are paused it says "Repeat"; a line explaining the pause was more puzzling than helpful
                    // (the owner, 18 December 2026).
                    Button { studying = plan } label: {
                        Text(studyTitle(trainer.studyState(node, plan: plan))).font(.headline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(theme.buttonFill)
                    .disabled(plan.isEmpty)
                    .accessibilityIdentifier("studyButton")
                }
                .padding(.vertical, 4)
                .listRowBackground(theme.surface)
            }
            if !node.children.isEmpty {
                Section {
                    ForEach(node.children) { child in
                        NavigationLink(value: child) { NodeRow(node: child) }
                            .listRowBackground(theme.surface)
                    }
                }
            }
            if !node.units.isEmpty {
                Section(app.t("Слова", "Words")) {
                    ForEach(trainer.units(under: node)) { unit in
                        NavigationLink { UnitScreen(unit: unit) } label: { UnitRow(unit: unit) }
                            .listRowBackground(theme.surface)
                    }
                }
            }
        }
        .themedList(theme)
        .navigationTitle(node.de)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(ResetMenu(question: app.t("Сбросить прогресс: \(node.de)?", "Reset progress: \(node.de)?"),
                            saved: saved, confirming: $confirmingReset) { trainer.reset(node) })
        .fullScreenCover(item: $studying) { plan in
            StudyScreen(plan: plan).environment(\.theme, theme).tint(theme.controlTint)
        }
        .onAppear {
            // `-autotrainerstudy` starts a session at once, for screenshots.
            if ProcessInfo.processInfo.arguments.contains("-autotrainerstudy"), studying == nil, node.children.isEmpty {
                // The demo phrases come eighth, beyond the seven new words in a session.
                if ProcessInfo.processInfo.arguments.contains("-autotrainerverb"),
                   let phrase = trainer.units(under: node).first(where: { $0.verbGap != nil }) {
                    studying = TrainerPlan(review: [Check.id(phrase.id, .verb)], fresh: [])
                } else if ProcessInfo.processInfo.arguments.contains("-autotrainerquestion"),
                          let unit = trainer.units(under: node).first(where: { $0.question != nil }) {
                    studying = TrainerPlan(review: [Check.id(unit.id, .question)], fresh: [])
                } else if ProcessInfo.processInfo.arguments.contains("-autotrainercase"),
                          let unit = trainer.units(under: node).first(where: { $0.caseGap != nil }) {
                    studying = TrainerPlan(review: [Check.preposition(unit.id)], fresh: [])
                } else if !plan.isEmpty { studying = plan }
            }
            // `-autotrainerreset` asks to reset this block's progress, for screenshots; `-autotrainerreset now` resets
            // it without asking, to check the reset itself where nothing can tap the button.
            if ProcessInfo.processInfo.arguments.contains("-autotrainerreset"), node.children.isEmpty, saved > 0 {
                if Automation.value("-autotrainerreset") == "now" { trainer.reset(node) } else { confirmingReset = true }
            }
        }
    }

    private func studyTitle(_ state: StudyState) -> String {
        switch state {
        case .learn: return app.t("Учить", "Study")
        case .repeatAndLearn: return app.t("Повторить и учить", "Repeat and study")
        case .repeatOnly: return app.t("Повторить", "Repeat")
        case .allLearned: return app.t("Всё выучено", "All learned")
        case .pause(let until):
            guard let until else { return app.t("Перерыв", "Break") }
            if Calendar.current.isDateInTomorrow(until) { return app.t("Перерыв до завтра", "Break until tomorrow") }
            // The app's own language decides how the date is written, not the phone's.
            let day = until.formatted(Date.FormatStyle(locale: Locale(identifier: app.lang == .ru ? "ru_RU" : "en_GB")).day().month(.wide))
            return app.t("Перерыв до \(day)", "Break until \(day)")
        }
    }
}

struct NodeRow: View {
    @Environment(AppModel.self) private var app
    @Environment(TrainerModel.self) private var trainer
    @Environment(\.theme) private var theme
    let node: TrainerNode

    var body: some View {
        let counts = trainer.counts(node)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(node.de).font(.headline)
                Spacer(minLength: 8)
                if counts.due > 0 { DueBadge(count: counts.due) }
            }
            if let title = node.title(app.lang) { Text(title).font(.subheadline).foregroundStyle(theme.secondaryInk) }
            ProgressSquares(node: node)
            ProgressLine(counts: counts)
        }
        .padding(.vertical, 4)
    }
}

/// The progress of a set, group or block as small squares, in both looks and on every level (the owner's review of
/// 15 December 2026). On a block one square is one word; on a group or set one square is one block, so that the whole
/// set is seen at once and the row stays short.
/// A word: not started, started, learned. A block: nothing started, something started, everything learned.
struct ProgressSquares: View {
    @Environment(TrainerModel.self) private var trainer
    @Environment(\.theme) private var theme
    let node: TrainerNode

    var body: some View { Squares(states: states) }

    private var states: [SquareMark.State] {
        if node.children.isEmpty {
            return trainer.units(under: node).map { unit in
                switch trainer.progress.unitState(unit.id) {
                case .learned: return .full
                case .learning: return .started
                case .fresh: return .empty
                }
            }
        }
        return Self.blocks(of: node).map { block in
            let counts = trainer.counts(block)
            if counts.total > 0, counts.learned == counts.total { return .full }
            return counts.started > 0 ? .started : .empty
        }
    }

    private static func blocks(of node: TrainerNode) -> [TrainerNode] {
        node.children.isEmpty ? [node] : node.children.flatMap(blocks)
    }
}

/// Small squares in a row that wraps to as many lines as it needs: the one way progress is drawn, in the tree of
/// sets and during a session.
struct Squares: View {
    let states: [SquareMark.State]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 12, maximum: 12), spacing: 3)], alignment: .leading, spacing: 3) {
            ForEach(Array(states.enumerated()), id: \.offset) { _, state in SquareMark(state: state) }
        }
        .accessibilityHidden(true)
    }
}

/// One square of progress: nothing started, started, done. In the dark appearance the empty one is an outline: filled
/// it could hardly be told from the block it stands on.
struct SquareMark: View {
    enum State { case empty, started, full }
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let state: State

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 2)
        Group {
            switch state {
            case .full: shape.fill(theme.tint)
            case .started: shape.fill(theme.startedFill)
            case .empty:
                if colorScheme == .dark { shape.strokeBorder(theme.emptyStroke, lineWidth: 1.5) } else { shape.fill(theme.emptyFill) }
            }
        }
        .frame(width: 12, height: 12)
    }
}

struct ProgressLine: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    let counts: NodeCounts

    var body: some View {
        Text(app.t("начато \(counts.started) из \(counts.total) · выучено \(counts.learned)",
                   "started \(counts.started) of \(counts.total) · learned \(counts.learned)"))
            .font(.caption)
            .foregroundStyle(theme.secondaryInk)
            .monospacedDigit()
    }
}

/// The one mark for "due for repetition", on the trainer's first card, on sets, groups, blocks and words: a small
/// filled dot in the tint, like the mark of something unread. The owner chose it on 17 December 2026 after the clock
/// with an arrow and then the repeat sign of a music player, in four line weights, did not look right.
enum DueIcon {
    static let name = "circle.fill"
}

/// Units of a set, group or block are due for repetition now: the dot alone, without the
/// number, so that it does not shout (the owner's wish of 16 December 2026). VoiceOver still hears how many.
struct DueBadge: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    let count: Int

    var body: some View {
        Image(systemName: DueIcon.name)
            .font(.subheadline).imageScale(.small)
            .foregroundStyle(theme.due)
            .accessibilityLabel(app.t("Пора повторить: \(count)", "Due for repetition: \(count)"))
    }
}

// MARK: A unit

struct UnitRow: View {
    @Environment(AppModel.self) private var app
    @Environment(TrainerModel.self) private var trainer
    @Environment(\.theme) private var theme
    let unit: TrainerUnit

    var body: some View {
        let mark = stateMark(trainer.progress.unitState(unit.id))
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            // The same square as in the strip of squares above the list: the strip is the index of the list.
            SquareMark(state: mark.state)
                .accessibilityElement()
                .accessibilityLabel(mark.label)
            VStack(alignment: .leading, spacing: 2) {
                theme.worded(unit.de).font(.body.weight(.medium))
                if let forms = unit.forms { Text(forms).font(.caption).foregroundStyle(theme.secondaryInk) }
                Text(unit.meaning(app.lang)).font(.subheadline).foregroundStyle(theme.secondaryInk)
            }
            Spacer(minLength: 4)
            if trainer.progress.isUnitDue(unit.id, now: Date()) {
                Image(systemName: DueIcon.name).foregroundStyle(theme.due).font(.footnote).imageScale(.small)
                    .accessibilityLabel(app.t("пора повторить", "due for repetition"))
            }
        }
    }

    private func stateMark(_ state: UnitProgress.State) -> (state: SquareMark.State, label: String) {
        switch state {
        case .fresh: return (.empty, app.t("не начато", "not started"))
        case .learning: return (.started, app.t("изучается", "in progress"))
        case .learned: return (.full, app.t("выучено", "learned"))
        }
    }
}

struct UnitScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(TrainerModel.self) private var trainer
    @Environment(\.theme) private var theme
    let unit: TrainerUnit

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                UnitCard(unit: unit)
                Text(status).font(.footnote).foregroundStyle(theme.secondaryInk)
            }
            .padding(16)
        }
        .themedGround(theme)
        .navigationTitle(unit.de)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The word as a whole: its meaning and, for a word of the prepositions set, its preposition.
    private var status: String {
        switch trainer.progress.unitState(unit.id) {
        case .fresh: return app.t("Не начато.", "Not started.")
        case .learned: return app.t("Выучено.", "Learned.")
        case .learning:
            guard let due = trainer.progress.unitDue(unit.id) else { return "" }
            if due <= Date() { return app.t("Пора повторить.", "Due for repetition.") }
            return app.t("Следующее повторение: ", "Next repetition: ") + due.formatted(date: .abbreviated, time: .omitted)
        }
    }
}

/// Everything the set knows about one unit, and the switch "I already know this". The viewing pass before learning
/// shows the same card.
struct UnitCard: View {
    @Environment(AppModel.self) private var app
    @Environment(TrainerModel.self) private var trainer
    @Environment(\.theme) private var theme
    let unit: TrainerUnit

    var body: some View {
        let header = unit.header(ru: app.lang == .ru)
        VStack(alignment: .leading, spacing: 14) {
            if let field = theme.field(header.gender) {
                // Munich 72: the same word header as on the dictionary card, then the forms and the meaning on white.
                VStack(alignment: .leading, spacing: 0) {
                    WordHeader(label: header.label, word: header.word, spoken: unit.spoken, field: field)
                    VStack(alignment: .leading, spacing: 6) {
                        if unit.de != unit.spoken { Text(unit.de).font(.subheadline.weight(.medium)) }
                        if let forms = unit.forms { Text(forms).font(.subheadline).foregroundStyle(theme.secondaryInk) }
                        if let government = unit.gov { Text(government).font(.subheadline.weight(.medium)).foregroundStyle(TrainerStyle.government) }
                        Text(unit.meaning(app.lang)).font(.title3)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: theme.radius))
            } else {
                // Sapporo 72: one block built like its dictionary card. The line above the word names the part of
                // speech, the word is the dictionary form at the same size, and what the set writes beside it
                // follows under it.
                VStack(alignment: .leading, spacing: 8) {
                    Text(plainLabel(header)).font(.caption.weight(.semibold)).foregroundStyle(theme.secondaryInk)
                    HStack(alignment: .center, spacing: Theme.speakerGap) {
                        FittedWord(text: unit.spoken, size: 28, style: .title, shown: theme.worded(unit.spoken))
                        SpeakButton(text: unit.spoken, font: .title3)
                    }
                    // Plain: one inked article per card, on the headword.
                    if unit.de != unit.spoken { Text(unit.de).font(.subheadline.weight(.medium)) }
                    if let forms = unit.forms { Text(forms).font(.subheadline).foregroundStyle(theme.secondaryInk) }
                    if let government = unit.gov { Text(government).font(.subheadline.weight(.medium)).foregroundStyle(TrainerStyle.government) }
                    // The note "Russian says it otherwise" comes only after a mistake (the owner, 18 December 2026).
                    Text(unit.meaning(app.lang)).font(.body)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    MarkedLine(text: unit.sDe).font(.body.weight(.medium))
                    Spacer(minLength: 0)
                    SpeakButton(text: MarkedText(unit.sDe).plain)
                }
                MarkedLine(text: unit.translation(app.lang)).font(.subheadline).foregroundStyle(theme.secondaryInk)
                // The short second example of a verb: a row of the same block, German first, with its speaker.
                if let translation = unit.shortTranslation(app.lang), let shortDe = unit.shortDe {
                    Divider().padding(.vertical, 2)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(shortDe).font(.body.weight(.medium))
                        Spacer(minLength: 0)
                        SpeakButton(text: shortDe)
                    }
                    Text(translation).font(.subheadline).foregroundStyle(theme.secondaryInk)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
            if let line = unit.line {
                Text(line).font(.footnote).foregroundStyle(theme.secondaryInk)
            }
            // On: the word is learned for good and the trainer leaves it alone. It is also on for a word learned by
            // the exercises. Off: the word is new again.
            Toggle(app.t("Уже знаю", "I already know this"), isOn: Binding(
                get: { trainer.progress.unitState(unit.id) == .learned },
                set: { known in if known { trainer.markKnown(unit.id) } else { trainer.resetUnit(unit.id) } }))
                .tint(theme.tint)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
                .accessibilityIdentifier("knownSwitch")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The line above the word in Sapporo 72: the part of speech, and for a noun its gender in words. The article is
    /// not repeated: this look writes it with the word.
    private func plainLabel(_ header: (label: String, word: String, gender: Gender?)) -> String {
        guard header.gender != nil, let gender = header.label.components(separatedBy: " · ").last else { return header.label }
        return app.t("существительное", "noun") + " · " + gender
    }
}

enum TrainerStyle {
    static let government = Color.orange
}

/// A sentence with the studied word highlighted, and the preposition with its case in a second colour.
struct MarkedLine: View {
    let text: String

    var body: some View {
        Text(attributed).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        for piece in MarkedText(text).pieces {
            var part = AttributedString(piece.text)
            switch piece.mark {
            case .word:
                part.backgroundColor = Color.accentColor.opacity(0.18)
                part.inlinePresentationIntent = .stronglyEmphasized
            case .government:
                part.foregroundColor = TrainerStyle.government
                part.inlinePresentationIntent = .stronglyEmphasized
            default:
                break
            }
            result.append(part)
        }
        return result
    }
}
