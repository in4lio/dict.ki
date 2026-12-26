import CryptoKit
import DictCore
import Foundation
import SQLite3

/// The check behind `dicteval --check-sources`: the reader the app uses, on small samples and on the real files.
/// It follows `check_sources` of `dict-build/sources_index.py`, which stays the authority. One of its rules is left to
/// it: that the end of a sentence (`end`, `ej`) is as the sentence has it, which takes the builder's own patterns.
/// Texts are compared byte by byte, as Python compares them: a Swift string would take two spellings of "ä" for one.
enum SourcesCheck {
    // MARK: Samples

    /// What a chunk and a record must look like, on the cases `dict-build/test_sources.py` holds the Python check to.
    static func samples(expect: (Bool, String) -> Void) {
        let zeros = String(repeating: "0", count: 16)
        let sentence: [String: Any] = ["s": "Wir warten.", "h": zeros, "f": ["de"]]
        let good: [String: Any] = ["w": "warten", "p": "verb", "pg": ["de": ["warten"]], "x": [sentence], "gv": [["pt": "auf + A"]]]
        func chunk(_ record: [String: Any], id: String = "1", version: Any = 1) -> Data {
            try! JSONSerialization.data(withJSONObject: ["v": version, "e": [id: record]])
        }
        func read(_ record: [String: Any]) -> SourceRecord? {
            (try? SourcesDB.records(in: chunk(record), index: 0, chunkCount: 226))?[1]
        }
        func changed(_ change: [String: Any]) -> SourceRecord? { read(good.merging(change) { $1 }) }
        func example(_ change: [String: Any]) -> SourceRecord.Item? { changed(["x": [sentence.merging(change) { $1 }]])?.examples.first }

        let plain = read(good)
        expect(plain?.word == "warten" && plain?.pos == "verb" && plain?.examples.first?.opening == "Wir warten."
               && plain?.examples.first?.sites == ["de"] && plain?.government.first?.pattern == "auf + A"
               && plain?.government.first?.opening == nil, "a record reads: its word, an example, a pattern without an example")
        let links = changed(["xp": [["auf etwas warten", 7]]])?.expressions
        expect(links?.count == 1 && links?.first?.text == "auf etwas warten" && links?.first?.entryID == 7,
               "an expression links to an entry by its number")
        let pages = changed(["pg": ["de": ["frei Haus"], "en": ["Maß", "was?"]], "x": []])?.pages ?? []
        expect(pages.map(\.site) == ["de", "en", "en"]
               && pages.first?.url?.absoluteString == "https://de.wiktionary.org/wiki/frei_Haus"
               && pages.first?.historyURL?.absoluteString == "https://de.wiktionary.org/w/index.php?title=frei_Haus&action=history"
               && pages.dropFirst().first?.url?.absoluteString == "https://en.wiktionary.org/wiki/Ma%C3%9F#German"
               && pages.last?.historyURL?.absoluteString == "https://en.wiktionary.org/w/index.php?title=was%3F&action=history",
               "a page gives the addresses of the page and of its history, the title escaped")
        let quoted = example(["s": "„Wartet hier auf mich!“ (Anna Beispiel…", "end": "vor ihrer Abreise)", "ej": 1])
        expect(quoted?.sentence == "„Wartet hier auf mich!“ (Anna Beispiel vor ihrer Abreise)" && quoted?.separateEnd == nil,
               "an end that follows the opening completes the sentence")
        let apart = example(["s": "„Mitunter muss man warten, und mitunter…", "end": "(Anna Beispiel, Sprüche)"])
        expect(apart?.sentence == "„Mitunter muss man warten, und mitunter…" && apart?.separateEnd == "(Anna Beispiel, Sprüche)",
               "an end with words left out before it stands apart from the opening")
        expect(example(["r": "Anna Beispiel: Die Reise.", "g": "warten"])?.reference == "Anna Beispiel: Die Reise.",
               "a reference and a sense read")
        let written = changed(["gv": [["pt": "auf + A", "s": "Wir warten.", "h": zeros, "ai": 1]]])?.government.first
        expect(written?.model == true && written?.sites == [] && written?.pattern == "auf + A", "a sentence a model wrote says so")
        let removed = changed(["x": [["removed": 1, "h": zeros]], "gv": [["removed": 1, "h": zeros]]])
        expect(removed?.examples.first?.removed == true && removed?.government.first?.removed == true
               && removed?.examples.first?.opening == nil, "a removed sentence keeps its hash alone")

        let refused: [(String, [String: Any])] = [
            ("the Wiktionaries of a sentence not in a list", ["x": [sentence.merging(["f": "de"]) { $1 }]]),
            ("a Wiktionary without its pages", ["x": [sentence.merging(["f": ["en"]]) { $1 }]]),
            ("a Wiktionary named twice", ["x": [sentence.merging(["f": ["de", "de"]]) { $1 }]]),
            ("no Wiktionary at all", ["x": [["s": "Wir warten.", "h": zeros]]]),
            ("a flag written as true", ["x": [sentence.merging(["end": "(Anna Beispiel)", "ej": true]) { $1 }]]),
            ("a joined end without an end", ["x": [sentence.merging(["ej": 1]) { $1 }]]),
            ("an end beside a reference", ["x": [sentence.merging(["end": "(Anna Beispiel)", "r": "Ein Buch"]) { $1 }]]),
            ("a model's sentence with a Wiktionary", ["x": [sentence.merging(["ai": 1]) { $1 }]]),
            ("a sense longer than the index keeps", ["x": [sentence.merging(["g": String(repeating: "a", count: 121)]) { $1 }]]),
            ("a blank reference", ["x": [sentence.merging(["r": " "]) { $1 }]]),
            ("a hash of another length", ["x": [sentence.merging(["h": "00"]) { $1 }]]),
            ("an unknown key of a sentence", ["x": [sentence.merging(["pt": "auf + A"]) { $1 }]]),
            ("a row of a preposition without a hash", ["gv": [["pt": "auf + A", "s": "Wir."]]]),
            ("a row of a preposition without its pattern", ["gv": [sentence]]),
            ("a link that is no pair", ["xp": ["gut"]]),
            ("a link to entry 0", ["xp": [["gut", 0]]]),
            ("a link to entry true", ["xp": [["gut", true]]]),
            ("a removal written as true", ["x": [["removed": true, "h": zeros]]]),
            ("a removal that keeps its sentence", ["x": [["removed": 1, "h": zeros, "s": "Wir."]]]),
            ("a blank word", ["w": " "]),
            ("no pages", ["pg": [String: Any]()]),
            ("pages of a Wiktionary the app does not know", ["pg": ["de": ["warten"], "fr": ["warten"]]]),
            ("an unknown key of a record", ["note": "x"]),
        ]
        for (what, change) in refused { expect(changed(change) == nil, "refused: \(what)") }

        func records(_ data: Data, index: Int = 0) -> [Int64: SourceRecord]? { try? SourcesDB.records(in: data, index: index, chunkCount: 226) }
        expect(records(chunk(good)) != nil && records(chunk(good), index: 1) == nil, "refused: an entry in a chunk that is not its own")
        expect(records(chunk(good, id: String(1 + 226 * 500_000))) == nil && records(chunk(good, id: "01")) == nil,
               "refused: a number of nine digits, or with a zero before it")
        expect(records(chunk(good, version: true)) == nil && records(chunk(good, version: 2)) == nil, "refused: another version, or true for 1")
        let text = String(data: chunk(good), encoding: .utf8)!
        expect(records(text.data(using: .utf16)!) == nil && records(Data(text.dropLast().utf8)) == nil, "refused: UTF-16, or JSON cut short")
    }

    // MARK: The real files

    static func files(sources path: String, dictionary dictionaryPath: String, expect: (Bool, String) -> Void) {
        let sources: SourcesDB
        do {
            sources = try SourcesDB(path: path, dictionary: try DictionaryDB(path: dictionaryPath), dictionaryPath: dictionaryPath)
        } catch {
            expect(false, "the app opens the sources file for this dictionary: \(error)")
            return
        }
        let info = sources.info
        expect(true, "the app opens the sources file for this dictionary: release \(info.release), \(info.chunkCount) chunks")
        expect(digest(ofFile: dictionaryPath) == info.dictionarySHA256, "the dictionary is the file whose SHA-256 the sources name")

        guard let database = Database(dictionaryPath) else {
            expect(false, "the dictionary opens")
            return
        }
        var pending: [Int64: (lemma: Data, pos: Data)] = [:]
        // The entry whose translation an expression of the same words shows (`linked_entries`): one with a translation
        // before one without, then the more frequent, then the first.
        var best: [Data: (untranslated: Bool, rank: Int64, id: Int64)] = [:]
        database.rows("SELECT id, lemma, pos, en, ru, freq_rank FROM entry ORDER BY id") { row in
            let id = row.int(0), lemma = row.bytes(1) ?? Data()
            pending[id] = (lemma, row.bytes(2) ?? Data())
            let rank = row.int(5)
            let score = ((row.bytes(3) ?? Data()).isEmpty && (row.bytes(4) ?? Data()).isEmpty, rank == 0 ? 1_000_000_000 : rank)
            if let old = best[lemma], !(score.0 == old.untranslated ? score.1 < old.rank : !score.0) { return }
            best[lemma] = (score.0, score.1, id)
        }
        let linked = best.filter { !$0.value.untranslated }.mapValues(\.id)
        let entryCount = pending.count
        var examples: [Int64: [Data]] = [:], expressions: [Int64: [Data]] = [:]
        var government: [Int64: [(pattern: Data, text: Data, model: Bool)]] = [:]
        var exampleRows = 0, governmentRows = 0
        database.rows("SELECT entry_id, de FROM example ORDER BY entry_id, ord") { row in
            examples[row.int(0), default: []].append(row.bytes(1) ?? Data())
            exampleRows += 1
        }
        database.rows("SELECT entry_id, de FROM expression ORDER BY entry_id, ord") { row in
            expressions[row.int(0), default: []].append(row.bytes(1) ?? Data())
        }
        database.rows("SELECT entry_id, pattern, example_de, ai FROM government ORDER BY entry_id, ord") { row in
            government[row.int(0), default: []].append((row.bytes(1) ?? Data(), row.bytes(2) ?? Data(), row.int(3) == 1))
            governmentRows += 1
        }

        var problems = Problems()
        var seen = (examples: 0, government: 0)
        for index in 0..<info.chunkCount {
            let name = String(format: "%03d.json", index)
            let records: [Int64: SourceRecord]
            do {
                let raw = try sources.chunk(index)
                if digest(raw) != info.files[name] { problems.add(.chunks, "\(name) is not the file the manifest names") }
                records = try SourcesDB.records(in: raw, index: index, chunkCount: info.chunkCount)
            } catch {
                problems.add(.chunks, "\(name): \(error)")
                continue
            }
            for (id, record) in records {
                let place = "entry \(id)"
                guard let entry = pending.removeValue(forKey: id), same(record.word, entry.lemma), same(record.pos, entry.pos) else {
                    problems.add(.entries, "\(place): not an entry of the dictionary, or another word")
                    continue
                }
                let texts = examples[id] ?? []
                if texts.count != record.examples.count {
                    problems.add(.examples, "\(place): \(record.examples.count) examples, the dictionary has \(texts.count)")
                } else {
                    for (n, text) in texts.enumerated() {
                        if let problem = sentenceProblem(record.examples[n], text, model: false) { problems.add(.examples, "\(place) example \(n + 1): \(problem)") }
                    }
                }
                seen.examples += texts.count
                let rows = government[id] ?? []
                if rows.count != record.government.count {
                    problems.add(.government, "\(place): \(record.government.count) rows of prepositions, the dictionary has \(rows.count)")
                } else {
                    for (n, row) in rows.enumerated() {
                        let item = record.government[n]
                        if !same(item.pattern, row.pattern) {
                            problems.add(.government, "\(place) government \(n + 1): unexpected pattern")
                        } else if row.text.isEmpty {
                            if item.opening != nil || item.hash != nil { problems.add(.government, "\(place) government \(n + 1): an example the dictionary does not have") }
                        } else if let problem = sentenceProblem(item, row.text, model: row.model) {
                            problems.add(.government, "\(place) government \(n + 1): \(problem)")
                        }
                    }
                }
                seen.government += rows.count
                // Every expression whose words are an entry with a translation links to it, in their order.
                let wanted = (expressions[id] ?? []).compactMap { text in linked[text].map { (text, $0) } }
                if wanted.count != record.expressions.count
                    || !zip(wanted, record.expressions).allSatisfy({ same($1.text, $0.0) && $1.entryID == $0.1 }) {
                    problems.add(.expressions, "\(place): expressions not linked to the entries whose translations they show")
                }
            }
        }
        if let first = pending.keys.min() { problems.add(.entries, "\(pending.count) entries have no record, first id \(first)") }
        if seen.examples != exampleRows { problems.add(.examples, "the dictionary has examples of no entry") }
        if seen.government != governmentRows { problems.add(.government, "the dictionary has rows of prepositions of no entry") }

        expect(problems.none(.chunks), "every chunk unpacks to the file the manifest names, and every record reads: \(info.chunkCount) chunks" + problems.first(.chunks))
        expect(problems.none(.entries), "every entry of the dictionary has its record, under its word and part of speech: \(entryCount)" + problems.first(.entries))
        expect(problems.none(.examples), "the examples are the dictionary's, by order, hash and opening: \(seen.examples)" + problems.first(.examples))
        expect(problems.none(.government), "the rows of prepositions and cases are the dictionary's, by order, pattern, hash and who wrote them: \(seen.government)"
               + problems.first(.government))
        expect(problems.none(.expressions), "the expressions link to the entries whose translations they show" + problems.first(.expressions))
        expect((entryCount, seen.examples, seen.government) == (info.entries, info.examples, info.government),
               "the counts are the manifest's: \(info.entries) entries, \(info.examples) examples, \(info.government) rows of prepositions")
    }

    /// What `check_sentence` requires of a sentence, but for its end.
    private static func sentenceProblem(_ item: SourceRecord.Item, _ text: Data, model: Bool) -> String? {
        if item.removed { return "removed from the index, and the dictionary still holds it" }
        if item.model != model { return "incorrect model attribution" }
        guard let opening = item.opening, let hash = item.hash else { return "no sentence" }
        if hash != digest(text).prefix(16) { return "sentence hash differs" }
        return same(opening, Self.opening(text)) ? nil : "opening does not match"
    }

    /// The first six words of a sentence and "…", or all of a shorter one: `opening` of the builder.
    private static func opening(_ text: Data) -> Data {
        var spaces = 0
        for (offset, byte) in text.enumerated() where byte == 0x20 {
            spaces += 1
            if spaces == 6 { return text.prefix(offset) + Data("…".utf8) }
        }
        return text
    }

    private static func same(_ text: String?, _ bytes: Data) -> Bool { text.map { $0.utf8.elementsEqual(bytes) } ?? false }

    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private static func digest(ofFile path: String) -> String? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        var hasher = SHA256()
        while let block = try? file.read(upToCount: 1 << 20), !block.isEmpty { hasher.update(data: block) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// What went wrong, by kind: the count, and the first few to print.
    private struct Problems {
        enum Kind { case chunks, entries, examples, government, expressions }
        private var found: [Kind: (count: Int, first: [String])] = [:]

        mutating func add(_ kind: Kind, _ what: String) {
            var entry = found[kind] ?? (0, [])
            entry.count += 1
            if entry.first.count < 5 { entry.first.append(what) }
            found[kind] = entry
        }

        func none(_ kind: Kind) -> Bool { found[kind] == nil }

        func first(_ kind: Kind) -> String {
            guard let entry = found[kind] else { return "" }
            return "\n     \(entry.count) problems: " + entry.first.joined(separator: "; ")
        }
    }

    /// The dictionary read as bytes, without what `DictionaryDB` makes of a text for the app.
    private final class Database {
        struct Row {
            let statement: OpaquePointer
            func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
            func bytes(_ column: Int32) -> Data? {
                sqlite3_column_blob(statement, column).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, column))) }
            }
        }

        private var db: OpaquePointer?

        init?(_ path: String) {
            let uri = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + "?immutable=1"
            guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
                sqlite3_close(db)
                return nil
            }
        }

        deinit { sqlite3_close(db) }

        func rows(_ sql: String, _ each: (Row) -> Void) {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW { each(Row(statement: statement)) }
        }
    }
}
