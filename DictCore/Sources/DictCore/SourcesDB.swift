import CryptoKit
import Foundation
import SQLite3
import zlib

/// Where one entry of the dictionary comes from, as the sources index of its release says: the Wiktionary pages it is
/// made of and, for every example, the Wiktionary it was taken from, the sense it illustrates there and the reference
/// of a quotation. The format is the one `dict-build/sources_index.py` writes and checks (`check_record_shape`);
/// `SourcesDB` holds a record to the same rules before it gives one out.
public struct SourceRecord: Sendable, Hashable {
    public struct Page: Sendable, Hashable {
        /// The Wiktionary: "de", "en" or "ru".
        public let site: String
        public let title: String

        /// The page, at its German section on the English Wiktionary.
        public var url: URL? {
            URL(string: "https://\(site).wiktionary.org/wiki/\(Self.encoded(title))" + (site == "en" ? "#German" : ""))
        }

        /// The page's history, which lists its authors.
        public var historyURL: URL? {
            URL(string: "https://\(site).wiktionary.org/w/index.php?title=\(Self.encoded(title))&action=history")
        }

        /// A title as part of an address: everything but ASCII letters, digits and - _ . ! ~ * ' ( ) is escaped.
        static func encoded(_ title: String) -> String {
            let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
            return title.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: plain) ?? ""
        }
    }

    /// One example of the entry, or one row of its prepositions and cases.
    public struct Item: Sendable, Hashable {
        /// The preposition and case of a row of "Prepositions and cases"; nil for an example.
        public var pattern: String?
        /// The first six words of the sentence. nil for a pattern without an example and for a removed sentence.
        public var opening: String?
        /// The first 16 hex digits of the SHA-256 of the sentence.
        public var hash: String?
        /// The Wiktionaries the sentence was taken from. Empty for what a model wrote.
        public var sites: [String] = []
        /// The sense the sentence illustrates in its source, in the source's language.
        public var sense: String?
        /// The reference of a quotation, as Wiktionary gives it.
        public var reference: String?
        /// The end of the sentence, a piece of it exactly as written, kept where there is no reference: it often
        /// names the author or the work. It is never shown as a source: the index does not decide that it names one.
        public var end: String?
        /// The end follows the opening with nothing left out, and holds only what the opening does not show.
        public var endJoined = false
        /// A language model wrote the sentence when the dictionary was built.
        public var model = false
        /// Removed at the request of its rights holder: only the hash stays.
        public var removed = false

        /// What to show of the sentence: the opening, or the whole sentence where the end completes it.
        public var sentence: String? {
            guard let opening else { return nil }
            guard let end, endJoined else { return opening }
            return (opening.hasSuffix("…") ? String(opening.dropLast()) : opening) + " " + end
        }

        /// The end to show apart from the opening, as the end of the example.
        public var separateEnd: String? { endJoined ? nil : end }
    }

    /// An expression of the entry that has a dictionary entry of its own, of the same words: that entry's sources say
    /// where it comes from.
    public struct Expression: Sendable, Hashable {
        public let text: String
        public let entryID: Int64
    }

    public let word: String
    public let pos: String
    /// In the order of the Wiktionaries: German, English, Russian.
    public let pages: [Page]
    /// In the order of the card.
    public let examples: [Item]
    public let government: [Item]
    public let expressions: [Expression]
}

/// The meaning an example stands under, as the list of sources shows it: short. The whole definition is a tap away,
/// on the Wiktionary page, and four grey lines of it stood between a sentence and its neighbours.
public enum Meaning {
    /// A meaning up to this long is shown whole: about three lines of the footnote with the Wiktionary's name before it.
    public static let whole = 80
    /// Where a longer meaning is cut: about two of those lines.
    public static let longest = 60
    /// The mark that closes what each bracket opens.
    private static let closing: [Character: Character] = ["(": ")", "[": "]"]

    /// The text whole when it is short. A longer one ends after its last whole word within the limit, or after its
    /// last whole definition there when that keeps at least half. A cut never falls inside a bracket that closes
    /// later: the text runs on to the closing mark when that is near, and ends before the bracket otherwise.
    public static func short(_ meaning: String) -> String {
        let text = meaning.trimmingCharacters(in: .whitespaces)
        guard text.count > whole else { return text }
        // One character more: a word that ends exactly at the limit is whole.
        var kept = text.prefix(longest + 1)
        kept = kept.lastIndex(of: " ").map { kept[..<$0] } ?? kept.prefix(longest)
        if let stop = kept.lastIndex(of: ";"), kept[..<stop].count >= longest / 2 { kept = kept[..<stop] }
        if let open = unclosed(kept) {
            let close = end(ofBracketAt: open, in: text)
            let before = trimmed(text[..<open])
            if let close, text[...close].count <= whole {
                kept = text[...close]
            } else if !before.isEmpty {
                kept = before
            } else if let close {
                // The meaning begins with the bracket: nothing stands before it, so it is shown to its end.
                kept = text[...close]
            }
        }
        kept = trimmed(kept)
        return kept.endIndex == text.endIndex ? text : kept + "…"
    }

    /// A meaning is shown with a bracket that nothing closes.
    public static func leavesOpen(_ text: String) -> Bool { unclosed(text[...]) != nil }

    /// The first bracket of the text that is still open at its end.
    private static func unclosed(_ text: Substring) -> String.Index? {
        var open: [(at: String.Index, close: Character)] = []
        for index in text.indices {
            if let close = closing[text[index]] { open.append((index, close)) } else if text[index] == open.last?.close { open.removeLast() }
        }
        return open.first?.at
    }

    /// Where the bracket that opens at `start` closes, with every bracket inside it closed too.
    private static func end(ofBracketAt start: String.Index, in text: String) -> String.Index? {
        var open: [Character] = []
        for index in text[start...].indices {
            if let close = closing[text[index]] {
                open.append(close)
            } else if text[index] == open.last {
                open.removeLast()
                if open.isEmpty { return index }
            }
        }
        return nil
    }

    private static func trimmed(_ text: Substring) -> Substring {
        var text = text
        while let last = text.last, " ,;:–—-([/…".contains(last) { text = text.dropLast() }
        return text
    }
}

/// Which row of the dictionary a row on screen shows: the entry, the section, and the row's place in the dictionary's
/// own order, from 0. The sources index lists the rows in that order, so this finds a row's sources whatever the
/// screen did with the row since.
public struct SourceRow: Sendable, Hashable {
    public enum Section: String, Sendable { case example = "x", government = "gv", expression = "xp" }
    public let entryID: Int64
    public let section: Section
    public let ordinal: Int

    public init(entryID: Int64, section: Section, ordinal: Int) {
        self.entryID = entryID
        self.section = section
        self.ordinal = ordinal
    }
}

public enum SourcesError: Error, CustomStringConvertible {
    case cannotOpen(String)
    /// A file in a format this app does not read.
    case format(String)
    /// The sources of another dictionary than the one loaded.
    case otherDictionary(String)
    /// A chunk or a record that does not read as the format says.
    case damaged(String)

    public var description: String {
        switch self {
        case .cannotOpen(let m): return "Cannot open the sources: \(m)"
        case .format(let m): return "Unknown sources format: \(m)"
        case .otherDictionary(let m): return "Not the sources of this dictionary: \(m)"
        case .damaged(let m): return "Damaged sources: \(m)"
        }
    }
}

/// Read-only access to `dict-sources.sqlite`, the sources index of the dictionary's release as the app carries it:
/// each chunk of the published archive, its JSON bytes compressed with zlib, one row a chunk
/// (`dict-build/sources_sidecar.py`). An entry is read from the chunk `(id - 1) % chunk count`. All calls are serialised.
///
/// The file is read as one that may be damaged or not ours: sizes are checked before a value is taken, every chunk is
/// held to the SHA-256 the manifest names for it, and a record is shown only for the entry it names (`record(of:)`).
public final class SourcesDB: @unchecked Sendable {
    public static let format = 1
    /// What the app reads and no more; the builder refuses a file beyond these (`dict-build/sources_sidecar.py` has
    /// the same numbers). A chunk of release 2026-12-11 is at most 0.44 MB of JSON and 0.15 MB packed, its manifest
    /// 18 kB. A size beyond them is a damaged file, not memory to ask for.
    public static let largestChunk = 4 << 20
    public static let largestPacked = 2 << 20
    public static let largestMeta = 1 << 20
    public static let chunkCounts = 1...9999
    /// The values the file says of itself, by their keys in `meta`.
    private static let metaKeys = 9

    public struct Info: Sendable {
        public let release: String
        public let dictionarySHA256: String
        public let dictionaryBytes: Int64
        public let dictionaryBuiltAt: String
        public let manifestSHA256: String
        /// The manifest of the published archive, byte for byte. It names every chunk by its SHA-256.
        public let manifest: Data
        public let chunkCount: Int
        /// From the manifest: the SHA-256 of each chunk by its file name ("000.json"), and the rows it counts.
        public let files: [String: String]
        public let entries: Int
        public let examples: Int
        public let government: Int
    }

    public let info: Info
    private var db: OpaquePointer?
    private let lock = NSLock()

    /// Opens the file and reads what it says of itself. Nothing here compares it with a dictionary.
    public init(path: String) throws {
        let uri = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + "?immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(db)
            throw SourcesError.cannotOpen(message)
        }
        // No value longer than a chunk is ever loaded, whatever the file holds; nothing in its schema is trusted.
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(Self.largestChunk))
        sqlite3_exec(db, "PRAGMA trusted_schema = OFF; PRAGMA cell_size_check = ON; PRAGMA mmap_size = 0", nil, nil, nil)
        do { info = try Self.readInfo(db) } catch { sqlite3_close(db); throw error }
    }

    /// Opens the file for a dictionary that is loaded, and refuses one that belongs to another: credits of another
    /// release must never be shown. The dictionary's SHA-256 is in the file, but hashing some 350 MB at every start
    /// costs too much, so three cheap facts stand in for it: the release the dictionary names, its size and its build
    /// time, which the builder read from the very file it hashed. The archive for the App Store compares the hash.
    public convenience init(path: String, dictionary: DictionaryDB, dictionaryPath: String) throws {
        try self.init(path: path)
        guard let release = dictionary.release, release == info.release else {
            throw SourcesError.otherDictionary("release \(info.release), the dictionary is of \(dictionary.release ?? "none")")
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: dictionaryPath)[.size] as? NSNumber)?.int64Value
        guard size == info.dictionaryBytes else {
            throw SourcesError.otherDictionary("a dictionary of \(info.dictionaryBytes) bytes, this one has \(size.map(String.init) ?? "?")")
        }
        guard (dictionary.meta("built_at") ?? "") == info.dictionaryBuiltAt else {
            throw SourcesError.otherDictionary("a dictionary built at \(info.dictionaryBuiltAt)")
        }
    }

    deinit { sqlite3_close(db) }

    /// Runs a query to its end and gives each row to `row`. A query that does not compile, or that stops for another
    /// reason than the end of its rows, is an error: a damaged page must not read as "no more rows".
    private static func each(_ db: OpaquePointer?, _ sql: String, bind: Int64? = nil,
                             _ row: (OpaquePointer) throws -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SourcesError.damaged(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        if let bind { sqlite3_bind_int64(stmt, 1, bind) }
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            try row(stmt)
            status = sqlite3_step(stmt)
        }
        guard status == SQLITE_DONE else { throw SourcesError.damaged(String(cString: sqlite3_errmsg(db))) }
    }

    private static func readInfo(_ db: OpaquePointer?) throws -> Info {
        // How much `meta` holds, before any of it is taken.
        var sizes: [Int64] = []
        try each(db, "SELECT count(*), ifnull(max(length(CAST(key AS BLOB)) + length(CAST(value AS BLOB))), 0) FROM meta") {
            sizes = [sqlite3_column_int64($0, 0), sqlite3_column_int64($0, 1)]
        }
        guard sizes.count == 2, sizes[0] <= Int64(metaKeys), sizes[1] <= Int64(largestMeta) else {
            throw SourcesError.damaged("the file's own description is larger than one is")
        }
        var meta: [String: Data] = [:]
        try each(db, "SELECT key, value FROM meta") { row in
            guard let key = sqlite3_column_text(row, 0) else { return }
            let bytes = sqlite3_column_blob(row, 1).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(row, 1))) }
            meta[String(cString: key)] = bytes ?? Data()
        }
        func text(_ key: String) -> String { meta[key].flatMap { String(data: $0, encoding: .utf8) } ?? "" }
        guard text("format_version") == String(format), text("compression_format") == "zlib" else {
            throw SourcesError.format("format \(text("format_version")), compression \(text("compression_format"))")
        }
        guard let chunkCount = Int(text("chunk_count")), chunkCounts.contains(chunkCount),
              let bytes = Int64(text("dictionary_bytes")), bytes > 0, !text("dictionary_release").isEmpty,
              Shape.isHex(text("dictionary_sha256"), digits: 64), let manifest = meta["source_manifest"],
              SHA256.hash(data: manifest).map({ String(format: "%02x", $0) }).joined() == text("source_manifest_sha256") else {
            throw SourcesError.damaged("the file's own description does not read")
        }
        // The manifest must be of the same release, database and cut as the file says of itself.
        guard let object = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any],
              object["release"] as? String == text("dictionary_release"),
              object["db_sha256"] as? String == text("dictionary_sha256"),
              Shape.int(object["chunks"]) == Int64(chunkCount),
              let files = object["files"] as? [String: String], let counts = object["counts"] as? [String: Any],
              (0..<chunkCount).allSatisfy({ Shape.isHex(files[name(ofChunk: $0)] ?? "", digits: 64) }),
              let entries = Shape.int(counts["entries"]), let examples = Shape.int(counts["examples"]),
              let government = Shape.int(counts["government"]) else {
            throw SourcesError.damaged("the manifest is not that of the file")
        }
        var bounds: [Int64] = []
        try each(db, "SELECT count(*), min(id), max(id) FROM chunk") { row in
            bounds = (0..<3).map { sqlite3_column_int64(row, $0) }
        }
        guard bounds == [Int64(chunkCount), 0, Int64(chunkCount) - 1] else {
            throw SourcesError.damaged("not the \(chunkCount) chunks the file names")
        }
        return Info(release: text("dictionary_release"), dictionarySHA256: text("dictionary_sha256"), dictionaryBytes: bytes,
                    dictionaryBuiltAt: text("dictionary_built_at"), manifestSHA256: text("source_manifest_sha256"),
                    manifest: manifest, chunkCount: chunkCount, files: files, entries: Int(entries), examples: Int(examples),
                    government: Int(government))
    }

    /// The name a chunk has in the archive and in the manifest.
    static func name(ofChunk index: Int) -> String { String(format: "%03d.json", index) }

    /// The JSON of one chunk, exactly as the archive has it: its SHA-256 is the one the manifest names. The sizes are
    /// read first, so a row that is not a chunk's is refused before it is loaded or unpacked.
    public func chunk(_ index: Int) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        guard (0..<info.chunkCount).contains(index), let expected = info.files[Self.name(ofChunk: index)] else {
            throw SourcesError.damaged("no chunk \(index)")
        }
        var sizes: [Int64]?
        try Self.each(db, "SELECT uncompressed_size, length(compressed_data), typeof(uncompressed_size) = 'integer' "
                      + "AND typeof(compressed_data) = 'blob' FROM chunk WHERE id = ?", bind: Int64(index)) { row in
            sizes = (0..<3).map { sqlite3_column_int64(row, $0) }
        }
        guard let sizes else { throw SourcesError.damaged("chunk \(index) is missing") }
        guard sizes[2] == 1, sizes[0] > 0, sizes[0] <= Int64(Self.largestChunk), sizes[1] > 0,
              sizes[1] <= Int64(Self.largestPacked) else {
            throw SourcesError.damaged("chunk \(index) names \(sizes[0]) bytes, packed into \(sizes[1]): not a chunk's sizes")
        }
        let size = Int(sizes[0])
        var raw = Data(count: size)
        var unpacked = false
        try Self.each(db, "SELECT compressed_data FROM chunk WHERE id = ?", bind: Int64(index)) { row in
            guard let packed = sqlite3_column_blob(row, 0) else { return }
            var written = uLongf(size)
            var read = uLong(sqlite3_column_bytes(row, 0))
            let all = read
            // It stops at `size` bytes, and must use the whole of the packed bytes for exactly that many.
            let status = raw.withUnsafeMutableBytes { out in
                uncompress2(out.bindMemory(to: Bytef.self).baseAddress, &written, packed.assumingMemoryBound(to: Bytef.self), &read)
            }
            unpacked = status == Z_OK && Int(written) == size && read == all
        }
        guard unpacked else { throw SourcesError.damaged("chunk \(index) does not unpack to the size it names") }
        guard SHA256.hash(data: raw).map({ String(format: "%02x", $0) }).joined() == expected else {
            throw SourcesError.damaged("chunk \(index) is not the one the manifest names")
        }
        return raw
    }

    /// The record of one entry, or nil when the release has none for this number. It is the record the index keeps
    /// under that number: `record(of:)` is the one to show an entry's sources with.
    public func record(entryID: Int64) throws -> SourceRecord? {
        guard entryID > 0 else { return nil }
        let index = Int((entryID - 1) % Int64(info.chunkCount))
        guard let raw = try Shape.entries(try chunk(index), index: index)[String(entryID)] else { return nil }
        return try Shape.record(raw, where: "entry \(entryID)")
    }

    /// The record of an entry of the loaded dictionary, or nil when the release has none for it. The file is known
    /// to be this dictionary's by its release, size and build time alone, so the record is held to the entry too: it
    /// must name the entry's word and part of speech. One that names another is an error and is never shown.
    public func record(of entry: Entry) throws -> SourceRecord? {
        guard let record = try record(entryID: entry.id) else { return nil }
        guard record.word == entry.lemma, record.pos == entry.pos else {
            throw SourcesError.otherDictionary("entry \(entry.id) is \(entry.lemma) (\(entry.pos)), its record is of "
                                               + "\(record.word) (\(record.pos))")
        }
        return record
    }

    /// Every record of a chunk, each held to the format and to its place: an entry belongs to the chunk its number gives.
    public func records(inChunk index: Int) throws -> [Int64: SourceRecord] {
        try Self.records(in: try chunk(index), index: index, chunkCount: info.chunkCount)
    }

    /// The same for the bytes of a chunk from anywhere; `dicteval --check-sources` holds samples to the rules with it.
    public static func records(in data: Data, index: Int, chunkCount: Int) throws -> [Int64: SourceRecord] {
        guard chunkCounts.contains(chunkCount), (0..<chunkCount).contains(index), data.count <= largestChunk else {
            throw SourcesError.damaged("chunk \(index) of \(chunkCount), \(data.count) bytes: not a chunk of a release")
        }
        var found: [Int64: SourceRecord] = [:]
        for (key, raw) in try Shape.entries(data, index: index) {
            // As the published page read a number: up to eight digits, no leading zero.
            guard (1...8).contains(key.utf8.count), key.utf8.allSatisfy({ (48...57).contains($0) }), !key.hasPrefix("0"),
                  let id = Int64(key), Int((id - 1) % Int64(chunkCount)) == index else {
                throw SourcesError.damaged("chunk \(index): an entry that is not its own: \(key)")
            }
            found[id] = try Shape.record(raw, where: "entry \(key)")
        }
        return found
    }
}

/// The shape of a chunk and of a record, as `read_chunk`, `check_record_shape` and `check_item_shape` of
/// `dict-build/sources_index.py` require it. One rule is not repeated here: that a reference is a cleaned one
/// (`clean_reference`), which the builder checks before the file is written.
private enum Shape {
    static let sites = ["de", "en", "ru"]
    static let sentenceKeys: Set<String> = ["s", "h", "f", "g", "r", "end", "ej", "ai"]

    static func bad(_ place: String, _ what: String) -> SourcesError { .damaged("\(place): \(what)") }

    /// A whole number, never `true` or `1.0`: the index writes its flags as 1.
    static func int(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number) else { return nil }
        return number.int64Value
    }

    /// A string with something to show.
    static func text(_ value: Any?) -> String? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    static func entries(_ data: Data, index: Int) throws -> [String: Any] {
        let place = "chunk \(index)"
        // UTF-8 only, as the builder reads it; JSONSerialization alone would take UTF-16 too.
        guard String(data: data, encoding: .utf8) != nil, !data.contains(0),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw bad(place, "not UTF-8 JSON") }
        guard Set(object.keys) == ["v", "e"], int(object["v"]) == 1, let entries = object["e"] as? [String: Any] else {
            throw bad(place, "not a chunk of version 1")
        }
        return entries
    }

    static func record(_ raw: Any, where place: String) throws -> SourceRecord {
        guard let record = raw as? [String: Any], Set(record.keys).isSubset(of: ["w", "p", "pg", "x", "gv", "xp"]),
              let word = text(record["w"]), let pos = record["p"] as? String,
              let titles = record["pg"] as? [String: Any], !titles.isEmpty, Set(titles.keys).isSubset(of: sites) else {
            throw bad(place, "malformed record")
        }
        var pages: [SourceRecord.Page] = []
        for site in sites {
            guard let value = titles[site] else { continue }
            guard let list = value as? [Any], !list.isEmpty else { throw bad(place, "malformed record") }
            for title in list {
                guard let title = text(title) else { throw bad(place, "malformed record") }
                pages.append(.init(site: site, title: title))
            }
        }
        func list(_ key: String) throws -> [Any] {
            guard let value = record[key] else { return [] }
            guard let list = value as? [Any] else { throw bad(place, "malformed record") }
            return list
        }
        let cited = Set(titles.keys)
        let examples = try list("x").enumerated().map { try item($1, pages: cited, government: false, where: "\(place) example \($0 + 1)") }
        let government = try list("gv").enumerated().map { try item($1, pages: cited, government: true, where: "\(place) government \($0 + 1)") }
        let expressions = try list("xp").map { link -> SourceRecord.Expression in
            guard let pair = link as? [Any], pair.count == 2, let words = text(pair[0]), let id = int(pair[1]), id > 0, id < 100_000_000 else {
                throw bad(place, "malformed record")
            }
            return .init(text: words, entryID: id)
        }
        return SourceRecord(word: word, pos: pos, pages: pages, examples: examples, government: government, expressions: expressions)
    }

    static func item(_ raw: Any, pages: Set<String>, government: Bool, where place: String) throws -> SourceRecord.Item {
        guard let item = raw as? [String: Any] else { throw bad(place, government ? "no pattern" : "unexpected keys") }
        var found = SourceRecord.Item()
        if government {
            if item.count == 1, let pattern = item["pt"] as? String {
                found.pattern = pattern   // a pattern without an example
                return found
            }
            guard item["removed"] != nil || item["pt"] is String else { throw bad(place, "no pattern") }
            found.pattern = item["pt"] as? String
        }
        if item["removed"] != nil {
            guard Set(item.keys) == ["removed", "h"], int(item["removed"]) == 1, let hash = hash16(item["h"]) else {
                throw bad(place, "malformed removal")
            }
            found.hash = hash
            found.removed = true
            return found
        }
        guard Set(item.keys).isSubset(of: government ? sentenceKeys.union(["pt"]) : sentenceKeys) else { throw bad(place, "unexpected keys") }
        guard let opening = text(item["s"]), let hash = hash16(item["h"]) else { throw bad(place, "malformed sentence") }
        found.opening = opening
        found.hash = hash
        if item["end"] != nil {
            guard let end = text(item["end"]), item["r"] == nil, item["ai"] == nil else { throw bad(place, "malformed sentence") }
            found.end = end
        }
        if item["ej"] != nil {
            guard int(item["ej"]) == 1, found.end != nil else { throw bad(place, "malformed sentence") }
            found.endJoined = true
        }
        if item["ai"] != nil {
            guard int(item["ai"]) == 1, item["f"] == nil, item["g"] == nil, item["r"] == nil else { throw bad(place, "incorrect model attribution") }
            found.model = true
            return found
        }
        // Each Wiktionary a sentence comes from has its pages in the record.
        guard let from = item["f"] as? [Any], !from.isEmpty, let sites = from as? [String], Set(sites).count == sites.count,
              sites.allSatisfy(pages.contains) else { throw bad(place, "invalid sources, gloss or reference") }
        found.sites = sites
        if item["g"] != nil {
            guard let sense = text(item["g"]), sense.unicodeScalars.count <= 120 else { throw bad(place, "invalid sources, gloss or reference") }
            found.sense = sense
        }
        if item["r"] != nil {
            guard let reference = text(item["r"]) else { throw bad(place, "invalid sources, gloss or reference") }
            found.reference = reference
        }
        return found
    }

    static func hash16(_ value: Any?) -> String? {
        guard let hash = value as? String, isHex(hash, digits: 16) else { return nil }
        return hash
    }

    static func isHex(_ text: String, digits: Int) -> Bool {
        text.utf8.count == digits && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
