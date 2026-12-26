import Foundation
import HuggingFace

/// Where the open models live on the phone: in the app's permanent folder, `Library/Application Support/huggingface/
/// hub`, and not in its caches, which iOS empties when the phone runs short of space (the owner agreed, 19 December
/// 2026). The folder is kept out of the iCloud backup: a model takes gigabytes and can be downloaded again.
public enum ModelStorage {
    /// The library's folder of models in the app's permanent folder.
    public static var appFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("huggingface").appendingPathComponent("hub")
    }

    /// Where the library kept the models before: its own choice on the phone.
    static var cachesFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("huggingface").appendingPathComponent("hub")
    }

    /// On the phone, the folder of models the library does not use now. A copy of a model left there would join the
    /// library's folder at the next launch, so deleting a model deletes it there too (`removeStorage`). Nil elsewhere.
    public static var otherFolder: URL? {
        #if os(iOS)
        let active = HuggingFace.HubCache.default.cacheDirectory.standardizedFileURL.path
        return active == appFolder.standardizedFileURL.path ? cachesFolder : appFolder
        #else
        return nil
        #endif
    }

    /// Points the library at the folder `settle` chooses. Called first thing at launch, before anything asks the
    /// library for its folder: the library reads it once (`HubCache.default`), and the app's own downloads place their
    /// files through it too. On the phone only; on the Mac the library keeps its own folder.
    public static func useAppFolder() {
        #if os(iOS)
        setenv("HF_HUB_CACHE", settle(old: cachesFolder, new: appFolder).path, 1)
        #endif
    }

    /// Moves the models from `old` to `new` and returns the folder the library is to use: the one that holds them, so
    /// that a model never looks gone while its files lie in the other one (the review of 19 December 2026).
    /// - `new` holds something already: `new`, and what is still in `old` joins it (`merge`).
    /// - Only `old` holds models: `old` becomes `new` in one rename, which on one volume takes neither room nor time
    ///   and moves all or nothing. While it cannot, or `new` cannot be kept out of the backup, the library stays on
    ///   `old`.
    /// - Neither holds anything: `new`, if it can be kept out of the backup.
    /// A folder that cannot be read is left as it is. Public for the self-check, which also replaces `keepOutOfBackup`.
    public static func settle(old: URL, new: URL, keepOutOfBackup: (URL) -> Bool = keepOutOfBackup) -> URL {
        let present: [String]
        switch list(new) {
        case .unreadable(let error):
            ModelLog.note("models: the app's folder cannot be read now, the library stays in the caches: \(error.localizedDescription)")
            return old
        case .absent: present = []
        case .names(let names): present = names
        }
        let waiting: [String]
        switch list(old) {
        case .unreadable(let error):
            ModelLog.note("models: the caches cannot be read now, nothing moves: \(error.localizedDescription)")
            if present.isEmpty { return old }
            _ = keepOutOfBackup(new.deletingLastPathComponent())
            return new
        case .absent: waiting = []
        case .names(let names): waiting = names
        }
        let kept = keepOutOfBackup(new.deletingLastPathComponent())
        if !present.isEmpty {
            if kept && !waiting.isEmpty {
                let joined = merge(old, into: new)
                ModelLog.note("models: joined the caches to the app's folder" + (joined ? "" : ", but some of it stays there"))
            }
            removeIfEmpty(old)
            removeIfEmpty(old.deletingLastPathComponent())
            return new
        }
        guard kept else { return old }
        if waiting.isEmpty {
            removeIfEmpty(old)
            removeIfEmpty(old.deletingLastPathComponent())
            return new
        }
        do {
            // `new` is not there or is empty.
            if FileManager.default.fileExists(atPath: new.path) { try FileManager.default.removeItem(at: new) }
            try FileManager.default.moveItem(at: old, to: new)
        } catch {
            ModelLog.note("models: could not move them to the app's folder, the library stays in the caches: \(error.localizedDescription)")
            return old
        }
        ModelLog.note("models: moved to the app's folder: \(waiting.sorted())")
        removeIfEmpty(old.deletingLastPathComponent())
        return new
    }

    /// Makes the folder if it is not there and keeps it out of the backup, with what it holds; whether that holds.
    public static func keepOutOfBackup(_ folder: URL) -> Bool {
        var folder = folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            folder.removeAllCachedResourceValues()
            if try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true { return true }
            ModelLog.note("models: the app's folder is not kept out of the backup")
        } catch {
            ModelLog.note("models: the app's folder cannot be kept out of the backup: \(error.localizedDescription)")
        }
        return false
    }

    /// Joins `old` to `new` when both hold something. A model only `old` has moves. Of a model both have, `new` keeps
    /// a copy that is whole (`whole`), its own or else the one from `old`, and the other copy goes; when neither is
    /// whole, both stay as they are (the second review, 19 December 2026: one revision cut short must not push out
    /// another that is whole), but for the files of an open model's commit, which are brought together in `new`
    /// (`gather`). Whole is the copy the app can load: for an open model, the one with its commit. The lock files and
    /// the library's notes on each commit (`.metadata`) join the same way one level down: they are named after the
    /// model and the commit they belong to. Anything else both hold stays, and so does what cannot move, for the next
    /// launch. Returns whether `old` is gone.
    static func merge(_ old: URL, into new: URL) -> Bool {
        let fm = FileManager.default
        guard case .names(let names) = list(old) else { return false }
        for name in names {
            let from = old.appendingPathComponent(name)
            let to = new.appendingPathComponent(name)
            if kind(to) == nil {
                try? fm.moveItem(at: from, to: to)
            } else if name.hasPrefix("models--") {
                if whole(to) {
                    try? fm.removeItem(at: from)
                } else if whole(from), (try? fm.removeItem(at: to)) != nil {
                    try? fm.moveItem(at: from, to: to)
                } else if let manifest = pinnedFolders[name] {
                    gather(manifest, from: from, into: to)
                    if whole(to) || holdsNoFiles(from) { try? fm.removeItem(at: from) }
                }
            } else if name == ".locks" || name == ".metadata" {
                join(from, into: to)
            }
        }
        removeIfEmpty(old)
        return kind(old) == nil
    }

    /// Brings the files of an open model's commit together in `new`, the folder the library uses, when neither folder
    /// holds them all: each file of the list (`SnapshotManifest`) that `old` holds and `new` does not moves, a linked
    /// one with what it links to in `blobs/` and the same link, a real one as it is; one that both hold goes from
    /// `old`. A download whose small files lay in one folder while the system delivered its weights into the other
    /// ended with a model split between the two, which no launch could load, though everything was on the phone (the
    /// review of 26 December 2026). It runs at launch, before any download is gone on with. What cannot move stays for
    /// the next launch.
    private static func gather(_ manifest: SnapshotManifest, from old: URL, into new: URL) {
        let fm = FileManager.default
        let source = old.appendingPathComponent("snapshots").appendingPathComponent(manifest.commit)
        let target = new.appendingPathComponent("snapshots").appendingPathComponent(manifest.commit)
        let blobs = old.appendingPathComponent("blobs").standardizedFileURL
        var moved: [String] = []
        for file in manifest.files where manifest.holds(file, in: source) {
            let from = source.appendingPathComponent(file.name)
            let to = target.appendingPathComponent(file.name)
            // What a link as the library makes it leads to: a file in the model's own `blobs/`.
            var blob: URL?
            let link = try? fm.destinationOfSymbolicLink(atPath: from.path)
            if let link {
                let linked = source.appendingPathComponent(link).standardizedFileURL
                guard !link.hasPrefix("/"), linked.deletingLastPathComponent().path == blobs.path else { continue }
                blob = linked
            }
            do {
                if manifest.holds(file, in: target) {
                    // `new` has the file: the copy in `old` is of no use.
                    if let blob { try fm.removeItem(at: blob) }
                    try fm.removeItem(at: from)
                    continue
                }
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                if kind(to) != nil { try fm.removeItem(at: to) }
                if let link, let blob {
                    let place = new.appendingPathComponent("blobs").appendingPathComponent(blob.lastPathComponent)
                    try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
                    // A file of that name and size there is the same file: another commit in `new` may link to it.
                    if fileSize(place) == file.size {
                        try fm.removeItem(at: blob)
                    } else {
                        if kind(place) != nil { try fm.removeItem(at: place) }
                        try fm.moveItem(at: blob, to: place)
                    }
                    try fm.createSymbolicLink(atPath: to.path, withDestinationPath: link)
                    try? fm.removeItem(at: from)
                } else {
                    try fm.moveItem(at: from, to: to)
                }
                moved.append(file.name)
            } catch {
                ModelLog.note("models: \(file.name) of \(manifest.repo) stays in the caches: \(error.localizedDescription)")
            }
        }
        if !moved.isEmpty { ModelLog.note("models: brought together in the app's folder, of \(manifest.repo): \(moved)") }
    }

    /// The size of a regular file, a link not followed; nil when it is none.
    private static func fileSize(_ url: URL) -> Int64? {
        guard kind(url) == .typeRegular else { return nil }
        return ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
    }

    /// Whether the folder of a model holds no file any more, only folders and the names of its branches: what is left
    /// of a copy once its files were brought together in the other folder.
    private static func holdsNoFiles(_ repo: URL) -> Bool {
        guard let items = FileManager.default.enumerator(at: repo, includingPropertiesForKeys: [.isDirectoryKey]) else { return false }
        for case let item as URL in items {
            if item.lastPathComponent == "refs", (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                items.skipDescendants()
            } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
                return false
            }
        }
        return true
    }

    /// Moves into `new` what `old` holds and `new` lacks, a level at a time, and removes from `old` what both hold.
    private static func join(_ old: URL, into new: URL) {
        let fm = FileManager.default
        guard case .names(let names) = list(old) else { return }
        for name in names {
            let from = old.appendingPathComponent(name)
            let to = new.appendingPathComponent(name)
            let mine = kind(from)
            let theirs = kind(to)
            if theirs == nil {
                try? fm.moveItem(at: from, to: to)
            } else if mine == .typeDirectory && theirs == .typeDirectory {
                join(from, into: to)
            } else if mine == theirs {
                try? fm.removeItem(at: from)
            }
        }
        removeIfEmpty(old)
    }

    /// Whether the folder of a model can be loaded as it is (the third review, 19 December 2026). For an open model of
    /// the app, the snapshot of its commit holds every file of its list (`pinnedFolders`, `SnapshotManifest.isWhole`:
    /// the same check that makes the model ready), whether a branch names that commit or not, and no other snapshot
    /// counts: a download by commit writes no `refs/main`, and while that file decided, a whole copy without it gave
    /// way to a copy of another commit that had one, or stayed behind in the caches; and while weights, a
    /// configuration and a tokenizer were enough, a copy without its chat template or with weights cut short could
    /// push out one the app can load (the reviews of 26 December 2026). For any other folder it is the snapshot
    /// `refs/main` names, with its weights, its configuration and its tokenizer.
    static func whole(_ repo: URL) -> Bool {
        if let manifest = pinnedFolders[repo.lastPathComponent] {
            return manifest.isWhole(in: repo.appendingPathComponent("snapshots").appendingPathComponent(manifest.commit))
        }
        guard let data = try? Data(contentsOf: repo.appendingPathComponent("refs").appendingPathComponent("main")),
              let commit = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !commit.isEmpty, commit.allSatisfy(\.isHexDigit) else { return false }
        return ModelProvider.snapshotWhole(repo.appendingPathComponent("snapshots").appendingPathComponent(commit))
    }

    /// The folder of each open model in the library's folder of models, with the list of the model's snapshot
    /// (`ModelChoice.manifests`). The name is the library's and the same under any root. It is not asked of the
    /// library's own folder (`HubCache.default`): the folders are settled before the library is told where it is.
    static let pinnedFolders: [String: SnapshotManifest] = ModelChoice.manifests.values.reduce(into: [:]) { folders, manifest in
        guard let repo = HuggingFace.Repo.ID(rawValue: manifest.repo) else { return }
        let anyRoot = HuggingFace.HubCache(cacheDirectory: URL(fileURLWithPath: "/"))
        folders[anyRoot.repoDirectory(repo: repo, kind: .model).lastPathComponent] = manifest
    }

    private enum Listing {
        case absent
        case names([String])
        case unreadable(Error)
    }

    private static func list(_ folder: URL) -> Listing {
        do {
            return .names(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .absent
        } catch {
            return .unreadable(error)
        }
    }

    /// The kind of the item itself, a link not followed; nil when nothing is there.
    private static func kind(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    private static func removeIfEmpty(_ folder: URL) {
        if case .names(let names) = list(folder), names.isEmpty { try? FileManager.default.removeItem(at: folder) }
    }

    /// For the check in the simulator: where the library keeps the models now, and whether that folder stays out of
    /// the backup.
    public static func checkLines() -> [String] {
        let folder = HuggingFace.HubCache.default.cacheDirectory
        let permanent = folder.standardizedFileURL.path == appFolder.standardizedFileURL.path
        let values = try? folder.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey])
        return [
            (permanent ? "ok   " : "FAIL ") + "the library keeps the models in the app's permanent folder: …/"
                + folder.pathComponents.suffix(4).joined(separator: "/"),
            (values?.isExcludedFromBackup == true ? "ok   " : "FAIL ") + "that folder stays out of the backup",
        ]
    }
}
