import DictCore
import Foundation
import FoundationModels
import HuggingFace

// Usage: dicteval <dict.sqlite> <model|none> [ru|en] [--verbose] [--always] [--ask "<word>" "<question>"] [--lookup "<input>"]
//                 [--phrase-ask "<phrase>" ["<question>"...]] [--first-answer]
//        dicteval --check-model-delete
//        dicteval --check-download
//        dicteval --check-fetch <model>
//        dicteval --check-trainer <file or folder of sets>...
//        dicteval --model-status
let args = Array(CommandLine.arguments.dropFirst())

// What the app would show for each open model on this machine: the size of its files, how much of the files of its
// list is in place for the commit the app loads, which of them are lacking, and the status.
if args.first == "--model-status" {
    for choice in ModelChoice.allCases where choice.isMLX {
        let stored = Double(ModelProvider.shared.storedBytes(of: choice)) / 1_000_000_000
        let inPlace = Double(ModelProvider.shared.bytesInPlace(of: choice)) / 1_000_000_000
        let share = inPlace / (choice.downloadGB ?? 1) * 100
        let weights = ModelProvider.shared.weightsStored(choice) ? "all weights there" : "weights missing"
        let lacking = choice.manifest.flatMap { list in list.folder().map { list.lacking(in: $0).map(\.name) } } ?? []
        print(String(format: "%@: %.2f GB stored, %.2f GB in place at commit %@ (%.0f%% of the known size), %@, %@, status: ", choice.rawValue,
                     stored, inPlace, String((choice.commit ?? "?").prefix(8)), share, weights,
                     lacking.isEmpty ? "every file of the list there" : "lacking \(lacking)"),
              await ModelProvider.shared.status(of: choice))
    }
    exit(0)
}

/// Why `--check-fetch` does not run for a model; nil when it may. The check runs the app's own download, which must
/// find the weights of the commit the app loads in place: without them it would download gigabytes by itself. Until
/// 26 December 2026 the weights of the branch "main" were looked for, and the download was of the pinned commit (the
/// review of that day). `cacheRoot` replaces the library's download folder, for the self-check.
func fetchCheckRefusal(_ list: SnapshotManifest, cacheRoot: URL? = nil) -> String? {
    guard !ModelProvider.weightsStored(list, cacheRoot: cacheRoot) else { return nil }
    return "the weights of commit \(list.commit.prefix(12))… are not on this machine in full: fetch not run, nothing is downloaded"
}

// Self-check of deleting a downloaded model, on a made-up download folder in the temporary directory, and of the space
// a download lacks, the memory estimate and the removal of downloads left over in the temporary folder; of what makes
// a model ready (the list of its snapshot), which copy of a model stays when the folders of models join and how its
// files are brought together, and what becomes of downloads of another commit than the app loads, of files in place
// and of what the app kept about a download; and of how a failed answer or operation reads. It touches no real model.
// The made-up snapshots of the open models have the sizes of the real ones, with no room taken: only the length of a
// large file is set.
// Usage: dicteval --check-model-delete
if args.first == "--check-model-delete" {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("dicteval-delete-check-\(UUID().uuidString)")
    /// Ends the check, and removes its folder first: `exit` runs no `defer`, and the made-up weights there have the
    /// lengths of real ones.
    func finish(_ code: Int32) -> Never {
        try? fm.removeItem(at: root)
        exit(code)
    }
    // Each line goes out as it is printed: a made-up folder that cannot be built ends the check on the spot, and the
    // lines before it say how far it came.
    setvbuf(stdout, nil, _IOLBF, 0)
    func put(_ path: String, bytes: Int) throws {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
    }
    var failures = 0
    func expect(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { failures += 1 } }
    let id = "some-org/some-model"
    try put("models--some-org--some-model/blobs/weights", bytes: 3_000_000)
    try put("models--some-org--some-model/blobs/half.incomplete", bytes: 1_000_000)
    try put("models--some-org--some-model/refs/main", bytes: 40)
    let snapshot = root.appendingPathComponent("models--some-org--some-model/snapshots/abc")
    try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: snapshot.appendingPathComponent("model.safetensors").path, withDestinationPath: "../../blobs/weights")
    try put(".metadata/models--some-org--some-model/main.json", bytes: 100)
    try put(".locks/models--some-org--some-model/blobs/weights.lock", bytes: 0)
    try put("models--some-org--some-model-large/blobs/weights", bytes: 2_000_000)   // another model with a similar name
    try put("models--other-org--other/blobs/weights", bytes: 2_000_000)

    let stored = ModelProvider.storedBytes(forModelID: id, cacheRoot: root)
    expect(stored >= 4_000_000 && stored < 4_200_000, "size counts the files once, without the links: \(stored) bytes")
    expect(ModelProvider.storedBytes(forModelID: "not a model name", cacheRoot: root) == 0, "an identifier that is not a model name has no files")
    expect((try? ModelProvider.removeStorage(forModelID: "not a model name", cacheRoot: root)) == 0, "…and deleting it removes nothing")
    expect(fm.fileExists(atPath: root.appendingPathComponent("models--some-org--some-model/blobs/weights").path), "the model is still there before deleting it")
    let freed = try ModelProvider.removeStorage(forModelID: id, cacheRoot: root)
    expect(freed == stored, "deleting reports the freed size: \(freed) bytes")
    for gone in ["models--some-org--some-model", ".metadata/models--some-org--some-model", ".locks/models--some-org--some-model"] {
        expect(!fm.fileExists(atPath: root.appendingPathComponent(gone).path), "removed: \(gone)")
    }
    for kept in ["models--some-org--some-model-large/blobs/weights", "models--other-org--other/blobs/weights", ".metadata", ".locks"] {
        expect(fm.fileExists(atPath: root.appendingPathComponent(kept).path), "kept: \(kept)")
    }
    expect(ModelProvider.storedBytes(forModelID: id, cacheRoot: root) == 0, "nothing is stored after deleting")
    expect((try? ModelProvider.removeStorage(forModelID: id, cacheRoot: root)) == 0, "deleting again is harmless")

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    func there(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }
    /// A file of exactly `bytes` bytes. A small one is written; of a large one only the length is set, so that the
    /// weights of a real model, gigabytes of them, are made in no time and take no room.
    func file(_ url: URL, bytes: Int64) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: url)
        guard bytes > 1_000_000 else { return try Data(count: Int(bytes)).write(to: url) }
        fm.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(bytes))
        try handle.close()
    }
    /// An index of weights as the loader reads it, which names `weights`, made `bytes` long with blanks.
    func index(naming weights: [String], bytes: Int64) -> Data {
        let map = weights.enumerated().map { "\"layer.\($0.offset)\": \"\($0.element)\"" }.joined(separator: ", ")
        let text = "{\"metadata\": {}, \"weight_map\": {\(map)}}"
        return Data((text + String(repeating: " ", count: max(0, Int(bytes) - text.utf8.count))).utf8)
    }
    /// Plants the files of a list in the snapshot folder of its commit under `hub`: linked to files in `blobs/` as the
    /// library stores them, or as real files (`real`); without `lacking`, with `sizes` in place of the list's, and
    /// with `indexData` in place of an index that names the weights of the list.
    func plantListed(_ list: SnapshotManifest, in hub: URL, real: Bool = false, lacking: Set<String> = [], sizes: [String: Int64] = [:],
                     indexData: Data? = nil) throws {
        guard let snapshot = list.folder(in: hub) else { return }
        let blobs = snapshot.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("blobs")
        try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
        for item in list.files where !lacking.contains(item.name) {
            let bytes = sizes[item.name] ?? item.size
            let blob = "\(list.commit.prefix(6))-\(item.name)"
            let entry = snapshot.appendingPathComponent(item.name)
            let place = real ? entry : blobs.appendingPathComponent(blob)
            try? fm.removeItem(at: entry)
            if item.name == "model.safetensors.index.json" {
                try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
                try (indexData ?? index(naming: list.weights.map(\.name), bytes: bytes)).write(to: place)
            } else {
                try file(place, bytes: bytes)
            }
            if !real { try fm.createSymbolicLink(atPath: entry.path, withDestinationPath: "../../blobs/\(blob)") }
        }
    }

    // What makes an open model ready: the snapshot of its commit holds every file of its list, each with its exact
    // size, and an index of the weights that parses and names them (`SnapshotManifest`). Here a made-up model with a
    // list as each open model of the app has one. Weights of one byte, a snapshot without its chat template or the
    // configuration of its tokenizer, and an index that does not parse passed for a model before.
    let commit = String(repeating: "a1", count: 20)
    let listed = SnapshotManifest(repo: "test/listed", commit: commit, files: [
        .init("config.json", 10), .init("generation_config.json", 15), .init("tokenizer.json", 20), .init("tokenizer_config.json", 30),
        .init("chat_template.jinja", 40), .init("model.safetensors.index.json", 120), .init("model.safetensors", 3_000)])
    let listedBytes: Int64 = 3_235
    var listedHubs = 0
    func listedHub() -> URL {
        listedHubs += 1
        return root.appendingPathComponent("listed\(listedHubs)")
    }
    /// Whether the made-up model is there in full, whether its weights are, and the bytes of it in place.
    func listedState(_ hub: URL) -> [Int64] {
        [ModelProvider.isStoredInFull(listed, cacheRoot: hub) ? 1 : 0, ModelProvider.weightsStored(listed, cacheRoot: hub) ? 1 : 0,
         ModelProvider.bytesInPlace(listed, cacheRoot: hub)]
    }
    var hub = listedHub()
    try plantListed(listed, in: hub)
    expect(listedState(hub) == [1, 1, listedBytes], "a snapshot that holds every file of its list, each of its size, is a model in full")
    hub = listedHub()
    try plantListed(listed, in: hub, real: true)
    expect(listedState(hub) == [1, 1, listedBytes], "also when its files are real files, not links")
    for name in ["config.json", "generation_config.json", "tokenizer.json", "tokenizer_config.json", "chat_template.jinja", "model.safetensors.index.json"] {
        hub = listedHub()
        try plantListed(listed, in: hub, lacking: [name])
        expect(listedState(hub) == [0, 1, listedBytes - (listed.file(name)?.size ?? 0)],
               "without \(name) it is not a model in full; its weights are in place, and that file alone is to fetch")
    }
    hub = listedHub()
    try plantListed(listed, in: hub, lacking: ["model.safetensors"])
    expect(listedState(hub) == [0, 0, listedBytes - 3_000], "without its weights it is not")
    for (bytes, what) in [(Int64(1), "of one byte"), (2_999, "a byte short"), (3_001, "a byte too long"), (0, "that are empty")] {
        hub = listedHub()
        try plantListed(listed, in: hub, sizes: ["model.safetensors": bytes])
        expect(listedState(hub) == [0, 0, listedBytes - 3_000], "weights \(what) are no weights, and none of their bytes count as in place")
    }
    hub = listedHub()
    try plantListed(listed, in: hub, sizes: ["tokenizer_config.json": 29])
    expect(listedState(hub) == [0, 1, listedBytes - 30], "a small file cut short is not the commit's file")
    hub = listedHub()
    try plantListed(listed, in: hub, indexData: Data(String(repeating: "x", count: 120).utf8))
    expect(listedState(hub) == [0, 1, listedBytes - 120], "an index of the right size that does not parse is no index: the loader fails on it")
    hub = listedHub()
    try plantListed(listed, in: hub, indexData: index(naming: ["model-00001-of-00002.safetensors"], bytes: 120))
    expect(listedState(hub) == [0, 1, listedBytes - 120], "nor is one that names other weights than the list's")
    hub = listedHub()
    try plantListed(listed, in: hub, indexData: index(naming: [], bytes: 120))
    expect(listedState(hub) == [0, 1, listedBytes - 120], "nor one that names none")
    hub = listedHub()
    try plantListed(listed, in: hub)
    try fm.removeItem(at: hub.appendingPathComponent("models--test--listed/blobs/a1a1a1-model.safetensors"))
    expect(listedState(hub) == [0, 0, listedBytes - 3_000], "a link whose file is gone is neither weights nor bytes in place")
    let plain = SnapshotManifest(repo: "test/plain", commit: commit, files: [.init("config.json", 10), .init("tokenizer.json", 20), .init("model.safetensors", 3_000)])
    hub = listedHub()
    try plantListed(plain, in: hub)
    let plainWhole = ModelProvider.isStoredInFull(plain, cacheRoot: hub)
    try index(naming: ["other.safetensors"], bytes: 80).write(to: hub.appendingPathComponent("models--test--plain/snapshots/\(commit)/model.safetensors.index.json"))
    expect(plainWhole && !ModelProvider.isStoredInFull(plain, cacheRoot: hub),
           "a list without an index asks for none, but an index that is there must name the weights of the list: the loader follows it")
    let badCommit = SnapshotManifest(repo: "test/listed", commit: "../x", files: listed.files)
    let badRepo = SnapshotManifest(repo: "not a model name", commit: commit, files: listed.files)
    expect(!ModelProvider.isStoredInFull(badCommit, cacheRoot: hub) && ModelProvider.bytesInPlace(badCommit, cacheRoot: hub) == 0
           && !ModelProvider.isStoredInFull(badRepo, cacheRoot: hub) && ModelProvider.bytesInPlace(badRepo, cacheRoot: hub) == 0,
           "a commit that is a path, or an identifier that is no repository, has nothing in place")

    // Before a download fetches the small files, those that are there but are not the commit's go, with what they link
    // to: the library takes any file it finds in the snapshot folder for downloaded, and would never fetch them again.
    hub = listedHub()
    try plantListed(listed, in: hub, sizes: ["tokenizer.json": 7, "model.safetensors": 100], indexData: Data("{".utf8))
    if let folder = listed.folder(in: hub) {
        let blobs = hub.appendingPathComponent("models--test--listed/blobs")
        listed.removeBrokenSmallFiles(in: folder)
        expect(!there(folder.appendingPathComponent("tokenizer.json")) && !there(blobs.appendingPathComponent("a1a1a1-tokenizer.json"))
               && !there(folder.appendingPathComponent("model.safetensors.index.json")) && !there(blobs.appendingPathComponent("a1a1a1-model.safetensors.index.json")),
               "a small file cut short and an index that does not parse are removed with what they link to, to be fetched anew")
        expect(there(folder.appendingPathComponent("config.json")) && there(blobs.appendingPathComponent("a1a1a1-config.json"))
               && there(folder.appendingPathComponent("chat_template.jinja")) && there(blobs.appendingPathComponent("a1a1a1-model.safetensors")),
               "the whole files stay, and the weights are left to their own download")
    }
    hub = listedHub()
    try plantListed(listed, in: hub, real: true, sizes: ["chat_template.jinja": 3])
    if let folder = listed.folder(in: hub) {
        listed.removeBrokenSmallFiles(in: folder)
        expect(!there(folder.appendingPathComponent("chat_template.jinja")) && there(folder.appendingPathComponent("tokenizer_config.json"))
               && there(folder.appendingPathComponent("model.safetensors")), "a real file cut short goes the same way, and the real files beside it stay")
    }

    // The list of each open model: of the commit the app loads, with the files the loader reads, and such that a
    // download fetches every file of it.
    for choice in ModelChoice.allCases {
        guard choice.isMLX else {
            expect(choice.manifest == nil, "\(choice.rawValue): no files to list")
            continue
        }
        guard let list = choice.manifest, let gb = choice.downloadGB else {
            expect(false, "\(choice.rawValue): an open model has a list")
            continue
        }
        let names = Set(list.files.map(\.name))
        let total = list.files.reduce(Int64(0)) { $0 + $1.size }
        expect(list.commit == choice.commit && list.repo == ModelProvider.shared.repoID(of: choice) && names.count == list.files.count
               && names.isSuperset(of: ["config.json", "tokenizer.json", "tokenizer_config.json", "model.safetensors.index.json", "model.safetensors"])
               && list.files.allSatisfy { $0.size > 0 },
               "\(choice.rawValue): the list is of the pinned commit, with the configuration, the tokenizer and its configuration, the index and the weights")
        expect(list.smallFiles.allSatisfy { small in ModelProvider.smallFilePatterns.contains { fnmatch($0, small.name, 0) == 0 } }
               && !list.weights.isEmpty && list.weights.allSatisfy { fnmatch("*.safetensors", $0.name, 0) == 0 },
               "\(choice.rawValue): a download fetches every file of the list, the small ones by the library's patterns, the weights by the system")
        expect(Double(total) <= gb * 1_000_000_000 && Double(total) >= gb * 950_000_000,
               "\(choice.rawValue): the size its row names covers the list, \(total) bytes")
    }
    expect([ModelChoice.gemma4_e4b, .gemma4_e2b, .qwen35_2b].allSatisfy { $0.manifest?.file("chat_template.jinja") != nil }
           && ModelChoice.qwen3_4b.manifest?.file("chat_template.jinja") == nil
           && [ModelChoice.gemma4_e4b, .gemma4_e2b].allSatisfy { $0.manifest?.file("generation_config.json") != nil },
           "the chat template is asked for where the commit has it as a file of its own, and Gemma's generation settings too")
    expect(ModelChoice.manifests.count == 4 && ModelChoice.manifests.allSatisfy { $0.key == $0.value.repo }, "the lists are found by repository")

    // A file of the weights downloaded by the system goes into the library's download folder as the library itself
    // stores a file: under its etag in blobs/, linked from the snapshot folder of its commit.
    let downloads = ModelDownloads.forCheck(cacheRoot: root, pauseFolder: root.appendingPathComponent("pauses"))
    let etag = String(repeating: "0f", count: 32)
    let job = ModelDownloads.Job(repo: "test/placed", commit: commit, path: "model.safetensors", etag: etag, size: 3_000)
    let placedList = SnapshotManifest(repo: "test/placed", commit: commit, files: [.init("model.safetensors", 3_000)])
    try put("incoming/weights", bytes: 3_000)
    expect(!downloads.isPlaced(job), "a file not downloaded is not in place")
    try downloads.place(root.appendingPathComponent("incoming/weights"), job)
    expect(fm.fileExists(atPath: root.appendingPathComponent("models--test--placed/blobs/\(etag)").path), "the file lies under its etag")
    expect((try? fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent("models--test--placed/snapshots/\(commit)/model.safetensors").path))
           == "../../blobs/\(etag)", "the snapshot folder links to it as the library does")
    expect(!fm.fileExists(atPath: root.appendingPathComponent("incoming/weights").path), "it was moved, not copied")
    expect(downloads.isPlaced(job), "then it is in place")
    expect(ModelProvider.weightsStored(placedList, cacheRoot: root), "and the weights of the model are complete")
    let bigger = ModelDownloads.Job(repo: "test/placed", commit: commit, path: "model.safetensors", etag: etag, size: 4_000)
    expect(!downloads.isPlaced(bigger), "a file of another size is not the file")
    let held = ModelDownloads.forCheck(cacheRoot: root, pauseFolder: root.appendingPathComponent("pauses"), manifests: ["test/placed": placedList])
    let longer = SnapshotManifest(repo: "test/placed", commit: commit, files: [.init("model.safetensors", 4_000)])
    let heldLonger = ModelDownloads.forCheck(cacheRoot: root, pauseFolder: root.appendingPathComponent("pauses"), manifests: ["test/placed": longer])
    expect(held.isPlaced(job) && held.isPlaced(bigger) && !heldLonger.isPlaced(job),
           "for a model with a list, the size the list gives decides, as it does for readiness")
    try put("incoming/again", bytes: 3_000)
    try downloads.place(root.appendingPathComponent("incoming/again"), job)
    expect(downloads.isPlaced(job), "placing a file again replaces it")
    for (bad, what) in [("../evil", "a name that leads out"), ("sub/model.safetensors", "a name with a folder"), (".hidden", "a hidden name")] {
        let wrong = ModelDownloads.Job(repo: "test/placed", commit: commit, path: bad, etag: etag, size: 1)
        expect((try? ModelDownloads.validate(wrong)) == nil, "refused: \(what)")
    }
    expect((try? ModelDownloads.validate(ModelDownloads.Job(repo: "test/placed", commit: "main", path: "model.safetensors", etag: etag, size: 1))) == nil,
           "refused: a branch in place of a commit")
    expect((try? ModelDownloads.validate(ModelDownloads.Job(repo: "test/placed", commit: commit, path: "model.safetensors", etag: "../x", size: 1))) == nil,
           "refused: an etag that is a path")

    // The downloads of the weights are those of the list, and the repository must list them as the list has them.
    guard let e2b = ModelChoice.gemma4_e2b.manifest else { print("FAIL no open model"); finish(1) }
    let sha = "038e39a37a7667373d2c3991375446b10c96ae1d717a68674870343db376b76e"
    func listing(_ weights: String) throws -> [HuggingFace.Git.TreeEntry] {
        let config = #"{"type": "file", "path": "config.json", "oid": "1f8a26de63cd505f2fb5c98ad3f08f3e7f47a9de", "size": 6395}"#
        return try JSONDecoder().decode([HuggingFace.Git.TreeEntry].self, from: Data("[\(config), \(weights)]".utf8))
    }
    let large = #"{"type": "file", "path": "model.safetensors", "oid": "abc", "size": 135, "lfs": {"oid": "\#(sha)", "size": 3550670554, "pointerSize": 135}}"#
    let jobs = (try? ModelProvider.weightJobs(e2b, entries: listing(large))) ?? []
    expect(jobs.count == 1 && jobs.first?.path == "model.safetensors" && jobs.first?.size == 3_550_670_554 && jobs.first?.etag == sha
           && jobs.first?.commit == e2b.commit && jobs.first?.repo == e2b.repo,
           "the weights to download are those of the list, at its commit, under the SHA-256 the repository names them by")
    expect((try? ModelProvider.weightJobs(e2b, entries: listing(large.replacingOccurrences(of: "3550670554", with: "3550670555")))) == nil,
           "a repository that lists the weights with another size is not the one the app was checked with: nothing of it is downloaded")
    expect((try? ModelProvider.weightJobs(e2b, entries: listing(#"{"type": "directory", "path": "model.safetensors", "oid": "def", "size": 0}"#))) == nil
           && (try? ModelProvider.weightJobs(e2b, entries: [])) == nil, "nor is one that does not list them as a file")

    // Every open model is pinned to a commit of its repository, and its files are looked for in the snapshot folder of
    // that commit: a model downloaded at its commit is found there, though no branch "main" in the cache names it.
    for choice in ModelChoice.allCases {
        let pinned = choice.commit?.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil
        expect(pinned == choice.isMLX && choice.configuredRevision == choice.commit,
               "\(choice.rawValue): \(choice.isMLX ? "the library loads the pinned commit" : "nothing to pin")")
    }
    expect(ModelProvider.snapshotFolder(forModelID: "test/placed", commit: commit, cacheRoot: root).standardizedFileURL
           == root.appendingPathComponent("models--test--placed/snapshots/\(commit)").standardizedFileURL
           && !fm.fileExists(atPath: root.appendingPathComponent("models--test--placed/refs/main").path),
           "the files of a pinned model are in the snapshot folder of its commit, which no branch names")
    expect(ModelProvider.snapshotFolder(forModelID: "test/placed", commit: "../x", cacheRoot: root) == root
           && ModelProvider.snapshotFolder(forModelID: "not a model name", commit: commit, cacheRoot: root) == root,
           "a commit that is a path, or an identifier that is no repository, finds no folder")

    // What makes a model ready is the snapshot of its commit alone. Here a model has another commit in full, as an
    // earlier pin or the branch "main" of an older build would have left it, and of its own commit only the first
    // small file: the size of the repository says nothing of that.
    let pinned = String(repeating: "b2", count: 20)
    let twoFiles: [SnapshotManifest.File] = [.init("config.json", 10), .init("tokenizer.json", 20), .init("model.safetensors", 3_000)]
    let two = SnapshotManifest(repo: "test/two", commit: pinned, files: twoFiles)
    let twoBefore = SnapshotManifest(repo: "test/two", commit: commit, files: twoFiles)
    try plantListed(twoBefore, in: root)
    try write("models--test--two/refs/main", commit)
    try plantListed(two, in: root, lacking: ["tokenizer.json", "model.safetensors"])
    expect(ModelProvider.isStoredInFull(twoBefore, cacheRoot: root), "a snapshot with every file of its list is a model in full")
    expect(!ModelProvider.isStoredInFull(two, cacheRoot: root), "another commit in full does not make the model ready: its own snapshot is not whole")
    expect(!ModelProvider.weightsStored(two, cacheRoot: root), "nor are the weights of another commit the model's")
    let taken = ModelProvider.storedBytes(forModelID: "test/two", cacheRoot: root)
    let inPlace = ModelProvider.bytesInPlace(two, cacheRoot: root)
    expect(inPlace == 10 && taken >= 3_040, "a download goes on from the files of its commit, \(inPlace) bytes, not from all the model takes, \(taken) bytes")
    expect(ModelProvider.spaceShortfall(downloadGB: 5.2, fetched: inPlace, free: 0) == 5_200_000_000 - 10,
           "so the room a download needs is counted without the other commit's files")
    try plantListed(two, in: root, lacking: ["tokenizer.json"])
    expect(ModelProvider.weightsStored(two, cacheRoot: root) && !ModelProvider.isStoredInFull(two, cacheRoot: root), "weights without their tokenizer are not a model in full")
    try plantListed(two, in: root)
    expect(ModelProvider.isStoredInFull(two, cacheRoot: root)
           && (try? String(contentsOf: root.appendingPathComponent("models--test--two/refs/main"), encoding: .utf8)) == commit,
           "once its own snapshot is whole the model is ready, though the branch still names the other commit")
    expect(ModelProvider.bytesInPlace(two, cacheRoot: root) == 3_030, "then all its bytes are in place")
    try ModelProvider.removeStorage(forModelID: "test/two", cacheRoot: root)
    expect(!fm.fileExists(atPath: root.appendingPathComponent("models--test--two").path), "deleting the model deletes every commit of it")

    // The space a download lacks, which decides whether Download offers to delete the other models first.
    let gb: Int64 = 1_000_000_000
    expect(ModelProvider.spaceShortfall(downloadGB: 5.2, fetched: 0, free: 6 * gb) == 0, "a download that fits lacks nothing")
    expect(ModelProvider.spaceShortfall(downloadGB: 5.2, fetched: 0, free: 2 * gb) == 3_200_000_000, "a download lacks what is to fetch less the free space")
    expect(ModelProvider.spaceShortfall(downloadGB: 5.2, fetched: 4 * gb, free: 2 * gb) == 0, "the bytes the download goes on from count")
    expect(ModelProvider.spaceShortfall(downloadGB: nil, fetched: 0, free: 0) == 0, "a model that is not downloaded lacks nothing")

    // The memory estimate counts the files and the memory in the same decimal gigabytes. Gemma 4 E4B answered 42
    // questions on an iPhone 17 Pro, which gives the app 6.0 binary gigabytes; the estimate must let it load there.
    expect(abs(ModelProvider.memoryNeeded(downloadGB: 5.2) - 5_916_000_000) < 1, "the estimate is files × 1.08 + 0.3 GB")
    expect(ModelProvider.memoryNeeded(downloadGB: 5.2) < 6.0 * 1_073_741_824, "Gemma 4 E4B fits the 6.0 GiB of an iPhone 17 Pro")
    expect(ModelProvider.memoryNeeded(downloadGB: 3.6) > 3.3 * 1_073_741_824, "Gemma 4 E2B does not fit the 3.3 GiB a phone gives without the entitlement")

    // Leftovers of downloads cut short in earlier runs: only old regular files named as URLSession names them go.
    let tmp = root.appendingPathComponent("tmp")
    try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    let launched = Date()
    func leftover(_ name: String, bytes: Int, old: Bool) throws {
        let url = tmp.appendingPathComponent(name)
        try Data(count: bytes).write(to: url)
        try fm.setAttributes([.modificationDate: launched.addingTimeInterval(old ? -3600 : 60)], ofItemAtPath: url.path)
    }
    try leftover("CFNetworkDownload_a1B2c3.tmp", bytes: 2_000_000, old: true)
    try leftover("hf-download-0F8E2D9A-6B1C-4E3F-9A7D-2C5B8E1F4A6D.tmp", bytes: 1_000_000, old: true)
    try leftover("CFNetworkDownload_now.tmp", bytes: 1_000_000, old: false)
    try leftover("hf-download-now.tmp", bytes: 1_000, old: false)
    // The library names its files with a UUID; another name in that form is not the library's.
    try leftover("hf-download-notes.tmp", bytes: 1_000, old: true)
    try leftover("CFNetworkDownload_a1B2c3.bin", bytes: 1_000, old: true)
    try leftover("other.tmp", bytes: 1_000, old: true)
    try fm.createDirectory(at: tmp.appendingPathComponent("CFNetworkDownload_dir.tmp"), withIntermediateDirectories: true)
    try put("outside/target", bytes: 1_000)
    try fm.createSymbolicLink(atPath: tmp.appendingPathComponent("CFNetworkDownload_link.tmp").path,
                              withDestinationPath: root.appendingPathComponent("outside/target").path)
    let freedTmp = ModelProvider.removeLeftoverDownloads(in: tmp, olderThan: launched)
    expect(!fm.fileExists(atPath: tmp.appendingPathComponent("CFNetworkDownload_a1B2c3.tmp").path), "an old download left over is removed")
    expect(!fm.fileExists(atPath: tmp.appendingPathComponent("hf-download-0F8E2D9A-6B1C-4E3F-9A7D-2C5B8E1F4A6D.tmp").path),
           "an old finished file that did not reach the model's folder is removed")
    expect(freedTmp >= 3_000_000 && freedTmp < 3_300_000, "removing them reports the freed size: \(freedTmp) bytes")
    for kept in ["CFNetworkDownload_now.tmp", "hf-download-now.tmp", "hf-download-notes.tmp", "CFNetworkDownload_a1B2c3.bin", "other.tmp",
                 "CFNetworkDownload_dir.tmp"] {
        expect(fm.fileExists(atPath: tmp.appendingPathComponent(kept).path), "kept in the temporary folder: \(kept)")
    }
    expect((try? fm.destinationOfSymbolicLink(atPath: tmp.appendingPathComponent("CFNetworkDownload_link.tmp").path)) != nil
           && fm.fileExists(atPath: root.appendingPathComponent("outside/target").path), "a link is not a download: it and its target stay")
    expect(ModelProvider.removeLeftoverDownloads(in: root.appendingPathComponent("no such folder"), olderThan: launched) == 0,
           "a folder that is not there frees nothing")

    // The models move from the library's folder in the caches to the app's permanent folder, and the library is
    // pointed at the folder that holds them: a model is never half in one and half in the other.
    func plant(_ hub: URL, _ name: String, commit: String = "c0ffee", blobs: [(String, Int)], links: [(String, String)]) throws {
        let folder = hub.appendingPathComponent("models--org--\(name)")
        for sub in ["blobs", "snapshots/\(commit)", "refs"] {
            try fm.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try Data(commit.utf8).write(to: folder.appendingPathComponent("refs/main"))
        for (blob, bytes) in blobs { try Data(count: bytes).write(to: folder.appendingPathComponent("blobs/\(blob)")) }
        for (file, blob) in links {
            try fm.createSymbolicLink(atPath: folder.appendingPathComponent("snapshots/\(commit)/\(file)").path,
                                      withDestinationPath: "../../blobs/\(blob)")
        }
    }
    // The commit `refs/main` names, when that snapshot's weights lead to a file: what the library would load.
    func loadable(_ name: String, in hub: URL) -> String? {
        let folder = hub.appendingPathComponent("models--org--\(name)")
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("refs/main")),
              let commit = String(data: data, encoding: .utf8) else { return nil }
        let weights = try? folder.appendingPathComponent("snapshots/\(commit)/model.safetensors").resolvingSymlinksInPath()
            .resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return weights?.isRegularFile == true && (weights?.fileSize ?? 0) > 0 ? commit : nil
    }
    func hubs(_ n: Int) -> (caches: URL, support: URL) {
        (root.appendingPathComponent("storage\(n)/Caches/huggingface/hub"), root.appendingPathComponent("storage\(n)/Support/huggingface/hub"))
    }
    func chmod(_ url: URL, _ mode: Int) throws { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
    let whole: [(String, Int)] = [("w1", 1_000), ("c1", 10), ("t1", 20)]
    let wholeLinks = [("model.safetensors", "w1"), ("config.json", "c1"), ("tokenizer.json", "t1")]
    let noTokenizer: [(String, Int)] = [("w1", 1_000), ("c1", 10)]
    let noTokenizerLinks = [("model.safetensors", "w1"), ("config.json", "c1")]
    let cut: [(String, Int)] = [("c1", 10)]
    let cutLinks = [("config.json", "c1")]

    var (caches, support) = hubs(1)
    try plant(caches, "x", blobs: whole, links: wholeLinks)
    try fm.createDirectory(at: caches.appendingPathComponent(".locks/models--org--x"), withIntermediateDirectories: true)
    expect(ModelStorage.settle(old: caches, new: support) == support, "a model in the caches moves, and the library goes with it")
    expect(loadable("x", in: support) == "c0ffee", "the moved model loads: its links still lead to its files")
    expect(there(support.appendingPathComponent(".locks")), "the lock files move with it")
    expect(!there(caches) && !there(caches.deletingLastPathComponent()), "the caches keep nothing of it")
    expect((try? URL(fileURLWithPath: support.deletingLastPathComponent().path).resourceValues(forKeys: [.isExcludedFromBackupKey]))?
        .isExcludedFromBackup == true, "the app's folder is kept out of the backup")
    expect(ModelStorage.settle(old: caches, new: support) == support && loadable("x", in: support) == "c0ffee", "the next launch keeps it so")

    (caches, support) = hubs(2)
    try plant(caches, "x", blobs: whole, links: wholeLinks)
    try fm.createDirectory(at: support, withIntermediateDirectories: true)
    expect(ModelStorage.settle(old: caches, new: support) == support && loadable("x", in: support) == "c0ffee" && !there(caches),
           "an empty app's folder takes the models all the same")

    (caches, support) = hubs(3)
    try plant(caches, "x", commit: "aaaa", blobs: whole, links: wholeLinks)
    try plant(support, "x", commit: "bbbb", blobs: cut, links: cutLinks)
    try plant(support, "y", blobs: [("w2", 500)], links: [("model.safetensors", "w2")])
    try plant(caches, "z", blobs: whole, links: wholeLinks)
    for (hub, commit) in [(caches, "aaaa"), (support, "bbbb")] {
        try fm.createDirectory(at: hub.appendingPathComponent(".metadata/models--org--x"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: hub.appendingPathComponent(".metadata/models--org--x/\(commit).json"))
        try fm.createDirectory(at: hub.appendingPathComponent(".locks/models--org--x"), withIntermediateDirectories: true)
        try Data().write(to: hub.appendingPathComponent(".locks/models--org--x/w1.lock"))
    }
    expect(ModelStorage.settle(old: caches, new: support) == support, "an app's folder that holds models stays the library's")
    expect(loadable("x", in: support) == "aaaa", "a model cut short there gives way to the whole one from the caches, its revision with it")
    expect(loadable("y", in: support) == "c0ffee", "a model only the app's folder has stays")
    expect(loadable("z", in: support) == "c0ffee", "a model only the caches have joins it")
    expect(there(support.appendingPathComponent(".metadata/models--org--x/aaaa.json"))
           && there(support.appendingPathComponent(".metadata/models--org--x/bbbb.json")), "the notes on each commit join")
    expect(!there(caches) && !there(caches.deletingLastPathComponent()), "then the caches keep nothing")

    (caches, support) = hubs(4)
    try plant(caches, "x", commit: "aaaa", blobs: whole, links: wholeLinks)
    try plant(support, "x", commit: "bbbb", blobs: whole, links: wholeLinks)
    expect(ModelStorage.settle(old: caches, new: support) == support && loadable("x", in: support) == "bbbb",
           "of two whole copies the app's folder keeps its own")
    expect(!there(caches), "and the copy in the caches goes")

    (caches, support) = hubs(9)
    try plant(caches, "x", commit: "aaaa", blobs: whole, links: wholeLinks)
    try plant(support, "x", commit: "bbbb", blobs: noTokenizer, links: noTokenizerLinks)
    expect(ModelStorage.settle(old: caches, new: support) == support && loadable("x", in: support) == "aaaa"
           && there(support.appendingPathComponent("models--org--x/snapshots/aaaa/tokenizer.json")) && !there(caches),
           "weights without their tokenizer give way to a copy that has both")

    (caches, support) = hubs(5)
    try plant(caches, "x", commit: "aaaa", blobs: cut, links: cutLinks)
    try plant(support, "x", commit: "bbbb", blobs: cut, links: cutLinks)
    expect(ModelStorage.settle(old: caches, new: support) == support, "two copies cut short leave the library with the app's folder")
    expect(there(caches.appendingPathComponent("models--org--x/refs/main"))
           && (try? String(contentsOf: support.appendingPathComponent("models--org--x/refs/main"), encoding: .utf8)) == "bbbb",
           "and both copies stay as they are")
    let freedBoth = try ModelProvider.removeStorage(forModelID: "org/x", cacheRoot: support, otherRoot: caches)
    expect(!there(support.appendingPathComponent("models--org--x")) && !there(caches.appendingPathComponent("models--org--x")) && freedBoth > 0,
           "deleting the model deletes the copy left in the other folder too")

    (caches, support) = hubs(6)
    try plant(caches, "x", blobs: whole, links: wholeLinks)
    expect(ModelStorage.settle(old: caches, new: support, keepOutOfBackup: { _ in false }) == caches
           && loadable("x", in: caches) == "c0ffee" && !there(support),
           "while the app's folder cannot be kept out of the backup, the models and the library stay in the caches")
    try chmod(caches, 0o000)
    let unreadable = ModelStorage.settle(old: caches, new: support)
    try chmod(caches, 0o755)
    expect(unreadable == caches && loadable("x", in: caches) == "c0ffee" && !there(support.appendingPathComponent("models--org--x")),
           "caches that cannot be read keep the library and the models")
    try fm.createDirectory(at: support.deletingLastPathComponent(), withIntermediateDirectories: true)
    try chmod(support.deletingLastPathComponent(), 0o555)
    let unmoved = ModelStorage.settle(old: caches, new: support, keepOutOfBackup: { _ in true })
    try chmod(support.deletingLastPathComponent(), 0o755)
    expect(unmoved == caches && loadable("x", in: caches) == "c0ffee" && !there(support),
           "a move that fails leaves the models and the library in the caches")
    expect(ModelStorage.settle(old: caches, new: support) == support && loadable("x", in: support) == "c0ffee", "once it can, the models move")

    (caches, support) = hubs(7)
    try plant(caches, "x", blobs: whole, links: wholeLinks)
    try plant(support, "y", blobs: [("w2", 500)], links: [("model.safetensors", "w2")])
    try chmod(support, 0o000)
    let lockedOut = ModelStorage.settle(old: caches, new: support)
    try chmod(support, 0o755)
    expect(lockedOut == caches && loadable("x", in: caches) == "c0ffee", "an app's folder that cannot be read leaves the library with the caches")

    (caches, support) = hubs(8)
    try fm.createDirectory(at: caches, withIntermediateDirectories: true)
    expect(ModelStorage.settle(old: caches, new: support) == support && !there(caches) && !there(caches.deletingLastPathComponent()),
           "with no models anywhere the library takes the app's folder, and an empty folder in the caches goes")

    // An open model of the app is whole where the snapshot of its pinned commit holds every file of its list, whether
    // a branch names that commit or not: a download by commit writes no `refs/main`. A copy of another commit is not
    // a model the app can load. The made-up copies are of Gemma 4 E4B, with the names and sizes of its commit.
    guard let open = ModelChoice.gemma4_e4b.manifest else { print("FAIL no open model"); finish(1) }
    let openFolder = "models--" + open.repo.replacingOccurrences(of: "/", with: "--")
    let openBytes = open.files.reduce(Int64(0)) { $0 + $1.size }
    let weightBytes: Int64 = 5_146_800_534
    let stale = String(repeating: "0d", count: 20)
    let openBefore = SnapshotManifest(repo: open.repo, commit: stale, files: [.init("config.json", 10), .init("tokenizer.json", 20), .init("model.safetensors", 1_000)])
    func openFile(_ hub: URL, _ name: String, commit: String? = nil) -> URL {
        hub.appendingPathComponent("\(openFolder)/snapshots/\(commit ?? open.commit)/\(name)")
    }
    // One copy of the open model. `mark` tells the copies apart afterwards: it lies among the names of the branches,
    // which move with the copy. The pinned commit without `lacking`, as links or as real files; or a whole copy of
    // another commit that the branch "main" names (`other`).
    func plantOpen(_ hub: URL, mark: String, other: Bool = false, lacking: Set<String> = [], real: Bool = false, sizes: [String: Int64] = [:]) throws {
        let refs = hub.appendingPathComponent("\(openFolder)/refs")
        try fm.createDirectory(at: refs, withIntermediateDirectories: true)
        try Data(mark.utf8).write(to: refs.appendingPathComponent("origin"))
        if other {
            try plantListed(openBefore, in: hub)
            try Data(stale.utf8).write(to: refs.appendingPathComponent("main"))
        } else {
            try plantListed(open, in: hub, real: real, lacking: lacking, sizes: sizes)
        }
    }
    func openReady(_ hub: URL) -> Bool { ModelProvider.isStoredInFull(open, cacheRoot: hub) }
    func openLacking(_ hub: URL) -> [String] { open.folder(in: hub).map { open.lacking(in: $0).map(\.name) } ?? ["?"] }
    func mark(_ hub: URL) -> String? { try? String(contentsOf: hub.appendingPathComponent("\(openFolder)/refs/origin"), encoding: .utf8) }
    func hasRef(_ hub: URL) -> Bool { there(hub.appendingPathComponent("\(openFolder)/refs/main")) }
    func isLink(_ url: URL) -> Bool { (try? fm.destinationOfSymbolicLink(atPath: url.path))?.hasPrefix("../../blobs/") == true }

    (caches, support) = hubs(10)
    try plantOpen(caches, mark: "caches")
    try plantOpen(support, mark: "support", other: true)
    expect(ModelStorage.settle(old: caches, new: support) == support && openReady(support) && mark(support) == "caches" && !hasRef(support),
           "a whole copy at the pinned commit, which no branch names, takes the place of a copy of another commit that a branch names")
    expect(!there(support.appendingPathComponent("\(openFolder)/snapshots/\(stale)")) && !there(caches), "and the caches keep nothing")

    (caches, support) = hubs(11)
    try plantOpen(caches, mark: "caches", other: true)
    try plantOpen(support, mark: "support")
    expect(ModelStorage.settle(old: caches, new: support) == support && openReady(support) && mark(support) == "support" && !there(caches),
           "the app's folder keeps its whole pinned copy without a branch, and the copy of another commit in the caches goes")

    (caches, support) = hubs(12)
    try plantOpen(caches, mark: "caches")
    try plantOpen(support, mark: "support", lacking: ["model.safetensors"])
    expect(ModelStorage.settle(old: caches, new: support) == support && openReady(support) && mark(support) == "caches" && !there(caches),
           "a pinned copy cut short gives way to the whole one from the caches: no usable copy is left behind there")

    (caches, support) = hubs(13)
    try plantOpen(caches, mark: "caches")
    try plantOpen(support, mark: "support")
    expect(ModelStorage.settle(old: caches, new: support) == support && openReady(support) && mark(support) == "support" && !there(caches),
           "of two whole pinned copies the app's folder keeps its own")

    // A copy that lacks what the loader reads is not whole, whatever else it holds: it does not push out a whole one.
    for (n, name) in [(25, "chat_template.jinja"), (26, "tokenizer_config.json")] {
        (caches, support) = hubs(n)
        try plantOpen(caches, mark: "caches")
        try plantOpen(support, mark: "support", lacking: [name])
        expect(ModelStorage.settle(old: caches, new: support) == support && openReady(support) && mark(support) == "caches" && !there(caches),
               "a pinned copy without \(name) gives way to the whole one from the caches")
    }
    (caches, support) = hubs(21)
    try plantOpen(caches, mark: "caches")
    try plantOpen(support, mark: "support", sizes: ["model.safetensors": 1])
    expect(ModelStorage.settle(old: caches, new: support) == support && openReady(support) && mark(support) == "caches" && !there(caches),
           "and so does one whose weights are one byte long")

    // A download of the pinned commit whose small files lie in the caches, while the app's folder holds a copy of
    // another commit: the library uses the app's folder, and the system delivers the weights there. The small files
    // join them before that, so the model is not split between the two folders.
    (caches, support) = hubs(14)
    try plantOpen(caches, mark: "caches", lacking: ["model.safetensors"])
    try plantOpen(support, mark: "support", other: true)
    expect(ModelStorage.settle(old: caches, new: support) == support && !openReady(support) && openLacking(support) == ["model.safetensors"],
           "the small files of a pinned download that lay in the caches are brought to the app's folder: only the weights are still to come")
    expect(isLink(openFile(support, "config.json")) && isLink(openFile(support, "tokenizer.json")) && mark(support) == "support"
           && there(openFile(support, "model.safetensors", commit: stale)) && hasRef(support),
           "as the links the library made, beside the copy of another commit, which stays as it is")
    expect(!there(caches) && !there(caches.deletingLastPathComponent()), "and the caches keep nothing of the model")
    let weightsEtag = String(repeating: "5e", count: 32)
    let weightsJob = ModelDownloads.Job(repo: open.repo, commit: open.commit, path: "model.safetensors", etag: weightsEtag, size: weightBytes)
    try file(root.appendingPathComponent("storage14/incoming"), bytes: weightBytes)
    let supportDownloads = ModelDownloads.forCheck(cacheRoot: support, pauseFolder: root.appendingPathComponent("storage14/pauses"),
                                                   manifests: ModelChoice.manifests)
    let delivered = await supportDownloads.deliver(root.appendingPathComponent("storage14/incoming"), for: weightsJob)
    expect(delivered && openReady(support) && ModelProvider.bytesInPlace(open, cacheRoot: support) == openBytes,
           "when the system then delivers the weights, the model is whole in the app's folder, with nothing to download")
    expect(ModelStorage.settle(old: caches, new: support) == support && openReady(support), "and the next launch keeps it so")

    (caches, support) = hubs(15)
    try plantOpen(caches, mark: "caches")
    try plant(support, "y", blobs: [("w2", 500)], links: [("model.safetensors", "w2")])
    expect(ModelStorage.settle(old: caches, new: support) == support && openReady(support) && mark(support) == "caches" && !there(caches),
           "a pinned model only the caches have joins the app's folder")

    // The other way round: the weights lie in the caches, the small files in the app's folder.
    (caches, support) = hubs(16)
    try plantOpen(caches, mark: "caches", lacking: ["tokenizer.json", "config.json"])
    try plantOpen(support, mark: "support", lacking: ["model.safetensors"])
    expect(ModelStorage.settle(old: caches, new: support) == support && openReady(support) && mark(support) == "support" && !there(caches),
           "two halves of the pinned commit, the weights in the caches and the small files in the app's folder, make one whole model there")
    expect(isLink(openFile(support, "model.safetensors"))
           && (try? openFile(support, "model.safetensors").resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(weightBytes),
           "the weights moved with the link the library made to them")

    (caches, support) = hubs(22)
    try plantOpen(caches, mark: "caches", lacking: ["tokenizer.json"])
    try plantOpen(support, mark: "support", lacking: ["tokenizer.json", "model.safetensors"])
    let before = ModelProvider.bytesInPlace(open, cacheRoot: support)
    expect(ModelStorage.settle(old: caches, new: support) == support && !openReady(support) && openLacking(support) == ["tokenizer.json"]
           && ModelProvider.weightsStored(open, cacheRoot: support) && !there(caches),
           "what both folders lack is still lacking once their files are together: the weights are there, the tokenizer is to fetch")
    expect(ModelProvider.bytesInPlace(open, cacheRoot: support) == openBytes - 32_169_626 && before < 1_000_000
           && ModelProvider.spaceShortfall(downloadGB: 5.2, fetched: openBytes - 32_169_626, free: 100_000_000) == 0,
           "and a download of it goes on from all but that file: megabytes to fetch, not the weights again")

    (caches, support) = hubs(23)
    try plantOpen(caches, mark: "caches", lacking: ["config.json"])
    try plantOpen(support, mark: "support", sizes: ["model.safetensors": 1_000])
    expect(ModelStorage.settle(old: caches, new: support) == support && openReady(support) && mark(support) == "support" && !there(caches),
           "weights cut short in the app's folder give way to the whole ones from the caches")

    (caches, support) = hubs(24)
    try plantOpen(caches, mark: "caches", lacking: ["model.safetensors"], real: true)
    try plantOpen(support, mark: "support", lacking: Set(open.smallFiles.map(\.name)))
    expect(ModelStorage.settle(old: caches, new: support) == support && openReady(support) && !there(caches)
           && !isLink(openFile(support, "config.json")) && isLink(openFile(support, "model.safetensors")),
           "small files that are real files, not links, are brought over as they are")

    // A model whose files were copied back to a phone by a tool that makes no links (met on a phone on 26 December
    // 2026): the snapshot of the pinned commit holds real files, the blob of the weights beside it was emptied so that
    // the weights are not stored twice, and `refs/main` names the pinned commit. That is a model in full, whatever is
    // in `blobs/`: nothing is downloaded for it, and no other copy takes its place. The made-up phone has the eight
    // files of the commit, each with its real size.
    let copiedNames: Set<String> = ["chat_template.jinja", "config.json", "generation_config.json", "model.safetensors", "model.safetensors.index.json",
                                    "processor_config.json", "tokenizer.json", "tokenizer_config.json"]
    func plantCopied(_ hub: URL) throws {
        try plantListed(open, in: hub, real: true)
        // A file of the commit that the loader does not read, and the list does not ask for.
        try file(openFile(hub, "processor_config.json"), bytes: 1_316)
        try file(hub.appendingPathComponent("\(openFolder)/blobs/\(weightsEtag)"), bytes: 0)
        try fm.createDirectory(at: hub.appendingPathComponent("\(openFolder)/refs"), withIntermediateDirectories: true)
        try Data(open.commit.utf8).write(to: hub.appendingPathComponent("\(openFolder)/refs/main"))
    }
    // Whether the weights in the pinned snapshot are still the copied ones: a real file of their size, not a link.
    func copiedWeights(in hub: URL) -> Bool {
        let attributes = try? fm.attributesOfItem(atPath: openFile(hub, "model.safetensors").path)
        return attributes?[.type] as? FileAttributeType == .typeRegular && (attributes?[.size] as? NSNumber)?.int64Value == weightBytes
    }
    let phone = root.appendingPathComponent("phone/Support/huggingface/hub")
    try plantCopied(phone)
    expect(Set(open.folder(in: phone).flatMap { try? fm.contentsOfDirectory(atPath: $0.path) } ?? []) == copiedNames && copiedWeights(in: phone)
           && (try? openFile(phone, "tokenizer.json").resourceValues(forKeys: [.fileSizeKey]).fileSize) == 32_169_626,
           "the made-up phone holds the eight files of the commit as real files, the weights with their 5,146,800,534 bytes")
    expect(openReady(phone) && ModelProvider.weightsStored(open, cacheRoot: phone),
           "a pinned snapshot of real files, not links, is a model in full, though the blob of its weights is empty")
    let copiedInPlace = ModelProvider.bytesInPlace(open, cacheRoot: phone)
    let copiedTaken = ModelProvider.storedBytes(forModelID: open.repo, cacheRoot: phone)
    expect(copiedInPlace == openBytes, "the files of its list are the bytes in place: \(copiedInPlace)")
    expect(copiedTaken >= 269_189, "and real files in the snapshot folder count in what the model takes: \(copiedTaken) bytes of the small ones here")
    expect(ModelProvider.spaceShortfall(downloadGB: 5.2, fetched: copiedInPlace, free: 0) == 5_200_000_000 - openBytes,
           "so the space check counts them as fetched")
    let phoneDownloads = ModelDownloads.forCheck(cacheRoot: phone, pauseFolder: root.appendingPathComponent("phone/pauses"),
                                                 manifests: ModelChoice.manifests)
    expect(phoneDownloads.isPlaced(weightsJob), "the weights are in place for a download too: none begins for them")
    try file(root.appendingPathComponent("phone/incoming"), bytes: weightBytes)
    let again = await phoneDownloads.deliver(root.appendingPathComponent("phone/incoming"), for: weightsJob)
    expect(again && copiedWeights(in: phone) && openReady(phone)
           && (try? fm.attributesOfItem(atPath: phone.appendingPathComponent("\(openFolder)/blobs/\(weightsEtag)").path)[.size] as? NSNumber)?.intValue == 0,
           "and one that ends all the same puts nothing over them: the real file and the empty blob stay as they are")
    try fm.removeItem(at: phone.appendingPathComponent("\(openFolder)/blobs/\(weightsEtag)"))
    expect(openReady(phone) && phoneDownloads.isPlaced(weightsJob) && ModelProvider.bytesInPlace(open, cacheRoot: phone) == openBytes,
           "nor does a missing blob change any of that")

    // The same phone without its chat template: the model is not ready, since its prompts would be other ones, but its
    // weights are in place. Its row offers to go on, and the download fetches that file alone.
    let lost = root.appendingPathComponent("lost/Support/huggingface/hub")
    try plantCopied(lost)
    try? fm.removeItem(at: openFile(lost, "chat_template.jinja"))
    expect(!openReady(lost) && ModelProvider.weightsStored(open, cacheRoot: lost) && openLacking(lost) == ["chat_template.jinja"]
           && ModelProvider.bytesInPlace(open, cacheRoot: lost) == openBytes - 17_336,
           "a copied model that lacks its chat template is not ready, and all but the template counts as in place")
    expect(ModelProvider.spaceShortfall(downloadGB: 5.2, fetched: ModelProvider.bytesInPlace(open, cacheRoot: lost), free: 50_000_000) == 0
           && ModelDownloads.forCheck(cacheRoot: lost, pauseFolder: root.appendingPathComponent("lost/pauses"), manifests: ModelChoice.manifests)
               .isPlaced(weightsJob),
           "so going on with it needs room for megabytes and begins no download of the weights")
    if let folder = open.folder(in: lost) {
        open.removeBrokenSmallFiles(in: folder)
        expect(copiedWeights(in: lost) && openLacking(lost) == ["chat_template.jinja"], "and nothing that is whole there is removed before the download")
    }

    (caches, support) = hubs(17)
    try plantCopied(support)
    try plantOpen(caches, mark: "caches", other: true)
    expect(ModelStorage.settle(old: caches, new: support) == support && copiedWeights(in: support) && openReady(support)
           && !there(caches), "the copied model stays in the app's folder when the caches hold a whole copy of another commit, which goes")

    (caches, support) = hubs(18)
    try plantCopied(support)
    try plantOpen(caches, mark: "caches")
    expect(ModelStorage.settle(old: caches, new: support) == support && copiedWeights(in: support) && openReady(support)
           && !there(caches), "and when they hold a whole copy of the pinned commit with its links: the app's folder keeps its own")

    (caches, support) = hubs(19)
    try plantCopied(caches)
    expect(ModelStorage.settle(old: caches, new: support) == support && copiedWeights(in: support) && openReady(support)
           && !there(caches), "a copied model in the caches moves to the app's folder as it is")

    (caches, support) = hubs(20)
    try plantCopied(caches)
    try plantOpen(support, mark: "support", lacking: ["model.safetensors"])
    expect(ModelStorage.settle(old: caches, new: support) == support && copiedWeights(in: support) && openReady(support) && !there(caches),
           "and takes the place of a pinned copy cut short there")

    // `--check-fetch` runs the app's own download, and only where that finds the weights of the pinned commit in
    // place: the weights of another commit, which a branch may name, do not let it run.
    let branchOnly = root.appendingPathComponent("branch/hub")
    try plantListed(SnapshotManifest(repo: open.repo, commit: stale, files: open.files), in: branchOnly)
    try fm.createDirectory(at: branchOnly.appendingPathComponent("\(openFolder)/refs"), withIntermediateDirectories: true)
    try Data(stale.utf8).write(to: branchOnly.appendingPathComponent("\(openFolder)/refs/main"))
    expect(fetchCheckRefusal(open, cacheRoot: branchOnly) != nil && fetchCheckRefusal(open, cacheRoot: root.appendingPathComponent("nothing")) != nil,
           "the fetch check refuses where the weights of the pinned commit are absent, also beside all the files of another commit")
    expect(fetchCheckRefusal(open, cacheRoot: phone) == nil && fetchCheckRefusal(open, cacheRoot: lost) == nil,
           "and runs where they are in place: then the app's download fetches small files at most")

    // What the app kept about a download names the commit it was of. A record of another commit than the app loads is
    // void: nothing is chosen for it and nothing agreed for it is deleted, and Continue asks its question again. What
    // an earlier build kept names no commit, and stands only when what is on the phone shows the commit to be today's.
    struct KeptPending: Codable {
        var agreed: [ModelChoice]
        var previous: ModelChoice
        var choose: Bool
        var settling = false
        var foundIdle = false
    }
    struct KeptAnswer: Codable {
        var replacing: [ModelChoice]
        var keeping: [ModelChoice]
    }
    let keptPending = try JSONEncoder().encode([ModelChoice.gemma4_e4b: KeptPending(agreed: [.gemma4_e2b], previous: .gemma4_e2b, choose: true)])
    let keptAnswers = try JSONEncoder().encode([ModelChoice.gemma4_e4b: KeptAnswer(replacing: [.gemma4_e2b], keeping: [.qwen3_4b])])
    guard let legacy = (try? JSONDecoder().decode([ModelChoice: PendingDownload].self, from: keptPending))?[.gemma4_e4b],
          let legacyAnswer = (try? JSONDecoder().decode([ModelChoice: DownloadAnswer].self, from: keptAnswers))?[.gemma4_e4b] else {
        print("FAIL what an earlier build kept of a download is not read"); finish(1)
    }
    expect(legacy.commit == nil && legacy.agreed == [.gemma4_e2b] && legacy.previous == .gemma4_e2b && legacy.choose && !legacy.settling
           && legacyAnswer.commit == nil && legacyAnswer.replacing == [.gemma4_e2b] && legacyAnswer.keeping == [.qwen3_4b],
           "what an earlier build kept of a download and of its answer is read, and names no commit")
    let today = PendingDownload(agreed: [.gemma4_e2b], previous: .gemma4_e2b, choose: true, commit: open.commit)
    let readBack = try JSONDecoder().decode([ModelChoice: PendingDownload].self, from: JSONEncoder().encode([ModelChoice.gemma4_e4b: today]))[.gemma4_e4b]
    expect(readBack?.commit == open.commit && readBack?.agreed == [.gemma4_e2b], "a record kept now names its commit, and is read back with it")
    let nothing = DownloadEvidence()
    expect(RecordStanding(recorded: open.commit, pin: open.commit, evidence: nothing) == .current, "a record of the commit the app loads stands")
    expect(RecordStanding(recorded: open.commit, pin: stale, evidence: DownloadEvidence(underWay: true, pinnedSnapshot: true)) == .void
           && today.takenUp(.void, pin: stale) == nil,
           "once the app loads another commit, that record is void whatever is on the phone, and goes: nothing is chosen or deleted for it")
    expect(RecordStanding(recorded: nil, pin: open.commit, evidence: DownloadEvidence(underWay: true)) == .currentUnmarked
           && RecordStanding(recorded: nil, pin: open.commit, evidence: DownloadEvidence(underWay: true, otherSnapshots: true, retired: true)) == .currentUnmarked,
           "a record without a commit stands when a download of today's commit is under way or paused")
    expect(RecordStanding(recorded: nil, pin: open.commit, evidence: DownloadEvidence(pinnedSnapshot: true)) == .currentUnmarked,
           "or when the snapshot of today's commit holds files of it and no other commit has a folder")
    expect(RecordStanding(recorded: nil, pin: open.commit, evidence: DownloadEvidence(pinnedSnapshot: true, otherSnapshots: true)) == .void
           && RecordStanding(recorded: nil, pin: open.commit, evidence: DownloadEvidence(pinnedSnapshot: true, retired: true)) == .void
           && RecordStanding(recorded: nil, pin: open.commit, evidence: nothing) == .void
           && RecordStanding(recorded: nil, pin: nil, evidence: DownloadEvidence(underWay: true)) == .void,
           "not when another commit has a folder too, a download of another commit was just retired, or nothing shows the commit")
    var picked = legacy
    picked.settling = true
    let keptChosen = picked.takenUp(.void, pin: open.commit)
    expect(legacy.takenUp(.void, pin: open.commit) == nil && keptChosen?.agreed == [] && keptChosen?.previous == .gemma4_e2b
           && keptChosen?.settling == true && keptChosen?.commit == open.commit,
           "a void record whose model was chosen already keeps the model chosen before, to come back, and loses what was agreed to delete")
    let marked = legacy.takenUp(.currentUnmarked, pin: open.commit)
    expect(marked?.commit == open.commit && marked?.agreed == [.gemma4_e2b] && marked?.choose == true && legacy.takenUp(.current, pin: open.commit)?.commit == nil,
           "a record that stands without a commit gets today's written into it, and keeps what was agreed")
    expect(legacyAnswer.takenUp(.void, pin: open.commit) == nil
           && legacyAnswer.takenUp(.currentUnmarked, pin: open.commit) == DownloadAnswer(replacing: [.gemma4_e2b], keeping: [.qwen3_4b], commit: open.commit)
           && DownloadAnswer(replacing: [.gemma4_e2b], keeping: [], commit: open.commit).takenUp(
               RecordStanding(recorded: open.commit, pin: stale, evidence: nothing), pin: stale) == nil,
           "the answer to a download's question likewise: of another commit it goes, and Continue asks again")
    // What is on a phone, read from made-up folders, with no download under way.
    func standing(_ hub: URL, _ name: String) async -> (DownloadEvidence, RecordStanding) {
        let quiet = ModelDownloads.forCheck(cacheRoot: hub, pauseFolder: root.appendingPathComponent("quiet/\(name)"), manifests: ModelChoice.manifests)
        let evidence = await ModelProvider.evidence(open, cacheRoot: hub, downloads: quiet)
        return (evidence, RecordStanding(recorded: nil, pin: open.commit, evidence: evidence))
    }
    let beside = root.appendingPathComponent("beside/hub")
    try plantOpen(beside, mark: "beside", other: true)
    try plantOpen(beside, mark: "beside", lacking: ["model.safetensors"])
    let onlyOther = root.appendingPathComponent("other/hub")
    try plantOpen(onlyOther, mark: "other", other: true)
    let (onPhone, withOther, otherAlone) = (await standing(phone, "phone"), await standing(beside, "beside"), await standing(onlyOther, "other"))
    expect(onPhone.0 == DownloadEvidence(pinnedSnapshot: true) && onPhone.1 == .currentUnmarked,
           "on a phone that holds the pinned snapshot and no other, a record an earlier build kept stands")
    expect(withOther.0 == DownloadEvidence(pinnedSnapshot: true, otherSnapshots: true) && withOther.1 == .void
           && otherAlone.0 == DownloadEvidence(otherSnapshots: true) && otherAlone.1 == .void,
           "with files of another commit on the phone it is void: the download it was of may have been that commit's")

    // The folders are settled before the library is told where its folder is, and the library reads that once. So
    // nothing above may have asked the library for its folder, the names of the pinned models' folders least of all.
    let chosen = root.appendingPathComponent("chosen/huggingface/hub")
    setenv("HF_HUB_CACHE", chosen.path, 1)
    expect(HuggingFace.HubCache.default.cacheDirectory.standardizedFileURL.path == chosen.standardizedFileURL.path,
           "settling the folders does not ask the library for its folder: it takes the one named afterwards")

    // Downloads under way and paused are the model's only at its pinned commit; a file in place is never downloaded
    // again or put over, and what the downloads kept counts once; a download that goes on from less, or begins anew,
    // is held to the free space again.
    for result in await ModelDownloads.commitCheck(folder: root.appendingPathComponent("commits")) { expect(result.ok, result.what) }
    for result in await ModelDownloads.placedCheck(folder: root.appendingPathComponent("placed")) { expect(result.ok, result.what) }
    for result in await ModelDownloads.spaceCheck(folder: root.appendingPathComponent("space")) { expect(result.ok, result.what) }

    // A failed answer: only the two errors by which Apple's model declines read as a refusal, and only from that
    // model, as it was chosen when the answer began.
    let declined = LanguageModelError.guardrailViolation(.init(debugDescription: "check"))
    let refused = LanguageModelError.refusal(.init(explanation: "check", debugDescription: "check"))
    let filterFailed = NSError(domain: "com.apple.SensitiveContentAnalysisML", code: 15)
    expect(AnswerFailure(declined, from: .apple) == .declined && AnswerFailure(refused, from: .apple) == .declined,
           "Apple's model declined: a guardrail violation, or a refusal")
    expect(AnswerFailure(filterFailed, from: .apple) == .failed, "an error of the safety filter itself is a failure, not a refusal")
    expect(AnswerFailure(LanguageModelError.timeout(.init(debugDescription: "check")), from: .apple) == .failed
           && AnswerFailure(CancellationError(), from: .apple) == .failed, "nor is any other error of Apple's model")
    expect(AnswerFailure(declined, from: .gemma4_e2b) == .failed && AnswerFailure(refused, from: ModelChoice.none) == .failed,
           "the model that was asked decides: an answer of another model is never \"Apple's model declined\"")
    expect(AnswerFailure.declined.shown(partial: "Half an ans", message: "Declined.") == "Declined.",
           "a refusal takes the place of what the model had written")
    expect(AnswerFailure.failed.shown(partial: "Half an ans", message: "Failed.") == "Half an ans\nFailed."
           && AnswerFailure.failed.shown(partial: "", message: "Failed.") == "Failed.", "another failure goes under the part of the answer that came")

    // The feed reads a model's answer by these rules (`AnswerFailure.read`): the failure is about the model that was
    // asked, a refusal takes the place of the text, and a failure that comes after the answer was stopped is not shown.
    func parts(_ texts: [String], then error: Error? = nil) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            for text in texts { continuation.yield(text) }
            continuation.finish(throwing: error)
        }
    }
    func words(_ failure: AnswerFailure) -> String { failure == .declined ? "Declined." : "Failed." }
    var grown: [String] = []
    var end = await AnswerFailure.read(parts(["Half", "Half an ans", "Half an answer."]), from: .apple, message: words) { grown.append($0) }
    expect(end.text == "Half an answer." && end.completed && end.failure == nil && grown == ["Half", "Half an ans", "Half an answer."],
           "an answer that ends by itself is shown as it grows, and is complete")
    end = await AnswerFailure.read(parts(["Half an ans"], then: refused), from: .apple, message: words) { _ in }
    expect(end.text == "Declined." && !end.completed && end.failure == .declined,
           "a refusal of Apple's model takes the place of what was written, and the answer is not complete")
    end = await AnswerFailure.read(parts(["Half an ans"], then: refused), from: .gemma4_e2b, message: words) { _ in }
    expect(end.text == "Half an ans\nFailed." && !end.completed && end.failure == .failed,
           "the model that was asked when the answer began decides how its failure reads, not the error alone")
    end = await AnswerFailure.read(parts(["Half an ans"], then: CancellationError()), from: .apple, message: words) { _ in }
    expect(end.text == "Half an ans" && !end.completed && end.failure == nil, "an answer that was stopped has no failure")
    final class Turns: @unchecked Sendable {
        var count = 0
    }
    let turns = Turns()
    // The answer is stopped, and its failure arrives after that.
    let stoppedThenFailed = AsyncThrowingStream<String, Error>(unfolding: {
        turns.count += 1
        if turns.count == 1 { return "Half an ans" }
        withUnsafeCurrentTask { $0?.cancel() }
        throw refused
    })
    end = await Task { await AnswerFailure.read(stoppedThenFailed, from: .apple, message: words) { _ in } }.value
    expect(turns.count == 2 && end.text == "Half an ans" && !end.completed && end.failure == nil,
           "a failure that arrives after the answer was stopped is not shown: the answer stays as far as it got")

    // What a model's row and the feed say when an operation on a model fails: the app's own words in the language of
    // the interface, never the system's text of the error, which goes to the model log.
    let systemText = "The operation couldn’t be completed. (XYZZY error 42.)"
    let unknown = NSError(domain: "XYZZY", code: 42, userInfo: [NSLocalizedDescriptionKey: systemText])
    let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
                          userInfo: [NSLocalizedDescriptionKey: "The Internet connection appears to be offline."])
    let wrapped = NSError(domain: "XYZZY", code: 7, userInfo: [NSLocalizedDescriptionKey: systemText, NSUnderlyingErrorKey: offline])
    func cyrillic(_ text: String) -> Bool { text.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) } }
    var leaks: [String] = []
    for operation in [ModelIssue.Operation.load, .download, .delete, .firstAnswer] {
        for issue in [ModelIssue(unknown), ModelIssue(offline), ModelIssue(wrapped), ModelIssue(ModelProvider.Incomplete()),
                      .space(neededGB: 5.1, freeGB: 1.5), .memory(neededGB: 5.9, availableGB: 3.3)] {
            let (ru, en) = (issue.message(operation, .ru), issue.message(operation, .en))
            for text in [ru, en] where text.contains("XYZZY") || text.contains("couldn") || text.contains("appears to be offline") || text.isEmpty {
                leaks.append(text)
            }
            if !cyrillic(ru) || cyrillic(en) { leaks.append("\(operation): \(ru) / \(en)") }
        }
    }
    expect(leaks.isEmpty, "no message about a model's failure carries the system's text of the error, and each is in the language asked for"
           + (leaks.isEmpty ? "" : ": \(leaks)"))
    expect(ModelIssue(unknown) == .other && ModelIssue(offline) == .offline && ModelIssue(wrapped) == .offline
           && ModelIssue(ModelProvider.Incomplete()) == .incomplete,
           "an error is read for what a learner can act on: no connection, also inside another error, or an incomplete download")
    expect(ModelIssue.offline.message(.download, .en) == "Download failed: no internet connection."
           && ModelIssue.other.message(.firstAnswer, .ru) == "Модель загрузилась, но не ответила."
           && ModelIssue.other.message(.delete, .en) == "The model could not be deleted."
           && ModelIssue.other.message(.load, .en) == "The model could not be loaded.",
           "each operation has its own sentence")
    expect(ModelIssue.memory(neededGB: 5.9, availableGB: 3.3).message(.load, .en).contains("5.9 GB")
           && ModelIssue.space(neededGB: 5.1, freeGB: 1.5).message(.download, .ru).contains("5.1 ГБ"),
           "a refusal for want of memory or space keeps its numbers")
    print(failures == 0 ? "model delete check: all passed" : "model delete check: \(failures) FAILED")
    finish(failures == 0 ? 0 : 1)
}

// The two steps of a download for a model that is on this Mac in full, at the commit the app loads: the small files
// come from the cache, and every weight file of the list is found in place, so `fetch` downloads nothing again. Where
// the weights of that commit are absent the check refuses before it asks anything of the network: it never downloads
// weights by itself (`fetchCheckRefusal`). Needs the network for the lists.
// Usage: dicteval --check-fetch <model>
if args.first == "--check-fetch", args.count >= 2 {
    guard let choice = ModelChoice(rawValue: args[1]), let list = choice.manifest,
          let repo = HuggingFace.Repo.ID(rawValue: list.repo) else { print("not an open model: \(args[1])"); exit(2) }
    if let refusal = fetchCheckRefusal(list) { print("fetch check: \(refusal)"); exit(1) }
    let hub = HuggingFace.HubClient.default
    let jobs = try ModelProvider.weightJobs(list, entries: try await hub.listFiles(in: repo, revision: list.commit, recursive: true))
    let check = ModelDownloads.forCheck(cacheRoot: HuggingFace.HubCache.default.cacheDirectory,
                                        pauseFolder: FileManager.default.temporaryDirectory.appendingPathComponent("dicteval-pauses"),
                                        manifests: ModelChoice.manifests)
    var placed = !jobs.isEmpty
    for job in jobs {
        let here = check.isPlaced(job)
        placed = placed && here
        print("\(job.path): \(job.size) bytes, etag \(job.etag.prefix(12))…, commit \(job.commit.prefix(12))…, " + (here ? "in place" : "NOT in place"))
    }
    // Only then the app's own download, which must end at once: nothing of several gigabytes is fetched by mistake.
    guard placed, fetchCheckRefusal(list) == nil else { print("fetch check: the weights are not in place, fetch not run"); exit(1) }
    let t = Date()
    try await ModelProvider.shared.fetch(choice) { _ in }
    let seconds = Date().timeIntervalSince(t)
    let ready = await ModelProvider.shared.status(of: choice) == .ready
    print(String(format: "fetch check: %@ fetched in %.1f s, %@", choice.rawValue, seconds, ready ? "ready" : "NOT ready"))
    exit(ready && seconds < 30 ? 0 : 1)
}

// A small file of a model's repository downloaded as the app downloads weights (`ModelDownloads`), with an ordinary
// session in place of the background one, into a made-up download folder. Needs the network; touches no real model.
// Usage: dicteval --check-download
if args.first == "--check-download" {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("dicteval-download-check-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let repoID = "mlx-community/Qwen3.5-2B-4bit"
    guard let repo = HuggingFace.Repo.ID(rawValue: repoID) else { exit(2) }
    let entries = try await HuggingFace.HubClient.default.listFiles(in: repo, revision: "main", recursive: true)
    // The tokenizer is large enough to be stored like the weights, behind a redirect to the storage of large files.
    guard let entry = entries.filter({ $0.type == .file && $0.lfs != nil && ($0.effectiveSize ?? 0) < 30_000_000 })
        .min(by: { ($0.effectiveSize ?? 0) < ($1.effectiveSize ?? 0) }), let etag = entry.lfs?.oid ?? entry.oid else {
        print("no small large file in \(repoID)"); exit(1)
    }
    let info = try await HuggingFace.HubClient.default.downloadSnapshot(of: repo, revision: "main", matching: ["config.json"])
    let commit = info.lastPathComponent
    let job = ModelDownloads.Job(repo: repoID, commit: commit, path: entry.path, etag: etag, size: Int64(entry.effectiveSize ?? 0))
    let downloads = ModelDownloads.forCheck(cacheRoot: root, pauseFolder: root.appendingPathComponent("pauses"))
    let t = Date()
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: Int64 = 0
        var value: Int64 { lock.withLock { bytes } }
        func set(_ new: Int64) { lock.withLock { bytes = new } }
    }
    let seen = Seen()
    try await downloads.download(job) { bytes in seen.set(bytes) }
    let ok = downloads.isPlaced(job)
    print(String(format: "download check: %@ (%lld bytes) %@ in %.1f s, last progress %lld bytes", entry.path, job.size,
                 ok ? "is in place" : "is NOT in place", Date().timeIntervalSince(t), seen.value))
    exit(ok ? 0 : 1)
}

// The release a database names, as the link "Sources" and the licences page read it; "none" for a development build.
// Usage: dicteval --release <dict.sqlite>
if args.first == "--release", args.count == 2 {
    print((try DictionaryDB(path: args[1])).release ?? "none")
    exit(0)
}

// Self-check of the word trainer: its schedule, its sessions and the files of word sets, the ones the app ships with
// or others. A folder stands for the files of sets in it.
// Usage: dicteval --check-trainer <file or folder of sets>...
if args.first == "--check-trainer", args.count >= 2 {
    var urls: [URL] = []
    for path in args.dropFirst() {
        let url = URL(fileURLWithPath: path)
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            urls += inside.filter { $0.pathExtension == TrainerSetFile.fileExtension }.sorted { $0.path < $1.path }
        } else {
            urls.append(url)
        }
    }
    let results = TrainerSelfCheck.run(setURLs: urls)
    for result in results { print(result.ok ? "ok  " : "FAIL", result.what) }
    let failures = results.filter { !$0.ok }.count
    print(failures == 0 ? "trainer check: all passed" : "trainer check: \(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}

guard args.count >= 2 else {
    print("usage: dicteval <dict.sqlite> <apple|qwen35_2b|qwen3_4b|gemma4_e2b|gemma4_e4b|none> [ru|en] [--verbose] [--always] [--lookup <input>] [--ask <word> <question>] [--section <word> <forms|examples|government|expressions>]")
    exit(2)
}
let db = try DictionaryDB(path: args[0])
let engine = DictEngine(db: db)
guard let choice = ModelChoice(rawValue: args[1]) else { print("unknown model \(args[1])"); exit(2) }
let lang = ExplainLang(rawValue: args.count > 2 ? args[2] : "ru") ?? .ru
let verbose = args.contains("--verbose")
// Hybrid is the default; --always is approach A (the model judges every query). --hybrid is accepted for clarity.
let mode: LookupMode = args.contains("--always") ? .modelAlways : (args.contains("--hybrid") ? .hybrid : .standard)
print("dictionary entries:", db.entryCount(), "| model:", choice.displayName, "| lang:", lang.rawValue)

var model: (any LanguageModel)? = nil
if choice != .none {
    let status = await ModelProvider.shared.status(of: choice)
    print("model status:", status)
    if choice.isMLX {
        let t = Date()
        _ = try await ModelProvider.shared.prepare(choice)
        print(String(format: "model prepared in %.1fs", Date().timeIntervalSince(t)))
    } else if status != .ready {
        print("model not available on this machine"); exit(1)
    }
    model = ModelProvider.shared.languageModel(for: choice)
}

func printStream(_ request: AnswerRequest, tools: Bool = false) async {
    guard let model else { print("(no model)"); return }
    let t = Date(); var first: Double?; var last = ""
    do {
        for try await text in engine.answer(request, lang: lang, model: model, useTools: tools) {
            if first == nil, !text.isEmpty { first = Date().timeIntervalSince(t) }
            last = text
        }
        print(String(format: "[first text %.2fs, done %.2fs]", first ?? -1, Date().timeIntervalSince(t)))
        print(last)
    } catch { print("ERROR:", error) }
}

// Experiment: phrase translation and free questions, the work left for the model on the phone. Writes a tab-separated file.
if let i = args.firstIndex(of: "--answers"), i + 1 < args.count {
    guard let model else { print("--answers needs a model"); exit(2) }
    let out = args[i + 1]
    let t = Date()
    let lines = await AnswerEval.run(engine: engine, lang: lang, model: model) { lines in
        try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
    print(String(format: "answers: %d in %.0f s", lines.count, Date().timeIntervalSince(t)))
    exit(0)
}
// Experiment: ask the model which of several same-spelling words to show first. Writes a tab-separated file.
if let i = args.firstIndex(of: "--homonyms"), i + 1 < args.count {
    guard let model else { print("--homonyms needs a model"); exit(2) }
    let limit = args.firstIndex(of: "--limit").flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil }
    let out = args[i + 1]
    let t = Date()
    let only = args.firstIndex(of: "--only").flatMap { $0 + 1 < args.count ? Set(args[$0 + 1].split(separator: ",").map(String.init)) : nil }
    let lines = await HomonymJudge.run(db: db, lang: lang, model: model, fewShot: args.contains("--fewshot"), lemmas: only, limit: limit) { lines in
        try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
    print(String(format: "homonym groups judged: %d in %.0f s → %@", lines.count, Date().timeIntervalSince(t), out))
    exit(0)
}
// How the words of a sentence get their entry and meaning; see WordSensesEval.
if let i = args.firstIndex(of: "--word-senses"), i + 1 < args.count {
    let tally = await WordSensesEval.run(file: args[i + 1], engine: engine, lang: lang, model: model, verbose: verbose)
    exit(args.contains("--strict") && (tally.entryRight < tally.expected || tally.meaningWrong > 0) ? 1 : 0)
}
if let i = args.firstIndex(of: "--lookup"), i + 1 < args.count {
    let r = await engine.lookup(args[i + 1], lang: lang, model: model, modelName: choice.displayName, mode: mode)
    print("candidates:")
    for (n, c) in r.retrieval.candidates.enumerated() { print("  \(n + 1). \(c.entry.headword) [\(c.entry.pos)] \(c.entry.gloss(lang) ?? "-") | \(c.match) | score \(String(format: "%.1f", c.score))") }
    print("phrase-like:", r.retrieval.looksLikePhrase, "| word hits:", r.retrieval.wordHits.map { "\($0.token)→\($0.entry.lemma)" })
    print("model:", SelfTest.describe(r.outcome), "| instant:", SelfTest.describe(r.instantOutcome))
    if case .entry(let c) = r.outcome, !c.homonyms.isEmpty {
        print("other variants under the card:", c.homonyms.map { "\($0.headword) [\($0.pos)]" }.joined(separator: ", "))
    }
    print(String(format: "search %.1f ms, model %.0f ms", r.retrieval.elapsedMs, r.modelMs ?? 0), r.modelNote ?? "")
    if case .phrase = r.outcome { await printStream(.phrase(args[i + 1], wordHits: r.retrieval.wordHits)) }
    if case .unknown = r.outcome { await printStream(.unknownWord(args[i + 1])) }
    exit(0)
}
// The first answer the app asks of a model that has just downloaded, before it deletes the models it replaces.
// Usage: ... --first-answer
if args.contains("--first-answer") {
    guard let model else { print("--first-answer needs a model"); exit(2) }
    let t = Date()
    let answer = await engine.prewarm(model: model).value
    print(String(format: "first answer: %@ in %.1f s", String(describing: answer), Date().timeIntervalSince(t)))
    if case .answered = answer { exit(0) }
    exit(1)
}
// A phrase as the app sends it, then questions about it in the same dialogue: the phrase should get its translation
// alone, and the questions their answers. A question written "new:<question>" goes to a dialogue started anew, as in
// the app after another model was chosen. Usage: ... --phrase-ask "<phrase>" ["<question>"...]
if let i = args.firstIndex(of: "--phrase-ask"), i + 1 < args.count {
    guard let model else { print("--phrase-ask needs a model"); exit(2) }
    let phrase = args[i + 1]
    let context = ChatContext.phrase(phrase, engine.retriever.retrieve(phrase).wordHits)
    var session = engine.chatSession(for: context, lang: lang, model: model, useTools: false)
    let questions = Array(args[(i + 2)...].prefix(while: { !$0.hasPrefix("--") }))
    for (n, asked) in ([phrase] + questions).enumerated() {
        var last = ""
        var prompt = asked
        if n > 0, asked.hasPrefix("new:") {
            session = engine.chatSession(for: context, lang: lang, model: model, useTools: false)
            prompt = engine.followUpPrompt(String(asked.dropFirst("new:".count)), context: context, lang: lang)
        }
        let stream = n == 0 ? engine.stream(session, prompt: engine.phrasePrompt(phrase, lang: lang), lang: lang, remindLanguage: false)
                            : engine.stream(session, prompt: prompt, lang: lang)
        do { for try await text in stream { last = text } } catch { last = "ERROR: \(error)" }
        print("> \(prompt)\n\(last)\n")
    }
    exit(0)
}
if let i = args.firstIndex(of: "--ask"), i + 2 < args.count {
    guard let e = engine.retriever.retrieve(args[i + 1]).candidates.first?.entry else { print("word not found"); exit(1) }
    print("--- record ---"); print(engine.record(for: e, lang: lang)); print("--- answer ---")
    await printStream(.question(args[i + 2], entry: e), tools: args.contains("--tools"))
    exit(0)
}
if let i = args.firstIndex(of: "--section"), i + 2 < args.count, let kind = SectionKind(rawValue: args[i + 2]) {
    guard let e = engine.retriever.retrieve(args[i + 1]).candidates.first?.entry else { print("word not found"); exit(1) }
    await printStream(.section(kind, entry: e))
    exit(0)
}

let summary = await SelfTest.run(engine: engine, lang: lang, model: model, modelName: choice.displayName, mode: mode) { r in
    if verbose || !r.passed {
        print(String(format: "%@ %@%-16@ %-24@ → %@  (%.0f ms)%@", r.passed ? "✓" : "✗", r.test.heldOut ? "H " : "  ", r.test.category as NSString, r.test.input as NSString, r.got, r.totalMs, r.note.map { " [\($0)]" } ?? ""))
    }
}
let modeNote = choice == .none ? "" : (mode == .hybrid ? " (hybrid)" : (mode == .searchOnly ? " (search only)" : " (model always)"))
print("—— \(choice.displayName)\(modeNote): \(summary.passed)/\(summary.total) correct; instant search alone: \(summary.instantPassed)/\(summary.total)")
print(String(format: "time per lookup: median %.0f ms, p90 %.0f ms, max %.0f ms; over 5 s: %d", summary.medianMs, summary.p90Ms, summary.maxMs, summary.overBudget))
let held = summary.heldOut
print("held-out inputs only (never used for tuning): \(held.passed)/\(held.total) correct; instant search alone: \(held.instantPassed)/\(held.total)")
for c in summary.byCategory { print("   \(c.category): \(c.passed)/\(c.total)") }
