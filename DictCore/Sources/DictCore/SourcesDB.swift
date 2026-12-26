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

    /// An expression of the entry whose translation comes from another entry of the same words: its sources are there.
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
public final class SourcesDB: @unchecked Sendable {
    public static let format = 1
    /// No chunk of a release comes near it; a size beyond it is a damaged row, not memory to ask for.
    private static let largestChunk = 64 << 20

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

    private static func readInfo(_ db: OpaquePointer?) throws -> Info {
        var meta: [String: Data] = [:]
        var rows: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT key, value FROM meta", -1, &rows, nil) == SQLITE_OK else {
            throw SourcesError.cannotOpen(String(cString: sqlite3_errmsg(db)))
        }
        while sqlite3_step(rows) == SQLITE_ROW {
            guard let key = sqlite3_column_text(rows, 0) else { continue }
            let bytes = sqlite3_column_blob(rows, 1).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(rows, 1))) }
            meta[String(cString: key)] = bytes ?? Data()
        }
        sqlite3_finalize(rows)
        func text(_ key: String) -> String { meta[key].flatMap { String(data: $0, encoding: .utf8) } ?? "" }
        guard text("format_version") == String(format), text("compression_format") == "zlib" else {
            throw SourcesError.format("format \(text("format_version")), compression \(text("compression_format"))")
        }
        guard let chunkCount = Int(text("chunk_count")), (1...9999).contains(chunkCount),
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
              let entries = Shape.int(counts["entries"]), let examples = Shape.int(counts["examples"]),
              let government = Shape.int(counts["government"]) else {
            throw SourcesError.damaged("the manifest is not that of the file")
        }
        var bounds: [Int64] = []
        var chunks: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT count(*), min(id), max(id) FROM chunk", -1, &chunks, nil) == SQLITE_OK,
           sqlite3_step(chunks) == SQLITE_ROW {
            bounds = (0..<3).map { sqlite3_column_int64(chunks, $0) }
        }
        sqlite3_finalize(chunks)
        guard bounds == [Int64(chunkCount), 0, Int64(chunkCount) - 1] else {
            throw SourcesError.damaged("not the \(chunkCount) chunks the file names")
        }
        return Info(release: text("dictionary_release"), dictionarySHA256: text("dictionary_sha256"), dictionaryBytes: bytes,
                    dictionaryBuiltAt: text("dictionary_built_at"), manifestSHA256: text("source_manifest_sha256"),
                    manifest: manifest, chunkCount: chunkCount, files: files, entries: Int(entries), examples: Int(examples),
                    government: Int(government))
    }

    /// The JSON of one chunk, exactly as the archive has it. zlib checks its own sum, so a damaged row does not pass.
    public func chunk(_ index: Int) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT uncompressed_size, compressed_data FROM chunk WHERE id = ?", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { throw SourcesError.damaged(String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(index))
        guard sqlite3_step(stmt) == SQLITE_ROW, let packed = sqlite3_column_blob(stmt, 1) else {
            throw SourcesError.damaged("chunk \(index) is missing")
        }
        let size = Int(sqlite3_column_int64(stmt, 0))
        guard size > 0, size <= Self.largestChunk else { throw SourcesError.damaged("chunk \(index) names a size of \(size)") }
        var raw = Data(count: size)
        var written = uLongf(size)
        let status = raw.withUnsafeMutableBytes { out in
            uncompress(out.bindMemory(to: Bytef.self).baseAddress, &written, packed.assumingMemoryBound(to: Bytef.self),
                       uLong(sqlite3_column_bytes(stmt, 1)))
        }
        guard status == Z_OK, Int(written) == size else { throw SourcesError.damaged("chunk \(index) does not unpack") }
        return raw
    }

    /// The record of one entry, or nil when the release has none for this number.
    public func record(entryID: Int64) throws -> SourceRecord? {
        guard entryID > 0 else { return nil }
        let index = Int((entryID - 1) % Int64(info.chunkCount))
        guard let raw = try Shape.entries(try chunk(index), index: index)[String(entryID)] else { return nil }
        return try Shape.record(raw, where: "entry \(entryID)")
    }

    /// Every record of a chunk, each held to the format and to its place: an entry belongs to the chunk its number gives.
    public func records(inChunk index: Int) throws -> [Int64: SourceRecord] {
        try Self.records(in: try chunk(index), index: index, chunkCount: info.chunkCount)
    }

    /// The same for the bytes of a chunk from anywhere; `dicteval --check-sources` holds samples to the rules with it.
    public static func records(in data: Data, index: Int, chunkCount: Int) throws -> [Int64: SourceRecord] {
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
