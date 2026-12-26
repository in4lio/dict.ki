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

// What the app would show for each open model on this machine: the size of its files, how much of them is in place
// for the commit the app loads, and the status.
if args.first == "--model-status" {
    for choice in ModelChoice.allCases where choice.isMLX {
        let stored = Double(ModelProvider.shared.storedBytes(of: choice)) / 1_000_000_000
        let inPlace = Double(ModelProvider.shared.bytesInPlace(of: choice)) / 1_000_000_000
        let share = inPlace / (choice.downloadGB ?? 1) * 100
        let weights = ModelProvider.shared.weightsStored(choice) ? "all weights there" : "weights missing"
        print(String(format: "%@: %.2f GB stored, %.2f GB in place at commit %@ (%.0f%% of the known size), %@, status: ", choice.rawValue,
                     stored, inPlace, String((choice.commit ?? "?").prefix(8)), share, weights),
              await ModelProvider.shared.status(of: choice))
    }
    exit(0)
}

// Self-check of deleting a downloaded model, on a made-up download folder in the temporary directory, and of the space
// a download lacks, the memory estimate and the removal of downloads left over in the temporary folder; of what makes
// a model ready, which copy of a model stays when the folders of models join, and what becomes of downloads of another
// commit than the app loads; and of how a failed answer reads. It touches no real model.
// Usage: dicteval --check-model-delete
if args.first == "--check-model-delete" {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("dicteval-delete-check-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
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

    // Whether the weights are there in full, which spares a full phone the space check: a snapshot folder must hold
    // every file the index names. A file cut short stays out of it, however many bytes it has in the model's folder.
    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    func link(_ model: String, _ name: String, to blob: String) throws {
        let folder = root.appendingPathComponent("models--test--\(model)/snapshots/abc")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: folder.appendingPathComponent(name).path, withDestinationPath: "../../blobs/\(blob)")
    }
    let twoShards = #"{"metadata": {}, "weight_map": {"a": "model-1.safetensors", "b": "model-2.safetensors", "c": "model-2.safetensors"}}"#
    for model in ["whole", "half"] {
        try write("models--test--\(model)/snapshots/abc/config.json", "{}")
        try write("models--test--\(model)/snapshots/abc/model.safetensors.index.json", twoShards)
        try put("models--test--\(model)/blobs/w1", bytes: 2_000)
        try link(model, "model-1.safetensors", to: "w1")
    }
    try put("models--test--whole/blobs/w2", bytes: 2_000)
    try link("whole", "model-2.safetensors", to: "w2")
    try put("models--test--half/blobs/w2.incomplete", bytes: 9_000)
    expect(ModelProvider.weightsStored(forModelID: "test/whole", commit: "abc", cacheRoot: root), "every file the index names is there: the weights are complete")
    expect(!ModelProvider.weightsStored(forModelID: "test/half", commit: "abc", cacheRoot: root), "a file the index names is missing: the weights are not complete")
    try write("models--test--cut/snapshots/abc/config.json", "{}")
    try put("models--test--cut/blobs/w.incomplete", bytes: 9_000)
    expect(!ModelProvider.weightsStored(forModelID: "test/cut", commit: "abc", cacheRoot: root), "a download cut short has no weights, whatever its bytes")
    try put("models--test--single/blobs/w", bytes: 2_000)
    try link("single", "model.safetensors", to: "w")
    expect(ModelProvider.weightsStored(forModelID: "test/single", commit: "abc", cacheRoot: root), "without an index, model.safetensors is the weights")
    try link("dangling", "model.safetensors", to: "gone")
    expect(!ModelProvider.weightsStored(forModelID: "test/dangling", commit: "abc", cacheRoot: root), "a link to a missing file is no weights")
    try put("models--test--empty/blobs/w", bytes: 0)
    try link("empty", "model.safetensors", to: "w")
    expect(!ModelProvider.weightsStored(forModelID: "test/empty", commit: "abc", cacheRoot: root), "an empty file is no weights")
    expect(!ModelProvider.weightsStored(forModelID: id, commit: "abc", cacheRoot: root), "a deleted model has no weights")

    // A file of the weights downloaded by the system goes into the library's download folder as the library itself
    // stores a file: under its etag in blobs/, linked from the snapshot folder of its commit.
    let downloads = ModelDownloads.forCheck(cacheRoot: root, pauseFolder: root.appendingPathComponent("pauses"))
    let commit = String(repeating: "a1", count: 20)
    let etag = String(repeating: "0f", count: 32)
    let job = ModelDownloads.Job(repo: "test/placed", commit: commit, path: "model.safetensors", etag: etag, size: 3_000)
    try put("incoming/weights", bytes: 3_000)
    expect(!downloads.isPlaced(job), "a file not downloaded is not in place")
    try downloads.place(root.appendingPathComponent("incoming/weights"), job)
    expect(fm.fileExists(atPath: root.appendingPathComponent("models--test--placed/blobs/\(etag)").path), "the file lies under its etag")
    expect((try? fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent("models--test--placed/snapshots/\(commit)/model.safetensors").path))
           == "../../blobs/\(etag)", "the snapshot folder links to it as the library does")
    expect(!fm.fileExists(atPath: root.appendingPathComponent("incoming/weights").path), "it was moved, not copied")
    expect(downloads.isPlaced(job), "then it is in place")
    expect(ModelProvider.weightsStored(forModelID: "test/placed", commit: commit, cacheRoot: root), "and the weights of the model are complete")
    let bigger = ModelDownloads.Job(repo: "test/placed", commit: commit, path: "model.safetensors", etag: etag, size: 4_000)
    expect(!downloads.isPlaced(bigger), "a file of another size is not the file")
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
    let entries = try JSONDecoder().decode([HuggingFace.Git.TreeEntry].self, from: Data(#"""
        [{"type": "file", "path": "config.json", "oid": "1f8a26de63cd505f2fb5c98ad3f08f3e7f47a9de", "size": 6000},
         {"type": "file", "path": "model.safetensors", "oid": "abc", "size": 135,
          "lfs": {"oid": "038e39a37a7667373d2c3991375446b10c96ae1d717a68674870343db376b76e", "size": 3580000000, "pointerSize": 135}},
         {"type": "directory", "path": "extra.safetensors", "oid": "def", "size": 0}]
        """#.utf8))
    let jobs = ModelProvider.weightJobs(repo: "test/placed", commit: commit, entries: entries)
    expect(jobs.count == 1 && jobs[0].path == "model.safetensors" && jobs[0].size == 3_580_000_000
           && jobs[0].etag == "038e39a37a7667373d2c3991375446b10c96ae1d717a68674870343db376b76e",
           "the weights are the *.safetensors files, with the SHA-256 and size of the large file")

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

    // What makes a model ready is the snapshot of its commit alone: its weights, its configuration and its tokenizer.
    // Here a model has another commit in full, as an earlier pin or the branch "main" of an older build would have
    // left it, and of its own commit only the first small file: the size of the repository says nothing of that.
    let pinned = String(repeating: "b2", count: 20)
    func snapshotFile(_ model: String, _ commit: String, _ name: String, blob: String, bytes: Int) throws {
        try put("models--test--\(model)/blobs/\(blob)", bytes: bytes)
        let folder = root.appendingPathComponent("models--test--\(model)/snapshots/\(commit)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: folder.appendingPathComponent(name).path, withDestinationPath: "../../blobs/\(blob)")
    }
    for (name, blob, bytes) in [("model.safetensors", "wa", 3_000), ("config.json", "ca", 10), ("tokenizer.json", "ta", 20)] {
        try snapshotFile("two", commit, name, blob: blob, bytes: bytes)
    }
    try write("models--test--two/refs/main", commit)
    try snapshotFile("two", pinned, "config.json", blob: "cb", bytes: 10)
    expect(ModelProvider.isStoredInFull(forModelID: "test/two", commit: commit, cacheRoot: root), "a snapshot with its weights, configuration and tokenizer is a model in full")
    expect(!ModelProvider.isStoredInFull(forModelID: "test/two", commit: pinned, cacheRoot: root),
           "another commit in full does not make the model ready: its own snapshot is not whole")
    expect(!ModelProvider.weightsStored(forModelID: "test/two", commit: pinned, cacheRoot: root), "nor are the weights of another commit the model's")
    let taken = ModelProvider.storedBytes(forModelID: "test/two", cacheRoot: root)
    let inPlace = ModelProvider.bytesInPlace(forModelID: "test/two", commit: pinned, cacheRoot: root)
    expect(inPlace == 10 && taken >= 3_040, "a download goes on from the files of its commit, \(inPlace) bytes, not from all the model takes, \(taken) bytes")
    expect(ModelProvider.spaceShortfall(downloadGB: 5.2, fetched: inPlace, free: 0) == 5_200_000_000 - 10,
           "so the room a download needs is counted without the other commit's files")
    try snapshotFile("two", pinned, "model.safetensors", blob: "wb", bytes: 3_000)
    expect(ModelProvider.weightsStored(forModelID: "test/two", commit: pinned, cacheRoot: root)
           && !ModelProvider.isStoredInFull(forModelID: "test/two", commit: pinned, cacheRoot: root), "weights without their tokenizer are not a model in full")
    try snapshotFile("two", pinned, "tokenizer.json", blob: "tb", bytes: 20)
    expect(ModelProvider.isStoredInFull(forModelID: "test/two", commit: pinned, cacheRoot: root)
           && (try? String(contentsOf: root.appendingPathComponent("models--test--two/refs/main"), encoding: .utf8)) == commit,
           "once its own snapshot is whole the model is ready, though the branch still names the other commit")
    expect(ModelProvider.bytesInPlace(forModelID: "test/two", commit: pinned, cacheRoot: root) == 3_030, "then all its bytes are in place")
    try fm.removeItem(at: root.appendingPathComponent("models--test--two/blobs/wb"))
    expect(!ModelProvider.isStoredInFull(forModelID: "test/two", commit: pinned, cacheRoot: root)
           && ModelProvider.bytesInPlace(forModelID: "test/two", commit: pinned, cacheRoot: root) == 30,
           "a link whose file is gone is neither weights nor bytes in place")
    expect(!ModelProvider.isStoredInFull(forModelID: "test/two", commit: "../x", cacheRoot: root)
           && ModelProvider.bytesInPlace(forModelID: "test/two", commit: "../x", cacheRoot: root) == 0
           && ModelProvider.bytesInPlace(forModelID: "not a model name", commit: pinned, cacheRoot: root) == 0,
           "a commit that is a path, or an identifier that is no repository, has nothing in place")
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
    func there(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }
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

    // An open model of the app is whole where the snapshot of its pinned commit is, whether a branch names that commit
    // or not: a download by commit writes no `refs/main`. A copy of another commit is not a model the app can load.
    guard let openRepo = ModelProvider.shared.repoID(of: .gemma4_e4b), let openCommit = ModelChoice.gemma4_e4b.commit else {
        print("FAIL no open model"); exit(1)
    }
    let openFolder = "models--" + openRepo.replacingOccurrences(of: "/", with: "--")
    let stale = String(repeating: "0d", count: 20)
    // One copy of the open model: the snapshot of `commit` with its configuration, its weights of so many bytes unless
    // nil, and its tokenizer unless left out; `refs/main` names `ref` when one is given.
    func plantOpen(_ hub: URL, commit: String, ref: String? = nil, weights: Int? = 1_000, tokenizer: Bool = true) throws {
        let folder = hub.appendingPathComponent(openFolder)
        for sub in ["blobs", "snapshots/\(commit)"] {
            try fm.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        if let ref {
            try fm.createDirectory(at: folder.appendingPathComponent("refs"), withIntermediateDirectories: true)
            try Data(ref.utf8).write(to: folder.appendingPathComponent("refs/main"))
        }
        var files = [("config.json", 10)]
        if let weights { files.append(("model.safetensors", weights)) }
        if tokenizer { files.append(("tokenizer.json", 20)) }
        for (file, bytes) in files {
            let blob = "\(commit.prefix(4))-\(file)"
            try Data(count: bytes).write(to: folder.appendingPathComponent("blobs/\(blob)"))
            try fm.createSymbolicLink(atPath: folder.appendingPathComponent("snapshots/\(commit)/\(file)").path,
                                      withDestinationPath: "../../blobs/\(blob)")
        }
    }
    // The bytes of the weights that the pinned snapshot of the open model leads to in `hub`, when that snapshot is one
    // the app can load.
    func openWeights(in hub: URL) -> Int? {
        guard ModelProvider.isStoredInFull(forModelID: openRepo, commit: openCommit, cacheRoot: hub) else { return nil }
        return try? hub.appendingPathComponent("\(openFolder)/snapshots/\(openCommit)/model.safetensors").resolvingSymlinksInPath()
            .resourceValues(forKeys: [.fileSizeKey]).fileSize
    }
    func hasRef(_ hub: URL) -> Bool { there(hub.appendingPathComponent("\(openFolder)/refs/main")) }

    (caches, support) = hubs(10)
    try plantOpen(caches, commit: openCommit)
    try plantOpen(support, commit: stale, ref: stale)
    expect(ModelStorage.settle(old: caches, new: support) == support && openWeights(in: support) == 1_000 && !hasRef(support),
           "a whole copy at the pinned commit, which no branch names, takes the place of a copy of another commit that a branch names")
    expect(!there(support.appendingPathComponent("\(openFolder)/snapshots/\(stale)")) && !there(caches), "and the caches keep nothing")

    (caches, support) = hubs(11)
    try plantOpen(caches, commit: stale, ref: stale)
    try plantOpen(support, commit: openCommit, weights: 2_000)
    expect(ModelStorage.settle(old: caches, new: support) == support && openWeights(in: support) == 2_000 && !there(caches),
           "the app's folder keeps its whole pinned copy without a branch, and the copy of another commit in the caches goes")

    (caches, support) = hubs(12)
    try plantOpen(caches, commit: openCommit)
    try plantOpen(support, commit: openCommit, weights: nil)
    expect(ModelStorage.settle(old: caches, new: support) == support && openWeights(in: support) == 1_000 && !there(caches),
           "a pinned copy cut short gives way to the whole one from the caches: no usable copy is left behind there")

    (caches, support) = hubs(13)
    try plantOpen(caches, commit: openCommit, weights: 1_000)
    try plantOpen(support, commit: openCommit, weights: 2_000)
    expect(ModelStorage.settle(old: caches, new: support) == support && openWeights(in: support) == 2_000 && !there(caches),
           "of two whole pinned copies the app's folder keeps its own")

    (caches, support) = hubs(14)
    try plantOpen(caches, commit: openCommit, weights: nil)
    try plantOpen(support, commit: stale, ref: stale)
    expect(ModelStorage.settle(old: caches, new: support) == support && openWeights(in: support) == nil
           && there(caches.appendingPathComponent("\(openFolder)/snapshots/\(openCommit)/config.json"))
           && there(support.appendingPathComponent("\(openFolder)/snapshots/\(stale)/model.safetensors")),
           "a copy of another commit is not whole for the app: beside a pinned copy cut short, both stay as they are")

    (caches, support) = hubs(15)
    try plantOpen(caches, commit: openCommit)
    try plant(support, "y", blobs: [("w2", 500)], links: [("model.safetensors", "w2")])
    expect(ModelStorage.settle(old: caches, new: support) == support && openWeights(in: support) == 1_000 && !there(caches),
           "a pinned model only the caches have joins the app's folder")

    (caches, support) = hubs(16)
    try plantOpen(caches, commit: openCommit, tokenizer: false)
    try plantOpen(support, commit: openCommit, weights: nil)
    expect(ModelStorage.settle(old: caches, new: support) == support && openWeights(in: support) == nil
           && there(caches.appendingPathComponent("\(openFolder)/snapshots/\(openCommit)/model.safetensors")),
           "pinned weights without their tokenizer are no whole copy either")

    // A model whose files were copied back to a phone by a tool that makes no links (met on a phone on 26 December
    // 2026): the snapshot of the pinned commit holds real files, the blob of the weights beside it was emptied so that
    // the weights are not stored twice, and `refs/main` names the pinned commit. That is a model in full, whatever is
    // in `blobs/`: nothing is downloaded for it, and no other copy takes its place.
    let weightsEtag = String(repeating: "5e", count: 32)
    let copiedIndex = #"{"metadata": {}, "weight_map": {"a": "model.safetensors"}}"#
    let copiedBytes = 10 + 20 + copiedIndex.utf8.count + 5_000
    func plantCopied(_ hub: URL) throws {
        let folder = hub.appendingPathComponent(openFolder)
        let snapshot = folder.appendingPathComponent("snapshots/\(openCommit)")
        for sub in ["blobs", "snapshots/\(openCommit)", "refs"] {
            try fm.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try Data(openCommit.utf8).write(to: folder.appendingPathComponent("refs/main"))
        try Data(count: 10).write(to: snapshot.appendingPathComponent("config.json"))
        try Data(count: 20).write(to: snapshot.appendingPathComponent("tokenizer.json"))
        try Data(copiedIndex.utf8).write(to: snapshot.appendingPathComponent("model.safetensors.index.json"))
        try Data(count: 5_000).write(to: snapshot.appendingPathComponent("model.safetensors"))
        try Data().write(to: folder.appendingPathComponent("blobs/\(weightsEtag)"))
    }
    // Whether the weights in the pinned snapshot are still the copied ones: a real file of their size, not a link.
    func copiedWeights(in hub: URL) -> Bool {
        let weights = hub.appendingPathComponent("\(openFolder)/snapshots/\(openCommit)/model.safetensors")
        let attributes = try? fm.attributesOfItem(atPath: weights.path)
        return attributes?[.type] as? FileAttributeType == .typeRegular && (attributes?[.size] as? NSNumber)?.intValue == 5_000
    }
    let phone = root.appendingPathComponent("phone/Support/huggingface/hub")
    try plantCopied(phone)
    expect(ModelProvider.isStoredInFull(forModelID: openRepo, commit: openCommit, cacheRoot: phone)
           && ModelProvider.weightsStored(forModelID: openRepo, commit: openCommit, cacheRoot: phone),
           "a pinned snapshot of real files, not links, is a model in full, though the blob of its weights is empty")
    let copiedInPlace = ModelProvider.bytesInPlace(forModelID: openRepo, commit: openCommit, cacheRoot: phone)
    let copiedTaken = ModelProvider.storedBytes(forModelID: openRepo, cacheRoot: phone)
    expect(copiedInPlace == copiedBytes, "its real files are the bytes in place: \(copiedInPlace)")
    expect(copiedTaken >= Int64(copiedBytes), "and they count in what the model takes: \(copiedTaken) bytes")
    expect(ModelProvider.spaceShortfall(downloadGB: 5.2, fetched: copiedInPlace, free: 0) == 5_200_000_000 - Int64(copiedBytes),
           "so the space check counts them as fetched")
    let copiedJob = ModelDownloads.Job(repo: openRepo, commit: openCommit, path: "model.safetensors", etag: weightsEtag, size: 5_000)
    let phoneDownloads = ModelDownloads.forCheck(cacheRoot: phone, pauseFolder: root.appendingPathComponent("phone/pauses"),
                                                 pins: ModelChoice.pinnedCommits)
    expect(phoneDownloads.isPlaced(copiedJob), "the weights are in place for a download too: none begins for them")
    try fm.removeItem(at: phone.appendingPathComponent("\(openFolder)/blobs/\(weightsEtag)"))
    expect(ModelProvider.isStoredInFull(forModelID: openRepo, commit: openCommit, cacheRoot: phone) && phoneDownloads.isPlaced(copiedJob)
           && ModelProvider.bytesInPlace(forModelID: openRepo, commit: openCommit, cacheRoot: phone) == copiedBytes,
           "nor does a missing blob change any of that")

    (caches, support) = hubs(17)
    try plantCopied(support)
    try plantOpen(caches, commit: stale, ref: stale)
    expect(ModelStorage.settle(old: caches, new: support) == support && copiedWeights(in: support) && openWeights(in: support) == 5_000
           && !there(caches), "the copied model stays in the app's folder when the caches hold a whole copy of another commit, which goes")

    (caches, support) = hubs(18)
    try plantCopied(support)
    try plantOpen(caches, commit: openCommit, ref: openCommit)
    expect(ModelStorage.settle(old: caches, new: support) == support && copiedWeights(in: support) && openWeights(in: support) == 5_000
           && !there(caches), "and when they hold a whole copy of the pinned commit with its links: the app's folder keeps its own")

    (caches, support) = hubs(19)
    try plantCopied(caches)
    expect(ModelStorage.settle(old: caches, new: support) == support && copiedWeights(in: support) && openWeights(in: support) == 5_000
           && !there(caches), "a copied model in the caches moves to the app's folder as it is")

    (caches, support) = hubs(20)
    try plantCopied(caches)
    try plantOpen(support, commit: openCommit, weights: nil)
    expect(ModelStorage.settle(old: caches, new: support) == support && copiedWeights(in: support) && !there(caches),
           "and takes the place of a pinned copy cut short there")

    // The folders are settled before the library is told where its folder is, and the library reads that once. So
    // nothing above may have asked the library for its folder, the names of the pinned models' folders least of all.
    let chosen = root.appendingPathComponent("chosen/huggingface/hub")
    setenv("HF_HUB_CACHE", chosen.path, 1)
    expect(HuggingFace.HubCache.default.cacheDirectory.standardizedFileURL.path == chosen.standardizedFileURL.path,
           "settling the folders does not ask the library for its folder: it takes the one named afterwards")

    // Downloads under way and paused are the model's only at its pinned commit.
    for result in await ModelDownloads.commitCheck(folder: root.appendingPathComponent("commits")) { expect(result.ok, result.what) }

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
    print(failures == 0 ? "model delete check: all passed" : "model delete check: \(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}

// The two steps of a download for a model that is on this Mac in full: the small files come from the cache, and every
// weight file of their commit is found in place, so `fetch` downloads nothing again. Needs the network for the lists.
// Usage: dicteval --check-fetch <model>
if args.first == "--check-fetch", args.count >= 2 {
    guard let choice = ModelChoice(rawValue: args[1]), let id = ModelProvider.shared.repoID(of: choice),
          let repo = HuggingFace.Repo.ID(rawValue: id) else { print("not an open model: \(args[1])"); exit(2) }
    let hub = HuggingFace.HubClient.default
    let snapshot = try await hub.downloadSnapshot(of: repo, revision: "main", matching: ["*.json", "*.jinja"])
    let commit = snapshot.lastPathComponent
    let jobs = ModelProvider.weightJobs(repo: id, commit: commit, entries: try await hub.listFiles(in: repo, revision: commit, recursive: true))
    let check = ModelDownloads.forCheck(cacheRoot: HuggingFace.HubCache.default.cacheDirectory,
                                        pauseFolder: FileManager.default.temporaryDirectory.appendingPathComponent("dicteval-pauses"))
    var placed = !jobs.isEmpty
    for job in jobs {
        let here = check.isPlaced(job)
        placed = placed && here
        print("\(job.path): \(job.size) bytes, etag \(job.etag.prefix(12))…, commit \(commit.prefix(12))…, " + (here ? "in place" : "NOT in place"))
    }
    // Only then the app's own download, which must end at once: nothing of several gigabytes is fetched by mistake.
    guard placed else { print("fetch check: the weights are not in place, fetch not run"); exit(1) }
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
