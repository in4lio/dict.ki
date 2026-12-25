import CryptoKit
import Foundation

// The catalog of word sets on the server: the sets anyone can download into the trainer. scripts/make-catalog.py
// writes it, and the server hands it out as a static file beside the files of the sets (docs/decisions.md).

/// Why the catalog or a file downloaded from it was not taken.
public enum TrainerCatalogError: Error, Equatable, Sendable {
    /// Not a catalog at all.
    case unreadable
    /// Made for a newer version of the app.
    case newerFormat(Int)
    /// A catalog that breaks its own rules. The text says what, in English.
    case damaged(String)
    /// The downloaded file is not the one the catalog names: another size or another sha256.
    case mismatch
    /// The downloaded file is the catalog's, but it is not that set or not that revision.
    case otherSet
}

/// The catalog as the server hands it out: for every set its id, revision and format, its titles, level and number of
/// units, and the path, size and sha256 of its file.
public struct TrainerCatalog: Sendable, Equatable {
    /// The format of the catalog this version of the app reads.
    public static let format = 1
    /// Where the catalog lies. It is the public part of the server, the one every app reads.
    public static let address = URL(string: "https://mobiusprompt.com/dict.ki/catalog.json")!
    /// A larger catalog is not read. Five sets take 2 KB.
    public static let maxBytes = 1 << 20
    static let maxSets = 1_000

    // MARK: Links

    /// The catalog behind a link: "link/<name>/catalog.json" beside the public catalog, with its sets beside it, as
    /// the public sets lie beside theirs. Nothing lists the links: the name is what keeps their sets apart.
    public static func linkCatalog(_ name: String, beside catalog: URL = address) -> URL {
        catalog.deletingLastPathComponent().appending(path: "link/\(name)/catalog.json")
    }

    /// The name of a link to sets in the address a tap opened, "https://mobiusprompt.com/dict.ki/link/<name>/", with
    /// or without the slash at the end, the site with "www." too. Nil for any other address: another site, a port (an
    /// empty one too), a user, a host written with escapes, a path that goes on past the name, a name written with
    /// escapes.
    public static func linkName(in url: URL) -> String? {
        // The authority as written, between "https://" and the path: Foundation takes "host:" and a port too large for
        // a number as no port, and decodes escapes in the host.
        let text = url.absoluteString
        let start = "https://"
        guard text.utf8.count > start.utf8.count, text.prefix(start.count).lowercased() == start else { return nil }
        let authority = text.dropFirst(start.count).prefix { $0 != "/" && $0 != "?" && $0 != "#" }.lowercased()
        guard authority == "mobiusprompt.com" || authority == "www.mobiusprompt.com",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var path = Substring(parts.percentEncodedPath)
        if path.hasSuffix("/") { path.removeLast() }
        let prefix = "/dict.ki/link/"
        guard path.utf8.starts(with: prefix.utf8) else { return nil }
        let name = String(path.dropFirst(prefix.count))
        return isLinkName(name) ? name : nil
    }

    /// Words of the letters a to z and digits joined by single hyphens, as private/server/new-link-name.py makes them:
    /// no dot, slash or percent sign, so that a name leads to its own folder and nowhere else.
    public static func isLinkName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        guard (1...maxLinkName).contains(scalars.count), scalars.first != "-", scalars.last != "-" else { return false }
        return zip(scalars, scalars.dropFirst() + ["a"]).allSatisfy { scalar, next in
            scalar == "-" ? next != "-" : ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar)
        }
    }

    /// A longer name is no name of a link.
    public static let maxLinkName = 128

    /// Whether a link may offer this set: not one of the sets the app ships with ("demo."), which only the public
    /// catalog updates.
    public static func linkMayOffer(_ entry: Entry) -> Bool {
        !entry.id.utf8.starts(with: "demo.".utf8)
    }

    public struct Entry: Sendable, Equatable, Identifiable {
        public let id: String
        public let revision: Int
        /// The format of the set's file. A file of a newer format is listed, but this version of the app cannot take it.
        public let format: Int
        /// The German title, the one every row shows.
        public let de: String
        public let ru: String
        public let en: String?
        public let level: String?
        public let units: Int
        public let size: Int
        public let sha256: String
        /// "sets/<id>.<the first 16 hex digits of sha256>.wortschatz", relative to the catalog.
        public let file: String

        /// Whether this version of the app reads the set's file.
        public var readable: Bool { format == TrainerSetFile.format }

        /// The address of the set's file, beside the catalog at `catalog`.
        public func url(beside catalog: URL) -> URL {
            catalog.deletingLastPathComponent().appending(path: file)
        }
    }

    /// The sets in the catalog's order.
    public let entries: [Entry]

    public init(data: Data) throws {
        guard data.count <= Self.maxBytes,
              let json = try? JSONSerialization.jsonObject(with: data), let top = json as? [String: Any],
              let format = Self.integer(top["format"]) else { throw TrainerCatalogError.unreadable }
        guard format <= Self.format else { throw TrainerCatalogError.newerFormat(format) }
        guard format == Self.format else { throw TrainerCatalogError.damaged("format \(format) is older than this app reads") }
        guard let sets = top["sets"] as? [Any], sets.count <= Self.maxSets else { throw TrainerCatalogError.damaged("no list of sets") }
        var entries: [Entry] = []
        var seen = Set<String>()
        for (index, value) in sets.enumerated() {
            guard let entry = Self.entry(value) else { throw TrainerCatalogError.damaged("set \(index + 1) breaks the rules of a catalog") }
            guard seen.insert(entry.id).inserted else { throw TrainerCatalogError.damaged("the set \(entry.id) stands twice") }
            // A file of an older format than the app reads is passed over: the app refuses it, and no newer app would help.
            if entry.format >= TrainerSetFile.format { entries.append(entry) }
        }
        self.entries = entries
    }

    /// An integer of JSON: not a boolean, which JSONSerialization also gives as a number, and not a fraction.
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let int = value as? Int, Double(int) == number.doubleValue else { return nil }
        return int
    }

    /// A text of the catalog: not empty, not longer than a text of a set may be.
    private static func text(_ value: Any?) -> String? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf16.count <= TrainerSetFile.maxText else { return nil }
        return text
    }

    /// One set of the catalog, or nil when it breaks the rules that make-catalog.py keeps. The path of the file must be
    /// exactly the one make-catalog.py writes, so that it can never lead out of the folder of the sets.
    private static func entry(_ value: Any) -> Entry? {
        guard let object = value as? [String: Any],
              let id = object["id"] as? String, TrainerSetFile.isSetID(id),
              let revision = integer(object["revision"]), revision >= 1,
              let format = integer(object["format"]), format >= 1,
              let title = object["title"] as? [String: Any], let de = text(title["de"]), let ru = text(title["ru"]),
              let units = integer(object["units"]), units >= 1,
              let size = integer(object["size"]), (1...TrainerSetFile.maxBytes).contains(size),
              let sha256 = object["sha256"] as? String, sha256.count == 64,
              sha256.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }),
              let file = object["file"] as? String
        else { return nil }
        // Byte for byte: Swift compares strings as Unicode does, and to it a Kelvin sign equals a capital K.
        let expected = "sets/\(id).\(sha256.prefix(16)).\(TrainerSetFile.fileExtension)"
        guard file.utf8.elementsEqual(expected.utf8) else { return nil }
        let en = title["en"].flatMap(text)
        guard title["en"] == nil || en != nil else { return nil }
        let level = object["level"] as? String
        guard object["level"] == nil || level.map({ TrainerSetFile.isLevel($0) }) == true else { return nil }
        return Entry(id: id, revision: revision, format: format, de: de, ru: ru, en: en, level: level, units: units,
                     size: size, sha256: sha256, file: expected)
    }

    /// The set in a file downloaded for `entry`: of the size and sha256 the catalog names, a file of a set that keeps
    /// the rules, and that set in that revision. Throws `TrainerCatalogError` or `TrainerSetError`.
    public static func set(in data: Data, for entry: Entry) throws -> TrainerSetFile {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == entry.size, digest == entry.sha256 else { throw TrainerCatalogError.mismatch }
        let file = try TrainerSetFile(data: data)
        guard file.id == entry.id, file.revision == entry.revision else { throw TrainerCatalogError.otherSet }
        return file
    }

    /// What the phone has of a set of the catalog.
    public enum State: Sendable, Equatable {
        /// Not on the phone: it can be downloaded.
        case absent
        /// The phone has this revision or a newer one.
        case current
        /// The catalog has a newer revision: the set can be updated.
        case newer
        /// The file the phone lacks, or the newer revision of the set the phone has, is of a newer format than this
        /// version of the app reads.
        case needsNewerApp
    }

    /// `revision`: the highest revision of the set on the phone, the app's own copy and the phone's together, or nil.
    public static func state(of entry: Entry, phone revision: Int?) -> State {
        if let revision, revision >= entry.revision { return .current }
        guard entry.readable else { return .needsNewerApp }
        return revision == nil ? .absent : .newer
    }
}
