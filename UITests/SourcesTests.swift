import UIKit
import XCTest

/// A small regression suite for "Sources": the ways into the sheet, taken as a finger takes them. It drives the app
/// installed in the simulator, which `scripts/ui-tests.sh` builds and installs, and needs the dictionary and its
/// sources in that build. The words it looks up are common ones; the rows it presses are found on screen, not named
/// here, so the suite holds for any release of the dictionary. One test rests on a row of the data and says so. The
/// simulator speaks English, as the system's own menu items are found by their English names.
final class SourcesTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Starts the app with the arguments that drive it (DictKI/DictKIApp.swift). No model and no catalog of sets:
    /// nothing here needs the network.
    private func launch(_ arguments: [String], lang: String = "en") -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.mobiusprompt.dictki")
        app.launchArguments = ["-autonofocus", "-automodel", "none", "-autocatalogoff", "-autostyle", "munich", "-autolang", lang] + arguments
        app.launch()
        return app
    }

    /// The German of the first row of the block the feed shows last, taken from its speaker button: every row has
    /// one, named after its sentence. The first speaker button of the feed is the card's own.
    private func firstRow(_ app: XCUIApplication) -> (sentence: String, text: XCUIElement) {
        let speakers = app.buttons.matching(identifier: "speakButton")
        XCTAssertTrue(speakers.element(boundBy: 1).waitForExistence(timeout: 20), "the block has a row")
        let sentence = String(speakers.element(boundBy: 1).label.drop { $0 != ":" }.dropFirst(2))
        XCTAssertFalse(sentence.isEmpty, "the row's speaker names its sentence")
        return (sentence, app.staticTexts.matching(NSPredicate(format: "label == %@", sentence)).firstMatch)
    }

    /// The item of the selection menu. The card has a link of the same name, known by its identifier.
    private func menuItem(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", title, "sourcesLink")).firstMatch
    }

    /// Presses a word of the row, which selects it and brings the system's menu. "Sources" is its last item, one
    /// tap on the menu's arrow away.
    private func openMenu(_ app: XCUIApplication, _ row: XCUIElement) {
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the row's German is on screen")
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 30, dy: 10)).press(forDuration: 1.0)
        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 5), "the system's menu comes up with Copy")
        let more = app.buttons["Next Page"]
        if more.exists { more.tap() }
    }

    /// The row of the sheet that is marked: the one the sheet was opened at.
    private func marked(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "isSelected == true AND label != ''")).firstMatch
    }

    /// The opening of a sentence as the sheet shows it: its first words.
    private func opening(_ sentence: String) -> String {
        sentence.split(separator: " ").prefix(2).joined(separator: " ")
    }

    // MARK: The ways in

    func testTheCardsLinkOpensTheSheetAtItsTop() {
        let app = launch(["-autoinput", "kommen"])
        let link = app.buttons["sourcesLink"]
        XCTAssertTrue(link.waitForExistence(timeout: 20), "the card has its link")
        link.tap()
        let bar = app.navigationBars["Sources"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "the sheet opens")
        XCTAssertTrue(bar.staticTexts["kommen"].exists, "and names the word")
        XCTAssertTrue(app.staticTexts["Links open Wiktionary in the browser."].waitForExistence(timeout: 5), "at its top, the Wiktionary pages")
        XCTAssertTrue(app.links.matching(NSPredicate(format: "label BEGINSWITH %@", "Authors of the page")).firstMatch.exists, "with their authors")
        XCTAssertFalse(marked(app).exists, "no row is marked")
        app.buttons["Done"].tap()
        XCTAssertTrue(link.waitForExistence(timeout: 5), "Done closes the sheet")
    }

    func testTheSelectionMenuOfAnExampleOpensTheSheetAtItsRow() {
        let app = launch(["-autoinput", "kommen", "-autoshortcut", "examples"])
        let row = firstRow(app)
        openMenu(app, row.text)
        let item = menuItem(app, "Sources")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the menu has Sources")
        item.tap()
        XCTAssertTrue(app.navigationBars["Sources"].waitForExistence(timeout: 5), "the sheet opens")
        let line = marked(app)
        XCTAssertTrue(line.waitForExistence(timeout: 5), "a row is marked")
        XCTAssertTrue(line.label.contains(opening(row.sentence)), "and it is the row that was pressed: \(line.label)")
        XCTAssertTrue(line.isHittable, "in sight")
        app.buttons["Done"].tap()
        XCTAssertTrue(row.text.waitForExistence(timeout: 5), "Done closes the sheet")
        XCTAssertFalse(app.menuItems["Copy"].exists, "and no menu is left behind")
    }

    func testAnExpressionWithAnEntryLeadsToThatEntry() {
        let app = launch(["-autosources", "kommen", "-autosourcesscroll", "xp"])
        XCTAssertTrue(app.navigationBars["Sources"].waitForExistence(timeout: 20))
        let hint = NSPredicate(format: "label == %@", "Open an expression with a chevron to see its sources.")
        XCTAssertTrue(app.staticTexts.matching(hint).firstMatch.waitForExistence(timeout: 5), "the section says how its rows open")
        // The expressions with an entry of their own are the buttons of the page below that line.
        let line = app.staticTexts.matching(hint).firstMatch.frame.maxY
        let button = app.buttons.allElementsBoundByIndex.first { $0.frame.minY > line && $0.isHittable && $0.label != "Done" }
        guard let button else { return XCTFail("an expression of kommen opens") }
        let expression = button.label
        button.tap()
        XCTAssertTrue(app.navigationBars["Sources"].staticTexts[expression].waitForExistence(timeout: 5), "one page deeper, the sources of \(expression)")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["sourcesLink"].waitForExistence(timeout: 5), "Done closes the whole sheet from there")
    }

    func testWithoutTheFileOfSourcesNothingOffersThem() {
        let app = launch(["-autonosources", "-autoinput", "kommen", "-autoshortcut", "examples"])
        let row = firstRow(app)
        XCTAssertFalse(app.buttons["sourcesLink"].exists, "the card has no link")
        openMenu(app, row.text)
        XCTAssertFalse(menuItem(app, "Sources").exists, "and the menu no item")
    }

    // MARK: What the sheet says

    /// A block of the feed keeps the translations of the language it was made in, and the sheet opened from one of
    /// its rows says of a translation what that row shows, also after the language has changed. The test rests on
    /// one row of the dictionary: the first expression of "Absprache" has Wiktionary's translation in English and a
    /// model's in Russian. It says so itself, so that a release without that row fails here and not silently.
    func testAChangeOfLanguageKeepsWhatABlockSaysOfItsTranslation() {
        let titles = ["en": "Sources", "ru": "Источники"]
        /// Whether the sheet names a language model in the row it was opened at.
        func namesAModel(made: String, then: String?) -> Bool {
            let app = launch(["-autoinput", "Absprache", "-autoshortcut", "expressions"] + (then.map { ["-autolangthen", $0] } ?? []), lang: made)
            let row = firstRow(app)
            openMenu(app, row.text)
            let title = titles[then ?? made] ?? ""
            let item = menuItem(app, title)
            XCTAssertTrue(item.waitForExistence(timeout: 5), "the menu has \(title)")
            item.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "the sheet opens")
            let line = marked(app)
            XCTAssertTrue(line.waitForExistence(timeout: 5), "a row is marked")
            XCTAssertTrue(line.label.contains(opening(row.sentence)), "the row that was pressed: \(line.label)")
            return line.label.contains("language model") || line.label.contains("языковой моделью")
        }
        let english = namesAModel(made: "en", then: nil), russian = namesAModel(made: "ru", then: nil)
        XCTAssertFalse(english, "the English translation of the row is Wiktionary's: no model is named")
        XCTAssertTrue(russian, "the Russian one is a model's, and the sheet says so")
        XCTAssertEqual(namesAModel(made: "en", then: "ru"), english, "a block made in English, opened in Russian")
        XCTAssertEqual(namesAModel(made: "ru", then: "en"), russian, "a block made in Russian, opened in English")
    }

    /// Copy of a selected word stays the system's: the pasteboard gets that word, as text, one item. A test may not
    /// read what another app copied, so the word is pasted where a reader would paste it, into the app's own field,
    /// and read there. The pasteboard is not emptied first: its count of changes says that Copy wrote to it.
    func testCopyOfASelectedWord() {
        let app = launch(["-autoinput", "kommen", "-autoshortcut", "examples"])
        let row = firstRow(app)
        XCTAssertTrue(row.text.waitForExistence(timeout: 10))
        // The first word of the sentence, pressed in its middle. A press selects the word without the marks around it.
        let first = String(row.sentence.prefix { $0 != " " })
        let word = first.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        XCTAssertFalse(word.isEmpty, "the sentence begins with a word: \(row.sentence)")
        let width = (first as NSString).size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .body)]).width
        let changes = UIPasteboard.general.changeCount
        row.text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: width / 2, dy: 10)).press(forDuration: 1.0)
        let copy = app.menuItems["Copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "the system's menu comes up with Copy")
        copy.tap()
        XCTAssertTrue(app.menuItems["Copy"].waitForNonExistence(timeout: 5), "the menu goes")
        XCTAssertNotEqual(UIPasteboard.general.changeCount, changes, "Copy wrote to the pasteboard")
        XCTAssertEqual(UIPasteboard.general.numberOfItems, 1, "one item on the pasteboard")
        XCTAssertTrue(UIPasteboard.general.hasStrings, "and it is text")
        // Into the emptied word field, by the system's own Paste.
        app.buttons["Clear text"].tap()
        let field = app.textFields["wordField"]
        field.press(forDuration: 1.0)
        let paste = app.menuItems["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "the field offers Paste")
        paste.tap()
        XCTAssertEqual(field.value as? String, word, "the word that was selected")
    }

    /// How to ask for the removal of a quotation stands on "Licences and sources", with both ways to write.
    func testLicencesSayHowToAskForARemoval() {
        let app = launch(["-autosettings", "-autosettingslicenses"])
        XCTAssertTrue(app.navigationBars["Licences and sources"].waitForExistence(timeout: 20))
        func element(_ format: String, _ text: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: format, text)).firstMatch
        }
        let sentence = element("label BEGINSWITH %@", "To ask for the removal of a quotation")
        let notice = element("label == %@", "Legal notice"), issues = element("label == %@", "GitHub issues")
        // The page is a list, which makes its rows as they come into sight: it is moved until the links are there.
        for _ in 0..<14 where !(issues.exists && issues.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(sentence.exists, "the sentence")
        XCTAssertTrue(notice.exists, "the legal notice, where the address is")
        XCTAssertTrue(issues.exists, "and the public issues")
        XCTAssertFalse(element("label CONTAINS %@", "@").exists, "no address is written out in the app")
    }
}
