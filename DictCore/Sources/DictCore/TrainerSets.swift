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

    /// "demo.themen"; a set older than namespaces is named by its file alone, "themen". It names the set's file on
    /// the phone too.
    public let id: String
    /// Grows with every change of the set. Of two copies of a set the trainer shows the one of the higher revision.
    public let revision: Int
    /// The place of the set among the sets of its folder.
    public let order: Int
    public let node: TrainerNode
    public let units: [TrainerUnit]

    /// What comes before the last dot of the id: "demo" for "demo.themen", nothing for "themen".
    public var namespace: String {
        guard let dot = id.lastIndex(of: ".") else { return "" }
        return String(id[..<dot])
    }

    private struct Format: Decodable { let format: Int? }

    private struct File: Decodable {
        let id: String
        let revision: Int
        let order: Int
        let node: TrainerNode
        let units: [TrainerUnit]
    }

    public init(contentsOf url: URL) throws {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= Self.maxBytes else { throw TrainerSetError.tooLarge }
        guard let data = try? Data(contentsOf: url) else { throw TrainerSetError.unreadable }
        try self.init(data: data)
    }

    public init(data: Data) throws {
        guard data.count <= Self.maxBytes else { throw TrainerSetError.tooLarge }
        // The format first: a newer file may not decode as this version expects, and should say so.
        guard let format = (try? JSONDecoder().decode(Format.self, from: data))?.format else { throw TrainerSetError.unreadable }
        guard format <= Self.format else { throw TrainerSetError.newerFormat(format) }
        guard format == Self.format else { throw TrainerSetError.damaged("format \(format) is older than this app reads") }
        let file: File
        do {
            file = try JSONDecoder().decode(File.self, from: data)
        } catch {
            throw TrainerSetError.damaged("its content does not decode: \(error)")
        }
        id = file.id
        revision = file.revision
        order = file.order
        node = file.node
        units = file.units
        if let problem = problem { throw TrainerSetError.damaged(problem) }
    }

    /// What breaks the rules of a file of a set, or nil.
    private var problem: String? {
        guard id.count <= 100, let first = id.unicodeScalars.first, first != ".", first != "-",
              id.unicodeScalars.allSatisfy({ ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || "_.-".unicodeScalars.contains($0) })
        else { return "the id \"\(id)\" is not letters, digits, \"_\", \".\" and \"-\"" }
        guard node.id == id else { return "the set is \"\(node.id)\", the file says \"\(id)\"" }
        guard revision >= 1 else { return "revision \(revision)" }
        guard !units.isEmpty else { return "the set has no units" }
        var own = Set<String>()
        for unit in units {
            guard !unit.id.isEmpty, own.insert(unit.id).inserted else { return "the unit id \"\(unit.id)\" is empty or twice" }
        }
        var nodes = Set<String>()
        var listed = Set<String>()
        var stray: String?
        func walk(_ node: TrainerNode, top: Bool) {
            let inside = top || node.id.hasPrefix(id + "/")
            if !inside || !nodes.insert(node.id).inserted { stray = stray ?? node.id }
            for unit in node.units where !own.contains(unit) { stray = stray ?? unit }
            listed.formUnion(node.units)
            node.children.forEach { walk($0, top: false) }
        }
        walk(node, top: true)
        if let stray { return "\"\(stray)\" is a group or block outside the set, one twice, or a unit that is not there" }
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
        var entries: [Entry] = []
        for id in Set((builtIn + imported).map(\.id)).subtracting(hidden) {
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
        var shown: [Entry] = []
        var clashing: [TrainerSetFile] = []
        for entry in entries {
            if conflict(of: entry.file, with: shown.map(\.file)) == nil { shown.append(entry) } else { clashing.append(entry.file) }
        }
        return (shown, clashing)
    }

    /// The first of the other sets that shares a unit with this one.
    public static func conflict(of file: TrainerSetFile, with others: [TrainerSetFile]) -> TrainerSetFile? {
        let mine = Set(file.units.map(\.id))
        return others.first { $0.id != file.id && $0.units.contains { mine.contains($0.id) } }
    }
}
