import CryptoKit
import DictCore
import Foundation

/// Checks of the files of word sets on samples: what opens and what does not, which copy of a set the trainer shows,
/// and that a set taken away keeps its progress. Part of `dicteval --check-trainer`.
enum TrainerSetsCheck {
    static func run(expect: (Bool, String) -> Void) {
        func unit(_ id: String, near: [String] = [], wrong: [String] = []) -> [String: Any] {
            ["id": id, "de": "das Wort " + id, "ru": "слово", "en": "word", "kind": "noun", "sDe": "Das [Wort].",
             "sRu": "[Слово].", "sEn": "The [word].", "near": near, "answer": "das Wort",
             "wrong": wrong.map { ["unit": $0, "text": "das " + $0] }]
        }
        func file(_ id: String, revision: Int = 1, order: Int = 1, format: Any = 2, units: [[String: Any]],
                  listed: [String]? = nil, node: String? = nil, block: String? = nil, level: Any? = nil) -> Data {
            let blockNode: [String: Any] = ["id": block ?? id + "/01-01", "de": "Block", "ru": "Блок", "children": [],
                                            "units": listed ?? units.map { $0["id"] as! String }]
            let top: [String: Any] = ["id": node ?? id, "de": "Set", "ru": "Набор", "children": [blockNode], "units": []]
            var whole: [String: Any] = ["format": format, "id": id, "revision": revision, "order": order, "node": top, "units": units]
            whole["level"] = level
            return try! JSONSerialization.data(withJSONObject: whole)
        }
        func refusal(_ data: Data) -> TrainerSetError? {
            do {
                _ = try TrainerSetFile(data: data)
                return nil
            } catch let error as TrainerSetError {
                return error
            } catch {
                return .unreadable
            }
        }
        /// A set whose one block stands `levels` levels deep.
        func deep(levels: Int) -> Data {
            var node: [String: Any] = ["id": "demo.a/" + String(repeating: "x/", count: levels - 2) + "b", "de": "Block", "ru": "Блок",
                                       "children": [], "units": ["u1", "u2"]]
            for level in stride(from: levels - 1, to: 1, by: -1) {
                node = ["id": "demo.a/" + String(repeating: "x/", count: level - 2) + "x", "de": "G", "ru": "Г", "children": [node], "units": []]
            }
            let top: [String: Any] = ["id": "demo.a", "de": "Set", "ru": "Набор", "children": [node], "units": []]
            return try! JSONSerialization.data(withJSONObject: ["format": 2, "id": "demo.a", "revision": 1, "order": 1, "node": top,
                                                                "units": [unit("u1"), unit("u2")]])
        }
        func damaged(_ data: Data) -> Bool {
            if case .damaged = refusal(data) { return true }
            return false
        }

        let two = [unit("u1", near: ["u2"], wrong: ["u2"]), unit("u2", near: ["u1"])]
        let good = file("demo.a", units: two)
        let opened = try? TrainerSetFile(data: good)
        expect(refusal(good) == nil && opened?.namespace == "demo" && opened?.units.count == 2
               && (try? TrainerSetFile(data: file("themen", units: two)))?.namespace == "",
               "a file of a set that keeps the rules opens, and its namespace is what stands before the last dot")
        expect(opened?.level == nil && (try? TrainerSetFile(data: file("demo.a", units: two, level: "A1")))?.level == "A1"
               && ["", " A1", "a1", "B3", "A1\nA2", "A1\u{200B}", "\u{2060}", String(repeating: "A", count: 17)].allSatisfy { damaged(file("demo.a", units: two, level: $0)) }
               && damaged(file("demo.a", units: two, level: 1)),
               "a set names its level, one of A1 to C2, or none")
        // The shipped sets exercise only the older choice of tenses.
        func checkForms(_ wrong: [String]?) -> Bool {
            var tenses: [String: Any] = ["present": "wächst", "past": "wuchs", "perfect": "ist gewachsen",
                                         "variants": ["wachst"], "wrongPast": ["wusch", "wich", "wog"],
                                         "wrongPerfect": ["ist gewichen", "ist gewandert", "ist gefallen"]]
            tenses["wrongPresent"] = wrong
            let verb = unit("v").merging(["kind": "verb", "de": "wachsen", "answer": "wachsen",
                                          "forms": "wächst, wuchs, ist gewachsen", "tenses": tenses]) { $1 }
            guard let set = try? TrainerSetFile(data: file("demo.v", units: [verb])), let sample = set.units.first,
                  let decoded = sample.tenses, decoded.wrongPresent == wrong else { return false }
            return TrainerSelfCheck.validForms(sample, data: TrainerData(sets: [set]))
        }
        expect(checkForms(nil) && checkForms(["wachse", "wachsen", "wäscht"]),
               "the preview and odd rungs ask Präsens with wrongPresent and Präteritum without it, alternating with Perfekt")
        expect(!checkForms(["wacht", "wäscht"]) && !checkForms(["wacht", "wäscht", "wacht"])
               && !checkForms(["wacht", "wäscht", "wächst"]) && !checkForms(["wacht", "wäscht", "wachst"]),
               "Präsens needs three distinct mistakes outside the answer and its variants")
        expect(refusal(file("demo.a", format: 3, units: two)) == .newerFormat(3) && damaged(file("demo.a", format: 1, units: two))
               && refusal(Data("{\"id\": \"demo.a\"}".utf8)) == .unreadable && refusal(Data("not a set".utf8)) == .unreadable
               && refusal(Data(count: TrainerSetFile.maxBytes + 1)) == .tooLarge,
               "a newer format asks for a newer app; an older one, a file without a format and a file too large are refused")
        let broken: [(String, Data)] = [
            ("an id that is no file name", file("../a", units: two)),
            ("a set whose node is another", file("demo.a", units: two, node: "demo.b")),
            ("a block outside the set", file("demo.a", units: two, block: "demo.b/01-01")),
            ("an option from another set", file("demo.a", units: [unit("u1", near: ["x9"]), unit("u2")])),
            ("a wrong option that is the unit itself", file("demo.a", units: [unit("u1", wrong: ["u1"]), unit("u2")])),
            ("one unit id twice", file("demo.a", units: [unit("u1"), unit("u1")])),
            ("a unit in no block", file("demo.a", units: two, listed: ["u1"])),
            ("a block listing a unit that is not there", file("demo.a", units: two, listed: ["u1", "u2", "u3"])),
            ("no units", file("demo.a", units: [], listed: [])),
            ("revision 0", file("demo.a", revision: 0, units: two)),
            ("a unit without its sentence", file("demo.a", units: [unit("u1").filter { $0.key != "sDe" }, unit("u2")], listed: ["u1", "u2"])),
            ("a unit id with \"#\", the mark of a check", file("demo.a", units: [unit("u1#prep"), unit("u2")])),
            ("a block listing a unit twice", file("demo.a", units: two, listed: ["u1", "u2", "u1"])),
            ("a text of 3,000 letters", file("demo.a", units: [unit("u1").merging(["de": String(repeating: "a", count: 3_000)]) { $1 }, unit("u2")])),
            ("groups nine levels deep", deep(levels: 9)),
            ("a unit with 257 wrong options", file("demo.a", units: [unit("u1", wrong: Array(repeating: "u2", count: 257)), unit("u2")])),
        ]
        let accepted = broken.filter { !damaged($0.1) }.map(\.0)
        expect(accepted.isEmpty, "a file that breaks the rules is refused as damaged: " + (accepted.isEmpty ? "all \(broken.count) samples" : accepted.joined(separator: ", ")))
        expect(refusal(deep(levels: 8)) == nil && refusal(file("demo.a", units: two, listed: ["u1", "u2"])) == nil
               && refusal(file("demo.a", units: [unit("u1", wrong: Array(repeating: "u2", count: 256)), unit("u2")])) == nil,
               "groups eight levels deep still open, and so do a set whose block lists each word once and a unit with 256 options")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dicteval-sets-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = folder.appendingPathComponent("demo.a.wortschatz")
        try? good.write(to: saved)
        let fromDisk = try? TrainerSetFile(contentsOf: saved)
        var folderRefused = false
        do { _ = try TrainerSetFile(contentsOf: folder) } catch let error as TrainerSetError { folderRefused = error == .unreadable } catch {}
        expect(fromDisk?.id == "demo.a" && folderRefused, "a file of a set opens from the disk, and a folder in its place is refused")

        // Which copy the trainer shows
        func set(_ id: String, revision: Int = 1, order: Int = 1, units: [String]) -> TrainerSetFile {
            try! TrainerSetFile(data: file(id, revision: revision, order: order, units: units.map { unit($0) }))
        }
        let shipped = set("demo.a", revision: 2, units: ["a1"])
        func only(builtIn: [TrainerSetFile], imported: [TrainerSetFile], hidden: Set<String> = []) -> TrainerLibrary.Entry? {
            let shown = TrainerLibrary.shown(builtIn: builtIn, imported: imported, hidden: hidden).shown
            return shown.count == 1 ? shown[0] : nil
        }
        let newerOwn = only(builtIn: [shipped], imported: [set("demo.a", revision: 3, units: ["a1"])])
        let olderOwn = only(builtIn: [shipped], imported: [set("demo.a", revision: 1, units: ["a1"])])
        let sameOwn = only(builtIn: [shipped], imported: [set("demo.a", revision: 2, units: ["a1"])])
        expect(newerOwn?.file.revision == 3 && newerOwn?.isBuiltIn == false && newerOwn?.hasBuiltIn == true && newerOwn?.hasImported == true
               && olderOwn?.file.revision == 2 && olderOwn?.isBuiltIn == true && olderOwn?.hasImported == true
               && sameOwn?.isBuiltIn == false,
               "of two copies of a set the trainer shows the higher revision, and on a tie the one opened on the phone")
        expect(TrainerLibrary.shown(builtIn: [shipped], imported: [], hidden: ["demo.a"]).shown.isEmpty
               && TrainerLibrary.shown(builtIn: [shipped], imported: [set("demo.a", revision: 3, units: ["a1"])], hidden: ["demo.a"]).shown.isEmpty
               && only(builtIn: [shipped], imported: [set("demo.a", revision: 3, units: ["a1"])], hidden: ["demo.b"]) != nil,
               "a hidden set is not shown, whichever copy it has, and hiding another set leaves it")
        let order = TrainerLibrary.shown(builtIn: [set("demo.b", order: 2, units: ["b1"]), set("demo.a", order: 3, units: ["a1"])],
                                         imported: [set("x.c", order: 1, units: ["c1"]), set("themen", order: 5, units: ["t1"]),
                                                    set("x.d", order: 0, units: ["d1"])],
                                         hidden: []).shown.map(\.id)
        expect(order == ["themen", "x.d", "x.c", "demo.b", "demo.a"],
               "the learner's own sets come first and those the app ships with last; the sets of a folder stand together in their order: \(order)")
        // demo.a has a newer copy on the phone and is hidden; demo.b has the words of x.d and is left out.
        let builtInSets = [set("demo.b", order: 2, units: ["b1"]), shipped]
        let phoneSets = [set("x.c", order: 1, units: ["c1"]), set("demo.a", revision: 3, units: ["a1"]), set("x.d", units: ["b1", "d2"])]
        let listed = TrainerLibrary.all(builtIn: builtInSets, imported: phoneSets)
        let library = TrainerLibrary.shown(builtIn: builtInSets, imported: phoneSets, hidden: ["demo.a"])
        let own = listed.first { $0.id == "demo.a" }
        expect(listed.map(\.id) == ["x.c", "x.d", "demo.a", "demo.b"] && own?.file.revision == 3 && own?.hasBuiltIn == true
               && library.shown.map(\.id) == ["x.c", "x.d"] && library.clashing.map(\.id) == ["demo.b"],
               "Settings lists every set as the copy the trainer would show, a hidden one and one left out in their places: \(listed.map(\.id))")
        let clash = TrainerLibrary.shown(builtIn: [shipped], imported: [set("x.d", units: ["a1", "d2"])], hidden: [])
        expect(clash.shown.map(\.id) == ["x.d"] && clash.clashing.map(\.id) == ["demo.a"]
               && TrainerLibrary.conflict(of: shipped, with: [set("x.e", units: ["e1"]), set("x.d", units: ["a1"])])?.id == "x.d"
               && TrainerLibrary.conflict(of: shipped, with: [set("demo.a", revision: 5, units: ["a1"])]) == nil,
               "a set whose units are those of a set before it is left out; a copy of the same set is no clash")
        let data = TrainerData(sets: [set("x.c", units: ["c1", "c2"]), set("demo.a", units: ["a1"])])
        expect(data.nodes.map(\.id) == ["x.c", "demo.a"] && data.units.count == 3 && data.unitIDs(under: data.nodes[0]) == ["c1", "c2"],
               "the trainer reads the sets together, in the order given")

        // A set taken away keeps its progress
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var progress = TrainerProgress()
        for id in ["in", "out"] {
            progress.record(id, correct: true, now: start)
            progress.record(id, correct: true, now: start)
        }
        progress.openChecks(["in": [.preposition], "out": [.preposition]], now: start)
        expect(progress.pauseChecks(except: [:], shown: { $0 == "in" }) && progress.checks(of: "in") == ["in"]
               && progress[Check.preposition("in")].step == 1
               && progress.checks(of: "out") == ["out", Check.preposition("out")] && progress["out"].step == 2,
               "a word shown without its exercise pauses that check and keeps its ladder; a word of a set taken away keeps everything")

        // The catalog of the server and a file downloaded from it
        let fileData = file("demo.a", revision: 3, units: two)
        let digest = SHA256.hash(data: fileData).map { String(format: "%02x", $0) }.joined()
        func catalogEntry(_ id: String = "demo.a", revision: Any = 3, format: Any = 2, size: Any? = nil, sha: String? = nil,
                          file path: String? = nil, title: Any? = nil, level: Any? = nil, units: Any = 2) -> [String: Any] {
            let sha = sha ?? digest
            var entry: [String: Any] = ["id": id, "revision": revision, "format": format, "units": units,
                                        "size": size ?? fileData.count, "sha256": sha,
                                        "title": title ?? ["de": "Set", "ru": "Набор", "en": "Set"],
                                        "file": path ?? "sets/\(id).\(sha.prefix(16)).wortschatz"]
            entry["level"] = level
            return entry
        }
        func catalog(_ sets: [[String: Any]], format: Any = 1) -> Data {
            try! JSONSerialization.data(withJSONObject: ["format": format, "sets": sets])
        }
        func catalogRefusal(_ data: Data) -> TrainerCatalogError? {
            do {
                _ = try TrainerCatalog(data: data)
                return nil
            } catch let error as TrainerCatalogError {
                return error
            } catch {
                return .unreadable
            }
        }
        func catalogDamaged(_ entry: [String: Any]) -> Bool {
            if case .damaged = catalogRefusal(catalog([entry])) { return true }
            return false
        }
        let read = try? TrainerCatalog(data: catalog([catalogEntry(level: "A1"), catalogEntry("x.old", format: 1),
                                                       catalogEntry("x.b", format: 3)]))
        let first = read?.entries.first
        expect(read?.entries.map(\.id) == ["demo.a", "x.b"] && first?.de == "Set" && first?.ru == "Набор" && first?.en == "Set"
               && first?.level == "A1" && first?.readable == true && read?.entries.last?.readable == false
               && first?.url(beside: TrainerCatalog.address).absoluteString
                   == "https://mobiusprompt.com/dict.ki/sets/demo.a.\(digest.prefix(16)).wortschatz",
               "a catalog lists its sets in its order, a set of a newer format too, one of an older format not, each file beside the catalog")
        expect(catalogRefusal(catalog([], format: 2)) == .newerFormat(2) && catalogRefusal(Data("[]".utf8)) == .unreadable
               && catalogRefusal(Data("{\"format\": true, \"sets\": []}".utf8)) == .unreadable
               && catalogRefusal(Data(count: TrainerCatalog.maxBytes + 1)) == .unreadable
               && catalogRefusal(catalog([catalogEntry(), catalogEntry()])).map { if case .damaged = $0 { true } else { false } } == true,
               "a catalog of a newer format asks for a newer app; no catalog, too large a one or a set twice is refused")
        let wrongEntries: [(String, [String: Any])] = [
            ("a path that leads elsewhere", catalogEntry(file: "sets/../../link/x/sets/demo.a.\(digest.prefix(16)).wortschatz")),
            ("a path of another set", catalogEntry(file: "sets/demo.b.\(digest.prefix(16)).wortschatz")),
            ("an absolute address", catalogEntry(file: "https://example.com/demo.a.wortschatz")),
            ("an id with a slash", catalogEntry("demo/a")),
            ("an id that starts with a dot", catalogEntry(".demo")),
            ("revision 0", catalogEntry(revision: 0)),
            ("a revision that is a boolean", catalogEntry(revision: true)),
            ("a revision that is a fraction", catalogEntry(revision: 2.5)),
            ("format 0", catalogEntry(format: 0)),
            ("size 0", catalogEntry(size: 0)),
            ("a size past what the app reads", catalogEntry(size: TrainerSetFile.maxBytes + 1)),
            ("a hash in capitals", catalogEntry(sha: digest.uppercased())),
            ("a short hash", catalogEntry(sha: String(digest.prefix(63)))),
            ("no Russian title", catalogEntry(title: ["de": "Set"])),
            ("an empty German title", catalogEntry(title: ["de": " ", "ru": "Набор"])),
            ("an English title that is no text", catalogEntry(title: ["de": "Set", "ru": "Набор", "en": 1])),
            ("a level that is not one of A1 to C2", catalogEntry(level: "a1")),
            ("no units", catalogEntry(units: 0)),
            ("the path in another spelling of the same letters, a Kelvin sign for K",
             catalogEntry("demo.K", file: "sets/demo.\u{212A}.\(digest.prefix(16)).wortschatz")),
        ]
        let passed = wrongEntries.filter { !catalogDamaged($0.1) }.map(\.0)
            + (catalogDamaged(catalogEntry("demo.K")) ? ["the set demo.K with its own path"] : [])
        expect(passed.isEmpty, "a set of the catalog that breaks its rules makes it damaged: \(passed.isEmpty ? "all refused" : passed.joined(separator: ", "))")
        if let first {
            let taken = try? TrainerCatalog.set(in: fileData, for: first)
            func downloadRefusal(_ data: Data, _ entry: TrainerCatalog.Entry) -> String {
                do { _ = try TrainerCatalog.set(in: data, for: entry); return "taken" } catch { return "\(error)" }
            }
            var changed = fileData
            changed[changed.count - 2] ^= 1
            let otherRevision = try? TrainerCatalog(data: catalog([catalogEntry(revision: 4)]))
            expect(taken?.id == "demo.a" && taken?.revision == 3
                   && downloadRefusal(changed, first) == "\(TrainerCatalogError.mismatch)"
                   && downloadRefusal(fileData + Data(" ".utf8), first) == "\(TrainerCatalogError.mismatch)"
                   && otherRevision.map { downloadRefusal(fileData, $0.entries[0]) } == "\(TrainerCatalogError.otherSet)",
                   "a downloaded file is taken only as the catalog names it: its size, its hash, that set in that revision")
            let newer = read!.entries[1]
            expect(TrainerCatalog.state(of: first, phone: nil) == .absent && TrainerCatalog.state(of: first, phone: 3) == .current
                   && TrainerCatalog.state(of: first, phone: 5) == .current && TrainerCatalog.state(of: first, phone: 2) == .newer
                   && TrainerCatalog.state(of: newer, phone: nil) == .needsNewerApp
                   && TrainerCatalog.state(of: newer, phone: newer.revision - 1) == .needsNewerApp
                   && TrainerCatalog.state(of: newer, phone: newer.revision) == .current,
                   "a set of the catalog is downloaded when the phone lacks it, updated when the catalog's is newer; a newer format, new or an update, waits for the app")
        }

        // Links to sets: the address a tap opens, and the catalog behind it
        let site = "https://mobiusprompt.com/dict.ki/link/"
        let links: [(String, String?)] = [
            (site + "eins-zwei-drei-vier/", "eins-zwei-drei-vier"), (site + "eins-zwei-drei-vier", "eins-zwei-drei-vier"),
            ("https://www.mobiusprompt.com/dict.ki/link/probe/", "probe"), ("HTTPS://MobiusPrompt.com/dict.ki/link/probe/", "probe"),
            (site + "probe/?from=mail#top", "probe"), (site + "a1", "a1"),
            ("http://mobiusprompt.com/dict.ki/link/probe/", nil), ("https://mobiusprompt.com:8443/dict.ki/link/probe/", nil),
            ("https://user@mobiusprompt.com/dict.ki/link/probe/", nil), ("https://example.com/dict.ki/link/probe/", nil),
            ("https://mobiusprompt.com.example.com/dict.ki/link/probe/", nil), (site, nil), (site + "/", nil),
            (site + "probe/catalog.json", nil), (site + "probe/sets/x.wortschatz", nil), (site + "..", nil),
            (site + "%2e%2e", nil), (site + "eins%2Dzwei", nil), (site + "Probe/", nil), (site + "pro_be/", nil),
            (site + "-probe/", nil), (site + "probe-/", nil), (site + "eins--zwei/", nil), (site + "probe%2F..", nil),
            (site + String(repeating: "a", count: TrainerCatalog.maxLinkName + 1), nil),
            ("https://mobiusprompt.com/dict.ki/links/probe/", nil), ("https://mobiusprompt.com/dict.ki/link-probe/", nil),
            ("https://mobiusprompt.com/DICT.KI/link/probe/", nil), ("https://mobiusprompt.com/x/dict.ki/link/probe/", nil),
            ("https://mobiusprompt.com:/dict.ki/link/probe/", nil), ("https://mobiusprompt.com:443/dict.ki/link/probe/", nil),
            ("https://mobiusprompt.com:18446744073709551616/dict.ki/link/probe/", nil),
            ("https://mobiusprompt%2Ecom/dict.ki/link/probe/", nil), ("https://@mobiusprompt.com/dict.ki/link/probe/", nil),
            ("https://user:pw@mobiusprompt.com/dict.ki/link/probe/", nil), ("https://mobiusprompt.com./dict.ki/link/probe/", nil),
            ("mobiusprompt.com/dict.ki/link/probe/", nil), ("https:mobiusprompt.com/dict.ki/link/probe/", nil),
        ]
        let misread = links.filter { address, name in URL(string: address).flatMap { TrainerCatalog.linkName(in: $0) } != name }
        expect(misread.isEmpty, "a link to sets is the site's /dict.ki/link/<name>, its name words of a-z and digits: \(misread.isEmpty ? "all read rightly" : misread.map(\.0).joined(separator: ", "))")
        let local = URL(string: "http://127.0.0.1:8765/dict.ki/catalog.json")!
        expect(TrainerCatalog.linkCatalog("probe").absoluteString == "https://mobiusprompt.com/dict.ki/link/probe/catalog.json"
               && TrainerCatalog.linkCatalog("probe", beside: local).absoluteString == "http://127.0.0.1:8765/dict.ki/link/probe/catalog.json",
               "the catalog of a link lies beside the public catalog, at link/<name>/catalog.json")
        let linked = try? TrainerCatalog(data: catalog([catalogEntry("demo.a"), catalogEntry("own.b"), catalogEntry("demox.c")]))
        expect(linked?.entries.map(TrainerCatalog.linkMayOffer) == [false, true, true],
               "a link offers no set of the app's own (demo.), which only the public catalog updates")
    }
}
