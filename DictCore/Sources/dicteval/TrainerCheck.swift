import DictCore
import Foundation

/// Checks of the trainer's rules and of the data file, run on the Mac by `dicteval --check-trainer <wortschatz.json>`.
enum TrainerSelfCheck {
    static func run(dataURL: URL) -> [(ok: Bool, what: String)] {
        var results: [(ok: Bool, what: String)] = []
        func expect(_ ok: Bool, _ what: String) { results.append((ok, what)) }

        // Marks
        let marked = MarkedText("Ich [warte] seit einer Stunde {auf den} Bus.")
        expect(marked.plain == "Ich warte seit einer Stunde auf den Bus.", "marks are removed from the plain text")
        expect(marked.pieces.map(\.mark) == [.none, .word, .none, .government, .none], "word and preposition marks are told apart")

        // The ladder
        let day: TimeInterval = 86_400
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let calendar = Calendar.current
        func days(from a: Date, to b: Date) -> Int {
            calendar.dateComponents([.day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b)).day ?? -1
        }
        var progress = TrainerProgress()
        expect(Ladder.exercise(atStep: 0) == .meaning && Ladder.exercise(atStep: 1) == .word, "a new unit gets the meaning exercise, then the word exercise")
        progress.markSeen("a")
        expect(progress["a"].step == 0 && progress["a"].due == nil && !progress.isDue("a", now: start), "viewing does not start a unit and schedules nothing")
        progress.record("a", correct: true, now: start)
        expect(progress["a"].step == 1 && progress.isDue("a", now: start), "after the first exercise the second one is due at once")
        progress.record("a", correct: true, now: start)
        expect(progress["a"].step == 2 && !progress.isDue("a", now: start) && progress.isDue("a", now: start + day + 1), "after both exercises the unit comes back in 1 day")
        if let nextMorning = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start)) {
            expect(!progress.isDue("a", now: nextMorning - 1) && progress.isDue("a", now: nextMorning), "a repetition opens at the start of its day, not at the hour of the last answer")
        }
        var now = start
        var gaps: [Int] = []
        while progress["a"].step < Ladder.learned, let due = progress["a"].due {
            gaps.append(days(from: now, to: due))
            now = due
            progress.record("a", correct: true, now: now)
        }
        expect(gaps == Ladder.days, "right answers walk the ladder \(Ladder.days): got \(gaps)")
        expect(progress["a"].due == nil && progress.counts(["a"], now: now + 400 * day).learned == 1, "a unit that passed the last rung is learned and never due")
        progress.record("b", correct: true, now: start)
        progress.record("b", correct: true, now: start)
        progress.record("b", correct: true, now: start)
        progress.record("b", correct: false, now: start)
        expect(progress["b"].step == 2 && progress.isDue("b", now: start) && progress["b"].mistakes == 1, "a wrong answer moves the unit one step back and makes it due at once")
        progress.markKnown("c")
        expect(progress["c"].state == .learned && progress["c"].due == nil && !progress.isDue("c", now: start + 400 * day),
               "\"already know\" makes the unit learned for good: it never comes back")
        var unmarked = progress
        unmarked.reset(["c"])
        expect(unmarked["c"] == UnitProgress(), "taking \"already know\" back makes the unit new again")
        let counts = progress.counts(["a", "b", "c", "d"], now: start)
        expect(counts == NodeCounts(total: 4, fresh: 1, learning: 1, learned: 2, due: 1), "counts: \(counts)")

        // What the study button says
        var button = TrainerProgress()
        expect(StudyState(ids: ["x", "y"], progress: button, now: start) == .learn, "only new units: the button says learn")
        button.record("x", correct: true, now: start)
        button.record("x", correct: true, now: start)
        expect(StudyState(ids: ["x"], progress: button, now: start) == .pause(until: button["x"].due) && button["x"].due != nil,
               "nothing to do today: the button names the day of the next repetition")
        expect(StudyState(ids: ["x"], progress: button, now: start + 2 * day) == .repeatOnly, "only repetitions are due: the button says repeat")
        expect(StudyState(ids: ["x", "y"], progress: button, now: start + 2 * day) == .repeatAndLearn, "repetitions and new units: the button says both")
        button.markKnown("x")
        expect(StudyState(ids: ["x"], progress: button, now: start) == .allLearned, "everything learned: the button says so")
        expect(StudyState(ids: [], progress: button, now: start) == .pause(until: nil), "an empty set has nothing to offer and no date")
        var cleared = progress
        cleared.reset(["a", "b"])
        expect(cleared["a"] == UnitProgress() && cleared.saved(among: ["a", "b", "c"]) == 1 && cleared["c"] == progress["c"],
               "a reset makes the chosen units new again and leaves the others as they were")
        let reread = (try? JSONEncoder().encode(progress)).flatMap { try? JSONDecoder().decode(TrainerProgress.self, from: $0) }
        expect(reread == progress, "the progress is the same after saving and reading")
        let older = try? JSONDecoder().decode(TrainerProgress.self, from: Data(#"{"units":{"a":{"step":3}}}"#.utf8))
        expect(older?["a"].step == 3 && older?["a"].seen == false, "a saved file that lacks some fields still opens")

        // Plan and session
        var p2 = TrainerProgress()
        let ids = (1...20).map { "u\($0)" }
        p2.record("u3", correct: true, now: start)
        p2.record("u3", correct: true, now: start)
        let later = start + 2 * day
        let plan = TrainerPlan(ids: ids, progress: p2, now: later)
        expect(plan.review == ["u3"] && plan.fresh.count == TrainerPlan.newUnitsPerSession && plan.fresh.first == "u1", "a plan holds the due repetitions and \(TrainerPlan.newUnitsPerSession) new units in the order of the set")
        let sessions = (0..<20).map { _ in TrainerSession(plan: plan) }
        expect(sessions.allSatisfy { $0.queue.first == "u3" && $0.queue.dropFirst().sorted() == plan.fresh.sorted() }
               && sessions.contains { Array($0.queue.dropFirst()) != plan.fresh },
               "a session starts with the repetitions and mixes the order of its new units")
        var session = TrainerSession(plan: TrainerPlan(ids: ["x", "y"], progress: TrainerProgress(), now: start))
        var p3 = TrainerProgress()
        let first = session.current
        session.answer(correct: true, progress: &p3, now: start)
        expect(session.queue.count == 2 && session.queue.last == first, "a new unit that passed the first exercise comes again in the same session")
        while !session.isFinished { session.answer(correct: true, progress: &p3, now: start) }
        expect(session.answered == 4 && p3["x"].step == 2 && p3["y"].step == 2, "two new units take four right answers, and the session ends")
        var p4 = TrainerProgress()
        p4.record("y", correct: true, now: start)
        p4.record("y", correct: true, now: start)
        var solo = TrainerSession(plan: TrainerPlan(ids: ["y"], progress: p4, now: later))
        solo.answer(correct: false, progress: &p4, now: later)
        solo.answer(correct: false, progress: &p4, now: later)
        expect(solo.current == "y", "a unit answered wrongly comes back in the same session")
        solo.answer(correct: false, progress: &p4, now: later)
        expect(solo.isFinished && !p4.isDue("y", now: later) && p4.isDue("y", now: later + day), "after \(TrainerSession.returnsPerUnit) returns a unit waits until tomorrow")
        var p5 = TrainerProgress()
        var hard = TrainerSession(plan: TrainerPlan(ids: ["n"], progress: p5, now: start))
        for _ in 0...TrainerSession.returnsPerUnit { hard.answer(correct: false, progress: &p5, now: start) }
        expect(hard.isFinished && p5["n"].step == 0 && TrainerPlan(ids: ["n"], progress: p5, now: start + 60).isEmpty
               && TrainerPlan(ids: ["n"], progress: p5, now: start + day).fresh == ["n"],
               "a new unit answered wrongly \(TrainerSession.returnsPerUnit + 1) times is not offered again today and is new again tomorrow")
        var p6 = TrainerProgress()
        for _ in 0..<4 { p6.record("r", correct: true, now: start) }
        let week = start + 8 * day
        var back = TrainerSession(plan: TrainerPlan(ids: ["r"], progress: p6, now: week))
        let asked = back.exercise(for: "r", progress: p6)
        back.answer(correct: false, progress: &p6, now: week)
        let askedAgain = back.exercise(for: "r", progress: p6)
        back.answer(correct: true, progress: &p6, now: week)
        expect(asked == askedAgain && back.isFinished && p6["r"].step == 3 && !p6.isDue("r", now: week + 2 * day) && p6.isDue("r", now: week + 3 * day),
               "after a mistake the failed exercise is asked again, and a right answer keeps the step back: step \(p6["r"].step), the unit waits 3 days")
        var p7 = TrainerProgress()
        var firstDay = TrainerSession(plan: TrainerPlan(ids: ["f"], progress: p7, now: start))
        firstDay.answer(correct: false, progress: &p7, now: start)
        firstDay.answer(correct: true, progress: &p7, now: start)
        expect(p7["f"].step == 1 && firstDay.current == "f" && firstDay.exercise(for: "f", progress: p7) == .word,
               "a new unit answered wrongly, then rightly, goes on to the second exercise")

        // The preposition as a check of its own (17 December 2026)
        var p8 = TrainerProgress()
        let w = "w", wp = Check.preposition("w")
        p8.record(w, correct: true, now: start)
        expect(!p8.openChecks([w: [.preposition]], now: start) && p8.checks(of: w) == [w], "the preposition does not open while the first day's exercises are not done")
        p8.record(w, correct: true, now: start)
        p8.openChecks([w: [.preposition]], now: start)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: start))!
        expect(p8.checks(of: w) == [w, wp] && !p8.isDue(wp, now: start + 3600) && p8.isDue(wp, now: tomorrow)
               && TrainerPlan(ids: [w], progress: p8, now: start + 3600).isEmpty,
               "after the first day the preposition opens, due from the start of the next day and not in the same session")
        let nextDay = start + day + 1
        let both = TrainerPlan(ids: [w], progress: p8, now: nextDay)
        expect(both.review == [wp, w], "a word due with its meaning and its preposition gets the preposition first: \(both.review)")
        var withPreposition = TrainerSession(plan: both)
        expect(withPreposition.exercise(for: wp, progress: p8) == .preposition && Check.unit(wp) == w && Check.kind(wp) == .preposition && Check.kind(w) == nil, "a preposition check gets the preposition exercise of its word")
        withPreposition.answer(correct: true, progress: &p8, now: nextDay)
        expect(p8[wp].step == 2 && !p8.isDue(wp, now: nextDay) && p8.isDue(wp, now: nextDay + day), "a right preposition climbs its own ladder: next in 1 day")
        expect(p8.counts([w], now: nextDay) == NodeCounts(total: 1, fresh: 0, learning: 1, learned: 0, due: 1), "a word counts once, whichever of its checks is due")
        var p9 = p8
        for _ in 0..<10 { p9.record(w, correct: true, now: nextDay) }
        expect(p9[w].state == .learned && p9.unitState(w) == .learning, "a word is learned only when its preposition is learned too")
        p9.reset([w])
        expect(p9.checks(of: w) == [w] && p9[w] == UnitProgress() && p9[wp] == UnitProgress(), "a reset forgets the preposition too")
        p9.markKnown(w, also: [.preposition])
        expect(p9.unitState(w) == .learned && p9[wp].state == .learned && !p9.openChecks([w: [.preposition]], now: start), "\"I already know this\" covers the preposition")
        var p10 = TrainerProgress()
        p10.markKnown("k")
        for _ in 0..<7 { p10.record("e", correct: true, now: start) }
        p10.openChecks(["k": [.preposition], "e": [.preposition]], now: start)
        expect(p10.unitState("k") == .learned && p10.unitState("e") == .learning && p10.isDue(Check.preposition("e"), now: tomorrow),
               "a word learned before checks existed opens its preposition, one only switched to known does not")
        expect(p10.forgetChecks(except: [:]) && p10.checks(of: "e") == ["e"] && TrainerPlan(ids: ["e"], progress: p10, now: tomorrow).review.isEmpty,
               "a word whose preposition exercise is gone from the data loses its preposition check")

        // Typing the German word (18 December 2026)
        expect((0..<Ladder.learned).map { Ladder.exercise(atStep: $0, typed: true) } == [.meaning, .word, .meaning, .typed, .meaning, .typed, .meaning]
               && (0..<Ladder.learned).allSatisfy { Ladder.exercise(atStep: $0, typed: false) == Ladder.exercise(atStep: $0) && Ladder.exercise(atStep: $0) != .typed },
               "the second exercise is a choice on the first day and typed from the first repetition on, only for a unit that can be typed")
        var pt = TrainerProgress()
        var typing = TrainerSession(plan: TrainerPlan(ids: ["t", "c"], progress: pt, now: start))
        typing.typeable = ["t"]
        while !typing.isFinished {
            if let id = typing.current, pt[id].step == 1 {
                expect(typing.exercise(for: id, progress: pt) == .word, "on the first day the second exercise of \(id) is a choice")
            }
            typing.answer(correct: true, progress: &pt, now: start)
        }
        let repetition = start + 2 * day
        pt.record("t", correct: true, now: repetition)
        pt.record("c", correct: true, now: repetition)
        let third = start + 6 * day
        var typedSession = TrainerSession(plan: TrainerPlan(ids: ["t", "c"], progress: pt, now: third))
        typedSession.typeable = ["t"]
        expect(pt["t"].step == 3 && typedSession.exercise(for: "t", progress: pt) == .typed && typedSession.exercise(for: "c", progress: pt) == .word,
               "at the first repetition of the second exercise a unit that can be typed is typed, another keeps the choice")
        let typedBefore = (session: typedSession, progress: pt)
        while typedSession.current != "t" { typedSession.answer(correct: true, progress: &pt, now: third) }
        typedSession.answer(correct: false, progress: &pt, now: third)
        expect(typedSession.queue.contains("t") && typedSession.exercise(for: "t", progress: pt) == .typed && pt["t"].step == 2,
               "a wrong typed answer moves the unit back and brings it again typed")
        // "My answer is right too": the session and the progress go back to before the answer, which then counts as right
        var overruled = typedBefore
        while overruled.session.current != "t" { overruled.session.answer(correct: true, progress: &overruled.progress, now: third) }
        let atAnswer = overruled
        overruled.session.answer(correct: false, progress: &overruled.progress, now: third)
        overruled = atAnswer
        overruled.progress.recordDisagreement("t", typed: "der Eindruk", now: third)
        overruled.session.answer(correct: true, progress: &overruled.progress, now: third)
        var straight = atAnswer
        straight.session.answer(correct: true, progress: &straight.progress, now: third)
        expect(overruled.progress["t"] == straight.progress["t"] && overruled.session == straight.session
               && overruled.progress.disagreements == [TypedDisagreement(unit: "t", typed: "der Eindruk", date: third)],
               "an answer counted as right by the learner moves the unit as a right answer does, and the disagreement is kept")
        let rereadTyped = (try? JSONEncoder().encode(overruled.progress)).flatMap { try? JSONDecoder().decode(TrainerProgress.self, from: $0) }
        expect(rereadTyped == overruled.progress && older != nil && older?.disagreements == nil && TrainerProgress().disagreements == nil,
               "the disagreements are saved with the progress, and progress saved before them still opens")

        // The checker of a typed answer
        let eindruck = TypedReference(article: "der", word: "Eindruck")
        let freuen = TypedReference(sich: .required, word: "freuen", prep: "auf")
        let entfernen = TypedReference(sich: .optional, word: "entfernen")
        let warten = TypedReference(word: "warten", prep: "auf", near: ["Garten", "waten"])
        let schoen = TypedReference(word: "schön"), schon = TypedReference(word: "schon")
        let zaehlen = TypedReference(word: "zählen"), zahlen = TypedReference(word: "zahlen")
        let fussgaenger = TypedReference(article: "der", word: "Fußgänger")
        let gruessen = TypedReference(word: "grüßen")
        let topf = TypedReference(article: "der", word: "Topf", near: ["Kopf", "Tropf"])
        let bus = TypedReference(article: "der", word: "Bus")
        let feuer = TypedReference(article: "das", word: "Feuer")
        let blau = TypedReference(word: "blau")
        let weg = TypedReference(word: "nach dem Weg fragen", near: ["tragen"])
        let verspaetung = TypedReference(word: "Verspätung haben")
        let tisch = TypedReference(word: "den Tisch decken")
        let angst = TypedReference(article: "die", word: "Angst", prep: "vor")
        let schmal = TypedReference(word: "schmal")
        let cases: [(typed: String, reference: TypedReference, wrong: [TypedResult.Part], spelling: TypedResult.Spelling, capital: Bool, what: String)] = [
            ("der Eindruck", eindruck, [], .exact, false, "the reference itself"),
            ("  Der   EINDRUCK ", eindruck, [], .exact, false, "letter case and extra spaces do not count"),
            ("der Eindruck.", eindruck, [], .exact, false, "a full stop at the end does not count"),
            ("der eindruck", eindruck, [], .exact, true, "a noun with a small letter is right, with a remark"),
            ("die Eindruck", eindruck, [.article], .exact, false, "a wrong article is a wrong answer"),
            ("den Eindruck", eindruck, [.article], .exact, false, "an article in another case is a wrong article"),
            ("Eindruck", eindruck, [.article], .exact, false, "a missing article is a wrong answer"),
            ("der", eindruck, [.word], .different, false, "an article alone is not the word"),
            ("", eindruck, [.article, .word], .different, false, "an empty answer is wrong"),
            ("der Eindruk", eindruck, [], .typo, false, "one letter left out is a typo"),
            ("der Eindrucck", eindruck, [], .typo, false, "one letter added is a typo"),
            ("der Eimdruck", eindruck, [], .typo, false, "one letter replaced is a typo"),
            ("der Eindrcuk", eindruck, [], .typo, false, "two neighbours swapped is a typo"),
            ("der eindruk", eindruck, [], .typo, true, "a typo and a small letter: right, with both remarks"),
            ("der Endruk", eindruck, [.word], .different, false, "two wrong letters are a wrong word"),
            ("der Eindrück", eindruck, [.word], .umlaut, false, "an umlaut added is a mistake, not a typo"),
            ("Eindruck der", eindruck, [.article, .word], .different, false, "the article after the word is not taken for it"),
            ("der Eindruck auf", eindruck, [.preposition], .exact, false, "a preposition the word does not take is a wrong answer"),
            ("sich freuen auf", freuen, [], .exact, false, "a reflexive verb with sich and its preposition"),
            ("freuen auf", freuen, [.sich], .exact, false, "a missing sich is a wrong answer"),
            ("mich freuen auf", freuen, [.sich], .exact, false, "another pronoun in place of sich is a wrong answer"),
            ("sich freuen über", freuen, [.preposition], .exact, false, "a wrong preposition is a wrong answer"),
            ("sich freuen", freuen, [.preposition], .exact, false, "a missing preposition is a wrong answer"),
            ("sich freun auf", freuen, [], .typo, false, "a typo in the verb is still a typo with sich and the preposition"),
            ("freun", freuen, [.sich, .preposition], .typo, false, "every missing part is named"),
            ("entfernen", entfernen, [], .exact, false, "an optional sich may be left out"),
            ("sich entfernen", entfernen, [], .exact, false, "an optional sich may be typed"),
            ("warten auf", warten, [], .exact, false, "a verb with its preposition"),
            ("sich warten auf", warten, [.sich], .exact, false, "sich where the verb has none is a wrong answer"),
            ("warten für", warten, [.preposition], .exact, false, "the wrong preposition"),
            ("warten auff", warten, [.preposition], .exact, false, "a preposition is short: a typo in it is a wrong preposition"),
            ("waten auf", warten, [.word], .otherWord, false, "one letter off that makes another frequent word is a wrong word"),
            ("Garten auf", warten, [.word], .otherWord, false, "the other word is found whatever its letter case"),
            ("warrten auf", warten, [], .typo, false, "one letter off that makes no word is a typo"),
            ("schon", schoen, [.word], .umlaut, false, "a missing umlaut is a mistake: schon for schön"),
            ("schoen", schoen, [], .exact, false, "oe stands for ö"),
            ("Schön", schoen, [], .exact, false, "a capital letter where the reference has none goes without a remark"),
            ("schön", schon, [.word], .umlaut, false, "an umlaut added is a mistake: schön for schon"),
            ("schoen", schon, [.word], .umlaut, false, "an umlaut spelled oe and added is a mistake too"),
            ("zahlen", zaehlen, [.word], .umlaut, false, "zahlen for zählen"),
            ("zaehlen", zaehlen, [], .exact, false, "ae stands for ä"),
            ("zaehlen", zahlen, [.word], .umlaut, false, "zaehlen for zahlen"),
            ("zählen", zahlen, [.word], .umlaut, false, "zählen for zahlen"),
            ("der Fussgaenger", fussgaenger, [], .exact, false, "ss stands for ß and ae for ä in one word"),
            ("der Fusgänger", fussgaenger, [.word], .umlaut, false, "s for ß is a mistake"),
            ("der Fussganger", fussgaenger, [.word], .umlaut, false, "a missing umlaut beside a spelled-out ß"),
            ("der Fussgangr", fussgaenger, [.word], .umlaut, false, "an umlaut and a typo: the umlaut is named"),
            ("der Fußgängr", fussgaenger, [], .typo, false, "a typo beside a right umlaut and ß"),
            ("grüssen", gruessen, [], .exact, false, "ss for ß"),
            ("gruessen", gruessen, [], .exact, false, "ue and ss in one word"),
            ("grüsen", gruessen, [.word], .umlaut, false, "a single s for ß is a mistake"),
            ("grußen", gruessen, [.word], .umlaut, false, "u for ü is a mistake"),
            ("der Kopf", topf, [.word], .otherWord, false, "Kopf for Topf is another word, not a typo"),
            ("der Tpof", topf, [], .typo, false, "a swap in a four-letter word is a typo"),
            ("der Bud", bus, [.word], .short, false, "a word under four letters takes no typo"),
            ("der Buss", bus, [.word], .short, false, "not even a letter added"),
            ("der bus", bus, [], .exact, true, "a short word in small letters is right, with the remark"),
            ("das Feuer", feuer, [], .exact, false, "ue that is no umlaut"),
            ("das Feür", feuer, [.word], .umlaut, false, "ü for the letters ue is a mistake"),
            ("das Feur", feuer, [], .typo, false, "a letter left out of ue is a typo"),
            ("blaue", blau, [], .typo, false, "e after au is a letter, not an umlaut"),
            ("nach dem Weg fragen", weg, [], .exact, false, "a phrase"),
            ("nach dem weg fargen", weg, [], .typo, true, "a phrase takes one typo in a long word"),
            ("nach den Weg fragen", weg, [.word], .short, false, "but not in a short word such as an article"),
            ("nach dem Weg tragen", weg, [.word], .otherWord, false, "nor one that makes another word"),
            ("nach dem Weg frgen fargen", weg, [.word], .different, false, "a word too many"),
            ("nachdem Weg fragen", weg, [.word], .different, false, "a word too few"),
            ("nach dm Weg fargen", weg, [.word], .different, false, "two typos in a phrase"),
            ("verspätung haben", verspaetung, [], .exact, true, "a noun in a phrase with a small letter: a remark"),
            ("den Tisch decken", tisch, [], .exact, false, "a phrase that starts with an article"),
            ("die Angst vor", angst, [], .exact, false, "a noun with its article and preposition"),
            ("die Angst", angst, [.preposition], .exact, false, "a noun without its preposition"),
            ("Angst vor", angst, [.article], .exact, false, "a noun without its article"),
            ("das Angst von", angst, [.article, .preposition], .exact, false, "the wrong article and the wrong preposition"),
            ("die schmal", schmal, [.article], .exact, false, "an article where the reference has none"),
        ]
        var failedCases: [String] = []
        for c in cases {
            let result = TypedResult(checking: c.typed, against: c.reference)
            if result.wrong != c.wrong || result.spelling != c.spelling || result.capital != c.capital || result.isRight != c.wrong.isEmpty {
                failedCases.append("\"\(c.typed)\" for \"\(c.reference.text)\" (\(c.what)): wrong \(result.wrong.map(\.rawValue)), \(result.spelling), capital \(result.capital)")
            }
        }
        expect(failedCases.isEmpty, "the checker of typed answers passes \(cases.count) cases" + (failedCases.isEmpty ? "" : ": " + failedCases.joined(separator: " | ")))
        let parts = TypedResult(checking: "Das  Angst von", against: angst)
        expect(parts.pieces == [.init(text: "Das", part: .article, right: false), .init(text: "Angst", part: .word, right: true),
                                .init(text: "von", part: .preposition, right: false)],
               "the answer is cut into its parts as typed, the wrong ones marked")
        expect(eindruck.text == "der Eindruck" && freuen.text == "sich freuen auf" && entfernen.text == "(sich) entfernen" && weg.text == "nach dem Weg fragen",
               "the reference is shown as the dictionary form")

        // The data file
        guard let data = try? TrainerData(contentsOf: dataURL) else {
            expect(false, "the data file can be read: \(dataURL.path)")
            return results
        }
        let all = data.nodes.flatMap { data.unitIDs(under: $0) }
        expect(!data.nodes.isEmpty && !all.isEmpty, "the data file has \(data.nodes.count) sets and \(Set(all).count) units")
        var listed = 0, missing = 0
        var nodeIDs: [String] = []
        func walk(_ node: TrainerNode) {
            nodeIDs.append(node.id)
            listed += node.units.count
            missing += node.units.filter { data.units[$0] == nil }.count
            node.children.forEach(walk)
        }
        data.nodes.forEach(walk)
        expect(missing == 0, "every unit a block lists exists (\(listed) listed, \(missing) missing)")
        expect(Set(all).count == data.units.count && Set(nodeIDs).count == nodeIDs.count, "every unit stands in a block, and no two sets, groups or blocks share an identifier")
        var generator = SystemRandomNumberGenerator()
        var bad: [String] = []
        for unit in data.units.values {
            if !MarkedText(unit.sDe).hasWord || !MarkedText(unit.sRu).hasWord || !MarkedText(unit.sEn).hasWord { bad.append("\(unit.de): a sentence without a marked word") }
            for option in [unit.answer] + unit.wrong.map(\.text) where option.hasSuffix("/") || option.contains("  ") || option.trimmingCharacters(in: .whitespaces) != option {
                bad.append("\(unit.de): the option \"\(option)\" has a leftover of the set's line")
            }
            for lang in ExplainLang.allCases {
                for kind in [ExerciseKind.meaning, .word] + (unit.gap == nil ? [] : [.preposition]) {
                    let e = Exercise(unit: unit, kind: kind, lang: lang, data: data, using: &generator)
                    let right = kind == .meaning ? unit.meaning(lang) : (kind == .word ? unit.answer : unit.gap?.right ?? "")
                    if e.options.count != 4 || Set(e.options).count != 4 || e.options[e.correct] != right {
                        bad.append("\(unit.de): \(kind.rawValue) exercise in \(lang.rawValue) has options \(e.options)")
                    }
                }
            }
        }
        expect(Spoken.text("Natürlich hat jeder die Pflicht […]") == "Natürlich hat jeder die Pflicht"
               && Spoken.text("jdm die Daumen drücken") == "jemandem die Daumen drücken"
               && Spoken.text("Ich bin (mir) sicher, dass es regnet.") == "Ich bin mir sicher, dass es regnet."
               && Spoken.text("auf/nach etwas schauen") == "auf, nach etwas schauen"
               && Spoken.text("die Arbeit") == "die Arbeit",
               "the notation of the dictionary is taken out or spelled out before reading")
        let notation = CharacterSet(charactersIn: "/+()[]{}…–·=").union(.decimalDigits)
        let unspeakable = data.units.values.filter { unit in
            unit.spoken.isEmpty || unit.spoken.unicodeScalars.contains { notation.contains($0) }
                || ["Pl.", "Akk.", "Dat.", "Gen.", "Nom."].contains { unit.spoken.contains($0) }
        }
        expect(unspeakable.isEmpty, "the form read aloud of every unit has no notation of the set left"
               + (unspeakable.isEmpty ? "" : ": " + unspeakable.prefix(8).map { "\($0.de) → \($0.spoken)" }.joined(separator: " | ")))
        let gapped = data.units.values.filter { $0.gap != nil }
        let badGaps = gapped.filter { unit in
            guard let gap = unit.gap, let prep = unit.prep else { return true }
            let sentence = unit.gapped
            return !prep.hasPrefix(gap.right) || gap.wrong.contains(gap.right) || gap.wrong.count < 3
                || sentence.components(separatedBy: TrainerUnit.blank).count != 2 || sentence == unit.sDe
                || !MarkedText(sentence).hasWord
        }
        expect(badGaps.isEmpty, "every preposition exercise (\(gapped.count)) leaves out its word's first preposition and has at least 3 other ones"
               + (badGaps.isEmpty ? "" : ": " + badGaps.prefix(5).map { "\($0.de): \($0.gapped)" }.joined(separator: " | ")))
        expect(TrainerUnit.gapped("Der Unfall [führte] {zu einem} Stau.") == "Der Unfall [führte] ___ einem Stau."
               && TrainerUnit.gapped("Alle [Überredung] {zum} Bleiben half nichts.") == "Alle [Überredung] ___ Bleiben half nichts.",
               "the preposition is left out and its article stays; a contracted form goes as a whole")
        // "das Gespräch über" is an answer option; the card and the voice say "das Gespräch"
        let prepositionShown = data.units.values.filter { unit in
            guard let prep = unit.prep else { return false }
            let last = prep.components(separatedBy: " … ").last ?? prep
            return unit.spoken.hasSuffix(" " + last) || !unit.answer.contains(prep)
        }
        expect(prepositionShown.isEmpty, "a word of the prepositions set names its preposition in its answer option, not in its heading or when read aloud"
               + (prepositionShown.isEmpty ? "" : ": " + prepositionShown.prefix(5).map { "\($0.answer) → \($0.spoken)" }.joined(separator: " | ")))
        let sample = data.units.values.first { $0.de == "der Täter, – / die Täterin, -nen" }
        expect(sample == nil || sample?.spoken == "der Täter, die Täterin", "a pair of nouns is read without its plural notes: \(sample?.spoken ?? "no such unit")")
        expect(bad.isEmpty, "both exercises of every unit have 4 different, cleanly written options with the right one among them" + (bad.isEmpty ? "" : ": " + bad.prefix(5).joined(separator: "; ")))
        // The typed exercise: the reference is short and clean, the card names it, and the checker takes it
        let typeable = data.units.values.filter { $0.typed != nil }
        let awkward = CharacterSet(charactersIn: "/…()[]{}+=.,;").union(.decimalDigits)
        let badTyped = typeable.filter { unit in
            guard let typed = unit.typed else { return true }
            let card = TypedResult(checking: unit.spoken + (typed.prep.map { " " + $0 } ?? ""), against: typed)
            return typed.word.isEmpty || typed.word.unicodeScalars.contains { awkward.contains($0) }
                || typed.text.split(separator: " ").count > 4
                || typed.article.map { unit.kind != "noun" || !["der", "die", "das"].contains($0) } ?? false
                || typed.prep != unit.prep
                || (typed.near ?? []).contains { $0.lowercased() == typed.word.lowercased() }
                || !card.isRight || card.spelling != .exact
        }
        expect(badTyped.isEmpty, "every unit that is typed (\(typeable.count); \(data.units.count - typeable.count) keep the choice) has a short, clean reference of its dictionary form: the article for a noun, the preposition of its sentence, the word as its card reads it"
               + (badTyped.isEmpty ? "" : ": " + badTyped.prefix(5).map { "\($0.de) → \($0.typed?.text ?? "none")" }.joined(separator: " | ")))
        expect(typeable.allSatisfy { unit in
                   let e = Exercise(unit: unit, kind: .typed, lang: .ru, data: data, using: &generator)
                   return e.options == [unit.typed?.text ?? ""] && e.correct == 0 && e.prompt == MarkedText(unit.sRu)
               }, "the typed exercise shows the sentence in the learner's language and has the reference as its one answer")

        // The model's numbered translations, read back by number
        expect(NumberedLines.parse("1. Его характер приятен.\n2. Я здесь сдержан.", count: 2) == [1: "Его характер приятен.", 2: "Я здесь сдержан."],
               "numbered translations are read back by their numbers")
        expect(NumberedLines.parse("2) второй\n1) первый\n3) лишний", count: 2) == [1: "первый", 2: "второй"],
               "the order of the answer does not matter, and a number that was not asked is dropped")
        expect(NumberedLines.parse("1. первая строка\nеё продолжение\n2. вто", count: 2) == [1: "первая строка её продолжение", 2: "вто"],
               "a line without a number continues the one before it; a half-written last line is kept as it stands")
        expect(NumberedLines.parse("Просто перевод.", count: 1) == [1: "Просто перевод."] && NumberedLines.parse("Просто перевод.", count: 2).isEmpty,
               "an answer without numbers is taken only when one line was asked")
        expect(NumberedLines.parse("1. первый\n1. снова первый\n2.", count: 2) == [1: "первый"],
               "a repeated number keeps its first text, and an empty line is no translation")
        return results
    }
}
