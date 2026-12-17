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
        expect(older?["a"].confusions == [:], "earlier progress starts with no words confused")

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
        expect(edge.review.count == 40 && edge.dueWords == 40 && edge.review.prefix(3) == ["r0", Check.preposition("r1"), "r1"]
               && edge.review.last == "r38", "a preposition takes its own review slot before the meaning")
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
        expect(verbProgress.unitState(phrase) == .learning && verbProgress.forgetChecks(except: [:])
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
               "a missed Perfekt comes back as Perfekt even after stepping down to Präteritum")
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
        phrases.markKnown(w, also: [.preposition])
        expect(phrases.unitState(w) == .learning && phrases.forgetChecks(except: [w: [.preposition]])
               && phrases.unitState(w) == .learned && phrases[wp].state == .learned, "only the missing phrase is forgotten")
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

        // The data file
        guard let data = try? TrainerData(contentsOf: dataURL) else {
            expect(false, "the data file can be read: \(dataURL.path)")
            return results
        }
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
        let irregular = Set(data.nodes.filter { $0.id == "unregelmaessige_verben" }.flatMap { data.unitIDs(under: $0) })
        let verbs = data.units.values.filter { $0.tenses != nil }
        let formIDs = Set(verbs.map(\.id))
        let checks = data.extraChecks
        expect(verbs.allSatisfy { $0.kind == "verb" && irregular.contains($0.id) }
               && data.units.keys.allSatisfy { (checks[$0]?.contains(.form) == true) == formIDs.contains($0) },
               "only irregular-set verbs with prepared forms get the form check (\(verbs.count))")
        if dataURL.lastPathComponent == "wortschatz-demo.json" {
            expect(!irregular.isEmpty && formIDs == irregular, "every verb of the demo set has a form exercise")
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
        for unit in data.units.values {
            for other in unit.near + unit.wrong.map(\.unit) where other == unit.id || data.units[other] == nil {
                badNeighbours.append(unit.de)
            }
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
                    for (index, text) in e.options.enumerated() {
                        let other = e.confusedUnit(at: index)
                        if index == e.correct || kind == .preposition {
                            if other != nil { badNeighbours.append(unit.de) }
                        } else if kind == .meaning {
                            if other == nil || other != unit.near.first(where: { data.units[$0]?.meaning(lang) == text }) { badNeighbours.append(unit.de) }
                        } else if kind == .word {
                            if other == nil || other != unit.wrong.first(where: { $0.text == text })?.unit { badNeighbours.append(unit.de) }
                        }
                    }
                }
            }
        }
        expect(badNeighbours.isEmpty, "only wrong meanings and German words point to another unit after shuffling in both languages"
               + (badNeighbours.isEmpty ? "" : ": " + badNeighbours.prefix(5).joined(separator: ", ")))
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
        if dataURL.lastPathComponent == "wortschatz-demo.json" {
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
        if dataURL.lastPathComponent == "wortschatz-demo.json" {
            let demo = ["Verspätung haben": "hat", "nach dem Weg fragen": "gefragt", "Bescheid sagen": "Sag",
                        "Überstunden machen": "machen", "Schlange stehen": "stehen", "den Tisch decken": "decken"]
            expect(demo.allSatisfy { phrase, form in verbUnits.contains { $0.de == phrase && $0.verbGap?.right == form } },
                   "all six demo phrases ask for their verb in the form of the example")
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

    private static func validForms(_ unit: TrainerUnit, data: TrainerData) -> Bool {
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
        let known = Set([unit.spoken, t.present, t.past, t.perfect] + t.variants + cells.flatMap { $0 })
        for text in [t.present, t.past, t.perfect] + t.wrongPast + t.wrongPerfect {
            if text.isEmpty || text.split(separator: " ").joined(separator: " ") != text
                || !text.allSatisfy({ $0.isLetter || $0 == " " }) { return false }
        }
        guard (t.wrongPerfect + [t.perfect]).allSatisfy({ $0.hasPrefix("hat ") || $0.hasPrefix("ist ") }),
              t.wrongPast.allSatisfy({ $0.split(separator: " ").dropFirst() == t.past.split(separator: " ").dropFirst() }),
              known.isDisjoint(with: t.wrongPast + t.wrongPerfect) else { return false }
        var generator = SystemRandomNumberGenerator()
        // Step zero is the screenshot preview, before the first repetition.
        for step in 0..<Ladder.learned {
            let past = [0, 1, 3, 5].contains(step)
            let right = past ? t.past : t.perfect
            let wrong = past ? t.wrongPast : t.wrongPerfect
            for lang in ExplainLang.allCases {
                let e = Exercise(unit: unit, kind: .form, lang: lang, data: data, step: step, using: &generator)
                if wrong.count != 3 || e.options.count != 4 || Set(e.options) != Set(wrong + [right])
                    || e.options[e.correct] != right || e.prompt.plain != "\(unit.spoken) → er … (\(past ? "Präteritum" : "Perfekt"))" {
                    return false
                }
            }
        }
        return true
    }
}
