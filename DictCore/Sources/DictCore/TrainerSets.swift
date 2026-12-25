import Foundation

// The word sets of the trainer as files, one set per file: the ones the app ships with and the ones opened on the
// phone, and which of them the trainer shows. scripts/build-wortschatz.py writes the files.

/// Why a file of a word set was not taken.
public enum TrainerSetError: Error, Equatable, Sendable {
    /// Not a file of a word set at all.
    case unreadable
    case tooLarge
    /// Made for a newer version of the app.
    case newerFormat(Int)
    /// A file of a word set that breaks its own rules. The text says what, in English, for whoever built the file.
    case damaged(String)
}

/// One word set as its file holds it: the set with its groups and blocks, and its units. Every reference in it stays
/// inside it, so that a set can be added and taken away on its own.
public struct TrainerSetFile: Sendable, Equatable {
    /// The format this version of the app reads.
    public static let format = 2
    public static let fileExtension = "wortschatz"
    /// A larger file is not read at all. The largest set of the owner is under a megabyte.
    public static let maxBytes = 32 << 20
    /// No real set comes near these. A file past them could hold the app for minutes or fill its memory in an exercise
    /// (Astra's reviews of 18 December 2026). On that day the longest text of the owner's sets had 113 characters, the
    /// longest list 745 entries, the longest list inside a unit 18, the deepest nesting 7 levels, and a set had at most
    /// 3 levels of groups and blocks. scripts/build-wortschatz.py checks the same limits (`app_refusal`).
    static let maxText = 2_000
    static let maxList = 50_000
    /// The options of a unit are compared with each other in an exercise, so its lists are kept short.
    static let maxUnitList = 256
    static let maxNesting = 32
    static let maxLevels = 8

    /// "demo.themen"; a set older than namespaces is named by its file alone, "themen". It names the set's file on
    /// the phone too.
    public let id: String
    /// Grows with every change of the set. Of two copies of a set the trainer shows the one of the higher revision.
    public let revision: Int
    /// The place of the set among the sets of its folder.
    public let order: Int
    /// "A1", "B2": the level of the set when its folder names one. The trainer shows it as a heading above the set. A
    /// file without it opens as before, and an older app reads a file with it, as a decoder passes over unknown keys.
    public let level: String?
    public let node: TrainerNode
    public let units: [TrainerUnit]

    /// What comes before the last dot of the id: "demo" for "demo.themen", nothing for "themen".
    public var namespace: String {
        guard let dot = id.lastIndex(of: ".") else { return "" }
        return String(id[..<dot])
    }

    private struct File: Decodable {
        let id: String
        let revision: Int
        let order: Int
        let level: String?
        let node: TrainerNode
        let units: [TrainerUnit]
    }

    public init(contentsOf url: URL) throws {
        try self.init(data: Self.bytes(at: url))
    }

    /// The bytes of a file, never more than `maxBytes` and one: a size the file system reports could be wrong or
    /// change while the file is read.
    public static func bytes(at url: URL) throws -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw TrainerSetError.unreadable }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes + 1) else { throw TrainerSetError.unreadable }
        guard data.count <= maxBytes else { throw TrainerSetError.tooLarge }
        return data
    }

    public init(data: Data) throws {
        guard data.count <= Self.maxBytes else { throw TrainerSetError.tooLarge }
        // The format first: a newer file may not decode as this version expects, and should say so.
        guard let json = try? JSONSerialization.jsonObject(with: data), let top = json as? [String: Any],
              let format = top["format"] as? Int else { throw TrainerSetError.unreadable }
        guard format <= Self.format else { throw TrainerSetError.newerFormat(format) }
        guard format == Self.format else { throw TrainerSetError.damaged("format \(format) is older than this app reads") }
        guard Self.withinLimits(top), (top["units"] as? [Any] ?? []).allSatisfy({ Self.withinLimits($0, list: Self.maxUnitList) }) else {
            throw TrainerSetError.damaged("a text, a list or the nesting is far larger than in any word set")
        }
        let file: File
        do {
            file = try JSONDecoder().decode(File.self, from: data)
        } catch {
            throw TrainerSetError.damaged("its content does not decode: \(error)")
        }
        id = file.id
        revision = file.revision
        order = file.order
        level = file.level
        node = file.node
        units = file.units
        if let problem = problem { throw TrainerSetError.damaged(problem) }
    }

    /// Whether the JSON keeps within `maxText`, the given length of a list and `maxNesting`.
    private static func withinLimits(_ value: Any, list limit: Int = maxList, nesting: Int = 0) -> Bool {
        guard nesting <= maxNesting else { return false }
        switch value {
        case let text as String:
            return text.utf16.count <= maxText
        case let list as [Any]:
            return list.count <= limit && list.allSatisfy { withinLimits($0, list: limit, nesting: nesting + 1) }
        case let object as [String: Any]:
            return object.count <= limit
                && object.allSatisfy { $0.key.utf16.count <= maxText && withinLimits($0.value, list: limit, nesting: nesting + 1) }
        default:
            return true
        }
    }

    /// The levels a set may name, as scripts/build-wortschatz.py and scripts/make-catalog.py take them (`LEVELS`). A
    /// free text could hold invisible characters, an empty heading or two headings that look the same (Astra's review
    /// of 25 December 2026).
    static let levels: Set<String> = ["A1", "A2", "B1", "B2", "C1", "C2"]

    static func isLevel(_ level: String) -> Bool { levels.contains(level) }

    /// The letters of the id of a set or a unit: ASCII letters and digits, "_", "." and "-".
    private static func isNameScalar(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)) || "_.-".unicodeScalars.contains(scalar)
    }

    /// The id of a set: up to 100 ASCII letters, digits, "_", "." and "-", the first neither "." nor "-". The catalog
    /// of the server names its sets by such ids too (`TrainerCatalog`).
    static func isSetID(_ id: String) -> Bool {
        guard id.count <= 100, let first = id.unicodeScalars.first, first != ".", first != "-" else { return false }
        return id.unicodeScalars.allSatisfy(isNameScalar)
    }

    /// What breaks the rules of a file of a set, or nil.
    private var problem: String? {
        guard Self.isSetID(id) else { return "the id \"\(id)\" is not letters, digits, \"_\", \".\" and \"-\"" }
        guard node.id == id else { return "the set is \"\(node.id)\", the file says \"\(id)\"" }
        guard revision >= 1 else { return "revision \(revision)" }
        if let level, !Self.isLevel(level) { return "the level \"\(level)\" is not one of A1 to C2" }
        guard !units.isEmpty else { return "the set has no units" }
        var own = Set<String>()
        for unit in units {
            // The progress of a unit's other checks is saved as "<unit>#<check>", so "#" may not stand in a unit's id.
            guard (1...64).contains(unit.id.count), unit.id.unicodeScalars.allSatisfy(Self.isNameScalar),
                  own.insert(unit.id).inserted
            else { return "the unit id \"\(unit.id)\" is not 1 to 64 letters, digits, \"_\", \".\" and \"-\", or it stands twice" }
        }
        var nodes = Set<String>()
        var listed = Set<String>()
        var references = 0
        var stray: String?
        func walk(_ node: TrainerNode, level: Int) {
            let inside = level == 1 || node.id.hasPrefix(id + "/")
            if !inside || level > Self.maxLevels || !nodes.insert(node.id).inserted { stray = stray ?? node.id }
            // A word can stand in two blocks of a set ("aussterben"), not twice in one.
            if Set(node.units).count != node.units.count { stray = stray ?? node.id }
            for unit in node.units where !own.contains(unit) { stray = stray ?? unit }
            listed.formUnion(node.units)
            references += node.units.count
            // The levels are checked before they are walked: a deeper tree is not walked at all.
            if level <= Self.maxLevels { node.children.forEach { walk($0, level: level + 1) } }
        }
        walk(node, level: 1)
        if let stray {
            return "\"\(stray)\" is a group or block outside the set, one twice or deeper than \(Self.maxLevels) levels, "
                + "a block listing a unit twice, or a unit that is not there"
        }
        // The trainer gathers the words of every group and block; a set that lists its words many times over would
        // make that slow.
        guard references <= 4 * units.count else { return "the blocks list \(references) words for \(units.count) units" }
        if let unit = units.first(where: { !listed.contains($0.id) }) { return "the unit \"\(unit.de)\" stands in no block" }
        for unit in units {
            for other in unit.near + unit.wrong.map(\.unit) where other == unit.id || !own.contains(other) {
                return "an option of \"\(unit.de)\" names a unit that is not in the set"
            }
        }
        return nil
    }
}

extension TrainerData {
    /// The sets the trainer shows, in this order. A unit in two sets is taken from the first: `TrainerLibrary` keeps
    /// such sets apart.
    public init(sets: [TrainerSetFile]) {
        self.init(nodes: sets.map(\.node), units: sets.flatMap(\.units))
    }
}

/// Which sets the trainer shows. Of each set it takes the copy of the higher revision, and on a tie the copy opened on
/// the phone; it leaves out the sets the learner took away. Sets the app ships with stand after the others, so that a
/// learner's own sets come first; within each part the sets of one folder stand together, in their own order.
public enum TrainerLibrary {
    public struct Entry: Sendable, Equatable, Identifiable {
        public let file: TrainerSetFile
        /// The copy shown is the one the app ships with.
        public let isBuiltIn: Bool
        /// The app ships with a copy of this set: taking the set away only hides it, and it can come back.
        public let hasBuiltIn: Bool
        /// The phone holds a copy of its own, opened from a file.
        public let hasImported: Bool

        public var id: String { file.id }
    }

    /// -> the sets shown, and the sets left out because their units are those of a set shown before them.
    public static func shown(builtIn: [TrainerSetFile], imported: [TrainerSetFile], hidden: Set<String>)
        -> (shown: [Entry], clashing: [TrainerSetFile]) {
        var shown: [Entry] = []
        var clashing: [TrainerSetFile] = []
        for entry in all(builtIn: builtIn, imported: imported) where !hidden.contains(entry.id) {
            if conflict(of: entry.file, with: shown.map(\.file)) == nil { shown.append(entry) } else { clashing.append(entry.file) }
        }
        return (shown, clashing)
    }

    /// -> every set, those the learner took away too, each as the copy the trainer would show, in the trainer's
    /// order. Settings lists them so, and a set keeps its place there when it is hidden.
    public static func all(builtIn: [TrainerSetFile], imported: [TrainerSetFile]) -> [Entry] {
        var entries: [Entry] = []
        for id in Set((builtIn + imported).map(\.id)) {
            let shipped = builtIn.filter { $0.id == id }.max { $0.revision < $1.revision }
            let own = imported.filter { $0.id == id }.max { $0.revision < $1.revision }
            if let own, own.revision >= (shipped?.revision ?? 0) {
                entries.append(Entry(file: own, isBuiltIn: false, hasBuiltIn: shipped != nil, hasImported: true))
            } else if let shipped {
                entries.append(Entry(file: shipped, isBuiltIn: true, hasBuiltIn: true, hasImported: own != nil))
            }
        }
        entries.sort { a, b in
            (a.hasBuiltIn ? 1 : 0, a.file.namespace, a.file.order, a.id) < (b.hasBuiltIn ? 1 : 0, b.file.namespace, b.file.order, b.id)
        }
        return entries
    }

    /// The first of the other sets that shares a unit with this one.
    public static func conflict(of file: TrainerSetFile, with others: [TrainerSetFile]) -> TrainerSetFile? {
        let mine = Set(file.units.map(\.id))
        return others.first { $0.id != file.id && $0.units.contains { mine.contains($0.id) } }
    }
}
