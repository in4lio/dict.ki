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

        // Verb forms
        let verb = "v", form = Check.id(verb, .form)
        var forms = TrainerProgress()
        forms.record(verb, correct: true, now: start)
        expect(!forms.openChecks([verb: [.form]], now: start), "the first meaning exercise alone does not open the forms")
        forms.record(verb, correct: true, now: start)
        forms.openChecks([verb: [.form]], now: start)
        expect(form == "v#form" && Check.kind(form) == .form && Check.unit(form) == verb
               && forms[form].step == 1 && forms[form].due == tomorrow && !forms.isDue(form, now: tomorrow - 1),
               "both first-day exercises open one form check, due at the start of the next day")
        var withForms = TrainerSession(plan: TrainerPlan(ids: [verb], progress: forms, now: tomorrow))
        expect(withForms.queue == [form, verb] && withForms.exercise(for: form, progress: forms) == .form,
               "a session asks the verb's form before its meaning")
        let meaning = forms[verb]
        withForms.answer(correct: true, progress: &forms, now: tomorrow)
        expect(forms[verb] == meaning && forms[form].step == 2 && forms[form].due == tomorrow + day,
               "the form climbs its own ladder and leaves the meaning alone")
        var retry = TrainerSession(plan: TrainerPlan(review: [form], fresh: []))
        var missed = forms
        retry.answer(correct: false, progress: &missed, now: tomorrow + day)
        expect(retry.current == form && missed[form].step == 1 && retry.exerciseStep(for: form, progress: missed) == 2,
               "a missed Perfekt comes back as Perfekt even after stepping down to Präteritum")
        var meaningFirst = forms
        for _ in 2..<Ladder.learned {
            meaningFirst.record(verb, correct: true, now: tomorrow)
            forms.record(form, correct: true, now: tomorrow)
        }
        expect(meaningFirst[verb].state == .learned && meaningFirst.unitState(verb) == .learning
               && forms[form].state == .learned && forms.unitState(verb) == .learning,
               "neither the forms nor the meaning alone make a verb learned")
        for _ in 2..<Ladder.learned { forms.record(verb, correct: true, now: tomorrow) }
        expect(forms.unitState(verb) == .learned, "a verb is learned once its meaning and its forms are learned")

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
