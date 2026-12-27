import CryptoKit
import DictCore
import Foundation
import SQLite3
import zlib

/// The check behind `dicteval --check-sources`: the reader the app uses, on small samples, on small files written
/// here and on the real files. It follows `check_sources` of `dict-build/sources_index.py`, which stays the
/// authority. Two of its rules are checked by Python alone, when `dict-build/sources_sidecar.py` builds or checks the
/// file, and are not repeated here, as each takes the builder's own patterns:
///   - the end of a sentence (`end`, `ej`) is the one `sentence_end` finds in the sentence;
///   - a reference (`r`) is a cleaned one (`clean_reference`).
/// Texts are compared byte by byte, as Python compares them: a Swift string would take two spellings of "ä" for one.
enum SourcesCheck {
    /// The rules above, for the output of the check: what "all passed" does not cover.
    static let leftToPython = "the end of a sentence (end, ej) and the form of a reference (clean_reference) are checked "
        + "by dict-build/sources_sidecar.py alone"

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

        // The short meaning of the list. Invented meanings, built so that each rule decides one of them.
        let tail = " und so weiter und so fort bis zum Ende des langen Satzes"
        let cuts: [(String, String, String)] = [
            ("a meaning of 80 characters is whole", String(repeating: "wort ", count: 15) + "worte", String(repeating: "wort ", count: 15) + "worte"),
            ("a longer one ends after a whole word", String(repeating: "wort ", count: 17), String(repeating: "wort ", count: 11) + "wort…"),
            ("or after a whole definition that keeps half", "eine recht lange erste Bedeutung des Wortes; die zweite Bedeutung, die zu lang für die Zeile wird",
             "eine recht lange erste Bedeutung des Wortes…"),
            ("a bracket that closes near is shown to its end", "ein Wort mit einer Erklärung in der Mitte des Satzes (hier steht sie nun)" + tail,
             "ein Wort mit einer Erklärung in der Mitte des Satzes (hier steht sie nun)…"),
            ("before a bracket that closes far", "ein Wort mit einer Erklärung in der Mitte des Satzes (die aber viel zu lang wird" + tail + ") und mehr",
             "ein Wort mit einer Erklärung in der Mitte des Satzes…"),
            ("a bracket inside a bracket closes with it", "ein Wort mit einer Erklärung in der Mitte (hier [und da] steht sie nun)" + tail,
             "ein Wort mit einer Erklärung in der Mitte (hier [und da] steht sie nun)…"),
            ("a meaning that begins with a long bracket keeps it", "(eine Erklärung, die vor dem Wort steht und sehr lang wird, weil sie alles sagen will) Wort" + tail,
             "(eine Erklärung, die vor dem Wort steht und sehr lang wird, weil sie alles sagen will)…"),
            ("a bracket that never closes is cut as any text", "(eine Erklärung, die vor dem Wort steht und sehr lang wird, weil sie alles sagen will und nie endet",
             "(eine Erklärung, die vor dem Wort steht und sehr lang wird…"),
            ("a closing mark alone opens nothing", "a) ein Wort mit einer Erklärung in der Mitte des Satzes, die zu lang wird" + tail,
             "a) ein Wort mit einer Erklärung in der Mitte des Satzes, die…"),
        ]
        for (what, meaning, short) in cuts {
            expect(Meaning.short(meaning) == short, "a short meaning: \(what)" + (Meaning.short(meaning) == short ? "" : " (\(Meaning.short(meaning)))"))
        }
        expect(Meaning.short("  kurz ") == "kurz" && !Meaning.leavesOpen("a (b) c) [d]") && Meaning.leavesOpen("a (b [c)"),
               "a short meaning: blanks around it go, and an open bracket is seen")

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
        expect((try? SourcesDB.records(in: chunk(good), index: 0, chunkCount: 0)) == nil
               && (try? SourcesDB.records(in: chunk(good), index: 226, chunkCount: 226)) == nil
               && (try? SourcesDB.records(in: chunk(good), index: -1, chunkCount: 226)) == nil
               && (try? SourcesDB.records(in: Data(count: SourcesDB.largestChunk + 1), index: 0, chunkCount: 226)) == nil,
               "refused: no chunks at all, a chunk outside its count, bytes beyond the largest chunk")
    }

    // MARK: Small files

    /// The reader and this check on files written here: a small dictionary with its sources, which must pass whole,
    /// and then each of them damaged in one way, which must be refused, with the reason.
    static func fixtures(expect: (Bool, String) -> Void) {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("dicteval-sources-" + UUID().uuidString)
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            expect(false, "a folder for the small files")
            return
        }
        defer { try? fm.removeItem(at: folder) }
        func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

        // Three entries in two chunks: a verb with an example, a row of prepositions and an expression, the entry of
        // that expression, and a noun that shares the verb's chunk.
        let sentence = "Wir warten heute am Bahnhof auf den Bus."
        let item: [String: Any] = ["s": String(decoding: opening(Data(sentence.utf8)), as: UTF8.self),
                                   "h": String(digest(Data(sentence.utf8)).prefix(16)), "f": ["de"]]
        let verb: [String: Any] = ["w": "warten", "p": "verb", "pg": ["de": ["warten"]], "x": [item],
                                   "gv": [item.merging(["pt": "auf + Akkusativ"]) { $1 }], "xp": [["auf etwas warten", 2]]]
        let phrase: [String: Any] = ["w": "auf etwas warten", "p": "phrase", "pg": ["de": ["auf etwas warten"]]]
        let noun: [String: Any] = ["w": "Bahnhof", "p": "noun", "pg": ["de": ["Bahnhof"]]]
        func chunk(_ records: [String: Any]) -> Data {
            try! JSONSerialization.data(withJSONObject: ["v": 1, "e": records], options: [.sortedKeys])
        }
        let chunks = [chunk(["1": verb, "3": noun]), chunk(["2": phrase])]
        let release = "2026-12-26.2", builtAt = "2026-12-26T00:00:00Z"

        /// A dictionary as the builder makes it, with `change` applied to it.
        func dictionary(_ name: String, _ change: [(String, [Any])] = []) -> String {
            let made = write(path(name), [
                ("CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)", []),
                ("INSERT INTO meta VALUES ('release', ?), ('built_at', ?)", [release, builtAt]),
                ("CREATE TABLE entry (id INTEGER PRIMARY KEY, lemma TEXT NOT NULL, pos TEXT NOT NULL, gender TEXT, article TEXT, "
                 + "key_forms TEXT, freq_rank INTEGER, en TEXT, ru TEXT)", []),
                ("INSERT INTO entry (id, lemma, pos, en) VALUES (1, 'warten', 'verb', 'to wait'), "
                 + "(2, 'auf etwas warten', 'phrase', 'to wait for something'), (3, 'Bahnhof', 'noun', 'station')", []),
                ("CREATE TABLE example (entry_id INTEGER NOT NULL, ord INTEGER NOT NULL, de TEXT NOT NULL)", []),
                ("INSERT INTO example VALUES (1, 1, ?)", [sentence]),
                ("CREATE TABLE expression (entry_id INTEGER NOT NULL, ord INTEGER NOT NULL, de TEXT NOT NULL)", []),
                ("INSERT INTO expression VALUES (1, 1, 'auf etwas warten')", []),
                ("CREATE TABLE government (entry_id INTEGER NOT NULL, ord INTEGER NOT NULL, pattern TEXT NOT NULL, "
                 + "example_de TEXT, ai INTEGER NOT NULL DEFAULT 0)", []),
                ("INSERT INTO government VALUES (1, 1, 'auf + Akkusativ', ?, 0)", [sentence]),
            ] + change)
            if !made { expect(false, "written: \(name)") }
            return path(name)
        }

        /// The sources of a dictionary, as `dict-build/sources_sidecar.py` writes them, with `change` applied.
        func sources(_ name: String, of dictionary: String, chunks: [Data] = chunks, _ change: [(String, [Any])] = []) -> String {
            var files: [String: String] = [:]
            for (n, raw) in chunks.enumerated() { files[String(format: "%03d.json", n)] = digest(raw) }
            let manifest = try! JSONSerialization.data(withJSONObject: [
                "format": 1, "release": release, "chunks": chunks.count, "files": files,
                "db_sha256": digest(ofFile: dictionary) ?? "", "redactions": [String](),
                "counts": ["entries": 3, "examples": 1, "government": 1]] as [String: Any], options: [.sortedKeys])
            let size = (try? fm.attributesOfItem(atPath: dictionary)[.size] as? NSNumber)?.intValue ?? 0
            var statements: [(String, [Any])] = [
                ("CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)", []),
                ("CREATE TABLE chunk (id INTEGER PRIMARY KEY, uncompressed_size INTEGER NOT NULL, compressed_data BLOB NOT NULL)", []),
            ]
            let meta = ["format_version": "1", "compression_format": "zlib", "chunk_count": String(chunks.count),
                        "dictionary_release": release, "dictionary_sha256": digest(ofFile: dictionary) ?? "",
                        "dictionary_bytes": String(size), "dictionary_built_at": builtAt,
                        "source_manifest": String(decoding: manifest, as: UTF8.self), "source_manifest_sha256": digest(manifest)]
            for (key, value) in meta.sorted(by: { $0.key < $1.key }) { statements.append(("INSERT INTO meta VALUES (?, ?)", [key, value])) }
            for (n, raw) in chunks.enumerated() { statements.append(("INSERT INTO chunk VALUES (?, ?, ?)", [n, raw.count, pack(raw)])) }
            if !write(path(name), statements + change) { expect(false, "written: \(name)") }
            return path(name)
        }

        /// What the whole check says of a pair of files.
        func check(_ sources: String, _ dictionary: String) -> [(ok: Bool, what: String)] {
            var said: [(ok: Bool, what: String)] = []
            files(sources: sources, dictionary: dictionary) { said.append((ok: $0, what: $1)) }
            return said
        }
        func fails(_ said: [(ok: Bool, what: String)], with reason: String) -> Bool {
            said.contains { !$0.ok && $0.what.contains(reason) }
        }
        func open(_ sources: String, _ dictionary: String) -> SourcesDB? {
            (try? DictionaryDB(path: dictionary)).flatMap { try? SourcesDB(path: sources, dictionary: $0, dictionaryPath: dictionary) }
        }
        func reason(_ body: () throws -> Void) -> String {
            do { try body(); return "" } catch { return "\(error)" }
        }

        let dict = dictionary("dict.sqlite")
        let good = sources("good.sqlite", of: dict)
        let whole = check(good, dict)
        expect(whole.count == 9 && whole.allSatisfy(\.ok), "a small dictionary and its sources pass the whole check"
               + (whole.first { !$0.ok }.map { ": " + $0.what } ?? ""))
        let reader = open(good, dict), entry = (try? DictionaryDB(path: dict))?.entry(id: 1)
        let unknown = reader.map { reader in (try? reader.record(entryID: 4) == nil) ?? false } ?? false
        expect(entry != nil && (try? reader?.record(of: entry!))?.word == "warten" && unknown,
               "an entry gets its own record, an unknown number none")

        // An entry that is taken out of a release leaves its number free, so that the others keep theirs. Nothing
        // counts on the numbers running on: the entries beside the free one keep their records, it has none, the
        // dictionary counts its rows and not its highest number, and the whole check passes.
        let gapped = dictionary("gapped.sqlite", [("UPDATE entry SET id = 4 WHERE id = 3", [])])
        let gappedSources = sources("gapped-sources.sqlite", of: gapped, chunks: [chunk(["1": verb]), chunk(["2": phrase, "4": noun])])
        let gappedWhole = check(gappedSources, gapped)
        let gappedDB = try? DictionaryDB(path: gapped), gappedReader = open(gappedSources, gapped)
        let beside = [1, 2, 4].map { id in gappedDB?.entry(id: id).flatMap { entry in try? gappedReader?.record(of: entry) }?.word }
        let free = gappedDB?.entry(id: 3) == nil && (gappedReader.map { reader in (try? reader.record(entryID: 3) == nil) ?? false } ?? false)
        expect(gappedWhole.count == 9 && gappedWhole.allSatisfy(\.ok) && beside == ["warten", "auf etwas warten", "Bahnhof"] && free
               && gappedDB?.entryCount() == 3,
               "a number free between two entries is harmless: the entries beside it keep their records, it has none"
               + (gappedWhole.first { !$0.ok }.map { ": " + $0.what } ?? ""))

        // A dictionary built before a model wrote into the prepositions has no column for it: no row is a model's.
        let older = dictionary("older.sqlite", [("ALTER TABLE government DROP COLUMN ai", [])])
        expect(check(sources("older-sources.sqlite", of: older), older).allSatisfy(\.ok),
               "a table of prepositions without the model's column reads as one no model wrote in")

        // The record under an entry's number is another entry's. The file is whole and its manifest names its chunks,
        // so nothing but the comparison with the entry tells: the reader gives no record, and the check fails.
        let swapped = sources("swapped.sqlite", of: dict, chunks: [chunk(["1": noun, "3": verb]), chunks[1]])
        let other = open(swapped, dict)
        expect(other != nil && entry != nil && reason({ _ = try other?.record(of: entry!) }).contains("its record is of Bahnhof")
               && (try? other?.record(entryID: 1))?.word == "Bahnhof", "refused: the record of another entry under this entry's number")
        expect(fails(check(swapped, dict), with: "another word"), "the check fails on records under the numbers of other entries")

        // One chunk at a time, damaged. The first is the hardest to see: it unpacks, to the size it names, as JSON.
        let altered = Data(String(decoding: chunks[0], as: UTF8.self).replacingOccurrences(of: "Bahnhof auf", with: "Bahnhof aus").utf8)
        let damaged: [(String, String, [(String, [Any])])] = [
            ("a chunk that unpacks and is not the one the manifest names", "not the one the manifest names",
             [("UPDATE chunk SET compressed_data = ? WHERE id = 0", [pack(altered)])]),
            ("a chunk longer than the size it names", "does not unpack", [("UPDATE chunk SET uncompressed_size = uncompressed_size - 1 WHERE id = 0", [])]),
            ("a chunk shorter than the size it names", "does not unpack", [("UPDATE chunk SET uncompressed_size = uncompressed_size + 1 WHERE id = 0", [])]),
            ("bytes after the end of a packed chunk", "does not unpack", [("UPDATE chunk SET compressed_data = ? WHERE id = 0", [pack(chunks[0]) + Data([0])])]),
            ("a packed chunk cut short", "does not unpack", [("UPDATE chunk SET compressed_data = ? WHERE id = 0", [pack(chunks[0]).dropLast(4)])]),
            ("a size beyond the largest chunk", "not a chunk's sizes", [("UPDATE chunk SET uncompressed_size = ? WHERE id = 0", [SourcesDB.largestChunk + 1])]),
            ("a size of nothing", "not a chunk's sizes", [("UPDATE chunk SET uncompressed_size = 0 WHERE id = 0", [])]),
            ("packed bytes beyond the largest", "not a chunk's sizes", [("UPDATE chunk SET compressed_data = zeroblob(?) WHERE id = 0", [SourcesDB.largestPacked + 1])]),
            ("a chunk kept as text", "not a chunk's sizes", [("UPDATE chunk SET compressed_data = 'text' WHERE id = 0", [])]),
        ]
        for (what, why, change) in damaged {
            let file = sources("damaged.sqlite", of: dict, change)
            let db = open(file, dict)
            let said = reason { _ = try db?.chunk(0) }
            expect(db != nil && said.contains(why) && (try? db?.chunk(1)) == chunks[1] && fails(check(file, dict), with: why),
                   "refused: \(what)" + (said.contains(why) ? "" : " (\(said))"))
            try? fm.removeItem(atPath: file)
        }

        // A file that says of itself what no file of ours says, or that is another dictionary's: it does not open.
        let unopened: [(String, String, [(String, [Any])])] = [
            ("one more value in the file's description", "larger than one is", [("INSERT INTO meta VALUES ('extra', '1')", [])]),
            ("a description beyond the largest", "larger than one is",
             [("UPDATE meta SET value = ? WHERE key = 'dictionary_built_at'", [String(repeating: " ", count: SourcesDB.largestMeta + 1)])]),
            // The query stops with SQLite's own error, which must not read as the end of the rows.
            ("a value SQLite itself refuses to load", "too big",
             [("UPDATE meta SET value = ? WHERE key = 'dictionary_built_at'", [String(repeating: " ", count: SourcesDB.largestChunk + 1)])]),
            ("no chunks", "own description does not read", [("UPDATE meta SET value = '0' WHERE key = 'chunk_count'", [])]),
            ("more chunks than a release has", "own description does not read", [("UPDATE meta SET value = '10000' WHERE key = 'chunk_count'", [])]),
            ("a chunk missing", "not the 2 chunks", [("DELETE FROM chunk WHERE id = 1", [])]),
            ("a chunk too many", "not the 2 chunks", [("INSERT INTO chunk VALUES (2, 1, x'00')", [])]),
            ("another manifest under the same hash", "own description does not read",
             [("UPDATE meta SET value = value || ' ' WHERE key = 'source_manifest'", [])]),
            ("another format", "Unknown sources format", [("UPDATE meta SET value = '2' WHERE key = 'format_version'", [])]),
            ("a dictionary of another size", "this one has", [("UPDATE meta SET value = value + 1 WHERE key = 'dictionary_bytes'", [])]),
            ("a dictionary built at another time", "a dictionary built at",
             [("UPDATE meta SET value = '2026-12-27T00:00:00Z' WHERE key = 'dictionary_built_at'", [])]),
        ]
        for (what, why, change) in unopened {
            let file = sources("unopened.sqlite", of: dict, change)
            let said = check(file, dict)
            expect(open(file, dict) == nil && said.count == 1 && fails(said, with: why),
                   "refused: \(what)" + (fails(said, with: why) ? "" : " (\(said.first?.what ?? "nothing said"))"))
            try? fm.removeItem(atPath: file)
        }

        let renamed = dictionary("renamed.sqlite", [("UPDATE meta SET value = '2026-12-11' WHERE key = 'release'", [])])
        expect(open(good, renamed) == nil && fails(check(good, renamed), with: "the dictionary is of 2026-12-11"),
               "refused: the sources of another release than the dictionary's")

        // A dictionary that does not read is a failure of the check, not a dictionary without rows: a table that is
        // not there, and a row that stops the query half way.
        let lacking = dictionary("lacking.sqlite", [("DROP TABLE expression", [])])
        expect(fails(check(sources("lacking-sources.sqlite", of: lacking), lacking), with: "no such table: expression"),
               "the check fails when a query of the dictionary does not compile")
        let stopping = dictionary("stopping.sqlite", [
            ("ALTER TABLE example RENAME TO example_rows", []),
            ("INSERT INTO example_rows VALUES (9223372036854775807, 2, 'x')", []),   // abs() of the least number stops SQLite
            ("CREATE VIEW example AS SELECT abs(-entry_id - 1) - 1 AS entry_id, ord, de FROM example_rows", []),
        ])
        expect(fails(check(sources("stopping-sources.sqlite", of: stopping), stopping), with: "integer overflow"),
               "the check fails when a query of the dictionary stops before its last row")
    }

    /// Writes a SQLite file: each statement with its values, a whole number, a text or bytes.
    private static func write(_ path: String, _ statements: [(String, [Any])]) -> Bool {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return false
        }
        defer { sqlite3_close(db) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (sql, values) in statements {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(statement) }
            for (n, value) in values.enumerated() {
                switch value {
                case let number as Int: sqlite3_bind_int64(statement, Int32(n + 1), Int64(number))
                case let text as String: sqlite3_bind_text(statement, Int32(n + 1), text, -1, transient)
                case let bytes as Data:
                    _ = bytes.withUnsafeBytes { sqlite3_bind_blob64(statement, Int32(n + 1), $0.baseAddress, sqlite3_uint64($0.count), transient) }
                default: return false
                }
            }
            guard sqlite3_step(statement) == SQLITE_DONE else { return false }
        }
        return true
    }

    /// A chunk packed as the builder packs it.
    private static func pack(_ raw: Data) -> Data {
        var size = compressBound(uLong(raw.count))
        var packed = Data(count: Int(size))
        let status = packed.withUnsafeMutableBytes { out in
            raw.withUnsafeBytes { compress2(out.bindMemory(to: Bytef.self).baseAddress, &size, $0.bindMemory(to: Bytef.self).baseAddress, uLong(raw.count), 9) }
        }
        precondition(status == Z_OK)
        return packed.prefix(Int(size))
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
        // The entry the build links an expression of the same words to (`linked_entries`): among the entries of that
        // lemma, one with a translation before one without, then the more frequent, then the first.
        var best: [Data: (untranslated: Bool, rank: Int64, id: Int64)] = [:]
        var examples: [Int64: [Data]] = [:], expressions: [Int64: [Data]] = [:]
        var government: [Int64: [(pattern: Data, text: Data, model: Bool)]] = [:]
        var exampleRows = 0, governmentRows = 0
        do {
            try database.rows("SELECT id, lemma, pos, en, ru, freq_rank FROM entry ORDER BY id") { row in
                let id = row.int(0), lemma = row.bytes(1) ?? Data()
                pending[id] = (lemma, row.bytes(2) ?? Data())
                let rank = row.int(5)
                let score = ((row.bytes(3) ?? Data()).isEmpty && (row.bytes(4) ?? Data()).isEmpty, rank == 0 ? 1_000_000_000 : rank)
                if let old = best[lemma], !(score.0 == old.untranslated ? score.1 < old.rank : !score.0) { return }
                best[lemma] = (score.0, score.1, id)
            }
            try database.rows("SELECT entry_id, de FROM example ORDER BY entry_id, ord") { row in
                examples[row.int(0), default: []].append(row.bytes(1) ?? Data())
                exampleRows += 1
            }
            try database.rows("SELECT entry_id, de FROM expression ORDER BY entry_id, ord") { row in
                expressions[row.int(0), default: []].append(row.bytes(1) ?? Data())
            }
            // A dictionary built without the model's step has no column for what a model wrote: no row is a model's
            // then (`government_query` of the builder).
            var model = "0"
            try database.rows("SELECT 1 FROM pragma_table_info('government') WHERE name = 'ai'") { _ in model = "ai" }
            try database.rows("SELECT entry_id, pattern, example_de, \(model) FROM government ORDER BY entry_id, ord") { row in
                government[row.int(0), default: []].append((row.bytes(1) ?? Data(), row.bytes(2) ?? Data(), row.int(3) == 1))
                governmentRows += 1
            }
        } catch {
            // Rows that could not be read are not rows that are not there: nothing below would mean anything.
            expect(false, "the dictionary reads to its last row: \(error)")
            return
        }
        let linked = best.filter { !$0.value.untranslated }.mapValues(\.id)
        let entryCount = pending.count
        // The numbers of a release need not run on: an entry taken out leaves its number free.
        let highest = pending.keys.max() ?? 0
        let numbered = highest == entryCount ? "" : ", numbered up to \(highest)"

        var problems = Problems()
        var seen = (examples: 0, government: 0)
        // The meanings as the list shows them: how many are cut, and how many of those get a bracket nothing closes.
        var senses = (all: 0, cut: 0, opened: 0, storedOpen: 0, longest: 0)
        var firstOpened = ""
        for index in 0..<info.chunkCount {
            let name = String(format: "%03d.json", index)
            let records: [Int64: SourceRecord]
            do {
                // The reader itself holds the chunk to the SHA-256 the manifest names for it.
                records = try SourcesDB.records(in: try sources.chunk(index), index: index, chunkCount: info.chunkCount)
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
                for (n, item) in (record.examples + record.government).enumerated() {
                    guard let sense = item.sense else { continue }
                    let short = Meaning.short(sense)
                    senses.all += 1
                    senses.cut += short == sense ? 0 : 1
                    senses.longest = max(senses.longest, short.count)
                    guard Meaning.leavesOpen(short) else { continue }
                    if Meaning.leavesOpen(sense) { senses.storedOpen += 1 } else {
                        senses.opened += 1
                        if firstOpened.isEmpty { firstOpened = " (first: \(place), sentence \(n + 1))" }
                    }
                }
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
                // Every expression whose words are the lemma of an entry with a translation links to the entry that
                // rule chooses, in their order. This holds the links to the build's choice of an entry. It does not
                // say where the translation beside an expression on the card comes from.
                let wanted = (expressions[id] ?? []).compactMap { text in linked[text].map { (text, $0) } }
                if wanted.count != record.expressions.count
                    || !zip(wanted, record.expressions).allSatisfy({ same($1.text, $0.0) && $1.entryID == $0.1 }) {
                    problems.add(.expressions, "\(place): expressions not linked to the entries of the same words that the build chooses")
                }
            }
        }
        if let first = pending.keys.min() { problems.add(.entries, "\(pending.count) entries have no record, first id \(first)") }
        if seen.examples != exampleRows { problems.add(.examples, "the dictionary has examples of no entry") }
        if seen.government != governmentRows { problems.add(.government, "the dictionary has rows of prepositions of no entry") }

        expect(problems.none(.chunks), "every chunk unpacks to the file the manifest names, and every record reads: \(info.chunkCount) chunks" + problems.first(.chunks))
        expect(problems.none(.entries), "every entry of the dictionary has its record, under its word and part of speech: \(entryCount)\(numbered)" + problems.first(.entries))
        expect(problems.none(.examples), "the examples are the dictionary's, by order, hash and opening: \(seen.examples)" + problems.first(.examples))
        expect(problems.none(.government), "the rows of prepositions and cases are the dictionary's, by order, pattern, hash and who wrote them: \(seen.government)"
               + problems.first(.government))
        expect(problems.none(.expressions), "the expressions link to the entries of the same words that the build chooses" + problems.first(.expressions))
        expect(senses.opened == 0, "no meaning is cut inside a bracket that closes: \(senses.all) meanings, \(senses.cut) shown short, the longest "
               + "\(senses.longest) characters, \(senses.storedOpen) whose bracket the index itself cut" + firstOpened)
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

        struct Failure: Error, CustomStringConvertible { let description: String }

        /// Every row of a query. One that does not compile, or that stops before its last row, is an error.
        func rows(_ sql: String, _ each: (Row) -> Void) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw Failure(description: String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(statement) }
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                each(Row(statement: statement))
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw Failure(description: String(cString: sqlite3_errmsg(db))) }
        }
    }
}
