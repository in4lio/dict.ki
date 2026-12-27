import DictCore
import SwiftUI

struct LookupScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(TrainerModel.self) private var trainer
    @Environment(SetCatalog.self) private var catalog
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    /// The number of the last link opened when Settings began to close: closing drops the links up to it, and a link
    /// opened during the closing waits for Settings to open again.
    @State private var settingsClosedAt = 0
    /// What became of the files of word sets opened from Files or by AirDrop, until an alert shows it.
    @State private var importNotes: [String] = []
    /// The notes of the alert on screen. An alert keeps its text once it is up, so notes that come meanwhile wait for
    /// the next one.
    @State private var shownNotes: [String] = []
    /// A set was added: the trainer's first page opens once the alert is closed.
    @State private var trainerAfterNotes = false
    /// Files of word sets, and links to sets, opened while a study session was on screen. They are taken when it ends,
    /// so that the words of the session do not change under it. A link opened while the sheet "Sources" is up waits
    /// here too, until the sheet is closed: its Settings cannot come up over another sheet.
    @State private var waitingSets: [URL] = []
    /// The sheet "Sources" is on screen, from its first appearance until it has gone. `model.sourcesShown` alone is
    /// empty already while the sheet is still closing.
    @State private var sourcesUp = false
    /// What is pushed onto the word screen: the trainer with its sets, groups and blocks, or the favourites. Each is
    /// a page of this stack, so it is left with the system's back button.
    @State private var path = NavigationPath()
    @State private var argumentsApplied = false
    /// The height of the feed on screen. The newest lookup is given at least this much room, so that it can always
    /// be brought to the top, with the older lookups above it.
    @State private var feedHeight: CGFloat = 0
    @FocusState private var focus: Field?
    enum Field { case word, question }
    enum Route: Hashable { case trainer, favorites }

    var body: some View {
        @Bindable var model = model
        let theme = model.theme
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                wordField
                Divider()
                feed
                bottomBar
            }
            .background(theme.ground.ignoresSafeArea())
            // Which model answers stands at the very bottom of the screen, in the strip beside the rounded corners that
            // is otherwise empty. It does not move up with the keyboard, and it is hidden while the keyboard is up: the
            // keyboard is translucent, and the line showed through it.
            .overlay {
                VStack {
                    Spacer(minLength: 0)
                    // The strip has a fixed height, so the line stops growing at the largest ordinary text size:
                    // at the accessibility sizes it touched the question field above it.
                    if focus == nil {
                        ModelStatusLine().foregroundStyle(model.theme.secondaryInk).padding(.bottom, 16)
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    }
                }
                .ignoresSafeArea(.all, edges: .bottom)
                .allowsHitTesting(false)
            }
            .navigationTitle("dict.ki")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // On the left the trainer and the favourites, on the right the settings (the owner's review of
                // 15 December 2026). All are bare icons, without the round glass background, drawn into boxes of one
                // height: at one font size the cap comes out larger than the others.
                ToolbarItem(placement: .topBarLeading) {
                    // The cap stands lower than the other icons: its tassel hangs under the board, and it is the
                    // board that has to stand level with the star beside it.
                    Button { open(.trainer) } label: { toolbarIcon("graduationcap", width: 32, drop: 3) }
                        .accessibilityLabel(model.t("Тренажёр", "Trainer"))
                        .accessibilityIdentifier("trainerButton")
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarLeading) {
                    Button { open(.favorites) } label: { toolbarIcon("star", width: 27) }
                        .accessibilityLabel(model.t("Избранное", "Favourites"))
                        .accessibilityIdentifier("favoritesButton")
                }
                .sharedBackgroundVisibility(.hidden)
                // The title is drawn here, 2 points lower than the system sets it, to stand level with the icons
                // beside it (the owner, 16 December 2026). The navigation title above stays for VoiceOver and for
                // the back button of the pages opened from here.
                ToolbarItem(placement: .principal) {
                    Text("dict.ki").font(.headline).offset(y: 2).accessibilityAddTraits(.isHeader)
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { toolbarIcon("gearshape", width: 27) }
                        .accessibilityLabel(model.t("Настройки", "Settings"))
                }
                .sharedBackgroundVisibility(.hidden)
            }
            // Closing Settings cancels a download of a set under way (SetCatalog.cancelDownloads). A failure line of
            // a model is read in Settings, and once Settings is closed it is old news (the owner, 26 December 2026:
            // "will it hang there for good?"). It goes here, when the sheet is dismissed: a page opening inside
            // Settings, or a view of it going out of sight, is not that.
            .sheet(isPresented: $showSettings, onDismiss: { catalog.cancelDownloads(arrivalsUpTo: settingsClosedAt); model.forgetModelNotes() }) {
                SettingsScreen().environment(\.theme, theme).tint(theme.controlTint)
            }
            // "Sources" of a card, or of a row from its selection menu. What was opened meanwhile is taken once the
            // sheet has gone: a link that waited, and the alert about a file (below).
            .sheet(item: $model.sourcesShown, onDismiss: { sourcesUp = false; takeWaiting() }) { target in
                SourcesScreen(target: target).environment(\.theme, theme).tint(theme.controlTint)
                    .onAppear { sourcesUp = true }
            }
            // Only when it closes: a link opened during the closing opens Settings again, and must not lift the bound.
            .onChange(of: showSettings) { _, shown in if !shown { settingsClosedAt = catalog.lastArrival } }
            // Nothing goes to the network in the background: leaving the app stops the downloads, as closing Settings
            // does, and the readings of the catalogs, and nothing new begins until the app is back.
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { catalog.pause() } else if phase == .active { catalog.resume() }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .trainer: TrainerScreen(path: $path)
                case .favorites: FavoritesScreen(path: $path)
                }
            }
            .onAppear {
                // This runs again on every return from another page; the launch arguments apply once.
                let arguments = argumentsApplied ? [] : ProcessInfo.processInfo.arguments
                argumentsApplied = true
                if arguments.contains("-autosettings") { showSettings = true }
                else if arguments.contains("-autotrainer") { open(.trainer) }
                else if arguments.contains("-autofavorites") { open(.favorites) }
                // `-autonofocus` leaves the keyboard down, to see the bottom of the screen on a screenshot.
                else if model.blocks.isEmpty && model.input.isEmpty && !arguments.contains("-autonofocus") { focus = .word }
                let arrive = {
                    // `-autoimport <file>`: open a file of a word set as Files or AirDrop would, in the simulator.
                    if arguments.contains("-autoimport"), let file = Automation.value("-autoimport") {
                        openSet(URL(fileURLWithPath: file))
                    }
                    // `-autolink <address>`: open a link to sets as a tap on it would; several, one after another.
                    if arguments.contains("-autolink"), let links = Automation.value("-autolink") {
                        links.split(separator: " ").compactMap { URL(string: String($0)) }.forEach(openLink)
                    }
                }
                // `-autolate`: they come a second after the sheet "Sources" of `-autosources` is up, as from another app.
                if arguments.contains("-autolate") {
                    Task {
                        for _ in 0..<200 where !sourcesUp { try? await Task.sleep(for: .milliseconds(100)) }
                        try? await Task.sleep(for: .seconds(1))
                        arrive()
                    }
                } else {
                    arrive()
                }
            }
            // `-autocleartap`: what a tap on the clear button does, the keyboard coming up included.
            .onChange(of: model.clearTaps) { model.next(); focus = .word }
            .onChange(of: model.undoTaps) { model.undoClear(); focus = nil }
            .onChange(of: model.dropFocus) { focus = nil }
        }
        // Everything inside the stack, the trainer's pages included, reads the look from here.
        .environment(\.theme, theme)
        .tint(theme.controlTint)
        // A file of a word set opened from Files or by AirDrop (the document type in DictKI-Info.plist), or a link to
        // sets tapped anywhere (a universal link: DictKI.entitlements and the file apple-app-site-association on the
        // server). The alert hangs on the stack, not on the word screen: a set added there opens the trainer above it.
        // It waits while Settings, the sheet "Sources" or a study session is on screen, since showing it from here
        // would close them, or would not show at all.
        .onOpenURL { url in url.isFileURL ? openSet(url) : openLink(url) }
        .onChange(of: trainer.studyOnScreen) { _, studying in
            if !studying { takeWaiting() }
        }
        .alert(model.t("Наборы слов", "Word sets"), isPresented: Binding(get: { !shownNotes.isEmpty }, set: { if !$0 { shownNotes = [] } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shownNotes.joined(separator: "\n\n"))
        }
        .onChange(of: shownNotes.isEmpty && !importNotes.isEmpty && !showSettings && !sourcesOpen && !trainer.studyOnScreen,
                  initial: true) { _, ready in
            guard ready else { return }
            Task {
                // Once the alert before is gone: put up in the same moment, an alert stays the one before, with its text.
                try? await Task.sleep(for: .milliseconds(400))
                guard shownNotes.isEmpty, !importNotes.isEmpty, !showSettings, !sourcesOpen, !trainer.studyOnScreen else { return }
                shownNotes = importNotes
                importNotes = []
                // `-autoimportok` closes the alert after a moment, as a tap on OK would, where nothing can tap; only
                // this alert, if it is still up.
                if ProcessInfo.processInfo.arguments.contains("-autoimportok") {
                    let batch = shownNotes
                    try? await Task.sleep(for: .seconds(2))
                    if shownNotes == batch { shownNotes = [] }
                }
            }
        }
        // The trainer's first page opens once the last alert is closed: pushed while an alert comes up, it does not
        // open. Any page above is left, a page of a set among them, which would still show the set's old groups.
        .onChange(of: shownNotes.isEmpty && importNotes.isEmpty) { _, closed in
            guard closed, trainerAfterNotes else { return }
            trainerAfterNotes = false
            focus = nil
            path = NavigationPath([Route.trainer])
        }
    }

    private func open(_ route: Route) {
        focus = nil
        path.append(route)
    }

    /// The sheet "Sources" is asked for, on screen, or still closing.
    private var sourcesOpen: Bool { model.sourcesShown != nil || sourcesUp }

    /// Takes the files and links that waited for a study session or the sheet "Sources" to leave the screen. One
    /// that still cannot be taken goes back to wait.
    private func takeWaiting() {
        let waiting = waitingSets
        waitingSets = []
        for url in waiting { url.isFileURL ? openSet(url) : openLink(url) }
    }

    /// Adds a word set from its file and says what became of it; the trainer opens after that.
    private func openSet(_ url: URL) {
        guard !trainer.studyOnScreen else {
            waitingSets.append(url)
            return
        }
        let outcome = trainer.importSet(from: url)
        importNotes.append(outcome.message(model))
        if outcome.opensTrainer { trainerAfterNotes = true }
    }

    /// A link to word sets, "https://mobiusprompt.com/dict.ki/link/<name>/": the app keeps it, and Settings opens at
    /// the word sets and brings the link's sets (`SetCatalog.arrival`). It waits while a study session is on screen,
    /// as a file of a set does, and while the sheet "Sources" is up, which Settings cannot open over. Any other
    /// address of the site says it leads to no sets.
    private func openLink(_ url: URL) {
        guard let name = TrainerCatalog.linkName(in: url) else {
            importNotes.append(model.t("Эта ссылка не ведёт к наборам слов.", "This link does not lead to word sets."))
            return
        }
        guard !trainer.studyOnScreen, !sourcesOpen else {
            waitingSets.append(url)
            return
        }
        catalog.remember(name)
        focus = nil
        showSettings = true
    }

    private func toolbarIcon(_ name: String, width: CGFloat, drop: CGFloat = 0) -> some View {
        // 27 points high: at 23 the icons left too much empty room under them (the owner, 16 December 2026).
        // For the same reason the search field stands 4 points closer to them.
        Image(systemName: name).resizable().scaledToFit().fontWeight(.regular).frame(width: width, height: 27)
            .offset(y: drop)
            .thinLine()
    }

    // MARK: The feed

    /// The feed with what stands over it: the round clear button and the line that confirms an action.
    /// A cleared feed is a new scroll view with a new reader. On the phone the owner saw an empty screen after
    /// clearing, with the examples above it and reachable by pulling down (16 December 2026). The simulator did not
    /// show it in any scenario tried, so the cause is not proven; a new scroll view cannot carry the old one's place
    /// over, whatever that place was.
    private var feed: some View {
        feedScroll
            .id(model.feedEpoch)
            .overlay(alignment: .bottomTrailing) { clearButton }
            .overlay(alignment: .bottom) { toastView }
            .animation(.easeOut(duration: 0.2), value: model.toast)
    }

    /// Everything found since the feed was last cleared. The older lookups stand above; the newest one is brought to
    /// the top of the screen when it arrives.
    private var feedScroll: some View {
        let older = Array(model.blocks.prefix(model.groupStart))
        let newest = Array(model.blocks.dropFirst(model.groupStart))
        return ScrollViewReader { proxy in
            ScrollView {
                // The 12 points between blocks belong to each block, as air above it, and the stack itself adds
                // none. A block or a lookup brought to the top of the screen then keeps that air, and its card is not
                // cut by the line under the search field.
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let error = model.loadError {
                        NoticeView(text: error).padding(.top, 12)
                    } else if model.blocks.isEmpty && !model.busy {
                        if modelNeedsAttention { emptyState.padding(.top, 12) }
                        if model.input.isEmpty {
                            if model.favorites.isEmpty { inputExamples.padding(.top, 12) } else { recentFavorites.padding(.top, 12) }
                        }
                    }
                    ForEach(older) { block in
                        BlockView(block: block).padding(.top, 12).id(block.id)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(newest) { block in
                            BlockView(block: block).padding(.top, 12).id(block.id)
                        }
                        if model.busy, streamingText == nil {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text(model.searching ? model.t("Ищу в словаре…", "Searching the dictionary…") : model.t("Модель думает…", "The model is thinking…"))
                                    .foregroundStyle(model.theme.secondaryInk).font(.footnote)
                            }
                                .padding(.top, 16).padding(.bottom, 4)
                        }
                        // Room for the round clear button (44 pt, 12 pt under it and a gap), so that the last lines
                        // and their speaker buttons can be scrolled clear of it.
                        if !newest.isEmpty { Color.clear.frame(height: 76) }
                    }
                    .frame(maxWidth: .infinity, minHeight: older.isEmpty ? 0 : max(0, feedHeight - 20), alignment: .topLeading)
                    .id("newest")
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { feedHeight = $0 }
            // A new lookup comes to the top. A section added to it is shown from its first line. While the model
            // writes, the screen follows the text.
            .onChange(of: [model.groupSerial, model.blocks.count]) { old, new in
                // An emptied feed stands at its top by itself; a command to show the newest lookup, which is now
                // an empty place under the examples, would only move them away.
                if model.blocks.isEmpty { return }
                if new[0] != old[0] {
                    if old[1] == 0, model.groupStart > 0 {
                        // The whole feed has come back at once, older lookups included: the clearing was taken
                        // back. Its blocks have to be laid out before the newest lookup can be found, so the
                        // command waits a moment; and it is given again when the keyboard, which goes down on
                        // "Undo", has left and the feed has its full height.
                        Task { @MainActor in
                            for pause in [80, 450] {
                                try? await Task.sleep(for: .milliseconds(pause))
                                proxy.scrollTo("newest", anchor: .top)
                            }
                        }
                        return
                    }
                    withAnimation { proxy.scrollTo("newest", anchor: .top) }
                } else if new[1] > old[1], let last = model.blocks.last {
                    // The words of a sentence arrive by themselves, under the translation the learner is reading,
                    // so the lookup stays at the top. Saying so again matters: while the model wrote, the screen
                    // followed the end of the text, and the scroll view keeps holding on to that end; at a large
                    // text size the words then pushed the translation off the screen.
                    if case .words = last.kind {
                        proxy.scrollTo("newest", anchor: .top)
                        return
                    }
                    withAnimation { proxy.scrollTo(last.id, anchor: .top) }
                }
            }
            // Only while the model writes: when it has finished, nothing moves any more.
            .onChange(of: streamingText) { _, text in if text != nil { proxy.scrollTo("bottom", anchor: .bottom) } }
        }
    }

    /// The text the model is writing right now, in whichever block of the newest lookup it stands.
    private var streamingText: String? {
        for block in model.blocks.dropFirst(model.groupStart) {
            if case .model(_, let text, true, _) = block.kind { return text }
        }
        return nil
    }

    /// Empties the feed. A round button over the lower right corner of the feed; favourites stay.
    @ViewBuilder private var clearButton: some View {
        let theme = model.theme
        if !model.blocks.isEmpty {
            Button { model.next(); focus = .word } label: {
                // An eraser, not a bin: nothing kept is thrown away, the page is wiped. The eraser with the line
                // it has wiped: the bare one was hard to recognise (both the owner's, 16 December 2026; he chose
                // it among nine symbols).
                // `-autoclearicon <symbol>` draws another symbol, to compare candidates on screenshots.
                // A fixed size: the circle does not grow with the text size, and at the large sizes the symbol
                // outgrew it.
                Image(systemName: Automation.value("-autoclearicon") ?? "eraser.line.dashed").font(.system(size: 17, weight: .medium)).frame(width: 44, height: 44)
                    .thinLine()
            }
            .foregroundStyle(theme.tint)
            // Sapporo 72 in the dark appearance: a shadow cannot be seen on a nearly black ground, so the circle
            // takes the fill of the look's quiet buttons; before, only the bare glyph was left of the button.
            .background(theme.isMunich ? theme.surface : Color(light: 0xFFFFFF, dark: 0x2D3F56), in: Circle())
            // One way of standing off the content per look: an outline in Munich 72, whose world is flat, and a
            // soft shadow in Sapporo 72.
            .overlay { if theme.isMunich { Circle().strokeBorder(theme.tint, lineWidth: 1.5) } }
            .shadow(color: .black.opacity(theme.isMunich ? 0 : 0.18), radius: 6, y: 2)
            .padding(.trailing, 16).padding(.bottom, 12)
            .accessibilityLabel(model.t("Очистить ленту", "Clear the feed"))
            .accessibilityIdentifier("clearFeedButton")
        }
    }

    /// A short confirmation that goes away by itself, such as "added to favourites". It stands at the bottom of the
    /// feed, clear of the round button: at the top it covered the header of the very card it spoke about. After the
    /// feed is cleared it carries the way back.
    @ViewBuilder private var toastView: some View {
        if let toast = model.toast {
            HStack(spacing: 12) {
                // At a large text size the line wraps between words and grows downwards; the button stays whole.
                Text(toast.text).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
                if toast.undo {
                    Button(model.t("Вернуть", "Undo")) { model.undoClear(); focus = nil }
                        .font(.subheadline.weight(.bold))
                        .fixedSize()
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("undoClearButton")
                }
            }
            .foregroundStyle(.white)
            .tint(.white)
            .padding(.horizontal, 16).padding(.vertical, toast.undo ? 0 : 2)
            // A rounded rectangle that is a capsule while the line is one line high. After a clearing there is no
            // round button to keep clear of, so the line may take the width of the feed.
            .background(model.theme.toastFill, in: RoundedRectangle(cornerRadius: 22))
            .padding(.horizontal, toast.undo ? 16 : 76).padding(.bottom, 14)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .id(toast.id)
            .accessibilityHidden(!toast.undo)
        }
    }

    private var wordField: some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(model.theme.placeholder)
            TextField("", text: $model.input, prompt: Text(model.t("Слово или фраза", "Word or phrase")).foregroundStyle(model.theme.placeholder))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focus, equals: .word)
                .onSubmit { model.submit(); focus = nil }
                .accessibilityIdentifier("wordField")
            if !model.input.isEmpty {
                Button { model.input = ""; focus = .word } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(model.theme.placeholder).tapArea()
                }
                .accessibilityLabel(model.t("Стереть текст", "Clear text"))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(model.theme.surface, in: RoundedRectangle(cornerRadius: model.theme.isMunich ? model.theme.radius : 12))
        .overlay {
            // Munich 72: the field for typing is white on the blue ground, with an outline in the colour of everything tappable.
            if model.theme.isMunich { RoundedRectangle(cornerRadius: model.theme.radius).strokeBorder(model.theme.tint, lineWidth: 2) }
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
    }

    /// What can be typed, as examples to tap: the instruction for a learner who has no favourites yet. One example
    /// per kind of input: a word, a word form, a word in the learner's language, a phrase. None of them is misspelled
    /// (the owner's wish of 16 December 2026).
    private var inputExamples: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.t("Напишите интересующее вас слово или фразу по-немецки, по-английски или по-русски, например:",
                         "Type the word or phrase you are interested in, in German, English or Russian, for example:"))
                .font(.subheadline)
                .foregroundStyle(model.theme.secondaryInk)
            ForEach(["abhängen", "gegangen", model.lang == .ru ? "зависеть" : "to depend", "es hängt davon ab, ob er kommt"], id: \.self) { example in
                Button(example) {
                    model.input = example
                    model.submit()
                }
                .buttonStyle(CapsuleButtonStyle(large: true))
            }
        }
    }

    /// The empty screen of a learner who keeps words: the ten newest favourites, each opening its card.
    private var recentFavorites: some View {
        let theme = model.theme
        let recent = Array(model.favorites.prefix(10))
        return VStack(alignment: .leading, spacing: 8) {
            Label(model.t("Избранное", "Favourites"), systemImage: "star.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.dictionary)
            ForEach(recent) { favorite in
                if favorite.id != recent.first?.id { Divider() }
                Button {
                    guard let entry = model.entry(for: favorite) else {
                        model.sayGone()
                        return
                    }
                    focus = nil
                    model.open(entry)
                } label: {
                    FavoriteLine(favorite: favorite)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.radius))
    }

    /// The chosen model is not ready: it has to be downloaded, is being downloaded or cannot run.
    private var modelNeedsAttention: Bool {
        switch model.statuses[model.modelChoice] {
        case .needsDownload?, .downloading?, .unavailable?: return true
        default: return false
        }
    }

    /// The empty screen stays empty while the chosen model is ready; the bottom of the screen says which one it is.
    /// When the model needs attention, the empty screen says so and offers the download.
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            ModelStatusLine()
            if let failed = model.modelNotes[model.modelChoice] { Text(failed).font(.footnote) }
            if model.statuses[model.modelChoice] == .needsDownload, let gb = model.modelChoice.downloadGB {
                // The same button as in Settings: it asks about the other open models on the phone.
                ModelDownloadButton(choice: model.modelChoice) {
                    Text(String(format: model.t("Скачать модель %@ (%.1f ГБ)", "Download model %@ (%.1f GB)"), model.modelChoice.displayName, gb))
                }
                .buttonStyle(.borderedProminent).tint(model.theme.buttonFill)
                Text(model.t("Нужен интернет один раз. До загрузки работает мгновенный поиск по словарю без модели.", "Needs the internet once. Until then, instant dictionary search works without a model."))
                    .font(.footnote)
            }
            if case .downloading(let f)? = model.statuses[model.modelChoice] {
                // Grey while it waits for a network, as the model's row in Settings: the download does not run, and
                // nothing here says that it goes on.
                ProgressView(value: f).tint(model.network.online ? nil : model.theme.secondaryInk)
                if model.network.online {
                    Text(model.t("Можно заблокировать телефон или перейти в другое приложение: загрузка продолжится.",
                                 "You can lock the phone or switch to another app: the download goes on.")).font(.footnote)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(model.theme.secondaryInk)
    }

    @ViewBuilder private var bottomBar: some View {
        @Bindable var model = model
        if model.currentEntry != nil || model.canAsk {
            VStack(spacing: 8) {
                Divider()
                if model.currentEntry != nil {
                    // A row to scroll. Where the four buttons are wider than the screen, the last one is cut by
                    // its edge, and that is as the owner wants it: a row that tightened its padding and its text to
                    // fit was tried on 16 December 2026 and he disliked the squeezed buttons more than the cut.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            chip(model.t("Формы", "Forms"), .forms)
                            chip(model.t("Примеры", "Examples"), .examples)
                            chip(model.t("Предлоги", "Prepositions"), .government)
                            chip(model.t("Выражения", "Expressions"), .expressions)
                        }
                        // The buttons got lower and the bar kept its height, so they have more air above and
                        // below (the owner's wish of 16 December 2026).
                        .frame(minHeight: 40)
                        .padding(.horizontal, 16)
                    }
                }
                HStack(spacing: 8) {
                    Image(systemName: SourceStyle.model.icon).foregroundStyle(model.theme.model)
                        .accessibilityLabel(model.t("Модель", "Model"))
                    TextField("", text: $model.question, prompt: Text(questionPlaceholder).foregroundStyle(model.theme.placeholder), axis: .vertical)
                        .lineLimit(1...3)
                        .focused($focus, equals: .question)
                        .onSubmit { sendQuestion() }
                        .accessibilityIdentifier("questionField")
                    Button { sendQuestion() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2).tapArea(8) }
                        .tint(model.theme.model)
                        .disabled(model.question.trimmingCharacters(in: .whitespaces).isEmpty || model.busy)
                        .accessibilityLabel(model.t("Спросить", "Ask"))
                }
                // The send button is taller than a line of text, so the field gets less padding than the search
                // field and comes out at the same height.
                .padding(.horizontal, 14).padding(.vertical, 8)
                // The fill of the model's blocks in both looks; Munich 72 adds their violet outline.
                .background(model.theme.model.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: model.theme.isMunich ? model.theme.radius : 12))
                .overlay {
                    if model.theme.isMunich { RoundedRectangle(cornerRadius: model.theme.radius).strokeBorder(model.theme.model, lineWidth: 2) }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 8)
            .background((model.theme.isMunich ? model.theme.surface : model.theme.ground).ignoresSafeArea(edges: .bottom))
        }
    }

    /// Sends the question and makes sure the field ends up empty.
    /// With voice input the keyboard still holds the dictated text when the button is tapped and writes it back
    /// right after the field is cleared; ending the input first and clearing once more a moment later fixes that.
    private func sendQuestion() {
        guard model.ask() else { return }
        focus = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            if model.busy || !model.question.isEmpty { model.question = "" }
        }
    }

    private var questionPlaceholder: String {
        if let e = model.currentEntry { return model.t("Спросить про «\(e.lemma)»…", "Ask about “\(e.lemma)”…") }
        return model.t("Уточнить…", "Follow up…")
    }

    private func chip(_ title: String, _ kind: SectionKind) -> some View {
        Button(title) { model.shortcut(kind) }
            .buttonStyle(CapsuleButtonStyle())
            .disabled(model.busy)
    }
}

/// A tick after a model's name, in place of the words: the model is on the phone and usable. It has the colour of
/// the theme, like every icon of the model list. VoiceOver still hears the word.
struct ModelTick: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(model.theme.tint)
            .accessibilityLabel(model.t("готова", "ready"))
    }
}

/// Shows which model answers and whether it is ready.
struct ModelStatusLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.legibilityWeight) private var legibilityWeight
    var body: some View {
        let status = model.statuses[model.modelChoice]
        HStack(spacing: 6) {
            if status != .ready { icon(status) }
            Text(text(status))
            if status == .ready { ModelTick() }
        }
        // A quiet status line: small, not bold, no extra gap above it. The phone's Bold Text setting makes every
        // label heavier, so the line steps one weight down when that setting is on.
        .font(.footnote.weight(legibilityWeight == .bold ? .light : .regular))
    }

    @ViewBuilder private func icon(_ status: ModelStatus?) -> some View {
        switch status {
        case .notNeeded?: Image(systemName: "bolt")
        case nil: Image(systemName: "hourglass")
        default: Image(systemName: "exclamationmark.triangle")
        }
    }

    private func text(_ status: ModelStatus?) -> String {
        let name = model.demoModelName ?? model.modelChoice.displayName
        switch status {
        case .ready?: return model.t("Модель: \(name)", "Model: \(name)")
        case .notNeeded?: return model.t("Без модели: только поиск по словарям", "No model: dictionary search only")
        case .needsDownload?: return model.t("Модель \(name) не скачана. Откройте настройки.", "Model \(name) is not downloaded. Open settings.")
        // Short: the line under the question field has one line's room. The words of the model's row in Settings.
        case .downloading(let f)? where !model.network.online:
            return model.t("\(name): ждёт сети, \(Int(f * 100))%", "\(name): waiting for the network, \(Int(f * 100))%")
        case .downloading(let f)?: return model.t("Модель \(name) скачивается: \(Int(f * 100))%", "Downloading \(name): \(Int(f * 100))%")
        case .unavailable(let why)?: return "\(name): \(ModelReason.text(why, model.lang))"
        case nil: return model.t("Проверяю модель…", "Checking the model…")
        }
    }
}
