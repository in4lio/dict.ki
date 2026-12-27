import DictCore
import SwiftUI
import UIKit

@main
struct DictKIApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel
    @State private var trainer: TrainerModel
    @State private var catalog = SetCatalog()

    init() {
        // Before anything asks the model library for its folder: the models live in the app's permanent folder.
        ModelStorage.useAppFolder()
        _model = State(initialValue: AppModel())
        _trainer = State(initialValue: TrainerModel())
    }

    var body: some Scene {
        WindowGroup {
            LookupScreen()
                .environment(model)
                .environment(trainer)
                .environment(catalog)
                .task {
                    Automation.applyModelOverride(model)
                    await model.start()
                    await Automation.run(model)
                }
        }
    }
}

/// Connects the system's background downloads of model weights (`ModelDownloads`) at launch, and takes their events
/// when the system wakes the app for them: a download that ended while the app was not running is put in place then.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        ModelDownloads.shared.connect()
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == ModelDownloads.sessionIdentifier else { completionHandler(); return }
        ModelLog.note("weights: the system woke the app for its downloads")
        ModelDownloads.shared.handleBackgroundEvents(completionHandler)
    }
}

/// Launch arguments used to drive the prototype from the command line (simulator screenshots, unattended self-test):
///   -automodel <choice>   select a model before start
///   -autotest             run the self-test and write Documents/selftest.txt
///   -autooffline          as if the phone had no network: a download says that it waits (NetworkWatch)
///   -autodownloading <model:percent> in the simulator only, where no model downloads: show the model as downloading
///                         at that percent ("gemma4_e4b:37"), to see its row and the line under the question field
///   -autoinput <text>     look a word up
///   -autotype             with -autoinput: type the text letter by letter and put the keyboard down after the
///                         search, as a learner would, for a screen recording
///   -autoflush            for a screen recording: at the very end move the feed by one point and back, so that
///                         the recorder, which writes a frame only when the screen changes, keeps the last frames
///   -autopace <ms>        for a screen recording: wait this long between the steps of -autotraineranswers and
///                         before -autoask and -autoshortcut
///   -autoshortcut <kind>  then tap a shortcut (forms | examples | government | expressions)
///   -autolangthen <lang>  after -autoshortcut: change the language, as the choice in Settings does, to see the blocks
///                         of the feed keep the language they were made in
///   -autoask <question>   then ask a free question
///   -autodump             finally write what is on screen to Documents/autodump.txt
///   -autodownload <model> download an open model; progress goes to Documents/download.txt
///   -autoanswers          experiment: phrase translation and free questions; writes Documents/answers.tsv
///   -autohomonyms [words] experiment: the model chooses among same-spelling words; writes Documents/homonyms.tsv
///   -autofewshot          with -autohomonyms: give the model worked examples first
///   -autodemo <text>      simulator only: canned text instead of a model, to check how model content looks
///   -autodemomodel <name> with -autodemo: the model that really wrote that text; the status line names it
///   -autosettings         open the Settings sheet at start, to check it on a screenshot
///   -autostyle <look>     standard | munich: the look of the app (the choice is kept, like one made in Settings)
///   -autolang <lang>      ru | en: the language of the interface and of the meanings (kept, like -autostyle)
///   -automode <mode>      modelAlways | hybrid | searchOnly: how a word is looked up, for this launch only
///   -autonofocus          do not put the cursor into the word field at start, so the keyboard stays down
///   -autotrainer          open the word trainer at start
///   -autotrainernode <id> with -autotrainer: open that set, group or block ("demo.themen/01-01")
///   -autosethide <set>    with -autosettings: hide that built-in set ("demo.themen"), as its button in Settings would
///   -autosetshow <set>    with -autosettings: show that hidden set again
///   -autosetdelete <set>  with -autosettings: ask about deleting that set from a file, for a screenshot
///   -autosetdeletenow <set> with -autosettings: delete that set from a file without asking
///   -autosetdownload <set> with -autosettings: download that set of the catalog, or its update, as its button would
///   -autocatalog <url>    simulator only: read the catalog of sets from there, a server on the Mac
///   -autocatalogoff       leave the catalog of sets unread, as without a network
///   -autosetsadd          with -autosettings: open the choice of a file of a set
///   -autosettingssets     with -autosettings: scroll to the word sets
///   -autosettingsfooter   with -autosettings: scroll to the footer of the word sets
///   -autosettingsabout    with -autosettings: scroll to the end, "About the dictionary"
///   -autosettingslicenses with -autosettings: open the page "Licences and sources"
///   -autoimport <file>    open a file of a word set, as Files or AirDrop would; an alert says what became of it
///   -autoimportok         close the alert about an opened file of a set after two seconds, as a tap on OK would
///   -autolink <address>   open a link to sets ("https://mobiusprompt.com/dict.ki/link/<name>/") as a tap on it would;
///                         several, separated by spaces, one after another; with -autocatalog its catalog is read
///                         beside that one
///   -autotrainerstudy     with -autotrainer and -autotrainernode: start a session in that block
///   -autotrainerskipview  in a session: skip the viewing pass and go to the exercises
///   -autotrainerchoose <n> in a session: choose option n (0 to 3) of the first exercise
///   -autotrainerword      in a session: show the second exercise (choose the German word) first
///   -autotrainerprep      in a session: show the preposition exercise of the first unit, when it has one
///   -autotrainerlisten    in a session: play the first word by ear, with the sound of the session on
///   -autotrainerlistenask in a session: start with a word by ear, which asks "Switch the sound on?" first
///   -autotrainercase      with -autotrainerstudy: preview the first case gap in the block without saving progress
///   -autotrainerverb      with -autotrainerstudy: preview the first verb gap in the block without saving progress
///   -autotrainerform      in a session: show the first verb with a form exercise, even before it is due
///   -autotrainerphrase    in a session: start with the first available short phrase
///   -autotrainerquestion  with -autotrainerstudy: preview the first question in the block without saving progress
///   -autotrainertype      in a session: show the typed exercise for the first unit, when it can be typed
///   -autotrainertypeanswer <text> with -autotrainertype: type that answer and check it, to see the feedback
///   -autotraineranswers <n> in a session: answer the first n exercises rightly, to see the row of squares fill
///   -autotrainerfirst <article> in a session: start with the first new word written with that article (der, die, das)
///   -autotrainerwrong     in a session: answer the first exercise wrongly, to see the feedback after a mistake
///   -autoclearicon <symbol> draw the clear button of the feed with that SF Symbol, to compare candidates
///   -autospeak <text>     read the text aloud three times, as three taps in a row would, and write what the
///                         synthesizer reports to Documents/speak.txt
///   -autotrainerreset [now] with -autotrainernode: ask to reset the progress of that block; "now" resets it without asking
///   -autothen <text>      after everything above: look another word up, to see the feed keep the first one
///   -autofavorite         add the word found last to the favourites (or take it out when it is there)
///   -autofavorites        open the list of favourites at start
///   -autoswipe <points>   draw every card moved left by that much, to see what the swipe shows under it
///   -autoresetfavorites   empty the favourites at start, to see the screen of a first launch
///   -autoclear            finally clear the feed, to see the line that offers to bring it back
///   -autoscroll <points>  before -autoclear or -autocleartap: move the feed up by that much, as a finger would
///   -autocleartap         finally clear the feed the way a tap on the clear button does: the cursor goes into the
///                         word field and the keyboard comes up
///   -autoundo             after -autocleartap: bring the feed back, as a tap on "Undo" does
///   -autoafterclear <a,b> after -autocleartap: look these up one after another, to see the feed work again
///   -autosources <word>   look the word up, as -autoinput does, and open its sheet "Sources"; with -autoinput and no
///                         word of its own it opens the sheet of the word found there
///   -autosourcesrow <row> with -autosources: open the sheet at a row, as "Sources" in the selection menu of that
///                         row of the feed does:
///                         "x:2" the second example, "gv:1" the first row of prepositions and cases, "xp:3" the third
///                         expression, each counted in the dictionary's order
///   -autosourcesscroll <section> with -autosources: bring a section of the sheet to the top: x the examples, gv the
///                         prepositions and cases, xp the expressions
///   -autonosources        leave the file of sources closed, to see the app without it: no "Sources" anywhere
///   -autolate             with -autosources: the file of -autoimport and the links of -autolink come a second after
///                         the sheet is up, as when they are opened from another app meanwhile
@MainActor
enum Automation {
    static func value(_ flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func applyModelOverride(_ model: AppModel) {
        if let raw = value("-automodel"), let choice = ModelChoice(rawValue: raw) { model.modelChoice = choice }
        if let raw = value("-autolang"), let lang = ExplainLang(rawValue: raw) { model.lang = lang }
        if let raw = value("-autostyle"), let style = AppStyle(rawValue: raw) { model.style = style }
        if let raw = value("-automode"), let mode = LookupMode(rawValue: raw) { model.lookupMode = mode }
        if ProcessInfo.processInfo.arguments.contains("-autoresetfavorites") { model.removeFavorites(at: IndexSet(model.favorites.indices)) }
        #if targetEnvironment(simulator)
        if let demo = value("-autodemo") { model.demoText = demo }
        if let name = value("-autodemomodel") { model.demoModelName = name }
        #endif
    }

    static func run(_ model: AppModel) async {
        #if targetEnvironment(simulator)
        // `-checkweights`: the system's background downloads, into a folder of their own (`ModelDownloads.backgroundCheck`).
        if ProcessInfo.processInfo.arguments.contains("-checkweights") {
            for line in ModelStorage.checkLines() { print(line) }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weights-check")
            for line in await ModelDownloads.backgroundCheck(folder: folder) { print(line) }
            fflush(stdout)
        }
        #endif
        let args = ProcessInfo.processInfo.arguments
        #if targetEnvironment(simulator)
        // `-autodownloading <model:percent>`: the simulator downloads no model, so a download under way can only be
        // shown there. The status is set again whenever a check of the models writes its own over it. A percent
        // that is no number from 0 to 100 is refused: the screens make a whole number of it, and "nan" would stop
        // the app there.
        if let parts = value("-autodownloading")?.split(separator: ":"), parts.count == 2,
           let choice = ModelChoice(rawValue: String(parts[0])), let percent = Double(parts[1]),
           percent.isFinite, (0...100).contains(percent) {
            let shown = ModelStatus.downloading(percent / 100)
            Task { @MainActor in
                while true {
                    if model.statuses[choice] != shown { model.statuses[choice] = shown }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
        #endif
        if let text = value("-autospeak") {
            // Nothing on the Mac can hear the phone or the simulator, so the check is what the synthesizer reports.
            let url = URL.documentsDirectory.appending(path: "speak.txt")
            var lines: [String] = []
            var readings = 1
            Speaker.shared.onEvent = { line in
                lines.append(line)
                try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
                if line == "finished", readings < 3 {
                    readings += 1
                    Speaker.shared.say(text)
                }
            }
            Speaker.shared.say(text)
            return
        }
        if args.contains("-autotest") {
            let runner = SelfTestRunner()
            await runner.run(model)
            return
        }
        if let raw = value("-autodownload"), let choice = ModelChoice(rawValue: raw) {
            // Starts the download of an open model and reports progress to Documents/download.txt until it ends.
            let url = URL.documentsDirectory.appending(path: "download.txt")
            let memory = ModelProvider.availableMemoryGB.map { String(format: "%.1f GB", $0) } ?? "?"
            model.download(choice)
            while true {
                let status = model.statuses[choice]
                try? "\(choice.rawValue): \(String(describing: status)) | available memory at start: \(memory)".write(to: url, atomically: true, encoding: .utf8)
                if case .downloading? = status { try? await Task.sleep(for: .seconds(2)); continue }
                break
            }
            return
        }
        if args.contains("-autoanswers") {
            // Experiment: phrase translation and free questions with the active model; answers go to Documents/answers.tsv.
            let url = URL.documentsDirectory.appending(path: "answers.tsv")
            guard let engine = model.engine, let lm = await model.usableModel() else {
                try? "no model is ready".write(to: url, atomically: true, encoding: .utf8)
                return
            }
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = false }
            var lines = await AnswerEval.run(engine: engine, lang: model.lang, model: lm) { lines in
                try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            }
            lines.append("DONE\t\(model.modelChoice.rawValue)")
            try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return
        }
        if args.contains("-autohomonyms") {
            // Experiment: the active model chooses among same-spelling words; the picks go to Documents/homonyms.tsv.
            // An optional comma-separated list of words limits the run.
            guard let engine = model.engine, let lm = await model.usableModel() else {
                try? "no model is ready".write(to: URL.documentsDirectory.appending(path: "homonyms.tsv"), atomically: true, encoding: .utf8)
                return
            }
            let only = value("-autohomonyms").flatMap { $0.hasPrefix("-") ? nil : Set($0.split(separator: ",").map(String.init)) }
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = false }
            let lang = model.lang
            var lines = await HomonymJudge.run(db: engine.db, lang: lang, model: lm, fewShot: args.contains("-autofewshot"), lemmas: only) { lines in
                try? lines.joined(separator: "\n").write(to: URL.documentsDirectory.appending(path: "homonyms.tsv"), atomically: true, encoding: .utf8)
            }
            lines.append("DONE\t\(model.modelChoice.rawValue)")
            try? lines.joined(separator: "\n").write(to: URL.documentsDirectory.appending(path: "homonyms.tsv"), atomically: true, encoding: .utf8)
            return
        }
        // `-autosources <word>` looks its word up by itself; after `-autoinput` it needs none.
        let sourcesWord = value("-autosources").flatMap { $0.hasPrefix("-") ? nil : $0 }
        guard let text = value("-autoinput") ?? sourcesWord else { return }
        // Give a freshly selected model time to load before the first query.
        if model.modelChoice != .none {
            for _ in 0..<150 where model.statuses[model.modelChoice] != .ready {
                try? await Task.sleep(for: .milliseconds(200))
                await model.refreshStatuses()
            }
        }
        let pace = value("-autopace").flatMap(Int.init) ?? 0
        if args.contains("-autotype") {
            // Long enough for a recording to start after the launch.
            try? await Task.sleep(for: .milliseconds(2600))
            for character in text {
                model.input.append(character)
                try? await Task.sleep(for: .milliseconds(character == " " ? 140 : 85))
            }
            try? await Task.sleep(for: .milliseconds(500))
            model.submit()
            model.dropFocus += 1
        } else {
            model.input = text
            model.submit()
        }
        await waitUntilIdle(model)
        if pace > 0 { try? await Task.sleep(for: .milliseconds(pace)) }
        if let raw = value("-autoshortcut"), let kind = SectionKind(rawValue: raw) {
            if case .chooser(let cs, let typed)? = model.blocks.last?.kind, let first = cs.first { model.choose(first, typed: typed) }
            model.shortcut(kind)
            await waitUntilIdle(model)
        }
        if let raw = value("-autolangthen"), let lang = ExplainLang(rawValue: raw) { model.lang = lang }
        if let q = value("-autoask") {
            if case .chooser(let cs, let typed)? = model.blocks.last?.kind, let first = cs.first { model.choose(first, typed: typed) }
            model.question = q
            model.ask()
            await waitUntilIdle(model)
        }
        if let next = value("-autothen") {
            model.input = next
            model.submit()
            await waitUntilIdle(model)
        }
        if args.contains("-autofavorite"), let entry = model.currentEntry { model.toggleFavorite(entry) }
        if args.contains("-autosources") {
            if case .chooser(let cs, let typed)? = model.blocks.last?.kind, let first = cs.first { model.choose(first, typed: typed) }
            if let entry = model.currentEntry {
                let parts = (value("-autosourcesrow") ?? "").split(separator: ":")
                let section = parts.first.flatMap { SourceRow.Section(rawValue: String($0)) }
                let number = parts.count == 2 ? Int(parts[1]) : nil
                let row = section.flatMap { section in number.map { SourceRow(entryID: entry.id, section: section, ordinal: $0 - 1) } }
                // As from the row of the feed, when the feed shows it: with the language that row was made in.
                model.showSources(of: entry.id, at: row, in: row.flatMap { model.feedRow(of: $0) }?.madeIn)
            }
        }
        if let points = value("-autoscroll").flatMap(Double.init) {
            try? await Task.sleep(for: .milliseconds(800))
            scrollFeed(to: points)
        }
        if args.contains("-autoclear") { model.next() }
        if args.contains("-autocleartap") {
            // A learner taps a while after the last answer, when the feed has come to rest.
            try? await Task.sleep(for: .milliseconds(1500))
            model.clearTaps += 1
            if args.contains("-autoundo") {
                try? await Task.sleep(for: .milliseconds(1500))
                model.undoTaps += 1
            }
            for text in (value("-autoafterclear") ?? "").split(separator: ",") {
                try? await Task.sleep(for: .milliseconds(1000))
                model.input = String(text)
                model.submit()
                await waitUntilIdle(model)
            }
        }
        if args.contains("-autodump") { dump(model) }
        if args.contains("-autoflush") {
            for step in [1.0, 0.0, 1.0, 0.0] {
                try? await Task.sleep(for: .milliseconds(900))
                nudgeFeed(by: step)
            }
        }
    }

    /// Moves the feed to `points` below where it stood when first called.
    private static var feedRest: CGFloat?
    static func nudgeFeed(by points: Double) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scroll = scenes.flatMap(\.windows).lazy.compactMap({ anyScroll(in: $0) }).first else { return }
        let rest = feedRest ?? scroll.contentOffset.y
        feedRest = rest
        scroll.setContentOffset(CGPoint(x: 0, y: rest + points), animated: false)
    }

    private static func anyScroll(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.bounds.height > 200 { return scroll }
        for child in view.subviews { if let found = anyScroll(in: child) { return found } }
        return nil
    }

    /// Moves the feed the way a finger does: the scroll view itself is moved, and SwiftUI is not told.
    static func scrollFeed(to points: Double) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scroll = scenes.flatMap(\.windows).lazy.compactMap({ tallScroll(in: $0) }).first else { return }
        let last = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        scroll.setContentOffset(CGPoint(x: 0, y: min(points, last)), animated: false)
    }

    private static func tallScroll(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.bounds.height > 200, scroll.contentSize.height > scroll.bounds.height + 1 { return scroll }
        for child in view.subviews { if let found = tallScroll(in: child) { return found } }
        return nil
    }

    /// A text rendering of the screen, so an unattended run can be checked without a screenshot.
    static func dump(_ model: AppModel) {
        var lines = ["input: \(model.input)", "favourites: " + model.favorites.map(\.headword).joined(separator: ", "), "model: \(model.modelChoice.rawValue) status: \(String(describing: model.statuses[model.modelChoice])) lookup mode: \(model.lookupMode.rawValue) available memory: \(ModelProvider.availableMemoryGB.map { String(format: "%.1f GB", $0) } ?? "?") memory limit: \(model.memoryLimit.map { String(format: "%.1f GB", $0 / 1_073_741_824) } ?? "?")", "system bold text: \(UIAccessibility.isBoldTextEnabled)"]
        for b in model.blocks {
            switch b.kind {
            case .card(let e, let note, let homonyms): lines.append("[DICT card] \(e.headword) (\(e.pos)) | \(model.engine?.db.displayGloss(e, model.lang).map { $0.text + ($0.ai ? " [AI]" : "") } ?? "-") | \(e.keyForms ?? "-") | note: \(note ?? "-") | homonyms: \(homonyms.count)")
            case .chooser(let cs, _): lines.append("[CHOOSER] " + cs.map { "\($0.entry.headword) (\($0.entry.pos))" }.joined(separator: " | "))
            case .dictionary(let title, let rows): lines.append("[DICT \(title)] " + rows.prefix(8).map { r in [r.label, r.value, r.translation.map { $0 + (r.ai ? " [AI]" : "") + (r.live ? " [MODEL]" : "") }].compactMap { $0 }.joined(separator: " = ") }.joined(separator: " ; "))
            case .words(let rows): lines.append("[WORDS] " + rows.map { [$0.label, $0.value].compactMap { $0 }.joined(separator: " = ") }.joined(separator: " ; "))
            case .model(let title, let text, let streaming, let unverified): lines.append("[MODEL \(title ?? "")\(unverified ? " UNVERIFIED" : "")\(streaming ? " STREAMING" : "")] \(text)")
            case .user(let text): lines.append("[USER] \(text)")
            case .notice(let text): lines.append("[NOTICE] \(text)")
            }
            if let t = b.timing { lines.append("    timing: \(t)") }
        }
        try? lines.joined(separator: "\n").write(to: URL.documentsDirectory.appending(path: "autodump.txt"), atomically: true, encoding: .utf8)
    }

    static func waitUntilIdle(_ model: AppModel) async {
        try? await Task.sleep(for: .milliseconds(300))
        while model.busy { try? await Task.sleep(for: .milliseconds(200)) }
    }
}
