import DictCore
import SwiftUI

/// One study session: the new words are looked through first, then come the exercises.
struct StudyScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(TrainerModel.self) private var trainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    let plan: TrainerPlan
    private enum Phase { case viewing, exercises, done }
    @State private var phase = Phase.viewing
    /// New units not looked at before: the viewing pass shows these.
    @State private var toView: [String] = []
    @State private var viewIndex = 0
    /// The sound of this session, for new cards and listening reviews alike. Every session starts without it; the
    /// speaker button or the answer to "Switch the sound on?" turns it on until the session ends. A choice kept between
    /// sessions would speak aloud in the bus the day after a session at home (the owner, 18 December 2026).
    @State private var sessionSound = false
    @State private var speechAvailable = true
    /// "Study without sound" in the settings: no word is read aloud by itself, listening reviews are written, and
    /// nothing asks about the sound.
    @AppStorage(TrainerSound.silentKey) private var silent = false
    private var soundOn: Bool { sessionSound && !silent }
    /// Whether "Switch the sound on?" was answered in this session.
    @State private var soundAsked = false
    /// How many of the new units the learner switched to "I already know this" while looking through them.
    @State private var knownCount = 0
    @State private var session = TrainerSession(plan: TrainerPlan(review: [], fresh: []))
    /// The units of this session in the order they first come up, and those answered at least once: the row of
    /// squares above the exercise is drawn from them.
    @State private var sessionUnits: [String] = []
    @State private var touched: Set<String> = []
    @State private var exercise: Exercise?
    @State private var chosen: Int?
    @State private var submittedPhrase: [String]?
    private var answered: Bool { chosen != nil || submittedPhrase != nil }
    /// The typed exercise's answer. Once it is checked, `chosen` is set too, to the right option for a right answer and
    /// to -1 for a wrong one, so the verdict, the card and "Next" follow as after a choice.
    @State private var typing = TypedAttempt()
    @State private var started = false
    /// The mistakes of this session by kind, from the first answer to each check: the summary names them.
    @State private var mistakeCounts: [MistakeKind: Int] = [:]
    @State private var firstTries: Set<String> = []

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .viewing: viewing
                case .exercises: exercises
                case .done: summary
                }
            }
            .themedGround(theme)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark").thinLine() }
                        .accessibilityLabel(app.t("Закончить занятие", "End the session"))
                }
                ToolbarItem(placement: .principal) { Text(heading).font(.subheadline.weight(.semibold)).monospacedDigit() }
                if !voiceOver && !silent && (phase == .viewing || (exercise?.kind == .listen && speechAvailable && !answered)) {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            if let exercise, asksForSound(exercise) { soundAsked = true }
                            let enabled = !soundOn
                            sessionSound = enabled
                            if !enabled { Speaker.shared.stop() }
                            else if phase == .viewing { speakCurrent() }
                        } label: {
                            Image(systemName: soundOn ? "speaker.wave.2.fill" : "speaker.slash").thinLine()
                        }
                        .accessibilityLabel(app.t("Озвучивать слова сразу", "Read the words aloud at once"))
                        .accessibilityValue(soundOn ? app.t("включено", "on") : app.t("выключено", "off"))
                        .accessibilityIdentifier("autoSpeakButton")
                    }
                }
            }
        }
        .onAppear {
            trainer.studyOnScreen = true
            start()
        }
        .onChange(of: voiceOver) { if voiceOver { Speaker.shared.stop() } }
        .onDisappear {
            trainer.studyOnScreen = false
            Speaker.shared.stop()
        }
    }

    private var heading: String {
        switch phase {
        case .viewing: return app.t("Новые слова · \(viewIndex + 1) из \(toView.count)", "New words · \(viewIndex + 1) of \(toView.count)")
        case .exercises: return app.t("Осталось: \(session.queue.count)", "Left: \(session.queue.count)")
        // The summary says it itself, in large letters; twice on one screen was once too many.
        case .done: return ""
        }
    }

    private func start() {
        guard !started else { return }
        started = true
        toView = plan.fresh.filter { !trainer.progress[$0].seen }
        // `-autotrainerskipview` goes straight to the exercises, for screenshots.
        if toView.isEmpty || ProcessInfo.processInfo.arguments.contains("-autotrainerskipview") { beginExercises() }
        else if soundOn { speakCurrent() }
    }

    /// Reads the word of the card in view, the way the speaker on the card does: with its article.
    private func speakCurrent() {
        guard !voiceOver, phase == .viewing, toView.indices.contains(viewIndex),
              let unit = trainer.data?.units[toView[viewIndex]] else { return }
        Speaker.shared.say(Spoken.text(unit.spoken))
    }

    // MARK: Viewing pass

    @ViewBuilder private var viewing: some View {
        if toView.indices.contains(viewIndex), let unit = trainer.data?.units[toView[viewIndex]] {
            VStack(spacing: 0) {
                ScrollView {
                    UnitCard(unit: unit).padding(16)
                }
                Divider()
                // "I already know this" is a switch on the card itself, so one button is left here.
                Button {
                    trainer.markSeen(unit.id)
                    nextCard()
                } label: {
                    Text(app.t("Дальше", "Next")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(theme.buttonFill)
                .accessibilityIdentifier("nextCardButton")
                .controlSize(.large)
                .padding(16)
            }
        }
    }

    private func nextCard() {
        if viewIndex + 1 < toView.count {
            viewIndex += 1
            if soundOn { speakCurrent() }
        } else {
            beginExercises()
        }
    }

    private func beginExercises() {
        // A new unit switched to "I already know this" during the viewing is learned and gets no exercises.
        let fresh = plan.fresh.filter { trainer.progress[$0].state != .learned }
        knownCount = plan.fresh.count - fresh.count
        var first = plan.review
        var rest = fresh
        // `-autotrainerfirst die`: the session opens with the first new word written with that article, for a
        // screenshot of one gender.
        if let article = Automation.value("-autotrainerfirst"),
           let id = fresh.first(where: { trainer.data?.units[$0]?.spoken.hasPrefix(article + " ") == true }) {
            first.insert(id, at: 0)
            rest.removeAll { $0 == id }
        }
        // Pick the first eligible verb before the session shuffles the new words.
        if ProcessInfo.processInfo.arguments.contains("-autotrainerform"),
           let id = (first + rest).first(where: { trainer.data?.units[Check.unit($0)]?.tenses != nil }) {
            let form = Check.id(Check.unit(id), .form)
            first.removeAll { $0 == form }
            first.insert(form, at: 0)
        }
        // A mixed block may start with a noun. Pick an available phrase for the screenshot.
        if ProcessInfo.processInfo.arguments.contains("-autotrainerphrase"),
           let id = (first + rest).first(where: { check in
               guard let unit = trainer.data?.units[Check.unit(check)] else { return false }
               return unit.phrase != nil && unit.shortTranslation(app.lang) != nil
           }) {
            let check = Check.id(Check.unit(id), .phrase)
            first.removeAll { $0 == check }
            first.insert(check, at: 0)
        }
        session = TrainerSession(plan: TrainerPlan(review: first, fresh: rest))
        session.typeable = trainer.data?.typeable ?? []
        sessionUnits = session.queue
        touched = []
        phase = .exercises
        loadExercise()
    }

    // MARK: Exercises

    private func loadExercise() {
        if exercise?.kind == .listen { Speaker.shared.stop() }
        chosen = nil
        submittedPhrase = nil
        typing = TypedAttempt()
        speechAvailable = true
        guard let data = trainer.data, let id = session.current, let unit = data.units[Check.unit(id)] else {
            exercise = nil
            phase = .done
            return
        }
        var generator = SystemRandomNumberGenerator()
        // `-autotrainerword` shows the second exercise for the first unit, `-autotrainerprep` its preposition exercise
        // when it has one, and `-autotrainerchoose <n>` picks an option a moment after the exercise appears, as a tap
        // would: all three are for screenshots.
        let arguments = ProcessInfo.processInfo.arguments
        var kind = session.exercise(for: id, progress: trainer.progress, hasCaseGap: unit.caseGap != nil)
        if session.answered == 0, arguments.contains("-autotrainerword") { kind = .word }
        if session.answered == 0, arguments.contains("-autotrainerprep"), unit.gap != nil { kind = .preposition }
        if session.answered == 0, arguments.contains("-autotrainerlisten") {
            kind = .listen
            sessionSound = true
        }
        if session.answered == 0, arguments.contains("-autotrainerlistenask") { kind = .listen }
        if arguments.contains("-autotrainercase"), Check.kind(id) == .preposition, unit.caseGap != nil { kind = .prepositionCase }
        // `-autotrainertype` shows the typed exercise for the first unit, and `-autotrainertypeanswer <text>` types
        // that answer and checks it: for screenshots.
        if session.answered == 0, arguments.contains("-autotrainertype"), unit.typed != nil { kind = .typed }
        if kind == .typed, unit.typed == nil { kind = .word }
        let step = session.exerciseStep(for: id, progress: trainer.progress)
        exercise = Exercise(unit: unit, kind: kind, lang: app.lang, data: data, step: step, using: &generator)
        if session.answered == 0, kind == .typed, let answer = Automation.value("-autotrainertypeanswer"), let exercise {
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                typing.text = answer
                checkTyped(exercise)
            }
        }
        // `-autotraineranswers <n>` answers the first n exercises rightly, one after another, to see the row of
        // squares fill.
        if let n = Automation.value("-autotraineranswers").flatMap(Int.init), session.answered < n, let exercise {
            // `-autopace <ms>` slows the steps down, so that a screen recording can be followed.
            let pace = Automation.value("-autopace").flatMap(Int.init) ?? 250
            Task {
                try? await Task.sleep(for: .milliseconds(pace))
                if exercise.kind == .phrase, let phrase = exercise.unit.phrase {
                    submitPhrase(phrase.words, in: exercise)
                } else {
                    choose(exercise.correct, in: exercise)
                }
                try? await Task.sleep(for: .milliseconds(pace))
                loadExercise()
            }
        }
        // `-autotrainerwrong` gives a wrong answer to the first exercise, to see the feedback after a mistake.
        if session.answered == 0, arguments.contains("-autotrainerwrong"), let exercise,
           let wrong = exercise.options.indices.first(where: { $0 != exercise.correct }) {
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                if exercise.kind == .phrase, let phrase = exercise.unit.phrase {
                    submitPhrase(phrase.words.dropLast() + [phrase.extras[0]], in: exercise)
                } else {
                    choose(wrong, in: exercise)
                }
            }
        }
        if session.answered == 0, let n = Automation.value("-autotrainerchoose").flatMap(Int.init),
           let exercise, exercise.kind != .phrase, exercise.options.indices.contains(n) {
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                choose(n, in: exercise)
            }
        }
    }

    /// The answer counts from the moment of the choice: closing the session on the feedback card does not lose it.
    private func choose(_ index: Int, in exercise: Exercise) {
        guard !answered, self.exercise?.id == exercise.id else { return }
        chosen = index
        record(exercise, confusedWith: exercise.confusedUnit(at: index))
    }

    private func submitPhrase(_ words: [String], in exercise: Exercise) {
        guard !answered, self.exercise?.id == exercise.id, words.count == exercise.unit.phrase?.words.count else { return }
        submittedPhrase = words
        record(exercise)
    }

    private func isRight(_ exercise: Exercise) -> Bool {
        if let submittedPhrase { return exercise.unit.phrase?.accepts(submittedPhrase) == true }
        return chosen == exercise.correct
    }

    private func record(_ exercise: Exercise, confusedWith other: String? = nil) {
        guard let id = session.current else { return }
        touched.insert(id)
        _ = countMistakes(isRight(exercise) ? [] : exercise.mistakes(), of: id)
        // A screenshot preview must not start or advance a ladder in the learner's progress.
        let arguments = ProcessInfo.processInfo.arguments
        let preview = (self.exercise?.kind == .listen && Check.isExtra(id))
            || (exercise.kind == .verbGap && arguments.contains("-autotrainerverb"))
            || (exercise.kind == .question && arguments.contains("-autotrainerquestion"))
            || (exercise.kind == .prepositionCase && arguments.contains("-autotrainercase"))
            || ((exercise.kind == .form || exercise.kind == .phrase) && !plan.review.contains(id))
        if preview {
            var copy = trainer.progress
            if copy[id].step == 0 { copy.record(id, correct: true, now: Date()) }
            session.answer(correct: isRight(exercise), progress: &copy, now: Date())
        } else {
            trainer.answer(&session, correct: isRight(exercise), confusedWith: other)
        }
    }

    /// A typed answer counts from the moment it is checked, as a choice does.
    private func checkTyped(_ exercise: Exercise) {
        guard chosen == nil, let reference = exercise.unit.typed else { return }
        let submission = TypedSubmission(session: session, progress: trainer.progress, typed: typing.text, date: Date())
        let result = TypedResult(checking: typing.text, against: reference)
        if result.lacksOnlyArticle && !typing.choosingArticle {
            typing.choosingArticle = true
            AccessibilityNotification.Announcement(app.t("Слово верное. Выберите артикль", "The word is right. Choose the article")).post()
            return
        }
        typing.choosingArticle = false
        typing.result = result
        typing.before = submission
        chosen = result.isRight ? exercise.correct : -1
        if let id = session.current {
            touched.insert(id)
            typing.counted = countMistakes(exercise.mistakes(typed: result), of: id)
        }
        trainer.answer(&session, correct: result.isRight, now: submission.date)
        // The verdict appears where the keyboard was, away from the field VoiceOver is on: it is read out.
        let verdict = !result.isRight ? app.t("Неверно. Правильно: ", "Wrong. Right answer: ") + reference.text
            : result.spelling == .typo ? app.t("Верно, с опечаткой. Пишется: ", "Right, with a typo. It is spelled ") + reference.text
            : app.t("Верно", "Right")
        AccessibilityNotification.Announcement(verdict).post()
    }

    /// The article chosen after a noun typed without it goes in front of the answer, which is then checked as if typed
    /// so: a wrong article is a wrong answer, as when it is typed.
    private func chooseArticle(_ article: String, in exercise: Exercise) {
        guard typing.choosingArticle, chosen == nil, self.exercise?.id == exercise.id else { return }
        typing.text = article + " " + typing.text.trimmingCharacters(in: .whitespacesAndNewlines)
        checkTyped(exercise)
    }

    /// Only the first answer to a check counts, as for "Right on the first try"; a retry adds nothing.
    private func countMistakes(_ kinds: [MistakeKind], of id: String) -> [MistakeKind] {
        guard firstTries.insert(id).inserted else { return [] }
        for kind in kinds { mistakeCounts[kind, default: 0] += 1 }
        return kinds
    }

    /// "My answer is right too": the answer counts as right after all, and the disagreement is kept.
    private func overrule(_ exercise: Exercise) {
        guard let before = typing.before, !typing.overruled else { return }
        typing.overruled = true
        chosen = exercise.correct
        trainer.overrule(&session, before: before)
        for kind in typing.counted { mistakeCounts[kind] = (mistakeCounts[kind] ?? 1) - 1 }
        typing.counted = []
        AccessibilityNotification.Announcement(app.t("Засчитано как верный ответ", "Counted as right")).post()
    }

    /// The session as squares, one per word, as progress is drawn everywhere else in the trainer (the owner's wish
    /// of 16 December 2026). Empty: the word has not come up yet. Started: it was answered and comes again in this
    /// session, as a new word between its two exercises or a word answered wrongly. Full: done for today.
    private var sessionSquares: [SquareMark.State] {
        let waiting = Set(session.queue)
        return sessionUnits.map { id in
            if !waiting.contains(id) { return .full }
            return touched.contains(id) ? .started : .empty
        }
    }

    /// The first listening review of a session with the sound off asks whether to switch the sound on. Without the
    /// question the review quietly became the written exercise, and nothing told that it depends on the speaker
    /// button. Whoever always studies without sound says so once in the settings (the owner, 18 December 2026).
    private func asksForSound(_ exercise: Exercise) -> Bool {
        exercise.kind == .listen && !soundOn && !silent && !soundAsked && !voiceOver && speechAvailable
            && !exercise.unit.spoken.isEmpty && Speaker.voice != nil
    }

    private func answerSoundQuestion(soundOn enabled: Bool) {
        soundAsked = true
        if enabled { sessionSound = true }
    }

    private var soundQuestion: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(app.t("Это упражнение на слух", "This is a listening exercise")).font(.title3.weight(.medium))
                    Text(app.t("Телефон произнесёт немецкое слово, а вы выберете его значение. Включить звук?",
                               "The phone says a German word, and you choose its meaning. Switch the sound on?"))
                    Text(app.t("Выбор действует до конца занятия. Без звука вместо упражнения на слух будет обычное. Заниматься всегда без звука можно выбрать в настройках.",
                               "The choice holds until the session ends. Without sound the usual exercise comes instead. The settings can make every session silent."))
                        .font(.subheadline).foregroundStyle(theme.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            Divider()
            VStack(spacing: 6) {
                Button {
                    answerSoundQuestion(soundOn: true)
                } label: {
                    Text(app.t("Включить звук", "Switch the sound on")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(theme.buttonFill)
                .controlSize(.large)
                .accessibilityIdentifier("listenSoundOnButton")
                Button {
                    answerSoundQuestion(soundOn: false)
                } label: {
                    Text(app.t("Без звука", "Without sound")).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain).foregroundStyle(theme.tint)
                .accessibilityIdentifier("listenSoundOffButton")
            }
            .padding(16)
        }
    }

    @ViewBuilder private var exercises: some View {
        if let planned = exercise, asksForSound(planned) {
            VStack(spacing: 0) {
                Squares(states: sessionSquares)
                    .padding(.horizontal, 16).padding(.top, 10)
                soundQuestion
            }
        } else if let planned = exercise {
            let exercise = planned.presented(muted: !soundOn, speechAvailable: speechAvailable, voiceOver: voiceOver)
            VStack(spacing: 0) {
                Squares(states: sessionSquares)
                    .padding(.horizontal, 16).padding(.top, 10)
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(question(exercise.kind)).font(.subheadline).foregroundStyle(theme.secondaryInk)
                        VStack(alignment: .leading, spacing: 6) {
                            if exercise.kind == .listen {
                                ListenPrompt {
                                    guard soundOn, !voiceOver, self.exercise?.id == exercise.id else { return }
                                    speechAvailable = Speaker.shared.say(exercise.unit.spoken, forListening: true)
                                }
                            } else if exercise.kind == .form {
                                FormPrompt(text: sentence(exercise), meaning: exercise.unit.meaning(app.lang))
                            } else if exercise.kind == .question {
                                QuestionLine(text: sentence(exercise)).font(.title3.weight(.medium))
                            } else {
                                MarkedLine(text: sentence(exercise)).font(.title3.weight(.medium))
                                    .accessibilityLabel(promptLabel(exercise))
                            }
                            // The translation narrows the choice to the intended meaning.
                            if exercise.kind == .preposition || exercise.kind == .prepositionCase || exercise.kind == .verbGap {
                                MarkedLine(text: exercise.unit.translation(app.lang)).font(.subheadline).foregroundStyle(theme.secondaryInk)
                            }
                        }
                        // The verdict belongs to the options and stands close under them; the card of the word
                        // follows at the distance of a new block. Right above the card it read as the card's heading,
                        // and in Sapporo 72 the red article of a "die" noun under the red "Wrong" read as the
                        // mistake (final style review, 16 December 2026).
                        VStack(alignment: .leading, spacing: 8) {
                            if exercise.kind == .phrase, let phrase = exercise.unit.phrase {
                                PhraseExercise(tiles: exercise.options, count: phrase.words.count, submitted: submittedPhrase) {
                                    submitPhrase($0, in: exercise)
                                }
                            } else if exercise.kind == .typed && typing.choosingArticle && !answered {
                                // The keyboard goes down and the article is chosen like any option.
                                Text(app.t("Слово верное. Какой у него артикль?", "The word is right. Which article does it take?"))
                                    .font(.body.weight(.medium))
                                VStack(spacing: 10) {
                                    ForEach(["der", "die", "das"], id: \.self) { article in
                                        OptionButton(text: article + " " + typing.text.trimmingCharacters(in: .whitespacesAndNewlines), state: .open) {
                                            chooseArticle(article, in: exercise)
                                        }
                                        .accessibilityIdentifier("article-\(article)")
                                    }
                                }
                            } else if exercise.kind != .typed {
                                // The typed exercise has its field at the bottom of the screen and no options here.
                                VStack(spacing: 10) {
                                    ForEach(Array(exercise.options.enumerated()), id: \.offset) { index, option in
                                        OptionButton(text: option, state: optionState(index, exercise)) { choose(index, in: exercise) }
                                    }
                                }
                            }
                            if answered {
                                verdict(exercise).id("feedback")
                                if exercise.kind == .question, let question = exercise.unit.question {
                                    QuestionLine(text: question.feedback).font(.body.weight(.medium))
                                }
                                if let note = exercise.feedbackNote(correct: isRight(exercise)) {
                                    RussianNoteLine(note: note)
                                }
                                if exercise.kind == .phrase, !isRight(exercise), let right = exercise.unit.shortDe {
                                    Text(right).font(.body.weight(.medium))
                                        .accessibilityLabel(app.t("Правильный ответ: ", "Correct answer: ") + right)
                                }
                            }
                            if exercise.kind == .typed, let reference = exercise.unit.typed {
                                TypedFeedback(reference: reference, attempt: typing) { overrule(exercise) }
                            }
                        }
                        if answered { feedback(exercise) }
                    }
                    .padding(16)
                }
                // Every exercise starts at the top of its own scroll view.
                .id(exercise.id)
                // At a large text size the options fill the screen, and the feedback with the right answer would stay
                // below the "Next" button. After the choice it is scrolled into view; where everything fits, nothing moves.
                .onChange(of: answered) {
                    guard answered else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(80))
                        withAnimation { proxy.scrollTo("feedback", anchor: .top) }
                    }
                }
                }
                if answered {
                    Divider()
                    Button {
                        loadExercise()
                    } label: {
                        Text(app.t("Дальше", "Next")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(theme.buttonFill)
                    .controlSize(.large)
                    .padding(16)
                    .accessibilityIdentifier("nextExerciseButton")
                } else if exercise.kind == .typed, !typing.choosingArticle, let reference = exercise.unit.typed {
                    Divider()
                    TypedInputBar(text: $typing.text, reference: reference) { checkTyped(exercise) }
                        .id(exercise.id)
                }
            }
        }
    }

    private func question(_ kind: ExerciseKind) -> String {
        switch kind {
        case .meaning: return app.t("Что значит выделенное слово?", "What does the highlighted word mean?")
        case .listen: return app.t("Что значит услышанное слово?", "Which word did you hear? Choose its meaning.")
        case .word: return app.t("Какое немецкое слово стоит на месте выделенного?", "Which German word stands for the highlighted one?")
        case .preposition: return app.t("Какой предлог пропущен?", "Which preposition is missing?")
        case .prepositionCase: return app.t("Какая форма подходит после предлога?", "Which form fits after the preposition?")
        case .verbGap: return app.t("Какой глагол пропущен?", "Which verb is missing?")
        case .form: return app.t("Какая форма глагола подходит?", "Which verb form fits?")
        case .phrase: return app.t("Составьте фразу по-немецки.", "Build the German phrase.")
        case .question: return app.t("С чего начинается вопрос?", "How does the question start?")
        case .typed: return app.t("Напишите выделенное по-немецки, в начальной форме", "Type the highlighted part in German, in its dictionary form")
        }
    }

    /// What VoiceOver reads for the sentence. The typed exercise asks for the highlighted words, which a voice does
    /// not show, so it names them after the sentence.
    private func promptLabel(_ exercise: Exercise) -> String {
        let plain = exercise.prompt.plain.replacingOccurrences(of: TrainerUnit.blank, with: app.t("пропуск", "blank"))
        guard exercise.kind == .typed else { return plain }
        let marked = MarkedText(sentence(exercise)).pieces.filter { $0.mark == .word }.map { $0.text.trimmingCharacters(in: .whitespaces) }
        guard !marked.isEmpty else { return plain }
        let stop = plain.last.map { ".!?…".contains($0) } == true ? " " : ". "
        return plain + stop + app.t("Выделено: ", "Highlighted: ") + marked.joined(separator: ", ")
    }

    private func sentence(_ exercise: Exercise) -> String {
        switch exercise.kind {
        case .meaning: return exercise.unit.sDe
        case .listen: return ""
        case .word: return exercise.unit.translation(app.lang)
        case .preposition: return exercise.unit.gapped
        case .prepositionCase: return exercise.unit.caseGap?.sentence ?? exercise.unit.sDe
        case .verbGap: return exercise.unit.verbGapped
        case .form: return exercise.prompt.plain
        case .phrase: return exercise.prompt.plain
        case .question: return exercise.prompt.plain
        case .typed: return exercise.unit.translation(app.lang)
        }
    }

    private func optionState(_ index: Int, _ exercise: Exercise) -> OptionButton.State {
        guard let chosen else { return .open }
        if index == exercise.correct { return .right }
        return index == chosen ? .wrong : .closed
    }

    /// The verdict. The icon carries the colour and the word stands in ink: green letters on white had a contrast
    /// of 2.2:1.
    private func verdict(_ exercise: Exercise) -> some View {
        let right = isRight(exercise)
        return HStack(spacing: 6) {
            Image(systemName: right ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(right ? Color.green : Color.red)
            Text(right ? app.t("Верно", "Right") : app.t("Неверно", "Wrong"))
        }
        .font(.subheadline.weight(.semibold))
        .accessibilityElement(children: .combine)
    }

    /// After the choice the learner sees the whole unit: the sentence in both languages, the word and its forms.
    private func feedback(_ exercise: Exercise) -> some View {
        let unit = exercise.unit
        let header = unit.header(ru: app.lang == .ru)
        let field = theme.field(header.gender)
        return VStack(alignment: .leading, spacing: 8) {
            // The unit as one block, built like the word's card. In Munich 72 the gender field is the top of the
            // block, from edge to edge, as on every other card.
            VStack(alignment: .leading, spacing: 0) {
                if let field {
                    WordHeader(label: header.label, word: header.word, spoken: unit.spoken, field: field, compact: true)
                }
                VStack(alignment: .leading, spacing: 6) {
                    if field == nil {
                        HStack(alignment: .center, spacing: Theme.speakerGap) {
                            FittedWord(text: unit.spoken, size: 22, style: .title2, shown: theme.worded(unit.spoken))
                            SpeakButton(text: unit.spoken, font: .body)
                        }
                    }
                    // Plain: one inked article per card, on the headword.
                    if unit.de != unit.spoken { Text(unit.de).font(.footnote.weight(.medium)) }
                    if let forms = unit.forms { Text(forms).font(.footnote).foregroundStyle(theme.secondaryInk) }
                    if let government = unit.gov { Text(government).font(.footnote.weight(.medium)).foregroundStyle(TrainerStyle.government) }
                    Text(unit.meaning(app.lang)).font(.subheadline)
                    if let chosen, let id = exercise.confusedUnit(at: chosen), let other = trainer.data?.units[id] {
                        ChosenWord(unit: other)
                    }
                    Divider().padding(.vertical, 2)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        MarkedLine(text: unit.sDe).font(.subheadline.weight(.medium))
                        Spacer(minLength: 0)
                        SpeakButton(text: MarkedText(unit.sDe).plain)
                    }
                    MarkedLine(text: unit.translation(app.lang)).font(.footnote).foregroundStyle(theme.secondaryInk)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: theme.radius))
        }
    }

    // MARK: Summary

    private var summary: some View {
        VStack(spacing: 0) {
            ScrollView {
                results.padding(16)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            Button { dismiss() } label: { Text(app.t("Готово", "Done")).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(theme.buttonFill)
                .controlSize(.large)
                .padding(16)
        }
    }

    private func mistakeName(_ kind: MistakeKind) -> String {
        switch kind {
        case .article: return app.t("артикль", "article")
        case .preposition: return app.t("предлог", "preposition")
        case .grammaticalCase: return app.t("падеж", "case")
        case .umlaut: return app.t("умлаут", "umlaut")
        case .sich: return "sich"
        case .verbForm: return app.t("форма глагола", "verb form")
        }
    }

    private var results: some View {
        let score = session.summary
        let missed = score.missed.compactMap { trainer.data?.units[$0] }
        return VStack(spacing: 16) {
            // In the colour of the look, like every tick that only says "done"; green is kept for a right answer.
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(theme.tint).accessibilityHidden(true)
            Text(app.t("Занятие окончено", "Session finished")).font(.title2.weight(.semibold))
            VStack(spacing: 4) {
                if score.checks > 0 {
                    Text(app.t("Верно с первого раза: \(score.rightFirstTime) из \(score.checks)",
                               "Right on the first try: \(score.rightFirstTime) of \(score.checks)"))
                }
                let kinds = MistakeKind.allCases.filter { (mistakeCounts[$0] ?? 0) > 0 }
                    .enumerated().sorted { (mistakeCounts[$0.element]!, -$0.offset) > (mistakeCounts[$1.element]!, -$1.offset) }
                    .map(\.element)
                if !kinds.isEmpty {
                    Text(app.t("В чём ошибки: ", "Mistakes in: ")
                         + kinds.map { "\(mistakeName($0)) — \(mistakeCounts[$0]!)" }.joined(separator: ", "))
                }
                if knownCount > 0 { Text(app.t("Отмечено «уже знаю»: \(knownCount)", "Marked as known: \(knownCount)")) }
                if let rate = trainer.progress.recalledOnTimePercent {
                    Text(app.t("Вспомнено в срок: \(rate) %", "Recalled on time: \(rate)%"))
                }
                // Words, not checks, as everywhere the learner sees a count.
                let remaining = trainer.duePlan().dueWords
                if remaining > 0 {
                    Text(app.t("Ещё ждут повторения слов: \(remaining)", "Words still due: \(remaining)"))
                }
            }
            .font(.subheadline).foregroundStyle(theme.secondaryInk).monospacedDigit()
            if !missed.isEmpty { MissedWords(words: missed, more: score.more) }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

/// One answer option. After the choice the right one turns green and a wrong choice red.
struct OptionButton: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    enum State { case open, right, wrong, closed }
    let text: String
    let state: State
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(text).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                if state == .right {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.green).accessibilityLabel(app.t("верно", "right"))
                }
                if state == .wrong {
                    Image(systemName: "xmark").fontWeight(.semibold).foregroundStyle(.red).accessibilityLabel(app.t("неверно", "wrong"))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 13)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(.primary)
            .background(background, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(border, lineWidth: state == .open || state == .closed ? 1 : 2))
            .contentShape(RoundedRectangle(cornerRadius: radius))
        }
        .buttonStyle(.plain)
        // Not `.disabled`: that would grey out the right answer the learner should now read.
        .allowsHitTesting(state == .open)
        .opacity(state == .closed ? 0.5 : 1)
        .accessibilityAddTraits(state == .right ? .isSelected : [])
    }

    private var background: Color {
        switch state {
        case .right: return Color.green.opacity(0.14)
        case .wrong: return Color.red.opacity(0.12)
        default: return theme.surface
        }
    }

    private var radius: CGFloat { theme.isMunich ? theme.radius : 12 }

    private var border: Color {
        switch state {
        case .right: return Color.green
        case .wrong: return Color.red
        default: return theme.isMunich ? theme.tint.opacity(0.4) : Color(.separator).opacity(0.5)
        }
    }
}
