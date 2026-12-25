import DictCore
import Foundation

/// Checks of the trainer's rules and of the files of its sets, run on the Mac by
/// `dicteval --check-trainer <file or folder of sets>...`.
enum TrainerSelfCheck {
    static func run(setURLs: [URL]) -> [(ok: Bool, what: String)] {
        var results: [(ok: Bool, what: String)] = []
        func expect(_ ok: Bool, _ what: String) { results.append((ok, what)) }
        TrainerSetsCheck.run(expect: expect)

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
        expect((0..<Ladder.learned).map { Ladder.exercise(atStep: $0) } == [.meaning, .word, .meaning, .word, .listen, .word, .listen],
               "only the 7-day and 30-day meaning reviews are by ear")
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
        expect(progress["a"].reviews == Ladder.days.count && progress.recalledOnTimePercent == 100,
               "each scheduled rung counts once, including the final listening review")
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
        expect(older?["a"].confusions == [:], "earlier progress starts with no words confused")
        expect(older?["a"].reviews == 0 && older?["a"].recalledOnTime == 0 && older?.recalledOnTimePercent == nil,
               "earlier progress keeps its rung without inventing a recall rate")

        var mixed = TrainerProgress()
        var mix = TrainerSession(plan: TrainerPlan(review: [], fresh: ["a"]))
        mix.answer(correct: false, progress: &mixed, now: start, confusedWith: "b")
        mix.answer(correct: false, progress: &mixed, now: start, confusedWith: "b")
        mix.answer(correct: true, progress: &mixed, now: start)
        let savedMix = (try? JSONEncoder().encode(mixed)).flatMap { try? JSONDecoder().decode(TrainerProgress.self, from: $0) }
        expect(mixed["a"].confusions == ["b": 2] && mixed.units["b"] == nil && savedMix == mixed,
               "the studied word remembers how often the other word was chosen, even after saving")
        mixed.reset(["a"])
        expect(mixed["a"].confusions.isEmpty, "resetting the studied word forgets its confusions")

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
        expect(session.summary.checks == 2 && session.summary.rightFirstTime == 2 && session.summary.missed.isEmpty
               && p3.recalledOnTimePercent == nil, "the summary counts a new meaning once and neither first-day exercise is a review")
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
        var heard = p6, byEar = back
        byEar.answer(correct: true, progress: &heard, now: week)
        expect(asked == .listen && heard.checks(of: "r") == ["r"] && heard["r"].step == 5
               && days(from: week, to: heard["r"].due ?? week) == 14, "a right answer by ear advances the meaning to the 14-day review")
        back.answer(correct: false, progress: &p6, now: week, confusedWith: "s")
        expect(p6["r"].confusions == ["s": 1] && p6["r"].step == 3 && p6["r"].reviews == 1,
               "a wrong meaning by ear records the confusion and moves the same check back one rung")
        let interrupted = (try? JSONEncoder().encode(p6)).flatMap { try? JSONDecoder().decode(TrainerProgress.self, from: $0) }
        if var resumed = interrupted {
            var again = TrainerSession(plan: TrainerPlan(ids: ["r"], progress: resumed, now: week))
            again.answer(correct: true, progress: &resumed, now: week)
            expect(resumed["r"].reviews == 1 && resumed.recalledOnTimePercent == 0,
                   "an immediate retry after reopening the app cannot erase a missed review or add a new one")
        } else { expect(false, "progress with a pending retry loads") }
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
        firstDay.answer(correct: true, progress: &p7, now: start)
        expect(firstDay.summary.rightFirstTime == 0 && firstDay.summary.missed == ["f"] && p7.recalledOnTimePercent == nil,
               "a retry and a right second exercise leave the first mistake in the summary")
        var newWord = TrainerSession(plan: TrainerPlan(review: [], fresh: ["g"]))
        for correct in [true, false, true] { newWord.answer(correct: correct, progress: &p7, now: start) }
        expect(newWord.summary.checks == 1 && newWord.summary.rightFirstTime == 0 && newWord.summary.missed == ["g"]
               && p7.recalledOnTimePercent == nil, "missing only the second exercise also counts as one missed check")

        // A backlog across sets
        let overdue = (0..<43).map { "r\($0)" }
        var backlog = TrainerProgress()
        for (i, id) in overdue.enumerated() { backlog.record(id, correct: true, now: start + Double(i)) }
        let newestFirst = Array(overdue.reversed())
        let limited = TrainerPlan(ids: newestFirst, progress: backlog, now: later, newLimit: 0)
        expect(limited.review == Array(overdue.prefix(40)) && limited.dueWords == 43,
               "Repeat today takes the oldest 40 checks and shows the full count of due words")
        let block = TrainerPlan(ids: newestFirst + ["new"], progress: backlog, now: later)
        expect(block.review == limited.review && block.fresh.isEmpty, "a block has the same review limit")
        var batch = TrainerSession(plan: limited)
        while !batch.isFinished { batch.answer(correct: true, progress: &backlog, now: later) }
        expect(backlog.dueCount(now: later) == 3 && TrainerPlan(ids: newestFirst, progress: backlog, now: later).review == Array(overdue.suffix(3)),
               "the rest stay due in order for the next session")

        var busy = TrainerProgress()
        for id in overdue.prefix(29) {
            busy.record(id, correct: true, now: start)
            busy.record(id, correct: true, now: start)
        }
        let local = ["r0", "new"]
        expect(TrainerPlan(ids: local, progress: busy, now: later).fresh == ["new"], "with 29 checks due a block still adds new words")
        busy.openChecks(["r1": [.preposition]], now: start)
        let paused = TrainerPlan(ids: local, progress: busy, now: later)
        expect(busy.dueCount(now: later) == 30 && paused.review == ["r0"] && paused.newWordsPaused && paused.fresh.isEmpty
               && StudyState(ids: local, progress: busy, now: later, plan: paused) == .repeatOnly,
               "at 30 due checks, including a preposition outside the block, a mixed session offers only reviews")
        let deliberate = TrainerPlan(ids: ["new"], progress: busy, now: later)
        expect(deliberate.fresh == ["new"] && !deliberate.newWordsPaused, "a block with nothing due still offers new words")
        expect(!TrainerPlan(ids: ["r0"], progress: busy, now: later).newWordsPaused, "no warning when there were no new words to offer")
        for id in overdue[29..<40] { busy.record(id, correct: true, now: later) }
        let edge = TrainerPlan(ids: Array(overdue.prefix(40)), progress: busy, now: later)
        expect(edge.review.count == 40 && edge.dueWords == 40 && edge.review.prefix(3) == ["r0", Check.preposition("r1"), "r2"]
               && edge.review.firstIndex(of: "r1") == 2 + TrainerPlan.wordGap && edge.review.last == "r38",
               "a preposition takes its own review slot before the meaning, \(TrainerPlan.wordGap) other checks between them")
        var tie = TrainerProgress()
        for id in overdue.prefix(39) { tie.record(id, correct: true, now: start) }
        tie.record("last", correct: true, now: start)
        tie.record("last", correct: true, now: start)
        tie.openChecks(["last": [.preposition]], now: start)
        let atLimit = Array(overdue.prefix(39)) + ["last"]
        expect(TrainerPlan(ids: atLimit, progress: tie, now: later).review.last == Check.preposition("last"),
               "with one slot left and the same due date, the preposition comes first")
        tie.postpone(Check.preposition("last"), now: start + day)
        expect(TrainerPlan(ids: atLimit, progress: tie, now: later).review.last == "last",
               "a newer preposition cannot displace an older check at the limit")

        // A retry after a mistake keeps its distance from the word's other checks (18 December 2026)
        var scratch = TrainerProgress()
        var shifted = TrainerSession(plan: TrainerPlan(review: [Check.preposition("x"), "b", "c", "d", "e", "f", "x", "g", "h", "i", "j", "k"], fresh: []))
        shifted.answer(correct: false, progress: &scratch, now: later)
        expect(shifted.queue == ["b", "c", "d", "e", "f", "x", "g", "h", "i", "j", "k", Check.preposition("x")],
               "a wrong check comes back no nearer than \(TrainerPlan.wordGap) checks to another check of its word: \(shifted.queue)")
        var plain = TrainerSession(plan: TrainerPlan(review: ["a", "b", "c", "d", "e"], fresh: []))
        plain.answer(correct: false, progress: &scratch, now: later)
        expect(plain.queue == ["b", "c", "d", "a", "e"], "a word with no other check comes back after \(TrainerSession.returnDistance) others")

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
        let spread = TrainerPlan.spread([wp, w, "b", "c", "d", "e", "f", "g"], gap: 5)
        expect(spread == [wp, "b", "c", "d", "e", "f", w, "g"], "checks of one word stand five checks apart: \(spread)")
        let short = TrainerPlan.spread(["x1", "x2", wp, w, "y"], gap: 5)
        expect(short == ["x1", "x2", wp, "y", w], "in a short session the checks of one word stand as far apart as it allows: \(short)")
        let crowded = TrainerPlan.spread([Check.id("a", .preposition), Check.id("a", .question), "a", Check.preposition("b"), "b"], gap: 5)
        expect(crowded == [Check.id("a", .preposition), Check.preposition("b"), Check.id("a", .question), "b", "a"],
               "with two words only, they take turns and each keeps its meaning last: \(crowded)")

        // The session summary and the recall rate over several sessions
        var history = p8
        var quiz = TrainerSession(plan: both)
        for correct in [false, true, true] { quiz.answer(correct: correct, progress: &history, now: nextDay) }
        expect(quiz.isFinished && quiz.summary.checks == 2 && quiz.summary.rightFirstTime == 1
               && quiz.summary.missed == [w] && quiz.summary.more == 0,
               "the summary counts the preposition and meaning separately, skips retries and names the missed word")
        expect(history[wp].reviews == 1 && history[w].reviews == 1 && history.recalledOnTimePercent == 50,
               "only first attempts count for recall, including an extra check on its first scheduled day")
        let late = nextDay + 2 * day
        var catchUp = TrainerSession(plan: TrainerPlan(ids: [w], progress: history, now: late))
        catchUp.answer(correct: true, progress: &history, now: late)
        let savedHistory = (try? JSONEncoder().encode(history)).flatMap { try? JSONDecoder().decode(TrainerProgress.self, from: $0) }
        expect(catchUp.summary.rightFirstTime == 1 && savedHistory == history && savedHistory?.recalledOnTimePercent == 33,
               "a late right answer counts for the session but was not recalled on time, giving one of three across sessions")
        history.reset([w])
        expect(history.recalledOnTimePercent == nil, "a reset clears review counts with their word")
        var misses = TrainerSession(plan: TrainerPlan(review: [wp, w, "b", "c", "d", "e"], fresh: []))
        history = p8
        while !misses.isFinished { misses.answer(correct: false, progress: &history, now: nextDay) }
        expect(misses.summary.checks == 6 && misses.summary.rightFirstTime == 0
               && misses.summary.missed == [w, "b", "c", "d"] && misses.summary.more == 1,
               "the summary lists the first four missed words once each and counts the rest")
        var postponed = TrainerSession(plan: TrainerPlan(ids: [w], progress: history, now: nextDay + day))
        while !postponed.isFinished { postponed.answer(correct: true, progress: &history, now: nextDay + day) }
        expect([wp, w].allSatisfy { history[$0].reviews == 2 && history[$0].recalledOnTime == 1 },
               "both postponed checks get a new scheduled attempt tomorrow, even after falling to rung 1")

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
        expect(p10.pauseChecks(except: [:], shown: { _ in true }) && p10.checks(of: "e") == ["e"] && TrainerPlan(ids: ["e"], progress: p10, now: tomorrow).review.isEmpty
               && p10.dueCount(now: tomorrow) == 0 && p10[Check.preposition("e")].step == 1,
               "a word whose preposition exercise is gone from the data pauses its preposition check and keeps its ladder")
        expect(p10.pauseChecks(except: ["e": [.preposition]], shown: { _ in true }) && p10.checks(of: "e") == ["e", Check.preposition("e")]
               && p10.isDue(Check.preposition("e"), now: tomorrow) && TrainerPlan(ids: ["e"], progress: p10, now: tomorrow).review == [Check.preposition("e")],
               "the preposition check goes on where it stood when its exercise comes back")
        var p11 = p10
        p11.pauseChecks(except: [:], shown: { _ in true })
        p11.markKnown("e")
        p11.pauseChecks(except: ["e": [.preposition]], shown: { _ in true })
        expect(p11.unitState("e") == .learned && p11[Check.preposition("e")].state == .learned && !p11.isDue(Check.preposition("e"), now: tomorrow),
               "\"I already know this\" covers a paused check too: it does not come back unfinished with its exercise")

        // A question can be due alongside the preposition it gives away.
        let questionID = Check.id(w, .question)
        let questionKinds: [String: [CheckKind]] = [w: [.preposition, .question]]
        var questions = TrainerProgress()
        questions.record(w, correct: true, now: start)
        expect(!questions.openChecks(questionKinds, now: start), "the question waits for both first-day exercises")
        questions.record(w, correct: true, now: start)
        questions.openChecks(questionKinds, now: start)
        expect(questionID == "w#question" && Check.kind(questionID) == .question && Check.unit(questionID) == w
               && questions[questionID].step == 1 && questions[questionID].due == tomorrow && !questions.isDue(questionID, now: tomorrow - 1),
               "the question opens on its own first rung at the start of the next day")
        var asking = TrainerSession(plan: TrainerPlan(ids: [w], progress: questions, now: tomorrow))
        expect(asking.queue == [wp, questionID, w] && asking.exercise(for: questionID, progress: questions) == .question,
               "on the same due date the preposition comes before the question and both before the meaning")
        asking.answer(correct: true, progress: &questions, now: tomorrow)
        asking.answer(correct: false, progress: &questions, now: tomorrow)
        expect(asking.queue == [w, questionID] && questions[questionID].mistakes == 1 && questions[wp].mistakes == 0
               && questions[w].mistakes == 0, "a wrong question word brings back the question alone")
        asking.answer(correct: true, progress: &questions, now: tomorrow)
        asking.answer(correct: true, progress: &questions, now: tomorrow)
        expect(asking.isFinished && questions[questionID].step == 2 && questions[questionID].due == questions[wp].due
               && questions[w].step == 3, "the question climbs independently at the same intervals as the preposition")
        // The meaning and the preposition learned by answers: "I already know this" would cover the question too.
        for check in [w, wp] { for _ in 0..<Ladder.learned { questions.record(check, correct: true, now: tomorrow) } }
        expect(questions.unitState(w) == .learning && questions.pauseChecks(except: [w: [.preposition]], shown: { _ in true })
               && questions.unitState(w) == .learned, "a word needs its question until the exercise is removed")
        questions.markKnown(w, also: [.question])
        expect(questions[questionID].state == .learned, "marking a word known includes its question")
        questions.reset([w])
        expect(questions.units[questionID] == nil, "resetting the word clears its question")
        // Two exercises on the same preposition ladder.
        var paired = TrainerProgress()
        paired.record(w, correct: true, now: start)
        paired.record(w, correct: true, now: start)
        paired.openChecks([w: [.preposition]], now: start)
        let beforeCase = paired[w]
        var turns: [ExerciseKind] = []
        var retries: [ExerciseKind] = []
        var withoutCase: [ExerciseKind] = []
        for _ in 1..<Ladder.learned {
            var turn = TrainerSession(plan: TrainerPlan(review: [wp], fresh: []))
            let now = paired[wp].due ?? tomorrow
            turns.append(turn.exercise(for: wp, progress: paired, hasCaseGap: true))
            withoutCase.append(turn.exercise(for: wp, progress: paired))
            var missed = paired, again = turn
            again.answer(correct: false, progress: &missed, now: now)
            if again.current == wp { retries.append(again.exercise(for: wp, progress: missed, hasCaseGap: true)) }
            turn.answer(correct: true, progress: &paired, now: now)
        }
        expect(turns == [.preposition, .prepositionCase, .preposition, .prepositionCase, .preposition, .prepositionCase]
               && paired[wp].state == .learned && paired[w] == beforeCase && paired.checks(of: w) == [w, wp],
               "odd rungs ask for the preposition and even rungs for the case on one #prep ladder")
        expect(retries == turns, "a retry keeps the missed preposition or case even when the rung changes")
        expect(withoutCase.allSatisfy { $0 == .preposition }, "without a case gap every rung asks for the preposition")

        // The verb of a set phrase
        let phrase = "phrase", verb = Check.id(phrase, .verb)
        var verbProgress = TrainerProgress()
        verbProgress.record(phrase, correct: true, now: start)
        expect(!verbProgress.openChecks([phrase: [.verb]], now: start), "the verb waits for both first-day exercises")
        verbProgress.record(phrase, correct: true, now: start)
        verbProgress.openChecks([phrase: [.verb]], now: start)
        expect(verb == "phrase#verb" && Check.unit(verb) == phrase && Check.kind(verb) == .verb
               && !verbProgress.isDue(verb, now: tomorrow - 1) && verbProgress.isDue(verb, now: tomorrow),
               "the phrase's #verb check opens at the start of the next day")
        var verbSession = TrainerSession(plan: TrainerPlan(ids: [phrase], progress: verbProgress, now: tomorrow))
        expect(verbSession.queue == [verb, phrase] && verbSession.exercise(for: verb, progress: verbProgress) == .verbGap,
               "the verb gap comes before the meaning of the phrase")
        verbSession.answer(correct: false, progress: &verbProgress, now: tomorrow)
        expect(verbSession.queue == [phrase, verb] && verbProgress[verb].mistakes == 1 && verbProgress[phrase].mistakes == 0,
               "a wrong verb brings back the verb alone")
        verbSession.answer(correct: true, progress: &verbProgress, now: tomorrow)
        verbSession.answer(correct: true, progress: &verbProgress, now: tomorrow)
        expect(verbSession.isFinished && verbProgress[verb].step == 2 && verbProgress[phrase].step == 3
               && TrainerPlan(ids: [phrase], progress: verbProgress, now: tomorrow + day).review == [verb],
               "the verb climbs its own ladder and can be due on its own")
        for _ in 0..<Ladder.learned { verbProgress.record(phrase, correct: true, now: tomorrow) }
        expect(verbProgress.unitState(phrase) == .learning && verbProgress.pauseChecks(except: [:], shown: { _ in true })
               && verbProgress.unitState(phrase) == .learned, "a phrase needs its verb until the data removes the exercise")
        verbProgress.markKnown(phrase, also: [.verb])
        expect(verbProgress[verb].state == .learned && verbProgress.unitState(phrase) == .learned,
               "marking a phrase as known includes the verb")
        verbProgress.reset([phrase])
        expect(verbProgress.checks(of: phrase) == [phrase] && verbProgress[phrase] == UnitProgress(),
               "a reset clears both the phrase and its verb")
        // Verb forms
        let strongVerb = "v", form = Check.id(strongVerb, .form)
        var forms = TrainerProgress()
        forms.record(strongVerb, correct: true, now: start)
        expect(!forms.openChecks([strongVerb: [.form]], now: start), "the first meaning exercise alone does not open the forms")
        forms.record(strongVerb, correct: true, now: start)
        forms.openChecks([strongVerb: [.form]], now: start)
        expect(form == "v#form" && Check.kind(form) == .form && Check.unit(form) == strongVerb
               && forms[form].step == 1 && forms[form].due == tomorrow && !forms.isDue(form, now: tomorrow - 1),
               "both first-day exercises open one form check, due at the start of the next day")
        var withForms = TrainerSession(plan: TrainerPlan(ids: [strongVerb], progress: forms, now: tomorrow))
        expect(withForms.queue == [form, strongVerb] && withForms.exercise(for: form, progress: forms) == .form,
               "a session asks the verb's form before its meaning")
        let meaning = forms[strongVerb]
        withForms.answer(correct: true, progress: &forms, now: tomorrow)
        expect(forms[strongVerb] == meaning && forms[form].step == 2 && forms[form].due == tomorrow + day,
               "the form climbs its own ladder and leaves the meaning alone")
        var retry = TrainerSession(plan: TrainerPlan(review: [form], fresh: []))
        var missed = forms
        retry.answer(correct: false, progress: &missed, now: tomorrow + day)
        expect(retry.current == form && missed[form].step == 1 && retry.exerciseStep(for: form, progress: missed) == 2,
               "a missed Perfekt comes back as Perfekt even after stepping down to the first tense")
        var meaningFirst = forms
        for _ in 2..<Ladder.learned {
            meaningFirst.record(strongVerb, correct: true, now: tomorrow)
            forms.record(form, correct: true, now: tomorrow)
        }
        expect(meaningFirst[strongVerb].state == .learned && meaningFirst.unitState(strongVerb) == .learning
               && forms[form].state == .learned && forms.unitState(strongVerb) == .learning,
               "neither the forms nor the meaning alone make a verb learned")
        for _ in 2..<Ladder.learned { forms.record(strongVerb, correct: true, now: tomorrow) }
        expect(forms.unitState(strongVerb) == .learned, "a verb is learned once its meaning and its forms are learned")
        // A short phrase on its own ladder, even when the word also has a preposition.
        let phraseID = Check.id(w, .phrase)
        let kinds: [String: [CheckKind]] = [w: [.preposition, .phrase]]
        var phrases = TrainerProgress()
        phrases.record(w, correct: true, now: start)
        expect(!phrases.openChecks(kinds, now: start) && phrases.units[phraseID] == nil,
               "the phrase waits until both first-day exercises are done")
        phrases.record(w, correct: true, now: start)
        phrases.openChecks(kinds, now: start)
        let phrasePlan = TrainerPlan(ids: [w], progress: phrases, now: tomorrow)
        expect(phraseID == "w#phrase" && Check.unit(phraseID) == w && Check.kind(phraseID) == .phrase
               && phrases[phraseID].due == tomorrow && phrasePlan.review == [wp, phraseID, w],
               "the phrase opens tomorrow, after the preposition and before the meaning")
        var phraseSession = TrainerSession(plan: phrasePlan)
        phraseSession.answer(correct: true, progress: &phrases, now: tomorrow)
        expect(phraseSession.current == phraseID && phraseSession.exercise(for: phraseID, progress: phrases) == .phrase
               && phrases[phraseID].step == 1, "the preposition advances without advancing the phrase")
        phraseSession.answer(correct: false, progress: &phrases, now: tomorrow)
        phraseSession.answer(correct: true, progress: &phrases, now: tomorrow)
        expect(phraseSession.current == phraseID && phraseSession.exercise(for: phraseID, progress: phrases) == .phrase
               && phrases[phraseID].mistakes == 1 && phrases[w].mistakes == 0, "only the failed phrase comes back")
        phraseSession.answer(correct: true, progress: &phrases, now: tomorrow)
        expect(phraseSession.isFinished && phrases[phraseID].step == 2 && phrases[phraseID].due == phrases[wp].due
               && phrases[w].step == 3, "the phrase and preposition climb separate ladders with the same intervals")
        for check in [w, wp] { for _ in 0..<Ladder.learned { phrases.record(check, correct: true, now: tomorrow) } }
        expect(phrases.unitState(w) == .learning && phrases.pauseChecks(except: [w: [.preposition]], shown: { _ in true })
               && phrases.unitState(w) == .learned && phrases[wp].state == .learned, "only the missing phrase is paused")
        phrases.markKnown(w, also: [.phrase])
        expect(phrases[phraseID].state == .learned, "marking a word known covers its phrase")
        phrases.reset([w])
        expect(phrases.units[phraseID] == nil, "resetting a word clears its phrase")

        let tiles = PhraseTiles(reference: "Ich gebe nicht auf.", extras: ["aus"])!
        expect(tiles.words == ["Ich", "gebe", "nicht", "auf"] && tiles.accepts(["ich", "gebe", "nicht", "auf!?"]),
               "a phrase ignores the case of the first word and final punctuation")
        expect(!tiles.accepts(["Ich", "gebe", "auf", "nicht"]) && !tiles.accepts(["Ich", "gebe", "nicht", "aus"])
               && !tiles.accepts(["Ich", "gebe", "nicht"]) && !tiles.accepts(tiles.words + ["aus"]),
               "a phrase rejects a misplaced prefix, a wrong tile, a missing word or a longer answer")
        let repeated = PhraseTiles(reference: "Ja, das ist das Ziel!", extras: ["den", "dem"])!
        expect(repeated.words == ["Ja,", "das", "ist", "das", "Ziel"] && repeated.accepts(repeated.words)
               && !repeated.accepts(["Ja", "das", "ist", "das", "Ziel"]) && !repeated.accepts(["Ja,", "das", "ist", "das", "ziel"])
               && !repeated.accepts(["Ja,", "Das", "ist", "das", "Ziel"]), "repeated words, internal punctuation and later capitals count")
        var answer = PhraseAnswer(tiles: ["Ziel", "das", "ist", "den", "Ja,", "das"], count: repeated.words.count)
        for tile in [4, 1, 1, 3, 2] { answer.add(tile) }
        expect(answer.selected == [4, 1, 3, 2] && answer.words == nil, "a tile can be used once and a short answer cannot be checked")
        answer.remove(3)
        for tile in [5, 0, 3] { answer.add(tile) }
        expect(answer.words == repeated.words, "removing a tile keeps the order and the full answer takes no more tiles")
        answer.remove(1)
        expect(answer.selected == [4, 2, 5, 0] && answer.words == nil, "either copy of a repeated word can be put back before checking")
        expect(PhraseTiles(reference: "Geh!", extras: ["du"]) == nil && PhraseTiles(reference: "Geh weg!", extras: ["du"]) != nil
               && PhraseTiles(reference: "Sie fährt mit der Bahn in die Stadt.", extras: ["den"]) != nil
               && PhraseTiles(reference: "Sie fährt heute mit der Bahn in die Stadt.", extras: ["den"]) == nil,
               "phrases have two to eight words")
        expect([[], ["auf"], ["ich"], ["aus", "Aus"], ["aus an"], ["aus", "an", "ab"]].allSatisfy {
            PhraseTiles(reference: "Ich gebe nicht auf.", extras: $0) == nil
        }, "a phrase needs one or two distinct extra words absent from the reference")
        // Typing the German word (18 December 2026)
        expect((0..<Ladder.learned).map { Ladder.exercise(atStep: $0, typed: true) } == [.meaning, .word, .meaning, .typed, .listen, .typed, .listen]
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
        let submission = TypedSubmission(session: overruled.session, progress: overruled.progress, typed: "der Eindruk", date: third)
        overruled.session.answer(correct: false, progress: &overruled.progress, now: third)
        submission.overrule(&overruled.session, progress: &overruled.progress)
        var straight = atAnswer
        straight.session.answer(correct: true, progress: &straight.progress, now: third)
        expect(overruled.progress["t"] == straight.progress["t"] && overruled.session == straight.session
               && overruled.progress.disagreements == [TypedDisagreement(unit: "t", typed: "der Eindruk", date: third)],
               "an answer counted as right by the learner moves the unit as a right answer does, and the disagreement is kept")
        var nightProgress = TrainerProgress()
        nightProgress.record("t", correct: true, now: start)
        nightProgress.record("t", correct: true, now: start)
        nightProgress.record("t", correct: true, now: nightProgress["t"].due!)
        let dueDay = nightProgress["t"].due!
        let midnight = calendar.date(byAdding: .day, value: 1, to: dueDay)!
        var night = TrainerSession(plan: TrainerPlan(review: ["t"], fresh: []))
        night.typeable = ["t"]
        let atNight = TypedSubmission(session: night, progress: nightProgress, typed: "waren auf", date: midnight - 60)
        night.answer(correct: false, progress: &nightProgress, now: atNight.date)
        atNight.overrule(&night, progress: &nightProgress)
        expect(nightProgress["t"].due == calendar.date(byAdding: .day, value: 7, to: dueDay)
               && nightProgress["t"].reviews == 2 && nightProgress["t"].recalledOnTime == 2 && night.isFinished
               && nightProgress.disagreements?.first?.date == midnight - 60,
               "overruling after midnight keeps the submission day for recall, the next repetition and the disagreement")
        let rereadTyped = (try? JSONEncoder().encode(overruled.progress)).flatMap { try? JSONDecoder().decode(TrainerProgress.self, from: $0) }
        expect(rereadTyped == overruled.progress && older != nil && older?.disagreements == nil && TrainerProgress().disagreements == nil,
               "the disagreements are saved with the progress, and progress saved before them still opens")
        var resetting = overruled.progress
        resetting.recordDisagreement("c", typed: "x", now: third)
        resetting.reset(["t"])
        let oneLeft = resetting.disagreements
        resetting.reset(["c"])
        var wiped = overruled.progress
        wiped.resetAll()
        expect(oneLeft == [TypedDisagreement(unit: "c", typed: "x", date: third)] && resetting.disagreements == nil && wiped.disagreements == nil,
               "a unit made new again takes its disagreements with it, and none left is no list at all")
        var pasted = TrainerProgress()
        pasted.recordDisagreement("t", typed: String(repeating: "Einkaufszettel", count: 100_000), now: third)
        expect((pasted.disagreements?.first?.typed.unicodeScalars.count ?? 0) <= 81 && TypedResult.clipped("der Eindruk") == "der Eindruk",
               "a pasted page is kept in the progress as its start, a short answer whole")
        let padded = String(repeating: " ", count: 85) + "waren\u{a0}\t auf  "
        pasted.recordDisagreement("t", typed: padded, now: third)
        expect(TypedResult.clipped(padded) == "waren auf" && pasted.disagreements?.last?.typed == "waren auf",
               "VoiceOver and disagreements collapse whitespace before clipping the answer")
        let legacyText = String(repeating: "Einkaufszettel", count: 100_000)
        let legacy = #"{"units":{},"disagreements":[{"unit":"t","typed":"\#(legacyText)","date":0}]}"#
        var migrated = try? JSONDecoder().decode(TrainerProgress.self, from: Data(legacy.utf8))
        migrated?.recordDisagreement("c", typed: padded, now: third)
        let savedSize = (try? JSONEncoder().encode(migrated))?.count ?? Int.max
        expect(migrated?.disagreements?.first?.typed == TypedResult.clipped(legacyText)
               && migrated?.disagreements?.last?.typed == "waren auf" && savedSize < 1000,
               "a previously saved pasted page is clipped on reading and stays small on the next save")

        // The checker of a typed answer
        let eindruck = TypedReference(article: "der", word: "Eindruck")
        let bare = TypedResult(checking: "Eindruk", against: eindruck)
        expect(bare.lacksOnlyArticle && !TypedResult(checking: "die Eindruck", against: eindruck).lacksOnlyArticle
               && !TypedResult(checking: "Eindrücke", against: eindruck).lacksOnlyArticle
               && !TypedResult(checking: "freuen", against: TypedReference(sich: .required, word: "freuen", prep: "auf")).lacksOnlyArticle
               && TypedResult(checking: "der Eindruk", against: eindruck).isRight,
               "a right noun typed without its article asks for the article, and with the chosen one it is checked as usual")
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
        let interessieren = TypedReference(sich: .required, word: "interessieren", prep: "für")
        let aergern = TypedReference(sich: .required, word: "ärgern", prep: "über")
        let lesen = TypedReference(word: "lesen", near: ["lösen"]), reisen = TypedReference(word: "reisen", near: ["reißen"])
        let vergessen = TypedReference(word: "vergessen", near: ["vergießen"])
        let wartenForms = TypedReference(word: "warten", prep: "auf", near: ["waren"])
        let kasse = TypedReference(article: "die", word: "Kasse"), gehen = TypedReference(word: "gehen")
        let antrag = TypedReference(word: "einen Antrag stellen"), schlange = TypedReference(word: "Schlange stehen")
        let email = TypedReference(word: "E-Mail schreiben"), seit = TypedReference(word: "seit Jahren arbeiten")
        let ihnen = TypedReference(word: "ihnen helfen"), meinung = TypedReference(word: "seine Meinung sagen")
        let jenseits = TypedReference(word: "jenseits der Grenze wohnen"), jenseitsBuilt = TypedReference(word: "jenseits der Grenze wohnen", exact: ["jenseits", "der"])
        let lage = TypedReference(word: "in der Lage sein", exact: ["in", "der"])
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
            ("(sich) entfernen", entfernen, [], .exact, false, "the displayed optional sich can be copied too"),
            ("Guten Tag!", TypedReference(word: "Guten Tag!"), [], .exact, false, "a punctuated reference accepts itself"),
            ("Guten Tag", TypedReference(word: "Guten Tag !"), [], .exact, false, "separate punctuation has no position of its own"),
            ("Wie geht es dir", TypedReference(word: "Wie geht es dir?"), [], .exact, false, "a final question mark is optional"),
            ("einen Antrag\u{202f}stellen", TypedReference(word: "einen\u{a0}Antrag stellen"), [], .exact, false,
             "Unicode spaces separate words on both sides"),
            ("mir helfen!", TypedReference(word: "mir\u{2003}helfen!"), [], .exact, false, "the first word of the phrase stays in the phrase"),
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
            ("nach den Weg fragen", weg, [.word], .grammar, false, "but not in an article of a phrase"),
            ("nachh dem Weg fragen", weg, [.word], .grammar, false, "nor in its preposition"),
            ("einem Antrag stellen", antrag, [.word], .grammar, false, "an article of a phrase in another case is a mistake"),
            ("einen Antrag stelen", antrag, [], .typo, false, "a typo in the word of a phrase is still a typo"),
            ("Schlange stehn", schlange, [], .typo, false, "a form of the phrase's own verb is a typo, not another word"),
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
            ("sich interessieren fuer", interessieren, [], .exact, false, "ue stands for ü in a preposition too"),
            ("sich aergern ueber", aergern, [], .exact, false, "and in the word and the preposition at once"),
            ("sich ärgern uber", aergern, [.preposition], .exact, false, "a preposition without its umlaut is a wrong preposition"),
            ("sich auf", freuen, [.word], .different, false, "the right preposition without the word: the word is missing"),
            ("loesen", lesen, [.word], .otherWord, false, "an umlaut spelled out that makes another frequent word is no typo"),
            ("reissen", reisen, [.word], .otherWord, false, "nor is ss that spells ß"),
            ("vergiessen", vergessen, [.word], .otherWord, false, "vergiessen for vergessen"),
            ("waren auf", wartenForms, [.word], .otherWord, false, "a frequent form of another word is another word"),
            ("die Ka💡se", kasse, [.word], .different, false, "an emoji is never a typo"),
            ("Geh4n", gehen, [.word], .different, false, "nor is a digit"),
            ("geh-n", gehen, [.word], .different, false, "nor a sign"),
            ("der " + String(repeating: "Eindruck", count: 200_000), eindruck, [.article, .word], .different, false, "a very long answer is wrong at once"),
            (String(repeating: "x ", count: 300), eindruck, [.article, .word], .different, false, "and so are many words"),
            ("gehen" + String(repeating: " ", count: 22), gehen, [], .exact, false, "spaces around an answer do not make it long"),
            ("  gehen" + String(repeating: " ", count: 400), gehen, [], .exact, false, "not even many"),
            ("gehen" + String(repeating: "\u{301}", count: 3), gehen, [.word], .different, false, "a letter with marks heaped on it is no typo"),
            ("lesen" + String(repeating: "\u{301}", count: 500_000), gehen, [.word], .different, false, "nor are half a million marks on one letter"),
            ("scho\u{308}n", schoen, [], .exact, false, "an umlaut typed as a letter and a combining mark is the umlaut"),
            ("gehe🅰️", gehen, [.word], .different, false, "a symbol that looks like a letter is no typo"),
            ("warten !auf", warten, [.preposition], .exact, false, "a sign before the preposition is part of what was typed"),
            ("warten auf!?", warten, [], .exact, false, "signs at the very end are not"),
            ("EXMail schreiben", email, [.word], .different, false, "the hyphen of the reference is not replaced by a letter"),
            ("EMail schreiben", email, [.word], .different, false, "nor left out"),
            ("E-Mial schreiben", email, [], .typo, false, "a typo beside a hyphen is a typo"),
            ("seitt Jahren arbeiten", seit, [.word], .grammar, false, "seit is a preposition of the phrase"),
            ("ihnnen helfen", ihnen, [.word], .grammar, false, "ihnen is a pronoun of the phrase"),
            ("seinee Meinung sagen", meinung, [.word], .grammar, false, "seine is a pronoun of the phrase"),
            ("jenseitz der Grenze wohnen", jenseitsBuilt, [.word], .grammar, false, "a word of grammar the build script found with the dictionary"),
            ("jenseitz der Grenze wohnen", jenseits, [], .typo, false, "without the build script's list the checker goes by its own"),
            ("in der Lage sien", lage, [], .typo, false, "the verb sein of a phrase takes a typo"),
            ("lautt Vertrag zahlen", TypedReference(word: "laut Vertrag zahlen", exact: ["laut"]), [.word], .grammar, false, "laut as a preposition"),
            ("seinn Wort halten", TypedReference(word: "sein Wort halten", exact: ["sein"]), [.word], .grammar, false, "possessive sein"),
            ("Jenseitz der Grenze wohnen", TypedReference(word: "Jenseits der Grenze wohnen", exact: ["Jenseits", "der"]),
             [.word], .grammar, false, "a capitalised preposition"),
            ("es ernst meinnen", TypedReference(word: "es ernst meinen", exact: ["es"]), [], .typo, false, "meinen as the verb"),
            ("gut meinnen", TypedReference(word: "gut meinen", exact: []), [], .typo, false, "an empty grammar list overrides the fallback"),
            ("meinen Hund meinnen", TypedReference(word: "meinen Hund meinen", exact: ["meinen"]), [], .typo, false,
             "a possessive and a verb can have the same spelling"),
            ("war sein", TypedReference(word: "wahr sein", nearByWord: [["war"], []]), [.word], .otherWord, false,
             "war belongs to sein but replaces wahr"),
            ("ihn sehen sehen", TypedReference(word: "ihn gehen sehen", nearByWord: [[], ["sehen"], ["gehen"]]),
             [.word], .otherWord, false, "the other verb in the phrase is a different word"),
            ("zwei Fliege schlagen", TypedReference(word: "zwei Fliegen schlagen", nearByWord: [[], ["Flieger"], []]),
             [], .typo, false, "the singular of Fliegen is a form of that word"),
            ("die Worten werten", TypedReference(word: "die Worte werten", nearByWord: [[], [], ["Worten"]]), [], .typo, false,
             "Worten is a form of Worte even though it is a neighbour of werten"),
            ("die Worte Worten", TypedReference(word: "die Worte werten", nearByWord: [[], [], ["Worten"]]), [.word], .otherWord, false,
             "Worten in place of werten is another word"),
        ]
        var failedCases: [String] = []
        for c in cases {
            let result = TypedResult(checking: c.typed, against: c.reference)
            if result.wrong != c.wrong || result.spelling != c.spelling || result.capital != c.capital || result.isRight != c.wrong.isEmpty {
                failedCases.append("\"\(c.typed.prefix(60))\" for \"\(c.reference.text)\" (\(c.what)): wrong \(result.wrong.map(\.rawValue)), \(result.spelling), capital \(result.capital)")
            }
        }
        expect(failedCases.isEmpty, "the checker of typed answers passes \(cases.count) cases" + (failedCases.isEmpty ? "" : ": " + failedCases.joined(separator: " | ")))
        let parts = TypedResult(checking: "Das  Angst von", against: angst)
        expect(parts.pieces == [.init(text: "Das", part: .article, right: false), .init(text: "Angst", part: .word, right: true),
                                .init(text: "von", part: .preposition, right: false)],
               "the answer is cut into its parts as typed, the wrong ones marked")
        expect(TypedResult(checking: "sich auf", against: freuen).pieces == [.init(text: "sich", part: .sich, right: true),
                                                                            .init(text: "auf", part: .preposition, right: true)],
               "a right preposition typed without the word stays the preposition")
        let clock = ContinuousClock()
        var page: TypedResult?
        let long = clock.measure { page = TypedResult(checking: String(repeating: "Einkaufszettel", count: 100_000), against: eindruck) }
        let marks = clock.measure { _ = TypedResult(checking: "lesen" + String(repeating: "\u{301}", count: 500_000), against: gehen) }
        expect(marks < .milliseconds(100) && (page?.pieces.first?.text.unicodeScalars.count ?? 0) <= 81,
               "an answer is measured in bytes before it is cut into letters, and the feedback keeps a pasted page as its start (\(marks))")
        let zettel = TypedReference(article: "der", word: "Einkaufszettel")
        var stretched: TypedResult?
        let longWord = clock.measure { stretched = TypedResult(checking: "der " + String(repeating: "Einkauf", count: 5), against: zettel) }
        expect(long < .milliseconds(300) && longWord < .milliseconds(50) && stretched?.spelling == .different,
               "a pasted page is turned down at once, and a word far longer than the reference is wrong without comparing it letter by letter (\(long), \(longWord))")
        expect(eindruck.text == "der Eindruck" && freuen.text == "sich freuen auf" && entfernen.text == "(sich) entfernen" && weg.text == "nach dem Weg fragen",
               "the reference is shown as the dictionary form")

        // The files of the sets, as the trainer shows them together
        var files: [TrainerSetFile] = []
        for url in setURLs {
            do {
                files.append(try TrainerSetFile(contentsOf: url))
            } catch {
                expect(false, "the file of a set opens: \(url.path): \(error)")
                return results
            }
        }
        let library = TrainerLibrary.shown(builtIn: files, imported: [], hidden: [])
        expect(!files.isEmpty && library.clashing.isEmpty && library.shown.count == files.count,
               "the files of sets (\(files.count)) have ids of their own and share no unit")
        let data = TrainerData(sets: library.shown.map(\.file))
        // The demo sets, which the app ships with, are checked by samples as well.
        // The checks of the demo content need the five demo sets, and nothing else beside them.
        let demo = files.allSatisfy { $0.namespace == "demo" }
            && Set(files.map(\.id)).isSuperset(of: ["demo.themen", "demo.unregelmaessige_verben", "demo.trennbare_verben",
                                                    "demo.nomen_verb_verbindungen", "demo.praepositionen"])
        let all = data.nodes.flatMap { data.unitIDs(under: $0) }
        expect(!data.nodes.isEmpty && !all.isEmpty, "the data file has \(data.nodes.count) sets and \(Set(all).count) units")
        if let id = all.first {
            var current = busy
            current.record(id, correct: true, now: start)
            expect(current.dueCount(in: data, now: later) == 1, "the summary counts only reviews for words still in the sets")
        }
        let bases = ["schlafen": "schlafen", "einschlafen": "schlafen", "aufstehen": "stehen", "sich bedanken": "danken",
                     "vergessen": "vergessen", "aufgeben": "geben", "ausgeben": "geben", "abgeben": "geben",
                     "kommen": "kommen", "ankommen": "kommen", "bekommen": "kommen"]
        let samples = data.units.values.filter { $0.kind == "verb" && bases[$0.de] != nil }
        expect(samples.allSatisfy { $0.family == bases[$0.de] }, "sample verbs (\(samples.count)) have the expected base, including separable and inseparable prefixes")
        expect(data.units.values.allSatisfy { unit in
            guard let family = unit.family else { return true }
            return unit.kind == "verb" && family.count >= 5 && unit.de.contains(family)
        }, "only verbs have family keys and none is a short fragment")
        if let sleep = samples.first(where: { $0.de == "schlafen" }), let fallAsleep = samples.first(where: { $0.de == "einschlafen" }),
           let another = data.units.values.first(where: { $0.kind != "verb" }) {
            let relatives = [sleep.id, fallAsleep.id, another.id]
            var learning = TrainerProgress()
            let firstTwo = TrainerPlan(ids: relatives, progress: learning, now: start, newLimit: 2, data: data)
            expect(firstTwo.fresh == [sleep.id, another.id], "only one new verb per family, filling the slot with the next word")
            learning.record(sleep.id, correct: true, now: start)
            let next = TrainerPlan(ids: relatives, progress: learning, now: start, data: data)
            expect(next.review == [sleep.id] && next.fresh == [fallAsleep.id, another.id], "a review does not keep its relative out of a later session")
        }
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
        // A set can mix the types of lines (scripts/build-wortschatz.py), so an exercise goes by what a unit holds and
        // not by the set it stands in, as in the app.
        let verbs = data.units.values.filter { $0.tenses != nil }
        let formIDs = Set(verbs.map(\.id))
        let checks = data.extraChecks
        expect(verbs.allSatisfy { $0.kind == "verb" && $0.forms != nil && $0.line == nil && $0.gov == nil }
               && data.units.keys.allSatisfy { (checks[$0]?.contains(.form) == true) == formIDs.contains($0) },
               "only verbs with their forms, outside a word family, get the form check (\(verbs.count))")
        if demo {
            expect(files.allSatisfy { $0.level == "A1" }, "every demo set is of level A1")
            let verbSets: Set<String> = ["demo.unregelmaessige_verben", "demo.trennbare_verben"]
            let irregular = Set(data.nodes.filter { verbSets.contains($0.id) }.flatMap { data.unitIDs(under: $0) })
            expect(!irregular.isEmpty && formIDs == irregular && verbs.allSatisfy { $0.tenses?.wrongPresent?.count == 3 },
                   "every verb of the two demo verb sets has a form exercise, and it asks Präsens, as the demo is for beginners")
        }
        let badForms = verbs.filter { !validForms($0, data: data) }
        expect(badForms.isEmpty, "each rung asks one tense with its first answer and three distinct mistakes outside all variants"
               + (badForms.isEmpty ? "" : ": " + badForms.prefix(5).map(\.de).joined(separator: ", ")))
        let twoAuxiliaries = verbs.filter { ["fahren", "fliegen", "laufen", "aufstehen"].contains($0.spoken) }
        expect(twoAuxiliaries.allSatisfy { unit in
            guard let t = unit.tenses else { return false }
            let other = (t.perfect.hasPrefix("hat ") ? "ist " : "hat ") + t.perfect.dropFirst(4)
            return t.variants.contains(other) && !t.wrongPerfect.contains(other)
        }, "the dictionary's second auxiliary is excluded even when the set gives only one")
        if let gehen = verbs.first(where: { $0.spoken == "gehen" })?.tenses {
            expect(gehen.wrongPast.contains("gehte") && gehen.wrongPerfect.contains("hat gegangen")
                   && gehen.wrongPerfect.contains("ist gegeht"), "gehen tests the weak ending and the choice of auxiliary")
        }
        var generator = SystemRandomNumberGenerator()
        var bad: [String] = []
        var badNeighbours: [String] = []
        var badListening: [String] = []
        for unit in data.units.values {
            for other in unit.near + unit.wrong.map(\.unit) where other == unit.id || data.units[other] == nil {
                badNeighbours.append(unit.de)
            }
            if !MarkedText(unit.sDe).hasWord || !MarkedText(unit.sRu).hasWord || !MarkedText(unit.sEn).hasWord { bad.append("\(unit.de): a sentence without a marked word") }
            for option in [unit.answer] + unit.wrong.map(\.text) where option.hasSuffix("/") || option.contains("  ") || option.trimmingCharacters(in: .whitespaces) != option {
                bad.append("\(unit.de): the option \"\(option)\" has a leftover of the set's line")
            }
            for lang in ExplainLang.allCases {
                for kind in [ExerciseKind.meaning, .listen, .word] + (unit.gap == nil ? [] : [.preposition]) {
                    let e = Exercise(unit: unit, kind: kind, lang: lang, data: data, using: &generator)
                    let meaning = kind == .meaning || kind == .listen
                    let right = meaning ? unit.meaning(lang) : (kind == .word ? unit.answer : unit.gap?.right ?? "")
                    if kind == .listen {
                        let written = e.presented(muted: true, speechAvailable: true, voiceOver: false)
                        if !unit.spoken.contains(where: \.isLetter) || !e.prompt.plain.isEmpty || e.options.contains("")
                            || e.presented(muted: false, speechAvailable: true, voiceOver: false) != e
                            || written.kind != .meaning || written.prompt != MarkedText(unit.sDe)
                            || written.options != e.options || written.correct != e.correct || written.id != e.id
                            || e.presented(muted: false, speechAvailable: false, voiceOver: false) != written
                            || e.presented(muted: false, speechAvailable: true, voiceOver: true) != written {
                            badListening.append(unit.de)
                        }
                    }
                    if e.options.count != 4 || Set(e.options).count != 4 || e.options[e.correct] != right {
                        bad.append("\(unit.de): \(kind.rawValue) exercise in \(lang.rawValue) has options \(e.options)")
                    }
                    for (index, text) in e.options.enumerated() {
                        let other = e.confusedUnit(at: index)
                        if index == e.correct || kind == .preposition {
                            if other != nil { badNeighbours.append(unit.de) }
                        } else if meaning {
                            if other == nil || other != unit.near.first(where: { data.units[$0]?.meaning(lang) == text }) { badNeighbours.append(unit.de) }
                        } else if kind == .word {
                            if other == nil || other != unit.wrong.first(where: { $0.text == text })?.unit { badNeighbours.append(unit.de) }
                        }
                    }
                }
            }
        }
        expect(badListening.isEmpty, "every listening prompt hides the spoken word and keeps its choices when muted, speech is unavailable or VoiceOver runs"
               + (badListening.isEmpty ? "" : ": " + badListening.prefix(5).joined(separator: ", ")))
        expect(badNeighbours.isEmpty, "only wrong meanings and German words point to another unit after shuffling in both languages"
               + (badNeighbours.isEmpty ? "" : ": " + badNeighbours.prefix(5).joined(separator: ", ")))
        expect(Spoken.text("Natürlich hat jeder die Pflicht […]") == "Natürlich hat jeder die Pflicht"
               && Spoken.text("jdm die Daumen drücken") == "jemandem die Daumen drücken"
               && Spoken.text("Ich bin (mir) sicher, dass es regnet.") == "Ich bin mir sicher, dass es regnet."
               && Spoken.text("auf/nach etwas schauen") == "auf, nach etwas schauen"
               && Spoken.text("die Arbeit") == "die Arbeit"
               && Spoken.text("jmdn anrufen, jmdm helfen") == "jemanden anrufen, jemandem helfen"
               && Spoken.text("Jmdn anrufen, jd helfen, j-m etw geben") == "jemanden anrufen, jemand helfen, jemandem etwas geben"
               && Spoken.text("E-Mail schreiben") == "E-Mail schreiben",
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
        checkPrepositionGaps(data, demo: demo, expect: expect)
        let extraChecks = data.extraChecks
        let phraseUnits = data.units.values.filter { $0.phraseExtras != nil }
        let scheduled = extraChecks.filter { $0.value.contains(.phrase) }.keys
        expect(Set(scheduled) == Set(phraseUnits.map(\.id)), "only units with prepared tiles get a phrase check")
        let badPhrases = phraseUnits.filter { unit in
            guard let phrase = unit.phrase, let de = unit.shortDe, let ru = unit.shortRu else { return true }
            let words = de.split(whereSeparator: \.isWhitespace).map(String.init)
            var wrong = phrase.words
            guard let other = wrong.firstIndex(where: { $0 != wrong[0] }) else { return true }
            wrong.swapAt(0, other)
            if !phrase.accepts(words) || phrase.accepts(wrong) || !(1...2).contains(phrase.extras.count)
                || Set(phrase.extras.map { $0.lowercased() }).count != phrase.extras.count { return true }
            for extra in phrase.extras {
                if phrase.words.contains(where: { $0.lowercased() == extra.lowercased() })
                    || phrase.accepts(phrase.words.dropLast() + [extra]) { return true }
            }
            for lang in ExplainLang.allCases {
                guard let prompt = lang == .ru ? ru : unit.shortEn else { continue }
                let e = Exercise(unit: unit, kind: .phrase, lang: lang, data: data, using: &generator)
                if prompt.isEmpty || e.prompt.plain != prompt || e.options.sorted() != (phrase.words + phrase.extras).sorted() { return true }
            }
            return false
        }
        expect(badPhrases.isEmpty, "each phrase (\(phraseUnits.count)) has its short prompt, all its words and distinct extra tiles, and accepts only the reference order"
               + (badPhrases.isEmpty ? "" : ": " + badPhrases.prefix(5).map(\.de).joined(separator: " | ")))
        if let unit = phraseUnits.first {
            let orders = (0..<20).map { _ in Exercise(unit: unit, kind: .phrase, lang: .ru, data: data, using: &generator).options }
            expect(Set(orders).count > 1, "the tiles are shuffled for each exercise")
        }
        if demo {
            let verbs = data.units.values.filter { $0.kind == "verb" && $0.shortDe != nil && $0.shortRu != nil }
            expect(!verbs.isEmpty && verbs.allSatisfy { $0.phrase != nil && $0.shortTranslation(.en) != nil },
                   "every demo verb with a short pair (\(verbs.count)) has a phrase in both languages")
        }
        var languages = TrainerProgress()
        for unit in phraseUnits { languages.markKnown(unit.id, also: [.phrase]) }
        languages.setLanguage(.en, data: data)
        let translated = phraseUnits.allSatisfy { unit in
            languages.checks(of: unit.id).contains(Check.id(unit.id, .phrase)) == (unit.shortTranslation(.en) != nil)
        }
        let savedPhrases = (try? JSONEncoder().encode(languages)).flatMap { try? JSONDecoder().decode(TrainerProgress.self, from: $0) }
        languages.setLanguage(.ru, data: data)
        expect(translated && savedPhrases == languages && phraseUnits.allSatisfy { languages.checks(of: $0.id).contains(Check.id($0.id, .phrase)) },
               "English hides phrases without an English prompt and switching back restores them")
        languages.resetAll()
        expect(languages.units.isEmpty, "resetting all words forgets all phrase progress too")
        expect(TrainerUnit.gapped("Der Unfall [führte] {zu einem} Stau.") == "Der Unfall [führte] ___ einem Stau."
               && TrainerUnit.gapped("Alle [Überredung] {zum} Bleiben half nichts.") == "Alle [Überredung] ___ Bleiben half nichts.",
               "the preposition is left out and its article stays; a contracted form goes as a whole")
        expect(TrainerUnit.verbGapped("Hier [spielt] Zeit [eine Rolle].", verb: "spielt") == "Hier ___ Zeit [eine Rolle]."
               && TrainerUnit.verbGapped("Das [machte] [Eindruck] {auf uns}.", verb: "machte") == "Das ___ [Eindruck] {auf uns}."
               && TrainerUnit.verbGapped("[Sag] bitte [Bescheid]!", verb: "Sag") == "___ bitte [Bescheid]!",
               "the verb alone goes, leaving the phrase, preposition and punctuation in place")
        expect(TrainerUnit.verbGapped("Ich [habe Zweifel] {an dem} Plan.", verb: "habe") == "Ich ___ [Zweifel] {an dem} Plan."
               && TrainerUnit.verbGapped("Sie [machte] [sich Gedanken] {über uns}.", verb: "machte") == "Sie ___ [sich Gedanken] {über uns}."
               && TrainerUnit.verbGapped("Wir müssen [in der Lage sein], zu helfen.", verb: "sein") == "Wir müssen [in der Lage] ___, zu helfen."
               && TrainerUnit.verbGapped("Sie hat [nach dem Weg gefragt].", verb: "gefragt") == "Sie hat [nach dem Weg] ___.",
               "a shared mark keeps the other words, even with an infinitive or participle")
        expect(TrainerUnit.verbGapped("Ich habe [Zweifel].", verb: "habe") == "Ich habe [Zweifel]."
               && TrainerUnit.verbGapped("[Spielt] ihr [Karten]?", verb: "Spiel") == "[Spielt] ihr [Karten]?",
               "a verb gap never takes an unmarked word or part of a word")
        let verbUnits = data.units.values.filter { $0.verbGap != nil }
        if demo {
            let demo = ["Lust haben": "Hast", "zu Hause sein": "bin", "Zähne putzen": "putzen", "ein Taxi nehmen": "nimmt",
                        "zur Arbeit fahren": "fährt", "essen gehen": "gehen"]
            expect(demo.allSatisfy { phrase, form in verbUnits.contains { $0.de == phrase && $0.verbGap?.right == form } },
                   "six sample demo phrases ask for their verb in the form of the example")
        }
        let verbChecks = data.extraChecks
        expect(data.units.values.allSatisfy { (verbChecks[$0.id]?.contains(.verb) == true) == ($0.verbGap != nil) },
               "only units with prepared verb options get the verb check")
        let badVerbGaps = verbUnits.filter { unit in
            guard unit.kind == "phrase", let gap = unit.verbGap else { return true }
            let options = [gap.right] + gap.wrong
            let original = MarkedText(unit.sDe), prompt = MarkedText(unit.verbGapped)
            let words = original.pieces.filter { $0.mark == .word }.flatMap { $0.text.split(whereSeparator: \.isWhitespace) }
            guard words.filter({ $0 == gap.right }).count == 1, prompt.plain.components(separatedBy: TrainerUnit.blank).count == 2,
                  prompt.plain.replacingOccurrences(of: TrainerUnit.blank, with: gap.right) == original.plain,
                  options.count == 4, Set(options.map { $0.lowercased() }).count == 4,
                  options.allSatisfy({ $0.allSatisfy(\.isLetter) && $0.first?.isUppercase == gap.right.first?.isUppercase }) else { return true }
            return ExplainLang.allCases.contains { lang in
                let e = Exercise(unit: unit, kind: .verbGap, lang: lang, data: data, using: &generator)
                return e.prompt != prompt || e.options.count != 4 || Set(e.options) != Set(options) || e.options[e.correct] != gap.right
            }
        }
        expect(badVerbGaps.isEmpty, "each verb gap (\(verbUnits.count)) removes one marked token and offers it with three other forms in both languages"
               + (badVerbGaps.isEmpty ? "" : ": " + badVerbGaps.prefix(5).map(\.de).joined(separator: " | ")))
        let questionUnits = data.units.values.filter { $0.question != nil }
        expect(data.units.values.allSatisfy { (checks[$0.id]?.contains(.question) == true) == ($0.question != nil) }
               && questionUnits.allSatisfy { $0.line != nil && $0.gov != nil && ["verb", "adj"].contains($0.kind) },
               "only prepared verbs and adjectives of a word family get a question check")
        let badQuestions = questionUnits.filter { !validQuestion($0, data: data) }
        expect(badQuestions.isEmpty, "each question (\(questionUnits.count)) has one gap, a matching answer, wo(r)- or wen/wem, three distinct alternatives and a follow-up"
               + (badQuestions.isEmpty ? "" : ": " + badQuestions.prefix(5).map(\.de).joined(separator: ", ")))
        let notes = data.units.values.filter { $0.ruNote != nil }
        expect(notes.allSatisfy { unit in
            guard let note = unit.ruNote, unit.line != nil, unit.gov != nil, ["verb", "adj"].contains(unit.kind) else { return false }
            return [note.ru, note.en].allSatisfy { !["", "-"].contains($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }, "every Russian usage note (\(notes.count)) has both languages and belongs to a verb or adjective of a word family")
        expect(data.units.values.allSatisfy { unit in
            let kinds = [ExerciseKind.meaning, .word] + (checks[unit.id] ?? []).map(\.exercise)
                + (unit.caseGap == nil ? [] : [.prepositionCase])
            for kind in kinds {
                let e = Exercise(unit: unit, kind: kind, lang: .en, data: data, using: &generator)
                let expected = [.preposition, .prepositionCase, .question].contains(kind) ? unit.ruNote : nil
                if e.feedbackNote(correct: true) != nil || e.feedbackNote(correct: false) != expected { return false }
            }
            return true
        }, "feedback shows an available note only after a wrong preposition, case or question word")
        if let unit = data.units.values.sorted(by: { $0.id < $1.id }).first(where: { $0.typed?.article != nil }),
           let reference = unit.typed, let article = reference.article {
            let swapped = (article == "der" ? "das" : "der") + reference.text.dropFirst(article.count)
            let typedExercise = Exercise(unit: unit, kind: .typed, lang: .en, data: data, using: &generator)
            let umlaut = TypedResult(checking: "der Fusganger", against: TypedReference(article: "der", word: "Fußgänger"))
            expect(typedExercise.mistakes(typed: TypedResult(checking: swapped, against: reference)) == [.article]
                   && typedExercise.mistakes(typed: umlaut) == [.umlaut]
                   && Exercise(unit: unit, kind: .meaning, lang: .en, data: data, using: &generator).mistakes().isEmpty,
                   "the summary counts a wrong article and a missing umlaut, and nothing for a meaning not recalled")
        }
        if demo {
            let right = questionUnits.compactMap { $0.question?.right }
            expect(right.contains("Worauf") && right.contains("Wobei") && right.contains("An wen") && right.contains("Mit wem")
                   && !notes.isEmpty && notes.count < data.units.count,
                   "the demo covers wo-, wor-, both cases for people and words with and without a note")
        }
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
        expect(bad.isEmpty, "written and listening choices have 4 different, clean options with the right one among them" + (bad.isEmpty ? "" : ": " + bad.prefix(5).joined(separator: "; ")))
        // The typed exercise: the reference is short and clean, the card names it, and the checker takes it
        let typeable = data.units.values.filter { $0.typed != nil }
        let awkward = CharacterSet(charactersIn: "/…()[]{}+=.,;").union(.decimalDigits)
        let placeholder = #"(?i)\b(jd[mnrs]?|jmd[mns]?|etw|jemand\w*|etwas|j-[dmnrse]|e-[mnrse])\b"#
        // the notations a voice reads out are those that keep a unit from being typed
        let notations = ["jemand": ["jd", "jmd", "j-d"], "jemandem": ["jdm", "jmdm", "j-m"],
                         "jemanden": ["jdn", "jmdn", "j-n"], "jemandes": ["jds", "jmds", "j-s"],
                         "jeder": ["jdr", "j-r"], "jede": ["j-e"], "etwas": ["etw"],
                         "eine": ["e-e"], "einem": ["e-m"], "einen": ["e-n"], "einer": ["e-r"], "eines": ["e-s"]]
        var unread: [String] = []
        for (spoken, forms) in notations {
            for form in forms {
                for token in [form, form.uppercased(), form.capitalized + "."] {
                    if Spoken.text(token + " helfen") != spoken + " helfen" || token.range(of: placeholder, options: .regularExpression) == nil {
                        unread.append(token)
                    }
                }
            }
        }
        expect(unread.isEmpty, "every placeholder, in any letter case, is read out and keeps its unit from being typed" + (unread.isEmpty ? "" : ": " + unread.joined(separator: ", ")))
        expect(typeable.allSatisfy { unit in
            guard let reference = unit.typed else { return false }
            let copied = TypedResult(checking: reference.text, against: reference)
            return copied.isRight && copied.spelling == .exact
        }, "every displayed typed reference is an exact answer when copied")
        let badTyped = typeable.filter { unit in
            guard let typed = unit.typed else { return true }
            let card = TypedResult(checking: unit.spoken + (typed.prep.map { " " + $0 } ?? ""), against: typed)
            let words = typed.words
            if let near = typed.nearByWord {
                if near.count != words.count || typed.near != nil { return true }
                for i in words.indices where near[i].contains(where: { $0.lowercased() == words[i].lowercased() }) { return true }
            }
            return typed.word.isEmpty || typed.word.unicodeScalars.contains { awkward.contains($0) }
                || typed.word.range(of: placeholder, options: .regularExpression) != nil
                || (unit.kind == "noun" && typed.article == nil)
                // The final verb "meinen" can also be a pronoun.
                || (words.count > 1 && words.indices.contains { i in
                    let word = words[i]
                    return TypedResult.grammatical.contains(word.lowercased()) && !(typed.exact ?? []).contains(word)
                        && !(i == words.count - 1 && word == "meinen" && typed.exact != nil)
                })
                || typed.text.split(whereSeparator: \.isWhitespace).count > 4
                || typed.article.map { unit.kind != "noun" || !["der", "die", "das"].contains($0) } ?? false
                || typed.prep != unit.prep
                || (typed.near ?? []).contains { $0.lowercased() == typed.word.lowercased() }
                || !card.isRight || card.spelling != .exact
        }
        expect(badTyped.isEmpty, "every unit that is typed (\(typeable.count); \(data.units.count - typeable.count) keep the choice) has a short, clean reference of its dictionary form without placeholders: the article for a noun, the preposition of its sentence, the word as its card reads it"
               + (badTyped.isEmpty ? "" : ": " + badTyped.prefix(5).map { "\($0.de) → \($0.typed?.text ?? "none")" }.joined(separator: " | ")))
        if demo {
            // Samples, so that a build that stops writing references, or near words, does not pass unnoticed
            let demoUnit = { (de: String) in data.units.values.first { $0.de == de } }
            let references = ["warten": "warten auf", "fragen": "fragen nach", "der Saft, Pl. Säfte": "der Saft",
                              "der Bruder, Pl. Brüder": "der Bruder", "nach Hause gehen": "nach Hause gehen",
                              "Zähne putzen": "Zähne putzen", "aufstehen": "aufstehen", "lesen": "lesen"]
            let otherWords = [("warten", "waren auf"), ("tragen", "trafen"), ("lesen", "loesen"), ("fragen", "tragen nach"),
                              ("kalt", "alt"), ("der Saft, Pl. Säfte", "der Samt"),
                              ("zu Fuß gehen", "zu Fuß sehen"), ("Zähne putzen", "Zähne nutzen")]
            let typos = [("Zähne putzen", "Zähne putzn"), ("warten", "warte auf"), ("Musik hören", "Musik höre"),
                         ("Rad fahren", "Rad faren")]
            let grammar = [("nach Hause gehen", "nachh Hause gehen"), ("das Bett machen", "des Bett machen")]
            let missing = references.filter { demoUnit($0.key)?.typed?.text != $0.value }.map(\.key)
                + otherWords.filter { de, typed in demoUnit(de)?.typed.map { TypedResult(checking: typed, against: $0).spelling } != .otherWord }.map { $0.1 }
                + typos.filter { de, typed in demoUnit(de)?.typed.map { TypedResult(checking: typed, against: $0) }.map { $0.isRight && $0.spelling == .typo } != true }.map { $0.1 }
                + grammar.filter { de, typed in demoUnit(de)?.typed.map { TypedResult(checking: typed, against: $0).spelling } != .grammar }.map { $0.1 }
            expect(missing.isEmpty, "sample demo units are typed in their dictionary form, a frequent word one letter off (also a form, or with an umlaut spelled out) is another word, and a form of the word itself is a typo"
                   + (missing.isEmpty ? "" : ": " + missing.joined(separator: " | ")))
        }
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
        expect(NumberedLines.read("2. второй готов.\n1. первый не", count: 2).open == 1
               && NumberedLines.read("1. первый готов.\nего продолжение", count: 2).open == 1
               && NumberedLines.read("1. первый готов.\n2.", count: 2).open == 2
               && NumberedLines.read("1. первый\n3. лишний", count: 2).open == nil
               && NumberedLines.read("Просто пере", count: 1).open == 1,
               "the line being written at the end is the last number begun, whatever the order: a stopped answer drops it")
        return results
    }

    private static func validQuestion(_ unit: TrainerUnit, data: TrainerData) -> Bool {
        guard let q = unit.question, let gov = unit.gov, q.text.wholeMatch(of: #/___ [^_?]+\?/#) != nil,
              !q.answer.contains("_"), !q.followUp.contains("_"),
              let first = q.answer.split(separator: " ").first?.lowercased(),
              q.answer.dropFirst(first.count).contains(where: \.isLetter) else { return false }
        // "Zum Arzt." answers as naturally as "Zu dem Arzt."
        let contracted = ["am": "an", "ans": "an", "aufs": "auf", "beim": "bei", "durchs": "durch", "fürs": "für",
                          "im": "in", "ins": "in", "übers": "über", "ums": "um", "unterm": "unter", "vom": "von",
                          "vorm": "vor", "zum": "zu", "zur": "zu"]
        let prep = contracted[first] ?? first
        let wo = ("aeiouü".contains(prep.prefix(1)) ? "Wor" : "Wo") + prep
        let forms: Set<String> = ["Woran", "Worauf", "Woraus", "Wobei", "Wodurch", "Wofür", "Wogegen", "Wohinter",
                                  "Worin", "Womit", "Wonach", "Woneben", "Worüber", "Worum", "Worunter", "Wovon",
                                  "Wovor", "Wozu", "Wozwischen"]
        var people = Set<String>()
        for pair in gov.matches(of: #/(\w+(?:\s*\/\s*\w+)*)\s*\+\s*(Akk|Dat)\./#) {
            if pair.1.split(whereSeparator: { !$0.isLetter }).contains(Substring(prep)) {
                people.insert(prep.capitalized + (pair.2 == "Akk" ? " wen" : " wem"))
            }
        }
        let reply = q.followUp.lowercased().split(whereSeparator: { !$0.isLetter })
        if people.isEmpty { return false }
        if q.right == wo {
            guard reply.contains("da" + wo.dropFirst(2)) else { return false }
        } else {
            let pronouns = q.right.hasSuffix(" wen") ? ["mich", "dich", "ihn", "sie", "es", "uns", "euch"]
                                                       : ["mir", "dir", "ihm", "ihr", "uns", "euch", "ihnen"]
            guard people.contains(q.right), zip(reply, reply.dropFirst()).contains(where: {
                $0.0 == prep && pronouns.contains(String($0.1))
            }) else { return false }
        }
        let options = [q.right] + q.wrong
        guard options.count == 4, Set(options).count == 4,
              options.allSatisfy({ people.contains($0) || forms.contains($0) }),
              q.feedback == q.right + q.text.dropFirst(TrainerUnit.blank.count) + " — " + q.followUp else { return false }
        var generator = SystemRandomNumberGenerator()
        for lang in ExplainLang.allCases {
            let e = Exercise(unit: unit, kind: .question, lang: lang, data: data, using: &generator)
            if e.prompt.plain != q.text + " — " + q.answer || e.options.count != 4 || Set(e.options) != Set(options)
                || e.options[e.correct] != q.right || e.options.indices.contains(where: { e.confusedUnit(at: $0) != nil }) { return false }
        }
        return true
    }

    private static func checkPrepositionGaps(_ data: TrainerData, demo: Bool, expect: (Bool, String) -> Void) {
        var generator = SystemRandomNumberGenerator()
        let cases = data.units.values.filter { $0.caseGap != nil }
        let bad = cases.filter { unit in
            guard let gap = unit.caseGap, let prep = unit.gap, let gov = unit.gov,
                  let open = unit.sDe.firstIndex(of: "{"),
                  let match = unit.sDe[open...].prefixMatch(of: #/\{(\w+)\}?\s+(\w+)/#),
                  match.1.lowercased() == prep.right, match.2 == gap.right else { return true }
            let governed = gov.matches(of: #/(\w+)\s*\+\s*(Akk|Dat|Gen)\./#).filter { $0.1 == prep.right }
            let sentence = unit.sDe.replacingCharacters(in: match.2.startIndex..<match.2.endIndex, with: TrainerUnit.blank)
            let options = [gap.right] + gap.wrong
            guard Set(governed.map { $0.2 }).count == 1, gap.sentence == sentence,
                  sentence.components(separatedBy: TrainerUnit.blank).count == 2,
                  options.count == 4, Set(options.map { $0.lowercased() }).count == 4,
                  options.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isLetter) }) else { return true }
            return ExplainLang.allCases.contains { lang in
                let e = Exercise(unit: unit, kind: .prepositionCase, lang: lang, data: data, using: &generator)
                return e.prompt != MarkedText(sentence) || e.options.count != 4 || Set(e.options) != Set(options)
                    || e.options[e.correct] != gap.right || e.options.indices.contains { e.confusedUnit(at: $0) != nil }
            }
        }
        expect(bad.isEmpty, "each case gap (\(cases.count)) keeps the first preposition and replaces only the following form, with four distinct choices in both languages"
               + (bad.isEmpty ? "" : ": " + bad.prefix(5).map(\.de).joined(separator: ", ")))
        if demo {
            let samples: [String: (String, Set<String>)] = [
                "warten": ("seine", ["seiner", "seinem", "seines"]), "denken": ("ihre", ["ihrer", "ihrem", "ihres"]),
                "telefonieren": ("ihrer", ["ihre", "ihr", "ihres"]), "gratulieren": ("ihrem", ["ihr", "ihres", "ihre"]),
                "fragen": ("dem", ["des", "das", "die"]), "helfen": ("den", ["die", "des", "das"])
            ]
            expect(samples.allSatisfy { word, sample in
                cases.contains { $0.de == word && $0.caseGap?.right == sample.0 && Set($0.caseGap?.wrong ?? []) == sample.1 }
            }, "the demo declines definite and possessive articles in both cases and in the plural, counting shared forms once")
            let skipped = data.units.values.filter { $0.gap != nil && $0.caseGap == nil }
            expect(Set(skipped.map(\.de)) == ["sich interessieren", "sich treffen"],
                   "only the two bare nouns keep just the preposition gap in the demo")
        }

        // The build finds the siblings in all sets of a folder. A sibling of a set not given here is only checked to be
        // one of the wrong options; with its set given, the place of every sibling is checked.
        let readings = Dictionary(grouping: data.units.values.filter { $0.prep != nil }, by: \.spoken)
        expect(data.units.values.allSatisfy { unit in
            guard let gap = unit.gap else { return true }
            let siblings = (readings[unit.spoken] ?? []).filter { $0.kind == unit.kind && $0.id != unit.id }
            let others = Set(siblings.compactMap { $0.prep?.components(separatedBy: " ").first })
            let approved = gap.wrong.filter { others.contains($0) }
            let placed = gap.siblings ?? []
            guard placed.allSatisfy(others.contains) else {
                return placed.count <= 3 && placed == gap.wrong.filter { placed.contains($0) }
            }
            return placed == Array(approved.prefix(3))
        }, "only sibling prepositions reviewed as wrong here get a place, in preparation order")
        let fixture = #"""
        {"id":"test","de":"sich freuen","kind":"verb","ru":"радоваться","en":"be glad about",
         "sDe":"Ich [freue mich] {über deinen} Anruf von gestern.","sRu":"Я [рад] твоему вчерашнему звонку.","sEn":"I [am glad] you called yesterday.",
         "answer":"sich freuen über","wrong":[],"near":[],"prep":"über","gov":"über + Akk.",
         "gap":{"right":"über","wrong":["in","vor","an","auf"],"siblings":["auf"]}}
        """#
        let sample = try? JSONDecoder().decode(TrainerUnit.self, from: Data(fixture.utf8))
        expect((0..<20).allSatisfy { _ in
            guard let sample else { return false }
            let e = Exercise(unit: sample, kind: .preposition, lang: .en, data: data, using: &generator)
            return e.options.count == 4 && e.options[e.correct] == "über" && e.options.contains("auf")
        }, "a reviewed sibling stays among the three wrong choices even when the pool is larger")
    }

    static func validForms(_ unit: TrainerUnit, data: TrainerData) -> Bool {
        guard let t = unit.tenses, let line = unit.forms else { return false }
        let cells = line.components(separatedBy: CharacterSet(charactersIn: ",·")).map {
            $0.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        guard cells.count == 3 else { return false }
        var perfect = cells[2][0]
        if perfect == "hat" || perfect == "ist", cells[2].count > 1 {
            perfect += " " + cells[2][1].split(separator: " ").dropFirst().joined(separator: " ")
        }
        guard [t.present, t.past, t.perfect] == [cells[0][0], cells[1][0], perfect] else { return false }
        let known = Set([t.present, t.past, t.perfect] + t.variants + cells.flatMap { $0 })
        let pools = [t.wrongPresent, t.wrongPast, t.wrongPerfect].compactMap { $0 }
        guard pools.allSatisfy({ $0.count == 3 && Set($0).count == 3 }) else { return false }
        let mistakes = pools.flatMap { $0 }
        for text in [t.present, t.past, t.perfect] + mistakes {
            if text.isEmpty || text.split(separator: " ").joined(separator: " ") != text
                || !text.allSatisfy({ $0.isLetter || $0 == " " }) { return false }
        }
        // The wir form in Präsens often matches the infinitive.
        guard !(t.wrongPast + t.wrongPerfect).contains(unit.spoken),
              (t.wrongPerfect + [t.perfect]).allSatisfy({ $0.hasPrefix("hat ") || $0.hasPrefix("ist ") }),
              t.wrongPast.allSatisfy({ $0.split(separator: " ").dropFirst() == t.past.split(separator: " ").dropFirst() }),
              known.isDisjoint(with: mistakes) else { return false }
        let tail = t.present.split(separator: " ").dropFirst()
        for option in t.wrongPresent ?? [] {
            let rest = option.split(separator: " ").dropFirst()
            if rest == tail { continue }
            guard tail.first == "sich", let pronoun = rest.first, ["dich", "mich", "euch", "uns"].contains(pronoun),
                  rest.dropFirst() == tail.dropFirst() else { return false }
        }
        var generator = SystemRandomNumberGenerator()
        let first = t.wrongPresent.map { ("Präsens", t.present, $0) } ?? ("Präteritum", t.past, t.wrongPast)
        // Step zero is the screenshot preview, before the first repetition.
        for step in 0..<Ladder.learned {
            let (tense, right, wrong) = [0, 1, 3, 5].contains(step) ? first : ("Perfekt", t.perfect, t.wrongPerfect)
            for lang in ExplainLang.allCases {
                let e = Exercise(unit: unit, kind: .form, lang: lang, data: data, step: step, using: &generator)
                if e.options.count != 4 || Set(e.options) != Set(wrong + [right])
                    || e.options[e.correct] != right || e.prompt.plain != "\(unit.spoken) → er … (\(tense))" {
                    return false
                }
            }
        }
        return true
    }
}
