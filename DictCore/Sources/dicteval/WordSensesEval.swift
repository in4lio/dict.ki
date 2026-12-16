import DictCore
import Foundation
import FoundationModels

/// Measures how well the words of a sentence get their entry and meaning (`WordSenses`), run on the Mac by
/// `dicteval <dict.sqlite> <model> <lang> --word-senses <file.tsv>`.
///
/// One line of the file: the sentence, a tab, what is expected, and optionally a tab and a fixed translation.
/// Without a fixed translation the chosen model translates the sentence, as it does in the app; with the model
/// "none" only lines with a fixed translation are narrowed.
/// What is expected, separated by " | ":
///   rufe=anrufen           the word "rufe" is shown as the entry "anrufen"
///   See=der See            … with an article, the headword has to match, which tells "der See" from "die See"
///   morgen=morgen:завтра   … and with a meaning that contains "завтра"
///   Zug=der Zug:поезд/состав   … any of the fragments between slashes will do
///   Stelle=die Stelle:=место   … a fragment after "=" has to be the whole meaning
///   Ecke=die Ecke:~        … the meaning has to be left open, not narrowed to one
/// In a fixed translation the two characters \n stand for a line break. With `--strict` the tool ends with an error
/// when an entry is wrong or a meaning is narrowed wrongly, so a file of fixed translations works as a check.
///   -an                    the word "an" has no row of its own
enum WordSensesEval {
    struct Tally {
        var expected = 0
        var entryRight = 0
        var baselineEntryRight = 0
        /// The list the app showed until 16 December 2026: the search's own pick for every word, prefixes left apart.
        var oldListEntryRight = 0
        var meaningExpected = 0
        var meaningRight = 0
        var meaningWrong = 0
        var meaningOpen = 0
    }

    static func run(file: String, engine: DictEngine, lang: ExplainLang, model: (any LanguageModel)?, verbose: Bool) async -> Tally {
        var tally = Tally()
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else {
            print("cannot read \(file)")
            return tally
        }
        for line in text.components(separatedBy: .newlines) where !line.isEmpty && !line.hasPrefix("#") {
            let columns = line.components(separatedBy: "\t")
            guard columns.count >= 2 else { continue }
            let sentence = columns[0]
            var translation: String? = columns.count >= 3 && !columns[2].isEmpty ? columns[2].replacingOccurrences(of: "\\n", with: "\n") : nil
            if translation == nil, let model {
                let hits = engine.retriever.retrieve(sentence).wordHits
                do {
                    for try await snapshot in engine.answer(.phrase(sentence, wordHits: hits), lang: lang, model: model) { translation = snapshot }
                } catch {
                    print("  model error: \(error)")
                }
            }
            let rows = WordSenses.words(in: sentence, translation: translation, db: engine.db, lang: lang)
            let baseline = WordSenses.words(in: sentence, translation: nil, db: engine.db, lang: lang)
            let oldList = engine.retriever.retrieve(sentence).wordHits
            var notes: [String] = []
            for item in columns[1].components(separatedBy: " | ").map({ $0.trimmingCharacters(in: .whitespaces) }) where !item.isEmpty {
                tally.expected += 1
                if item.hasPrefix("-") {
                    let token = String(item.dropFirst())
                    let gone = !rows.contains { $0.token.lowercased() == token.lowercased() }
                    if gone { tally.entryRight += 1 } else { notes.append("row \"\(token)\" should be gone") }
                    if !baseline.contains(where: { $0.token.lowercased() == token.lowercased() }) { tally.baselineEntryRight += 1 }
                    if !oldList.contains(where: { $0.token == Norm.de(token) }) { tally.oldListEntryRight += 1 }
                    continue
                }
                // The first "=" parts the word from what is expected; later ones belong to exact fragments.
                guard let cut = item.firstIndex(of: "=") else { continue }
                let token = String(item[..<cut])
                let wanted = item[item.index(after: cut)...].split(separator: ":", maxSplits: 1).map(String.init)
                let lemma = wanted[0]
                let fragment = wanted.count > 1 ? wanted[1] : nil
                let row = rows.first { $0.token.lowercased() == token.lowercased() }
                func isWanted(_ e: Entry?) -> Bool { lemma.contains(" ") ? e?.headword == lemma : e?.lemma == lemma }
                if isWanted(row?.entry) { tally.entryRight += 1 } else { notes.append("\(token): entry \(row?.entry.headword ?? "none"), expected \(lemma)") }
                if isWanted(baseline.first(where: { $0.token.lowercased() == token.lowercased() })?.entry) { tally.baselineEntryRight += 1 }
                if isWanted(oldList.first(where: { $0.token == Norm.de(token) })?.entry) { tally.oldListEntryRight += 1 }
                if let fragment {
                    tally.meaningExpected += 1
                    func fits(_ meaning: String) -> Bool {
                        fragment.lowercased().components(separatedBy: "/").contains { part in
                            part.hasPrefix("=") ? meaning.lowercased() == part.dropFirst() : meaning.lowercased().contains(part)
                        }
                    }
                    if fragment == "~" {
                        if row?.narrowed == true {
                            tally.meaningWrong += 1
                            notes.append("\(token): narrowed to \"\(row?.meaning ?? "")\", expected to be left open")
                        } else {
                            tally.meaningRight += 1
                        }
                    } else if let row, row.narrowed {
                        if fits(row.meaning) {
                            tally.meaningRight += 1
                        } else {
                            tally.meaningWrong += 1
                            notes.append("\(token): narrowed to \"\(row.meaning)\", expected \"\(fragment)\"")
                        }
                    } else {
                        tally.meaningOpen += 1
                        if verbose { notes.append("\(token): not narrowed (\(row?.meaning ?? "no row"))") }
                    }
                }
            }
            if verbose || !notes.isEmpty {
                print(sentence)
                print("  translation: \(translation?.replacingOccurrences(of: "\n", with: " ") ?? "-")")
                print("  rows: " + rows.map { "\($0.token)→\($0.entry.headword): \($0.meaning)\($0.narrowed ? " *" : "")" }.joined(separator: " | "))
                for note in notes { print("  ! \(note)") }
            }
        }
        print("expected items: \(tally.expected); entry right: \(tally.entryRight) (the rules without a translation: \(tally.baselineEntryRight); the old list: \(tally.oldListEntryRight))")
        print("meanings expected: \(tally.meaningExpected); narrowed right: \(tally.meaningRight), narrowed wrong: \(tally.meaningWrong), left open: \(tally.meaningOpen)")
        return tally
    }
}
