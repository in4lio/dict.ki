import Foundation
import SQLite3

public struct Entry: Sendable, Identifiable, Hashable {
    public let id: Int64
    public let lemma: String
    public let pos: String
    public let gender: String?
    public let article: String?
    public let keyForms: String?
    public let freqRank: Int?
    public let en: String?
    public let ru: String?

    /// "das Mädchen", "abhängen"
    public var headword: String { article.map { "\($0) \(lemma)" } ?? lemma }

    public func gloss(_ lang: ExplainLang) -> String? {
        switch lang {
        case .ru: return ru ?? en
        case .en: return en ?? ru
        }
    }
}

public enum ExplainLang: String, Sendable, CaseIterable, Codable {
    case ru, en
    public var englishName: String { self == .ru ? "Russian" : "English" }
}

public struct FormRow: Sendable, Hashable { public let label: String; public let value: String }
/// `ai` marks what a large language model prepared when the dictionary was built: 1 = the Russian text, 2 = the English text.
public struct ExampleRow: Sendable, Hashable {
    public let de: String; public let en: String?; public let ru: String?; public var ai = 0
    public func translation(_ lang: ExplainLang) -> (text: String, ai: Bool)? { Translated.pick(lang, ru: ru, en: en, ai: ai) }
}
public struct ExpressionRow: Sendable, Hashable {
    public let de: String; public let en: String?; public let ru: String?; public let kind: String?; public var ai = 0
    public func translation(_ lang: ExplainLang) -> (text: String, ai: Bool)? { Translated.pick(lang, ru: ru, en: en, ai: ai) }
}
/// `ai`: 1 = the whole row was prepared by a large language model, 2 = only the translation of the example.
public struct GovernmentRow: Sendable, Hashable {
    public let pattern: String; public let exampleDe: String?
    public var exampleRu: String? = nil; public var exampleEn: String? = nil; public var ai = 0
}
enum Translated {
    /// The translation in the learner's language only: a missing one is left to the caller, not replaced by the other language.
    static func pick(_ lang: ExplainLang, ru: String?, en: String?, ai: Int) -> (text: String, ai: Bool)? {
        switch lang {
        case .ru: return ru.map { ($0, ai & 1 != 0) }
        case .en: return en.map { ($0, ai & 2 != 0) }
        }
    }
}
public struct SenseRow: Sendable, Hashable { public let n: Int; public let de: String?; public let en: String?; public let ru: String?; public let tags: String? }
public struct FormHit: Sendable, Hashable { public let entryID: Int64; public let form: String; public let tags: String? }

public enum DictionaryError: Error, CustomStringConvertible {
    case cannotOpen(String)
    public var description: String {
        switch self { case .cannotOpen(let m): return "Cannot open dictionary: \(m)" }
    }
}

/// Read-only access to the bundled dictionary. All calls are serialised.
public final class DictionaryDB: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(path: String) throws {
        let uri = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + "?immutable=1"
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(db)
            throw DictionaryError.cannotOpen(msg)
        }
        // Per-trigram document counts, used to search by the rarest trigrams of a misspelled word.
        sqlite3_exec(db, "CREATE VIRTUAL TABLE temp.fuzzy_vocab USING fts5vocab(main, fuzzy, row)", nil, nil, nil)
        // Empty when the dictionary was built without the editorial order: the automatic order then applies everywhere.
        homonymMain = Set(query("SELECT entry_id FROM homonym_main") { sqlite3_column_int64($0, 0) })
        // Columns added by dict-build/apply_ai_data.py; an older dictionary does not have them.
        hasPreparedContent = !query("SELECT 1 FROM pragma_table_info('example') WHERE name = 'ai'") { _ in true }.isEmpty
        noGovernment = Set(query("SELECT entry_id FROM government_none") { sqlite3_column_int64($0, 0) })
    }

    /// Frequent words that a large language model judged to have no fixed preposition or special case to memorise.
    /// The app says so directly instead of asking the model on the phone, which tends to invent one.
    public private(set) var noGovernment: Set<Int64> = []

    /// Whether this dictionary carries translations, glosses and government patterns prepared by a large language model.
    public private(set) var hasPreparedContent = false

    /// A gloss for display. Wiktionary first; then the prepared gloss in the learner's language; then the other language.
    public func displayGloss(_ e: Entry, _ lang: ExplainLang) -> (text: String, ai: Bool)? {
        let own = lang == .ru ? e.ru : e.en
        if let own { return (own, false) }
        if hasPreparedContent,
           let prepared = query("SELECT ru, en FROM gloss_ai WHERE entry_id = ?", [.int(e.id)], { (Self.text($0, 0), Self.text($0, 1)) }).first {
            if let text = lang == .ru ? prepared.0 : prepared.1 { return (text, true) }
            if let other = lang == .ru ? (e.en ?? prepared.1) : (e.ru ?? prepared.0) { return (other, e.en == nil && e.ru == nil) }
        }
        return (lang == .ru ? e.en : e.ru).map { ($0, false) }
    }

    /// Entries chosen to be shown first among words that share spelling and part of speech (table `homonym_main`).
    /// The choice was made once, when the dictionary was built, by a large language model; see dict-build/homonym-order.tsv.
    public private(set) var homonymMain: Set<Int64> = []

    deinit { sqlite3_close(db) }

    private enum Bind { case text(String), int(Int64) }

    private func query<T>(_ sql: String, _ binds: [Bind] = [], _ map: (OpaquePointer) -> T) -> [T] {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        for (i, b) in binds.enumerated() {
            switch b {
            case .text(let s): sqlite3_bind_text(stmt, Int32(i + 1), s, -1, Self.transient)
            case .int(let n): sqlite3_bind_int64(stmt, Int32(i + 1), n)
            }
        }
        var out: [T] = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.append(map(stmt)) }
        return out
    }

    private static func text(_ s: OpaquePointer, _ i: Int32) -> String? {
        guard let c = sqlite3_column_text(s, i) else { return nil }
        let v = String(cString: c)
        return v.isEmpty ? nil : v
    }

    private static let entryColumns = "id, lemma, pos, gender, article, key_forms, freq_rank, en, ru"
    private static func entry(_ s: OpaquePointer) -> Entry {
        Entry(
            id: sqlite3_column_int64(s, 0),
            lemma: text(s, 1) ?? "",
            pos: text(s, 2) ?? "other",
            gender: text(s, 3),
            article: text(s, 4),
            keyForms: text(s, 5),
            freqRank: sqlite3_column_type(s, 6) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 6)),
            en: text(s, 7),
            ru: text(s, 8))
    }

    public func entry(id: Int64) -> Entry? {
        query("SELECT \(Self.entryColumns) FROM entry WHERE id = ?", [.int(id)], Self.entry).first
    }

    /// Frequent, translated entries that share spelling and part of speech (two or more per group), most frequent group first.
    public func homonymGroups() -> [[Entry]] {
        let usable = "freq_rank IS NOT NULL AND (ru IS NOT NULL OR en IS NOT NULL)"
        let rows = query("""
            SELECT \(Self.entryColumns) FROM entry
            WHERE \(usable) AND (lemma, pos) IN (SELECT lemma, pos FROM entry WHERE \(usable) GROUP BY lemma, pos HAVING count(*) > 1)
            ORDER BY id
            """, [], Self.entry)
        var groups: [String: [Entry]] = [:]
        for e in rows { groups[e.lemma + "\u{1}" + e.pos, default: []].append(e) }
        func best(_ g: [Entry]) -> Int { g.compactMap(\.freqRank).min() ?? Int.max }
        return groups.values.sorted { best($0) < best($1) }
    }

    public func formHits(norm: String, limit: Int = 60) -> [FormHit] {
        query("SELECT entry_id, form, tags FROM form WHERE norm = ? LIMIT ?", [.text(norm), .int(Int64(limit))]) {
            FormHit(entryID: sqlite3_column_int64($0, 0), form: Self.text($0, 1) ?? "", tags: Self.text($0, 2))
        }
    }

    /// Normalised forms that share at least one of the query's rarest trigrams and have a similar length.
    /// Common trigrams ("gen", "ung") match tens of thousands of forms, so the search starts from the rare ones.
    /// Spellings (normalised) of every form of the frequency-ranked words: the best rank among the words that have each
    /// spelling, and the spellings grouped by length.
    public struct FrequentNorms: Sendable {
        public let rank: [String: Int]
        public let byLength: [Int: [String]]
    }

    /// The trigram index cannot find a short word whose typo sits in the middle ("henen" shares no trigram with "heben"
    /// or "haben"), so short inputs are also compared with this list directly. About 120 thousand short strings, read
    /// once from the table the dictionary builder prepares; the app starts the load in the background at launch.
    public func frequentNorms() -> FrequentNorms {
        frequentLock.lock(); defer { frequentLock.unlock() }
        if let cached = frequentCache { return cached }
        var rank: [String: Int] = [:]
        // The dictionary builder prepares this list (table frequent_norm); a dictionary built before that falls back
        // to computing it here, which takes over a second on a phone.
        var rows = query("SELECT norm, rank FROM frequent_norm") { (Self.text($0, 0) ?? "", Int(sqlite3_column_int64($0, 1))) }
        if rows.isEmpty {
            rows = query("""
                SELECT f.norm, e.freq_rank FROM entry e CROSS JOIN form f ON f.entry_id = e.id
                WHERE e.freq_rank IS NOT NULL AND length(f.norm) BETWEEN 2 AND 10
                """) { (Self.text($0, 0) ?? "", Int(sqlite3_column_int64($0, 1))) }
        }
        rank.reserveCapacity(rows.count)
        for (norm, r) in rows where !norm.contains(" ") { rank[norm] = min(r, rank[norm] ?? Int.max) }
        var byLength: [Int: [String]] = [:]
        for norm in rank.keys { byLength[norm.count, default: []].append(norm) }
        let loaded = FrequentNorms(rank: rank, byLength: byLength)
        frequentCache = loaded
        return loaded
    }
    private let frequentLock = NSLock()
    private var frequentCache: FrequentNorms?

    public func fuzzyNorms(for norm: String, maxDistance: Int) -> [String] {
        var grams = Set<String>()
        for word in norm.split(separator: " ") {
            let chars = Array(word)
            guard chars.count >= 3 else { continue }
            for i in 0...(chars.count - 3) { grams.insert(String(chars[i..<(i + 3)])) }
        }
        guard !grams.isEmpty else { return [] }
        var counted: [(gram: String, docs: Int)] = grams.map { g in
            let n = query("SELECT doc FROM temp.fuzzy_vocab WHERE term = ?", [.text(g)]) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
            return (g, n)
        }
        counted.sort { $0.docs < $1.docs }
        // One edit destroys at most three trigrams, so keep enough of them that one survives.
        let needed = min(counted.count, 3 * maxDistance + 1)
        var chosen: [String] = []
        var total = 0
        for (i, c) in counted.enumerated() {
            if i >= needed && total + c.docs > 25_000 { break }
            if i >= 4 && c.docs > 40_000 { break }
            chosen.append(c.gram); total += c.docs
        }
        let match = chosen.map { "\"\($0)\"" }.joined(separator: " OR ")
        let n = norm.count
        return query("SELECT norm FROM fuzzy WHERE fuzzy MATCH ? AND length(norm) BETWEEN ? AND ? LIMIT 80000",
                     [.text(match), .int(Int64(max(1, n - maxDistance))), .int(Int64(n + maxDistance))]) { Self.text($0, 0) ?? "" }
    }

    public func reverse(lang: String, norm: String, limit: Int = 12) -> [(entryID: Int64, weight: Double)] {
        query("SELECT entry_id, MAX(weight) w FROM rev WHERE lang = ? AND norm = ? GROUP BY entry_id ORDER BY w DESC LIMIT ?",
              [.text(lang), .text(norm), .int(Int64(limit))]) {
            (sqlite3_column_int64($0, 0), sqlite3_column_double($0, 1))
        }
    }

    /// Crude stemming fallback for inflected Russian/English input: entries whose translation starts with `prefix`.
    /// Direct translations first (a weight below 0.3 means the word only occurs inside a longer gloss).
    public func reversePrefix(lang: String, prefix: String, limit: Int = 80) -> [(entryID: Int64, norm: String, weight: Double)] {
        query("SELECT entry_id, norm, weight FROM rev WHERE lang = ? AND norm >= ? AND norm < ? AND weight >= 0.3 ORDER BY weight DESC LIMIT ?",
              [.text(lang), .text(prefix), .text(prefix + "\u{FFFF}"), .int(Int64(limit))]) {
            (sqlite3_column_int64($0, 0), Self.text($0, 1) ?? "", sqlite3_column_double($0, 2))
        }
    }

    public func formsTable(entryID: Int64) -> [FormRow] {
        query("SELECT label, value FROM forms_table WHERE entry_id = ? ORDER BY ord", [.int(entryID)]) {
            FormRow(label: Self.text($0, 0) ?? "", value: Self.text($0, 1) ?? "")
        }
    }

    public func examples(entryID: Int64) -> [ExampleRow] {
        query("SELECT de, en, ru\(hasPreparedContent ? ", ai" : "") FROM example WHERE entry_id = ? ORDER BY ord", [.int(entryID)]) {
            ExampleRow(de: Self.text($0, 0) ?? "", en: Self.text($0, 1), ru: Self.text($0, 2),
                       ai: hasPreparedContent ? Int(sqlite3_column_int64($0, 3)) : 0)
        }
    }

    public func expressions(entryID: Int64) -> [ExpressionRow] {
        query("SELECT de, en, ru, kind\(hasPreparedContent ? ", ai" : "") FROM expression WHERE entry_id = ? ORDER BY ord", [.int(entryID)]) {
            ExpressionRow(de: Self.text($0, 0) ?? "", en: Self.text($0, 1), ru: Self.text($0, 2), kind: Self.text($0, 3),
                          ai: hasPreparedContent ? Int(sqlite3_column_int64($0, 4)) : 0)
        }
    }

    public func government(entryID: Int64) -> [GovernmentRow] {
        guard hasPreparedContent else {
            return query("SELECT pattern, example_de FROM government WHERE entry_id = ? ORDER BY ord", [.int(entryID)]) {
                GovernmentRow(pattern: Self.text($0, 0) ?? "", exampleDe: Self.text($0, 1))
            }
        }
        return query("SELECT pattern, example_de, example_ru, example_en, ai FROM government WHERE entry_id = ? ORDER BY ord", [.int(entryID)]) {
            GovernmentRow(pattern: Self.text($0, 0) ?? "", exampleDe: Self.text($0, 1), exampleRu: Self.text($0, 2),
                          exampleEn: Self.text($0, 3), ai: Int(sqlite3_column_int64($0, 4)))
        }
    }

    public func senses(entryID: Int64) -> [SenseRow] {
        query("SELECT n, de, en, ru, tags FROM sense WHERE entry_id = ? ORDER BY n", [.int(entryID)]) {
            SenseRow(n: Int(sqlite3_column_int64($0, 0)), de: Self.text($0, 1), en: Self.text($0, 2), ru: Self.text($0, 3), tags: Self.text($0, 4))
        }
    }

    /// The release of the dictionary, as the GitHub release `dictionary-<release>` and the folder of its sources index
    /// on the website are named: "2026-12-11", or "2026-12-11.2" for a second release that day. Every build for a
    /// release writes it into `meta`; only the first release, published before the key existed, lacks it, and
    /// `scripts/archive-for-app-store.sh` lets that database ship only as the very file it published. A development
    /// build writes an empty value: it belongs to no release, and nil keeps the app from linking into one.
    public var release: String? {
        // Not meta(), which reads an empty value as none: here no row and an empty one mean different things. The
        // count always gives one row, so no row at all means the query failed, and then no release is known.
        let rows = query("SELECT count(*), ifnull(max(value), '') FROM meta WHERE key = 'release'") { s in
            (sqlite3_column_int64(s, 0), sqlite3_column_text(s, 1).map { String(cString: $0) } ?? "")
        }
        guard let (count, value) = rows.first else { return nil }
        if count == 0 { return Self.firstRelease }
        return count == 1 && !value.isEmpty ? value : nil
    }
    public static let firstRelease = "2026-12-11"

    public func meta(_ key: String) -> String? {
        query("SELECT value FROM meta WHERE key = ?", [.text(key)]) { Self.text($0, 0) }.first ?? nil
    }

    public func entryCount() -> Int {
        query("SELECT COUNT(*) FROM entry") { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
    }
}
